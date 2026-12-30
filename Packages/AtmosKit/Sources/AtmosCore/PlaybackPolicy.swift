import Foundation

public enum PresentationMode: Sendable, Hashable {
    case desktop, locked, idle
    /// Maps the case names macOS sends. Unknown names behave like the desktop.
    public init(systemName: String) {
        switch systemName {
        case "locked": self = .locked
        case "idle": self = .idle
        default: self = .desktop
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

    public init(isPreview: Bool = false) { self.isPreview = isPreview }

    /// Frames per second; 0 means hold the last frame.
    public var frameRate: Int {
        if isDisplayAsleep || !isActive { return 0 }
        // An idle preview is hidden. An idle wallpaper is the screen saver, which is visible.
        if isPreview { return mode == .idle ? 0 : 15 }
        // Tick slowly rather than stop, so the clock is already right when the desktop reappears.
        if isCovered && mode == .desktop { return 1 }
        return isLowPower || isHot ? 10 : 30
    }
}
