import AtmosCore
import AtmosRendering
import SwiftUI

struct StudioView: View {
    @Bindable var model: AppModel
    @State private var isScrubbing = false
    @State private var hour = 12.0

    var body: some View {
        ScenePreview(look: model.look, quality: model.quality, isLocked: model.editsLockScreen, hour: isScrubbing ? hour : nil, trailingInset: coveredWidth)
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
            Slider(value: Binding(get: { isScrubbing ? hour : DaylightClock.localHour(of: Date()) }, set: { hour = $0; isScrubbing = true }), in: 0...23.99) { Text("Preview time of day") }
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
            Section {
                Picker("Edit the look of", selection: $model.editsLockScreen) {
                    Text("Desktop").tag(false)
                    Text("Lock Screen").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                if model.editsLockScreen {
                    Toggle(isOn: $model.lockScreenDiffers) {
                        Text("Different from desktop")
                        Text(model.lockScreenDiffers ? "Changes below affect only the lock screen and screen saver." : "Changes below also affect the desktop.")
                    }
                    Toggle(isOn: Binding(get: { model.isSystemClockHidden }, set: { model.setSystemClockHidden($0) })) {
                        Text("Hide macOS clock")
                        Text(model.isSystemClockManaged ? "Your organization manages this setting." : "Stays hidden until you turn this off, even without Atmos.")
                    }
                    .disabled(model.isSystemClockManaged)
                } else if !model.lockScreenDiffers {
                    Text("The lock screen looks the same. To change that, choose Lock Screen.").font(.callout).foregroundStyle(.secondary)
                }
            }
            let backdrop = SceneCatalog.backdrop(model.composition.backdrop.sceneID)
            Section("Scene") {
                // Options with the same meaning, such as palette, carry over to the new scene.
                Picker("Scene", selection: Binding(get: { backdrop.id }, set: { model.composition.backdrop.sceneID = $0 })) {
                    ForEach(SceneCatalog.backdrops) { Text($0.name).tag($0.id) }
                }
                ForEach(backdrop.visibleOptions(model.composition.backdrop.values).filter { model.showsPlayer ? ["source", "fit", "start", "end"].contains($0.id) : !["start", "end"].contains($0.id) }) { OptionControl(option: $0, values: $model.composition.backdrop.values, isMediaUsed: model.uses) }
                if model.showsPlayer { Text("Times are minutes and seconds, such as 0:15. The video repeats between them. YouTube shows its title and buttons whenever a video starts, so Atmos waits 10 seconds before showing it.").font(.caption).foregroundStyle(.secondary) }
            }
            Section("Clock") {
                Toggle("Show clock", isOn: Binding(
                    get: { model.composition.clock != nil },
                    set: { isShown in
                        if let clock = model.composition.clock { hiddenClock[model.editsLockScreen] = clock }
                        model.composition.clock = isShown ? hiddenClock[model.editsLockScreen] ?? model.look.desktop.clock ?? model.look.lock?.clock ?? LayerSettings(sceneID: "numeral") : nil
                    }))
                if let clock = model.composition.clock {
                    // Options with the same meaning, such as color, carry over to the new face.
                    Picker("Face", selection: Binding(
                        get: { SceneCatalog.clock(clock.sceneID).id },
                        set: { model.composition.clock?.sceneID = $0 })) {
                        ForEach(SceneCatalog.clocks) { Text($0.name).tag($0.id) }
                    }
                    ForEach(SceneCatalog.clock(clock.sceneID).visibleOptions(clock.values).filter { !model.showsPlayer || !["material", "frost", "depth"].contains($0.id) }) { option in
                        OptionControl(option: option, values: Binding(
                            get: { model.composition.clock?.values ?? [:] },
                            set: { model.composition.clock?.values = $0 }))
                    }
                }
            }
            if model.showsPlayer {
                Section("Effects") { Text("Effects don't apply to YouTube videos, which play in YouTube's own player.").font(.callout).foregroundStyle(.secondary) }
            } else { EffectSection(model: model) }
            SavedLooksSection(model: model)
            Section("Menu Bar on All Displays") {
                Picker(selection: $model.menuBarText) {
                    Text("Automatic").tag(MenuBarText.automatic)
                    Text("White").tag(MenuBarText.white)
                    Text("Black").tag(MenuBarText.black)
                } label: {
                    Text("Menu bar text")
                    Text(model.menuBarText == .automatic ? "macOS chooses. Pick a color if the menu bar is hard to read."
                                                         : "Uses \(model.menuBarText.rawValue) text while windows fill the screen or another app covers the menu bar. The empty desktop isn't changed.")
                }
            }
            Section("Quality on All Displays") {
                Picker("Frame rate", selection: $model.quality.frameRate) {
                    Text("Full (\(model.fastestRate) fps)").tag(Int?.none)
                    ForEach([60, 30].filter { $0 < model.fastestRate }, id: \.self) { Text("\($0) fps").tag(Int?.some($0)) }
                }
                Picker("Resolution", selection: $model.quality.resolution) {
                    Text("Full").tag(1.0)
                    Text("75%").tag(0.75)
                    Text("50%").tag(0.5)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Remembers each clock's look while it is switched off, by whether it belongs to the lock screen.
    @State private var hiddenClock: [Bool: LayerSettings] = [:]
}
