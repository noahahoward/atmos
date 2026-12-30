import AtmosCore
import AtmosRendering
import SwiftUI

/// The real renderer in a view, so the preview matches the wallpaper exactly.
struct ScenePreview: NSViewRepresentable {
    let look: Look
    let quality: Quality
    let menuBarText: MenuBarText
    let isLocked: Bool
    /// Hour to preview, or nil for the current time.
    let hour: Double?
    /// Width of the controls covering the right edge.
    let trailingInset: CGFloat

    func makeNSView(context: Context) -> PreviewView { PreviewView() }
    func updateNSView(_ view: PreviewView, context: Context) { view.show(look, quality, menuBarText, isLocked: isLocked, hour: hour, trailingInset: trailingInset) }
    static func dismantleNSView(_ view: PreviewView, coordinator: ()) { view.surface?.stop() }

    final class PreviewView: NSView {
        fileprivate var surface: WallpaperSurface?
        private var occlusion: (any NSObjectProtocol)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("Wallpaper preview")
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ look: Look, _ quality: Quality, _ menuBarText: MenuBarText, isLocked: Bool, hour: Double?, trailingInset: CGFloat) {
            if surface == nil {
                do {
                    let created = try WallpaperSurface(look: look, quality: quality, size: CGSize(width: 640, height: 400), scale: 2)
                    layer?.addSublayer(created.root)
                    surface = created
                    needsLayout = true
                } catch { setAccessibilityLabel("Preview unavailable: \(error)") }
            }
            surface?.setLook(look)
            surface?.setQuality(quality)
            surface?.setMenuBarText(menuBarText)
            surface?.setClockTrailingInset(trailingInset)
            surface?.setPlayback { $0.mode = isLocked ? .locked : .desktop; $0.mayShowPrivateDetails = true }
            surface?.setDateSource {
                guard let hour else { return Date() }
                return Calendar.current.startOfDay(for: Date()).addingTimeInterval(hour * 3600)
            }
        }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0 else { return }
            // The preview is a small display, so its menu bar is small too.
            if let screen = window?.screen {
                surface?.setMenuBarHeight((screen.frame.maxY - screen.visibleFrame.maxY) * bounds.height / screen.frame.height)
            }
            surface?.resize(to: bounds.size, scale: window?.backingScaleFactor ?? 2)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            occlusion.map(NotificationCenter.default.removeObserver)
            occlusion = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        let visible = self?.window?.occlusionState.contains(.visible) ?? false
                        self?.surface?.setPlayback { $0.isActive = visible }
                    }
                }
            }
        }
    }
}
