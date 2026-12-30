import AppKit
import AtmosCore

/// A small panel of information. The panel itself becomes glass; what is written on it stays flat and readable.
struct Widget: ClockFace {
    let descriptor: SceneDescriptor
    /// Width and height relative to the display's shorter side.
    let extent: CGSize
    /// Everything the widget shows at this moment, besides its options.
    let contentOf: @Sendable (Moment, ResolvedOptions) -> [String]
    let drawing: @Sendable (Canvas, Moment, ResolvedOptions) -> Void
    /// Set while the widget fills a clock's slot instead of having a size of its own.
    private var filling: (size: CGSize, corner: CGFloat)?

    /// The same widget made to fill `frame`, which comes from `WidgetLayout`.
    func filling(_ size: CGSize, corner: CGFloat) -> Widget {
        var copy = self
        copy.filling = (CGSize(width: size.width.rounded(), height: size.height.rounded()), corner)
        return copy
    }

    /// Room around the panel for its shadow, as a share of the shorter side.
    static let margin = 0.03

    static let small = CGSize(width: 0.15, height: 0.15), wide = CGSize(width: 0.32, height: 0.15)

    init(_ id: String, _ name: String, extent: CGSize = small, accent: String = "#FF9F43", options: [SceneOption] = [],
         content: @escaping @Sendable (Moment, ResolvedOptions) -> [String], draw: @escaping @Sendable (Canvas, Moment, ResolvedOptions) -> Void) {
        let accent = SceneOption("accent", "Accent", FaceOptions.accent.kind, default: .text(accent))
        descriptor = SceneDescriptor(id: id, name: name, options: options + [FaceOptions.color, accent] + GlassMaterial.options(startingAs: "glass") + [FaceOptions.scale])
        self.extent = extent; contentOf = content; drawing = draw
    }

    func content(_ part: ClockPart, at moment: Moment, options: ResolvedOptions) -> [String]? {
        switch part {
        case .under: nil
        case .shapes: []
        case .over: contentOf(moment, options)
        }
    }

    func size(at moment: Moment, options: ResolvedOptions, reference: CGFloat) -> CGSize { size(options, reference) }
    func size(_ options: ResolvedOptions, _ reference: CGFloat) -> CGSize {
        if let filling { return filling.size }
        let scale = reference * options.number("scale")
        return CGSize(width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
    }

    /// Dark behind light text, and light behind dark text.
    func glassTint(_ options: ResolvedOptions) -> RGB { options.color("color").isDark ? RGB(1, 1, 1) : RGB(0.04, 0.05, 0.08) }

    func draw(_ part: ClockPart, at moment: Moment, options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext) {
        let short = min(size.width, size.height), panel = CGRect(origin: .zero, size: size).insetBy(dx: short * Self.margin, dy: short * Self.margin)
        let corner = filling?.corner ?? short * 0.2
        if part == .shapes {
            context.setFillColor(glassTint(options).cg(GlassMaterial.isOn(options) ? 1 : 0.55))
            context.addPath(CGPath(roundedRect: panel, cornerWidth: corner, cornerHeight: corner, transform: nil))
            return context.fillPath()
        }
        var bounds = panel.insetBy(dx: short * 0.10, dy: short * 0.10)
        if filling != nil {
            // Keep the proportions the widget was designed with, in the middle of whatever panel it fills.
            let aspect = (extent.width - extent.height * 0.26) / (extent.height * 0.74), width = min(bounds.width, bounds.height * aspect), height = width / aspect
            bounds = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        }
        drawing(Canvas(context: context, bounds: bounds, center: CGPoint(x: bounds.midX, y: bounds.midY), radius: min(bounds.width, bounds.height) / 2,
                       ink: options.color("color"), accent: options.color("accent")), moment, options)
    }
}

/// Where widgets go. Shared by the renderer and the editor, so that dragging matches what is drawn.
/// Every frame has y pointing down.
public struct WidgetLayout {
    public struct Slot {
        public let index: Int, frame: CGRect
        /// The clock's toggle for its own panel here.
        public let option: String
        public let isOpen: Bool
        let corner: CGFloat
    }

    private let size: CGSize, area: CGSize, reference: CGFloat
    /// The clock's places for widgets.
    public let slots: [Slot]

    /// - Parameter trailingInset: space at the right edge to keep clear of.
    public init(_ composition: Composition, in size: CGSize, trailingInset: CGFloat = 0) {
        self.size = size
        area = CGSize(width: max(size.width - trailingInset, 1), height: size.height)
        reference = min(size.width, size.height)
        guard let clock = composition.clock else { slots = []; return }
        let face = SceneCatalog.clockFace(clock.sceneID), options = face.descriptor.resolve(clock.values)
        let drawn = face.size(at: Moment(Date()), options: options, reference: reference), found = face.slots(size: drawn)
        guard !found.isEmpty else { slots = []; return }
        let frame = FaceLayer.frame(of: SIMD2(Float(drawn.width), Float(drawn.height)), position: options.text("position"),
                                    in: SIMD2(Float(area.width), Float(area.height)), reference: Float(reference))
        let fit = CGFloat(frame.z) / drawn.width
        slots = found.enumerated().map { index, slot in
            Slot(index: index, frame: CGRect(x: CGFloat(frame.x) + slot.rect.minX * fit, y: CGFloat(frame.y) + (drawn.height - slot.rect.maxY) * fit,
                                             width: slot.rect.width * fit, height: slot.rect.height * fit),
                 option: slot.option, isOpen: !options.bool(slot.option), corner: slot.corner * fit)
        }
    }

    /// The open slot a widget fills, if any.
    public func slot(of widget: WidgetSettings) -> Slot? { widget.slot.flatMap { index in slots.first { $0.index == index && $0.isOpen } } }

    /// Where the widget is drawn. nil when this version does not know the widget.
    public func frame(of widget: WidgetSettings) -> CGRect? { placed(widget)?.frame }

    func placed(_ widget: WidgetSettings) -> (face: Widget, frame: CGRect)? {
        guard let face = SceneCatalog.widget(widget.layer.sceneID) else { return nil }
        if let slot = slot(of: widget) {
            // The panel fills the slot exactly, with its shadow outside.
            let short = min(slot.frame.width, slot.frame.height), margin = short * Widget.margin / (1 - 2 * Widget.margin)
            let frame = slot.frame.insetBy(dx: -margin, dy: -margin)
            return (face.filling(frame.size, corner: slot.corner), frame)
        }
        return freeFrame(of: widget).map { (face, $0) }
    }

    /// Where the widget goes, and how large it is, outside any slot.
    public func freeFrame(of widget: WidgetSettings) -> CGRect? {
        guard let face = SceneCatalog.widget(widget.layer.sceneID) else { return nil }
        var extent = face.size(face.descriptor.resolve(widget.layer.values), reference)
        let fit = min(1, area.width * 0.96 / extent.width, area.height * 0.96 / extent.height)
        extent = CGSize(width: extent.width * fit, height: extent.height * fit)
        let room = room(for: extent)
        return CGRect(x: room.minX + room.width * widget.x, y: room.minY + room.height * widget.y, width: extent.width, height: extent.height)
    }

    /// The position that puts a widget of `extent` with its top left corner at `origin`.
    public func position(at origin: CGPoint, extent: CGSize) -> (x: Double, y: Double) {
        let room = room(for: extent)
        func share(_ value: CGFloat, _ start: CGFloat, _ length: CGFloat) -> Double { length > 0 ? min(max(Double((value - start) / length), 0), 1) : 0.5 }
        return (share(origin.x, room.minX, room.width), share(origin.y, room.minY, room.height))
    }

    /// `origin`, moved into line with the middle of the display or with another widget when close to it.
    public func snapped(_ origin: CGPoint, extent: CGSize, to others: [CGRect]) -> CGPoint {
        let reach = reference * 0.012, gap = reference * 0.012
        func nearest(_ value: CGFloat, _ lines: [CGFloat]) -> CGFloat {
            lines.min { abs($0 - value) < abs($1 - value) }.flatMap { abs($0 - value) <= reach ? $0 : nil } ?? value
        }
        // In line with an edge or the middle of another widget, or beside it with a small gap.
        let across = others.flatMap { [$0.minX, $0.maxX - extent.width, $0.midX - extent.width / 2, $0.maxX + gap, $0.minX - gap - extent.width] }
        let down = others.flatMap { [$0.minY, $0.maxY - extent.height, $0.midY - extent.height / 2, $0.maxY + gap, $0.minY - gap - extent.height] }
        let room = room(for: extent)
        return CGPoint(x: nearest(origin.x, across + [room.midX]), y: nearest(origin.y, down + [room.midY]))
    }

    /// Everywhere the top left corner may be. The top leaves room for the menu bar.
    private func room(for extent: CGSize) -> CGRect {
        let margin = min(reference * 0.02, max(area.width - extent.width, 0) / 2, max(area.height - extent.height, 0) / 2)
        let top = min(reference * 0.045, max(area.height - extent.height - margin, 0))
        return CGRect(x: margin, y: top, width: max(area.width - extent.width - margin * 2, 0), height: max(area.height - extent.height - margin - top, 0))
    }
}
