import AtmosCore
import AtmosRendering
import SwiftUI

/// Invisible handles over the widgets in the preview, for selecting and dragging them.
struct WidgetHandles: View {
    @Bindable var model: AppModel
    /// Width of the controls covering the right edge.
    let trailingInset: CGFloat
    @State private var drag: Drag?

    private struct Drag {
        let widget: UUID, center: CGPoint
        /// The clock's options before the drag, to bring back a panel the widget only passed over.
        let clock: [String: OptionValue]?
    }

    var body: some View {
        GeometryReader { area in
            let layout = WidgetLayout(model.composition, in: area.size, trailingInset: trailingInset)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(.rect).onTapGesture { model.selectedWidget = nil }
                if drag != nil {
                    // Places in the clock where the widget would fit.
                    ForEach(layout.slots, id: \.index) { slot in
                        RoundedRectangle(cornerRadius: slot.frame.height * 0.2)
                            .strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                            .frame(width: slot.frame.width, height: slot.frame.height)
                            .offset(x: slot.frame.minX, y: slot.frame.minY)
                            .allowsHitTesting(false)
                    }
                }
                ForEach(model.composition.widgets) { widget in
                    if let frame = layout.frame(of: widget) { handle(widget, frame, layout) }
                }
            }
        }
    }

    private func handle(_ widget: WidgetSettings, _ frame: CGRect, _ layout: WidgetLayout) -> some View {
        let isSelected = model.selectedWidget == widget.id, name = SceneCatalog.widgetName(widget.layer.sceneID)
        return RoundedRectangle(cornerRadius: min(frame.width, frame.height) * 0.2)
            .strokeBorder(.white.opacity(isSelected ? 0.9 : 0), lineWidth: 2)
            .contentShape(.rect)
            .frame(width: frame.width, height: frame.height)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { move(widget, from: frame, by: $0.translation, layout) }
                .onEnded { _ in drag = nil })
            .simultaneousGesture(TapGesture().onEnded { model.selectedWidget = widget.id })
            .contextMenu { Button("Remove \(name)", role: .destructive) { model.removeWidget(widget.id) } }
            .accessibilityElement()
            .accessibilityLabel("\(name) widget")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selectedWidget = widget.id }
            .offset(x: frame.minX, y: frame.minY)
    }

    private func move(_ widget: WidgetSettings, from frame: CGRect, by distance: CGSize, _ layout: WidgetLayout) {
        // `drag` can be left over if macOS cancels a gesture, so check that it is this widget's.
        let start = drag.flatMap { $0.widget == widget.id ? $0 : nil }
            ?? Drag(widget: widget.id, center: CGPoint(x: frame.midX, y: frame.midY), clock: model.composition.clock?.values)
        drag = start
        model.selectedWidget = widget.id
        let center = CGPoint(x: start.center.x + distance.width, y: start.center.y + distance.height)
        let others = model.composition.widgets.filter { $0.id != widget.id }
        let taken = Set(others.compactMap { layout.slot(of: $0)?.index })

        var look = model.composition
        guard let index = look.widgets.firstIndex(where: { $0.id == widget.id }), let size = layout.freeFrame(of: widget)?.size else { return }
        if let clock = start.clock { look.clock?.values = clock }
        if let slot = layout.slots.first(where: { $0.frame.contains(center) && !taken.contains($0.index) }) {
            look.widgets[index].slot = slot.index
            look.clock?.values[slot.option] = .bool(false)
        } else {
            let corner = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
            let place = layout.position(at: layout.snapped(corner, extent: size, to: others.compactMap(layout.frame(of:))), extent: size)
            look.widgets[index].slot = nil
            look.widgets[index].x = place.x
            look.widgets[index].y = place.y
        }
        model.composition = look
    }
}

/// The inspector's list of widgets, with the options of the selected one.
struct WidgetSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            ForEach(model.composition.widgets) { widget in
                let isSelected = model.selectedWidget == widget.id
                Button { model.selectedWidget = isSelected ? nil : widget.id } label: {
                    HStack {
                        Text(SceneCatalog.widgetName(widget.layer.sceneID))
                        Spacer()
                        Image(systemName: "chevron.right").rotationEffect(.degrees(isSelected ? 90 : 0)).foregroundStyle(.secondary).imageScale(.small)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(isSelected ? "Hides its options" : "Shows its options")
                if isSelected {
                    if let descriptor = SceneCatalog.widgets.first(where: { $0.id == widget.layer.sceneID }) {
                        // A widget in the clock is as large as its panel.
                        ForEach(descriptor.visibleOptions(widget.layer.values).filter { $0.id != "scale" || !model.isInClock(widget) }) { option in
                            OptionControl(option: option, values: Binding(
                                get: { model.composition.widgets.first { $0.id == widget.id }?.layer.values ?? [:] },
                                set: { values in model.updateWidget(widget.id) { $0.layer.values = values } }))
                        }
                    }
                    if widget.layer.sceneID == "calendar" { CalendarAccess(model: model) }
                    Button("Remove Widget", role: .destructive) { model.removeWidget(widget.id) }
                }
            }
            Menu("Add Widget") {
                ForEach(SceneCatalog.widgets) { widget in Button(widget.name) { model.addWidget(widget.id) } }
            }
            .disabled(model.composition.widgets.count >= AppModel.mostWidgets)
        } header: { Text("Widgets") } footer: {
            if !model.composition.widgets.isEmpty { Text("Drag widgets in the preview to move them. With the Grid clock, you can drop them onto its small panels.") }
        }
    }
}

/// Whether Atmos may read the calendar, and what to do when it may not.
private struct CalendarAccess: View {
    let model: AppModel

    var body: some View {
        switch model.calendarAccess {
        case .notAsked:
            Button("Allow Calendar Access…") { model.requestCalendarAccess() }
            Text("macOS will ask you. Events stay on this Mac.").font(.caption).foregroundStyle(.secondary)
        case .denied:
            Text("Atmos can't see your calendar. Turn it on in Privacy & Security settings.").font(.callout).foregroundStyle(.secondary)
            Button("Open Calendar Privacy Settings") { model.openCalendarPrivacy() }
        case .events:
            Text("Events stay on this Mac. While it is locked, only \"Busy\" and the time show, unless you choose to show names.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
