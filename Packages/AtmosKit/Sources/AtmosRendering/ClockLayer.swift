import AtmosCore
import CoreGraphics
import Metal

/// Keeps the clock as a texture and blends it over the backdrop.
final class ClockLayer {
    private struct Key: Hashable { let sceneID: String, content: [String], options: ResolvedOptions, reference: Int }

    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private var key: Key?
    private var ink: (any MTLTexture)?
    private var shape: GlassMaterial.Shape?
    private let glass: GlassMaterial
    private(set) var redrawCount = 0

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        glass = try GlassMaterial(device: device, pixelFormat: pixelFormat)
        pipeline = try makePipeline(device: device, source: """
        fragment float4 clockFace(float4 position [[position]], constant float4 &frame [[buffer(0)]],
                                  constant float &opacity [[buffer(1)]], texture2d<float> face [[texture(0)]]) {
            constexpr sampler linear(filter::linear, address::clamp_to_zero);
            return face.sample(linear, (position.xy - frame.xy) / frame.zw) * opacity;
        }
        """, fragment: "clockFace", pixelFormat: pixelFormat, blended: true)
    }

    /// A clock ready to draw at a place on screen.
    struct Placed {
        fileprivate let ink: any MTLTexture, shape: GlassMaterial.Shape?, look: GlassMaterial.Look
        fileprivate let frame: SIMD4<Float>, opacity: Float
        fileprivate var region = SIMD4<Float>()
        var isGlass: Bool { shape != nil }
    }

    /// Updates the textures if the clock changed. Call before any render pass begins.
    /// - Parameter trailingInset: pixels at the right edge the clock must keep clear of.
    func place(_ settings: LayerSettings, date: Date, size: SIMD2<Float>, trailingInset: Float, opacity: Float, in buffer: any MTLCommandBuffer) throws -> Placed? {
        guard opacity > 0.001 else { return nil }
        let face = SceneCatalog.clockFace(settings.sceneID)
        let options = face.descriptor.resolve(settings.values)
        let reference = min(size.x, size.y)
        let key = Key(sceneID: face.descriptor.id, content: face.content(date: date, options: options), options: options, reference: Int(reference))
        let look = GlassMaterial.Look(tint: options.color("color"), frost: options.number("frost"), depth: options.number("depth"), reference: reference)
        if key != self.key {
            let isGlass = GlassMaterial.isOn(options)
            ink = try rasterize(face, isGlass ? .details : .everything, key: key).ink
            shape = nil
            if isGlass {
                let (mask, outside) = try rasterize(face, .shapes, key: key)
                shape = try glass.makeShape(mask: mask, outside: outside!, reference: reference, in: buffer)
            }
            self.key = key
            redrawCount += 1
        }
        guard let ink else { return nil }
        let frame = Self.frame(of: ink, position: options.text("position"), in: SIMD2(max(size.x - trailingInset, 1), size.y), reference: reference)
        return Placed(ink: ink, shape: shape, look: look, frame: frame, opacity: opacity)
    }

    /// For a glass clock, call after the backdrop's pass ends and before the pass that draws the clock.
    func captureBackground(for placed: inout Placed, target: any MTLTexture, in buffer: any MTLCommandBuffer) throws {
        placed.region = try glass.captureBackground(of: target, frame: placed.frame, look: placed.look, in: buffer)
    }

    func draw(_ placed: Placed, into encoder: any MTLRenderCommandEncoder) {
        if let shape = placed.shape {
            glass.draw(shape, frame: placed.frame, region: placed.region, look: placed.look, opacity: placed.opacity, into: encoder)
        }
        var frame = placed.frame, alpha = placed.opacity
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&frame, length: 16, index: 0)
        encoder.setFragmentBytes(&alpha, length: 4, index: 1)
        encoder.setFragmentTexture(placed.ink, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private static func frame(of texture: any MTLTexture, position: String, in size: SIMD2<Float>, reference: Float) -> SIMD4<Float> {
        // Shrink to fit narrow displays.
        let fit = min(1, size.x * 0.92 / Float(texture.width), size.y * 0.92 / Float(texture.height))
        let extent = SIMD2(Float(texture.width), Float(texture.height)) * fit
        let free = size - extent
        let margin = reference * 0.05
        var origin = SIMD2(free.x / 2, free.y / 2)
        if position == "top" { origin.y = min(margin * 1.6, free.y) }
        if position.hasPrefix("bottom") { origin.y = max(free.y - margin * 1.6, 0) }
        if position == "bottomLeft" { origin.x = min(margin, free.x) }
        if position == "bottomRight" { origin.x = max(free.x - margin, 0) }
        return SIMD4(origin.x.rounded(), origin.y.rounded(), extent.x, extent.y)
    }

    /// `outside`, only made for shapes, marks every pixel beyond the shape's edge.
    private func rasterize(_ face: any ClockFace, _ part: ClockPart, key: Key) throws -> (ink: any MTLTexture, outside: (any MTLTexture)?) {
        let reference = CGFloat(key.reference)
        let size = face.size(content: key.content, options: key.options, reference: reference)
        let width = max(Int(size.width), 1), height = max(Int(size.height), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw RenderingError.resourceCreationFailed("clock bitmap") }
        face.draw(part, of: key.content, options: key.options, reference: reference, size: size, in: context)
        guard let data = context.data else { throw RenderingError.resourceCreationFailed("clock bitmap") }
        let ink = try upload(data, .bgra8Unorm, width, height, bytesPerRow: context.bytesPerRow)
        guard part == .shapes else { return (ink, nil) }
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
