import AppKit
import AtmosCore
import AtmosRendering

/// Answers WallpaperAgent. One instance per connection; all state lives in `SurfaceRegistry`.
final class WallpaperHandler: NSObject, WallpaperExtensionXPCProtocol {
    func acquire(withId id: Any?, request: Any?, reply: @escaping (Any?, Error?) -> Void) {
        guard let uuid = findUUID(in: id), let request, let target = findProperty("destination", in: request),
              let size = findProperty("size", in: target) as? CGSize, size.width > 0, size.height > 0 else {
            extensionLog("acquire request not understood; macOS may have changed its format")
            return reply(nil, CocoaError(.coderReadCorrupt))
        }
        let destination = SurfaceRegistry.Destination(
            size: size, scale: findProperty("scaleFactor", in: target) as? CGFloat ?? 2,
            displayID: findProperty("directDisplayID", in: target) as? UInt32,
            isPreview: findProperty("isPreview", in: request) as? Bool ?? false)
        SurfaceRegistry.shared.acquire(uuid, destination) { result in
            switch result {
            case .success(let contextID): reply(makeRemoteContextReply(contextID: contextID), nil)
            case .failure(let error): reply(nil, error)
            }
        }
    }

    func update(withId id: Any?, request: Any?, reply: @escaping (Error?) -> Void) {
        if let uuid = findUUID(in: id), let request {
            let mode = findProperty("presentationMode", in: request).map(caseName) ?? "default"
            let activity = findProperty("activityState", in: request).map(caseName) ?? "active"
            SurfaceRegistry.shared.update(uuid, mode: PresentationMode(systemName: mode), isActive: activity == "active")
        }
        reply(nil)
    }

    func invalidate(withId id: Any?, reply: @escaping (Error?) -> Void) {
        if let uuid = findUUID(in: id) { SurfaceRegistry.shared.invalidate(uuid) }
        reply(nil)
    }

    func snapshot(withId id: Any?, reply: @escaping (Any?, Error?) -> Void) {
        SurfaceRegistry.shared.currentFrame(findUUID(in: id)) { pixels in
            let surface = pixels.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
            reply(surface.flatMap { makeSnapshotReply(surface: unsafeBitCast($0, to: IOSurface.self)) }, nil)
        }
    }

    func provideSettingsViewModels(withContentTypes types: Any?, reply: @escaping (Any?, Error?) -> Void) {
        let thumbnail = URL.cachesDirectory.appending(path: "thumbnail.png")
        do {
            let image = try FrameRenderer.image(of: SettingsReader.shared.current().look(forDisplay: nil).desktop, width: 640, height: 400, date: Date(), motion: 40)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.createDirectory(at: .cachesDirectory, withIntermediateDirectories: true)
            try png.write(to: thumbnail, options: .atomic)
        } catch { extensionLog("thumbnail failed: \(error)") }
        let models = makeSettingsReply(atmosTile(thumbnail: thumbnail, provider: Bundle.main.bundleIdentifier ?? ""))
        extensionLog("settings tile provided=\(models != nil)")
        reply(models, models == nil ? CocoaError(.coderInvalidValue) : nil)
    }

    /// `.idle` gives "idle"; `.suspended(reason)` gives "suspended".
    private func caseName(_ value: Any) -> String { Mirror(reflecting: value).children.first?.label ?? String(describing: value) }

    // MARK: - Parts of the protocol Atmos does not use

    func isChoiceDownloaded(with choiceID: Any?, reply: @escaping (NSNumber?, Error?) -> Void) { reply(true, nil) }
    func download(withChoiceID choiceID: Any?, reply: @escaping (Error?) -> Void) -> Any? { reply(nil); return nil }
    func addChoiceRequest(withChoiceRequest request: Any?, onBehalfOfProcess process: Any?, reply: @escaping (Any?, Error?) -> Void) { reply(nil, nil) }
    func removeChoiceRequest(withChoiceRequest request: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func selectedChoicesDidChange(for id: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func invokeContextMenuAction(withMenuItemID item: Any?, groupItemID group: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func pauseDownload(for choiceID: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func cancelDownload(for choiceID: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func resumeDownload(for choiceID: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func removeDownload(for choiceID: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func migrateSelectedChoice(for id: Any?, reply: @escaping (Any?, Error?) -> Void) { reply(nil, nil) }
    func migrate(from: Any?, to: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func skipShuffledContent(withId id: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
    func canSkipShuffledContent(withId id: Any?, reply: @escaping (Bool, Error?) -> Void) { reply(false, nil) }
    func handleDebugRequest(for request: Any?, reply: @escaping (Any?, Error?) -> Void) { reply(nil, nil) }
    func handleNotification(withNamed name: Any?, reply: @escaping (Error?) -> Void) { reply(nil) }
}
