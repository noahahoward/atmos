import AtmosCore

/// Slow folds of light, like draped fabric.
enum Silk: ShaderDefinition {
    static let id = "silk", name = "Silk", palette = "orchid"
    static let options = [
        SceneOption("folds", "Folds", .range(0...1), default: .number(0.45)),
        SceneOption("sheen", "Sheen", .range(0...1), default: .number(0.5)),
    ]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("folds")), Float(options.number("sheen")), 0, 0) }
    static let shader = """
    float2 warp = float2(fbm(p * 0.75 + float2(u.t, 3), 2), fbm(p * 0.75 + float2(41, u.t), 2)) - 0.375;
    // Folds hang along one diagonal; the warp gathers and releases them.
    float along = p.y * 0.9 + p.x * 0.42 + warp.x * 1.9;
    float s1 = along * mix(7.0, 24.0, u.p.x) + warp.y * 9 + sin(u.phase) * 0.6;
    float fold = 0.5 + 0.5 * sin(s1 + 0.55 * sin(s1 * 0.5 + 1));
    float tone = 0.27 + 0.40 * fold + (noise(p * 0.9 + float2(u.t, 70)) - 0.5) * 0.55;
    float3 color = ramp(u, saturate(tone) * 0.82) * mix(0.66, 1.0, smoothstep(0.0, 0.85, fold));
    color += u.colors[4].rgb * (pow(fold, 9.0) * 0.16 + pow(fold, 40.0) * 0.30) * u.p.y;
    return color;
    """
}

/// Color that rises like water through each hour. The next hour starts over in the next color.
///
/// Swells roll through the whole picture, above and below the surface, so something moves at every minute of the hour.
enum Tide: ShaderDefinition {
    static let id = "tide", name = "Tide", palette = "sunset"
    static let options = [SceneOption("waves", "Waves", .range(0...1), default: .number(0.5))]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("waves")), 0, 0, 0) }
    static let shader = """
    int hour = int(floor(u.hour));
    float3 water = u.colors[hour % 5].rgb, air = u.colors[(hour + 4) % 5].rgb;
    float height = mix(0.026, 0.060, u.p.x);
    // Swells, one behind the other from top to bottom. What the last hour left is water too, so both sides share them
    // and the change of color at the full hour is seamless.
    float shade = 1.06, glow = 0;
    const int swells = 8;
    for (int i = 0; i < swells; i++) {
        float k = i, direction = i % 2 == 0 ? 1 : -1;
        float wave = sin(p.x * (1.7 + 0.45 * k) + direction * u.phase * (3 + i % 3) + k * 1.9)
                   + 0.55 * sin(p.x * (3.9 - 0.3 * k) - direction * u.phase * (4 + i % 4) + k * 0.7);
        float crest = 1.02 - k * 0.138 + wave * height * 0.75 + 0.028 * sin(u.phase * (3 + i % 2) + k * 2.4);
        float below = crest - p.y;
        shade *= mix(1.0, 0.90, smoothstep(-pixel * 1.5, pixel * 1.5, below));
        glow += smoothstep(-pixel * 1.5, pixel * 1.5, below) * exp(-max(below, 0.0) * 22);  // Light along each crest.
    }
    float3 body = float3(shade) + glow * 0.12;
    // Beyond both edges at the ends of the hour.
    float level = mix(-0.20, 1.12, fract(u.hour));
    float3 color = air * body + 0.02;
    for (int i = 0; i < 4; i++) {
        float k = 3 - i;
        float wave = sin(p.x * (2.6 + 0.7 * k) + u.phase * (2 + i) + k * 2.1) + 0.5 * sin(p.x * (5.3 - 0.6 * k) - u.phase * (3 + i) + k);
        float surface = level + k * 0.038 + wave * height * (0.45 + 0.17 * k);
        float inside = smoothstep(-pixel * 1.5, pixel * 1.5, surface - p.y);
        color = mix(color, water * body + 0.02, inside * (i == 3 ? 1.0 : 0.30 + 0.12 * i));
    }
    return color;
    """
}

/// Mirrored color, turning slowly.
enum Prism: ShaderDefinition {
    static let id = "prism", name = "Prism", palette = "aurora"
    static let options = [
        SceneOption("mirrors", "Mirrors", .range(3...12), default: .number(6)),
        SceneOption("zoom", "Zoom", .range(0...1), default: .number(0.4)),
    ]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("mirrors").rounded()), Float(options.number("zoom")), 0, 0) }
    static let shader = """
    float2 d = p - float2(aspect * 0.5, 0.5);
    float r = length(d), wedge = M_PI_F / u.p.x;
    float a = atan2(d.y, d.x) + M_PI_F;
    a = abs(fmod(a, 2 * wedge) - wedge);
    float2 q = float2(cos(a), sin(a)) * r * mix(4.2, 1.4, u.p.y);
    float2 orbit = float2(cos(u.phase), sin(u.phase)) * 0.8 + 20;
    float2 warp = float2(noise(q * 1.4 + orbit), noise(q * 1.4 + orbit.yx + 9));
    float v = fbm(q + warp * 1.7 + orbit, 3);
    float facet = abs(fract(v * 5) - 0.5) * 2;
    float3 color = ramp(u, saturate((v - 0.2) * 1.7 + (warp.x - 0.5) * 0.35));
    color *= 0.62 + 0.36 * smoothstep(0.0, 1.0, facet);
    return color * (1 - 0.45 * smoothstep(0.45, 1.05, r));
    """
}

/// Soft pools of color that drift into one another.
enum Glow: ShaderDefinition {
    static let id = "glow", name = "Glow", palette = "orchid"
    static let options = [SceneOption("softness", "Softness", .range(0...1), default: .number(0.6))]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("softness")), 0, 0, 0) }
    static let shader = """
    p += (float2(noise(p * 1.5 + float2(u.t, 0)), noise(p * 1.5 + float2(50, u.t))) - 0.5) * 0.35;
    float power = mix(5.5, 2.2, u.p.x), total = 0;
    float3 color = 0;
    for (int i = 0; i < 5; i++) {
        float n = i;
        float2 center = float2(0.5 + 0.42 * sin(u.phase * (1 + i % 2) + n * 2.4), 0.5 + 0.42 * cos(u.phase * (1 + (i + 1) % 2) + n * 1.7));
        float weight = 1 / (pow(length(p - center * float2(aspect, 1)), power) + 0.004) * (i == 0 ? 0.35 : 1.0);
        color += u.colors[i].rgb * u.colors[i].rgb * weight;  // Mixing squared values keeps blends from going muddy.
        total += weight;
    }
    return sqrt(color / total);
    """
}

/// Fine glowing lines that sway together.
enum Threads: ShaderDefinition {
    static let id = "threads", name = "Threads", palette = "spectrum"
    static let options = [
        SceneOption("spread", "Spread", .range(0...1), default: .number(0.5)),
        SceneOption("glow", "Glow", .range(0...1), default: .number(0.4)),
    ]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("spread")), Float(options.number("glow")), 0, 0) }
    static let shader = """
    float3 color = mix(float3(0.012, 0.014, 0.024), float3(0.030, 0.034, 0.055), p.y);
    const int count = 26;
    for (int i = 0; i < count; i++) {
        float n = float(i) / float(count - 1);
        float sway = noise(float2(p.x * 1.15 + u.t, n * 1.6)) - 0.5;
        float twist = sin(p.x * 1.7 + u.phase * 2 + n * 2.6);
        float y = 0.5 + sway * 0.75 + (n - 0.5) * mix(0.12, 0.85, u.p.x) * (0.55 + 0.45 * twist);
        float distance = abs(p.y - y);
        float core = 1 - smoothstep(pixel * 0.8, pixel * 2.6, distance);
        color += ramp(u, n) * (core * 0.75 + exp(-distance * 75) * 0.32 * u.p.y);
    }
    return color;
    """
}

/// Out-of-focus lights rising slowly.
enum Orbs: ShaderDefinition {
    static let id = "orbs", name = "Orbs", palette = "ocean"
    static let options = [
        SceneOption("amount", "Amount", .range(0...1), default: .number(0.5)),
        SceneOption("size", "Orb size", .range(0...1), default: .number(0.5)),
    ]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("amount")), Float(options.number("size")), 0, 0) }
    static let shader = """
    float3 color = mix(u.colors[0].rgb * 0.8, u.colors[1].rgb * 0.75, smoothstep(0.0, 1.2, 1.1 - p.y + 0.3 * sin(p.x * 1.3 + u.phase)));
    for (int layer = 0; layer < 3; layer++) {
        float2 g = (p + u.look * (1.5 - layer)) * (2.0 + 1.6 * layer) + float2(layer * 17, layer * 29 - u.t * (1 + layer));
        int2 cell = int2(floor(g));
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            int2 c = cell + int2(x, y);
            float seed = hash(c + int2(layer * 7, 3));
            if (seed > 0.15 + 0.75 * u.p.x) continue;
            float2 center = float2(c) + 0.5 + (float2(hash(c + int2(11, 5)), hash(c + int2(2, 19))) - 0.5) * 0.7;
            center.x += 0.12 * sin(u.phase * (1 + (c.x & 1)) + seed * 40);
            float radius = mix(0.14, 0.62, u.p.y) * (0.55 + 0.6 * hash(c + int2(31, 8)));
            float d = length(g - center), blur = 0.05 + 0.05 * (2 - layer);
            float disc = 1 - smoothstep(radius - blur, radius + blur, d);
            float rim = smoothstep(radius * 0.55, radius, d) * disc;
            float pulse = 0.75 + 0.25 * sin(u.phase * 3 + seed * 90);
            color += ramp(u, 0.35 + 0.65 * hash(c + int2(4, 44))) * (disc * 0.16 + rim * 0.12) * pulse;
        }
    }
    return color;
    """
}

/// A planet from orbit. The sun follows the real time of day.
enum Planet: ShaderDefinition {
    static let id = "planet", name = "Planet", palette = "earth", followsDaylight = true
    static let options = [
        SceneOption("clouds", "Clouds", .range(0...1), default: .number(0.5)),
        SceneOption("lights", "City lights", .toggle, default: .bool(true)),
    ]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("clouds")), options.bool("lights") ? 1 : 0, 0, 0) }
    static let shader = """
    const float radius = 1.12;
    float2 d = p - float2(aspect * 0.5, -0.58);
    float r = length(d), angle = (u.hour - 12) / 24 * 2 * M_PI_F;
    // Overhead at noon, low at the sides at dawn and dusk, behind the planet at night.
    float3 sun = normalize(float3(sin(angle) * 0.95, 0.35 + 0.35 * cos(angle), cos(angle) + 0.12));
    float3 color = float3(0.004, 0.006, 0.013);

    float2 grid = (p - u.look * 0.7) * 130;  // Stars are far away.
    int2 cell = int2(floor(grid));
    float seed = hash(cell);
    if (seed > 0.975) {
        float2 center = 0.25 + 0.5 * float2(hash(cell + int2(91, 7)), hash(cell + int2(13, 57)));
        color += (1 - smoothstep(0.03, 0.12, length(fract(grid) - center))) * (0.35 + 0.65 * hash(cell + int2(3, 5)));
    }

    float2 limb = d / max(r, 0.001);
    float facing = saturate(dot(normalize(float3(limb, 0.25)), sun) * 0.8 + 0.25);
    float3 air = mix(float3(0.25, 0.52, 1.0), u.colors[3].rgb, 0.18);
    color += air * exp(-max(r - radius, 0.0) * 26) * facing * 0.85 * step(radius, r);

    float inside = smoothstep(pixel * 1.5, -pixel * 1.5, r - radius);
    if (inside > 0) {
        float3 n = float3(d / radius, 0);
        n.z = sqrt(max(1 - dot(n.xy, n.xy), 0.0));
        // Tip the planet toward us so the pole stays out of view.
        float3 g = float3(n.x, n.y * 0.42 - n.z * 0.907, n.y * 0.907 + n.z * 0.42);
        float2 map = float2(atan2(g.x, g.z) * 2.9 + 60, asin(clamp(g.y, -1.0, 1.0)) * 3.4 + 30);
        float2 turned = map + float2(u.t, 0);
        float land = fbm(turned, 7), coast = smoothstep(0.50, 0.53, land);
        float3 ground = mix(u.colors[2].rgb, u.colors[3].rgb, smoothstep(0.54, 0.70, land + 0.12 * (noise(turned * 7) - 0.5)));
        float3 sea = u.colors[1].rgb * mix(0.75, 1.25, smoothstep(0.30, 0.50, land));
        float day = smoothstep(-0.12, 0.30, dot(n, sun));
        float3 surface = mix(sea, ground, coast);
        float glint = pow(saturate(dot(reflect(-sun, n), float3(0, 0, 1))), 28.0) * (1 - coast) * 0.5;
        float swirl = fbm(turned * 3 + float2(fbm(turned * 2 + 11, 4), fbm(turned * 2 + 50, 4)) * 3.2 + float2(u.t, 0), 5);
        float cloud = smoothstep(0.66 - 0.32 * u.p.x, 0.86 - 0.24 * u.p.x, swirl);
        surface = mix(surface + glint, u.colors[4].rgb * 0.95, cloud * 0.88);
        float3 lit = surface * day * mix(0.55, 1.0, n.z);
        float towns = smoothstep(0.66, 0.95, noise(turned * 90)) * smoothstep(0.45, 0.75, noise(turned * 6 + 7) * 0.7 + noise(turned * 21) * 0.4) * coast * (1 - cloud * 0.8);
        lit += float3(1.0, 0.72, 0.36) * towns * (1 - day) * u.p.y * 0.9;
        lit += surface * 0.018;
        lit += air * pow(1 - n.z, 3.0) * facing * 0.75;
        color = mix(color, lit, inside);
    }
    return color;
    """
}

/// Rings of brushed metal, each turning the light its own way.
enum Sunray: ShaderDefinition {
    static let id = "sunray", name = "Sunray", palette = "graphite"
    static let options = [
        SceneOption("rings", "Rings", .range(1...16), default: .number(7)),
        SceneOption("polish", "Polish", .range(0...1), default: .number(0.45)),
    ]
    static func parameters(_ options: ResolvedOptions) -> SIMD4<Float> { SIMD4(Float(options.number("rings").rounded()), Float(options.number("polish")), 0, 0) }
    static let shader = """
    float2 d = p - float2(aspect * 0.5, 0.5);
    float r = length(d), a = atan2(d.y, d.x), reach = 0.5 * length(float2(aspect, 1));
    float x = r / reach * u.p.x, ring = floor(x), across = fract(x), edge = pixel / reach * u.p.x;
    // Brushing catches light along two opposite rays. Neighboring rings turn in opposite directions.
    float direction = int(ring) % 2 == 0 ? 1 : -1;
    float ray = a - direction * u.phase * (1 + int(ring) % 3) - ring * 0.83 + 0.35 * sin(u.phase + ring);
    float grain = (noise(float2(r * 420, ring * 7)) - 0.5) * 0.22 + (noise(float2(r * 1300, 40)) - 0.5) * 0.12;
    float facing = abs(cos(ray + grain * 0.5));
    float shine = pow(facing, mix(3.0, 26.0, u.p.y)), wide = pow(facing, 1.6);
    float tone = 0.10 + 0.42 * wide + 0.10 * grain + 0.08 * hash(int2(int(ring), 9));
    float3 color = ramp(u, tone) + u.colors[4].rgb * shine * mix(0.22, 0.50, u.p.y);
    // A beveled step between rings: a bright lip, then a thin shadow.
    float width = max(0.05, edge * 2);
    color *= 1 - 0.55 * (1 - smoothstep(0.0, width, across)) * step(0.5, ring);
    color += u.colors[4].rgb * 0.16 * smoothstep(1 - width, 1.0, across) * wide;
    return color * mix(1.0, 0.72, smoothstep(0.2, 1.0, r / reach));
    """
}
