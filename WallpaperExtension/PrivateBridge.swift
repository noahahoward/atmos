// Adapted from Phosphene (MIT). See THIRD_PARTY.md.
import Foundation
import IOSurface
import ObjectiveC

@discardableResult
func loadWallpaperKit() -> Bool {
    dlopen("/System/Library/PrivateFrameworks/WallpaperExtensionKit.framework/WallpaperExtensionKit", RTLD_LAZY) != nil
}

/// Allocates a private wrapper class and stores one value in its single ivar,
/// refusing if the class no longer has room for it.
private func makeWrapper<T>(_ className: String, ivar: String, storing value: T) -> AnyObject? {
    guard let cls = objc_getClass(className) as? AnyClass,
          let raw = class_createInstance(cls, 0) else { extensionLog("missing class \(className)"); return nil }
    let object = raw as AnyObject
    let offset = class_getInstanceVariable(cls, ivar).map { ivar_getOffset($0) } ?? 8
    guard offset >= 8, offset + MemoryLayout<T>.size <= class_getInstanceSize(cls) else {
        extensionLog("unexpected layout for \(className)"); return nil
    }
    Unmanaged.passUnretained(object).toOpaque().advanced(by: offset).storeBytes(of: value, as: T.self)
    return object
}

func makeRemoteContextReply(contextID: UInt32) -> AnyObject? {
    makeWrapper("WallpaperRemoteContextXPC", ivar: "box", storing: contextID)
}

func makeSnapshotReply(surface: IOSurface) -> AnyObject? {
    makeWrapper("WallpaperSnapshotXPC", ivar: "rawValue", storing: UnsafeRawPointer(Unmanaged.passRetained(surface).toOpaque()))
}

func makeRemoteContext(displayID: UInt32?) -> CAContext? {
    let raw: Any? = displayID.map { CAContext.remoteContext(withOptions: ["displayId": $0]) as Any } ?? CAContext.remoteContext()
    guard let context = raw as? CAContext, context.contextId != 0 else { return nil }
    return context
}

func findProperty(_ label: String, in value: Any, depth: Int = 0) -> Any? {
    guard depth < 6 else { return nil }
    for child in Mirror(reflecting: value).children {
        if child.label == label { return child.value }
        if let found = findProperty(label, in: child.value, depth: depth + 1) { return found }
    }
    return nil
}

func findUUID(in value: Any?, depth: Int = 0) -> UUID? {
    guard let value, depth < 6 else { return nil }
    if let uuid = value as? UUID { return uuid }
    for child in Mirror(reflecting: value).children {
        if let found = findUUID(in: child.value, depth: depth + 1) { return found }
    }
    return nil
}

/// Re-decodes our Codable mirror as the private view-model class.
func makeSettingsReply(_ models: SettingsViewModels) -> AnyObject? {
    guard let cls = objc_getClass("WallpaperSettingsViewModelsXPC") as? AnyClass else { return nil }
    do {
        let data = try NSKeyedArchiver.archivedData(withRootObject: ShimViewModelsXPC(value: models), requiringSecureCoding: false)
        let decoder = try NSKeyedUnarchiver(forReadingFrom: data)
        decoder.requiresSecureCoding = false
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(cls, forClassName: "ShimViewModelsXPC")
        let result = decoder.decodeObject(forKey: NSKeyedArchiveRootObjectKey)
        if let error = decoder.error { extensionLog("settings decode error: \(error)") }
        decoder.finishDecoding()
        return result as AnyObject?
    } catch {
        extensionLog("settings encode error: \(error)")
        return nil
    }
}
