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
        // At most two layers, each drawn for the real time and then for the fixed one.
        #expect(surface.status.clockRedraws <= 4)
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

@Suite struct ClockFaceTests {
    static let ids = SceneCatalog.clocks.map(\.id)
    private func pixels(_ face: String?, _ values: [String: OptionValue] = [:], date: Date = noon) throws -> Data {
        let clock = face.map { LayerSettings(sceneID: $0, values: values) }
        // A fixed sky, so only the clock can differ.
        let composition = Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: ["time": .text("day")]), clock: clock)
        return try FrameRenderer.image(of: composition, width: 480, height: 300, date: date).dataProvider!.data! as Data
    }

    @Test func identifiersAreUnique() { #expect(Set(Self.ids).count == Self.ids.count) }

    @Test(arguments: ids) func everyFaceHasTheRequiredOptions(id: String) {
        #expect(Set(FaceOptions.required).isSubset(of: SceneCatalog.clock(id).options.map(\.id)))
    }
    @Test(arguments: ids) func everyFaceDrawsAndFollowsTheTime(id: String) throws {
        let now = try pixels(id)
        #expect(try now != pixels(nil))
        #expect(try now != pixels(id, date: noon.addingTimeInterval(60)))
        #expect(try now != pixels(id, date: noon.addingTimeInterval(3 * 3600)))
    }
    @Test(arguments: ids) func everyFaceWorksInGlass(id: String) throws { #expect(try pixels(id) != pixels(id, ["material": .text("glass")])) }

    /// Catches options that do nothing.
    @Test(arguments: ids) func everyOptionChangesTheFace(id: String) throws {
        for option in SceneCatalog.clock(id).options where option.id != "lock" {
            var base: [String: OptionValue] = [:]
            if let condition = option.shownWhen { base[condition.option] = condition.value }
            let candidates: [OptionValue] = switch (option.kind, option.defaultValue) {
            case (.toggle, .bool(let value)): [.bool(!value)]
            case (.range(let range), _): [.number(range.lowerBound), .number(range.upperBound)]
            case (.choice(let choices), _): choices.map { .text($0.id) }
            default: [.text("#5BB8FF")]
            }
            let evening = noon.addingTimeInterval(8 * 3600), before = try pixels(id, base, date: evening)
            let changed = try candidates.contains { try pixels(id, base.merging([option.id: $0]) { $1 }, date: evening) != before }
            #expect(changed, "\(option.id) has no effect on \(id)")
        }
    }

    @Test func contentCoversEverythingThatIsDrawn() throws {
        // A renderer kept running must match one started fresh; a mismatch means a layer missed a redraw.
        let pool = try FrameRenderer.makePool(width: 480, height: 300)
        func bytes(_ renderer: FrameRenderer, _ date: Date) throws -> Data {
            let buffer = try FrameRenderer.makeBuffer(from: pool)
            try renderer.render(into: buffer, date: date, motion: 0)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 300)
        }
        for id in Self.ids {
            let look = Composition(backdrop: LayerSettings(sceneID: "ridgeline"), clock: LayerSettings(sceneID: id))
            let running = try FrameRenderer(composition: look)
            for step in [0, 1, 61, 10_800, 39_600, 93_600, 3_456_000] as [TimeInterval] {
                let date = noon.addingTimeInterval(step)
                #expect(try bytes(running, date) == bytes(FrameRenderer(composition: look), date), "\(id) is stale after \(step) s")
            }
        }
    }

    @Test func moonPhaseMatchesKnownMoons() {
        // Full moon 2025-01-13 22:27 UTC, new moon 2024-12-30 22:27 UTC.
        #expect(abs(Moment(Date(timeIntervalSince1970: 1_736_807_220)).moonPhase - 0.5) < 0.04)
        let new = Moment(Date(timeIntervalSince1970: 1_735_597_620)).moonPhase
        #expect(min(new, 1 - new) < 0.04)
    }
}

@Suite struct BackdropSceneTests {
    static let ids = SceneCatalog.backdrops.map(\.id)
    private func frames(_ id: String, _ values: [String: OptionValue] = [:], hour: Double = 12.58, motions: [Double] = [0]) throws -> [[UInt8]] {
        let pool = try FrameRenderer.makePool(width: 240, height: 150)
        let renderer = try FrameRenderer(composition: Composition(backdrop: LayerSettings(sceneID: id, values: values), clock: nil))
        return try motions.map { motion in
            let buffer = try FrameRenderer.makeBuffer(from: pool)
            try renderer.render(into: buffer, date: Calendar.current.startOfDay(for: noon).addingTimeInterval(hour * 3600), motion: motion)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return Array(UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 150))
        }
    }
    private func largestDifference(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0 }

    @Test func identifiersAreUnique() { #expect(Set(Self.ids).count == Self.ids.count) }

    @Test(arguments: ids) func everySceneMovesAndIsNotFlat(id: String) throws {
        let images = try frames(id, motions: [0, 6])
        #expect(largestDifference(images[0], images[1]) > 8)
        #expect(Set(images[0]).count > 40)
    }

    @Test(arguments: ids) func motionZeroStandsStill(id: String) throws {
        let images = try frames(id, ["motion": .number(0)], motions: [0, 6])
        #expect(images[0] == images[1])
    }

    @Test(arguments: ids.filter { $0 != "ridgeline" }) func sceneLoopsWithoutASeam(id: String) throws {
        let images = try frames(id, motions: [0, SceneLoop.seconds - 0.001, SceneLoop.seconds])
        #expect(largestDifference(images[0], images[1]) <= 3)
        #expect(largestDifference(images[0], images[2]) <= 1)
    }

    @Test(arguments: ids) func everyOptionChangesTheScene(id: String) throws {
        for option in SceneCatalog.backdrop(id).options where option.id != "motion" {
            let candidates: [OptionValue] = switch (option.kind, option.defaultValue) {
            case (.toggle, .bool(let value)): [.bool(!value)]
            case (.range(let range), _): [.number(range.lowerBound), .number(range.upperBound)]
            case (.choice(let choices), _): choices.map { .text($0.id) }
            default: []
            }
            let before = try frames(id, hour: 23.4)[0]
            #expect(try candidates.contains { try frames(id, [option.id: $0], hour: 23.4)[0] != before }, "\(option.id) has no effect on \(id)")
        }
    }

    @Test func tideChangesHourWithoutAJump() throws {
        let before = try frames("tide", ["dim": .bool(false)], hour: 13.9999)[0], after = try frames("tide", ["dim": .bool(false)], hour: 14.0001)[0]
        #expect(largestDifference(before, after) <= 14)
    }
}
