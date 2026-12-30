import AtmosCore
import CoreGraphics
import Metal
import MetalPerformanceShaders
import os

/// Core Graphics on macOS 27.3 sometimes paints one drawing's color along the edges of another when several threads draw
/// at once, even into separate contexts. So drawings take turns.
enum DrawingTurn {
    private static let lock = OSAllocatedUnfairLock()
    static func take(_ draw: () -> Void) { lock.withLockUnchecked(draw) }
}

/// Shaders shared by every clock and widget.
struct FacePipelines {
    fileprivate let ink: any MTLRenderPipelineState, glass: any MTLRenderPipelineState
    /// Separate from the frame's own queue, so frames need not wait for work done early.
    fileprivate let earlyCommands: any MTLCommandQueue
}

/// Where a face goes on the display.
enum FacePlacement {
    /// A choice of the face's own `position` option, keeping clear of some pixels at the right edge.
    case named(trailingInset: Float)
    case frame(CGRect)
}

/// Keeps each part of a clock or widget as a texture and draws them over the backdrop.
final class FaceLayer {
    fileprivate struct Key: Hashable { let sceneID: String, content: [String]?, options: ResolvedOptions, reference: Int, width: Int, height: Int }
    /// A layer drawn by Core Graphics. `outside`, only made for glass, marks every pixel beyond the shape's edge.
    private struct Raster { let ink: any MTLTexture, outside: (any MTLTexture)? }
    private struct Plan { let face: any ClockFace, options: ResolvedOptions, moment: Moment, reference: Float, width: Int, height: Int, keys: [ClockPart: Key] }
    fileprivate struct Layer: @unchecked Sendable { let key: Key, ink: (any MTLTexture)?, blurred: (any MTLTexture)?, shape: GlassMaterial.Shape? }

    private let device: any MTLDevice
    private let pipelines: FacePipelines
    private let glass: GlassMaterial
    private var layers: [ClockPart: Layer] = [:]
    /// Layers for the coming second, drawn early because Core Graphics can take longer than a frame.
    private let upcoming = OSAllocatedUnfairLock<[ClockPart: Layer]>(initialState: [:])
    private var requested: [ClockPart: Key] = [:]
    private static let workshop = DispatchQueue(label: "io.github.noahahoward.atmos.clock", qos: .userInitiated)
    /// How many times any layer had to be drawn again.
    private(set) var redrawCount = 0

    init(device: any MTLDevice, pipelines: FacePipelines) {
        self.device = device
        self.pipelines = pipelines
        glass = GlassMaterial(device: device, pipeline: pipelines.glass)
    }

    static func makePipelines(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws -> FacePipelines {
        guard let earlyCommands = device.makeCommandQueue() else { throw RenderingError.resourceCreationFailed("clock queue") }
        let ink = try makePipeline(device: device, source: """
        fragment float4 clockFace(float4 position [[position]], constant float4 &frame [[buffer(0)]],
                                  constant float4 &halo [[buffer(1)]],
                                  texture2d<float> face [[texture(0)]], texture2d<float> blurred [[texture(1)]]) {
            constexpr sampler linear(filter::linear, address::clamp_to_zero);
            float2 uv = (position.xy - frame.xy) / frame.zw;
            float4 ink = face.sample(linear, uv);
            float shade = blurred.sample(linear, uv).a * halo.a * (1 - ink.a);
            return ink + float4(halo.rgb * shade, shade);
        }
        """, fragment: "clockFace", pixelFormat: pixelFormat, blended: true)
        return FacePipelines(ink: ink, glass: try GlassMaterial.makePipeline(device: device, pixelFormat: pixelFormat), earlyCommands: earlyCommands)
    }

    /// A clock or widget ready to draw at a place on screen.
    struct Placed {
        fileprivate let layers: [ClockPart: Layer], look: GlassMaterial.Look, halo: SIMD4<Float>
        fileprivate let frame: SIMD4<Float>
        fileprivate var region = SIMD4<Float>()
        var isGlass: Bool { layers[.shapes]?.shape != nil }
    }

    /// Updates the layers that changed. Call before any render pass begins.
    func place(_ face: any ClockFace, _ settings: LayerSettings, at place: FacePlacement, shift: SIMD2<Float> = .zero, date: Date, readings: SystemReadings, size: SIMD2<Float>,
               in buffer: any MTLCommandBuffer) throws -> Placed {
        let plan = Self.plan(face, settings, date: date, readings: readings, size: size), options = plan.options, reference = plan.reference
        for (part, key) in plan.keys where key != layers[part]?.key {
            if let ready = upcoming.withLock({ $0[part] }), ready.key == key { layers[part] = ready } else {
                layers[part] = try Self.makeLayer(part, key, plan, on: device, in: buffer)
            }
            if key.content != nil { redrawCount += 1 }
        }
        var frame = switch place {
        case .named(let inset):
            Self.frame(of: SIMD2(Float(plan.width), Float(plan.height)), position: options.text("position"), in: SIMD2(max(size.x - inset, 1), size.y), reference: reference)
        case .frame(let rect): SIMD4(Float(rect.minX).rounded(), Float(rect.minY).rounded(), Float(rect.width), Float(rect.height))
        }
        // Whole pixels keep text sharp, so only a moving view leaves them.
        frame.x += shift.x
        frame.y += shift.y
        let look = GlassMaterial.Look(tint: face.glassTint(options), frost: options.number("frost"), depth: options.number("depth"), reference: reference)
        return Placed(layers: layers, look: look, halo: options.color("color").halo, frame: frame)
    }

    /// Starts drawing whatever will have changed by `date`, away from the frame being shown.
    func prepare(_ face: any ClockFace, _ settings: LayerSettings, date: Date, readings: SystemReadings, size: SIMD2<Float>) {
        let plan = Self.plan(face, settings, date: date, readings: readings, size: size)
        for (part, key) in plan.keys where key.content != nil && key != layers[part]?.key && key != requested[part] {
            requested[part] = key
            Self.workshop.async { [device, earlyCommands = pipelines.earlyCommands, upcoming] in
                // If this fails, `place` draws the layer itself and reports the error.
                guard let buffer = earlyCommands.makeCommandBuffer(), let layer = try? Self.makeLayer(part, key, plan, on: device, in: buffer) else { return }
                buffer.commit()
                buffer.waitUntilCompleted()
                if buffer.error == nil { upcoming.withLock { $0[part] = layer } }
            }
        }
    }

    private static func makeLayer(_ part: ClockPart, _ key: Key, _ plan: Plan, on device: any MTLDevice, in buffer: any MTLCommandBuffer) throws -> Layer {
        guard key.content != nil else { return Layer(key: key, ink: nil, blurred: nil, shape: nil) }
        let raster = try rasterize(part, plan, on: device)
        if let outside = raster.outside {
            return Layer(key: key, ink: raster.ink, blurred: nil,
                         shape: try GlassMaterial.makeShape(mask: raster.ink, outside: outside, reference: plan.reference, on: device, in: buffer))
        }
        return Layer(key: key, ink: raster.ink, blurred: try soften(raster.ink, reference: plan.reference, on: device, in: buffer), shape: nil)
    }

    private static func plan(_ face: any ClockFace, _ settings: LayerSettings, date: Date, readings: SystemReadings, size: SIMD2<Float>) -> Plan {
        let options = face.descriptor.resolve(settings.values), moment = Moment(date, readings: readings), reference = min(size.x, size.y)
        let extent = face.size(at: moment, options: options, reference: CGFloat(reference))
        let width = max(Int(extent.width), 1), height = max(Int(extent.height), 1)
        let keys = ClockPart.allCases.map { part in
            (part, Key(sceneID: face.descriptor.id, content: face.content(part, at: moment, options: options), options: options,
                       reference: Int(reference), width: width, height: height))
        }
        return Plan(face: face, options: options, moment: moment, reference: reference, width: width, height: height, keys: Dictionary(uniqueKeysWithValues: keys))
    }

    /// Draws what lies beneath the main shapes, so glass can bend it too.
    func drawUnder(_ placed: Placed, into encoder: any MTLRenderCommandEncoder) { drawInk(.under, of: placed, into: encoder) }

    /// For a glass clock, call after the pass with the backdrop and `drawUnder` ends.
    func captureBackground(for placed: inout Placed, target: any MTLTexture, in buffer: any MTLCommandBuffer) throws {
        placed.region = try glass.captureBackground(of: target, frame: placed.frame, look: placed.look, in: buffer)
    }

    func draw(_ placed: Placed, into encoder: any MTLRenderCommandEncoder) {
        if let shape = placed.layers[.shapes]?.shape {
            glass.draw(shape, frame: placed.frame, region: placed.region, look: placed.look, into: encoder)
        } else { drawInk(.shapes, of: placed, into: encoder) }
        drawInk(.over, of: placed, into: encoder)
    }

    /// The soft halo behind solid shapes, blurred on the GPU because Core Graphics takes longer than a frame.
    private static func soften(_ ink: any MTLTexture, reference: Float, on device: any MTLDevice, in buffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: ink.pixelFormat, width: ink.width, height: ink.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let blurred = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("clock halo") }
        MPSImageGaussianBlur(device: device, sigma: reference * 0.01).encode(commandBuffer: buffer, sourceTexture: ink, destinationTexture: blurred)
        return blurred
    }

    private func drawInk(_ part: ClockPart, of placed: Placed, into encoder: any MTLRenderCommandEncoder) {
        guard let layer = placed.layers[part], let ink = layer.ink, let blurred = layer.blurred else { return }
        var frame = placed.frame, halo = placed.halo
        encoder.setRenderPipelineState(pipelines.ink)
        encoder.setFragmentBytes(&frame, length: 16, index: 0)
        encoder.setFragmentBytes(&halo, length: 16, index: 1)
        encoder.setFragmentTexture(ink, index: 0)
        encoder.setFragmentTexture(blurred, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    static func frame(of extent: SIMD2<Float>, position: String, in size: SIMD2<Float>, reference: Float) -> SIMD4<Float> {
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

    private static func rasterize(_ part: ClockPart, _ plan: Plan, on device: any MTLDevice) throws -> Raster {
        let width = plan.width, height = plan.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw RenderingError.resourceCreationFailed("clock bitmap") }
        DrawingTurn.take {
            plan.face.draw(part, at: plan.moment, options: plan.options, reference: CGFloat(plan.reference), size: CGSize(width: width, height: height), in: context)
        }
        // `data` belongs to the context, which Swift may otherwise free after its last mention, before the pixels are copied.
        return try withExtendedLifetime(context) {
            guard let data = context.data else { throw RenderingError.resourceCreationFailed("clock bitmap") }
            let ink = try upload(data, .bgra8Unorm, width, height, bytesPerRow: context.bytesPerRow, on: device)
            guard part == .shapes, GlassMaterial.isOn(plan.options) else { return Raster(ink: ink, outside: nil) }
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            var outside = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                let row = bytes + y * context.bytesPerRow
                for x in 0..<width where row[x * 4 + 3] < 128 { outside[y * width + x] = 255 }
            }
            return Raster(ink: ink, outside: try upload(outside, .r8Unorm, width, height, bytesPerRow: width, on: device))
        }
    }

    private static func upload(_ data: UnsafeRawPointer, _ format: MTLPixelFormat, _ width: Int, _ height: Int, bytesPerRow: Int, on device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("clock texture") }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: bytesPerRow)
        return texture
    }
}
