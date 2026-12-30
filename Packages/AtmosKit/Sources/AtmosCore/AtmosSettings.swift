import Foundation

public struct LayerSettings: Codable, Hashable, Sendable {
    public var sceneID: String
    public var values: [String: OptionValue]
    public init(sceneID: String, values: [String: OptionValue] = [:]) { self.sceneID = sceneID; self.values = values }
}

/// One widget and its place.
public struct WidgetSettings: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var layer: LayerSettings
    /// 0 is against the left or top margin and 1 against the right or bottom one, on a display of any shape.
    public var x: Double, y: Double
    /// The clock's slot this widget fills, if the clock has that slot open. Otherwise it goes to its own place.
    public var slot: Int?

    public init(id: UUID = UUID(), layer: LayerSettings, x: Double, y: Double, slot: Int? = nil) {
        self.id = id; self.layer = layer; self.x = Self.usable(x); self.y = Self.usable(y); self.slot = slot
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id), layer: try values.decode(LayerSettings.self, forKey: .layer),
                  x: try values.decode(Double.self, forKey: .x), y: try values.decode(Double.self, forKey: .y), slot: try values.decodeIfPresent(Int.self, forKey: .slot))
    }

    private static func usable(_ share: Double) -> Double { share.isFinite ? min(max(share, 0), 1) : 0.5 }
}

/// What one display shows.
public struct Composition: Codable, Hashable, Sendable {
    public var backdrop: LayerSettings
    public var clock: LayerSettings?
    /// Bottom to top.
    public var widgets: [WidgetSettings]
    /// The effects that are on. Their order here does not matter.
    public var effects: [LayerSettings]
    public init(backdrop: LayerSettings, clock: LayerSettings?, widgets: [WidgetSettings] = [], effects: [LayerSettings] = []) {
        self.backdrop = backdrop; self.clock = clock; self.widgets = widgets; self.effects = effects
    }

    /// Widgets and effects arrived after version 0.2.0.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        backdrop = try values.decode(LayerSettings.self, forKey: .backdrop)
        clock = try values.decodeIfPresent(LayerSettings.self, forKey: .clock)
        widgets = try values.decodeIfPresent([WidgetSettings].self, forKey: .widgets) ?? []
        effects = try values.decodeIfPresent([LayerSettings].self, forKey: .effects) ?? []
    }

    public static let standard = Composition(backdrop: LayerSettings(sceneID: "ridgeline"), clock: LayerSettings(sceneID: "numeral"))
}

/// What one display shows on the desktop, and on the lock screen when that differs.
public struct Look: Hashable, Sendable {
    public var desktop: Composition
    /// Also used by the screen saver, which leads into the lock screen. nil looks the same as the desktop.
    public var lock: Composition?
    public init(_ desktop: Composition, lock: Composition? = nil) { self.desktop = desktop; self.lock = lock }
}

/// The color of the menu bar's text. macOS picks it from the wallpaper behind the bar, so Atmos shades that strip to suit.
public enum MenuBarText: String, Codable, Hashable, Sendable, CaseIterable { case automatic, white, black }

/// How much work drawing may take, on every display.
public struct Quality: Codable, Hashable, Sendable {
    /// Most frames per second; nil follows the display.
    public var frameRate: Int?
    /// Share of the display's full resolution, 0.25 to 1.
    public var resolution = 1.0
    public init(frameRate: Int? = nil, resolution: Double = 1) { self.frameRate = frameRate; self.resolution = resolution }
}

public struct AtmosSettings: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public var version = Self.currentVersion
    public var shared = Composition.standard
    /// Overrides keyed by display UUID. Kept when a display is unplugged.
    public var displays: [String: Composition] = [:]
    /// Lock screen looks that differ from the desktop. Displays with their own desktop look never use the shared one.
    public var sharedLock: Composition?
    public var displayLocks: [String: Composition] = [:]
    public var quality = Quality()
    public var menuBarText = MenuBarText.automatic

    public init() {}

    /// Later versions add keys, so only the original ones are required.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        shared = try values.decode(Composition.self, forKey: .shared)
        displays = try values.decode([String: Composition].self, forKey: .displays)
        sharedLock = try values.decodeIfPresent(Composition.self, forKey: .sharedLock)
        displayLocks = try values.decodeIfPresent([String: Composition].self, forKey: .displayLocks) ?? [:]
        quality = try values.decodeIfPresent(Quality.self, forKey: .quality) ?? Quality()
        menuBarText = (try? values.decodeIfPresent(MenuBarText.self, forKey: .menuBarText)) ?? .automatic
        for uuid in [nil] + displays.keys.map(Optional.some) { setLook(Self.upgraded(look(forDisplay: uuid)), forDisplay: uuid) }
    }

    /// Version 0.1.0 had a clock option that hid the clock on the lock screen.
    private static func upgraded(_ look: Look) -> Look {
        guard let shown = look.desktop.clock?.values["lock"] else { return look }
        var look = look
        look.desktop.clock?.values["lock"] = nil
        if shown == .bool(false), look.lock == nil { look.lock = Composition(backdrop: look.desktop.backdrop, clock: nil) }
        return look
    }

    public var everyComposition: [Composition] { [shared, sharedLock].compactMap { $0 } + displays.values + displayLocks.values }

    public func look(forDisplay uuid: String?) -> Look {
        if let uuid, let own = displays[uuid] { return Look(own, lock: displayLocks[uuid]) }
        return Look(shared, lock: sharedLock)
    }

    /// nil sets the look shared by every display without its own.
    public mutating func setLook(_ look: Look, forDisplay uuid: String?) {
        if let uuid { displays[uuid] = look.desktop; displayLocks[uuid] = look.lock } else { shared = look.desktop; sharedLock = look.lock }
    }

    public mutating func useSharedLook(forDisplay uuid: String) { displays[uuid] = nil; displayLocks[uuid] = nil }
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
