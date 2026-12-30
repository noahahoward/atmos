import AppKit
import AtmosCore

/// Faces with an hour and a minute hand.
enum AnalogFaces {
    static let all: [any ClockFace] = [minimal, field, pacific, metro, quarter, dualTime, chronometer, quartet, world, regulator, expedition]

    private static let hands = SceneOption("hands", "Hands", .choice([.init("baton", "Baton"), .init("taper", "Tapered")]), default: .text("baton"))

    /// - Parameters:
    ///   - reach: hand length relative to the dial, for dials with wide outer rings.
    ///   - dialContent: what the dial depends on besides the options.
    private static func analog(_ id: String, _ name: String, plate: Bool, reach: Double = 1, extra: [SceneOption] = [],
                               dialContent: @escaping @Sendable (Moment, ResolvedOptions) -> [String] = { _, _ in [] },
                               dial: @escaping @Sendable (Canvas, Moment, ResolvedOptions) -> Void) -> DrawnFace {
        DrawnFace(id, name, options: extra + [hands, FaceOptions.seconds, FaceOptions.plate(plate)]) { part, moment, options in
            switch part {
            case .under: dialContent(moment, options)
            case .shapes: ["\(moment.hour % 12):\(moment.minute)"]
            case .over: options.bool("seconds") ? ["\(moment.second)"] : []
            }
        } draw: { part, canvas, moment, options in
            switch part {
            case .under:
                canvas.plate(options)
                dial(canvas, moment, options)
            case .shapes:
                let tapered = options.text("hands") == "taper"
                canvas.hand(moment.hourTurn, length: 0.50 * reach, width: tapered ? 0.115 : 0.075, canvas.ink.cg(), tapered: tapered)
                canvas.hand(moment.minuteTurn, length: 0.80 * reach, width: tapered ? 0.09 : 0.055, canvas.ink.cg(), tapered: tapered)
            case .over:
                if options.bool("seconds") { canvas.hand(moment.secondTurn, length: 0.86 * reach, width: 0.013, tail: 0.16 * reach, canvas.accent.cg()) }
                canvas.disc(canvas.center, canvas.radius * 0.034, canvas.accent.cg())
                canvas.disc(canvas.center, canvas.radius * 0.012, CGColor(gray: 0.05, alpha: 1))
            }
        }
    }

    static let minimal = analog("minimal", "Minimal", plate: false) { canvas, _, _ in
        canvas.ticks(60, from: 0.955, to: 0.985, width: 0.007, canvas.ink.cg(0.6), skippingEvery: 5)
        for i in 0..<12 { canvas.line(Double(i) / 12, from: i % 3 == 0 ? 0.80 : 0.88, to: 0.975, width: i % 3 == 0 ? 0.026 : 0.018, canvas.ink.cg()) }
    }

    static let field = analog("field", "Field", plate: true) { canvas, _, _ in
        canvas.ticks(60, from: 0.93, to: 0.97, width: 0.008, canvas.ink.cg(0.65), skippingEvery: 5)
        canvas.ticks(12, from: 0.90, to: 0.97, width: 0.022, canvas.ink.cg())
        for i in 1...12 {
            canvas.text("\(i)", at: canvas.point(Double(i) / 12, 0.755), size: canvas.radius * 0.205, weight: .semibold, face: "rounded", canvas.ink.cg())
            canvas.text("\(i + 12)", at: canvas.point(Double(i) / 12, 0.55), size: canvas.radius * 0.075, face: "rounded", canvas.ink.cg(0.6))
        }
    }

    /// Roman above, Arabic below: a layout from 1930s wristwatches.
    static let pacific = analog("pacific", "Pacific", plate: true) { canvas, _, _ in
        canvas.ticks(60, from: 0.945, to: 0.97, width: 0.008, canvas.ink.cg(0.6), skippingEvery: 5)
        for (hour, numeral) in [(10, "X"), (11, "XI"), (1, "I"), (2, "II")] {
            canvas.text(numeral, at: canvas.point(Double(hour) / 12, 0.76), size: canvas.radius * 0.24, weight: .bold, canvas.ink.cg(), turn: Double(hour) / 12)
        }
        for hour in [4, 5, 7, 8] {
            canvas.text("\(hour)", at: canvas.point(Double(hour) / 12, 0.76), size: canvas.radius * 0.24, weight: .bold, canvas.ink.cg(), turn: Double(hour) / 12 - 0.5)
        }
        for turn in [0.25, 0.5, 0.75] { canvas.line(turn, from: 0.68, to: 0.86, width: 0.055, canvas.accent.cg(), cap: .butt) }
        canvas.context.setFillColor(canvas.accent.cg())
        canvas.context.addLines(between: [canvas.point(0, 0.64), canvas.point(-0.022, 0.88), canvas.point(0.022, 0.88)])
        canvas.context.closePath()
        canvas.context.fillPath()
    }

    static let metro = analog("metro", "Metro", plate: false) { canvas, _, _ in
        for i in 1...12 {
            let turn = Double(i) / 12, below = turn > 0.26 && turn < 0.74
            canvas.text("\(i)", at: canvas.point(turn, 0.78), size: canvas.radius * 0.23, weight: .medium, face: "compressed", canvas.ink.cg(),
                        turn: below ? turn + 0.5 : turn, stretch: 2.1)
        }
    }

    static let quarter = analog("quarter", "Quarter", plate: false,
                                extra: [FaceOptions.typeface("serif"), SceneOption("weight", "Weight", .range(0...1), default: .number(0.75))]) { canvas, _, options in
        let weight = Typeface.weight(options.number("weight")), face = options.text("typeface"), size = canvas.radius * 0.52
        for (text, turn) in [("12", 0.0), ("3", 0.25), ("6", 0.5), ("9", 0.75)] {
            canvas.text(text, at: canvas.point(turn, 0.74), size: size, weight: weight, face: face, canvas.ink.cg())
        }
        for i in 0..<12 where i % 3 != 0 { canvas.disc(canvas.point(Double(i) / 12, 0.88), canvas.radius * 0.022, canvas.ink.cg()) }
    }

    static let dualTime = analog("dual-time", "Dual Time", plate: true, reach: 0.80, extra: [
        SceneOption("zone", "Second city", .choice(Cities.all.map { .init($0.zone, $0.name) }), default: .text("Europe/London")),
    ], dialContent: { moment, options in
        let there = Moment(moment.date, in: TimeZone(identifier: options.text("zone")) ?? .gmt)
        return ["\(there.hour):\(there.minute)"]
    }) { canvas, moment, options in
        let there = Moment(moment.date, in: TimeZone(identifier: options.text("zone")) ?? .gmt)
        canvas.arc(from: 0.225, to: 0.775, at: 0.90, width: 0.17, canvas.accent.cg(0.85))
        canvas.arc(from: 0.775, to: 1.225, at: 0.90, width: 0.17, CGColor(srgbRed: 0.08, green: 0.11, blue: 0.20, alpha: 0.9))
        for hour in 0..<24 {
            let turn = Double(hour) / 24
            if hour % 2 == 0 {
                let onDay = (6...18).contains(hour)
                canvas.rimText(hour == 0 ? "24" : "\(hour)", turn: turn, distance: 0.90, size: 0.095, weight: .semibold, face: "rounded", onDay ? CGColor(gray: 0.06, alpha: 1) : canvas.ink.cg())
            } else { canvas.disc(canvas.point(turn, 0.90), canvas.radius * 0.011, canvas.ink.cg(0.8)) }
        }
        for i in 0..<12 { canvas.line(Double(i) / 12, from: i % 3 == 0 ? 0.62 : 0.68, to: 0.76, width: 0.028, canvas.ink.cg()) }
        let city = Cities.all.first { $0.zone == options.text("zone") }?.name ?? "GMT"
        canvas.text(city, at: canvas.point(0.5, 0.30), size: canvas.radius * 0.075, weight: .semibold, canvas.accent.cg())
        canvas.text(String(format: "%02d:%02d", there.hour, there.minute), at: canvas.point(0.5, 0.42), size: canvas.radius * 0.095, weight: .medium, face: "rounded", canvas.ink.cg())
        // The second city's hand goes round once a day.
        canvas.hand(there.dayTurn, length: 0.70, width: 0.016, canvas.accent.cg())
        canvas.context.setFillColor(canvas.accent.cg())
        canvas.context.addLines(between: [canvas.point(there.dayTurn, 0.80), canvas.point(there.dayTurn - 0.014, 0.68), canvas.point(there.dayTurn + 0.014, 0.68)])
        canvas.context.closePath()
        canvas.context.fillPath()
    }

    static let chronometer = analog("chronometer", "Chronometer", plate: true, dialContent: { moment, _ in
        ["\(moment.dayOfYear)", "\(moment.hour):\(moment.minute)"]
    }) { canvas, moment, _ in
        canvas.ticks(300, from: 0.945, to: 0.965, width: 0.004, canvas.ink.cg(0.5), skippingEvery: 5)
        canvas.ticks(60, from: 0.93, to: 0.965, width: 0.008, canvas.ink.cg(0.85), skippingEvery: 5)
        for i in 1...12 {
            canvas.text(String(format: "%02d", i * 5), at: canvas.point(Double(i) / 12, 0.85), size: canvas.radius * 0.07, weight: .medium, face: "rounded", canvas.ink.cg(0.75))
            if i % 3 != 0 || i == 12 { canvas.line(Double(i) / 12, from: 0.64, to: 0.76, width: 0.03, canvas.ink.cg()) }
        }
        let small = canvas.radius * 0.235
        func subdial(_ turn: Double, _ labels: [String], value: Double) {
            let dial = canvas.dial(at: canvas.point(turn, 0.47), radius: small)
            dial.disc(dial.center, small, CGColor(gray: 0, alpha: 0.32))
            dial.arc(from: 0, to: 1, at: 1, width: 0.025, canvas.ink.cg(0.35))
            for (i, label) in labels.enumerated() {
                dial.text(label, at: dial.point(Double(i) / Double(labels.count), 0.74), size: small * (labels.count > 5 ? 0.24 : 0.27), weight: .semibold, face: "rounded", canvas.ink.cg(0.85))
            }
            dial.hand(value, length: 0.58, width: 0.055, canvas.accent.cg())
            dial.disc(dial.center, small * 0.075, canvas.accent.cg())
        }
        subdial(0.75, ["24", "6", "12", "18"], value: moment.dayTurn)
        subdial(0.25, ["12", "3", "6", "9"], value: Double(moment.month) / 12)
        subdial(0.5, Calendar.current.veryShortStandaloneWeekdaySymbols, value: Double(moment.weekday - 1) / 7)
        canvas.text("\(moment.day)", at: canvas.point(0, 0.40), size: canvas.radius * 0.15, weight: .semibold, face: "rounded", canvas.ink.cg())
    }

    /// Date, moon, year and a 24-hour dial in the four quarters.
    static let quartet = analog("quartet", "Quartet", plate: true, dialContent: { moment, _ in
        ["\(moment.dayOfYear) \(moment.hour):\(moment.minute)", "\(moment.moonStep)"]
    }) { canvas, moment, _ in
        canvas.ticks(60, from: 0.935, to: 0.97, width: 0.007, canvas.ink.cg(0.6), skippingEvery: 5)
        for i in 1...12 { canvas.text("\(i)", at: canvas.point(Double(i) / 12, 0.835), size: canvas.radius * 0.115, weight: .medium, canvas.ink.cg(0.9)) }
        let small = canvas.radius * 0.205
        let dials = [0, 0.25, 0.5, 0.75].map { canvas.dial(at: canvas.point($0, 0.47), radius: small) }
        for dial in dials { dial.disc(dial.center, small * 1.06, CGColor(gray: 0, alpha: 0.30)) }
        dials[0].text(moment.text(.dateTime.weekday(.abbreviated)).uppercased(), at: dials[0].point(0, 0.42), size: small * 0.30, weight: .semibold, canvas.accent.cg())
        dials[0].text("\(moment.day)", at: dials[0].point(0.5, 0.22), size: small * 0.82, weight: .medium, canvas.ink.cg())
        dials[1].moon(at: dials[1].center, radius: small * 0.74, phase: moment.moonPhase, lit: canvas.ink.cg(), dark: canvas.ink.cg(0.16))
        dials[2].arc(from: 0, to: 1, at: 0.80, width: 0.16, canvas.ink.cg(0.18))
        dials[2].arc(from: 0, to: moment.yearProgress, at: 0.80, width: 0.16, canvas.accent.cg(), cap: .round)
        dials[2].text("W\(moment.week)", at: dials[2].center, size: small * 0.42, weight: .semibold, canvas.ink.cg())
        dials[3].ticks(24, from: 0.80, to: 0.96, width: 0.03, canvas.ink.cg(0.6))
        for (label, turn) in [("24", 0.0), ("6", 0.25), ("12", 0.5), ("18", 0.75)] { dials[3].text(label, at: dials[3].point(turn, 0.56), size: small * 0.25, weight: .semibold, canvas.ink.cg(0.85)) }
        dials[3].hand(moment.dayTurn, length: 0.74, width: 0.06, canvas.accent.cg())
        dials[3].disc(dials[3].center, small * 0.09, canvas.accent.cg())
    }

    static let world = analog("world", "World", plate: true, reach: 0.60, dialContent: { moment, _ in
        [TimeZone.current.identifier, "\(moment.dayOfYear) \(moment.hour):\(moment.minute)"]
    }) { canvas, moment, _ in
        // Cities sit at their standard offset; the hours shown are live, so daylight saving is always right.
        let here = Double(TimeZone.current.secondsFromGMT(for: moment.date)) / 3600 - (TimeZone.current.daylightSavingTimeOffset(for: moment.date) / 3600)
        for city in Cities.ring {
            let turn = (city.offset - here) / 24, local = Moment(moment.date, in: TimeZone(identifier: city.zone) ?? .gmt)
            let isHere = abs(city.offset - here) < 0.01, isDay = (6..<18).contains(local.hour)
            let color = isHere ? canvas.accent.cg() : canvas.ink.cg(isDay ? 0.95 : 0.5)
            canvas.rimText(city.code, turn: turn, distance: 0.915, size: 0.075, weight: .semibold, color)
            canvas.rimText("\(local.hour)", turn: turn, distance: 0.775, size: 0.085, weight: .medium, face: "rounded", color)
        }
        canvas.arc(from: 0, to: 1, at: 0.845, width: 0.004, canvas.ink.cg(0.3))
        canvas.arc(from: 0, to: 1, at: 0.695, width: 0.004, canvas.ink.cg(0.3))
        for i in 0..<12 { canvas.line(Double(i) / 12, from: i % 3 == 0 ? 0.53 : 0.58, to: 0.64, width: 0.02, canvas.ink.cg()) }
    }

    /// A rugged dial: a marked bezel, blocks that are easy to read in the dark, and daylight left.
    static let expedition = analog("expedition", "Expedition", plate: true, reach: 0.76, dialContent: { moment, _ in
        ["\(moment.dayOfYear) \(moment.hour):\(moment.minute)"]
    }) { canvas, moment, _ in
        canvas.arc(from: 0, to: 1, at: 0.90, width: 0.17, CGColor(gray: 0.02, alpha: 0.45))
        canvas.arc(from: 0, to: 0.25, at: 0.975, width: 0.022, canvas.accent.cg())
        for i in 0..<60 where i % 5 != 0 { canvas.line(Double(i) / 60, from: 0.905, to: 0.945, width: i < 15 ? 0.016 : 0.009, i < 15 ? canvas.accent.cg() : canvas.ink.cg(0.6), cap: .butt) }
        for i in 1..<12 { canvas.rimText(String(format: "%02d", i * 5), turn: Double(i) / 12, distance: 0.895, size: 0.095, weight: .bold, face: "rounded", i <= 3 ? canvas.accent.cg() : canvas.ink.cg()) }
        canvas.context.setFillColor(canvas.accent.cg())
        canvas.context.addLines(between: [canvas.point(0, 0.84), canvas.point(-0.014, 0.945), canvas.point(0.014, 0.945)])
        canvas.context.closePath()
        canvas.context.fillPath()

        for i in 0..<12 where i != 3 && i != 6 && i != 9 { canvas.line(Double(i) / 12, from: i == 0 ? 0.56 : 0.64, to: 0.77, width: i == 0 ? 0.10 : 0.065, canvas.ink.cg(), cap: .butt) }
        let small = canvas.radius * 0.20
        let left = canvas.dial(at: canvas.point(0.75, 0.52), radius: small), right = canvas.dial(at: canvas.point(0.25, 0.52), radius: small)
        let bottom = canvas.dial(at: canvas.point(0.5, 0.52), radius: small)
        for dial in [left, right, bottom] { dial.disc(dial.center, small * 1.08, CGColor(gray: 0, alpha: 0.32)) }
        func label(_ dial: Canvas, _ name: String, _ value: String) {
            dial.text(value, at: dial.point(0, 0.16), size: dial.fitted(value, size: small * 0.62, weight: .semibold, face: "rounded", width: small * 1.25), weight: .semibold, face: "rounded", canvas.ink.cg())
            dial.text(name, at: dial.point(0.5, 0.42), size: small * 0.23, weight: .semibold, canvas.accent.cg())
        }
        label(left, "WEEK", "\(moment.week)")
        label(right, moment.text(.dateTime.weekday(.abbreviated)).uppercased(), "\(moment.day)")
        // Hours until the light changes.
        let clock = DaylightClock(hour: moment.dayTurn * 24), next = clock.isDay ? DaylightClock.sunset : DaylightClock.sunrise
        let wait = (next - clock.hour + 24).truncatingRemainder(dividingBy: 24), whole = Int((wait * 60).rounded())
        let span = clock.isDay ? DaylightClock.sunset - DaylightClock.sunrise : 24 - DaylightClock.sunset + DaylightClock.sunrise
        bottom.arc(from: 0, to: 1, at: 0.98, width: 0.12, canvas.ink.cg(0.18))
        bottom.arc(from: 0, to: min(max(wait / span, 0.01), 1), at: 0.98, width: 0.12, canvas.accent.cg(), cap: .round)
        label(bottom, clock.isDay ? "SUNSET" : "SUNRISE", String(format: "%d:%02d", whole / 60, whole % 60))
    }

    /// Separate dials for hours, minutes and seconds, like a clockmaker's reference clock.
    static let regulator = DrawnFace("regulator", "Regulator", options: [FaceOptions.plate(true)], extent: CGSize(width: 1.14, height: 0.42)) { part, moment, _ in
        switch part {
        case .under: []
        case .shapes: ["\(moment.hour % 12):\(moment.minute)"]
        case .over: ["\(moment.second)"]
        }
    } draw: { part, canvas, moment, options in
        let radius = min(canvas.bounds.height / 2, canvas.bounds.width / 6.2)
        let dials = [-1.0, 0, 1].map { canvas.dial(at: CGPoint(x: canvas.center.x + $0 * radius * 2.1, y: canvas.center.y), radius: radius) }
        switch part {
        case .under:
            for (index, dial) in dials.enumerated() {
                dial.plate(options)
                dial.ticks(index == 0 ? 12 : 60, from: 0.91, to: 0.96, width: index == 0 ? 0.022 : 0.010, canvas.ink.cg(0.7))
                for i in 1...(index == 0 ? 12 : 6) {
                    dial.text(index == 0 ? "\(i)" : "\(i * 10)", at: dial.point(Double(i) / (index == 0 ? 12 : 6), 0.74), size: radius * 0.17, weight: .medium, face: "rounded", canvas.ink.cg())
                }
                dial.text(["HOURS", "MINUTES", "SECONDS"][index], at: dial.point(0.5, 0.36), size: radius * 0.075, weight: .semibold, canvas.ink.cg(0.55))
            }
        case .shapes:
            dials[0].hand(moment.hourTurn, length: 0.60, width: 0.085, canvas.ink.cg())
            dials[1].hand(moment.minuteTurn, length: 0.82, width: 0.085, canvas.ink.cg())
        case .over:
            dials[2].hand(moment.secondTurn, length: 0.84, width: 0.03, tail: 0.16, canvas.accent.cg())
            for dial in dials { dial.disc(dial.center, radius * 0.055, canvas.accent.cg()) }
        }
    }
}

enum Cities {
    static let all: [(name: String, zone: String)] = [
        ("Honolulu", "Pacific/Honolulu"), ("Los Angeles", "America/Los_Angeles"), ("Denver", "America/Denver"), ("Chicago", "America/Chicago"),
        ("New York", "America/New_York"), ("São Paulo", "America/Sao_Paulo"), ("London", "Europe/London"), ("Paris", "Europe/Paris"),
        ("Cairo", "Africa/Cairo"), ("Nairobi", "Africa/Nairobi"), ("Dubai", "Asia/Dubai"), ("Mumbai", "Asia/Kolkata"), ("Bangkok", "Asia/Bangkok"),
        ("Singapore", "Asia/Singapore"), ("Tokyo", "Asia/Tokyo"), ("Sydney", "Australia/Sydney"), ("Auckland", "Pacific/Auckland"),
    ]
    /// One place for each whole-hour standard offset.
    static let ring: [(code: String, zone: String, offset: Double)] = [
        ("PPG", "Pacific/Pago_Pago", -11), ("HNL", "Pacific/Honolulu", -10), ("ANC", "America/Anchorage", -9), ("LAX", "America/Los_Angeles", -8),
        ("DEN", "America/Denver", -7), ("CHI", "America/Chicago", -6), ("NYC", "America/New_York", -5), ("HFX", "America/Halifax", -4),
        ("RIO", "America/Sao_Paulo", -3), ("FEN", "America/Noronha", -2), ("PDL", "Atlantic/Azores", -1), ("LON", "Europe/London", 0),
        ("PAR", "Europe/Paris", 1), ("CAI", "Africa/Cairo", 2), ("NBO", "Africa/Nairobi", 3), ("DXB", "Asia/Dubai", 4),
        ("KHI", "Asia/Karachi", 5), ("DAC", "Asia/Dhaka", 6), ("BKK", "Asia/Bangkok", 7), ("HKG", "Asia/Hong_Kong", 8),
        ("TYO", "Asia/Tokyo", 9), ("SYD", "Australia/Sydney", 10), ("NOU", "Pacific/Noumea", 11), ("AKL", "Pacific/Auckland", 12),
    ]
}
