import Foundation

/// The hour a scene should light itself for.
///
/// Scenes are designed for a day that runs from 06:00 to 19:00. The real day is stretched to fit, so that a scene's dawn
/// and dusk happen when the sun really rises and sets.
public struct DaylightClock: Hashable, Sendable {
    private static let sunrise = 6.0, sunset = 19.0
    /// In the scene's day. Use the date for the time people read.
    public let hour: Double

    public init(hour: Double) { self.hour = SunTimes.wrapped(hour) }

    /// - Parameter localHour: the real time of day.
    public init(localHour: Double, sun: SunTimes) {
        let since = sun.hoursSinceSunrise(localHour), length = Self.sunset - Self.sunrise
        self.init(hour: since < sun.dayLength ? Self.sunrise + since / sun.dayLength * length
                                              : Self.sunset + (since - sun.dayLength) / sun.nightLength * (24 - length))
    }

    public init(date: Date) { self.init(localHour: Self.localHour(of: date), sun: SunTimes(on: date)) }

    public static func localHour(of date: Date, calendar: Calendar = .current) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60 + Double(parts.second ?? 0) / 3600
    }

    public var isDay: Bool { (Self.sunrise..<Self.sunset).contains(hour) }

    /// 0 when the visible body (sun by day, moon by night) rises, 1 when it sets.
    public var arc: Double {
        if isDay { return (hour - Self.sunrise) / (Self.sunset - Self.sunrise) }
        let sinceSunset = hour >= Self.sunset ? hour - Self.sunset : hour + 24 - Self.sunset
        return sinceSunset / (24 - Self.sunset + Self.sunrise)
    }
}
