import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The user's photos, videos and pages, copied next to the settings where the wallpaper may read them.
/// Copies on the same disk share their storage with the original.
public struct MediaLibrary: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case unsupported(String), noPage, wallpaperEngineScene
        public var errorDescription: String? {
            switch self {
            case .unsupported(let name): "Atmos can't use \(name). Choose a photo, a video, an HTML page or a folder with one."
            case .noPage: "That folder has no index.html."
            case .wallpaperEngineScene: "That is a Wallpaper Engine scene, which only Wallpaper Engine can open. Its web and video wallpapers work."
            }
        }
    }

    public static var standard: MediaLibrary { MediaLibrary(folder: SettingsStore.standard.url.deletingLastPathComponent().appending(path: "Media")) }
    public let folder: URL
    private var index: URL { folder.appending(path: "library.json") }

    public init(folder: URL) { self.folder = folder }

    /// Where a reference's file is. nil for links.
    public func url(of item: MediaReference) -> URL? { item.kind == .link ? nil : folder.appending(path: item.place) }

    public func items() -> [MediaReference] {
        guard let data = try? Data(contentsOf: index), let texts = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return texts.compactMap { MediaReference($0) }
    }

    private func save(_ items: [MediaReference]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(items.map(\.text)).write(to: index, options: .atomic)
    }

    /// Remembers a link, or moves it to the top if it is known.
    public func remember(_ item: MediaReference) throws { try save([item] + items().filter { $0.place != item.place }) }

    public func add(_ source: URL) throws -> MediaReference {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder) else { throw CocoaError(.fileNoSuchFile) }
        let item = try isFolder.boolValue ? addFolder(source) : addFile(source, name: source.deletingPathExtension().lastPathComponent)
        try remember(item)
        return item
    }

    private func addFile(_ source: URL, name: String) throws -> MediaReference {
        let type = UTType(filenameExtension: source.pathExtension) ?? .data, id = UUID().uuidString
        if type.conforms(to: .html) { return try copy(source, to: "\(id)/index.html", .page, name) }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return try copy(source, to: "\(id).\(source.pathExtension.lowercased())", .video, name) }
        guard type.conforms(to: .image), let image = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(image) > 0 else {
            throw Failure.unsupported(source.lastPathComponent)
        }
        let isAnimated = CGImageSourceGetCount(image) > 1 && [UTType.gif, .png, .webP].contains { type.conforms(to: $0) }
        guard isAnimated else { return try copy(source, to: "\(id).\(source.pathExtension.lowercased())", .photo, name) }
        // The web engine already knows how to play these.
        let file = "image.\(source.pathExtension.lowercased())", item = try copy(source, to: "\(id)/\(file)", .page, name)
        let page = "<!DOCTYPE html><style>html,body{margin:0;height:100%;background:#000}img{width:100%;height:100%;object-fit:cover}</style><img src=\"\(file)\">"
        try Data(page.utf8).write(to: folder.appending(path: "\(id)/index.html"))
        return MediaReference(kind: .page, place: "\(id)/index.html", name: item.name) ?? item
    }

    private func addFolder(_ source: URL) throws -> MediaReference {
        let project = WallpaperEngineProject(folder: source), name = project?.title ?? source.lastPathComponent
        if let project {
            guard let file = project.file, project.type == "web" || project.type == "video" else { throw Failure.wallpaperEngineScene }
            if project.type == "video" { return try addFile(source.appending(path: file), name: name) }
        }
        let entry = project?.file ?? "index.html", id = UUID().uuidString
        guard FileManager.default.fileExists(atPath: source.appending(path: entry).path), MediaReference(kind: .page, place: "\(id)/\(entry)", name: name) != nil else { throw Failure.noPage }
        _ = try copy(source, to: id, .page, name)
        return MediaReference(kind: .page, place: "\(id)/\(entry)", name: name)!
    }

    private func copy(_ source: URL, to place: String, _ kind: MediaReference.Kind, _ name: String) throws -> MediaReference {
        guard let item = MediaReference(kind: kind, place: place, name: name) else { throw Failure.unsupported(source.lastPathComponent) }
        let target = folder.appending(path: place)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        return item
    }

    /// Deletes Atmos's copy. The original stays where it was.
    public func remove(_ item: MediaReference) throws {
        if item.kind != .link, let top = item.place.split(separator: "/").first {
            let copy = folder.appending(path: String(top))
            if FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.removeItem(at: copy) }
        }
        try save(items().filter { $0.place != item.place })
    }
}

/// The description that comes with each Wallpaper Engine wallpaper.
public struct WallpaperEngineProject {
    public let title: String?, type: String, file: String?
    /// The author's default settings, as JSON the page expects.
    public let properties: String?

    public init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appending(path: "project.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        title = json["title"] as? String
        type = (json["type"] as? String ?? "").lowercased()
        file = json["file"] as? String
        let values = ((json["general"] as? [String: Any])?["properties"] as? [String: Any])
        properties = values.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }
    }
}
