import Foundation

/// When the sun rises and sets on one local day.
public struct SunTimes: Hashable, Sendable {
    /// Local hour of sunrise, 0 up to 24.
    public let sunrise: Double
    /// Hours of daylight. Never quite 0 or 24, so every scene still has a day and a night near the poles.
    public let dayLength: Double

    /// Used when the place is unknown.
    public static let typical = SunTimes(sunrise: 6, dayLength: 13)

    init(sunrise: Double, dayLength: Double) { self.sunrise = Self.wrapped(sunrise); self.dayLength = min(max(dayLength, 0.5), 23.5) }

    /// Local hour of sunset, 0 up to 24.
    public var sunset: Double { Self.wrapped(sunrise + dayLength) }
    public var nightLength: Double { 24 - dayLength }
    public func isDay(hour: Double) -> Bool { hoursSinceSunrise(hour) < dayLength }
    public func hoursSinceSunrise(_ hour: Double) -> Double { Self.wrapped(hour - sunrise) }

    static func wrapped(_ hour: Double) -> Double {
        let rest = hour.truncatingRemainder(dividingBy: 24)
        return rest < 0 ? rest + 24 : rest
    }

    /// Estimated for the main city of the time zone, so Atmos never has to ask where the user is.
    /// Usually within half an hour of the truth; more in very wide zones.
    public init(on date: Date, in zone: TimeZone = .current) {
        guard let place = ZonePlaces.all[zone.identifier] else { self = .typical; return }
        self.init(on: date, latitude: place.latitude, longitude: place.longitude, offset: Double(zone.secondsFromGMT(for: date)) / 3600)
    }

    /// The standard sunrise equation, good to a few minutes.
    init(on date: Date, latitude: Double, longitude: Double, offset: Double) {
        func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
        // Days since noon on 1 January 2000, the same for the whole local day.
        let day = ((date.timeIntervalSince1970 + offset * 3600) / 86400).rounded(.down) - 10957
        let anomaly = radians(357.5291 + 0.98560028 * day)
        let ecliptic = anomaly + radians(1.9148 * sin(anomaly) + 0.02 * sin(2 * anomaly) + 0.0003 * sin(3 * anomaly) + 180 + 102.9372)
        let noon = 12 + offset - longitude / 15 + 24 * (0.0053 * sin(anomaly) - 0.0069 * sin(2 * ecliptic))
        let sine = sin(ecliptic) * sin(radians(23.4397)), cosine = (1 - sine * sine).squareRoot()
        // The sun's upper edge touches the horizon when its center is 0.833 degrees below.
        let turn = (sin(radians(-0.833)) - sin(radians(latitude)) * sine) / (cos(radians(latitude)) * cosine)
        let length = acos(min(max(turn, -1), 1)) / .pi * 24
        self.init(sunrise: noon - min(max(length, 0.5), 23.5) / 2, dayLength: length)
    }
}

/// Coordinates of each time zone's main city, from the list that ships with macOS.
enum ZonePlaces {
    static let all: [String: (latitude: Double, longitude: Double)] = {
        guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return [:] }
        return parse(table)
    }()

    static func parse(_ table: String) -> [String: (latitude: Double, longitude: Double)] {
        var places: [String: (latitude: Double, longitude: Double)] = [:]
        for line in table.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            guard fields.count >= 3, let split = fields[1].dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }),
                  let latitude = degrees(fields[1][..<split], digits: 2), let longitude = degrees(fields[1][split...], digits: 3) else { continue }
            places[String(fields[2])] = (latitude, longitude)
        }
        return places
    }

    /// Reads ±DDMM, ±DDDMM, ±DDMMSS or ±DDDMMSS.
    private static func degrees(_ text: Substring, digits: Int) -> Double? {
        let number = text.dropFirst()
        guard number.allSatisfy(\.isNumber), number.count == digits + 2 || number.count == digits + 4,
              let whole = Double(number.prefix(digits)), let minutes = Double(number.dropFirst(digits).prefix(2)) else { return nil }
        let seconds = Double(number.dropFirst(digits + 2)) ?? 0
        return (whole + minutes / 60 + seconds / 3600) * (text.first == "-" ? -1 : 1)
    }
}
