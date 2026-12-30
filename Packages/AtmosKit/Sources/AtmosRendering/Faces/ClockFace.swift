import AppKit
import AtmosCore

/// The layers of a face, bottom to top. Each is redrawn only when its own content changes.
enum ClockPart: CaseIterable {
    /// Dial, markers and panels.
    case under
    /// The main shapes, such as digits or hands. These become glass when the material is glass.
    case shapes
    /// Fine detail that stays flat for legibility, such as a second hand or the date.
    case over
}

/// A clock or widget drawn with Core Graphics.
protocol ClockFace: Sendable {
    /// Clocks must include every option in `FaceOptions.required`. Widgets need no position.
    var descriptor: SceneDescriptor { get }
    /// Everything that decides how `part` looks at this moment, besides the options. nil leaves the layer out.
    func content(_ part: ClockPart, at moment: Moment, options: ResolvedOptions) -> [String]?
    /// Size in pixels for a display whose shorter side is `reference` pixels.
    func size(at moment: Moment, options: ResolvedOptions, reference: CGFloat) -> CGSize
    func draw(_ part: ClockPart, at moment: Moment, options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext)
    /// What colors the shapes when they are glass.
    func glassTint(_ options: ResolvedOptions) -> RGB
    /// Panels that a widget can take the place of, for a face drawn at `size`, with y pointing up.
    func slots(size: CGSize) -> [FaceSlot]
}

/// A panel in a clock face that can be switched off, leaving room for a widget.
struct FaceSlot {
    let rect: CGRect
    /// The toggle that shows the face's own panel.
    let option: String
    let corner: CGFloat
}

extension ClockFace {
    func slots(size: CGSize) -> [FaceSlot] { [] }
    func glassTint(_ options: ResolvedOptions) -> RGB { options.color("color") }
}

/// A time broken into the parts faces need.
struct Moment {
    let date: Date, hour: Int, minute: Int, second: Int, readings: SystemReadings
    private let calendar: Calendar

    init(_ date: Date, in zone: TimeZone = .current, readings: SystemReadings = SystemReadings()) {
        var calendar = Calendar.current
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        self.calendar = calendar
        self.date = date
        self.readings = readings
        hour = parts.hour ?? 0; minute = parts.minute ?? 0; second = parts.second ?? 0
    }

    // Hand positions in turns, clockwise from the top.
    var hourTurn: Double { (Double(hour % 12) + Double(minute) / 60) / 12 }
    var dayTurn: Double { (Double(hour) + Double(minute) / 60) / 24 }
    var sun: SunTimes { SunTimes(on: date) }
    var isDay: Bool { sun.isDay(hour: dayTurn * 24) }
    var minuteTurn: Double { Double(minute) / 60 }
    var secondTurn: Double { Double(second) / 60 }

    var day: Int { calendar.component(.day, from: date) }
    var weekday: Int { calendar.component(.weekday, from: date) }
    var month: Int { calendar.component(.month, from: date) }
    var week: Int { calendar.component(.weekOfYear, from: date) }
    var dayOfYear: Int { calendar.ordinality(of: .day, in: .year, for: date) ?? 1 }
    /// Moves once a minute, like everything else on a dial.
    var yearProgress: Double {
        let days = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        return (Double(dayOfYear - 1) + dayTurn) / Double(days)
    }
    /// Counts the hourly steps in which the moon is redrawn.
    var moonStep: Int { Int((date.timeIntervalSince1970 / 3600).rounded(.down)) }
    /// 0 at new moon, 0.5 at full. Mean lunar cycle, accurate to within about a day.
    var moonPhase: Double {
        let cycles = (Double(moonStep) * 3600 - 947_182_440) / (29.530588853 * 86400)
        return cycles - cycles.rounded(.down)
    }

    func text(_ style: Date.FormatStyle) -> String {
        var style = style
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    func hourText(_ options: ResolvedOptions) -> String { Self.hourText(hour, options) }
    private static func hourText(_ hour: Int, _ options: ResolvedOptions) -> String {
        let is24: Bool = switch options.text("format") {
        case "24": true
        case "12": false
        default: !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
        }
        return is24 ? String(format: "%02d", hour) : String((hour + 11) % 12 + 1)
    }
    var minuteText: String { String(format: "%02d", minute) }
    /// Another time of day, in the same format.
    func clockText(hour: Int, minute: Int, _ options: ResolvedOptions) -> String { Self.hourText(hour, options) + String(format: ":%02d", minute) }
    func time(_ options: ResolvedOptions) -> String { hourText(options) + ":" + minuteText }
}

/// Options shared by faces, so a choice carries over when the face changes.
enum FaceOptions {
    static let required = ["color", "material", "frost", "depth", "scale", "position"]

    static let color = SceneOption("color", "Color", .color(["#FFFFFF", "#F4E9D8", "#FFC9A3", "#BFD9F2", "#C9E4D0", "#10151C"]), default: .text("#FFFFFF"))
    static let accent = SceneOption("accent", "Accent", .color(["#FF9F43", "#FF5A4F", "#FFD84D", "#5EE0A0", "#5BB8FF", "#C79BFF"]), default: .text("#FF9F43"))
    static let format = SceneOption("format", "Time format", .choice([
        .init("system", "System"), .init("12", "12-hour"), .init("24", "24-hour"),
    ]), default: .text("system"))
    static let seconds = SceneOption("seconds", "Second hand", .toggle, default: .bool(true))
    static let weight = SceneOption("weight", "Weight", .range(0...1), default: .number(0.25))
    static func typeface(_ initial: String) -> SceneOption {
        SceneOption("typeface", "Typeface", .choice([
            .init("expanded", "Expanded"), .init("sans", "Sans"), .init("rounded", "Rounded"), .init("serif", "Serif"), .init("mono", "Mono"),
        ]), default: .text(initial))
    }
    static func plate(_ initial: Bool) -> SceneOption { SceneOption("plate", "Dial background", .toggle, default: .bool(initial)) }
    static let scale = SceneOption("scale", "Size", .range(0.5...2), default: .number(1))
    static let placement = [
        scale,
        SceneOption("position", "Position", .choice([
            .init("top", "Top"), .init("center", "Center"), .init("bottom", "Bottom"),
            .init("bottomLeft", "Bottom left"), .init("bottomRight", "Bottom right"),
        ]), default: .text("center")),
    ]
}

enum Typeface {
    /// The system font only honors these exact weights; anything between them becomes regular.
    private static let weights: [NSFont.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
    static func weight(_ amount: Double) -> NSFont.Weight { weights[Int((amount * Double(weights.count - 1)).rounded())] }

    static func font(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = switch name {
        case "expanded": NSFont.systemFont(ofSize: size, weight: weight, width: .expanded)
        case "compressed": NSFont.systemFont(ofSize: size, weight: weight, width: .compressed)
        default: NSFont.systemFont(ofSize: size, weight: weight)
        }
        let design: NSFontDescriptor.SystemDesign? = switch name {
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

extension RGB {
    func cg(_ alpha: Double = 1) -> CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    /// A soft halo that separates this color from any scene.
    var halo: SIMD4<Float> { SIMD4(SIMD3(repeating: isDark ? 1 : 0), 0.28) }
    var isDark: Bool { 0.2126 * red + 0.7152 * green + 0.0722 * blue < 0.4 }
}
