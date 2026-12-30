import AtmosCore
import Foundation

/// Reads the app's settings file. Keeps the last good settings if the file becomes unreadable.
final class SettingsReader {
    static let shared = SettingsReader()
    private let store = SettingsStore.standard
    private let lock = NSLock()
    private var last = AtmosSettings()
    private var onChange: (() -> Void)?

    /// What was read last, without reading the file again.
    var latest: AtmosSettings { lock.withLock { last } }

    func current() -> AtmosSettings {
        lock.withLock {
            do {
                if let settings = try store.load() { last = settings }
                else { extensionLog("no settings saved; using \(last == AtmosSettings() ? "defaults" : "last known")") }
            } catch { extensionLog("settings unreadable, keeping last good: \(error)") }
            return last
        }
    }

    func observe(_ change: @escaping () -> Void) {
        onChange = change
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                Unmanaged<SettingsReader>.fromOpaque(observer).takeUnretainedValue().onChange?()
            },
            SettingsStore.changeNotification as CFString, nil, .deliverImmediately)
    }
}
