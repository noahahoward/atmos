import Foundation

/// A user-chosen value, stored as a plain JSON bool, number or string.
public enum OptionValue: Codable, Hashable, Sendable {
    case bool(Bool), number(Double), text(String)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else { self = .text(try container.decode(String.self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

public struct SceneOption: Hashable, Sendable, Identifiable {
    public struct Choice: Hashable, Sendable, Identifiable {
        public let id: String, label: String
        public init(_ id: String, _ label: String) { self.id = id; self.label = label }
    }

    public enum Kind: Hashable, Sendable {
        case toggle
        case range(ClosedRange<Double>)
        case choice([Choice])
        /// An sRGB "#RRGGBB" color with suggested swatches.
        case color([String])
        /// A moment chosen by the user, see `SceneOption.date(from:)`. Empty means not chosen yet.
        case date
        /// A short line of the user's own text.
        case text(limit: Int)
        /// A moment in a video, such as "1:30". Empty means not chosen.
        case time
        /// A `MediaReference` as text. Empty means not chosen yet.
        case media
    }

    // Local time without a zone: midnight on a birthday stays midnight when traveling.
    private static let dateFormat = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)
    public static func date(from text: String) -> Date? { try? dateFormat.parse(text) }
    public static func text(from date: Date) -> String { date.formatted(dateFormat) }

    /// Another option of the same scene having a certain value, or text that starts a certain way.
    public struct Condition: Hashable, Sendable {
        public let option: String, value: OptionValue
        let isPrefix: Bool
        public init(_ option: String, _ value: OptionValue) { self.option = option; self.value = value; isPrefix = false }
        public init(_ option: String, startingWith text: String) { self.option = option; value = .text(text); isPrefix = true }
        func holds(for actual: OptionValue?) -> Bool {
            if isPrefix, case .text(let start) = value, case .text(let text) = actual { return text.hasPrefix(start) }
            return actual == value
        }
    }

    public let id: String, label: String, kind: Kind, defaultValue: OptionValue
    /// When set, the option only matters, and is only shown, while this holds.
    public let shownWhen: Condition?

    public init(_ id: String, _ label: String, _ kind: Kind, default defaultValue: OptionValue, shownWhen: Condition? = nil) {
        self.id = id; self.label = label; self.kind = kind; self.defaultValue = defaultValue; self.shownWhen = shownWhen
    }

    /// The stored value if it suits this option, clamped to range; otherwise the default.
    public func resolve(_ value: OptionValue?) -> OptionValue {
        switch (kind, value) {
        case (.toggle, .bool): return value!
        case (.range(let range), .number(let number)) where number.isFinite:
            return .number(min(max(number, range.lowerBound), range.upperBound))
        case (.choice(let choices), .text(let id)) where choices.contains { $0.id == id }: return value!
        case (.color, .text(let hex)) where RGB(hex: hex) != nil: return value!
        case (.date, .text(let text)) where text.isEmpty || Self.date(from: text) != nil: return value!
        case (.time, .text(let text)) where text.isEmpty || ClipTime.seconds(text) != nil: return value!
        case (.media, .text(let text)) where text.isEmpty || MediaReference(text) != nil: return value!
        case (.text(let limit), .text(let text)): return .text(String(text.filter { !$0.isNewline }.prefix(limit)))
        default: return defaultValue
        }
    }
}

/// Everything the UI and engine need to know about a scene without loading it.
public struct SceneDescriptor: Hashable, Sendable, Identifiable {
    public let id: String, name: String, options: [SceneOption]

    public init(id: String, name: String, options: [SceneOption]) {
        self.id = id; self.name = name; self.options = options
    }

    /// The options worth showing for the current values.
    public func visibleOptions(_ values: [String: OptionValue]) -> [SceneOption] {
        let resolved = resolve(values)
        return options.filter { option in option.shownWhen.map { $0.holds(for: resolved.values[$0.option]) } ?? true }
    }

    public func resolve(_ values: [String: OptionValue]) -> ResolvedOptions {
        ResolvedOptions(values: Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0.resolve(values[$0.id])) }))
    }
}

/// Validated values: every option of the scene is present with the right type.
public struct ResolvedOptions: Hashable, Sendable {
    let values: [String: OptionValue]

    public func bool(_ key: String) -> Bool {
        guard case .bool(let value) = values[key] else { preconditionFailure("no toggle \(key)") }
        return value
    }
    public func number(_ key: String) -> Double {
        guard case .number(let value) = values[key] else { preconditionFailure("no range \(key)") }
        return value
    }
    public func text(_ key: String) -> String {
        guard case .text(let value) = values[key] else { preconditionFailure("no choice \(key)") }
        return value
    }
    public func color(_ key: String) -> RGB { RGB(hex: text(key)) ?? RGB(1, 1, 1) }
}

public struct RGB: Hashable, Sendable {
    public var red, green, blue: Double

    public init(_ red: Double, _ green: Double, _ blue: Double) { self.red = red; self.green = green; self.blue = blue }

    public init?(hex: String) {
        guard hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy(\.isHexDigit),
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(Double(value >> 16 & 255) / 255, Double(value >> 8 & 255) / 255, Double(value & 255) / 255)
    }

    public var hex: String {
        let parts = [red, green, blue].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }

    public func mixed(with other: RGB, _ amount: Double) -> RGB {
        RGB(red + (other.red - red) * amount, green + (other.green - green) * amount, blue + (other.blue - blue) * amount)
    }
}
