import AtmosCore
import CoreGraphics
import Metal

/// Keeps the clock as a texture and blends it over the backdrop.
final class ClockLayer {
    private struct Key: Hashable { let sceneID: String, content: [String], options: ResolvedOptions, reference: Int }

    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private var key: Key?
    private var texture: (any MTLTexture)?
    private(set) var redrawCount = 0

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        pipeline = try makePipeline(device: device, source: """
        fragment float4 clockFace(float4 position [[position]], constant float4 &frame [[buffer(0)]],
                                  constant float &opacity [[buffer(1)]], texture2d<float> face [[texture(0)]]) {
            constexpr sampler linear(filter::linear, address::clamp_to_zero);
            return face.sample(linear, (position.xy - frame.xy) / frame.zw) * opacity;
        }
        """, fragment: "clockFace", pixelFormat: pixelFormat, blended: true)
    }

    func encode(into encoder: any MTLRenderCommandEncoder, settings: LayerSettings, date: Date, size: SIMD2<Float>, opacity: Float) throws {
        guard opacity > 0.001 else { return }
        let face = SceneCatalog.clockFace(settings.sceneID)
        let options = face.descriptor.resolve(settings.values)
        let reference = CGFloat(min(size.x, size.y))
        let key = Key(sceneID: face.descriptor.id, content: face.content(date: date, options: options), options: options, reference: Int(reference))
        if key != self.key {
            texture = try rasterize(face, key: key, reference: reference)
            self.key = key
            redrawCount += 1
        }
        guard let texture else { return }
        // Shrink to fit narrow displays.
        let fit = min(1, size.x * 0.92 / Float(texture.width), size.y * 0.92 / Float(texture.height))
        let extent = SIMD2(Float(texture.width), Float(texture.height)) * fit
        let free = size - extent
        let margin = min(size.x, size.y) * 0.05
        var origin = SIMD2(free.x / 2, free.y / 2)
        let position = options.text("position")
        if position == "top" { origin.y = min(margin * 1.6, free.y) }
        if position.hasPrefix("bottom") { origin.y = max(free.y - margin * 1.6, 0) }
        if position == "bottomLeft" { origin.x = min(margin, free.x) }
        if position == "bottomRight" { origin.x = max(free.x - margin, 0) }
        var frame = SIMD4(origin.x.rounded(), origin.y.rounded(), extent.x, extent.y)
        var alpha = opacity
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&frame, length: 16, index: 0)
        encoder.setFragmentBytes(&alpha, length: 4, index: 1)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func rasterize(_ face: any ClockFace, key: Key, reference: CGFloat) throws -> any MTLTexture {
        let size = face.size(content: key.content, options: key.options, reference: reference)
        let width = max(Int(size.width), 1), height = max(Int(size.height), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw RenderingError.resourceCreationFailed("clock bitmap") }
        face.draw(key.content, options: key.options, reference: reference, size: size, in: context)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor), let data = context.data
        else { throw RenderingError.resourceCreationFailed("clock texture") }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
        return texture
    }
}
