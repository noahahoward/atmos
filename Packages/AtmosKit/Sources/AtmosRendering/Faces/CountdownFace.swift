import AppKit
import AtmosCore

/// Time left until a chosen moment, or time since it once it has passed.
enum CountdownFace {
    /// The gap between now and the target, in calendar days so that clock changes do not skew it.
    struct Gap: Equatable {
        let days: Int, hours: Int, minutes: Int, seconds: Int, isPast: Bool

        init(from now: Date, to target: Date, calendar: Calendar = .current) {
            // Whole seconds, so the count turns over together with the clock.
            let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            isPast = target <= now
            let parts = calendar.dateComponents([.day, .hour, .minute, .second], from: min(now, target), to: max(now, target))
            days = parts.day ?? 0; hours = parts.hour ?? 0; minutes = parts.minute ?? 0; seconds = parts.second ?? 0
        }
    }

    /// The chosen moment, or the coming New Year until one is chosen.
    static func target(_ options: ResolvedOptions, now: Date) -> Date {
        if let chosen = SceneOption.date(from: options.text("target")) { return chosen }
        let calendar = Calendar(identifier: .gregorian)
        return calendar.date(from: DateComponents(year: calendar.component(.year, from: now) + 1)) ?? now
    }

    static func headline(_ gap: Gap, seconds: Bool) -> String {
        if gap.days > 0 { return gap.days.formatted(.number.grouping(.never)) }
        return seconds ? String(format: "%d:%02d:%02d", gap.hours, gap.minutes, gap.seconds) : String(format: "%d:%02d", gap.hours, gap.minutes)
    }

    static func detail(_ gap: Gap, seconds: Bool) -> String {
        let direction = gap.isPast ? "since" : "until"
        guard gap.days > 0 else { return direction }
        let rest = seconds ? String(format: "%02d:%02d:%02d", gap.hours, gap.minutes, gap.seconds) : "\(gap.hours) h \(gap.minutes) min"
        return "\(gap.days == 1 ? "day" : "days") and \(rest) \(direction)"
    }

    private static func title(_ options: ResolvedOptions, _ target: Date) -> String {
        let name = options.text("title").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return SceneOption.date(from: options.text("target")) == nil ? "New Year" : target.formatted(.dateTime.month(.wide).day().year())
    }

    static let face = DrawnFace("countdown", "Countdown", options: [
        SceneOption("target", "Date", .date, default: .text("")),
        SceneOption("title", "Name", .text(limit: 40), default: .text("")),
        FaceOptions.typeface("rounded"), SceneOption("weight", "Weight", .range(0...1), default: .number(0.625)),
        SceneOption("seconds", "Seconds", .toggle, default: .bool(true)),
        SceneOption("now", "Current time", .toggle, default: .bool(true)), FaceOptions.format,
    ], extent: CGSize(width: 0.92, height: 0.56)) { part, moment, options in
        let target = target(options, now: moment.date), gap = Gap(from: moment.date, to: target), seconds = options.bool("seconds")
        return switch part {
        case .under: nil
        case .shapes: [headline(gap, seconds: seconds)]
        case .over: [detail(gap, seconds: seconds), title(options, target), options.bool("now") ? moment.time(options) : ""]
        }
    } draw: { part, canvas, moment, options in
        let target = target(options, now: moment.date), gap = Gap(from: moment.date, to: target), seconds = options.bool("seconds")
        let box = canvas.bounds, face = options.text("typeface")
        func y(_ share: Double) -> CGPoint { CGPoint(x: box.midX, y: box.minY + box.height * share) }
        if part == .shapes {
            let text = headline(gap, seconds: seconds), weight = Typeface.weight(options.number("weight"))
            // Measured with zeros, so the size stays put as digits change.
            let widest = String(text.map { $0.isNumber ? "0" : $0 })
            let size = canvas.fitted(widest, size: box.height * 0.62, weight: weight, face: face, width: box.width * 0.98)
            return canvas.text(text, at: y(0.60), size: size, weight: weight, face: face, canvas.ink.cg())
        }
        func row(_ text: String, _ share: Double, _ size: Double, _ weight: NSFont.Weight, _ color: CGColor) {
            canvas.text(text, at: y(share), size: canvas.fitted(text, size: box.height * size, weight: weight, face: face, width: box.width * 0.98), weight: weight, face: face, color)
        }
        row(detail(gap, seconds: seconds), 0.235, 0.075, .medium, canvas.ink.cg(0.85))
        row(title(options, target), 0.105, 0.105, .semibold, canvas.accent.cg())
        if options.bool("now") { row(moment.time(options), 0.955, 0.075, .semibold, canvas.ink.cg(0.7)) }
    }
}
