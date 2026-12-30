import AtmosCore
import AtmosRendering
import SwiftUI

struct StudioView: View {
    @Bindable var model: AppModel
    @State private var isLocked = false
    @State private var isScrubbing = false
    @State private var hour = 12.0

    var body: some View {
        ScenePreview(composition: model.composition, isLocked: isLocked, hour: isScrubbing ? hour : nil, trailingInset: coveredWidth)
            .overlay(alignment: .bottom) { previewControls.padding(16).padding(.trailing, coveredWidth) }
            .overlay(alignment: .trailing) {
                if showsInspector {
                    inspector.frame(width: Self.inspectorWidth)
                        .glassEffect(.regular, in: .rect(cornerRadius: 22))
                        .clipShape(.rect(cornerRadius: 22))
                        .padding(Self.inspectorMargin)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .ignoresSafeArea()
    }

    private static let inspectorWidth = 316.0, inspectorMargin = 10.0
    @State private var showsInspector = true
    private var coveredWidth: Double { showsInspector ? Self.inspectorWidth + Self.inspectorMargin : 0 }

    private var previewControls: some View {
        HStack(spacing: 14) {
            Picker("Preview", selection: $isLocked) {
                Text("Desktop").tag(false)
                Text("Lock Screen").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Slider(value: Binding(get: { isScrubbing ? hour : DaylightClock(date: Date()).hour }, set: { hour = $0; isScrubbing = true }), in: 0...23.99) { Text("Preview time of day") }
                .labelsHidden().frame(maxWidth: 220)
            Button("Now") { isScrubbing = false }.disabled(!isScrubbing)
            Button(showsInspector ? "Hide Controls" : "Show Controls", systemImage: "sidebar.trailing") {
                withAnimation(.smooth) { showsInspector.toggle() }
            }
            .labelStyle(.iconOnly).help(showsInspector ? "Hide controls" : "Show controls")
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
    }

    private var inspector: some View {
        Form {
            if let problem = model.problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
                    Button("Dismiss") { model.problem = nil }
                }
            }
            if !model.isWallpaperSelected {
                Section {
                    Text("Choose Atmos in Wallpaper settings to see it on your desktop and lock screen.").font(.callout).foregroundStyle(.secondary)
                    Button("Open Wallpaper Settings") { model.openWallpaperSettings() }
                }
            }
            if model.displays.count > 1 {
                Section {
                    Picker("Edit", selection: $model.editedDisplay) {
                        Text("All displays").tag(String?.none)
                        ForEach(model.displays) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    if model.editedDisplayHasOwnLook { Button("Use the Shared Look") { model.useSharedLook() } }
                }
            }
            let backdrop = SceneCatalog.backdrop(model.composition.backdrop.sceneID)
            Section("Scene") {
                // Options with the same meaning, such as palette, carry over to the new scene.
                Picker("Scene", selection: Binding(get: { backdrop.id }, set: { model.composition.backdrop.sceneID = $0 })) {
                    ForEach(SceneCatalog.backdrops) { Text($0.name).tag($0.id) }
                }
                ForEach(backdrop.visibleOptions(model.composition.backdrop.values)) { OptionControl(option: $0, values: $model.composition.backdrop.values) }
            }
            Section("Clock") {
                Toggle("Show clock", isOn: Binding(
                    get: { model.composition.clock != nil },
                    set: { model.composition.clock = $0 ? hiddenClock : nil }))
                if let clock = model.composition.clock {
                    // Options with the same meaning, such as color, carry over to the new face.
                    Picker("Face", selection: Binding(
                        get: { SceneCatalog.clock(clock.sceneID).id },
                        set: { model.composition.clock?.sceneID = $0; hiddenClock = model.composition.clock ?? hiddenClock })) {
                        ForEach(SceneCatalog.clocks) { Text($0.name).tag($0.id) }
                    }
                    ForEach(SceneCatalog.clock(clock.sceneID).visibleOptions(clock.values)) { option in
                        OptionControl(option: option, values: Binding(
                            get: { model.composition.clock?.values ?? [:] },
                            set: { model.composition.clock?.values = $0; hiddenClock = model.composition.clock ?? hiddenClock }))
                    }
                }
            }
            Section("Lock Screen") {
                Toggle(isOn: Binding(get: { model.isSystemClockHidden }, set: { model.setSystemClockHidden($0) })) {
                    Text("Hide macOS clock")
                    Text(model.isSystemClockManaged ? "Your organization manages this setting." : "Stays hidden until you turn this off, even without Atmos.")
                }
                .disabled(model.isSystemClockManaged)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Remembers the clock's look while it is switched off.
    @State private var hiddenClock = LayerSettings(sceneID: "numeral")
}
