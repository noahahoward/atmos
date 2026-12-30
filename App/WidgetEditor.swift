import AtmosCore
import AtmosRendering
import SwiftUI

/// Invisible handles over the widgets in the preview, for selecting and dragging them.
struct WidgetHandles: View {
    @Bindable var model: AppModel
    /// Width of the controls covering the right edge.
    let trailingInset: CGFloat
    @State private var dragStart: CGRect?

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(.rect).onTapGesture { model.selectedWidget = nil }
                ForEach(model.composition.widgets) { widget in
                    if let frame = WidgetLayout.frame(of: widget, in: area.size, trailingInset: trailingInset) {
                        handle(widget, frame, in: area.size)
                    }
                }
            }
        }
    }

    private func handle(_ widget: WidgetSettings, _ frame: CGRect, in size: CGSize) -> some View {
        let isSelected = model.selectedWidget == widget.id, name = SceneCatalog.widgetName(widget.layer.sceneID)
        return RoundedRectangle(cornerRadius: min(frame.width, frame.height) * 0.2)
            .strokeBorder(.white.opacity(isSelected ? 0.9 : 0), lineWidth: 2)
            .contentShape(.rect)
            .frame(width: frame.width, height: frame.height)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? frame
                    dragStart = start
                    model.selectedWidget = widget.id
                    let origin = CGPoint(x: start.minX + drag.translation.width, y: start.minY + drag.translation.height)
                    let place = WidgetLayout.position(at: origin, extent: start.size, in: size, trailingInset: trailingInset)
                    model.updateWidget(widget.id) { $0.x = place.x; $0.y = place.y }
                }
                .onEnded { _ in dragStart = nil })
            .simultaneousGesture(TapGesture().onEnded { model.selectedWidget = widget.id })
            .contextMenu { Button("Remove \(name)", role: .destructive) { model.removeWidget(widget.id) } }
            .accessibilityElement()
            .accessibilityLabel("\(name) widget")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selectedWidget = widget.id }
            .offset(x: frame.minX, y: frame.minY)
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
                        ForEach(descriptor.visibleOptions(widget.layer.values)) { option in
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
            if !model.composition.widgets.isEmpty { Text("Drag widgets in the preview to move them.") }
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
