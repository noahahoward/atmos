import AppKit
import AtmosCore

/// Faces built around digits, rings and pictures.
enum DigitalFaces {
    static let all: [any ClockFace] = [stack, grid, rings, solar, horizon, moon, CountdownFace.face, toybox]

    private static func bold(_ initial: Double) -> SceneOption { SceneOption("weight", "Weight", .range(0...1), default: .number(initial)) }

    /// Hour above minutes, as large as they go.
    static let stack = DrawnFace("stack", "Stack", hasAccent: false, options: [
        FaceOptions.typeface("rounded"), bold(0.75),
        SceneOption("style", "Style", .choice([.init("fill", "Filled"), .init("outline", "Outline")]), default: .text("fill")), FaceOptions.format,
    ], extent: CGSize(width: 0.62, height: 0.72)) { part, moment, options in
        part == .shapes ? [moment.time(options)] : nil
    } draw: { _, canvas, moment, options in
        let face = options.text("typeface"), weight = Typeface.weight(options.number("weight")), box = canvas.bounds
        let size = canvas.fitted("00", size: box.height * 0.64, weight: weight, face: face, width: box.width * 0.96)
        let outline = options.text("style") == "outline" ? 3.5 : nil
        for (text, y) in [(moment.hourText(options), 0.755), (moment.minuteText, 0.245)] {
            canvas.text(text, at: CGPoint(x: box.midX, y: box.minY + box.height * y), size: size, weight: weight, face: face, canvas.ink.cg(), outline: outline)
        }
    }

    private static let gridPanels = ["moonPanel", "dayPanel", "yearPanel"]
    private static let gridGap = 0.045, gridRow = 0.36
    @Sendable private static func gridSlots(_ box: CGRect) -> [FaceSlot] {
        let gap = box.height * gridGap, width = (box.width - gap * 2) / 3
        return gridPanels.enumerated().map { index, option in
            FaceSlot(rect: CGRect(x: box.minX + CGFloat(index) * (width + gap), y: box.minY, width: width, height: box.height * gridRow), option: option, corner: box.height * 0.075)
        }
    }

    /// The time with a row of small readouts.
    static let grid = DrawnFace("grid", "Grid", options: [FaceOptions.typeface("rounded"), bold(0.5), FaceOptions.format] + zip(gridPanels, ["Moon panel", "Day left panel", "Year panel"]).map {
        SceneOption($0, $1, .toggle, default: .bool(true))
    }, extent: CGSize(width: 0.98, height: 0.56), slots: gridSlots) { part, moment, options in
        switch part {
        case .under: ["\(moment.dayOfYear) \(moment.hour):\(moment.minute)", "\(moment.moonStep)"]
        case .shapes: [moment.time(options)]
        case .over: nil
        }
    } draw: { part, canvas, moment, options in
        let box = canvas.bounds, gap = box.height * gridGap, rowHeight = box.height * gridRow, face = options.text("typeface")
        let top = CGRect(x: box.minX, y: box.minY + rowHeight + gap, width: box.width, height: box.height - rowHeight - gap)
        if part == .shapes {
            let weight = Typeface.weight(options.number("weight")), room = top.width * 0.68
            let size = canvas.fitted("00:00", size: top.height * 0.92, weight: weight, face: face, width: room)
            return canvas.text(moment.time(options), at: CGPoint(x: top.minX + top.width * 0.045, y: top.midY), size: size, weight: weight, face: face, canvas.ink.cg(), align: .left)
        }
        let corner = box.height * 0.075
        canvas.panel(top, corner: corner)
        let edge = top.maxX - top.width * 0.05
        canvas.text(moment.text(.dateTime.weekday(.abbreviated)).uppercased(), at: CGPoint(x: edge, y: top.midY + top.height * 0.26), size: top.height * 0.13, weight: .semibold, face: face, canvas.accent.cg(), align: .right)
        canvas.text("\(moment.day)", at: CGPoint(x: edge, y: top.midY - top.height * 0.02), size: top.height * 0.36, weight: .medium, face: face, canvas.ink.cg(), align: .right)
        canvas.text(moment.text(.dateTime.month(.abbreviated)).uppercased(), at: CGPoint(x: edge, y: top.midY - top.height * 0.29), size: top.height * 0.13, weight: .semibold, face: face, canvas.ink.cg(0.7), align: .right)

        let dayLeft = 1 - moment.dayTurn
        for (index, slot) in gridSlots(box).enumerated() where options.bool(slot.option) {
            let cell = slot.rect
            canvas.panel(cell, corner: corner)
            let icon = canvas.dial(at: CGPoint(x: cell.minX + rowHeight * 0.48, y: cell.midY), radius: rowHeight * 0.27)
            let labels: (String, String)
            switch index {
            case 0:
                icon.moon(at: icon.center, radius: icon.radius, phase: moment.moonPhase, lit: canvas.ink.cg(), dark: canvas.ink.cg(0.18))
                labels = ("Moon", "\(Int(((1 - cos(moment.moonPhase * 2 * .pi)) * 50).rounded()))%")
            case 1:
                icon.arc(from: 0, to: 1, at: 0.88, width: 0.24, canvas.ink.cg(0.18))
                icon.arc(from: 0, to: moment.dayTurn, at: 0.88, width: 0.24, canvas.accent.cg(), cap: .round)
                labels = ("Day left", "\(Int((dayLeft * 24).rounded())) h")
            default:
                icon.arc(from: 0, to: 1, at: 0.88, width: 0.24, canvas.ink.cg(0.18))
                icon.arc(from: 0, to: moment.yearProgress, at: 0.88, width: 0.24, canvas.accent.cg(), cap: .round)
                labels = ("Year", "\(Int((moment.yearProgress * 100).rounded(.down)))%")
            }
            let x = cell.minX + rowHeight * 0.92
            canvas.text(labels.0, at: CGPoint(x: x, y: cell.midY + rowHeight * 0.15), size: rowHeight * 0.125, weight: .medium, face: face, canvas.ink.cg(0.7), align: .left)
            canvas.text(labels.1, at: CGPoint(x: x, y: cell.midY - rowHeight * 0.12), size: rowHeight * 0.21, weight: .semibold, face: face, canvas.ink.cg(), align: .left)
        }
    }

    /// Progress through the hour, the day and the year.
    static let rings = DrawnFace("rings", "Rings", options: [FaceOptions.format, FaceOptions.plate(false)]) { part, moment, options in
        switch part {
        case .under: []
        case .shapes: ["\(moment.dayOfYear) \(moment.hour):\(moment.minute)"]
        case .over: [moment.time(options), "\(moment.dayOfYear)"]
        }
    } draw: { part, canvas, moment, options in
        switch part {
        case .under:
            canvas.plate(options)
            for distance in [0.89, 0.72, 0.55] { canvas.arc(from: 0, to: 1, at: distance, width: 0.125, canvas.ink.cg(0.14)) }
        case .shapes:
            let colors = [canvas.accent, canvas.accent.mixed(with: canvas.ink, 0.45), canvas.ink]
            for (index, value) in [moment.minuteTurn, moment.dayTurn, moment.yearProgress].enumerated() {
                canvas.arc(from: 0, to: max(value, 0.002), at: [0.89, 0.72, 0.55][index], width: 0.125, colors[index].cg(), cap: .round)
            }
        case .over:
            canvas.text(moment.time(options), at: canvas.point(0, 0.05), size: canvas.radius * 0.25, weight: .semibold, face: "rounded", canvas.ink.cg())
            canvas.text(moment.text(.dateTime.weekday(.abbreviated).day()), at: canvas.point(0.5, 0.17), size: canvas.radius * 0.095, weight: .medium, face: "rounded", canvas.ink.cg(0.8))
        }
    }

    /// A 24-hour dial with noon at the top, where the sun's place on the ring is the time.
    static let solar = DrawnFace("solar", "Solar", options: [FaceOptions.format, FaceOptions.plate(true)]) { part, moment, options in
        switch part {
        case .under: ["\(moment.dayOfYear) \(moment.hour):\(moment.minute)"]
        case .shapes: [moment.time(options)]
        case .over: ["\(moment.dayOfYear)"]
        }
    } draw: { part, canvas, moment, options in
        switch part {
        case .under:
            canvas.plate(options)
            // Midnight is at the bottom, so shift every hour by half a turn.
            let sun = moment.sun, rise = sun.sunrise / 24 + 0.5, set = rise + sun.dayLength / 24, now = moment.dayTurn + 0.5
            canvas.arc(from: 0, to: 1, at: 0.80, width: 0.075, CGColor(srgbRed: 0.22, green: 0.30, blue: 0.52, alpha: 0.75))
            canvas.arc(from: rise, to: set, at: 0.80, width: 0.075, canvas.accent.cg(0.9), cap: .round)
            for hour in 0..<24 {
                let turn = Double(hour) / 24 + 0.5
                if hour % 6 == 0 { canvas.text("\(hour)", at: canvas.point(turn, 0.93), size: canvas.radius * 0.075, weight: .semibold, face: "rounded", canvas.ink.cg(0.9)) }
                else { canvas.line(turn, from: 0.915, to: 0.945, width: 0.008, canvas.ink.cg(0.5)) }
            }
            let isDay = moment.isDay, spot = canvas.point(now, 0.80)
            canvas.disc(spot, canvas.radius * 0.105, isDay ? canvas.accent.cg(0.35) : canvas.ink.cg(0.22))
            canvas.disc(spot, canvas.radius * 0.068, isDay ? CGColor(srgbRed: 1, green: 0.97, blue: 0.86, alpha: 1) : canvas.ink.cg())
        case .shapes:
            let text = moment.time(options)
            canvas.text(text, at: canvas.point(0, 0.03), size: canvas.fitted("00:00", size: canvas.radius * 0.5, weight: .semibold, face: "rounded", width: canvas.radius * 1.12), weight: .semibold, face: "rounded", canvas.ink.cg())
        case .over:
            canvas.text(moment.text(.dateTime.weekday(.wide).day()), at: canvas.point(0.5, 0.27), size: canvas.radius * 0.095, weight: .medium, face: "rounded", canvas.ink.cg(0.8))
        }
    }

    /// The sun's path through the day as a curve, with the horizon where it rises and sets.
    static let horizon = DrawnFace("horizon", "Horizon", options: [FaceOptions.typeface("sans"), bold(0.375), FaceOptions.format],
                                   extent: CGSize(width: 1.0, height: 0.56)) { part, moment, options in
        switch part {
        case .under: ["\(moment.dayOfYear) \(moment.hour):\(moment.minute)"]
        case .shapes: [moment.time(options)]
        case .over: ["\(moment.dayOfYear)"]
        }
    } draw: { part, canvas, moment, options in
        let box = canvas.bounds, face = options.text("typeface"), top = box.maxY - box.height * 0.17
        switch part {
        case .under:
            let sun = moment.sun, noon = sun.sunrise + sun.dayLength / 2, level = cos(sun.dayLength / 48 * 2 * .pi)
            // The curve keeps its place; the horizon moves up and down with the length of the day.
            let middle = box.minY + box.height * 0.29, reach = box.height * 0.22, base = middle + level * reach
            func spot(_ turn: Double) -> CGPoint { CGPoint(x: box.minX + box.width * turn, y: middle + cos((turn * 24 - noon) / 24 * 2 * .pi) * reach) }
            let now = moment.dayTurn, isDay = moment.isDay
            func curve(_ from: Double, _ to: Double, _ color: CGColor, _ width: CGFloat) {
                guard to > from else { return }
                canvas.context.addLines(between: (0...160).map { spot(from + (to - from) * Double($0) / 160) })
                canvas.context.setStrokeColor(color)
                canvas.context.setLineWidth(width)
                canvas.context.setLineCap(.round)
                canvas.context.setLineJoin(.round)
                canvas.context.strokePath()
            }
            canvas.context.setStrokeColor(canvas.ink.cg(0.35))
            canvas.context.setLineWidth(box.height * 0.005)
            canvas.context.move(to: CGPoint(x: box.minX, y: base))
            canvas.context.addLine(to: CGPoint(x: box.maxX, y: base))
            canvas.context.strokePath()
            curve(0, 1, canvas.ink.cg(0.45), box.height * 0.013)
            let rise = sun.sunrise / 24, set = rise + sun.dayLength / 24
            curve(rise, min(max(now, rise), set, 1), canvas.accent.cg(), box.height * 0.022)
            canvas.disc(spot(now), box.height * 0.060, isDay ? canvas.accent.cg(0.35) : canvas.ink.cg(0.22))
            canvas.disc(spot(now), box.height * 0.036, isDay ? CGColor(srgbRed: 1, green: 0.97, blue: 0.86, alpha: 1) : canvas.ink.cg())
        case .shapes:
            let weight = Typeface.weight(options.number("weight"))
            canvas.text(moment.time(options), at: CGPoint(x: box.minX, y: top), size: box.height * 0.36, weight: weight, face: face, canvas.ink.cg(), align: .left)
        case .over:
            canvas.text(moment.text(.dateTime.weekday(.wide)), at: CGPoint(x: box.maxX, y: top + box.height * 0.07), size: box.height * 0.075, weight: .semibold, face: face, canvas.accent.cg(), align: .right)
            canvas.text(moment.text(.dateTime.month(.wide).day()), at: CGPoint(x: box.maxX, y: top - box.height * 0.05), size: box.height * 0.075, weight: .medium, face: face, canvas.ink.cg(0.85), align: .right)
        }
    }

    /// Chunky digits that lean a new way every minute and look around every second.
    static let toybox = DrawnFace("toybox", "Toybox", options: [
        SceneOption("eyes", "Eyes", .toggle, default: .bool(true)), FaceOptions.format,
    ], extent: CGSize(width: 1.10, height: 0.46)) { part, moment, options in
        switch part {
        case .under: nil
        case .shapes: [moment.time(options)]
        case .over: options.bool("eyes") ? [moment.time(options), "\(moment.second)"] : nil
        }
    } draw: { part, canvas, moment, options in
        let box = canvas.bounds, digits = moment.time(options).filter(\.isNumber).map(String.init)
        // The same minute always gives the same pose.
        func random(_ index: Int, _ salt: Int) -> Double {
            var x = UInt64(truncatingIfNeeded: (moment.hour * 60 + moment.minute) * 64 + index * 8 + salt) &* 0x9E37_79B9_7F4A_7C15
            x ^= x >> 29
            x = x &* 0xBF58_476D_1CE4_E5B9
            return Double(x >> 40) / Double(1 << 24)
        }
        let spacing = box.width / 4.35, middle = Double(digits.count - 1) / 2, size = min(box.height * 0.98, spacing * 1.42)
        let colors = [canvas.ink, canvas.accent, canvas.accent.mixed(with: canvas.ink, 0.55), canvas.accent.mixed(with: canvas.ink, 0.25)]
        for (index, digit) in digits.enumerated() {
            // Hours and minutes stand a little apart.
            let side = index < digits.count - 2 ? -1.0 : 1.0
            let turn = (random(index, 1) - 0.5) * 0.055, lift = (random(index, 2) - 0.5) * box.height * 0.11
            let center = CGPoint(x: box.midX + (Double(index) - middle) * spacing + side * spacing * 0.10, y: box.midY - box.height * 0.04 + lift)
            if part == .shapes {
                canvas.text(digit, at: center, size: size, weight: .black, face: "rounded", colors[index % 4].cg(), turn: turn)
                continue
            }
            let head = canvas.dial(at: center, radius: size * 0.36), eye = size * 0.085
            let look = Double((moment.second * 7 + index * 3) % 12) / 12, isBlinking = (moment.second + index * 5) % 11 == 0
            for x in [-1.0, 1] {
                let top = head.point(turn, 1.0), spot = CGPoint(x: top.x + x * eye * 1.02, y: top.y - x * eye * turn * 6)
                guard !isBlinking else {
                    canvas.context.setStrokeColor(CGColor(gray: 0.08, alpha: 1))
                    canvas.context.setLineWidth(eye * 0.3)
                    canvas.context.setLineCap(.round)
                    canvas.context.addArc(center: spot, radius: eye * 0.6, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
                    canvas.context.strokePath()
                    continue
                }
                canvas.disc(spot, eye, CGColor(gray: 1, alpha: 1))
                canvas.disc(canvas.dial(at: spot, radius: eye).point(look, 0.38), eye * 0.52, CGColor(gray: 0.08, alpha: 1))
            }
        }
    }

    static let moon = DrawnFace("moon", "Moon", options: [FaceOptions.typeface("serif"), bold(0.375), FaceOptions.format],
                                extent: CGSize(width: 0.66, height: 0.74)) { part, moment, options in
        switch part {
        case .under: ["\(moment.moonStep)"]
        case .shapes: [moment.time(options)]
        case .over: nil
        }
    } draw: { part, canvas, moment, options in
        let box = canvas.bounds, face = options.text("typeface")
        if part == .shapes {
            let weight = Typeface.weight(options.number("weight"))
            return canvas.text(moment.time(options), at: CGPoint(x: box.midX, y: box.minY + box.height * 0.27), size: canvas.fitted("00:00", size: box.height * 0.32, weight: weight, face: face, width: box.width * 0.9), weight: weight, face: face, canvas.ink.cg())
        }
        let radius = box.height * 0.215, center = CGPoint(x: box.midX, y: box.maxY - radius * 1.12)
        canvas.moon(at: center, radius: radius, phase: moment.moonPhase, lit: canvas.ink.cg(), dark: canvas.ink.cg(0.13))
        // A few soft maria so the disc reads as the moon.
        canvas.context.saveGState()
        canvas.context.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        canvas.context.clip()
        for (x, y, r) in [(-0.30, 0.34, 0.30), (0.22, 0.38, 0.22), (0.42, 0.08, 0.20), (-0.45, -0.10, 0.26), (-0.12, -0.46, 0.17), (0.12, 0.02, 0.13)] {
            canvas.disc(CGPoint(x: center.x + x * radius, y: center.y + y * radius), r * radius, CGColor(gray: 0, alpha: 0.10))
        }
        canvas.context.restoreGState()
        let names = ["New Moon", "Waxing Crescent", "First Quarter", "Waxing Gibbous", "Full Moon", "Waning Gibbous", "Last Quarter", "Waning Crescent"]
        canvas.text(names[Int((moment.moonPhase * 8).rounded()) % 8], at: CGPoint(x: box.midX, y: box.minY + box.height * 0.07), size: box.height * 0.045, weight: .medium, face: face, canvas.accent.cg())
    }
}
