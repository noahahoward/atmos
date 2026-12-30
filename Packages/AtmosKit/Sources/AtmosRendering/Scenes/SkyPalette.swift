import AtmosCore

/// Sky and terrain colors for an hour of the day, blended between hand-picked moments.
struct SkyPalette: Hashable {
    var zenith, horizon, far, near, light: RGB
    var stars: Double

    private init(_ zenith: String, _ horizon: String, _ far: String, _ near: String, _ light: String, stars: Double) {
        func rgb(_ hex: String) -> RGB { RGB(hex: hex)! }
        self.zenith = rgb(zenith); self.horizon = rgb(horizon); self.far = rgb(far); self.near = rgb(near); self.light = rgb(light)
        self.stars = stars
    }

    private static let moments: [(hour: Double, palette: SkyPalette)] = [
        (0, SkyPalette("#050914", "#17233A", "#1B2A42", "#04070E", "#C9D6EA", stars: 1)),
        (4.5, SkyPalette("#081022", "#24304C", "#25334E", "#060A13", "#C9D6EA", stars: 0.85)),
        (6.2, SkyPalette("#2B3F66", "#E9A27E", "#8E7E93", "#161B2B", "#FFD9B0", stars: 0.1)),
        (8.5, SkyPalette("#4F83B5", "#EBD9C3", "#9DB0C0", "#1F3440", "#FFF1D6", stars: 0)),
        (13, SkyPalette("#3B79B8", "#CFE1EA", "#93B0C4", "#1D3A45", "#FFFAEE", stars: 0)),
        (16.8, SkyPalette("#4877A8", "#F0D3A8", "#A3A3AC", "#23313C", "#FFE7BC", stars: 0)),
        (18.8, SkyPalette("#38406F", "#EF8A5C", "#8A6178", "#1A1728", "#FFC08A", stars: 0.05)),
        (20.2, SkyPalette("#141C3C", "#6B4F72", "#40405F", "#0C0E1C", "#D9D3E4", stars: 0.55)),
        (22, SkyPalette("#070C1A", "#1C2844", "#202F4A", "#05080F", "#C9D6EA", stars: 1)),
    ]

    static func at(hour: Double) -> SkyPalette {
        let next = moments.firstIndex { $0.hour > hour } ?? moments.count
        let before = moments[next - 1]
        let after = next < moments.count ? moments[next] : (hour: 24, palette: moments[0].palette)
        let t = (hour - before.hour) / (after.hour - before.hour)
        return before.palette.mixed(with: after.palette, t * t * (3 - 2 * t))
    }

    private func mixed(with other: SkyPalette, _ t: Double) -> SkyPalette {
        var result = self
        result.zenith = zenith.mixed(with: other.zenith, t); result.horizon = horizon.mixed(with: other.horizon, t)
        result.far = far.mixed(with: other.far, t); result.near = near.mixed(with: other.near, t)
        result.light = light.mixed(with: other.light, t); result.stars = stars + (other.stars - stars) * t
        return result
    }

    func graded(_ grade: String) -> SkyPalette {
        func apply(_ transform: (RGB, Double) -> RGB) -> SkyPalette {
            var result = self
            for key in [\SkyPalette.zenith, \.horizon, \.far, \.near, \.light] {
                let color = self[keyPath: key]
                result[keyPath: key] = transform(color, 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue)
            }
            return result
        }
        switch grade {
        case "ember": return apply { $0.mixed(with: RGB(min($1 * 1.35 + 0.03, 1), $1 * 0.78, $1 * 0.58), 0.62) }
        case "glacier": return apply { $0.mixed(with: RGB($1 * 0.72, $1 * 1.02, min($1 * 1.22 + 0.03, 1)), 0.62) }
        case "graphite": return apply { RGB($1, $1, $1).mixed(with: $0, 0.06) }
        default: return self
        }
    }
}
