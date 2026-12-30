import Foundation

/// Sun and moon position for a local hour.
/// Uses a fixed 06:00 sunrise and 19:00 sunset; real solar times need the user's location.
public struct DaylightClock: Hashable, Sendable {
    public static let sunrise = 6.0, sunset = 19.0
    public let hour: Double

    public init(hour: Double) { self.hour = (hour.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24) }

    public init(date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        self.init(hour: Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60 + Double(parts.second ?? 0) / 3600)
    }

    public var isDay: Bool { (Self.sunrise..<Self.sunset).contains(hour) }

    /// 0 when the visible body (sun by day, moon by night) rises, 1 when it sets.
    public var arc: Double {
        if isDay { return (hour - Self.sunrise) / (Self.sunset - Self.sunrise) }
        let sinceSunset = hour >= Self.sunset ? hour - Self.sunset : hour + 24 - Self.sunset
        return sinceSunset / (24 - Self.sunset + Self.sunrise)
    }
}
