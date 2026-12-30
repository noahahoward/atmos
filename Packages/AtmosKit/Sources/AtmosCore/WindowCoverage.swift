import CoreGraphics
import Foundation

/// Works out how much of the desktop can be seen behind windows.
public enum WindowCoverage {
    /// Below this visible share the desktop counts as covered. Allows for the Dock strip and gaps between tiled windows.
    public static let visibleThreshold = 0.10

    public static func isCovered(_ display: CGRect, by windows: [CGRect]) -> Bool {
        visibleFraction(of: display, behind: windows) < visibleThreshold
    }

    /// The share of `display` outside every window, counting overlaps once.
    public static func visibleFraction(of display: CGRect, behind windows: [CGRect]) -> Double {
        guard display.width > 0, display.height > 0 else { return 0 }
        let clipped = windows.map { $0.intersection(display) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        // Window edges split the display into columns; within one, coverage depends only on height.
        let edges = Set(clipped.flatMap { [$0.minX, $0.maxX] }).sorted()
        var covered = 0.0
        for (left, right) in zip(edges, edges.dropFirst()) {
            let spans = clipped.filter { $0.minX <= left && $0.maxX >= right }.sorted { $0.minY < $1.minY }
            var bottom = display.minY, height = 0.0
            for span in spans where span.maxY > bottom {
                height += span.maxY - max(span.minY, bottom)
                bottom = span.maxY
            }
            covered += height * (right - left)
        }
        return max(0, 1 - covered / (display.width * display.height))
    }

    /// Frames of ordinary, fully opaque app windows on screen, in the same coordinates as `CGDisplayBounds`.
    public static func windowFrames() -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == 0, (window[kCGWindowAlpha as String] as? Double ?? 1) >= 1,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    /// Height of the menu bar on a display, or nil when it shows none.
    public static func menuBarHeight(on display: CGRect) -> CGFloat? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return menuBarHeight(on: display, in: list.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        })
    }

    /// The menu bar is as wide as its display and touches its top. Its level is shared with small windows, such as menus.
    static func menuBarHeight(on display: CGRect, in windows: [CGRect]) -> CGFloat? {
        windows.first { abs($0.minY - display.minY) < 1 && abs($0.minX - display.minX) < 1 && abs($0.width - display.width) < 1 && $0.height > 10 && $0.height < 100 }?.height
    }
}
