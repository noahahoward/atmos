import AppKit
import AtmosCore
import AtmosRendering
import Observation

@MainActor @Observable
final class AppModel {
    struct Display: Identifiable, Hashable { let id: String, name: String }

    private(set) var settings = AtmosSettings()
    private(set) var displays: [Display] = []
    private(set) var isWallpaperSelected = false
    private(set) var isSystemClockHidden = false
    let isSystemClockManaged = SystemClock.lockScreen.isManaged
    var problem: String?
    /// nil edits the look shared by all displays.
    var editedDisplay: String?
    /// Whether the editor shows and changes the lock screen instead of the desktop.
    var editsLockScreen = false

    private let store = SettingsStore.standard
    private var pendingSave: Task<Void, Never>?
    /// Set when the saved file is from a newer Atmos, which this version must not overwrite.
    private var isReadOnly = false

    init() {
        load()
        refresh()
        followSchedule()
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.followSchedule() } }
        for name in [NSApplication.didChangeScreenParametersNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    Task { await self?.reviveWallpaper() }
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        Task {
            do { try await ExtensionRegistrar.ensureRegistered() } catch { problem = "macOS did not accept the Atmos wallpaper: \(error.localizedDescription)" }
            await reviveWallpaper()
        }
    }

    var look: Look {
        get {
            _ = scheduledLook?.id  // Look again when the schedule moves on.
            return settings.look(forDisplay: editedDisplay)
        }
        set {
            guard newValue != look else { return }
            settings.setLook(newValue, forDisplay: editedDisplay)
            followSchedule()
            scheduleSave()
        }
    }

    /// What the editor's controls change. Without its own look, the lock screen shares the desktop's.
    var composition: Composition {
        get { editsLockScreen ? look.lock ?? look.desktop : look.desktop }
        set { if editsLockScreen, look.lock != nil { look.lock = newValue } else { look.desktop = newValue } }
    }

    private(set) var calendarAccess = CalendarStore.access

    func requestCalendarAccess() {
        Task {
            calendarAccess = await CalendarStore.shared.requestAccess()
            if case .events = calendarAccess { CalendarStore.postAllowed() }
        }
    }

    func openCalendarPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
    }

    // MARK: - Saved looks

    var savedLooks: [SavedLook] { settings.savedLooks }
    /// The look the schedule shows now. The editor then changes that one.
    private(set) var scheduledLook: SavedLook?

    var schedule: LookSchedule {
        get { settings.schedule }
        set {
            guard newValue != settings.schedule else { return }
            settings.schedule = newValue
            followSchedule()
            scheduleSave()
        }
    }

    func followSchedule() { scheduledLook = settings.scheduledLook() }

    func saveLook(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.savedLooks.append(SavedLook(name: name.isEmpty ? "Look \(settings.savedLooks.count + 1)" : name, look: look))
        scheduleSave()
    }

    func use(_ saved: SavedLook) { look = saved.look }

    func replace(_ saved: SavedLook) {
        guard let index = settings.savedLooks.firstIndex(where: { $0.id == saved.id }) else { return }
        settings.savedLooks[index].look = look
        scheduleSave()
    }

    func remove(_ saved: SavedLook) {
        settings.removeSavedLook(saved.id)
        followSchedule()
        scheduleSave()
    }

    func importLook(from url: URL) {
        do {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let saved = try LookFile.read(Data(contentsOf: url))
            settings.savedLooks.append(saved)
            scheduleSave()
            // Someone else chose that address, so say where it leads before it is used.
            let hosts = Set([saved.look.desktop, saved.look.lock].compactMap { look -> String? in
                guard case .text(let text) = look?.backdrop.values["source"], let media = MediaReference(text), media.kind == .link else { return nil }
                return URL(string: media.place)?.host()
            })
            if !hosts.isEmpty { problem = "“\(saved.name)” was imported. Using it opens a page from \(hosts.sorted().joined(separator: " and "))." }
        } catch { problem = error.localizedDescription }
    }

    func export(_ saved: SavedLook) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(saved.name).\(LookFile.fileExtension)"
        panel.message = LookFile.leavesMediaBehind(saved.look) ? "Your photo, video or page isn't included, only how it is shown." : "Weather cities, countdown names and dates aren't included."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try LookFile(sharing: saved).data().write(to: url, options: .atomic) } catch { problem = "Couldn't export the look: \(error.localizedDescription)" }
    }

    /// Whether any saved look shows this photo, video or page.
    func uses(_ item: MediaReference) -> Bool {
        settings.everyComposition.contains { $0.backdrop.values["source"] == .text(item.text) }
    }

    static let mostWidgets = 12
    var selectedWidget: UUID?

    func addWidget(_ sceneID: String) {
        // The first free spot along the edges, so that new widgets neither pile up nor cover the clock.
        let spots: [(Double, Double)] = [(1, 0), (0, 0), (0, 1), (1, 1), (1, 0.33), (0, 0.33), (1, 0.66), (0, 0.66), (0.5, 1), (0.5, 0), (0.25, 1), (0.75, 1)]
        let taken = composition.widgets
        let spot = spots.first { spot in !taken.contains { abs($0.x - spot.0) < 0.15 && abs($0.y - spot.1) < 0.15 } } ?? (0.5, 0.5)
        let widget = WidgetSettings(layer: LayerSettings(sceneID: sceneID), x: spot.0, y: spot.1)
        composition.widgets.append(widget)
        selectedWidget = widget.id
        if sceneID == "calendar" { requestCalendarAccess() }
    }

    /// Whether the widget fills one of the clock's panels.
    func isInClock(_ widget: WidgetSettings) -> Bool { WidgetLayout(composition, in: CGSize(width: 1600, height: 1000)).slot(of: widget) != nil }

    func updateWidget(_ id: UUID, _ change: (inout WidgetSettings) -> Void) {
        guard let index = composition.widgets.firstIndex(where: { $0.id == id }) else { return }
        change(&composition.widgets[index])
    }

    func removeWidget(_ id: UUID) {
        composition.widgets.removeAll { $0.id == id }
        if selectedWidget == id { selectedWidget = nil }
    }

    var lockScreenDiffers: Bool {
        get { look.lock != nil }
        set { look.lock = newValue ? look.lock ?? look.desktop : nil }
    }

    var quality: Quality {
        get { settings.quality }
        set {
            guard newValue != settings.quality else { return }
            settings.quality = newValue
            scheduleSave()
        }
    }

    var menuBarText: MenuBarText {
        get { settings.menuBarText }
        set {
            guard newValue != settings.menuBarText else { return }
            settings.menuBarText = newValue
            scheduleSave()
        }
    }

    /// The fastest refresh rate among the connected displays.
    private(set) var fastestRate = 60

    var editedDisplayHasOwnLook: Bool { editedDisplay.map { settings.displays[$0] != nil } ?? false }

    func useSharedLook() {
        guard let editedDisplay else { return }
        settings.useSharedLook(forDisplay: editedDisplay)
        scheduleSave()
    }

    func openWallpaperSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
    }

    func setSystemClockHidden(_ hidden: Bool) {
        if !SystemClock.lockScreen.setHidden(hidden) { problem = "macOS didn't accept the change to its lock screen clock." }
        isSystemClockHidden = SystemClock.lockScreen.isHidden
    }

    /// When the wallpaper was last revived, so that a failing one is not restarted over and over.
    private var lastRevival: ContinuousClock.Instant?
    private var isReviving = false

    private func reviveWallpaper() async {
        guard !isReviving, lastRevival.map({ ContinuousClock.now - $0 > .seconds(60) }) ?? true else { return }
        isReviving = true
        defer { isReviving = false }
        guard await ExtensionRegistrar.reviveIfNeeded() else { return }
        lastRevival = .now
        try? await Task.sleep(for: .seconds(6))
        if await !WallpaperLiveness.standard.isDrawing() {
            problem = "The wallpaper stopped and couldn't be restarted. Choose Atmos again in Wallpaper settings."
        }
    }

    private func refresh() {
        if calendarAccess != CalendarStore.access {
            calendarAccess = CalendarStore.access
            CalendarStore.shared.refresh()
        }
        displays = NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            return Display(id: CFUUIDCreateString(nil, uuid) as String, name: screen.localizedName)
        }
        fastestRate = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        if let editedDisplay, !displays.contains(where: { $0.id == editedDisplay }) { self.editedDisplay = nil }
        isWallpaperSelected = ExtensionRegistrar.isSelectedAsWallpaper()
        isSystemClockHidden = SystemClock.lockScreen.isHidden
    }

    private func load() {
        do {
            if let saved = try store.load() { settings = saved } else { scheduleSave() }
        } catch SettingsStore.Failure.newerVersion {
            isReadOnly = true
            problem = "Your settings were saved by a newer version of Atmos. Changes here won't be saved."
        } catch {
            do {
                let backup = try store.setAside()
                problem = "Your settings couldn't be read, so Atmos started fresh. The old file is \(backup.lastPathComponent)."
                scheduleSave()
            } catch {
                isReadOnly = true
                problem = "Your settings couldn't be read: \(error.localizedDescription)"
            }
        }
    }

    /// Batches slider drags into a few writes per second.
    private func scheduleSave() {
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.saveNow()
        }
    }

    private func saveNow() {
        guard pendingSave != nil else { return }
        pendingSave = nil
        guard !isReadOnly else { return }
        do {
            try store.save(settings)
            SettingsStore.postChange()
        } catch { problem = "Couldn't save your changes: \(error.localizedDescription)" }
    }
}
