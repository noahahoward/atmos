@testable import AtmosCore
import Foundation
import os
import Testing

private func temporaryStore() -> SettingsStore {
    SettingsStore(url: FileManager.default.temporaryDirectory.appending(path: "atmos-\(UUID().uuidString)/settings.json"))
}
private func remove(_ store: SettingsStore) { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }

@Suite struct SettingsStoreTests {
    @Test func roundTripKeepsEveryValueType() throws {
        let store = temporaryStore(); defer { remove(store) }
        var settings = AtmosSettings()
        settings.shared.clock?.values = ["seconds": .bool(true), "scale": .number(1), "color": .text("#112233")]
        settings.displays["A"] = Composition(backdrop: LayerSettings(sceneID: "ridgeline"), clock: nil)
        try store.save(settings)
        #expect(try store.load() == settings)
    }

    @Test func missingFileIsNotAnError() throws { #expect(try temporaryStore().load() == nil) }

    @Test func malformedFileThrowsAndCanBeSetAside() throws {
        let store = temporaryStore(); defer { remove(store) }
        try store.save(AtmosSettings())
        try Data("{ nope".utf8).write(to: store.url)
        #expect(throws: (any Error).self) { try store.load() }
        let backup = try store.setAside()
        #expect(try String(contentsOf: backup, encoding: .utf8) == "{ nope")
        #expect(try store.load() == nil)
    }

    @Test func newerVersionIsRefused() throws {
        let store = temporaryStore(); defer { remove(store) }
        var settings = AtmosSettings(); settings.version = 99
        try store.save(settings)
        #expect(throws: SettingsStore.Failure.newerVersion(99)) { try store.load() }
    }

    private let bare = Composition(backdrop: LayerSettings(sceneID: "x"), clock: nil)

    @Test func displaysFallBackToShared() {
        var settings = AtmosSettings()
        settings.setLook(Look(.standard, lock: bare), forDisplay: nil)
        #expect(settings.look(forDisplay: "A") == Look(.standard, lock: bare))
        settings.setLook(Look(bare), forDisplay: "A")
        #expect(settings.look(forDisplay: "A") == Look(bare))
        #expect(settings.look(forDisplay: "B") == Look(.standard, lock: bare))
        settings.setLook(Look(bare, lock: .standard), forDisplay: "A")
        settings.useSharedLook(forDisplay: "A")
        #expect(settings.look(forDisplay: "A") == settings.look(forDisplay: nil))
        #expect(settings.displayLocks.isEmpty)
    }

    @Test func newFieldsAreSaved() throws {
        let store = temporaryStore(); defer { remove(store) }
        var settings = AtmosSettings()
        settings.setLook(Look(bare, lock: .standard), forDisplay: nil)
        settings.setLook(Look(.standard, lock: bare), forDisplay: "A")
        settings.quality = Quality(frameRate: 60, resolution: 0.5)
        settings.menuBarText = .white
        settings.shared.effects = [LayerSettings(sceneID: "rain", values: ["amount": .number(1)])]
        settings.shared.widgets = [WidgetSettings(layer: LayerSettings(sceneID: "sun"), x: 0.25, y: 1, slot: 2), WidgetSettings(layer: LayerSettings(sceneID: "month"), x: 0, y: 0)]
        try store.save(settings)
        #expect(try store.load() == settings)
    }

    private func decode(_ clockValues: String) throws -> AtmosSettings {
        try JSONDecoder().decode(AtmosSettings.self, from: Data("""
        {"displays":{},"shared":{"backdrop":{"sceneID":"orbs","values":{"motion":0.68}},"clock":{"sceneID":"numeral","values":{\(clockValues)}}},"version":1}
        """.utf8))
    }
    @Test func settingsFromTheFirstReleaseStillLoad() throws {
        let settings = try decode(#""material":"glass","seconds":true"#)
        #expect(settings.shared.clock?.values == ["material": .text("glass"), "seconds": .bool(true)])
        #expect(settings.sharedLock == nil)
        #expect(settings.quality == Quality())
        #expect(settings.menuBarText == .automatic)
        #expect(settings.shared.widgets.isEmpty && settings.shared.effects.isEmpty)
    }
    @Test func oldLockScreenOptionBecomesALockLook() throws {
        let hidden = try decode(#""lock":false"#).look(forDisplay: nil)
        #expect(hidden.desktop.clock?.values == [:])
        #expect(hidden.lock == Composition(backdrop: hidden.desktop.backdrop, clock: nil))
        #expect(try decode(#""lock":true"#).look(forDisplay: nil) == Look(hidden.desktop))
    }
}

@Suite struct OptionTests {
    let range = SceneOption("r", "R", .range(0...2), default: .number(1))
    let color = SceneOption("c", "C", .color([]), default: .text("#FFFFFF"))

    @Test func rangesClamp() {
        #expect(range.resolve(.number(9)) == .number(2))
        #expect(range.resolve(.number(.nan)) == .number(1))
    }
    @Test func wrongTypesUseTheDefault() {
        #expect(range.resolve(.text("2")) == .number(1))
        #expect(color.resolve(.text("red")) == .text("#FFFFFF"))
        #expect(color.resolve(.text("#+12345")) == .text("#FFFFFF"))
        #expect(SceneOption("k", "K", .choice([.init("a", "A")]), default: .text("a")).resolve(.text("z")) == .text("a"))
    }
    @Test func datesAreCheckedAndRoundTrip() {
        let option = SceneOption("d", "D", .date, default: .text("")), date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SceneOption.date(from: SceneOption.text(from: date)) == date)
        #expect(option.resolve(.text("2027-02-03T04:05:06")) == .text("2027-02-03T04:05:06"))
        #expect(option.resolve(.text("soon")) == .text(""))
    }
    @Test func textIsOneShortLine() {
        #expect(SceneOption("t", "T", .text(limit: 5), default: .text("")).resolve(.text("Tr\nip to")) == .text("Trip "))
    }
    @Test func hexRoundTrips() { #expect(RGB(hex: "#1A2B3C")?.hex == "#1A2B3C") }
}

@Suite struct PlaybackPolicyTests {
    private func rate(preview: Bool = false, _ change: (inout PlaybackState) -> Void = { _ in }) -> Int {
        var state = PlaybackState(isPreview: preview); change(&state); return state.frameRate
    }
    @Test func wallpaperRunsOnDesktopLockAndScreenSaver() {
        #expect(rate() == 60)
        #expect(rate { $0.mode = .locked } == 60)
        #expect(rate { $0.mode = .idle } == 60)
    }
    @Test func followsTheDisplayUpToTheLimit() {
        #expect(rate { $0.displayRate = 120 } == 120)
        #expect(rate { $0.displayRate = 120; $0.frameRateLimit = 30 } == 30)
        #expect(rate { $0.displayRate = 60; $0.frameRateLimit = 120 } == 60)
    }
    @Test func hiddenSurfacesStop() {
        #expect(rate { $0.isActive = false } == 0)
        #expect(rate { $0.isDisplayAsleep = true } == 0)
        #expect(rate(preview: true) { $0.mode = .idle } == 0)
    }
    @Test func coveredDesktopTicksOncePerSecond() {
        #expect(rate { $0.isCovered = true } == 1)
        #expect(rate { $0.isCovered = true; $0.mode = .locked } == 60)
        #expect(rate { $0.isCovered = true; $0.mode = .idle } == 60)
        #expect(rate { $0.isCovered = true; $0.isActive = false } == 0)
    }
    @Test func constrainedPowerSlowsDown() {
        #expect(rate { $0.isLowPower = true } == 30)
        #expect(rate { $0.isHot = true } == 30)
        #expect(rate { $0.isHot = true; $0.frameRateLimit = 24 } == 24)
    }
    @Test func unknownSystemModesLookLikeTheDesktop() {
        #expect(PresentationMode(systemName: "default") == .desktop)
        #expect(PresentationMode(systemName: "future") == .unknown)
        #expect(rate { $0.mode = .unknown; $0.isCovered = true } == 1)
    }
    @Test func privateDetailsNeedAnUnlockedDesktop() {
        var state = PlaybackState()
        #expect(state.hidesPrivateDetails)
        state.mayShowPrivateDetails = true
        #expect(!state.hidesPrivateDetails)
        for mode in [PresentationMode.locked, .idle, .unknown] { state.mode = mode; #expect(state.hidesPrivateDetails) }
        #expect({ var preview = PlaybackState(isPreview: true); preview.mayShowPrivateDetails = true; return preview.hidesPrivateDetails }())
    }
}

@Suite struct DaylightTests {
    @Test func arcSpansDayAndNight() {
        #expect(DaylightClock(hour: 6).arc == 0)
        #expect(DaylightClock(hour: 12.5).arc == 0.5)
        #expect(!DaylightClock(hour: 19).isDay)
        #expect(DaylightClock(hour: 0.5).arc == 0.5)
        #expect(DaylightClock(hour: -1).hour == 23)
    }
}

@Suite struct WindowCoverageTests {
    let display = CGRect(x: 0, y: 0, width: 1000, height: 500)

    @Test func emptyDesktopIsFullyVisible() { #expect(WindowCoverage.visibleFraction(of: display, behind: []) == 1) }
    @Test func overlapsCountOnce() {
        let windows = [CGRect(x: 0, y: 0, width: 500, height: 500), CGRect(x: 250, y: 0, width: 500, height: 500)]
        #expect(abs(WindowCoverage.visibleFraction(of: display, behind: windows) - 0.25) < 1e-9)
    }
    @Test func stackedAndNestedWindows() {
        let windows = [CGRect(x: 0, y: 0, width: 1000, height: 200), CGRect(x: 100, y: 50, width: 10, height: 10), CGRect(x: 0, y: 300, width: 1000, height: 200)]
        #expect(abs(WindowCoverage.visibleFraction(of: display, behind: windows) - 0.2) < 1e-9)
    }
    @Test func windowsOnOtherDisplaysDoNotCount() {
        #expect(WindowCoverage.visibleFraction(of: display, behind: [CGRect(x: 1000, y: 0, width: 1000, height: 500)]) == 1)
    }
    @Test func worksForDisplaysAtNegativeOrigins() {
        let left = CGRect(x: -1000, y: -200, width: 1000, height: 500)
        #expect(WindowCoverage.isCovered(left, by: [left]))
        #expect(!WindowCoverage.isCovered(left, by: [display]))
    }
    @Test func findsTheMenuBarOfEachDisplay() {
        let left = CGRect(x: -800, y: -100, width: 800, height: 500), menu = CGRect(x: 40, y: 0, width: 200, height: 60)
        let windows = [menu, CGRect(x: -800, y: -100, width: 800, height: 24), CGRect(x: 0, y: 0, width: 1000, height: 39)]
        #expect(WindowCoverage.menuBarHeight(on: display, in: windows) == 39)
        #expect(WindowCoverage.menuBarHeight(on: left, in: windows) == 24)
        #expect(WindowCoverage.menuBarHeight(on: display, in: [menu]) == nil)
    }
    @Test func knowsWhatLiesBehindTheMenuBar() {
        let bar = (24, CGRect(x: 0, y: 0, width: 1000, height: 39)), strip = CGRect(x: 0, y: 0, width: 1000, height: 56)
        func isBacked(_ windows: (Int, CGRect)...) -> Bool? { WindowCoverage.menuBar(on: display, in: [bar] + windows)?.isBacked }
        #expect(isBacked() == false)
        #expect(isBacked((3, strip)) == true)
        #expect(isBacked((0, CGRect(x: 0, y: 39, width: 1000, height: 461))) == false)  // Maximized below the bar.
        #expect(isBacked((3, CGRect(x: 0, y: 0, width: 300, height: 56))) == false)
        #expect(isBacked((20, display), (25, strip), (-1, display)) == false)  // The Dock, menus and the desktop.
        #expect(WindowCoverage.menuBar(on: display, in: [(3, strip)]) == nil)
    }
    @Test func maximizedWindowBelowTheMenuBarCovers() {
        #expect(WindowCoverage.isCovered(display, by: [CGRect(x: 0, y: 25, width: 1000, height: 475)]))
        #expect(!WindowCoverage.isCovered(display, by: [CGRect(x: 0, y: 25, width: 800, height: 475)]))
    }
}

@Suite struct ConditionalOptionTests {
    let scene = SceneDescriptor(id: "s", name: "S", options: [
        SceneOption("material", "Material", .choice([.init("solid", "Solid"), .init("glass", "Glass")]), default: .text("solid")),
        SceneOption("frost", "Frost", .range(0...1), default: .number(0.3), shownWhen: .init("material", .text("glass"))),
    ])
    @Test func dependentOptionsAppearOnlyWhenTheyApply() {
        #expect(scene.visibleOptions([:]).map(\.id) == ["material"])
        #expect(scene.visibleOptions(["material": .text("glass")]).map(\.id) == ["material", "frost"])
    }
    @Test func hiddenOptionsStillResolve() { #expect(scene.resolve(["frost": .number(0.9)]).number("frost") == 0.9) }
}

@Suite struct WallpaperLivenessTests {
    private let liveness = WallpaperLiveness(name: "io.github.noahahoward.atmos.tests.\(UUID().uuidString)")

    @Test func silenceMeansNotDrawing() async { #expect(await !liveness.isDrawing(within: .milliseconds(300))) }
    @Test func drawingExtensionAnswersEveryTime() async {
        liveness.answerQuestions(on: .global()) { true }
        #expect(await liveness.isDrawing())
        #expect(await liveness.isDrawing())
    }
    @Test func runningButNotDrawingStaysSilent() async {
        liveness.answerQuestions(on: .global()) { false }
        #expect(await !liveness.isDrawing(within: .milliseconds(300)))
    }
}

@Suite struct SystemClockTests {
    @Test func hidingAndShowingLeavesNothingBehind() throws {
        // A path keeps the test's preferences out of ~/Library/Preferences, where macOS writes them after the test ends.
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let domain = folder.appending(path: "clock").path
        let clock = SystemClock(domain: domain)
        #expect(!clock.isHidden)
        #expect(clock.setHidden(true))
        #expect(clock.isHidden)
        #expect(clock.setHidden(false))
        #expect(!clock.isHidden)
        #expect(CFPreferencesCopyAppValue(SystemClock.key as CFString, domain as CFString) == nil)
    }
}

@Suite struct SunTimesTests {
    private func sun(_ zone: String, _ day: String) throws -> SunTimes {
        let zone = try #require(TimeZone(identifier: zone))
        return SunTimes(on: try Date("\(day)T12:00:00Z", strategy: .iso8601), in: zone)
    }
    private func hour(_ hours: Double, _ minutes: Double) -> Double { hours + minutes / 60 }

    /// Published times, to within five minutes.
    @Test(arguments: [
        ("America/New_York", "2026-12-30", 7.0, 20.0, 16.0, 38.0), ("Europe/London", "2026-06-21", 4, 43, 21, 21),
        ("Australia/Sydney", "2026-12-21", 5, 41, 20, 5), ("Asia/Singapore", "2026-03-20", 7, 8, 19, 15),
    ]) func matchesPublishedTimes(zone: String, day: String, riseHour: Double, riseMinute: Double, setHour: Double, setMinute: Double) throws {
        let sun = try sun(zone, day)
        #expect(abs(sun.sunrise - hour(riseHour, riseMinute)) < 5.0 / 60, "sunrise \(sun.sunrise)")
        #expect(abs(sun.sunset - hour(setHour, setMinute)) < 5.0 / 60, "sunset \(sun.sunset)")
    }
    @Test func polarDaysAndNightsStillWork() throws {
        #expect(try sun("Arctic/Longyearbyen", "2026-06-21").dayLength == 23.5)
        #expect(try sun("Arctic/Longyearbyen", "2026-12-21").dayLength == 0.5)
    }
    @Test func unknownPlacesUseTypicalTimes() throws { #expect(try sun("GMT", "2026-06-21") == .typical) }

    @Test func sceneDayFitsTheRealDay() {
        let sun = SunTimes(sunrise: 8, dayLength: 9)  // Sets at 17:00.
        #expect(abs(DaylightClock(localHour: 8, sun: sun).hour - 6) < 1e-9)
        #expect(abs(DaylightClock(localHour: 12.5, sun: sun).hour - 12.5) < 1e-9)
        #expect(abs(DaylightClock(localHour: 17, sun: sun).hour - 19) < 1e-9)
        #expect(DaylightClock(localHour: 16.99, sun: sun).isDay)
        #expect(!DaylightClock(localHour: 7.99, sun: sun).isDay)
        #expect(abs(DaylightClock(localHour: 0.5, sun: sun).arc - 0.5) < 1e-9)
    }
    @Test func sunsetAfterMidnightIsHandled() {
        let sun = SunTimes(sunrise: 3, dayLength: 21.5)
        #expect(sun.sunset == 0.5)
        #expect(sun.isDay(hour: 0.2) && !sun.isDay(hour: 1))
    }
}

@Suite struct WeatherTests {
    private let paris = Place("Paris|48.85|2.35")!

    @Test func placesRoundTripAndAreChecked() {
        #expect(Place(paris.text) == paris)
        #expect(Place(name: "A|B", latitude: 1.23456, longitude: -7)?.text == "AB|1.23|-7.0")
        for bad in ["", "Paris", "Paris|x|2", "Paris|91|2", "|1|2", "Paris|nan|2"] { #expect(Place(bad) == nil, "\(bad)") }
        #expect(SceneOption("p", "P", .place, default: .text("")).resolve(.text("Paris")) == .text(""))
    }

    /// Trimmed from real answers.
    @Test func readsRealAnswers() throws {
        let weather = try OpenMeteo.parseWeather(Data(#"{"utc_offset_seconds":3600,"current":{"time":1798627500,"interval":900,"temperature_2m":10.3,"weather_code":61,"is_day":1},"daily":{"time":[1798585200,1798671600],"weather_code":[61,80],"temperature_2m_max":[10.4,8.5],"temperature_2m_min":[8.5,5.3]}}"#.utf8))
        #expect(weather.temperature == 10.3 && weather.sky == .rain && weather.isDay)
        #expect(weather.days.map(\.high) == [10.4, 8.5])
        #expect(weather.upcoming(from: Date(timeIntervalSince1970: 1_798_671_601)).map(\.low) == [5.3])
        let places = try OpenMeteo.parsePlaces(Data(#"{"results":[{"name":"Paris","latitude":48.85341,"longitude":2.3488,"admin1":"Île-de-France Region","country":"France"}]}"#.utf8))
        #expect(places.map(\.name) == ["Paris, Île-de-France Region, France"])
        #expect(try OpenMeteo.parsePlaces(Data("{}".utf8)).isEmpty)
        #expect(throws: (any Error).self) { try OpenMeteo.parseWeather(Data(#"{"error":true}"#.utf8)) }
    }

    private struct Offline: Error {}
    @Test func storeRefreshesRetriesAndExpires() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0), isOnline = OSAllocatedUnfairLock(initialState: true)
        let store = WeatherStore { _ in
            calls.withLock { $0 += 1 }
            guard isOnline.withLock({ $0 }) else { throw Offline() }
            return Weather(temperature: 5, sky: .clear, isDay: true, days: [], secondsFromGMT: 0)
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func ask(_ minutes: Double) async throws -> Weather? {
            let answer = store.latest(for: paris, now: start.addingTimeInterval(minutes * 60))
            try await Task.sleep(for: .milliseconds(60))
            return answer
        }
        #expect(try await ask(0) == nil)
        #expect(try await ask(1)?.temperature == 5)
        #expect(calls.withLock { $0 } == 1)
        isOnline.withLock { $0 = false }
        #expect(try await ask(31) != nil)  // Fails, and keeps what it has.
        #expect(try await ask(31.5) != nil)
        #expect(calls.withLock { $0 } == 2)
        #expect(try await ask(33) != nil)
        #expect(calls.withLock { $0 } == 3)
        #expect(try await ask(181) == nil)  // Too old to show as current.
    }
}

@Suite struct MediaTests {
    @Test func readsEveryKindOfYouTubeLink() {
        for link in ["https://www.youtube.com/watch?v=aqz-KE-bpKQ&list=x", "https://youtu.be/aqz-KE-bpKQ?si=abc", "https://m.youtube.com/shorts/aqz-KE-bpKQ",
                     "https://www.youtube.com/embed/aqz-KE-bpKQ", "https://youtube.com/live/aqz-KE-bpKQ"] { #expect(YouTubeVideo(link)?.id == "aqz-KE-bpKQ", "\(link)") }
        for link in ["https://youtube.com/", "https://youtu.be/short", "https://example.com/watch?v=aqz-KE-bpKQ", "https://youtube.com/watch?v='+alert(1)+'"] { #expect(YouTubeVideo(link) == nil, "\(link)") }
        #expect(YouTubeVideo("https://youtu.be/aqz-KE-bpKQ?t=1m30s")?.start == 90)
        #expect(YouTubeVideo("https://youtu.be/aqz-KE-bpKQ?t=45")?.start == 45)
        #expect(YouTubeVideo("https://youtu.be/aqz-KE-bpKQ?t=soon")?.start == 0)
    }

    @Test func linksAreCompletedAndChecked() {
        #expect(MediaReference(link: "example.com/a")?.place == "https://example.com/a")
        #expect(MediaReference(link: "http://www.example.com")?.place == "https://www.example.com")
        #expect(MediaReference(link: "http://www.example.com")?.name == "example.com")
        for bad in ["", "hello", "file:///etc/passwd", "javascript:alert(1)", "https://user:pw@example.com"] { #expect(MediaReference(link: bad) == nil, "\(bad)") }
    }

    @Test func referencesRoundTripAndStayInside() throws {
        let item = try #require(MediaReference(kind: .video, place: "a b/c.mp4", name: "One|two"))
        #expect(MediaReference(item.text) == item)
        #expect(item.name == "Onetwo")
        for bad in ["photo|/etc/passwd|x", "photo|../x.jpg|x", "photo|a/../../x|x", "photo||x", "movie|a|x", "photo|a", "web-link|http://a.com|x"] { #expect(MediaReference(bad) == nil, "\(bad)") }
    }

    private func library() -> MediaLibrary { MediaLibrary(folder: FileManager.default.temporaryDirectory.appending(path: "atmos-library-\(UUID().uuidString)")) }
    private func write(_ folder: URL, _ files: [String: String]) throws {
        for (name, text) in files {
            let url = folder.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    @Test func importsPagesAndWallpaperEngineFolders() throws {
        let library = library(), source = library.folder.appending(path: "originals")
        defer { try? FileManager.default.removeItem(at: library.folder) }
        try write(source, ["site/index.html": "hi", "site/js/a.js": "1", "empty/readme.txt": "x", "engine/project.json": #"{"title":"Rainy","type":"web","file":"main.html","general":{"properties":{"speed":{"value":2}}}}"#,
                           "engine/main.html": "yo", "scene/project.json": #"{"title":"S","type":"scene","file":"scene.json"}"#, "alone.html": "<p>"])
        let site = try library.add(source.appending(path: "site"))
        #expect(site.kind == .page && site.name == "site")
        #expect(FileManager.default.fileExists(atPath: library.url(of: site)!.deletingLastPathComponent().appending(path: "js/a.js").path))
        let engine = try library.add(source.appending(path: "engine"))
        #expect(engine.name == "Rainy" && engine.place.hasSuffix("/main.html"))
        #expect(WallpaperEngineProject(folder: library.url(of: engine)!.deletingLastPathComponent())?.properties == #"{"speed":{"value":2}}"#)
        #expect(try library.add(source.appending(path: "alone.html")).place.hasSuffix("/index.html"))
        #expect(throws: MediaLibrary.Failure.noPage) { try library.add(source.appending(path: "empty")) }
        #expect(throws: MediaLibrary.Failure.wallpaperEngineScene) { try library.add(source.appending(path: "scene")) }
        #expect(throws: MediaLibrary.Failure.unsupported("readme.txt")) { try library.add(source.appending(path: "empty/readme.txt")) }
        #expect(library.items().count == 3)

        // Removing deletes the copy and nothing else.
        try library.remove(site)
        #expect(!FileManager.default.fileExists(atPath: library.url(of: site)!.path))
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "site/index.html").path))
        #expect(library.items().count == 2 && library.items().allSatisfy { FileManager.default.fileExists(atPath: library.url(of: $0)!.path) })
    }

    @Test func optionsAppearForTheirKindOfSource() {
        let scene = SceneDescriptor(id: "s", name: "S", options: [SceneOption("source", "S", .media, default: .text("")), SceneOption("speed", "Speed", .range(0...1), default: .number(1), shownWhen: .init("source", startingWith: "video"))])
        #expect(scene.visibleOptions(["source": .text("video|a.mp4|A")]).count == 2)
        #expect(scene.visibleOptions(["source": .text("photo|a.jpg|A")]).count == 1)
        #expect(scene.visibleOptions([:]).count == 1)
    }
}

@Suite struct SavedLookTests {
    private let day = SavedLook(name: "Day", look: Look(.standard)), night = SavedLook(name: "Night", look: Look(Composition(backdrop: LayerSettings(sceneID: "planet"), clock: nil)))
    private let sun = SunTimes(sunrise: 7, dayLength: 10)  // Sets at 17:00.

    @Test func scheduleShowsTheEntryThatStartedLast() {
        let late = LookSchedule.Entry(look: day.id, start: .time(23 * 60 + 30))
        let schedule = LookSchedule(isOn: true, entries: [.init(look: day.id, start: .sunrise), .init(look: night.id, start: .sunset), late])
        #expect(schedule.current(localHour: 7, sun: sun)?.look == day.id)
        #expect(schedule.current(localHour: 16.99, sun: sun)?.look == day.id)
        #expect(schedule.current(localHour: 17, sun: sun)?.look == night.id)
        #expect(schedule.current(localHour: 23.6, sun: sun) == late)
        #expect(schedule.current(localHour: 3, sun: sun) == late)
        #expect(LookSchedule(isOn: true).current(localHour: 3, sun: sun) == nil)
    }

    @Test func editingChangesTheScheduledLookOnly() {
        var settings = AtmosSettings()
        settings.savedLooks = [day, night]
        settings.schedule = LookSchedule(isOn: true, entries: [.init(look: night.id, start: .time(0))])
        #expect(settings.look(forDisplay: nil) == night.look)
        let changed = Look(Composition(backdrop: LayerSettings(sceneID: "silk"), clock: nil))
        settings.setLook(changed, forDisplay: nil)
        #expect(settings.savedLooks[1].look == changed && settings.savedLooks[0].look == day.look && settings.shared == .standard)
        // A display with its own look keeps it.
        settings.setLook(day.look, forDisplay: "A")
        #expect(settings.look(forDisplay: "A") == day.look)
        settings.removeSavedLook(night.id)
        #expect(!settings.schedule.isOn && settings.look(forDisplay: nil) == Look(.standard))
    }

    @Test func savedLooksAreStored() throws {
        let store = temporaryStore(); defer { remove(store) }
        var settings = AtmosSettings()
        settings.savedLooks = [day, night]
        settings.schedule = LookSchedule(isOn: true, entries: [.init(look: day.id, start: .sunrise), .init(look: night.id, start: .time(90))])
        try store.save(settings)
        #expect(try store.load() == settings)
    }

    @Test func sharedFilesKeepOnlyCleanYouTubeLinks() throws {
        func shared(_ link: String) throws -> OptionValue? {
            let look = Look(Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(try #require(MediaReference(link: link)).text)]), clock: nil))
            let data = try LookFile(sharing: SavedLook(name: "L", look: look)).data()
            #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
            return try LookFile.read(data).look.desktop.backdrop.values["source"]
        }
        #expect(try shared("https://intranet.example.com/board?token=secret") == nil)
        #expect(try shared("https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=90s&si=secret&list=secret#secret") == .text("web-link|https://youtu.be/aqz-KE-bpKQ?t=90|YouTube video"))
        // Files made some other way get the same treatment when read.
        let foreign = Data(#"{"format":"atmos-look","version":1,"name":"X","look":{"desktop":{"backdrop":{"sceneID":"own","values":{"source":"web-link|https://example.com/track|X"}}}}}"#.utf8)
        #expect(try LookFile.read(foreign).look.desktop.backdrop.values["source"] == nil)
    }

    @Test func sharedFilesHoldNothingPersonal() throws {
        let widget = WidgetSettings(layer: LayerSettings(sceneID: "weather", values: ["place": .text("Paris|48.85|2.35"), "units": .text("c")]), x: 1, y: 0)
        let clock = LayerSettings(sceneID: "countdown", values: ["title": .text("Sam's surgery"), "target": .text("2031-01-01T00:00:00"), "weight": .number(1)])
        let own = Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text("photo|family.jpg|Family"), "dim": .number(0.5)]), clock: clock, widgets: [widget])
        let data = try LookFile(sharing: SavedLook(name: "Mine", look: Look(own, lock: own))).data(), text = String(decoding: data, as: UTF8.self)
        for secret in ["Paris", "48.85", "Sam", "2031", "family"] { #expect(!text.contains(secret), "\(secret)") }
        let read = try LookFile.read(data)
        #expect(read.name == "Mine" && read.look.desktop.backdrop.values["dim"] == .number(0.5) && read.look.desktop.clock?.values["weight"] == .number(1))
        #expect(read.look.desktop.widgets.first?.id != widget.id)
        #expect(LookFile.leavesMediaBehind(Look(own)) && !LookFile.leavesMediaBehind(day.look))
        #expect(throws: (any Error).self) { try LookFile.read(Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try LookFile.read(Data(text.replacing("atmos-look", with: "other").utf8)) }
    }
}
