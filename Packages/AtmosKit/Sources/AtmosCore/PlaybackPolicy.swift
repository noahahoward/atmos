import Foundation

public enum PresentationMode: Sendable, Hashable {
    case desktop, locked, idle, unknown
    /// Maps the case names macOS sends. Unknown names look like the desktop but never show private details.
    public init(systemName: String) {
        switch systemName {
        case "locked": self = .locked
        case "idle": self = .idle
        case "default", "desktop": self = .desktop
        default: self = .unknown
        }
    }
}

/// Decides how often a surface redraws. Pure, so every rule can be tested.
public struct PlaybackState: Sendable, Hashable {
    /// A System Settings preview, as opposed to the real wallpaper.
    public var isPreview = false
    public var mode = PresentationMode.desktop
    public var isActive = true
    public var isDisplayAsleep = false
    /// Windows hide the desktop. Has no effect on the lock screen or screen saver.
    public var isCovered = false
    public var isLowPower = false
    public var isHot = false
    /// The user's limit; nil follows the display.
    public var frameRateLimit: Int?
    public var displayRate = 60

    public init(isPreview: Bool = false) { self.isPreview = isPreview }

    /// Set only once the screen is known to be unlocked.
    public var mayShowPrivateDetails = false

    public var showsLockLook: Bool { mode == .locked || mode == .idle }
    public var hidesPrivateDetails: Bool { !mayShowPrivateDetails || isPreview || mode != .desktop }

    /// Frames per second; 0 means hold the last frame.
    public var frameRate: Int {
        if isDisplayAsleep || !isActive { return 0 }
        // An idle preview is hidden. An idle wallpaper is the screen saver, which is visible.
        if isPreview { return mode == .idle ? 0 : 15 }
        // Tick slowly rather than stop, so the clock is already right when the desktop reappears.
        if isCovered && !showsLockLook { return 1 }
        let wanted = min(frameRateLimit ?? displayRate, displayRate)
        return isLowPower || isHot ? min(wanted, 30) : wanted
    }
}
