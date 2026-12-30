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

    /// The menu bar of one display.
    public struct MenuBar: Hashable, Sendable {
        public var height: CGFloat
        /// Whether another app's window lies between the menu bar and the wallpaper, hiding the strip behind the text.
        public var isBacked: Bool
    }

    /// nil when the display shows no menu bar.
    public static func menuBar(on display: CGRect) -> MenuBar? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return menuBar(on: display, in: list.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, (window[kCGWindowAlpha as String] as? Double ?? 1) >= 0.9,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return nil }
            return (layer, bounds)
        })
    }

    static func menuBar(on display: CGRect, in windows: [(layer: Int, frame: CGRect)]) -> MenuBar? {
        let level = Int(CGWindowLevelForKey(.mainMenuWindow)), dock = Int(CGWindowLevelForKey(.dockWindow))
        guard let height = menuBarHeight(on: display, in: windows.filter { $0.layer == level }.map(\.frame)) else { return nil }
        let strip = CGRect(x: display.minX, y: display.minY, width: display.width, height: height)
        // The Dock and what lies above it can span the display while drawing nothing.
        return MenuBar(height: height, isBacked: isCovered(strip, by: windows.filter { (0..<dock).contains($0.layer) }.map(\.frame)))
    }

    /// The menu bar is as wide as its display and touches its top. Its level is shared with small windows, such as menus.
    static func menuBarHeight(on display: CGRect, in windows: [CGRect]) -> CGFloat? {
        windows.first { abs($0.minY - display.minY) < 1 && abs($0.minX - display.minX) < 1 && abs($0.width - display.width) < 1 && $0.height > 10 && $0.height < 100 }?.height
    }
}
