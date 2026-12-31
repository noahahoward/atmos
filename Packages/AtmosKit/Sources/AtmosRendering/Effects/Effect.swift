import AtmosCore
import Metal

/// Something drawn over a scene and beneath the clock, such as rain. Any number can be on together.
struct Effect: Sendable {
    let descriptor: SceneDescriptor
    /// Up to four numbers for the shader's `a`.
    let parameters: @Sendable (ResolvedOptions) -> SIMD4<Float>
    /// Color for the shader's `tint`, when the effect has one.
    let tint: (@Sendable (ResolvedOptions) -> RGB)?
    /// When it is drawn: in the air behind the window pane, as the pane itself, or over the whole picture.
    enum Stage { case air, glass, picture }
    let stage: Stage
    /// The body of `float3 color(float3 c, float2 p, float4 a, float3 tint, Air air)`.
    let color: String

    init(_ id: String, _ name: String, stage: Stage = .air, options: [SceneOption], tint: (@Sendable (ResolvedOptions) -> RGB)? = nil, color: String = "return c;",
         parameters: @escaping @Sendable (ResolvedOptions) -> SIMD4<Float> = { _ in .zero }) {
        descriptor = SceneDescriptor(id: id, name: name, options: options)
        self.parameters = parameters; self.tint = tint; self.stage = stage; self.color = color
    }
}

/// Draws all of a look's effects: the air in one pass, then water on the glass, then the picture as a whole.
final class EffectLayer {
    typealias Active = [(index: Int, options: ResolvedOptions)]
    private struct Slot { var a = SIMD4<Float>(), tint = SIMD4<Float>() }
    private struct Air { var size: SIMD2<Float>, look: SIMD2<Float>, t: Float, frame: Float, calm: Float, light: Float }

    private let device: any MTLDevice, pixelFormat: MTLPixelFormat
    private let pipeline: any MTLRenderPipelineState
    /// The scene, and what is seen through the glass and from in front of it.
    private var layers: [any MTLTexture] = []
    private var water: WaterLayer?

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        self.pixelFormat = pixelFormat
        var functions = "", colors = ""
        for (index, effect) in Effects.all.enumerated() where effect.stage != .glass {
            // Off effects cost one comparison, so one shader serves every combination and nothing compiles while choosing.
            functions += "static float3 color\(index)(float3 c, float2 p, float4 a, float3 tint, Air air) {\n\(effect.color)\n}\n"
            colors += "if (slots[\(index)].tint.w > 0) c = color\(index)(c, p, slots[\(index)].a, slots[\(index)].tint.rgb, air);\n"
        }
        pipeline = try makePipeline(device: device, source: ShaderLibrary.noise + """
        /// `t` runs in seconds and repeats after 4096, so speeds in sixteenths wrap without a jump.
        struct Air { float2 size, look; float t, frame, calm, light; };
        struct Slot { float4 a, tint; };
        static float brightness(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
        static float2 hash2(int2 p) { return float2(hash(p), hash(p + int2(57, 113))); }

        """ + functions + """
        fragment float4 effects(float4 position [[position]], constant Air &air [[buffer(0)]], constant Slot *slots [[buffer(1)]], texture2d<float> scene [[texture(0)]]) {
            // As in scenes: 0 to the aspect ratio across, 0 to 1 up.
            float2 p = float2(position.x, air.size.y - position.y) / air.size.y;
            float3 c = scene.read(uint2(position.xy)).rgb;
            \(colors)
            c += (hash(int2(position.xy)) - 0.5) / 255;
            return float4(saturate(c), 1);
        }
        """, fragment: "effects", pixelFormat: pixelFormat, blended: false)
    }

    /// The effects a look has on, in the order they are drawn.
    static func active(_ composition: Composition) -> Active {
        Effects.all.enumerated().compactMap { index, effect in
            composition.effects.first { $0.sceneID == effect.descriptor.id }.map { (index, effect.descriptor.resolve($0.values)) }
        }
    }

    private func layer(_ number: Int, like target: any MTLTexture) throws -> any MTLTexture {
        if layers.first.map({ $0.width != target.width || $0.height != target.height }) ?? false { layers = [] }
        while layers.count <= number {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width, height: target.height, mipmapped: true)
            descriptor.usage = [.shaderRead, .renderTarget]
            descriptor.storageMode = .private
            guard let made = device.makeTexture(descriptor: descriptor) else { throw RenderingError.resourceCreationFailed("effects texture") }
            layers.append(made)
        }
        return layers[number]
    }

    /// Where to draw the scene that effects then change.
    func sceneTexture(like target: any MTLTexture) throws -> any MTLTexture { try layer(0, like: target) }

    /// Draws the changed scene into `target`. Call between render passes.
    func draw(_ active: Active, context: FrameContext, target: any MTLTexture, in buffer: any MTLCommandBuffer) throws {
        func at(_ stage: Effect.Stage) -> Active { active.filter { Effects.all[$0.index].stage == stage } }
        guard let glass = at(.glass).first else { return try color(active, context: context, from: layer(0, like: target), to: target, in: buffer) }
        let air = at(.air), picture = at(.picture)
        var behind = try layer(0, like: target)
        if !air.isEmpty {
            let next = try layer(1, like: target)
            try color(air, context: context, from: behind, to: next, in: buffer)
            behind = next
        }
        guard let blit = buffer.makeBlitCommandEncoder() else { throw RenderingError.resourceCreationFailed("effects copy") }
        blit.generateMipmaps(for: behind)
        blit.endEncoding()
        if water == nil { water = try WaterLayer(device: device, pixelFormat: pixelFormat) }
        let front = picture.isEmpty ? target : try layer(2, like: target)
        try water?.draw(glass.options, context: context, scene: behind, target: front, in: buffer)
        if !picture.isEmpty { try color(picture, context: context, from: front, to: target, in: buffer) }
    }

    private func color(_ active: Active, context: FrameContext, from source: any MTLTexture, to target: any MTLTexture, in buffer: any MTLCommandBuffer) throws {
        var slots = [Slot](repeating: Slot(), count: Effects.all.count)
        for (index, options) in active {
            let effect = Effects.all[index], tint = effect.tint?(options) ?? RGB(1, 1, 1)
            slots[index] = Slot(a: effect.parameters(options), tint: SIMD4(Float(tint.red), Float(tint.green), Float(tint.blue), 1))
        }
        let t = context.motion.truncatingRemainder(dividingBy: 4096)
        var air = Air(size: context.size, look: context.look, t: Float(t), frame: Float((t * 24).rounded(.down).truncatingRemainder(dividingBy: 251)),
                      calm: context.isCalm ? 1 : 0, light: Float(context.daylight.isDay ? 1 : 0))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw RenderingError.resourceCreationFailed("effects pass") }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&air, length: MemoryLayout<Air>.stride, index: 0)
        encoder.setFragmentBytes(&slots, length: MemoryLayout<Slot>.stride * slots.count, index: 1)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
