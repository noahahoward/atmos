import AppKit
import AtmosCore

/// Large typographic time with a quiet date line.
struct NumeralFace: ClockFace {
    let descriptor = SceneDescriptor(id: "numeral", name: "Numeral", options: [
        FaceOptions.typeface("expanded"), FaceOptions.weight, FaceOptions.color,
    ] + GlassMaterial.options + FaceOptions.placement + [
        FaceOptions.format,
        SceneOption("seconds", "Seconds", .toggle, default: .bool(false)),
        SceneOption("date", "Date", .toggle, default: .bool(true)),
        FaceOptions.lock,
    ])

    func content(_ part: ClockPart, at moment: Moment, options: ResolvedOptions) -> [String]? {
        switch part {
        case .under: nil
        case .shapes: [moment.time(options) + (options.bool("seconds") ? String(format: ":%02d", moment.second) : "")]
        case .over: options.bool("date") ? [moment.text(.dateTime.weekday(.wide).month(.wide).day())] : nil
        }
    }

    func size(at moment: Moment, options: ResolvedOptions, reference: CGFloat) -> CGSize {
        let lines = lines(moment, options, reference)
        let width = lines.map { CTLineGetTypographicBounds($0.line, nil, nil, nil) }.max() ?? 0
        let padding = reference * 0.03
        return CGSize(width: ceil(width + padding * 2), height: ceil(lines.reduce(0) { $0 + $1.height } + padding * 2))
    }

    func draw(_ part: ClockPart, at moment: Moment, options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext) {
        let padding = reference * 0.03
        var top = size.height - padding
        for (line, height, linePart) in lines(moment, options, reference) {
            defer { top -= height }
            guard part == linePart else { continue }
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let x: CGFloat = switch options.text("position") {
            case "bottomLeft": padding
            case "bottomRight": size.width - padding - width
            default: (size.width - width) / 2
            }
            context.textPosition = CGPoint(x: x, y: top - height * 0.80)
            CTLineDraw(line, context)
        }
    }

    private func lines(_ moment: Moment, _ options: ResolvedOptions, _ reference: CGFloat) -> [(line: CTLine, height: CGFloat, part: ClockPart)] {
        let color = options.color("color")
        let size = reference * 0.17 * options.number("scale")
        return [ClockPart.shapes, .over].compactMap { part in
            guard let text = content(part, at: moment, options: options)?.first else { return nil }
            let isTime = part == .shapes
            let pointSize = isTime ? size : size * 0.155
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Typeface.font(options.text("typeface"), pointSize, isTime ? Typeface.weight(options.number("weight")) : .medium),
                .foregroundColor: color.cg(isTime ? 1 : 0.82),
                .kern: isTime ? -pointSize * 0.02 : pointSize * 0.01,
            ]
            return (CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), pointSize * (isTime ? 1.0 : 1.35), part)
        }
    }
}
