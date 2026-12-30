import AppKit
import ExtensionFoundation
import Security

@main
final class SpikeExtension: NSObject, AppExtension {
    override required init() {
        super.init()
        spikeLog("launch pid=\(getpid()) os=\(ProcessInfo.processInfo.operatingSystemVersionString) kit=\(loadWallpaperKit())")
    }
    var configuration: some AppExtensionConfiguration { SpikeConfiguration() }
}

struct SpikeConfiguration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        guard Self.isApple(connection) else { spikeLog("rejected non-Apple caller"); return false }
        let exported = NSXPCInterface(with: WallpaperExtensionXPCProtocol.self)
        let privateTypes = [
            "WallpaperIDXPC", "WallpaperCreationRequestXPC", "WallpaperUpdateRequestXPC", "WallpaperRemoteContextXPC",
            "WallpaperSnapshotXPC", "WallpaperContentTypeSetXPC", "WallpaperChoiceIDXPC", "WallpaperChoiceIDsXPC",
            "WallpaperExtensionChoiceRequestXPC", "WallpaperChoiceRequestAdditionResultXPC", "WallpaperDebugRequestXPC",
            "WallpaperDebugResponseXPC", "WallpaperMigrationVersionXPC", "WallpaperSettingsViewModelsXPC", "AuditTokenXPC",
        ]
        let missing = privateTypes.filter { objc_getClass($0) == nil }
        if !missing.isEmpty { spikeLog("missing classes: \(missing)") }
        let allowed = NSMutableSet(array: privateTypes.compactMap { objc_getClass($0) })
        allowed.addObjects(from: [NSString.self, NSNumber.self, NSData.self, NSArray.self, NSDictionary.self, NSURL.self, NSError.self])
        let classes = allowed as! Set<AnyHashable>
        typealias P = WallpaperExtensionXPCProtocol
        let arguments: [(Selector, Int, Bool)] = [
            (#selector(P.acquire(withId:request:reply:)), 0, false), (#selector(P.acquire(withId:request:reply:)), 1, false),
            (#selector(P.acquire(withId:request:reply:)), 0, true),
            (#selector(P.update(withId:request:reply:)), 0, false), (#selector(P.update(withId:request:reply:)), 1, false),
            (#selector(P.invalidate(withId:reply:)), 0, false),
            (#selector(P.snapshot(withId:reply:)), 0, false), (#selector(P.snapshot(withId:reply:)), 0, true),
            (#selector(P.provideSettingsViewModels(withContentTypes:reply:)), 0, false),
            (#selector(P.provideSettingsViewModels(withContentTypes:reply:)), 0, true),
            (#selector(P.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 0, false),
            (#selector(P.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 1, false),
            (#selector(P.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 0, true),
            (#selector(P.removeChoiceRequest(withChoiceRequest:reply:)), 0, false),
            (#selector(P.selectedChoicesDidChange(for:reply:)), 0, false),
            (#selector(P.invokeContextMenuAction(withMenuItemID:groupItemID:reply:)), 0, false),
            (#selector(P.invokeContextMenuAction(withMenuItemID:groupItemID:reply:)), 1, false),
            (#selector(P.isChoiceDownloaded(with:reply:)), 0, false), (#selector(P.download(withChoiceID:reply:)), 0, false),
            (#selector(P.pauseDownload(for:reply:)), 0, false), (#selector(P.cancelDownload(for:reply:)), 0, false),
            (#selector(P.resumeDownload(for:reply:)), 0, false), (#selector(P.removeDownload(for:reply:)), 0, false),
            (#selector(P.migrateSelectedChoice(for:reply:)), 0, false), (#selector(P.migrateSelectedChoice(for:reply:)), 0, true),
            (#selector(P.migrate(from:to:reply:)), 0, false), (#selector(P.migrate(from:to:reply:)), 1, false),
            (#selector(P.skipShuffledContent(withId:reply:)), 0, false), (#selector(P.canSkipShuffledContent(withId:reply:)), 0, false),
            (#selector(P.handleDebugRequest(for:reply:)), 0, false), (#selector(P.handleDebugRequest(for:reply:)), 0, true),
            (#selector(P.handleNotification(withNamed:reply:)), 0, false),
        ]
        for (selector, index, isReply) in arguments { exported.setClasses(classes, for: selector, argumentIndex: index, ofReply: isReply) }
        connection.exportedInterface = exported
        connection.exportedObject = SpikeHandler()
        connection.remoteObjectInterface = NSXPCInterface(with: WallpaperExtensionProxyXPCProtocol.self)
        connection.resume()
        return true
    }

    /// Fails closed: only Apple-signed hosts may drive the extension.
    private static func isApple(_ connection: NSXPCConnection) -> Bool {
        guard connection.responds(to: NSSelectorFromString("auditToken")) else { return false }
        var token = connection.auditToken
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

/// Live surfaces, keyed by the wallpaper id macOS assigns. Touched only on `queue`.
enum Surfaces {
    final class Surface {
        let context: CAContext, scene: LiveScene
        var teardown: DispatchWorkItem?
        init(context: CAContext, scene: LiveScene) { self.context = context; self.scene = scene }
    }
    static let queue = DispatchQueue(label: "atmos.spike.surfaces")
    static var all: [UUID: Surface] = [:]
    private static var heartbeat: DispatchSourceTimer?

    /// Logs frame counts so a locked stretch can be matched to continued rendering.
    static func startHeartbeat() {
        guard heartbeat == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler {
            let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
            for (id, surface) in all { spikeLog("frames \(id.uuidString.prefix(8)) \(surface.scene.frameCount()) locked=\(locked)") }
        }
        heartbeat = timer
        timer.resume()
    }
}

final class SpikeHandler: NSObject, WallpaperExtensionXPCProtocol {
    func acquire(withId id: Any?, request: Any?, reply: @escaping (Any?, Error?) -> Void) {
        Surfaces.queue.async {
            let uuid = findUUID(in: id) ?? UUID()
            if let existing = Surfaces.all[uuid] {
                existing.teardown?.cancel()
                existing.teardown = nil
                existing.scene.start()
                spikeLog("acquire \(uuid) reused")
                return reply(makeRemoteContextReply(contextID: existing.context.contextId), nil)
            }
            let destination = request.flatMap { findProperty("destination", in: $0) }
            let size = destination.flatMap { findProperty("size", in: $0) as? CGSize } ?? CGSize(width: 1920, height: 1080)
            let scale = destination.flatMap { findProperty("scaleFactor", in: $0) as? CGFloat } ?? 2
            let display = destination.flatMap { findProperty("directDisplayID", in: $0) as? UInt32 }
            let preview = request.flatMap { findProperty("isPreview", in: $0) as? Bool } ?? false
            do {
                guard let context = makeRemoteContext(displayID: display) else { throw CocoaError(.featureUnsupported) }
                let scene = try LiveScene(size: size, scale: scale)
                context.layer = scene.root
                scene.prime()
                CATransaction.flush()
                Surfaces.all[uuid] = Surfaces.Surface(context: context, scene: scene)
                scene.start()
                Surfaces.startHeartbeat()
                spikeLog("acquire \(uuid) created size=\(size) scale=\(scale) display=\(display ?? 0) preview=\(preview)")
                reply(makeRemoteContextReply(contextID: context.contextId), nil)
            } catch {
                spikeLog("acquire failed: \(error)")
                reply(nil, error)
            }
        }
    }

    func update(withId id: Any?, request: Any?, reply: @escaping (Error?) -> Void) {
        let mode = request.flatMap { findProperty("presentationMode", in: $0) }.map { "\($0)" } ?? "?"
        let activity = request.flatMap { findProperty("activityState", in: $0) }.map { "\($0)" } ?? "?"
        spikeLog("update \(findUUID(in: id)?.uuidString.prefix(8) ?? "?") mode=\(mode) activity=\(activity)")
        reply(nil)
    }

    func invalidate(withId id: Any?, reply: @escaping (Error?) -> Void) {
        Surfaces.queue.async {
            if let uuid = findUUID(in: id), let surface = Surfaces.all[uuid] {
                spikeLog("invalidate \(uuid)")
                let work = DispatchWorkItem { surface.scene.stop(); Surfaces.all[uuid] = nil }
                surface.teardown = work
                Surfaces.queue.asyncAfter(deadline: .now() + 10, execute: work)
            }
            reply(nil)
        }
    }

    func snapshot(withId id: Any?, reply: @escaping (Any?, Error?) -> Void) {
        Surfaces.queue.async {
            let surface = findUUID(in: id).flatMap { Surfaces.all[$0] } ?? Surfaces.all.values.first
            let pixels = surface?.scene.currentFrame()
            let ioSurface = pixels.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
            spikeLog("snapshot available=\(ioSurface != nil)")
            reply(ioSurface.flatMap { makeSnapshotReply(surface: unsafeBitCast($0, to: IOSurface.self)) }, nil)
        }
    }

    func provideSettingsViewModels(withContentTypes types: Any?, reply: @escaping (Any?, Error?) -> Void) {
        let thumbnail = URL.cachesDirectory.appending(path: "thumbnail.png")
        do { try writeThumbnail(to: thumbnail) } catch { spikeLog("thumbnail failed: \(error)") }
        let models = makeSettingsReply(spikeSettings(thumbnail: thumbnail, provider: Bundle.main.bundleIdentifier ?? ""))
        spikeLog("settings requested ok=\(models != nil)")
        reply(models, models == nil ? CocoaError(.coderInvalidValue) : nil)
    }

    private func writeThumbnail(to url: URL) throws {
        let scene = try LiveScene(size: CGSize(width: 480, height: 300), scale: 1)
        scene.prime()
        guard let pixels = scene.currentFrame(),
              let png = NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: pixels)).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
    }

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
