import SwiftUI

@main
struct AtmosApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Atmos", id: "studio") {
            StudioView(model: model).frame(minWidth: 860, minHeight: 540)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 660)
    }
}

/// The wallpaper runs in its own extension, so the app has no reason to stay open.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// The off-screen window of a web page or YouTube's player in the preview counts as open, which would keep the app running.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = (note.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                let isOpen = NSApp.windows.contains { ObjectIdentifier($0) != closing && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
                if !isOpen { NSApp.terminate(nil) }
            }
        }
    }
}
