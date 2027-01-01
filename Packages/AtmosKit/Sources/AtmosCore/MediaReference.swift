import Foundation

/// Something of the user's own to show as a scene. Stored in options as "kind|place|name".
public struct MediaReference: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case photo, video
        /// An HTML page copied into Atmos.
        case page = "web-page"
        /// An address on the internet, including YouTube.
        case link = "web-link"
    }
    public let kind: Kind
    /// A path inside the media folder, or an https address for a link.
    public let place: String
    public let name: String

    public init?(kind: Kind, place: String, name: String) {
        guard !place.isEmpty, !place.contains("|"), place.count < 2000 else { return nil }
        if kind == .link {
            guard let url = URL(string: place), url.scheme == "https", url.host()?.isEmpty == false, url.user == nil else { return nil }
        } else {
            // Never leave the media folder, whatever the settings file says.
            guard !place.hasPrefix("/"), !place.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        }
        self.kind = kind; self.place = place
        self.name = String(name.filter { $0 != "|" && !$0.isNewline }.prefix(80))
    }

    public init?(_ text: String) {
        let parts = text.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let kind = Kind(rawValue: parts[0]) else { return nil }
        self.init(kind: kind, place: parts[1], name: parts[2])
    }

    public var text: String { "\(kind.rawValue)|\(place)|\(name)" }

    /// A link the user typed, with or without "https://". nil when it is not a usable address.
    public init?(link typed: String) {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        if text.lowercased().hasPrefix("http://") { text = "https://" + text.dropFirst(7) }
        guard let host = URL(string: text)?.host(), host.contains(".") else { return nil }
        self.init(kind: .link, place: text, name: YouTubeVideo(text) == nil ? host.replacing(/^www\./, with: "") : "YouTube video")
    }
}

/// A video named by any kind of YouTube link.
public struct YouTubeVideo: Hashable, Sendable {
    public let id: String
    /// Seconds from the beginning.
    public let start: Int

    public init?(_ link: String) {
        guard let parts = URLComponents(string: link), let host = parts.host?.lowercased().replacing(/^(www|m|music)\./, with: "") else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        let found: String? = switch host {
        case "youtu.be": path.first
        case "youtube.com", "youtube-nocookie.com":
            path.first == "watch" ? query("v") : ["embed", "shorts", "live", "v"].contains(path.first ?? "") ? path.dropFirst().first : nil
        default: nil
        }
        // Also keeps anything else out of the page that plays it.
        guard let found, found.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
        id = found
        start = Self.seconds(query("t") ?? query("start") ?? "")
    }

    /// Reads "90", "90s" or "1h2m3s".
    private static func seconds(_ text: String) -> Int {
        if let plain = Int(text) { return min(max(plain, 0), 86_400) }
        guard let match = text.wholeMatch(of: /(?:(\d{1,2})h)?(?:(\d{1,3})m)?(?:(\d{1,5})s)?/) else { return 0 }
        return (match.1.flatMap { Int($0) } ?? 0) * 3600 + (match.2.flatMap { Int($0) } ?? 0) * 60 + (match.3.flatMap { Int($0) } ?? 0)
    }
}

/// Moments in a video as people write them.
public enum ClipTime {
    /// Reads "90", "1:30" and "1:02:03". nil for anything else.
    public static func seconds(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ (1...5).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let numbers = parts.map { Int($0)! }
        guard numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }

    public static func text(_ seconds: Int) -> String {
        let hours = seconds / 3600, rest = String(format: hours > 0 ? "%02d:%02d" : "%d:%02d", seconds / 60 % 60, seconds % 60)
        return hours > 0 ? "\(hours):\(rest)" : rest
    }
}
