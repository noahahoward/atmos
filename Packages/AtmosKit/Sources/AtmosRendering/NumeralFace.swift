import AppKit
import AtmosCore

/// Which parts of a face to draw. With a glass material, `shapes` becomes glass and `details` stays flat for legibility.
enum ClockPart { case everything, shapes, details }

/// A clock drawn with Core Graphics. Redrawn only when `content` changes.
protocol ClockFace: Sendable {
    var descriptor: SceneDescriptor { get }
    /// Everything about `date` that is visible with these options.
    func content(date: Date, options: ResolvedOptions) -> [String]
    /// Size in pixels for a display whose shorter side is `reference` pixels.
    func size(content: [String], options: ResolvedOptions, reference: CGFloat) -> CGSize
    func draw(_ part: ClockPart, of content: [String], options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext)
}

/// Large typographic time with a quiet date line.
struct NumeralFace: ClockFace {
    let descriptor = SceneDescriptor(id: "numeral", name: "Numeral", options: [
        SceneOption("typeface", "Typeface", .choice([
            .init("expanded", "Expanded"), .init("sans", "Sans"), .init("rounded", "Rounded"), .init("serif", "Serif"), .init("mono", "Mono"),
        ]), default: .text("expanded")),
        SceneOption("weight", "Weight", .range(0...1), default: .number(0.25)),
        SceneOption("color", "Color", .color(["#FFFFFF", "#F4E9D8", "#FFC9A3", "#BFD9F2", "#C9E4D0", "#10151C"]), default: .text("#FFFFFF")),
    ] + GlassMaterial.options + [
        SceneOption("scale", "Size", .range(0.5...2), default: .number(1)),
        SceneOption("position", "Position", .choice([
            .init("top", "Top"), .init("center", "Center"), .init("bottom", "Bottom"),
            .init("bottomLeft", "Bottom left"), .init("bottomRight", "Bottom right"),
        ]), default: .text("center")),
        SceneOption("format", "Time format", .choice([
            .init("system", "System"), .init("12", "12-hour"), .init("24", "24-hour"),
        ]), default: .text("system")),
        SceneOption("seconds", "Seconds", .toggle, default: .bool(false)),
        SceneOption("date", "Date", .toggle, default: .bool(true)),
        SceneOption("lock", "Show on lock screen", .toggle, default: .bool(true)),
    ])

    /// The system font only honors these exact weights; anything between them becomes regular.
    private static let weights: [NSFont.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]

    func content(date: Date, options: ResolvedOptions) -> [String] {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hour = parts.hour ?? 0
        let is24: Bool = switch options.text("format") {
        case "24": true
        case "12": false
        default: !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
        }
        var time = is24 ? String(format: "%02d", hour) : String((hour + 11) % 12 + 1)
        time += String(format: ":%02d", parts.minute ?? 0)
        if options.bool("seconds") { time += String(format: ":%02d", parts.second ?? 0) }
        guard options.bool("date") else { return [time] }
        return [time, date.formatted(.dateTime.weekday(.wide).month(.wide).day())]
    }

    func size(content: [String], options: ResolvedOptions, reference: CGFloat) -> CGSize {
        let lines = lines(content, options, reference)
        let width = lines.map { CTLineGetTypographicBounds($0.line, nil, nil, nil) }.max() ?? 0
        let padding = reference * 0.03
        return CGSize(width: ceil(width + padding * 2), height: ceil(lines.reduce(0) { $0 + $1.height } + padding * 2))
    }

    func draw(_ part: ClockPart, of content: [String], options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext) {
        let padding = reference * 0.03
        let isDark = { (c: RGB) in 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue < 0.4 }(options.color("color"))
        // Glass casts its own shadow.
        if part != .shapes { context.setShadow(offset: .zero, blur: reference * 0.02, color: CGColor(gray: isDark ? 1 : 0, alpha: 0.28)) }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        var top = size.height - padding
        for (index, (line, height)) in lines(content, options, reference).enumerated() {
            defer { top -= height }
            guard part == .everything || (part == .shapes) == (index == 0) else { continue }
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let x: CGFloat = switch options.text("position") {
            case "bottomLeft": padding
            case "bottomRight": size.width - padding - width
            default: (size.width - width) / 2
            }
            context.textPosition = CGPoint(x: x, y: top - height * 0.80)
            CTLineDraw(line, context)
        }
        context.endTransparencyLayer()
    }

    private func lines(_ content: [String], _ options: ResolvedOptions, _ reference: CGFloat) -> [(line: CTLine, height: CGFloat)] {
        let color = options.color("color")
        let size = reference * 0.17 * options.number("scale")
        return content.enumerated().map { index, text in
            let isTime = index == 0
            let pointSize = isTime ? size : size * 0.155
            let weight = isTime ? Self.weights[Int((options.number("weight") * Double(Self.weights.count - 1)).rounded())] : .medium
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font(options.text("typeface"), pointSize, weight),
                .foregroundColor: CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: isTime ? 1 : 0.82),
                .kern: isTime ? -pointSize * 0.02 : pointSize * 0.01,
            ]
            return (CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), pointSize * (isTime ? 1.0 : 1.35))
        }
    }

    private func font(_ typeface: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = typeface == "expanded" ? NSFont.systemFont(ofSize: size, weight: weight, width: .expanded) : NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign? = switch typeface {
        case "rounded": .rounded
        case "serif": .serif
        case "mono": .monospaced
        default: nil  // Asking for .default would reset the weight to regular.
        }
        // Equal-width digits stop the time from shifting as it ticks.
        let descriptor = (design.flatMap(base.fontDescriptor.withDesign) ?? base.fontDescriptor).addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector]],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}
