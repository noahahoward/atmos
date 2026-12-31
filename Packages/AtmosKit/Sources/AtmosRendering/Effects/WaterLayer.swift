import AtmosCore
import Metal
import QuartzCore
import simd

/// Draws simulated water on glass, bending the light of whatever is behind it.
///
/// Every drop adds a smooth hill to a field. Where the field is high enough there is water, so drops that touch flow into one
/// shape. The surface's slope at each point then bends the view as real water would.
final class WaterLayer {
    private struct Instance { var center: SIMD2<Float>, tail: SIMD2<Float>, bend: SIMD2<Float>, from: SIMD2<Float>, front: Float, back: Float, wobble: Float, seed: Float }
    private struct Uniforms { var size: SIMD2<Float>, mist: Float, light: Float, regrow: Float, t: Float }

    private let device: any MTLDevice
    private let hills: any MTLRenderPipelineState, wipe: any MTLRenderPipelineState, regrow: any MTLRenderPipelineState, glass: any MTLRenderPipelineState
    private var field: (any MTLTexture)?, mist: (any MTLTexture)?
    private var simulation: WaterSimulation?
    private var lastMotion: Double?
    private var owedMist: Float = 0
    /// For tests and for deciding what to improve.
    private(set) var dropCount = 0

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        let source = ShaderLibrary.noise + Self.shader
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, _ blend: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { _ in }) throws -> any MTLRenderPipelineState {
            let library = try device.makeLibrary(source: "#include <metal_stdlib>\nusing namespace metal;\n" + source, options: nil), descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            blend(descriptor.colorAttachments[0])
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        hills = try pipeline("hillVertex", "hill", .rg16Float) { $0.isBlendingEnabled = true; $0.sourceRGBBlendFactor = .one; $0.destinationRGBBlendFactor = .one }
        wipe = try pipeline("wipeVertex", "wipe", .r16Float) { $0.isBlendingEnabled = true; $0.rgbBlendOperation = .min }  // So that standing still wipes no further.
        regrow = try pipeline("screenVertex", "regrow", .r16Float) { $0.isBlendingEnabled = true; $0.sourceRGBBlendFactor = .one; $0.destinationRGBBlendFactor = .one }
        glass = try pipeline("screenVertex", "glass", pixelFormat)
    }

    private func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width, 1), height: max(height, 1), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let made = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("water texture") }
        return made
    }

    /// - Parameter scene: what is behind the glass, with its smaller versions ready.
    func draw(_ options: ResolvedOptions, context: FrameContext, scene: any MTLTexture, target: any MTLTexture, in buffer: any MTLCommandBuffer) throws {
        let aspect = context.size.x / context.size.y, rain = WaterSimulation.Rain(amount: Float(options.number("amount")), size: Float(options.number("size")))
        let width = Int(context.size.x), height = Int(context.size.y)
        var isNew = false
        if simulation == nil || abs(simulation!.aspect - aspect) > 0.001 {
            simulation = WaterSimulation(aspect: aspect, rain: rain)
            isNew = true
        }
        if field?.width != width || field?.height != height {
            field = try texture(.rg16Float, width, height)
            mist = try texture(.r16Float, width / 4, height / 4)
            isNew = true
        }
        simulation!.rain = rain
        let elapsed = Float(min(max(context.motion - (lastMotion ?? context.motion), 0), 0.1))
        lastMotion = context.motion
        // It has been raining for a while when the window first appears.
        if isNew { simulation!.advance(14, stepsPerSecond: 40) }
        if elapsed > 0 { simulation!.advance(elapsed) }
        guard let field, let mist else { return }

        let drops = simulation!.drops.map {
            Instance(center: $0.position, tail: $0.tail, bend: $0.bend, from: $0.trailStart, front: $0.frontRadius, back: $0.tailRadius, wobble: $0.wobble, seed: $0.seed)
        }
        dropCount = drops.count
        guard !drops.isEmpty, let instances = device.makeBuffer(bytes: drops, length: MemoryLayout<Instance>.stride * drops.count) else { return }
        // Mist returns too slowly for one frame's share to register, so it comes in larger steps.
        owedMist += elapsed / 45
        let grown = owedMist > 0.002 ? owedMist : 0
        owedMist -= grown
        var uniforms = Uniforms(size: context.size, mist: Float(options.number("mist")), light: context.daylight.isDay ? 1 : 0.35, regrow: grown,
                                t: Float(context.motion.truncatingRemainder(dividingBy: 4096)))

        func pass(_ target: any MTLTexture, _ load: MTLLoadAction, _ clear: Double = 0, _ body: (any MTLRenderCommandEncoder) -> Void) throws {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = load
            pass.colorAttachments[0].clearColor = MTLClearColor(red: clear, green: clear, blue: clear, alpha: clear)
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw RenderingError.resourceCreationFailed("water pass") }
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setVertexBuffer(instances, offset: 0, index: 1)
            encoder.setFragmentBuffer(instances, offset: 0, index: 1)
            body(encoder)
            encoder.endEncoding()
        }
        try pass(field, .clear) { encoder in
            encoder.setRenderPipelineState(hills)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: drops.count)
        }
        try pass(mist, isNew ? .clear : .load, 1) { encoder in
            if grown > 0 {
                encoder.setRenderPipelineState(regrow)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            encoder.setRenderPipelineState(wipe)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: drops.count)
        }
        try pass(target, .dontCare) { encoder in
            encoder.setRenderPipelineState(glass)
            encoder.setFragmentTexture(scene, index: 0)
            encoder.setFragmentTexture(field, index: 1)
            encoder.setFragmentTexture(mist, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    private static let shader = """
    struct Drop { float2 center, tail, bend, from; float front, back, wobble, seed; };
    struct Stroke { float4 position [[position]]; float2 at; float2 a [[flat]]; float2 b [[flat]]; float radius [[flat]]; };
    struct Water { float2 size; float mist, light, regrow, t; };
    struct Corner { float4 position [[position]]; float2 at; uint drop [[flat]]; };

    vertex float4 screenVertex(uint i [[vertex_id]]) { float2 p = float2((i << 1) & 2, i & 2); return float4(p * 2 - 1, 0, 1); }

    vertex Corner hillVertex(uint corner [[vertex_id]], uint i [[instance_id]], constant Water &u [[buffer(0)]], constant Drop *drops [[buffer(1)]]) {
        Drop d = drops[i];
        float reach = d.front * 1.62 + length(d.bend);
        float2 low = min(d.center, d.tail) - reach, high = max(d.center, d.tail) + reach;
        Corner out;
        out.at = float2(corner & 1 ? high.x : low.x, corner & 2 ? high.y : low.y);
        out.position = float4(out.at.x / (u.size.x / u.size.y) * 2 - 1, out.at.y * 2 - 1, 0, 1);
        out.drop = i;
        return out;
    }
    /// A stroke from where the drop was to where it is.
    vertex Stroke wipeVertex(uint corner [[vertex_id]], uint i [[instance_id]], constant Water &u [[buffer(0)]], constant Drop *drops [[buffer(1)]]) {
        Drop d = drops[i];
        float reach = d.front * 1.1;
        float2 low = min(d.center, d.from) - reach, high = max(d.center, d.from) + reach;
        Stroke out;
        out.at = float2(corner & 1 ? high.x : low.x, corner & 2 ? high.y : low.y);
        out.position = float4(out.at.x / (u.size.x / u.size.y) * 2 - 1, out.at.y * 2 - 1, 0, 1);
        out.a = d.from; out.b = d.center; out.radius = d.front;
        return out;
    }

    fragment float2 hill(Corner in [[stage_in]], constant Water &u [[buffer(0)]], constant Drop *drops [[buffer(1)]]) {
        Drop d = drops[in.drop];
        float2 axis = d.tail - d.center;
        float h = length(axis);
        float2 along = h > 1e-6 ? axis / h : float2(0, 1), across = float2(along.y, -along.x);
        // One egg from the lowest point of the front to the tip of the tail, so nothing inside it is abrupt: light would bend there.
        float half_ = (d.front + h + d.back) / 2;
        float2 p = in.at - (d.center + along * (half_ - d.front));
        float y = dot(p, along) / (half_ * (1 - d.wobble));
        p -= d.bend * 1.6 * max(1 - y * y, 0.0);  // A curved path curves the drop.
        float width = mix(d.front, d.back, smoothstep(-0.75, 1.15, y)) * (1 + d.wobble), radius = d.front;
        float o = length(float2(dot(p, across) / width, y));
        // The rim catches on the glass, not on the drop, so the outline shifts as the drop passes over it.
        float large = saturate((d.front - 0.0022) * 220);
        float catching = (noise(in.at * 95 + 31) - 0.5) * 0.24 + (noise(in.at * 210 + 7) - 0.5) * 0.05;
        o *= 1 + catching * large * smoothstep(0.35, 1.0, o);
        o /= 1.25;
        float f = max(1 - o * o, 0.0);
        f *= f;
        return float2(f, f * radius);
    }
    fragment float wipe(Stroke in [[stage_in]]) {
        float2 line = in.b - in.a, to = in.at - in.a;
        float along = saturate(dot(to, line) / max(dot(line, line), 1e-9));
        return smoothstep(0.70, 1.08, length(to - line * along) / in.radius);
    }
    fragment float regrow(float4 position [[position]], constant Water &u [[buffer(0)]]) { return u.regrow; }

    constant float edge = 0.1296;  // The field at the rim of a lone drop.
    /// Height of the water, as a part of a sphere that meets the glass at 75 degrees.
    static float surface(float2 s) {
        float r = s.y / max(s.x, 1e-4), d2 = 1.5625 * (1 - sqrt(min(s.x, 1.0)));
        if (s.x <= edge) return 0;
        return r * (sqrt(max(1.0718 - d2, 0.0)) - 0.268);
    }

    fragment float4 glass(float4 position [[position]], constant Water &u [[buffer(0)]],
                          texture2d<float> scene [[texture(0)]], texture2d<float> field [[texture(1)]], texture2d<float> mist [[texture(2)]]) {
        constexpr sampler linear(filter::linear, address::clamp_to_edge);
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::mirrored_repeat);
        float2 uv = position.xy / u.size, texel = 1 / u.size;
        float aspect = u.size.x / u.size.y, pixel = texel.y;
        float2 s = field.sample(linear, uv).rg;

        // The bare glass, misted where no water has run.
        float fog = min(mist.sample(linear, uv).r, 1.0) * u.mist;
        float3 bare = 0;
        if (fog > 0.01) {
            float lod = 1 + fog * 4.2;
            for (int i = 0; i < 9; i++) {
                float r = sqrt((i + 0.5) / 9) * fog * 0.020, a = i * 2.39996 + 0.6;
                bare += scene.sample(smooth, uv + float2(cos(a) / aspect, sin(a)) * r, level(lod)).rgb / 9;
            }
            bare = mix(bare, bare * 0.90 + 0.10 * float3(0.80, 0.86, 0.92) * u.light, fog);
            // Fine beads that condense in the mist, too small to run.
            float2 g = float2(uv.x * aspect, uv.y) * 210;
            int2 cell = int2(floor(g));
            float2 from = fract(g) - 0.5 - (float2(hash(cell), hash(cell + int2(57, 113))) - 0.5) * 0.66;
            float vary = hash(cell + int2(9, 31)), size = 0.05 + 0.27 * vary * vary, d = length(from) / size;
            if (hash(cell + int2(3, 77)) < 0.85 && d < 1) {
                float3 through = scene.sample(smooth, uv - from / size * float2(1 / aspect, 1) * 0.10, level(3.5)).rgb;
                bare = mix(bare, through * (1 - 0.4 * d * d) + 0.10 * u.light * smoothstep(0.6, 0.0, length(from / size - float2(-0.3, -0.4))), smoothstep(1.0, 0.7, d) * fog);
            }
        } else { bare = scene.sample(smooth, uv, level(0)).rgb; }
        // Water just above throws a little shade.
        float above = field.sample(linear, uv - float2(0, 0.0022)).r;
        bare *= 1 - 0.22 * smoothstep(edge * 0.35, edge, above);

        float r = s.y / max(s.x, 1e-4), soft = edge * clamp(pixel * 2.2 / max(r, pixel), 0.05, 0.8);
        float inside = smoothstep(edge - soft, edge + soft, s.x);
        if (inside <= 0) return float4(bare, 1);

        // The slope of the surface, in heights per height.
        float2 e = texel * 1.5;
        float2 slope = float2(surface(field.sample(linear, uv + float2(e.x, 0)).rg) - surface(field.sample(linear, uv - float2(e.x, 0)).rg),
                              surface(field.sample(linear, uv - float2(0, e.y)).rg) - surface(field.sample(linear, uv + float2(0, e.y)).rg)) / (3 * pixel);
        float3 normal = normalize(float3(-slope, 1));
        // Into the water at its curved face, then out through the flat glass behind it.
        float3 ray = refract(float3(0, 0, -1), normal, 1 / 1.33);
        float2 out = ray.xy * 1.33;
        float2 bend = out / sqrt(max(1 - dot(out, out), 0.08)) * 0.46;
        // Each drop is a tiny wide-angle lens, so it needs a small version of the scene.
        float lod = clamp(log2(0.20 / max(r, 0.001)) - 1.1, 0.0, 5.0);
        float2 at = uv + float2(bend.x / aspect, -bend.y);
        float3 water = scene.sample(smooth, at, level(lod)).rgb;
        // Colors part a little toward the rim.
        water.r = mix(water.r, scene.sample(smooth, uv + float2(bend.x / aspect, -bend.y) * 0.97, level(lod)).r, 0.8);
        water.b = mix(water.b, scene.sample(smooth, uv + float2(bend.x / aspect, -bend.y) * 1.03, level(lod)).b, 0.8);

        float glance = 1 - normal.z;
        water *= 1 - 0.62 * smoothstep(0.18, 0.72, glance);  // Light at the rim goes elsewhere.
        // The sky mirrored in the surface, faint head-on and strong at a glance.
        float3 sky = scene.sample(smooth, float2(uv.x + normal.x * 0.3, 0.12 - normal.y * 0.1), level(5)).rgb;
        water += sky * (0.02 + 0.5 * pow(glance, 4.0)) * saturate(normal.y * 0.8 + 0.4);
        // One sharp glint, as bright as the scene allows.
        float shine = pow(saturate(dot(normal, normalize(float3(-0.36, 0.52, 1.35)))), 260.0) * saturate(r * 420);
        water += shine * (0.35 + 0.9 * dot(sky, float3(0.33))) ;
        return float4(mix(bare, water, inside), 1);
    }
    """
}
