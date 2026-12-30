import AtmosCore
import AtmosRendering
import SwiftUI

/// The real renderer in a view, so the preview matches the wallpaper exactly.
struct ScenePreview: NSViewRepresentable {
    let look: Look
    let quality: Quality
    let isLocked: Bool
    /// Hour to preview, or nil for the current time.
    let hour: Double?
    /// Width of the controls covering the right edge.
    let trailingInset: CGFloat

    func makeNSView(context: Context) -> PreviewView { PreviewView() }
    func updateNSView(_ view: PreviewView, context: Context) { view.show(look, quality, isLocked: isLocked, hour: hour, trailingInset: trailingInset) }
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

        func show(_ look: Look, _ quality: Quality, isLocked: Bool, hour: Double?, trailingInset: CGFloat) {
            if surface == nil {
                do {
                    let created = try WallpaperSurface(look: look, quality: quality, size: CGSize(width: 640, height: 400), scale: 2)
                    layer?.addSublayer(created.root)
                    created.setCalm(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                    created.setPointerSource(movesFaces: false) {
                        guard let screen = CGDisplayBounds(CGMainDisplayID()) as CGRect?, let at = CGEvent(source: nil)?.location else { return .zero }
                        return SIMD2(Float(at.x / screen.width * 2 - 1), Float(1 - at.y / screen.height * 2)).clamped(lowerBound: SIMD2(repeating: -1), upperBound: SIMD2(repeating: 1))
                    }
                    surface = created
                    needsLayout = true
                } catch { setAccessibilityLabel("Preview unavailable: \(error)") }
            }
            surface?.setLook(look)
            surface?.setQuality(quality)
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
