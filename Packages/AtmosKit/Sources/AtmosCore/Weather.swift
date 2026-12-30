import Foundation
import os

/// A city the user chose. Stored in options as "name|latitude|longitude".
public struct Place: Hashable, Sendable {
    public let name: String, latitude: Double, longitude: Double

    /// Coordinates are rounded to about a kilometer, which is all a forecast needs.
    public init?(name: String, latitude: Double, longitude: Double) {
        let name = String(name.filter { $0 != "|" && !$0.isNewline }.prefix(60))
        guard !name.isEmpty, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.name = name
        self.latitude = (latitude * 100).rounded() / 100
        self.longitude = (longitude * 100).rounded() / 100
    }

    public init?(_ text: String) {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, let latitude = Double(parts[1]), let longitude = Double(parts[2]) else { return nil }
        self.init(name: String(parts[0]), latitude: latitude, longitude: longitude)
    }

    public var text: String { "\(name)|\(latitude)|\(longitude)" }
}

public struct Weather: Hashable, Sendable {
    public struct Day: Hashable, Sendable {
        /// Local midnight at the place.
        public var start: Date
        public var sky: Sky, high: Double, low: Double
        public init(start: Date, sky: Sky, high: Double, low: Double) { self.start = start; self.sky = sky; self.high = high; self.low = low }
    }
    public enum Sky: Hashable, Sendable {
        case clear, partlyCloudy, cloudy, fog, drizzle, rain, sleet, snow, thunder
        /// From the World Meteorological Organization's weather codes.
        public init(code: Int) {
            self = switch code {
            case 0, 1: .clear
            case 2: .partlyCloudy
            case 45, 48: .fog
            case 51, 53, 55: .drizzle
            case 56, 57, 66, 67: .sleet
            case 61, 63, 65, 80, 81, 82: .rain
            case 71, 73, 75, 77, 85, 86: .snow
            case 95, 96, 99: .thunder
            default: .cloudy
            }
        }
    }
    /// Celsius.
    public var temperature: Double
    public var sky: Sky, isDay: Bool, days: [Day], secondsFromGMT: Int

    public init(temperature: Double, sky: Sky, isDay: Bool, days: [Day], secondsFromGMT: Int) {
        self.temperature = temperature; self.sky = sky; self.isDay = isDay; self.days = days; self.secondsFromGMT = secondsFromGMT
    }

    /// Days that have not ended yet, starting with today.
    public func upcoming(from date: Date) -> [Day] { days.filter { $0.start.addingTimeInterval(86_400) > date } }
}

/// Weather from Open-Meteo, a free service that needs no account. Contacted only for places the user chose.
public enum OpenMeteo {
    enum Failure: Error { case badAnswer }

    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        settings.httpShouldSetCookies = false
        return URLSession(configuration: settings)
    }()

    private static func get(_ address: String, _ query: [String: String]) async throws -> Data {
        var parts = URLComponents(string: address)!
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await session.data(from: parts.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.badAnswer }
        return data
    }

    public static func places(named name: String) async throws -> [Place] {
        try parsePlaces(await get("https://geocoding-api.open-meteo.com/v1/search", ["name": name, "count": "6", "format": "json"]))
    }

    static func parsePlaces(_ data: Data) throws -> [Place] {
        struct Answer: Decodable { struct Result: Decodable { let name: String, latitude: Double, longitude: Double, admin1: String?, country: String? }; let results: [Result]? }
        return try JSONDecoder().decode(Answer.self, from: data).results?.compactMap { result in
            // Region and country tell places with the same name apart.
            let detail = [result.admin1, result.country].compactMap { $0 }.filter { $0 != result.name }
            return Place(name: ([result.name] + detail).joined(separator: ", "), latitude: result.latitude, longitude: result.longitude)
        } ?? []
    }

    static func weather(at place: Place) async throws -> Weather {
        try parseWeather(await get("https://api.open-meteo.com/v1/forecast", [
            "latitude": "\(place.latitude)", "longitude": "\(place.longitude)", "current": "temperature_2m,weather_code,is_day",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min", "timezone": "auto", "timeformat": "unixtime", "forecast_days": "7",
        ]))
    }

    static func parseWeather(_ data: Data) throws -> Weather {
        struct Answer: Decodable {
            struct Current: Decodable { let temperature_2m: Double, weather_code: Int, is_day: Int }
            struct Daily: Decodable { let time: [Double], weather_code: [Int], temperature_2m_max: [Double], temperature_2m_min: [Double] }
            let current: Current, daily: Daily, utc_offset_seconds: Int
        }
        let answer = try JSONDecoder().decode(Answer.self, from: data), daily = answer.daily, count = daily.time.count
        guard count > 0, [daily.weather_code.count, daily.temperature_2m_max.count, daily.temperature_2m_min.count].allSatisfy({ $0 == count }) else { throw Failure.badAnswer }
        return Weather(temperature: answer.current.temperature_2m, sky: .init(code: answer.current.weather_code), isDay: answer.current.is_day == 1,
                       days: (0..<count).map { .init(start: Date(timeIntervalSince1970: daily.time[$0]), sky: .init(code: daily.weather_code[$0]),
                                                     high: daily.temperature_2m_max[$0], low: daily.temperature_2m_min[$0]) },
                       secondsFromGMT: answer.utc_offset_seconds)
    }
}

/// Keeps weather fresh for whichever places are being shown.
public final class WeatherStore: Sendable {
    public static let shared = WeatherStore { try await OpenMeteo.weather(at: $0) }

    private struct Entry { var weather: Weather?, fetched = Date.distantPast, nextTry = Date.distantPast, failures = 0 }
    private let entries = OSAllocatedUnfairLock<[Place: Entry]>(initialState: [:])
    private let fetch: @Sendable (Place) async throws -> Weather
    private let log = Logger(subsystem: "io.github.noahahoward.atmos", category: "weather")
    static let freshFor = 30.0 * 60, usableFor = 3.0 * 3600

    init(fetch: @escaping @Sendable (Place) async throws -> Weather) { self.fetch = fetch }

    /// The latest weather, or nil until it arrives and once it is too old to trust. Starts an update when one is due.
    public func latest(for place: Place, now: Date = Date()) -> Weather? {
        let (weather, isDue) = entries.withLock { entries in
            var entry = entries[place] ?? Entry()
            let isDue = now >= entry.nextTry
            if isDue { entry.nextTry = now.addingTimeInterval(60) }  // Until this attempt ends.
            entries[place] = entry
            return (now.timeIntervalSince(entry.fetched) < Self.usableFor ? entry.weather : nil, isDue)
        }
        if isDue { Task { await update(place, now: now) } }
        return weather
    }

    private func update(_ place: Place, now: Date) async {
        do {
            let weather = try await fetch(place)
            entries.withLock { $0[place] = Entry(weather: weather, fetched: now, nextTry: now.addingTimeInterval(Self.freshFor)) }
            log.notice("weather updated")
        } catch {
            let failures = entries.withLock { entries in
                entries[place, default: Entry()].failures += 1
                let failures = entries[place]!.failures
                // Soon after the first failure, such as waking before Wi-Fi is back, then less often.
                entries[place]!.nextTry = now.addingTimeInterval(min(Double(failures) * 60, 600))
                return failures
            }
            log.error("weather failed \(failures) time(s): \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
        }
    }
}
