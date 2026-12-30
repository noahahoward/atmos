import AppKit
import AtmosCore

/// Drawing helpers for faces. Angles are in turns, clockwise from the top; y points up.
struct Canvas {
    let context: CGContext
    let bounds: CGRect
    var center: CGPoint
    var radius: CGFloat
    let ink: RGB, accent: RGB

    /// The same drawing tools for a smaller dial.
    func dial(at center: CGPoint, radius: CGFloat) -> Canvas {
        var copy = self
        copy.center = center
        copy.radius = radius
        return copy
    }

    /// A point `distance` (in radii) from the center.
    func point(_ turn: Double, _ distance: Double) -> CGPoint {
        CGPoint(x: center.x + sin(turn * 2 * .pi) * distance * radius, y: center.y + cos(turn * 2 * .pi) * distance * radius)
    }

    func disc(_ at: CGPoint, _ radius: CGFloat, _ color: CGColor) {
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
    }

    func plate(_ options: ResolvedOptions) {
        guard options.bool("plate") else { return }
        disc(center, radius, CGColor(srgbRed: 0.03, green: 0.04, blue: 0.06, alpha: 0.46))
    }

    func line(_ turn: Double, from: Double, to: Double, width: Double, _ color: CGColor, cap: CGLineCap = .round) {
        context.setStrokeColor(color)
        context.setLineWidth(width * radius)
        context.setLineCap(cap)
        context.move(to: point(turn, from))
        context.addLine(to: point(turn, to))
        context.strokePath()
    }

    func ticks(_ count: Int, from: Double, to: Double, width: Double, _ color: CGColor, skippingEvery skip: Int? = nil) {
        for i in 0..<count where skip.map({ i % $0 != 0 }) ?? true { line(Double(i) / Double(count), from: from, to: to, width: width, color, cap: .butt) }
    }

    /// Part of a ring, clockwise from one turn to another.
    func arc(from: Double, to: Double, at distance: Double, width: Double, _ color: CGColor, cap: CGLineCap = .butt) {
        guard to > from else { return }
        context.setStrokeColor(color)
        context.setLineWidth(width * radius)
        context.setLineCap(cap)
        context.addArc(center: center, radius: distance * radius, startAngle: .pi / 2 - from * 2 * .pi, endAngle: .pi / 2 - to * 2 * .pi, clockwise: true)
        context.strokePath()
    }

    func text(_ string: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight = .medium, face: String = "sans", _ color: CGColor,
              turn: Double = 0, stretch: CGFloat = 1, outline: Double? = nil, align: NSTextAlignment = .center) {
        let font = Typeface.font(face, size, weight)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let outline {
            attributes[.strokeWidth] = outline
            attributes[.strokeColor] = color
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let x = switch align { case .left: box.minX; case .right: box.maxX; default: box.midX }
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.rotate(by: -turn * 2 * .pi)
        context.scaleBy(x: 1, y: stretch)
        context.textPosition = CGPoint(x: -x, y: -font.capHeight / 2)  // Cap height keeps a row of labels level.
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The largest size up to `size` at which `string` is no wider than `width`.
    func fitted(_ string: String, size: CGFloat, weight: NSFont.Weight, face: String, width: CGFloat) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: Typeface.font(face, size, weight)]))
        return min(size, size * width / max(CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).width, 1))
    }

    /// `string`, cut short with an ellipsis if it is wider than `width`.
    func shortened(_ string: String, size: CGFloat, weight: NSFont.Weight, face: String, width: CGFloat) -> String {
        func fits(_ text: String) -> Bool {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: Typeface.font(face, size, weight)]))
            return CTLineGetTypographicBounds(line, nil, nil, nil) <= width
        }
        var kept = String(string.map { $0.isNewline ? " " : $0 }.prefix(120))
        guard !fits(kept) else { return kept }
        while !kept.isEmpty, !fits(kept + "…") { kept.removeLast() }
        return kept.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Text that follows the rim and never reads upside down.
    func rimText(_ string: String, turn: Double, distance: Double, size: Double, weight: NSFont.Weight = .medium, face: String = "sans", _ color: CGColor) {
        let t = turn - turn.rounded(.down)
        text(string, at: point(t, distance), size: size * radius, weight: weight, face: face, color, turn: t > 0.26 && t < 0.74 ? t + 0.5 : t)
    }

    /// A hand with parallel sides, or one that tapers to a point.
    func hand(_ turn: Double, length: Double, width: Double, tail: Double = 0, _ color: CGColor, tapered: Bool = false) {
        guard tapered else { return line(turn, from: -tail, to: length - width / 2, width: width, color) }
        context.setFillColor(color)
        let side = turn + 0.25
        let widest = point(turn, length * 0.28), offset = CGPoint(x: sin(side * 2 * .pi) * width * radius / 2, y: cos(side * 2 * .pi) * width * radius / 2)
        context.move(to: point(turn, length))
        context.addLine(to: CGPoint(x: widest.x + offset.x, y: widest.y + offset.y))
        context.addLine(to: point(turn, -max(tail, 0.06)))
        context.addLine(to: CGPoint(x: widest.x - offset.x, y: widest.y - offset.y))
        context.closePath()
        context.fillPath()
    }

    /// The moon as seen from the northern hemisphere.
    func moon(at: CGPoint, radius r: CGFloat, phase: Double, lit: CGColor, dark: CGColor) {
        disc(at, r, dark)
        let side = phase < 0.5 ? 1.0 : -1.0, terminator = cos(phase * 2 * .pi)
        let angles = stride(from: Double.pi / 2, through: -.pi / 2, by: -.pi / 90)
        var points = angles.map { CGPoint(x: at.x + side * r * cos($0), y: at.y + r * sin($0)) }
        points += angles.reversed().map { CGPoint(x: at.x + side * terminator * r * cos($0), y: at.y + r * sin($0)) }
        context.addLines(between: points)
        context.closePath()
        context.setFillColor(lit)
        context.fillPath()
    }

    /// One of Apple's SF Symbols, centered. Several colors fill its parts in order.
    func symbol(_ name: String, at: CGPoint, height: CGFloat, _ colors: [CGColor]) {
        let style = NSImage.SymbolConfiguration(pointSize: height, weight: .medium).applying(.init(paletteColors: colors.compactMap(NSColor.init(cgColor:))))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style), image.size.height > 0 else { return }
        let size = CGSize(width: image.size.width * height / image.size.height, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
    }

    func panel(_ rect: CGRect, corner: CGFloat) {
        context.setFillColor(CGColor(srgbRed: 0.03, green: 0.04, blue: 0.06, alpha: 0.42))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()
    }
}

/// A face described by what each layer depends on and how it is drawn.
struct DrawnFace: ClockFace {
    typealias Content = @Sendable (ClockPart, Moment, ResolvedOptions) -> [String]?
    typealias Draw = @Sendable (ClockPart, Canvas, Moment, ResolvedOptions) -> Void

    let descriptor: SceneDescriptor
    /// Width and height relative to the display's shorter side.
    let extent: CGSize
    let contentOf: Content
    let drawing: Draw
    let slotsIn: @Sendable (CGRect) -> [FaceSlot]

    init(_ id: String, _ name: String, hasAccent: Bool = true, options: [SceneOption], extent: CGSize = CGSize(width: 0.66, height: 0.66), slots: @escaping @Sendable (CGRect) -> [FaceSlot] = { _ in [] }, content: @escaping Content, draw: @escaping Draw) {
        slotsIn = slots
        descriptor = SceneDescriptor(id: id, name: name, options: [FaceOptions.color] + (hasAccent ? [FaceOptions.accent] : []) + GlassMaterial.options
                                     + options + FaceOptions.placement)
        self.extent = extent; contentOf = content; drawing = draw
    }

    func content(_ part: ClockPart, at moment: Moment, options: ResolvedOptions) -> [String]? { contentOf(part, moment, options) }

    func size(at moment: Moment, options: ResolvedOptions, reference: CGFloat) -> CGSize {
        let scale = reference * options.number("scale")
        return CGSize(width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
    }

    /// Leaves room for shadows.
    private static func bounds(_ size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: min(size.width, size.height) * 0.035, dy: min(size.width, size.height) * 0.035)
    }
    func slots(size: CGSize) -> [FaceSlot] { slotsIn(Self.bounds(size)) }

    func draw(_ part: ClockPart, at moment: Moment, options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext) {
        let bounds = Self.bounds(size)
        drawing(part, Canvas(context: context, bounds: bounds, center: CGPoint(x: bounds.midX, y: bounds.midY), radius: min(bounds.width, bounds.height) / 2,
                             ink: options.color("color"), accent: options.color(descriptor.options.contains { $0.id == "accent" } ? "accent" : "color")), moment, options)
    }
}
