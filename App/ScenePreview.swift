import AtmosCore
import AtmosRendering
import SwiftUI

/// The real renderer in a view, so the preview matches the wallpaper exactly.
struct ScenePreview: NSViewRepresentable {
    let composition: Composition
    let isLocked: Bool
    /// Hour to preview, or nil for the current time.
    let hour: Double?
    /// Width of the controls covering the right edge.
    let trailingInset: CGFloat

    func makeNSView(context: Context) -> PreviewView { PreviewView() }
    func updateNSView(_ view: PreviewView, context: Context) { view.show(composition, isLocked: isLocked, hour: hour, trailingInset: trailingInset) }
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

        func show(_ composition: Composition, isLocked: Bool, hour: Double?, trailingInset: CGFloat) {
            if surface == nil {
                do {
                    let created = try WallpaperSurface(composition: composition, size: CGSize(width: 640, height: 400), scale: 2)
                    layer?.addSublayer(created.root)
                    surface = created
                    needsLayout = true
                } catch { setAccessibilityLabel("Preview unavailable: \(error)") }
            }
            surface?.setComposition(composition)
            self.trailingInset = trailingInset
            applyInset()
            surface?.setPlayback { $0.mode = isLocked ? .locked : .desktop }
            surface?.setDateSource {
                guard let hour else { return Date() }
                return Calendar.current.startOfDay(for: Date()).addingTimeInterval(hour * 3600)
            }
        }

        private var trailingInset: CGFloat = 0
        private func applyInset() { surface?.setClockTrailingInset(Float(trailingInset * (window?.backingScaleFactor ?? 2))) }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0 else { return }
            applyInset()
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
