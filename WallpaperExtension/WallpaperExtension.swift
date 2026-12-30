import AtmosCore
import ExtensionFoundation
import Foundation
import Security

@main
final class WallpaperExtension: NSObject, AppExtension {
    override required init() {
        super.init()
        let loaded = loadWallpaperKit()
        extensionLog("launch \(ProcessInfo.processInfo.operatingSystemVersionString) kit=\(loaded) clock=\(SettingsReader.shared.current().shared.clock?.values.count ?? -1) options battery=\(SystemReadings.latest().battery != nil)")
        SurfaceRegistry.shared.start()
    }
    var configuration: some AppExtensionConfiguration { WallpaperConfiguration() }
}

struct WallpaperConfiguration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        guard Self.isApple(connection) else { extensionLog("rejected non-Apple caller"); return false }
        let exported = NSXPCInterface(with: WallpaperExtensionXPCProtocol.self)
        let privateTypes = [
            "WallpaperIDXPC", "WallpaperCreationRequestXPC", "WallpaperUpdateRequestXPC", "WallpaperRemoteContextXPC",
            "WallpaperSnapshotXPC", "WallpaperContentTypeSetXPC", "WallpaperChoiceIDXPC", "WallpaperChoiceIDsXPC",
            "WallpaperExtensionChoiceRequestXPC", "WallpaperChoiceRequestAdditionResultXPC", "WallpaperDebugRequestXPC",
            "WallpaperDebugResponseXPC", "WallpaperMigrationVersionXPC", "WallpaperSettingsViewModelsXPC", "AuditTokenXPC",
        ]
        let missing = privateTypes.filter { objc_getClass($0) == nil }
        if !missing.isEmpty { extensionLog("missing classes: \(missing)") }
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
        connection.exportedObject = WallpaperHandler()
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
