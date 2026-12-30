import Foundation

/// A look in a file, for sharing with other people.
public struct LookFile: Codable, Sendable {
    public enum Failure: LocalizedError {
        case notALook, newer
        public var errorDescription: String? {
            switch self {
            case .notALook: "That file isn't an Atmos look."
            case .newer: "That look was made with a newer version of Atmos."
            }
        }
    }
    public static let fileExtension = "atmoslook"
    private var format = "atmos-look", version = 1
    public var name: String, look: Look

    /// The user's own photos, videos and pages stay behind, and so does everything personal.
    public init(sharing saved: SavedLook) {
        name = saved.name
        look = Look(Self.withoutPersonal(saved.look.desktop), lock: saved.look.lock.map(Self.withoutPersonal))
    }

    /// Whether sharing leaves a photo, video or page behind.
    public static func leavesMediaBehind(_ look: Look) -> Bool {
        [look.desktop, look.lock].compactMap { $0 }.contains { composition in
            guard case .text(let text) = composition.backdrop.values["source"], let media = MediaReference(text) else { return false }
            return media.kind != .link
        }
    }

    private static func withoutPersonal(_ composition: Composition) -> Composition {
        var composition = composition
        if case .text(let text) = composition.backdrop.values["source"], let media = MediaReference(text), media.kind != .link { composition.backdrop.values["source"] = nil }
        // A weather city says where someone lives, and a countdown can name a person.
        for index in composition.widgets.indices { composition.widgets[index].layer.values["place"] = nil }
        composition.clock?.values["title"] = nil
        composition.clock?.values["target"] = nil
        return composition
    }

    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Reads someone else's file. Its options are checked again whenever they are used, so odd values can do no harm.
    public static func read(_ data: Data) throws -> SavedLook {
        guard data.count < 1_000_000, let file = try? JSONDecoder().decode(LookFile.self, from: data), file.format == "atmos-look" else { throw Failure.notALook }
        guard file.version <= 1 else { throw Failure.newer }
        var saved = SavedLook(name: String(file.name.filter { !$0.isNewline }.prefix(60)), look: file.look)
        saved.look.desktop = usable(saved.look.desktop)
        saved.look.lock = saved.look.lock.map(usable)
        return saved
    }

    private static func usable(_ composition: Composition) -> Composition {
        var composition = withoutPersonal(composition)
        composition.widgets = Array(composition.widgets.prefix(12))
        // Fresh identities, since two widgets must never share one.
        composition.widgets = composition.widgets.map { WidgetSettings(layer: $0.layer, x: $0.x, y: $0.y, slot: $0.slot) }
        return composition
    }
}
