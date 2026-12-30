import AtmosCore
@testable import AtmosRendering
import CoreGraphics
import CoreVideo
import Foundation
import Testing

private let noon = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000)).addingTimeInterval(12 * 3600 + 34 * 60)

private func pixels(backdrop: [String: OptionValue] = [:], clock: [String: OptionValue]? = [:], date: Date = noon, motion: Double = 0) throws -> Data {
    let composition = Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: backdrop), clock: clock.map { LayerSettings(sceneID: "numeral", values: $0) })
    let image = try FrameRenderer.image(of: composition, width: 480, height: 300, date: date, motion: motion)
    return image.dataProvider!.data! as Data
}

@Suite struct RenderingTests {
    @Test func renderingIsRepeatable() throws { #expect(try pixels() == pixels()) }

    @Test(arguments: [
        ("typeface", OptionValue.text("serif")), ("weight", .number(1)), ("color", .text("#FFC9A3")), ("scale", .number(1.6)),
        ("position", .text("bottomLeft")), ("seconds", .bool(true)), ("date", .bool(false)),
    ]) func clockOptionChangesPixels(key: String, value: OptionValue) throws {
        #expect(try pixels() != pixels(clock: [key: value]))
    }

    @Test(arguments: ["expanded", "sans", "rounded", "serif", "mono"])
    func weightWorksInEveryTypeface(typeface: String) throws {
        let looks = try [0, 0.5, 1].map { try pixels(clock: ["typeface": .text(typeface), "weight": .number($0)]) }
        #expect(Set(looks).count == 3)
    }

    @Test func glassIsRepeatableAndDiffersFromSolid() throws {
        let glass: [String: OptionValue] = ["material": .text("glass")]
        #expect(try pixels(clock: glass) == pixels(clock: glass))
        #expect(try pixels(clock: glass) != pixels())
    }

    @Test(arguments: [("frost", OptionValue.number(1)), ("frost", .number(0)), ("depth", .number(0)), ("color", .text("#FFC9A3")), ("date", .bool(false))])
    func glassOptionChangesPixels(key: String, value: OptionValue) throws {
        #expect(try pixels(clock: ["material": .text("glass")]) != pixels(clock: ["material": .text("glass"), key: value]))
    }

    @Test func glassShowsTheSceneBehindIt() throws {
        // Same clock, different sky: the middle of a clear glass stroke must change with it.
        let clear: [String: OptionValue] = ["material": .text("glass"), "frost": .number(0), "weight": .number(1)]
        let day = try pixels(backdrop: ["time": .text("day")], clock: clear), night = try pixels(backdrop: ["time": .text("night")], clock: clear)
        let solid: [String: OptionValue] = ["weight": .number(1)]
        let solidDay = try pixels(backdrop: ["time": .text("day")], clock: solid), solidNight = try pixels(backdrop: ["time": .text("night")], clock: solid)
        // Pixels a solid clock covers completely are the ones that match across both skies.
        let covered = solidDay.indices.filter { $0 % 4 == 1 && solidDay[$0] == 255 && solidNight[$0] == 255 }
        #expect(covered.count > 500)
        #expect(covered.filter { abs(Int(day[$0]) - Int(night[$0])) > 20 }.count > covered.count * 8 / 10)
    }

    @Test(arguments: ["top", "bottomLeft", "bottomRight"]) func oversizedGlassStaysInBounds(position: String) throws {
        _ = try pixels(clock: ["material": .text("glass"), "scale": .number(2), "seconds": .bool(true), "position": .text(position)])
    }

    @Test func timeFormatChangesPixels() throws {
        let evening = noon.addingTimeInterval(6 * 3600)
        #expect(try pixels(clock: ["format": .text("12")], date: evening) != pixels(clock: ["format": .text("24")], date: evening))
    }

    @Test(arguments: [("time", OptionValue.text("night")), ("grade", .text("ember")), ("mist", .number(0))])
    func backdropOptionChangesPixels(key: String, value: OptionValue) throws {
        #expect(try pixels(clock: nil) != pixels(backdrop: [key: value], clock: nil))
    }

    @Test func removingTheClockChangesPixels() throws { #expect(try pixels() != pixels(clock: nil)) }

    @Test func skyFollowsTheClock() throws {
        #expect(try pixels(clock: nil) != pixels(clock: nil, date: noon.addingTimeInterval(6 * 3600)))
    }

    @Test func everyDescriptorDefaultIsValid() {
        for descriptor in SceneCatalog.backdrops + SceneCatalog.clocks {
            for option in descriptor.options { #expect(option.resolve(option.defaultValue) == option.defaultValue) }
        }
    }

    @Test func unknownScenesFallBack() throws {
        let composition = Composition(backdrop: LayerSettings(sceneID: "future"), clock: LayerSettings(sceneID: "future"))
        _ = try FrameRenderer.image(of: composition, width: 64, height: 64, date: noon)
    }

    @Test func midnightHasNoColorJump() {
        let before = SkyPalette.at(hour: 23.9999), after = SkyPalette.at(hour: 0)
        #expect(abs(before.horizon.red - after.horizon.red) < 0.001)
    }
}

@Suite(.serialized) struct SurfaceTests {
    private func surface(preview: Bool = false) throws -> WallpaperSurface {
        try WallpaperSurface(composition: .standard, size: CGSize(width: 320, height: 200), scale: 1, state: PlaybackState(isPreview: preview))
    }

    @Test func hasAFrameImmediately() throws { #expect(try surface().currentFrame() != nil) }

    @Test func animatesPausesAndResumes() async throws {
        let surface = try surface()
        try await Task.sleep(for: .seconds(1))
        let running = surface.status.frames
        #expect((20...36).contains(running))
        surface.setPlayback { $0.isActive = false }
        let paused = surface.status.frames
        try await Task.sleep(for: .milliseconds(400))
        #expect(surface.status.frames == paused)
        surface.setPlayback { $0.isActive = true }
        try await Task.sleep(for: .milliseconds(400))
        #expect(surface.status.frames > paused + 5)
        surface.stop()
    }

    @Test func clockIsRedrawnOnlyWhenItChanges() async throws {
        let surface = try surface()
        surface.setDateSource { noon }
        try await Task.sleep(for: .milliseconds(600))
        #expect(surface.status.clockRedraws <= 2)
        surface.stop()
    }

    @Test func pausedSurfaceStillShowsNewSettings() async throws {
        let surface = try surface()
        surface.setPlayback { $0.isActive = false }
        let before = surface.status.frames
        surface.setComposition(Composition(backdrop: LayerSettings(sceneID: "ridgeline"), clock: nil))
        #expect(surface.status.frames == before + 1)
        surface.stop()
    }

    @Test func resizeChangesTheFrame() throws {
        let surface = try surface()
        surface.resize(to: CGSize(width: 400, height: 250), scale: 2)
        #expect(CVPixelBufferGetWidth(try #require(surface.currentFrame())) == 800)
        surface.stop()
    }
}
