import Foundation

public struct LayerSettings: Codable, Hashable, Sendable {
    public var sceneID: String
    public var values: [String: OptionValue]
    public init(sceneID: String, values: [String: OptionValue] = [:]) { self.sceneID = sceneID; self.values = values }
}

/// What one display shows.
public struct Composition: Codable, Hashable, Sendable {
    public var backdrop: LayerSettings
    public var clock: LayerSettings?
    public init(backdrop: LayerSettings, clock: LayerSettings?) { self.backdrop = backdrop; self.clock = clock }

    public static let standard = Composition(backdrop: LayerSettings(sceneID: "ridgeline"), clock: LayerSettings(sceneID: "numeral"))
}

public struct AtmosSettings: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public var version = Self.currentVersion
    public var shared = Composition.standard
    /// Overrides keyed by display UUID. Kept when a display is unplugged.
    public var displays: [String: Composition] = [:]

    public init() {}

    public func composition(forDisplay uuid: String?) -> Composition {
        uuid.flatMap { displays[$0] } ?? shared
    }
}

/// The settings file shared by the app (writer) and the wallpaper extension (reader).
public struct SettingsStore: Sendable {
    public enum Failure: Error, Equatable { case newerVersion(Int) }

    public static let changeNotification = "io.github.noahahoward.atmos.settings-changed"
    public let url: URL

    public init(url: URL) { self.url = url }

    /// The real home directory. In a sandboxed process the usual APIs return the container.
    public static var standard: SettingsStore {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) } ?? NSHomeDirectory()
        return SettingsStore(url: URL(filePath: home).appending(path: "Library/Application Support/Atmos/settings.json"))
    }

    /// Returns nil when nothing has been saved yet.
    public func load() throws -> AtmosSettings? {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
        struct Header: Decodable { let version: Int }
        let version = try JSONDecoder().decode(Header.self, from: data).version
        guard version <= AtmosSettings.currentVersion else { throw Failure.newerVersion(version) }
        return try JSONDecoder().decode(AtmosSettings.self, from: data)
    }

    public func save(_ settings: AtmosSettings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }

    /// Moves an unreadable file aside so saving cannot destroy it. Returns its new location.
    @discardableResult
    public func setAside() throws -> URL {
        let backup = url.deletingLastPathComponent().appending(path: "settings-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try FileManager.default.moveItem(at: url, to: backup)
        return backup
    }

    public static func postChange() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changeNotification as CFString), nil, nil, true)
    }
}
