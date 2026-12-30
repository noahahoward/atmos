import AppKit
import AtmosCore
import AtmosRendering

/// The wallpapers macOS is currently showing, keyed by the id it assigns to each Space, display or preview.
final class SurfaceRegistry {
    static let shared = SurfaceRegistry()

    private final class Entry {
        let context: CAContext, surface: WallpaperSurface, displayUUID: String?
        /// The display to check for covering windows; nil for previews.
        let watchedDisplay: CGDirectDisplayID?
        var isCovered = false
        var isUnlocked: Bool?
        var menuBarStrip = WallpaperSurface.MenuBarStrip.none
        /// Checks in a row without a menu bar. It also disappears for a moment during system animations.
        var checksWithoutMenuBar = 0
        var teardown: DispatchWorkItem?
        init(context: CAContext, surface: WallpaperSurface, displayUUID: String?, watchedDisplay: CGDirectDisplayID?) {
            self.context = context; self.surface = surface; self.displayUUID = displayUUID; self.watchedDisplay = watchedDisplay
        }
    }

    struct Destination { var size: CGSize, scale: CGFloat, displayID: CGDirectDisplayID?, isPreview: Bool }

    private let queue = DispatchQueue(label: "io.github.noahahoward.atmos.registry")
    private var entries: [UUID: Entry] = [:]
    /// Rides out the invalidate and re-acquire pair macOS sends when a display flickers.
    private static let teardownDelay = 10.0
    private var coverageTimer: (any DispatchSourceTimer)?
    private var menuBarText = MenuBarText.automatic
    /// The scheduled look being shown, and when to look at the clock again.
    private var scheduledLook: UUID?, nextScheduleCheck = Date.distantPast

    func start() {
        WallpaperLiveness.standard.answerQuestions(on: queue) { [self] in entries.values.contains { $0.watchedDisplay != nil } }
        CalendarStore.shared.requestAccessWhenAppHasIt()
        SettingsReader.shared.observe { [self] in queue.async { self.applySettings() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: nil) { [self] _ in
            let isCalm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            queue.async { self.entries.values.forEach { $0.surface.setCalm(isCalm) } }
        }
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [self] _ in
                queue.async { self.entries.values.forEach { Self.applyPower(to: $0.surface) } }
            }
        }
    }

    func acquire(_ id: UUID, _ destination: Destination, reply: @escaping (Result<UInt32, any Error>) -> Void) {
        queue.async { [self] in
            if let entry = entries[id] {
                entry.teardown?.cancel()
                entry.teardown = nil
                entry.surface.resize(to: destination.size, scale: destination.scale)
                let isUnlocked = Self.isScreenUnlocked()
                entry.surface.setPlayback { $0.isActive = true; $0.mayShowPrivateDetails = isUnlocked }
                extensionLog("acquire \(id) reused")
                return reply(.success(entry.context.contextId))
            }
            do {
                guard let context = makeRemoteContext(displayID: destination.displayID) else { throw RenderingError.resourceCreationFailed("remote context") }
                let uuid = destination.displayID.flatMap(Self.displayUUID)
                let settings = SettingsReader.shared.current()
                let surface = try WallpaperSurface(
                    look: settings.look(forDisplay: uuid), quality: settings.quality,
                    size: destination.size, scale: destination.scale, displayID: destination.displayID,
                    state: PlaybackState(isPreview: destination.isPreview))
                Self.applyPower(to: surface)
                let isUnlocked = Self.isScreenUnlocked()
                surface.setPlayback { $0.mayShowPrivateDetails = isUnlocked }
                menuBarText = settings.menuBarText
                surface.setMenuBarText(menuBarText)
                surface.setCalm(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                if let displayID = destination.displayID, !destination.isPreview { surface.setPointerSource { Self.pointer(on: displayID) } }
                context.layer = surface.root
                CATransaction.flush()
                entries[id] = Entry(context: context, surface: surface, displayUUID: uuid,
                                    watchedDisplay: destination.isPreview ? nil : destination.displayID)
                updateCoverageTimer()
                extensionLog("acquire \(id) created \(Int(destination.size.width))x\(Int(destination.size.height))@\(destination.scale) preview=\(destination.isPreview)")
                reply(.success(context.contextId))
            } catch {
                extensionLog("acquire failed: \(error)")
                reply(.failure(error))
            }
        }
    }

    func update(_ id: UUID, mode: PresentationMode, isActive: Bool) {
        queue.async { [self] in
            guard let surface = entries[id]?.surface else { return extensionLog("update for unknown wallpaper \(id.uuidString.prefix(8))") }
            let pace = surface.takePace()
            let isUnlocked = Self.isScreenUnlocked()
            entries[id]?.isUnlocked = isUnlocked
            surface.setPlayback { $0.mode = mode; $0.isActive = isActive; $0.mayShowPrivateDetails = isUnlocked }
            let status = surface.status
            extensionLog("update \(id.uuidString.prefix(8)) mode=\(mode) unlocked=\(isUnlocked) active=\(isActive) rate=\(status.frameRate) synced=\(status.isSynced) size=\(status.width)x\(status.height) before: \(pace.summary)")
        }
    }

    func invalidate(_ id: UUID) {
        queue.async { [self] in
            guard let entry = entries[id] else { return }
            entry.teardown?.cancel()
            let work = DispatchWorkItem { [weak self] in
                entry.surface.stop()
                self?.entries[id] = nil
                self?.updateCoverageTimer()
                extensionLog("removed \(id)")
            }
            entry.teardown = work
            queue.asyncAfter(deadline: .now() + Self.teardownDelay, execute: work)
        }
    }

    func currentFrame(_ id: UUID?, reply: @escaping (CVPixelBuffer?) -> Void) {
        queue.async { [self] in
            let entry = id.flatMap { entries[$0] } ?? (entries.count == 1 ? entries.values.first : nil)
            reply(entry?.surface.snapshot())
        }
    }

    /// macOS does not report when windows hide the wallpaper, so look twice a second while one is showing.
    private func updateCoverageTimer() {
        guard entries.values.contains(where: { $0.watchedDisplay != nil }) else {
            coverageTimer?.cancel()
            coverageTimer = nil
            return
        }
        guard coverageTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.checkCoverage() }
        coverageTimer = timer
        timer.resume()
    }

    private func followSchedule() {
        guard Date() >= nextScheduleCheck else { return }
        nextScheduleCheck = Date().addingTimeInterval(5)
        let settings = SettingsReader.shared.latest
        guard settings.schedule.isOn, settings.scheduledLook()?.id != scheduledLook else { return }
        extensionLog("schedule moved on")
        applySettings()
    }

    private func checkCoverage() {
        followSchedule()
        let watched = entries.values.filter { entry in entry.watchedDisplay.map { CGDisplayIsAsleep($0) == 0 } ?? false }
        guard !watched.isEmpty else { return }
        let isUnlocked = Self.isScreenUnlocked()
        for entry in watched where entry.isUnlocked != isUnlocked {
            entry.isUnlocked = isUnlocked
            entry.surface.setPlayback { $0.mayShowPrivateDetails = isUnlocked }
            extensionLog("screen unlocked=\(isUnlocked)")
        }
        let windows = WindowCoverage.windowFrames()
        for entry in watched {
            let isCovered = WindowCoverage.isCovered(CGDisplayBounds(entry.watchedDisplay!), by: windows)
            defer { if isUnlocked, menuBarText != .automatic { followMenuBar(entry) } }
            guard isCovered != entry.isCovered else { continue }
            entry.isCovered = isCovered
            entry.surface.setPlayback { $0.isCovered = isCovered }
            extensionLog("desktop covered=\(isCovered) rate=\(entry.surface.status.frameRate) frames=\(entry.surface.status.frames)")
        }
    }

    /// The strip is tinted only while windows fill the display or something hides it. An empty desktop is left as it is.
    private func followMenuBar(_ entry: Entry) {
        let bar = WindowCoverage.menuBar(on: CGDisplayBounds(entry.watchedDisplay!))
        entry.checksWithoutMenuBar = bar == nil ? entry.checksWithoutMenuBar + 1 : 0
        guard bar != nil || entry.checksWithoutMenuBar >= 6 else { return }
        let strip: WallpaperSurface.MenuBarStrip = bar.map { $0.isBacked ? .plain($0.height) : entry.isCovered ? .tinted($0.height) : .none } ?? .none
        guard strip != entry.menuBarStrip else { return }
        entry.menuBarStrip = strip
        entry.surface.setMenuBarStrip(strip)
        extensionLog("menu bar strip=\(strip)")
    }

    private func applySettings() {
        let settings = SettingsReader.shared.current()
        menuBarText = settings.menuBarText
        scheduledLook = settings.scheduledLook()?.id
        for entry in entries.values {
            entry.surface.setLook(settings.look(forDisplay: entry.displayUUID))
            entry.surface.setQuality(settings.quality)
            entry.surface.setMenuBarText(settings.menuBarText)
        }
        extensionLog("settings applied to \(entries.count) surface(s)")
    }

    /// Asked separately from the mode macOS reports, so that private details need both to agree. False when unknown.
    private static func isScreenUnlocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session[kCGSessionOnConsoleKey as String] as? Bool == true else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    /// -1 to 1 from the middle of the display to its edges, and at the edge while the pointer is on another display.
    private static func pointer(on display: CGDirectDisplayID) -> SIMD2<Float> {
        let bounds = CGDisplayBounds(display)
        guard bounds.width > 0, bounds.height > 0, let at = CGEvent(source: nil)?.location else { return .zero }
        func share(_ value: CGFloat, _ start: CGFloat, _ length: CGFloat) -> Float { Float(min(max((value - start) / length * 2 - 1, -1), 1)) }
        return SIMD2(share(at.x, bounds.minX, bounds.width), -share(at.y, bounds.minY, bounds.height))
    }

    private static func applyPower(to surface: WallpaperSurface) {
        let info = ProcessInfo.processInfo
        let isLowPower = info.isLowPowerModeEnabled
        let isHot = info.thermalState == .serious || info.thermalState == .critical
        surface.setPlayback { $0.isLowPower = isLowPower; $0.isHot = isHot }
    }

    private static func displayUUID(_ id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
