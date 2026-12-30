import AtmosCore
import Metal

/// Something drawn over a scene and beneath the clock, such as rain. Any number can be on together.
struct Effect: Sendable {
    let descriptor: SceneDescriptor
    /// Up to four numbers for the shader's `a`.
    let parameters: @Sendable (ResolvedOptions) -> SIMD4<Float>
    /// Color for the shader's `tint`, when the effect has one.
    let tint: (@Sendable (ResolvedOptions) -> RGB)?
    /// The body of `float2 bend(float2 p, float4 a, Air air, thread Lens &lens)`: where to look in the scene instead of at `p`.
    /// `lens.blur` is how much to blur it, 0 to 1, and `lens.light` is light to add. Empty for effects that only add color.
    let bend: String
    /// The body of `float3 color(float3 c, float2 p, float4 a, float3 tint, Air air)`.
    let color: String

    init(_ id: String, _ name: String, options: [SceneOption], tint: (@Sendable (ResolvedOptions) -> RGB)? = nil, bend: String = "", color: String = "return c;",
         parameters: @escaping @Sendable (ResolvedOptions) -> SIMD4<Float>) {
        descriptor = SceneDescriptor(id: id, name: name, options: options)
        self.parameters = parameters; self.tint = tint; self.bend = bend; self.color = color
    }
}

/// Draws all of a look's effects in one pass.
final class EffectLayer {
    private struct Slot { var a = SIMD4<Float>(), tint = SIMD4<Float>() }
    private struct Air { var size: SIMD2<Float>, look: SIMD2<Float>, t: Float, frame: Float, calm: Float, light: Float }

    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private var scene: (any MTLTexture)?

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        var functions = "", bends = "", colors = ""
        for (index, effect) in Effects.all.enumerated() {
            // Off effects cost one comparison, so one shader serves every combination and nothing compiles while choosing.
            if !effect.bend.isEmpty {
                functions += "static float2 bend\(index)(float2 p, float4 a, Air air, thread Lens &lens) {\n\(effect.bend)\n}\n"
                bends += "if (slots[\(index)].tint.w > 0) q = bend\(index)(q, slots[\(index)].a, air, lens);\n"
            }
            functions += "static float3 color\(index)(float3 c, float2 p, float4 a, float3 tint, Air air) {\n\(effect.color)\n}\n"
            colors += "if (slots[\(index)].tint.w > 0) c = color\(index)(c, p, slots[\(index)].a, slots[\(index)].tint.rgb, air);\n"
        }
        pipeline = try makePipeline(device: device, source: ShaderLibrary.noise + """
        /// `t` runs in seconds and repeats after 4096, so speeds in sixteenths wrap without a jump.
        struct Air { float2 size, look; float t, frame, calm, light; };
        struct Slot { float4 a, tint; };
        struct Lens { float blur, light; };
        static float brightness(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
        static float2 hash2(int2 p) { return float2(hash(p), hash(p + int2(57, 113))); }

        """ + functions + """
        fragment float4 effects(float4 position [[position]], constant Air &air [[buffer(0)]], constant Slot *slots [[buffer(1)]], texture2d<float> scene [[texture(0)]]) {
            constexpr sampler smooth(filter::linear, mip_filter::linear, address::mirrored_repeat);
            // As in scenes: 0 to the aspect ratio across, 0 to 1 up.
            float2 p = float2(position.x, air.size.y - position.y) / air.size.y, q = p;
            Lens lens = {0, 0};
            \(bends)
            float3 c = scene.sample(smooth, float2(q.x * air.size.y / air.size.x, 1 - q.y), level(lens.blur * 6)).rgb;
            c += lens.light * (0.35 + 0.65 * c);
            \(colors)
            c += (hash(int2(position.xy)) - 0.5) / 255;
            return float4(saturate(c), 1);
        }
        """, fragment: "effects", pixelFormat: pixelFormat, blended: false)
    }

    /// The effects a look has on, in the order they are drawn.
    static func active(_ composition: Composition) -> [(index: Int, options: ResolvedOptions)] {
        Effects.all.enumerated().compactMap { index, effect in
            composition.effects.first { $0.sceneID == effect.descriptor.id }.map { (index, effect.descriptor.resolve($0.values)) }
        }
    }

    /// Where to draw the scene that effects then change.
    func sceneTexture(like target: any MTLTexture) throws -> any MTLTexture {
        if let scene, scene.width == target.width, scene.height == target.height { return scene }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width, height: target.height, mipmapped: true)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let made = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("effects texture") }
        scene = made
        return made
    }

    func finishScene(_ active: [(index: Int, options: ResolvedOptions)], in buffer: any MTLCommandBuffer) {
        guard let scene, active.contains(where: { !Effects.all[$0.index].bend.isEmpty }), let blit = buffer.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: scene)
        blit.endEncoding()
    }

    func draw(_ active: [(index: Int, options: ResolvedOptions)], context: FrameContext, into encoder: any MTLRenderCommandEncoder) {
        var slots = [Slot](repeating: Slot(), count: Effects.all.count)
        for (index, options) in active {
            let effect = Effects.all[index], tint = effect.tint?(options) ?? RGB(1, 1, 1)
            slots[index] = Slot(a: effect.parameters(options), tint: SIMD4(Float(tint.red), Float(tint.green), Float(tint.blue), 1))
        }
        let t = context.motion.truncatingRemainder(dividingBy: 4096)
        var air = Air(size: context.size, look: context.look, t: Float(t), frame: Float((t * 24).rounded(.down).truncatingRemainder(dividingBy: 251)),
                      calm: context.isCalm ? 1 : 0, light: Float(context.daylight.isDay ? 1 : 0))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&air, length: MemoryLayout<Air>.stride, index: 0)
        encoder.setFragmentBytes(&slots, length: MemoryLayout<Slot>.stride * slots.count, index: 1)
        encoder.setFragmentTexture(scene, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
