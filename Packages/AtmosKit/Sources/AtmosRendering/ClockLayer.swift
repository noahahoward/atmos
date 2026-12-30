import AtmosCore
import CoreGraphics
import Metal
import MetalPerformanceShaders

/// Keeps each layer of the clock as a texture and draws them over the backdrop.
final class ClockLayer {
    fileprivate struct Key: Hashable { let sceneID: String, content: [String]?, options: ResolvedOptions, reference: Int, width: Int, height: Int }
    fileprivate struct Layer { let key: Key, ink: (any MTLTexture)?, blurred: (any MTLTexture)?, shape: GlassMaterial.Shape? }

    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private let glass: GlassMaterial
    private var layers: [ClockPart: Layer] = [:]
    /// How many times any layer had to be drawn again.
    private(set) var redrawCount = 0

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        glass = try GlassMaterial(device: device, pixelFormat: pixelFormat)
        pipeline = try makePipeline(device: device, source: """
        fragment float4 clockFace(float4 position [[position]], constant float4 &frame [[buffer(0)]],
                                  constant float &opacity [[buffer(1)]], constant float4 &halo [[buffer(2)]],
                                  texture2d<float> face [[texture(0)]], texture2d<float> blurred [[texture(1)]]) {
            constexpr sampler linear(filter::linear, address::clamp_to_zero);
            float2 uv = (position.xy - frame.xy) / frame.zw;
            float4 ink = face.sample(linear, uv);
            float shade = blurred.sample(linear, uv).a * halo.a * (1 - ink.a);
            return (ink + float4(halo.rgb * shade, shade)) * opacity;
        }
        """, fragment: "clockFace", pixelFormat: pixelFormat, blended: true)
    }

    /// A clock ready to draw at a place on screen.
    struct Placed {
        fileprivate let layers: [ClockPart: Layer], look: GlassMaterial.Look
        fileprivate let frame: SIMD4<Float>, opacity: Float
        fileprivate var region = SIMD4<Float>()
        var isGlass: Bool { layers[.shapes]?.shape != nil }
    }

    /// Updates the layers that changed. Call before any render pass begins.
    /// - Parameter trailingInset: pixels at the right edge the clock must keep clear of.
    func place(_ settings: LayerSettings, date: Date, size: SIMD2<Float>, trailingInset: Float, opacity: Float, in buffer: any MTLCommandBuffer) throws -> Placed? {
        guard opacity > 0.001 else { return nil }
        let face = SceneCatalog.clockFace(settings.sceneID)
        let options = face.descriptor.resolve(settings.values), moment = Moment(date)
        let reference = min(size.x, size.y)
        let extent = face.size(at: moment, options: options, reference: CGFloat(reference))
        let width = max(Int(extent.width), 1), height = max(Int(extent.height), 1)
        for part in ClockPart.allCases {
            let key = Key(sceneID: face.descriptor.id, content: face.content(part, at: moment, options: options), options: options,
                          reference: Int(reference), width: width, height: height)
            guard key != layers[part]?.key else { continue }
            guard key.content != nil else { layers[part] = Layer(key: key, ink: nil, blurred: nil, shape: nil); continue }
            let isGlass = part == .shapes && GlassMaterial.isOn(options)
            let (ink, outside) = try rasterize(face, part, isGlass: isGlass, moment: moment, options: options, reference: CGFloat(reference), width: width, height: height)
            let shape = try outside.map { try glass.makeShape(mask: ink, outside: $0, reference: reference, in: buffer) }
            layers[part] = Layer(key: key, ink: ink, blurred: isGlass ? nil : try soften(ink, reference: reference, in: buffer), shape: shape)
            redrawCount += 1
        }
        let frame = Self.frame(of: SIMD2(Float(width), Float(height)), position: options.text("position"),
                               in: SIMD2(max(size.x - trailingInset, 1), size.y), reference: reference)
        let look = GlassMaterial.Look(tint: options.color("color"), frost: options.number("frost"), depth: options.number("depth"), reference: reference)
        return Placed(layers: layers, look: look, frame: frame, opacity: opacity)
    }

    /// Draws what lies beneath the main shapes, so glass can bend it too.
    func drawUnder(_ placed: Placed, into encoder: any MTLRenderCommandEncoder) { drawInk(.under, of: placed, into: encoder) }

    /// For a glass clock, call after the pass with the backdrop and `drawUnder` ends.
    func captureBackground(for placed: inout Placed, target: any MTLTexture, in buffer: any MTLCommandBuffer) throws {
        placed.region = try glass.captureBackground(of: target, frame: placed.frame, look: placed.look, in: buffer)
    }

    func draw(_ placed: Placed, into encoder: any MTLRenderCommandEncoder) {
        if let shape = placed.layers[.shapes]?.shape {
            glass.draw(shape, frame: placed.frame, region: placed.region, look: placed.look, opacity: placed.opacity, into: encoder)
        } else { drawInk(.shapes, of: placed, into: encoder) }
        drawInk(.over, of: placed, into: encoder)
    }

    /// The soft halo behind solid shapes, blurred on the GPU because Core Graphics takes longer than a frame.
    private func soften(_ ink: any MTLTexture, reference: Float, in buffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: ink.pixelFormat, width: ink.width, height: ink.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let blurred = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("clock halo") }
        MPSImageGaussianBlur(device: device, sigma: reference * 0.01).encode(commandBuffer: buffer, sourceTexture: ink, destinationTexture: blurred)
        return blurred
    }

    private func drawInk(_ part: ClockPart, of placed: Placed, into encoder: any MTLRenderCommandEncoder) {
        guard let layer = placed.layers[part], let ink = layer.ink, let blurred = layer.blurred else { return }
        var frame = placed.frame, alpha = placed.opacity, halo = placed.look.tint.halo
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&frame, length: 16, index: 0)
        encoder.setFragmentBytes(&alpha, length: 4, index: 1)
        encoder.setFragmentBytes(&halo, length: 16, index: 2)
        encoder.setFragmentTexture(ink, index: 0)
        encoder.setFragmentTexture(blurred, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private static func frame(of extent: SIMD2<Float>, position: String, in size: SIMD2<Float>, reference: Float) -> SIMD4<Float> {
        // Shrink to fit narrow displays.
        let fit = min(1, size.x * 0.92 / extent.x, size.y * 0.92 / extent.y)
        let extent = extent * fit
        let free = size - extent
        let margin = reference * 0.05
        var origin = SIMD2(free.x / 2, free.y / 2)
        if position == "top" { origin.y = min(margin * 1.6, free.y) }
        if position.hasPrefix("bottom") { origin.y = max(free.y - margin * 1.6, 0) }
        if position == "bottomLeft" { origin.x = min(margin, free.x) }
        if position == "bottomRight" { origin.x = max(free.x - margin, 0) }
        return SIMD4(origin.x.rounded(), origin.y.rounded(), extent.x, extent.y)
    }

    /// `outside`, only made for glass, marks every pixel beyond the shape's edge.
    private func rasterize(_ face: any ClockFace, _ part: ClockPart, isGlass: Bool, moment: Moment, options: ResolvedOptions, reference: CGFloat,
                           width: Int, height: Int) throws -> (ink: any MTLTexture, outside: (any MTLTexture)?) {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw RenderingError.resourceCreationFailed("clock bitmap") }
        face.draw(part, at: moment, options: options, reference: reference, size: CGSize(width: width, height: height), in: context)
        guard let data = context.data else { throw RenderingError.resourceCreationFailed("clock bitmap") }
        let ink = try upload(data, .bgra8Unorm, width, height, bytesPerRow: context.bytesPerRow)
        guard isGlass else { return (ink, nil) }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var outside = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = bytes + y * context.bytesPerRow
            for x in 0..<width where row[x * 4 + 3] < 128 { outside[y * width + x] = 255 }
        }
        return (ink, try upload(outside, .r8Unorm, width, height, bytesPerRow: width))
    }

    private func upload(_ data: UnsafeRawPointer, _ format: MTLPixelFormat, _ width: Int, _ height: Int, bytesPerRow: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("clock texture") }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: bytesPerRow)
        return texture
    }
}
