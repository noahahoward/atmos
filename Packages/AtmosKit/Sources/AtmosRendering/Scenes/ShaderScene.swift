import AtmosCore
import Metal

/// A scene that is one fragment shader plus a palette.
protocol ShaderDefinition {
    static var id: String { get }
    static var name: String { get }
    /// Palette used until the user picks one.
    static var palette: String { get }
    /// Whether `u.hour` is the hour to light the scene for, rather than the time people read.
    static var followsDaylight: Bool { get }
    static var options: [SceneOption] { get }
    /// Up to four numbers for the shader's `u.p`.
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float>
    /// The body of `float3 scene(float2 p, float aspect, float pixel, constant Uniforms &u)`.
    /// `p` spans 0...aspect across and 0...1 up. To loop without a seam, use `u.t` only as a noise offset times a whole
    /// number, and `u.phase` only inside sin and cos times a whole number.
    static var shader: String { get }
}

extension ShaderDefinition {
    static var followsDaylight: Bool { false }
}

final class ShaderScene<Definition: ShaderDefinition>: BackdropScene {
    static var descriptor: SceneDescriptor {
        SceneDescriptor(id: Definition.id, name: Definition.name, options: [ScenePalette.option(Definition.palette)] + Definition.options + [
            SceneOption("motion", "Motion", .range(0...2), default: .number(1)),
        ] + (Definition.followsDaylight ? [] : [SceneOption("dim", "Dim at night", .toggle, default: .bool(true))]))
    }

    private struct Uniforms {
        var colors: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var p: SIMD4<Float>
        var size: SIMD2<Float>
        var t, phase, hour, brightness: Float
        var look: SIMD2<Float>
    }

    private let pipeline: any MTLRenderPipelineState
    private var lastMotion: Double?
    private var drift = 0.0

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        pipeline = try makePipeline(device: device, source: ShaderLibrary.noise + SceneLoop.shader + """
        static float3 scene(float2 p, float aspect, float pixel, constant Uniforms &u) {
        \(Definition.shader)
        }
        fragment float4 sceneFragment(float4 position [[position]], constant Uniforms &u [[buffer(0)]]) {
            float2 p = float2(position.x, u.size.y - position.y) / u.size.y + u.look;
            float3 color = scene(p, u.size.x / u.size.y, 1 / u.size.y, u) * u.brightness;
            color += (hash(int2(position.xy)) - 0.5) / 255;  // hides banding
            return float4(saturate(color), 1);
        }
        """, fragment: "sceneFragment", pixelFormat: pixelFormat, blended: false)
    }

    func encode(into encoder: any MTLRenderCommandEncoder, context: FrameContext, options: ResolvedOptions) {
        // Integrate speed so that changing it alters the pace, not the position.
        drift += max(context.motion - (lastMotion ?? context.motion), 0) * options.number("motion")
        lastMotion = context.motion
        let loop = drift.truncatingRemainder(dividingBy: SceneLoop.seconds) / SceneLoop.seconds
        let hour = context.daylight.hour
        // Full brightness from mid-morning to late afternoon, easing to 55% overnight.
        let day = min(max(min(hour - 5, 22 - hour) / 3, 0), 1)
        let brightness = Definition.followsDaylight || !options.bool("dim") ? 1 : 0.55 + 0.45 * day * day * (3 - 2 * day)
        let colors = ScenePalette.colors(options.text("palette")).map { SIMD4(Float($0.red), Float($0.green), Float($0.blue), 1) }
        var uniforms = Uniforms(colors: (colors[0], colors[1], colors[2], colors[3], colors[4]), p: Definition.parameters(options), size: context.size,
                                t: Float(loop * 256), phase: Float((loop * SceneLoop.turns).truncatingRemainder(dividingBy: 1) * 2 * .pi),
                                hour: Float(Definition.followsDaylight ? hour : context.localHour), brightness: Float(brightness), look: context.look)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}

/// Every shader scene repeats exactly after this long, which keeps numbers small however long it runs.
enum SceneLoop {
    static let seconds = 6400.0
    /// Whole turns of `phase` in one loop.
    static let turns = 100.0
    static let shader = """
    struct Uniforms { float4 colors[5]; float4 p; float2 size; float t, phase, hour, brightness; float2 look; };

    /// The palette as a continuous strip, 0 to 1.
    static float3 ramp(constant Uniforms &u, float x) {
        x = saturate(x) * 4;
        int i = min(int(x), 3);
        return mix(u.colors[i].rgb, u.colors[i + 1].rgb, smoothstep(0.0, 1.0, x - i));
    }

    """
}

enum ShaderLibrary {
    /// Lattice noise that repeats every 256 units.
    static let noise = """
    static float hash(int2 p) {
        uint2 q = uint2(p & 255);
        uint h = q.x * 374761393u + q.y * 668265263u;
        h = (h ^ (h >> 13)) * 1274126177u;
        return float((h ^ (h >> 16)) & 0xffffffu) / 16777215.0;
    }
    static float noise(float2 p) {
        int2 i = int2(floor(p));
        float2 f = fract(p);
        f = f * f * f * (f * (f * 6 - 15) + 10);
        return mix(mix(hash(i), hash(i + int2(1, 0)), f.x), mix(hash(i + int2(0, 1)), hash(i + int2(1, 1)), f.x), f.y);
    }
    static float fbm(float2 p, int octaves) {
        float sum = 0, amplitude = 0.5;
        for (int i = 0; i < octaves; i++) { sum += amplitude * noise(p); p = p * 2 + float2(37, 17); amplitude *= 0.5; }
        return sum;
    }

    """
}

enum ScenePalette {
    /// Five colors each, from deepest to brightest where that applies.
    private static let all: [(id: String, name: String, colors: [String])] = [
        ("aurora", "Aurora", ["#06121F", "#0E4D5C", "#1FA08A", "#8BE3B4", "#5B5BD6"]),
        ("sunset", "Sunset", ["#1D1030", "#6A2C70", "#D9515E", "#F59A5B", "#FFE0A8"]),
        ("ocean", "Ocean", ["#03122B", "#0A3A66", "#1B77A6", "#6CC4D8", "#E4F5F2"]),
        ("orchid", "Orchid", ["#170F2E", "#4B2A7B", "#9A4FC0", "#E58BC5", "#FFD9E6"]),
        ("earth", "Earth", ["#02060F", "#0B2E59", "#2F6B4F", "#C2B280", "#FFFFFF"]),
        ("graphite", "Graphite", ["#0B0C0F", "#25282E", "#4A4F58", "#8B919B", "#D8DCE2"]),
        ("spectrum", "Spectrum", ["#E5484D", "#F5A524", "#3FB56B", "#3E8BF0", "#9B5DE5"]),
    ]
    static func option(_ initial: String) -> SceneOption {
        SceneOption("palette", "Palette", .choice(all.map { .init($0.id, $0.name) }), default: .text(initial))
    }
    static func colors(_ id: String) -> [RGB] { (all.first { $0.id == id } ?? all[0]).colors.map { RGB(hex: $0)! } }
}
