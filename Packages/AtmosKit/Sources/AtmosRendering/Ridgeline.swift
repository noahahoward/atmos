import AtmosCore
import Foundation
import Metal

/// Layered mountains under a sky that follows the time of day.
final class Ridgeline: BackdropScene {
    static let descriptor = SceneDescriptor(id: "ridgeline", name: "Ridgeline", options: [
        SceneOption("time", "Time of day", .choice([
            .init("live", "Follow the clock"), .init("dawn", "Dawn"), .init("day", "Day"), .init("dusk", "Dusk"), .init("night", "Night"),
        ]), default: .text("live")),
        SceneOption("grade", "Color", .choice([
            .init("natural", "Natural"), .init("ember", "Ember"), .init("glacier", "Glacier"), .init("graphite", "Graphite"),
        ]), default: .text("natural")),
        SceneOption("mist", "Mist", .range(0...1), default: .number(0.55)),
        SceneOption("motion", "Motion", .range(0...2), default: .number(1)),
    ])

    private struct Uniforms {
        var zenith, horizon, far, near, light: SIMD4<Float>
        var body: SIMD4<Float>  // x, y, radius, glow
        var size: SIMD2<Float>
        var drift: SIMD2<Float>
        var stars, mist, twinkle, isDay: Float
    }

    private let pipeline: any MTLRenderPipelineState
    private var lastMotion: Double?
    private var drift = 0.0

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        pipeline = try makePipeline(device: device, source: Self.shader, fragment: "ridgeline", pixelFormat: pixelFormat, blended: false)
    }

    func encode(into encoder: any MTLRenderCommandEncoder, context: FrameContext, options: ResolvedOptions) {
        // Integrate speed so that changing it alters the pace, not the position.
        drift += max(context.motion - (lastMotion ?? context.motion), 0) * options.number("motion")
        lastMotion = context.motion
        let presets = ["dawn": 6.4, "day": 12.0, "dusk": 18.7, "night": 23.0]
        let daylight = presets[options.text("time")].map(DaylightClock.init(hour:)) ?? context.daylight
        let palette = SkyPalette.at(hour: daylight.hour).graded(options.text("grade"))
        func vector(_ color: RGB) -> SIMD4<Float> { SIMD4(Float(color.red), Float(color.green), Float(color.blue), 1) }
        // The noise lattice repeats every 256 units, so wrapping there is seamless and keeps precision.
        func wrapped(_ speed: Double) -> Float { Float((drift * speed).truncatingRemainder(dividingBy: 256)) }
        var uniforms = Uniforms(
            zenith: vector(palette.zenith), horizon: vector(palette.horizon), far: vector(palette.far),
            near: vector(palette.near), light: vector(palette.light),
            body: SIMD4(Float(0.16 + 0.68 * daylight.arc), Float(0.44 + 0.40 * sin(.pi * daylight.arc)),
                        daylight.isDay ? 0.026 : 0.019, daylight.isDay ? 1 : 0.35),
            size: context.size, drift: SIMD2(wrapped(0.035), wrapped(0.021)),
            stars: Float(palette.stars), mist: Float(options.number("mist")),
            twinkle: Float((drift * 0.6).truncatingRemainder(dividingBy: 2 * .pi)), isDay: daylight.isDay ? 1 : 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private static let shader = """
    struct Uniforms {
        float4 zenith, horizon, far, near, light, body;
        float2 size, drift;
        float stars, mist, twinkle, isDay;
    };

    // Lattice noise that repeats every 256 units.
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
    static float ridgeHeight(float x, float depth, float layer) {
        float frequency = mix(2.6, 1.3, depth);
        float broad = fbm(float2(x * frequency + layer * 19.7, layer * 7.3), 3);
        float crag = 1 - abs(2 * fbm(float2(x * frequency * 3 + layer * 41.1, layer * 3.1 + 60), 5) - 1);
        return mix(0.40, 0.02, depth) + broad * mix(0.16, 0.27, depth) + crag * mix(0.045, 0.06, depth);
    }

    fragment float4 ridgeline(float4 position [[position]], constant Uniforms &u [[buffer(0)]]) {
        float aspect = u.size.x / u.size.y;
        float2 uv = float2(position.x / u.size.x, 1 - position.y / u.size.y);
        float2 p = float2(uv.x * aspect, uv.y);
        float pixel = 1 / u.size.y;

        float3 color = mix(u.horizon.rgb, u.zenith.rgb, smoothstep(0.26, 1.0, uv.y));

        float2 grid = p * 150;
        int2 cell = int2(floor(grid));
        float seed = hash(cell);
        if (u.stars > 0 && seed > 0.978) {
            float2 center = 0.25 + 0.5 * float2(hash(cell + int2(91, 7)), hash(cell + int2(13, 57)));
            float size = mix(0.05, 0.13, hash(cell + int2(3, 5)));
            float spark = 1 - smoothstep(size * 0.35, size, length(fract(grid) - center));
            float pulse = 0.8 + 0.2 * sin(u.twinkle * floor(1 + 3 * hash(cell + int2(5, 1))) + seed * 700);
            color += spark * pulse * u.stars * smoothstep(0.38, 0.75, uv.y) * 0.85;
        }

        float2 body = float2(u.body.x * aspect, u.body.y);
        float distance = length(p - body);
        float halo = exp(-distance * 5.5) * 0.42 + exp(-distance * 22.0) * 0.35;
        color += u.light.rgb * halo * u.body.w * (1 - color * 0.7);
        float disc = 1 - smoothstep(u.body.z - 1.5 * pixel, u.body.z + 1.5 * pixel, distance);
        float shade = u.isDay > 0.5 ? 1.0 : 0.80 + 0.20 * noise(p * 90);
        color = mix(color, u.light.rgb * shade, disc);

        float cirrus = fbm(float2(p.x * 1.6 + u.drift.y, p.y * 7), 4);
        color = mix(color, mix(u.horizon.rgb, u.light.rgb, 0.45),
                    smoothstep(0.48, 0.82, cirrus) * 0.30 * smoothstep(0.35, 0.6, uv.y) * (1 - u.stars * 0.8));

        const int layers = 6;
        for (int i = 0; i < layers; i++) {
            float depth = float(i) / float(layers - 1);
            float height = ridgeHeight(p.x, depth, float(i));
            float inside = smoothstep(-pixel, pixel, height - uv.y);
            if (inside <= 0) continue;
            float below = height - uv.y;
            float3 rock = mix(mix(u.horizon.rgb, u.far.rgb, 0.55), u.near.rgb, pow(depth, 0.85));
            float lit = exp(-below * 55) * exp(-abs(p.x - body.x) * 1.6) * u.body.w;
            rock += u.light.rgb * lit * 0.16 * (1 - depth * 0.6);
            float drift = fbm(float2(p.x * 2.2 + u.drift.x * (1 + floor(depth * 3)) + float(i) * 11, uv.y * 7 + float(i) * 5), 4);
            float fog = smoothstep(0.0, 0.20, below) * smoothstep(0.18, 0.72, drift) * u.mist * mix(1.0, 0.42, depth);
            rock = mix(rock, mix(u.horizon.rgb, u.far.rgb, 0.35), saturate(fog));
            color = mix(color, rock, inside);
        }

        color *= 1 - 0.16 * smoothstep(0.55, 1.15, length((uv - 0.5) * float2(1.15, 1)));
        color += (hash(int2(position.xy)) - 0.5) / 255;  // hides banding
        return float4(saturate(color), 1);
    }
    """
}
