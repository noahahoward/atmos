import Foundation

/// The large clock macOS draws over the wallpaper on the lock screen.
///
/// macOS has no public way to change it. The lock screen reads this preference, watches it for changes, and shows the
/// clock when it is missing. A value in the user's own preferences wins over the one System Settings saves for the
/// whole Mac, so no administrator password is needed. See docs/lock-screen-findings.md.
public struct SystemClock: Sendable {
    public static let lockScreen = SystemClock(domain: "com.apple.loginwindow")
    static let key = "UsesLargeDateTime"
    private let domain: String

    init(domain: String) { self.domain = domain }

    public var isHidden: Bool {
        CFPreferencesAppSynchronize(domain as CFString)
        var exists: DarwinBoolean = false
        let isShown = CFPreferencesGetAppBooleanValue(Self.key as CFString, domain as CFString, &exists)
        return exists.boolValue && !isShown
    }

    /// Whether an organization's profile decides, so that Atmos cannot.
    public var isManaged: Bool { CFPreferencesAppValueIsForced(Self.key as CFString, domain as CFString) }

    /// Returns whether macOS kept the change.
    public func setHidden(_ hidden: Bool) -> Bool {
        // Showing removes our value, which leaves macOS as it was. If the clock is hidden for the whole Mac, override that.
        write(hidden ? false : nil)
        if !hidden, isHidden { write(true) }
        return isHidden == hidden
    }

    private func write(_ isShown: Bool?) {
        CFPreferencesSetAppValue(Self.key as CFString, isShown.map { $0 as CFBoolean }, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }
}
