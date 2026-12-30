import AppKit
import AtmosCore

enum CalendarWidget {
    static let id = "calendar"
    private static let rows = 3

    private struct Row { let title: String, time: String, color: RGB? }

    private static func showsNames(_ moment: Moment, _ options: ResolvedOptions) -> Bool { !moment.readings.isLocked || options.bool("lockNames") }

    private static func upcoming(_ moment: Moment, _ options: ResolvedOptions) -> [Row]? {
        guard case .events(let events) = moment.readings.calendar else { return nil }
        let showsNames = showsNames(moment, options)
        return events.filter { $0.end > moment.date }.prefix(rows).map { event in
            // Neither the name nor its calendar's color shows while hidden.
            Row(title: showsNames ? (event.title.isEmpty ? "Untitled" : event.title) : "Busy", time: time(event, moment, options), color: showsNames ? event.color : nil)
        }
    }

    private static func time(_ event: CalendarEvent, _ moment: Moment, _ options: ResolvedOptions) -> String {
        let calendar = Calendar.current, today = calendar.startOfDay(for: moment.date), day = calendar.startOfDay(for: event.start)
        let gap = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        let prefix = gap <= 0 ? "" : gap == 1 ? "Tomorrow" : Moment(event.start).text(.dateTime.weekday(.wide))
        if event.isAllDay { return prefix.isEmpty ? "All day" : prefix }
        if event.start <= moment.date { return "Until \(Moment(event.end).time(options))" }
        let hours = "\(Moment(event.start).time(options))–\(Moment(event.end).time(options))"
        return prefix.isEmpty ? hours : "\(prefix), \(hours)"
    }

    private static func message(_ moment: Moment) -> String {
        switch moment.readings.calendar {
        case .notAsked: "Allow access in Atmos"
        case .denied: "No calendar access"
        case .events: "Nothing this week"
        case nil: "Loading…"
        }
    }

    static let widget = Widget(id, "Calendar", extent: CGSize(width: 0.36, height: 0.15), accent: "#FF5A4F", options: [
        SceneOption("lockNames", "Show event names when locked", .toggle, default: .bool(false)), FaceOptions.format,
    ]) { moment, options in
        ["\(moment.dayOfYear)", message(moment)] + (upcoming(moment, options) ?? []).map { "\($0.title)\n\($0.time)\n\($0.color?.hex ?? "")" }
    } draw: { canvas, moment, options in
        let box = canvas.bounds, side = box.height * 0.62
        canvas.text(moment.text(.dateTime.weekday(.abbreviated)).uppercased(), at: CGPoint(x: box.minX, y: box.minY + box.height * 0.92), size: box.height * 0.13, weight: .bold, canvas.accent.cg(), align: .left)
        canvas.text("\(moment.day)", at: CGPoint(x: box.minX, y: box.minY + box.height * 0.60), size: box.height * 0.42, weight: .medium, face: "rounded", canvas.ink.cg(), align: .left)
        let left = box.minX + side + box.height * 0.14, width = box.maxX - left
        guard let events = upcoming(moment, options), !events.isEmpty else {
            let text = message(moment)
            return canvas.text(text, at: CGPoint(x: left, y: box.midY), size: canvas.fitted(text, size: box.height * 0.13, weight: .medium, face: "rounded", width: width), weight: .medium, face: "rounded", canvas.ink.cg(0.75), align: .left)
        }
        let height = box.height / CGFloat(rows), size = box.height * 0.125
        for (index, event) in events.enumerated() {
            let y = box.maxY - height * (CGFloat(index) + 0.5), text = left + box.height * 0.09, room = box.maxX - text
            let bar = CGRect(x: left, y: y - height * 0.39, width: box.height * 0.035, height: height * 0.78)
            canvas.context.setFillColor(event.color?.cg() ?? canvas.ink.cg(0.5))
            canvas.context.addPath(CGPath(roundedRect: bar, cornerWidth: bar.width / 2, cornerHeight: bar.width / 2, transform: nil))
            canvas.context.fillPath()
            canvas.text(canvas.shortened(event.title, size: size, weight: .semibold, face: "rounded", width: room), at: CGPoint(x: text, y: y + height * 0.21), size: size, weight: .semibold, face: "rounded", canvas.ink.cg(), align: .left)
            canvas.text(canvas.shortened(event.time, size: size * 0.86, weight: .medium, face: "rounded", width: room), at: CGPoint(x: text, y: y - height * 0.22), size: size * 0.86, weight: .medium, face: "rounded", canvas.ink.cg(0.68), align: .left)
        }
    }
}
