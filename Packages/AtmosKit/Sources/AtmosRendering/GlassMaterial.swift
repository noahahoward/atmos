import AtmosCore
import Metal
import MetalPerformanceShaders

/// Glass that bends, blurs and lights the scene behind any shape: digits today, watch hands and widgets later.
///
/// macOS's own Liquid Glass needs a window to sample. The wallpaper has none, so this draws the effect itself.
final class GlassMaterial {
    /// Options for any clock face whose shapes can be glass.
    static let options = options(startingAs: "solid")
    static func options(startingAs material: String) -> [SceneOption] { [
        SceneOption("material", "Material", .choice([.init("solid", "Solid"), .init("glass", "Liquid Glass")]), default: .text(material)),
        SceneOption("frost", "Frost", .range(0...1), default: .number(0.3), shownWhen: .init("material", .text("glass"))),
        SceneOption("depth", "Depth", .range(0...1), default: .number(0.6), shownWhen: .init("material", .text("glass"))),
    ] }
    static func isOn(_ options: ResolvedOptions) -> Bool { options.text("material") == "glass" }

    /// A shape's outline, prepared once and reused until the shape changes.
    struct Shape {
        let mask: any MTLTexture
        /// Distance in pixels from each point inside the shape to its edge.
        let distance: any MTLTexture
        /// Smallest and largest distance; the largest is half the thickest stroke.
        let extremes: any MTLTexture
        let shadow: any MTLTexture
    }

    struct Look { var tint: RGB, frost: Double, depth: Double, reference: Float }

    private struct Uniforms {
        var frame: SIMD4<Float>, region: SIMD4<Float>, tint: SIMD4<Float>
        var frost: Float, depth: Float, reference: Float
    }

    /// Blur works at a quarter of full size: it costs far less and looks the same.
    private static let blurScale = 4
    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private let shrink: MPSImageBilinearScale
    private var blur: MPSImageGaussianBlur?
    private var sharp: (any MTLTexture)?
    private var small: (any MTLTexture)?
    private var soft: (any MTLTexture)?

    static func makePipeline(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        try AtmosRendering.makePipeline(device: device, source: shader, fragment: "glass", pixelFormat: pixelFormat, blended: true)
    }

    init(device: any MTLDevice, pipeline: any MTLRenderPipelineState) {
        self.device = device
        shrink = MPSImageBilinearScale(device: device)
        self.pipeline = pipeline
    }

    /// `outside` is 1 beyond the shape's edge and 0 within it.
    static func makeShape(mask: any MTLTexture, outside: any MTLTexture, reference: Float, on device: any MTLDevice, in buffer: any MTLCommandBuffer) throws -> Shape {
        let raw = try texture(.r32Float, mask.width, mask.height, on: device), distance = try texture(.r32Float, mask.width, mask.height, on: device)
        let extremes = try texture(.r32Float, 2, 1, on: device), shadow = try texture(.bgra8Unorm, mask.width, mask.height, on: device)
        MPSImageEuclideanDistanceTransform(device: device).encode(commandBuffer: buffer, sourceTexture: outside, destinationTexture: raw)
        MPSImageStatisticsMinAndMax(device: device).encode(commandBuffer: buffer, sourceTexture: raw, destinationTexture: extremes)
        // Rounds the crease along the middle of each stroke, and the pixel steps at its edge.
        MPSImageGaussianBlur(device: device, sigma: max(reference * 0.0018, 0.8)).encode(commandBuffer: buffer, sourceTexture: raw, destinationTexture: distance)
        MPSImageGaussianBlur(device: device, sigma: reference * 0.008).encode(commandBuffer: buffer, sourceTexture: mask, destinationTexture: shadow)
        return Shape(mask: mask, distance: distance, extremes: extremes, shadow: shadow)
    }

    /// Copies what is behind `frame`. Call between render passes, then `draw` in the next one.
    func captureBackground(of target: any MTLTexture, frame: SIMD4<Float>, look: Look, in buffer: any MTLCommandBuffer) throws -> SIMD4<Float> {
        let margin = look.reference * 0.05
        let left = max(Int(frame.x - margin), 0), top = max(Int(frame.y - margin), 0)
        let width = min(Int(frame.x + frame.z + margin), target.width) - left, height = min(Int(frame.y + frame.w + margin), target.height) - top
        guard width > 0, height > 0 else { throw RenderingError.resourceCreationFailed("glass region") }
        if sharp?.width != width || sharp?.height != height {
            sharp = try Self.texture(target.pixelFormat, width, height, on: device)
            small = try Self.texture(target.pixelFormat, max(width / Self.blurScale, 1), max(height / Self.blurScale, 1), on: device)
            soft = try Self.texture(target.pixelFormat, max(width / Self.blurScale, 1), max(height / Self.blurScale, 1), on: device)
        }
        guard let sharp, let small, let soft, let blit = buffer.makeBlitCommandEncoder() else { throw RenderingError.resourceCreationFailed("glass copy") }
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: left, y: top, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: sharp, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()
        let sigma = max(look.reference * 0.016 * Float(look.frost) / Float(Self.blurScale), 0.4)
        if blur?.sigma != sigma {
            blur = MPSImageGaussianBlur(device: device, sigma: sigma)
            blur?.edgeMode = .clamp
        }
        shrink.encode(commandBuffer: buffer, sourceTexture: sharp, destinationTexture: small)
        blur?.encode(commandBuffer: buffer, sourceTexture: small, destinationTexture: soft)
        return SIMD4(Float(left), Float(top), Float(width), Float(height))
    }

    func draw(_ shape: Shape, frame: SIMD4<Float>, region: SIMD4<Float>, look: Look, into encoder: any MTLRenderCommandEncoder) {
        var uniforms = Uniforms(frame: frame, region: region, tint: SIMD4(Float(look.tint.red), Float(look.tint.green), Float(look.tint.blue), 1),
                                frost: Float(look.frost), depth: Float(look.depth), reference: look.reference)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        for (index, texture) in [shape.mask, shape.distance, shape.extremes, shape.shadow, sharp, soft].enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private static func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, on device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("glass texture") }
        return texture
    }

    private static let shader = """
    struct Uniforms { float4 frame, region, tint; float frost, depth, reference; };

    // Bilinear by hand: 32-bit float textures cannot be filtered on every GPU.
    static float distanceAt(texture2d<float> field, float2 p) {
        float2 last = float2(field.get_width(), field.get_height()) - 1;
        p = clamp(p - 0.5, float2(0), last);
        uint2 a = uint2(p), b = uint2(min(floor(p) + 1, last));
        float2 f = fract(p);
        return mix(mix(field.read(a).r, field.read(uint2(b.x, a.y)).r, f.x), mix(field.read(uint2(a.x, b.y)).r, field.read(b).r, f.x), f.y);
    }

    fragment float4 glass(float4 position [[position]], constant Uniforms &u [[buffer(0)]],
                          texture2d<float> mask [[texture(0)]], texture2d<float> field [[texture(1)]], texture2d<float> extremes [[texture(2)]],
                          texture2d<float> shadow [[texture(3)]], texture2d<float> sharp [[texture(4)]], texture2d<float> soft [[texture(5)]]) {
        constexpr sampler zero(filter::linear, address::clamp_to_zero);
        constexpr sampler edge(filter::linear, address::clamp_to_edge);
        float2 uv = (position.xy - u.frame.xy) / u.frame.zw;
        if (any(uv < 0) || any(uv > 1)) discard_fragment();
        float cover = mask.sample(zero, uv).a;
        float shade = shadow.sample(zero, uv).a * 0.26 * (1 - cover);

        float2 texel = uv * float2(field.get_width(), field.get_height());
        float d = distanceAt(field, texel), step = 1.5;
        float2 inward = float2(distanceAt(field, texel + float2(step, 0)) - distanceAt(field, texel - float2(step, 0)),
                               distanceAt(field, texel + float2(0, step)) - distanceAt(field, texel - float2(0, step))) / (2 * step);
        // A flat slab: clear in the middle, bending light only near its rounded rim.
        float bevel = max(min(extremes.read(uint2(1, 0)).r * 0.85, u.reference * 0.013), 1.0);
        float rim = 1 - saturate(d / bevel);
        float2 bend = inward * rim * rim * u.depth * u.reference * 0.07;
        float3 behind;
        for (int c = 0; c < 3; c++) {  // Each color bends by a slightly different amount.
            float2 at = (position.xy + bend * (1 + 0.12 * (c - 1)) - u.region.xy) / u.region.zw;
            behind[c] = mix(sharp.sample(edge, at)[c], soft.sample(edge, at)[c], saturate(u.frost * 8));
        }
        float3 color = mix(behind, u.tint.rgb, 0.20 + 0.45 * u.frost);

        // A hairline of light from the upper left, a fainter one opposite, and a trace of glow inside the rim.
        float2 normal = -inward / max(length(inward), 0.001);
        float facing = dot(normal, normalize(float2(-0.5, -0.86)));
        float hairline = 1 - smoothstep(u.reference * 0.0008, u.reference * 0.0019, d);
        float shine = 0.12 + 0.88 * pow(saturate(facing), 1.5) + 0.45 * pow(saturate(-facing), 1.5);
        color += mix(float3(1), u.tint.rgb, 0.4) * (hairline * shine * 0.75 + rim * rim * rim * 0.10 * u.depth);
        color = saturate(color);
        return float4(color * cover, cover + shade);
    }
    """
}
