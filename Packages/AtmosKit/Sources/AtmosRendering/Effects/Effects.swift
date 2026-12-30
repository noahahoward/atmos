import AtmosCore

enum Effects {
    /// In drawing order: the scene's own air first, then the glass in front of it, then the picture as a whole.
    static let all = [fog, rain, lightning, snow, embers, raindrops, color, vignette, grain]

    private static func amount(_ initial: Double) -> SceneOption { SceneOption("amount", "Amount", .range(0...1), default: .number(initial)) }
    private static let wind = SceneOption("wind", "Wind", .range(-1...1), default: .number(0.2))

    static let fog = Effect("fog", "Fog", options: [amount(0.5), SceneOption("height", "Height", .range(0...1), default: .number(0.6))], color: """
        float2 g = p * float2(1.4, 2.6) - air.look * 0.6;
        float drift = fbm(g + float2(air.t / 8, 0), 4) * 0.7 + fbm(g * 2 + float2(-air.t / 4, 40), 3) * 0.6;
        float low = 1 - smoothstep(a.y * 0.6, a.y + 0.45, p.y);
        // As bright as the scene behind it, so that fog at night stays dark.
        float3 mist = mix(float3(brightness(c)), c, 0.4) * 0.45 + float3(0.40, 0.43, 0.47) * mix(0.30, 1.0, air.light);
        return mix(c, mist, saturate(low * mix(0.35, 1.0, smoothstep(0.30, 0.80, drift)) * a.x * 1.5));
        """) { SIMD4(Float($0.number("amount")), Float($0.number("height")), 0, 0) }

    static let rain = Effect("rain", "Rain", options: [amount(0.5), wind], color: """
        // Overcast: a little darker and grayer.
        c = mix(c, float3(brightness(c)), 0.22 * a.x) * (1 - 0.18 * a.x);
        float light = 0;
        for (int i = 0; i < 4; i++) {
            float near = float(i) / 3, columns = mix(130.0, 34.0, near), rows = mix(5.0, 2.0, near);
            float2 q = p + air.look * mix(0.2, 1.4, near);
            q.x += q.y * a.y * 0.34;
            float x = q.x * columns, column = floor(x);
            float speed = mix(9.0, 6.0, near) + floor(hash(int2(int(column), i * 31)) * 16) / 16;
            float y = q.y * rows + air.t * speed + hash(int2(int(column), 7 + i)) * 64;
            int2 cell = int2(int(column), int(floor(y)) + i * 61);
            if (hash(cell) > mix(0.10, 0.62, a.x)) continue;
            float along = fract(y), length = 0.35 + 0.45 * hash(cell + int2(3, 9));
            float streak = smoothstep(0.0, 0.04, along) * (1 - smoothstep(0.04, length, along));
            float across = abs(fract(x) - mix(0.2, 0.8, hash(cell + int2(19, 2))));
            float width = max(mix(0.035, 0.045, near), columns / air.size.y * 0.8);
            light += streak * (1 - smoothstep(width * 0.3, width, across)) * mix(0.10, 0.26, near);
        }
        return c + (float3(0.72, 0.80, 0.92) * 0.55 + c * 0.6) * light;
        """) { SIMD4(Float($0.number("amount")), Float($0.number("wind")), 0, 0) }

    /// Flashes stay well under three a second, the limit for people with photosensitive epilepsy.
    static let lightning = Effect("lightning", "Lightning", options: [
        SceneOption("often", "How often", .range(0...1), default: .number(0.4)), SceneOption("strength", "Brightness", .range(0...1), default: .number(0.6)),
        SceneOption("bolts", "Bolts", .toggle, default: .bool(true)),
    ], color: """
        float period = mix(32.0, 4.0, a.x) , n = floor(air.t / period);
        int k = int(n);
        float since = air.t - (n + 0.1 + 0.6 * hash(int2(k, 77))) * period;
        if (since < 0 || since > 1.6) return c;
        float flash = exp(-since * 5) * (1 - exp(-since * 60));
        if (air.calm < 0.5) flash += 0.7 * step(0.38, since) * exp(-max(since - 0.38, 0.0) * 6);  // One softer echo.
        float where = mix(0.15, 0.85, hash(int2(k, 5))) * air.size.x / air.size.y;
        float sky = smoothstep(0.0, 1.0, p.y) * exp(-abs(p.x - where) * 0.7);
        c += (float3(0.62, 0.70, 1.0) * 0.45 + c * 0.9) * flash * a.y * (0.18 + 0.82 * sky);
        if (a.z < 0.5) return c;
        float tip = mix(0.35, 0.6, hash(int2(k, 9)));
        if (p.y < tip) return c;
        // A wandering line from the top, and one branch leaving it.
        float seed = hash(int2(k, 13)) * 200, down = 1 - p.y;
        float path = where + (noise(float2(p.y * 4, seed)) - 0.5) * 0.30 + (noise(float2(p.y * 17, seed + 40)) - 0.5) * 0.08 + (noise(float2(p.y * 60, seed + 90)) - 0.5) * 0.022;
        float fork = 0.12 + 0.2 * hash(int2(k, 21)), side = hash(int2(k, 23)) > 0.5 ? 1 : -1;
        float branch = path + side * max(down - fork, 0.0) * 0.75 + (noise(float2(p.y * 40, seed + 150)) - 0.5) * 0.03;
        float taper = smoothstep(tip, tip + 0.12, p.y), life = exp(-since * 7);
        float main = abs(p.x - path), other = down > fork && down < fork + 0.22 ? abs(p.x - branch) : 1;
        float line = (0.0030 / (main + 0.0012)) * taper + (0.0013 / (other + 0.0012)) * (1 - smoothstep(fork + 0.05, fork + 0.22, down));
        return c + float3(0.80, 0.86, 1.0) * min(line, 2.4) * life * a.y * 1.6;
        """) { SIMD4(Float($0.number("often")), Float($0.number("strength")), $0.bool("bolts") ? 1 : 0, 0) }

    static let snow = Effect("snow", "Snow", options: [amount(0.5), wind, SceneOption("size", "Flake size", .range(0...1), default: .number(0.4))], color: """
        float light = 0;
        for (int i = 0; i < 7; i++) {
            float near = float(i) / 6, scale = mix(46.0, 3.4, sqrt(near));
            float2 q = (p + air.look * mix(0.15, 1.8, near)) * scale;
            // Layers move at sixteenths of a cell, so nothing jumps when time wraps.
            float fall = floor(scale * mix(0.05, 0.17, near) * 16) / 16;
            q += float2(-a.y * air.t * fall, air.t * fall + i * 17);
            q.x += 0.22 * sin(q.y * 0.9 + i * 2.1);
            int2 cell = int2(floor(q)) + int2(i * 37, i * 11);
            // Many far flakes and few near ones.
            if (hash(cell) > mix(0.16, 0.95, a.x) * mix(1.0, 0.34, near)) continue;
            float2 at = 0.5 + (hash2(cell + int2(5, 3)) - 0.5) * 0.62;
            at.x += 0.10 * sin(air.t * (0.4 + 0.9 * hash(cell + int2(8, 8))) + hash(cell) * 40);
            float size = mix(0.045, 0.115, a.z) * (0.45 + 1.1 * hash(cell + int2(2, 61))) * mix(1.15, 1.0, near);
            float soft = mix(0.55, 1.0, near);  // The nearest flakes are out of focus.
            light += (1 - smoothstep(size * (1 - soft), size, length(fract(q) - at))) * mix(0.75, 0.50, near) * (0.55 + 0.45 * hash(cell + int2(44, 4)));
        }
        return mix(c, float3(0.93, 0.96, 1.0) * (0.55 + 0.45 * saturate(brightness(c) * 1.4 + air.light)), saturate(light));
        """) { SIMD4(Float($0.number("amount")), Float($0.number("wind")), Float($0.number("size")), 0) }

    static let embers = Effect("embers", "Embers", options: [
        amount(0.4), SceneOption("color", "Color", .color(["#FF8A3C", "#FFD27A", "#8BE36B", "#7FC8FF", "#FF7AB8", "#FFFFFF"]), default: .text("#FF8A3C")),
    ], tint: { $0.color("color") }, color: """
        float3 glow = 0;
        for (int i = 0; i < 4; i++) {
            float near = float(i) / 3, scale = mix(14.0, 5.0, near);
            float2 q = (p + air.look * mix(0.3, 1.5, near)) * scale;
            q += float2(noise(float2(q.y * 0.4, i * 9 + air.t / 16)) * 1.6, -air.t * (0.25 + i / 8.0) + i * 23);
            int2 cell = int2(floor(q)) + int2(i * 29, i * 7);
            float seed = hash(cell);
            if (seed > mix(0.06, 0.6, a.x)) continue;
            float2 at = 0.5 + (hash2(cell + int2(4, 1)) - 0.5) * 0.6;
            float d = length(fract(q) - at), size = 0.035 + 0.05 * hash(cell + int2(7, 7));
            float pulse = 0.55 + 0.45 * sin(air.t * (1 + 2 * hash(cell + int2(1, 2))) + seed * 300);
            // Fades out before the edge of its cell.
            glow += (1 - smoothstep(size * 0.3, size, d) + exp(-d * 11) * 0.35 * (1 - smoothstep(0.1, 0.2, d))) * pulse * mix(0.55, 1.0, near);
        }
        return c + mix(tint, float3(1), 0.15) * glow;
        """) { SIMD4(Float($0.number("amount")), 0, 0, 0) }

    /// Water on a window: still beads, and drops that run down and wipe the mist away.
    static let raindrops = Effect("raindrops", "Raindrops on Glass", options: [amount(0.5), SceneOption("mist", "Misted glass", .range(0...1), default: .number(0.4))], bend: """
        float2 shift = 0;
        float clear = 0;
        // Beads that swell, sit and dry.
        for (int i = 0; i < 2; i++) {
            float2 g = p * (i == 0 ? 26.0 : 13.0) + i * 31;
            int2 cell = int2(floor(g)) + int2(i * 41, 0);
            float age = air.t / 16 + hash(cell) * 16, life = fract(age);
            int2 one = cell + int2(0, int(floor(age)) * 5);
            if (hash(one + int2(9, 4)) > mix(0.20, 0.90, a.x)) continue;
            float2 from = fract(g) - (0.5 + (hash2(one) - 0.5) * 0.5);
            float size = (0.08 + 0.15 * hash(one + int2(2, 2))) * smoothstep(0.0, 0.08, life) * (1 - smoothstep(0.6, 1.0, life));
            float2 on = from / max(size, 0.01);
            float inside = 1 - smoothstep(0.85, 1.0, length(on));
            shift -= on * inside * (i == 0 ? 0.030 : 0.052);
            clear = max(clear, inside);
            // A bright spot at the upper left, and a dark rim below it.
            lens.light += inside * ((1 - smoothstep(0.10, 0.34, length(on - float2(-0.36, 0.42)))) * 0.75 - smoothstep(0.55, 1.0, length(on)) * 0.30);
        }
        // Drops that run, holding and slipping on the way.
        for (int i = 0; i < 2; i++) {
            float columns = i == 0 ? 9 : 5, rows = i == 0 ? 1.5 : 1;
            float2 g = float2(p.x * columns + i * 0.37, p.y * rows);
            int column = int(floor(g.x));
            float run = air.t * (2 + floor(hash(int2(column, i * 3)) * 4)) / 16 + hash(int2(column, 40 + i)) * 8;
            float y = g.y + run;
            int2 cell = int2(column, int(floor(y)) + i * 90);
            if (hash(cell + int2(6, 6)) > mix(0.15, 0.85, a.x)) continue;
            float slip = 0.10 * sin(run * 2 * M_PI_F + hash(cell) * 6);
            float wobble = 0.5 + (hash(cell) - 0.5) * 0.5 + 0.05 * sin(p.y * 34 + hash(cell) * 9) + 0.03 * sin(p.y * 71);
            float2 from = float2((fract(g.x) - wobble) / columns, (fract(y) - 0.3 - slip) / rows);
            float size = (i == 0 ? 0.011 : 0.017) * (0.8 + 0.5 * hash(cell + int2(1, 8)));
            float2 on = from * float2(1, from.y > 0 ? 0.62 : 1.0) / size;
            float inside = 1 - smoothstep(0.85, 1.0, length(on));
            shift -= on * inside * 0.055;
            lens.light += inside * ((1 - smoothstep(0.10, 0.32, length(on - float2(-0.34, 0.40)))) * 0.8 - smoothstep(0.55, 1.0, length(on)) * 0.32);
            // The wiped trail above it.
            float trail = from.y > 0 ? (1 - smoothstep(size * 0.45, size * 0.75, abs(from.x))) * (1 - smoothstep(0.10, 0.42, from.y)) : 0;
            clear = max(clear, max(inside, trail));
        }
        lens.blur = max(lens.blur, a.y * 0.95 * (1 - clear));
        lens.light += 0.10 * a.y * (1 - clear);
        return p + shift;
        """) { SIMD4(Float($0.number("amount")), Float($0.number("mist")), 0, 0) }

    static let color = Effect("color", "Color", options: [
        SceneOption("brightness", "Brightness", .range(-1...1), default: .number(0)), SceneOption("contrast", "Contrast", .range(-1...1), default: .number(0.15)),
        SceneOption("saturation", "Saturation", .range(-1...1), default: .number(0.15)), SceneOption("warmth", "Warmth", .range(-1...1), default: .number(0)),
    ], color: """
        c *= exp2(a.x);
        c = mix(float3(brightness(c)), c, 1 + a.z);
        c = (c - 0.4) * (1 + a.y * (a.y > 0 ? 0.8 : 0.6)) + 0.4;
        return max(c, 0.0) * (1 + a.w * float3(0.22, 0.03, -0.24));
        """) { SIMD4(Float($0.number("brightness")), Float($0.number("contrast")), Float($0.number("saturation")), Float($0.number("warmth"))) }

    static let vignette = Effect("vignette", "Vignette", options: [amount(0.5)], color: """
        float2 d = (p / float2(air.size.x / air.size.y, 1) - 0.5) * float2(1.1, 1);
        return c * (1 - a.x * 0.85 * smoothstep(0.28, 0.80, length(d)));
        """) { SIMD4(Float($0.number("amount")), 0, 0, 0) }

    static let grain = Effect("grain", "Film Grain", options: [amount(0.35)], color: """
        // Grains two thousandths of the height, changing 24 times a second.
        int2 at = int2(floor(p * 720));
        float speck = hash(at * int2(1, 3) + int2(int(air.frame) * 17, int(air.frame) * 29) + (at >> 8) * 7) - 0.5;
        return c + speck * a.x * 0.20 * (0.35 + 0.65 * (1 - brightness(c)));
        """) { SIMD4(Float($0.number("amount")), 0, 0, 0) }
}

/// Moves nearer things more than distant ones as the pointer moves.
enum Parallax {
    static let descriptor = SceneDescriptor(id: "parallax", name: "Parallax", options: [
        SceneOption("strength", "Strength", .range(0...1), default: .number(0.5)),
        SceneOption("faces", "Move the clock and widgets", .toggle, default: .bool(true)),
    ])
    static func options(_ composition: Composition) -> ResolvedOptions? {
        composition.effects.first { $0.sceneID == descriptor.id }.map { descriptor.resolve($0.values) }
    }
}
