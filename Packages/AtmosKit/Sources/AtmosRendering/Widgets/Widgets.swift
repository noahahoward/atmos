import AppKit
import AtmosCore

enum Widgets {
    static let all: [Widget] = [battery, worldClock, month, CalendarWidget.widget, sun, WeatherWidgets.current, WeatherWidgets.forecast]

    static let battery = Widget("battery", "Battery", accent: "#5EE0A0") { moment, _ in
        guard let battery = moment.readings.battery else { return ["none"] }
        return ["\(battery.percent)", batteryStatus(battery)]
    } draw: { canvas, moment, _ in
        let box = canvas.bounds, ring = canvas.dial(at: CGPoint(x: box.midX, y: box.midY + box.height * 0.10), radius: box.height * 0.40)
        ring.arc(from: 0, to: 1, at: 0.88, width: 0.17, canvas.ink.cg(0.18))
        guard let battery = moment.readings.battery else {
            bolt(ring, at: ring.center, height: ring.radius * 0.9, canvas.ink.cg())
            return caption(canvas, "Power adapter")
        }
        let isLow = battery.percent <= 20 && !battery.isPluggedIn
        ring.arc(from: 0, to: max(Double(battery.percent) / 100, 0.004), at: 0.88, width: 0.17, (isLow ? RGB(1, 0.35, 0.31) : canvas.accent).cg(), cap: .round)
        ring.text("\(battery.percent)", at: ring.point(0, battery.isPluggedIn ? 0.12 : 0), size: ring.radius * 0.62, weight: .semibold, face: "rounded", canvas.ink.cg())
        if battery.isPluggedIn { bolt(ring, at: ring.point(0.5, 0.42), height: ring.radius * 0.30, canvas.accent.cg()) }
        caption(canvas, batteryStatus(battery))
    }

    static func batteryStatus(_ battery: SystemReadings.Battery) -> String {
        let time = battery.minutesLeft.map { $0 >= 60 ? "\($0 / 60) h \($0 % 60) min" : "\($0) min" }
        if battery.isCharging { return time.map { "Full in \($0)" } ?? "Charging" }
        if battery.isPluggedIn { return battery.percent >= 95 ? "Charged" : "Plugged in" }
        return time.map { "\($0) left" } ?? "On battery"
    }

    private static let cities = [SceneOption.Choice("none", "None")] + Cities.all.map { .init($0.zone, $0.name) }
    private static func chosenCities(_ options: ResolvedOptions) -> [(name: String, zone: TimeZone)] {
        ["first", "second", "third"].compactMap { key in
            Cities.all.first { $0.zone == options.text(key) }.flatMap { city in TimeZone(identifier: city.zone).map { (city.name, $0) } }
        }
    }

    static let worldClock = Widget("world-clock", "World Clock", extent: Widget.wide, options: [
        SceneOption("first", "First city", .choice(cities), default: .text("America/New_York")),
        SceneOption("second", "Second city", .choice(cities), default: .text("Europe/London")),
        SceneOption("third", "Third city", .choice(cities), default: .text("Asia/Tokyo")),
        FaceOptions.format,
    ]) { moment, options in
        ["\(moment.dayOfYear)"] + chosenCities(options).map { Moment(moment.date, in: $0.zone).time(options) }
    } draw: { canvas, moment, options in
        let chosen = chosenCities(options), box = canvas.bounds
        guard !chosen.isEmpty else { return canvas.text("No cities chosen", at: canvas.center, size: box.height * 0.14, weight: .medium, canvas.ink.cg(0.7)) }
        let width = box.width / CGFloat(chosen.count)
        for (index, city) in chosen.enumerated() {
            let there = Moment(moment.date, in: city.zone), x = box.minX + width * (CGFloat(index) + 0.5)
            let dial = canvas.dial(at: CGPoint(x: x, y: box.maxY - box.height * 0.29), radius: box.height * 0.29)
            // Pale by day and dark by night, wherever the city is.
            let isDay = SunTimes(on: moment.date, in: city.zone).isDay(hour: there.dayTurn * 24)
            let face = isDay ? RGB(0.97, 0.96, 0.93) : RGB(0.09, 0.11, 0.20), hands = isDay ? RGB(0.08, 0.09, 0.12) : RGB(1, 1, 1)
            dial.disc(dial.center, dial.radius, face.cg())
            dial.ticks(12, from: 0.80, to: 0.92, width: 0.04, hands.cg(0.55))
            dial.hand(there.hourTurn, length: 0.52, width: 0.10, hands.cg())
            dial.hand(there.minuteTurn, length: 0.78, width: 0.075, hands.cg())
            dial.disc(dial.center, dial.radius * 0.09, canvas.accent.cg())
            func row(_ text: String, _ share: Double, _ size: Double, _ weight: NSFont.Weight, _ color: CGColor) {
                let size = canvas.fitted(text, size: box.height * size, weight: weight, face: "rounded", width: width * 0.94)
                canvas.text(text, at: CGPoint(x: x, y: box.minY + box.height * share), size: size, weight: weight, face: "rounded", color)
            }
            row(there.time(options), 0.27, 0.165, .semibold, canvas.ink.cg())
            row(city.name, 0.06, 0.115, .medium, canvas.ink.cg(0.72))
        }
    }

    static let month = Widget("month", "Month", accent: "#FF5A4F") { moment, _ in ["\(moment.dayOfYear)", moment.text(.dateTime.year().month())] } draw: { canvas, moment, _ in
        let box = canvas.bounds, calendar = Calendar.current
        guard let days = calendar.range(of: .day, in: .month, for: moment.date), let first = calendar.dateInterval(of: .month, for: moment.date)?.start else { return }
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7, weeks = (lead + days.count + 6) / 7
        let name = moment.text(.dateTime.month(.wide)).uppercased(), column = box.width / 7
        canvas.text(name, at: CGPoint(x: box.minX + column * 0.2, y: box.maxY - box.height * 0.055), size: box.height * 0.105, weight: .bold, canvas.accent.cg(), align: .left)
        let top = box.maxY - box.height * 0.22, row = (top - box.minY) / CGFloat(weeks + 1)
        func spot(_ column: Int, _ line: Int) -> CGPoint { CGPoint(x: box.minX + box.width / 7 * (CGFloat(column) + 0.5), y: top - row * CGFloat(line)) }
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        for i in 0..<7 { canvas.text(symbols[(i + calendar.firstWeekday - 1) % 7], at: spot(i, 0), size: box.height * 0.075, weight: .semibold, canvas.ink.cg(0.5)) }
        for day in days {
            let index = lead + day - 1, at = spot(index % 7, index / 7 + 1), isToday = day == moment.day
            if isToday { canvas.disc(at, min(column, row) * 0.56, canvas.accent.cg()) }
            canvas.text("\(day)", at: at, size: box.height * 0.085, weight: isToday ? .bold : .medium, isToday ? CGColor(gray: 1, alpha: 1) : canvas.ink.cg(0.9))
        }
    }

    static let sun = Widget("sun", "Sun", options: [FaceOptions.format]) { moment, options in ["\(moment.dayOfYear)", moment.time(options)] } draw: { canvas, moment, options in
        let sun = moment.sun, hour = moment.dayTurn * 24, isDay = moment.isDay, since = sun.hoursSinceSunrise(hour), box = canvas.bounds
        let next = isDay ? sun.sunset : sun.sunrise, wait = Int((((isDay ? sun.dayLength : 24) - since) * 60).rounded())
        // The sun crosses the arc by day; the moon does by night.
        let progress = isDay ? since / sun.dayLength : (since - sun.dayLength) / sun.nightLength
        let arc = canvas.dial(at: CGPoint(x: box.midX, y: box.minY + box.height * 0.50), radius: box.width * 0.44)
        arc.arc(from: 0.75, to: 1.25, at: 0.95, width: 0.075, canvas.ink.cg(0.2), cap: .round)
        arc.arc(from: 0.75, to: 0.75 + progress / 2, at: 0.95, width: 0.075, (isDay ? canvas.accent : canvas.ink).cg(isDay ? 1 : 0.75), cap: .round)
        let body = arc.point(0.75 + progress / 2, 0.95)
        canvas.disc(body, arc.radius * 0.17, isDay ? canvas.accent.cg(0.35) : canvas.ink.cg(0.25))
        canvas.disc(body, arc.radius * 0.105, isDay ? CGColor(srgbRed: 1, green: 0.97, blue: 0.86, alpha: 1) : canvas.ink.cg())
        canvas.text(isDay ? "Sunset" : "Sunrise", at: CGPoint(x: box.midX, y: box.minY + box.height * 0.56), size: box.height * 0.125, weight: .medium, face: "rounded", canvas.ink.cg(0.75))
        let minutes = Int((next * 60).rounded()) % 1440
        canvas.text(moment.clockText(hour: minutes / 60, minute: minutes % 60, options), at: CGPoint(x: box.midX, y: box.minY + box.height * 0.32), size: box.height * 0.26, weight: .semibold, face: "rounded", canvas.ink.cg())
        caption(canvas, wait >= 60 ? "in \(wait / 60) h \(wait % 60) min" : "in \(wait) min")
    }

    private static func caption(_ canvas: Canvas, _ text: String) {
        let box = canvas.bounds, size = canvas.fitted(text, size: box.height * 0.115, weight: .medium, face: "rounded", width: box.width)
        canvas.text(text, at: CGPoint(x: box.midX, y: box.minY + box.height * 0.055), size: size, weight: .medium, face: "rounded", canvas.ink.cg(0.8))
    }

    private static func bolt(_ canvas: Canvas, at: CGPoint, height h: CGFloat, _ color: CGColor) {
        let shape: [(Double, Double)] = [(0.12, 0.5), (-0.30, -0.08), (-0.03, -0.08), (-0.12, -0.5), (0.30, 0.10), (0.03, 0.10)]
        canvas.context.addLines(between: shape.map { CGPoint(x: at.x + $0.0 * h, y: at.y + $0.1 * h) })
        canvas.context.closePath()
        canvas.context.setFillColor(color)
        canvas.context.fillPath()
    }
}
