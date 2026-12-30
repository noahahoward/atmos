import AppKit
import AtmosCore

enum WeatherWidgets {
    private static let shared = [
        SceneOption("place", "City", .place, default: .text("")),
        SceneOption("units", "Temperature", .choice([.init("system", "System"), .init("c", "Celsius"), .init("f", "Fahrenheit")]), default: .text("system")),
    ]
    private static let sun = RGB(1, 0.80, 0.30), water = RGB(0.45, 0.74, 1)

    static func degrees(_ celsius: Double, _ units: String) -> String {
        let isFahrenheit = units == "f" || (units == "system" && UnitTemperature(forLocale: .current) == .fahrenheit)
        return "\(Int((isFahrenheit ? celsius * 9 / 5 + 32 : celsius).rounded()))°"
    }

    /// The city alone; its region only helps while choosing.
    private static func city(_ options: ResolvedOptions) -> String { Place(options.text("place")).map { String($0.name.prefix { $0 != "," }) } ?? "" }
    private static func weather(_ moment: Moment, _ options: ResolvedOptions) -> Weather? { Place(options.text("place")).flatMap { moment.readings.weather[$0] } }

    private static func content(_ moment: Moment, _ options: ResolvedOptions, days: Int) -> [String] {
        guard let weather = weather(moment, options) else { return ["none", options.text("place")] }
        let units = options.text("units")
        return [options.text("place"), degrees(weather.temperature, units), "\(weather.sky) \(weather.isDay)"]
            + weather.upcoming(from: moment.date).prefix(days).map { "\($0.start.timeIntervalSince1970) \($0.sky) \(degrees($0.high, units)) \(degrees($0.low, units))" }
    }

    static func name(_ sky: Weather.Sky) -> String {
        switch sky {
        case .clear: "Clear"
        case .partlyCloudy: "Partly cloudy"
        case .cloudy: "Cloudy"
        case .fog: "Fog"
        case .drizzle: "Drizzle"
        case .rain: "Rain"
        case .sleet: "Freezing rain"
        case .snow: "Snow"
        case .thunder: "Thunderstorm"
        }
    }

    static func symbol(_ sky: Weather.Sky, isDay: Bool, ink: RGB) -> (name: String, colors: [RGB]) {
        switch sky {
        case .clear: isDay ? ("sun.max.fill", [sun]) : ("moon.stars.fill", [ink, sun])
        case .partlyCloudy: isDay ? ("cloud.sun.fill", [ink, sun]) : ("cloud.moon.fill", [ink, sun])
        case .cloudy: ("cloud.fill", [ink])
        case .fog: ("cloud.fog.fill", [ink, ink.mixed(with: water, 0.3)])
        case .drizzle: ("cloud.drizzle.fill", [ink, water])
        case .rain: ("cloud.rain.fill", [ink, water])
        case .sleet: ("cloud.sleet.fill", [ink, water])
        case .snow: ("cloud.snow.fill", [ink, water])
        case .thunder: ("cloud.bolt.rain.fill", [ink, sun, water])
        }
    }

    private static func missing(_ canvas: Canvas, _ options: ResolvedOptions) {
        let box = canvas.bounds, isChosen = Place(options.text("place")) != nil, text = isChosen ? "No weather yet" : "Choose a city"
        canvas.symbol(isChosen ? "icloud.slash" : "mappin.and.ellipse", at: CGPoint(x: box.midX, y: box.midY + box.height * 0.12), height: box.height * 0.34, [canvas.ink.cg(0.75)])
        canvas.text(text, at: CGPoint(x: box.midX, y: box.minY + box.height * 0.18), size: canvas.fitted(text, size: box.height * 0.12, weight: .medium, face: "rounded", width: box.width), weight: .medium, face: "rounded", canvas.ink.cg(0.85))
    }

    private static func now(_ canvas: Canvas, _ weather: Weather, _ moment: Moment, _ options: ResolvedOptions) {
        let box = canvas.bounds, units = options.text("units")
        func row(_ text: String, _ share: Double, _ size: Double, _ weight: NSFont.Weight, _ color: CGColor) {
            let size = canvas.fitted(text, size: box.height * size, weight: weight, face: "rounded", width: box.width)
            canvas.text(text, at: CGPoint(x: box.minX, y: box.minY + box.height * share), size: size, weight: weight, face: "rounded", color, align: .left)
        }
        let icon = symbol(weather.sky, isDay: weather.isDay, ink: canvas.ink)
        row(city(options), 0.94, 0.125, .semibold, canvas.accent.cg())
        row(degrees(weather.temperature, units), 0.63, 0.36, .medium, canvas.ink.cg())
        canvas.symbol(icon.name, at: CGPoint(x: box.maxX - box.height * 0.16, y: box.minY + box.height * 0.63), height: box.height * 0.25, icon.colors.map { $0.cg() })
        row(name(weather.sky), 0.26, 0.125, .medium, canvas.ink.cg(0.9))
        if let today = weather.upcoming(from: moment.date).first { row("H \(degrees(today.high, units))  L \(degrees(today.low, units))", 0.07, 0.125, .medium, canvas.ink.cg(0.7)) }
    }

    static let current = Widget("weather", "Weather", options: shared) { content($0, $1, days: 1) } draw: { canvas, moment, options in
        guard let weather = weather(moment, options) else { return missing(canvas, options) }
        now(canvas, weather, moment, options)
    }

    static let forecast = Widget("forecast", "Forecast", extent: CGSize(width: 0.36, height: 0.15), options: shared) { content($0, $1, days: 6) } draw: { canvas, moment, options in
        guard let weather = weather(moment, options) else { return missing(canvas, options) }
        let box = canvas.bounds, square = CGRect(x: box.minX, y: box.minY, width: box.height, height: box.height), units = options.text("units")
        now(Canvas(context: canvas.context, bounds: square, center: canvas.center, radius: canvas.radius, ink: canvas.ink, accent: canvas.accent), weather, moment, options)
        let days = weather.upcoming(from: moment.date).dropFirst().prefix(5), left = square.maxX + box.height * 0.16, width = (box.maxX - left) / CGFloat(max(days.count, 1))
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(secondsFromGMT: weather.secondsFromGMT) ?? .gmt
        for (index, day) in days.enumerated() {
            let x = left + width * (CGFloat(index) + 0.5)
            func row(_ text: String, _ share: Double, _ weight: NSFont.Weight, _ color: CGColor) {
                canvas.text(text, at: CGPoint(x: x, y: box.minY + box.height * share), size: canvas.fitted(text, size: box.height * 0.125, weight: weight, face: "rounded", width: width * 0.92), weight: weight, face: "rounded", color)
            }
            // Noon, so that a clock change that day cannot move it to its neighbor.
            row(calendar.shortStandaloneWeekdaySymbols[calendar.component(.weekday, from: day.start.addingTimeInterval(43_200)) - 1], 0.94, .semibold, canvas.ink.cg(0.7))
            let icon = symbol(day.sky, isDay: true, ink: canvas.ink)
            canvas.symbol(icon.name, at: CGPoint(x: x, y: box.minY + box.height * 0.61), height: box.height * 0.21, icon.colors.map { $0.cg() })
            row(degrees(day.high, units), 0.26, .semibold, canvas.ink.cg())
            row(degrees(day.low, units), 0.07, .medium, canvas.ink.cg(0.6))
        }
    }
}
