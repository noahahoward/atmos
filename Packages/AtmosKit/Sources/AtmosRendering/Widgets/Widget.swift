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
        let scale = reference * options.number("scale")
        return CGSize(width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
    }

    /// Dark behind light text, and light behind dark text.
    func glassTint(_ options: ResolvedOptions) -> RGB { options.color("color").isDark ? RGB(1, 1, 1) : RGB(0.04, 0.05, 0.08) }

    func draw(_ part: ClockPart, at moment: Moment, options: ResolvedOptions, reference: CGFloat, size: CGSize, in context: CGContext) {
        let short = min(size.width, size.height), panel = CGRect(origin: .zero, size: size).insetBy(dx: short * 0.03, dy: short * 0.03)
        if part == .shapes {
            context.setFillColor(glassTint(options).cg(GlassMaterial.isOn(options) ? 1 : 0.55))
            context.addPath(CGPath(roundedRect: panel, cornerWidth: short * 0.2, cornerHeight: short * 0.2, transform: nil))
            return context.fillPath()
        }
        let bounds = panel.insetBy(dx: short * 0.10, dy: short * 0.10)
        drawing(Canvas(context: context, bounds: bounds, center: CGPoint(x: bounds.midX, y: bounds.midY), radius: min(bounds.width, bounds.height) / 2,
                       ink: options.color("color"), accent: options.color("accent")), moment, options)
    }
}

/// Where widgets go. Shared by the renderer and the editor, so that dragging matches what is drawn.
public enum WidgetLayout {
    /// The widget's place in a display of `size`, with y pointing down. nil when this version does not know the widget.
    /// - Parameter trailingInset: space at the right edge to keep clear of.
    public static func frame(of widget: WidgetSettings, in size: CGSize, trailingInset: CGFloat = 0) -> CGRect? {
        guard let face = SceneCatalog.widget(widget.layer.sceneID) else { return nil }
        let area = CGSize(width: max(size.width - trailingInset, 1), height: size.height), reference = min(size.width, size.height)
        var extent = face.size(face.descriptor.resolve(widget.layer.values), reference)
        let fit = min(1, area.width * 0.96 / extent.width, area.height * 0.96 / extent.height)
        extent = CGSize(width: extent.width * fit, height: extent.height * fit)
        let room = room(area, extent, reference)
        return CGRect(x: room.minX + room.width * widget.x, y: room.minY + room.height * widget.y, width: extent.width, height: extent.height)
    }

    /// The position that puts a widget of `extent` with its top left corner at `origin`.
    public static func position(at origin: CGPoint, extent: CGSize, in size: CGSize, trailingInset: CGFloat = 0) -> (x: Double, y: Double) {
        let room = room(CGSize(width: max(size.width - trailingInset, 1), height: size.height), extent, min(size.width, size.height))
        func share(_ value: CGFloat, _ start: CGFloat, _ length: CGFloat) -> Double {
            guard length > 0 else { return 0.5 }
            let raw = min(max(Double((value - start) / length), 0), 1)
            return abs(raw - 0.5) < 0.012 ? 0.5 : raw  // Easy to center.
        }
        return (share(origin.x, room.minX, room.width), share(origin.y, room.minY, room.height))
    }

    /// Everywhere the top left corner may be. The top leaves room for the menu bar.
    private static func room(_ area: CGSize, _ extent: CGSize, _ reference: CGFloat) -> CGRect {
        let margin = min(reference * 0.02, max(area.width - extent.width, 0) / 2, max(area.height - extent.height, 0) / 2)
        let top = min(reference * 0.045, max(area.height - extent.height - margin, 0))
        return CGRect(x: margin, y: top, width: max(area.width - extent.width - margin * 2, 0), height: max(area.height - extent.height - margin - top, 0))
    }
}
