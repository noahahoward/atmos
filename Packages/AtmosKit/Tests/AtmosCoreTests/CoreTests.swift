import AtmosCore
import Foundation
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

    @Test func displaysFallBackToShared() {
        var settings = AtmosSettings()
        let custom = Composition(backdrop: LayerSettings(sceneID: "x"), clock: nil)
        settings.displays["A"] = custom
        #expect(settings.composition(forDisplay: "A") == custom)
        #expect(settings.composition(forDisplay: "B") == settings.shared)
        #expect(settings.composition(forDisplay: nil) == settings.shared)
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
    @Test func hexRoundTrips() { #expect(RGB(hex: "#1A2B3C")?.hex == "#1A2B3C") }
}

@Suite struct PlaybackPolicyTests {
    private func rate(preview: Bool = false, _ change: (inout PlaybackState) -> Void = { _ in }) -> Int {
        var state = PlaybackState(isPreview: preview); change(&state); return state.frameRate
    }
    @Test func wallpaperRunsOnDesktopLockAndScreenSaver() {
        #expect(rate() == 30)
        #expect(rate { $0.mode = .locked } == 30)
        #expect(rate { $0.mode = .idle } == 30)
    }
    @Test func hiddenSurfacesStop() {
        #expect(rate { $0.isActive = false } == 0)
        #expect(rate { $0.isDisplayAsleep = true } == 0)
        #expect(rate(preview: true) { $0.mode = .idle } == 0)
    }
    @Test func constrainedPowerSlowsDown() {
        #expect(rate { $0.isLowPower = true } == 10)
        #expect(rate { $0.isHot = true } == 10)
    }
    @Test func unknownSystemModesActLikeTheDesktop() { #expect(PresentationMode(systemName: "future") == .desktop) }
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
