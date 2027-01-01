import AppKit
import AtmosCore
import AVFoundation
@testable import AtmosRendering
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import simd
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
        try WallpaperSurface(look: Look(.standard), size: CGSize(width: 320, height: 200), scale: 1, state: PlaybackState(isPreview: preview))
    }

    @Test func hasAFrameImmediately() throws { #expect(try surface().currentFrame() != nil) }

    @Test func animatesPausesAndResumes() async throws {
        let surface = try surface()
        try await Task.sleep(for: .seconds(1))
        let running = surface.status, rate = Double(running.frameRate)
        #expect(rate >= 24)
        #expect((rate * 0.6...rate * 1.2 + 2).contains(Double(running.frames)))
        surface.setPlayback { $0.isActive = false }
        try await Task.sleep(for: .milliseconds(100))  // Frames already being drawn may still arrive.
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
        surface.setLook(Look(Composition(backdrop: LayerSettings(sceneID: "ridgeline"), clock: nil)))
        #expect(surface.status.frames == before + 1)
        surface.stop()
    }

    private func bytes(_ surface: WallpaperSurface) throws -> Data {
        let frame = try #require(surface.currentFrame())
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        return Data(bytes: CVPixelBufferGetBaseAddress(frame)!, count: CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame))
    }
    private static let still = LayerSettings(sceneID: "ridgeline", values: ["motion": .number(0), "time": .text("day")])
    private let bare = Composition(backdrop: still, clock: nil), withClock = Composition(backdrop: still, clock: LayerSettings(sceneID: "numeral"))

    @Test func lockScreenShowsItsOwnLook() async throws {
        let surface = try surface()
        surface.setDateSource { noon }
        surface.setLook(Look(bare, lock: withClock))
        try await Task.sleep(for: .milliseconds(200))
        let desktop = try bytes(surface)
        surface.setPlayback { $0.mode = .locked }
        try await Task.sleep(for: .milliseconds(150))
        let fading = try bytes(surface)
        try await Task.sleep(for: .milliseconds(700))
        let locked = try bytes(surface)
        #expect(Set([desktop, fading, locked]).count == 3)
        surface.setPlayback { $0.mode = .desktop }
        try await Task.sleep(for: .milliseconds(850))
        #expect(try bytes(surface) == desktop)
        // Without its own look, the lock screen matches the desktop.
        surface.setLook(Look(bare))
        surface.setPlayback { $0.mode = .locked }
        try await Task.sleep(for: .milliseconds(850))
        #expect(try bytes(surface) == desktop)
        surface.stop()
    }

    @Test(arguments: [true, false]) func hiddenSurfaceSwitchesLookAtOnce(isCovered: Bool) throws {
        let surface = try surface()
        surface.setDateSource { noon }
        surface.setLook(Look(bare, lock: withClock))
        surface.setPlayback { $0.isActive = isCovered; $0.isCovered = isCovered; $0.mode = .locked }
        _ = surface.status
        surface.setPlayback { $0.mode = .desktop }
        let desktop = try bytes(surface)
        surface.setLook(Look(bare))
        surface.setPlayback { $0.isActive = false }
        #expect(try bytes(surface) == desktop)
        surface.stop()
    }

    @Test func menuBarStripIsShadedOnTheDesktopOnly() async throws {
        /// Average brightness, 0 to 255, of some rows.
        func brightness(_ surface: WallpaperSurface, _ rows: Range<Int>) throws -> Double {
            let data = try bytes(surface), stride = data.count / 200
            let values = data[(data.startIndex + rows.lowerBound * stride)..<(data.startIndex + rows.upperBound * stride)]
            return Double(values.reduce(0) { $0 + Int($1) }) / Double(values.count)
        }
        let surface = try surface()
        surface.setDateSource { noon }
        surface.setLook(Look(bare))
        try await Task.sleep(for: .milliseconds(100))
        let plain = try brightness(surface, 0..<24), below = try brightness(surface, 24..<200)
        surface.setMenuBarText(.white)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try brightness(surface, 0..<24) == plain)  // Nothing until the display is known to have a menu bar.
        surface.setMenuBarStrip(.tinted(24))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try brightness(surface, 0..<24) < plain * 0.6)
        #expect(try brightness(surface, 24..<200) == below)
        surface.setMenuBarText(.black)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try brightness(surface, 0..<24) > plain + 15)
        // Behind another app's cover: solid, so 0 but for the unused alpha byte.
        surface.setMenuBarText(.white)
        surface.setMenuBarStrip(.plain(24))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try brightness(surface, 0..<24) == 63.75)
        #expect(try brightness(surface, 24..<200) == below)
        surface.setMenuBarStrip(.none)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try brightness(surface, 0..<24) == plain)
        surface.setMenuBarStrip(.plain(24))
        // The lock screen has no menu bar, whether or not it has its own look.
        for look in [Look(bare), Look(withClock, lock: bare)] {
            surface.setLook(look)
            surface.setPlayback { $0.mode = .locked }
            try await Task.sleep(for: .milliseconds(700))
            #expect(try brightness(surface, 0..<24) == plain)
        }
        surface.stop()
    }

    @Test func qualityLimitsRateAndSize() async throws {
        let surface = try surface()
        surface.setQuality(Quality(frameRate: 30, resolution: 0.5))
        _ = surface.takePace()
        try await Task.sleep(for: .seconds(1))
        let pace = surface.takePace()
        #expect((20...33).contains(pace.frames))
        #expect(CVPixelBufferGetWidth(try #require(surface.currentFrame())) == 160)
        surface.setQuality(Quality(resolution: .nan))
        #expect(surface.status.width == 320)
        surface.stop()
    }

    @Test func preparedClockMatchesAFreshOne() async throws {
        let look = Composition(backdrop: Self.still, clock: LayerSettings(sceneID: "numeral", values: ["seconds": .bool(true), "material": .text("glass")]))
        let pool = try FrameRenderer.makePool(width: 480, height: 300), next = noon.addingTimeInterval(1)
        func draw(_ renderer: FrameRenderer, _ date: Date) throws -> Data {
            let buffer = try FrameRenderer.makeBuffer(from: pool)
            try renderer.render(into: buffer, date: date, motion: 0)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 300)
        }
        let running = try FrameRenderer(composition: look)
        let now = try draw(running, noon)
        running.prepareClock(for: next, width: 480, height: 300)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try draw(running, noon) == now)
        #expect(try draw(running, next) == draw(FrameRenderer(composition: look), next))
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
        for option in SceneCatalog.clock(id).options {
            var base: [String: OptionValue] = [:]
            if let condition = option.shownWhen { base[condition.option] = condition.value }
            let candidates: [OptionValue] = switch (option.kind, option.defaultValue) {
            case (.toggle, .bool(let value)): [.bool(!value)]
            case (.range(let range), _): [.number(range.lowerBound), .number(range.upperBound)]
            case (.choice(let choices), _): choices.map { .text($0.id) }
            case (.date, _): [.text("2031-05-04T09:30:00")]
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

    @Test func countdownCountsDownAndThenUp() {
        let target = noon, hour = 3600.0
        func text(_ offset: TimeInterval) -> [String] {
            let gap = CountdownFace.Gap(from: target.addingTimeInterval(offset), to: target)
            return [CountdownFace.headline(gap, seconds: true), CountdownFace.detail(gap, seconds: true)]
        }
        #expect(text(-26 * hour - 5) == ["1", "day and 02:00:05 until"])
        #expect(text(-26 * hour - 4.4) == ["1", "day and 02:00:05 until"])
        #expect(text(-61) == ["0:01:01", "until"])
        #expect(text(0) == ["0:00:00", "since"])
        #expect(text(50 * hour) == ["2", "days and 02:00:00 since"])
    }
    @Test func countdownStartsWithTheNewYear() {
        let options = CountdownFace.face.descriptor.resolve([:]), calendar = Calendar(identifier: .gregorian)
        let target = CountdownFace.target(options, now: noon)
        #expect(calendar.dateComponents([.year, .month, .day, .hour], from: target) == DateComponents(year: calendar.component(.year, from: noon) + 1, month: 1, day: 1, hour: 0))
    }

    @Test func clocksDrawnAtTheSameTimeDoNotMix() async throws {
        let ids = ["field", "grid", "world", "stack"], alone = try ids.map { try pixels($0) }
        let wrong = try await withThrowingTaskGroup(of: Bool.self) { group in
            for n in 0..<240 { group.addTask { try pixels(ids[n % 4]) != alone[n % 4] } }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(wrong == 0)
    }

    @Test func moonPhaseMatchesKnownMoons() {
        // Full moon 2025-01-13 22:27 UTC, new moon 2024-12-30 22:27 UTC.
        #expect(abs(Moment(Date(timeIntervalSince1970: 1_736_807_220)).moonPhase - 0.5) < 0.04)
        let new = Moment(Date(timeIntervalSince1970: 1_735_597_620)).moonPhase
        #expect(min(new, 1 - new) < 0.04)
    }
}

@Suite struct BackdropSceneTests {
    /// The user's own scene has nothing to show by itself; see `OwnSceneTests`.
    static let ids = SceneCatalog.backdrops.map(\.id).filter { $0 != "own" }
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

    @Test(arguments: [0.01, 0.1, 0.3, 0.5, 0.7, 0.9, 0.99]) func tideMovesAllHourAllOver(share: Double) throws {
        for waves in [0.0, 1] {
            let images = try frames("tide", ["waves": .number(waves), "dim": .bool(false)], hour: 14 + share, motions: [0, 3])
            // In every fifth of the height, a good part of the pixels change visibly within three seconds.
            for band in 0..<5 {
                let row = images[0].count / 150, range = band * 30 * row..<(band + 1) * 30 * row
                let changed = range.filter { $0 % 4 < 3 && abs(Int(images[0][$0]) - Int(images[1][$0])) >= 3 }.count
                #expect(changed > range.count / 25, "band \(band) at \(share) with waves \(waves): \(changed) of \(range.count)")
            }
        }
    }

    @Test func tideChangesHourWithoutAJump() throws {
        let before = try frames("tide", ["dim": .bool(false)], hour: 13.9999)[0], after = try frames("tide", ["dim": .bool(false)], hour: 14.0001)[0]
        #expect(largestDifference(before, after) <= 14)
    }
}

@Suite struct EffectTests {
    static let ids = Effects.all.map(\.descriptor.id)
    private func look(_ effects: [LayerSettings], motion: [String: OptionValue] = ["motion": .number(0)], clock: LayerSettings? = nil) -> Composition {
        Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: ["time": .text("day")].merging(motion) { $1 }), clock: clock, effects: effects)
    }
    private func draw(_ composition: Composition, at motion: Double = 3, _ change: (FrameRenderer) -> Void = { _ in }) throws -> [UInt8] {
        let renderer = try FrameRenderer(composition: composition), buffer = try FrameRenderer.makeBuffer(from: FrameRenderer.makePool(width: 480, height: 300))
        change(renderer)
        try renderer.render(into: buffer, date: noon, motion: motion)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return Array(UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 300))
    }
    /// Whether people could see the difference. Effects also dither, which changes pixels by one.
    private func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool { zip(a, b).contains { abs(Int($0) - Int($1)) > 6 } }
    /// A moment with a flash, for lightning.
    private func moment(_ id: String, _ values: [String: OptionValue] = [:]) throws -> Double {
        guard id == "lightning" else { return 3 }
        let plain = try draw(look([]))
        return try #require(stride(from: 0.0, to: 40, by: 0.25).first { time in differs(try! draw(look([LayerSettings(sceneID: id, values: values)]), at: time), plain) })
    }

    @Test func identifiersAreUnique() { #expect(Set(SceneCatalog.effects.map(\.id)).count == SceneCatalog.effects.count) }

    @Test(arguments: ids) func everyEffectAndOptionShows(id: String) throws {
        let descriptor = try #require(Effects.all.first { $0.descriptor.id == id }).descriptor, time = try moment(id)
        let plain = try draw(look([]), at: time), before = try draw(look([LayerSettings(sceneID: id)]), at: time)
        #expect(differs(before, plain))
        for option in descriptor.options where option.id != "often" {
            let candidates: [OptionValue] = switch option.kind {
            case .toggle: [.bool(true), .bool(false)]
            case .range(let range): [.number(range.lowerBound), .number(range.upperBound)]
            default: [.text("#5BB8FF")]
            }
            #expect(try candidates.contains { differs(try draw(look([LayerSettings(sceneID: id, values: [option.id: $0])]), at: time), before) }, "\(option.id) has no effect on \(id)")
        }
    }

    @Test func raindropsRunAndKeepTheirPlaceBetweenLooks() throws {
        let renderer = try FrameRenderer(composition: look([LayerSettings(sceneID: "raindrops")])), pool = try FrameRenderer.makePool(width: 480, height: 300)
        func frame(_ motion: Double, _ renderer: FrameRenderer) throws -> [UInt8] {
            let buffer = try FrameRenderer.makeBuffer(from: pool)
            try renderer.render(into: buffer, date: noon, motion: motion)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return Array(UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 300))
        }
        let first = try frame(0, renderer)
        #expect(try frame(0, renderer) == first)  // Time stands still, and so does the water.
        for step in 1...20 { _ = try frame(Double(step) / 30, renderer) }
        #expect(differs(first, try frame(21.0 / 30, renderer)))
        // Two looks share one pane.
        let backdrops = BackdropPool(), desktop = try FrameRenderer(composition: look([LayerSettings(sceneID: "raindrops")]), backdrops: backdrops)
        let lock = try FrameRenderer(composition: look([LayerSettings(sceneID: "raindrops")]), backdrops: backdrops)
        for step in 0...20 { _ = try frame(Double(step) / 30, desktop) }
        #expect(try frame(20.0 / 30, desktop) == frame(20.0 / 30, lock))
    }

    @Test(arguments: ["fog", "rain", "snow", "embers", "grain"]) func weatherMoves(id: String) throws {
        #expect(differs(try draw(look([LayerSettings(sceneID: id)]), at: 3), try draw(look([LayerSettings(sceneID: id)]), at: 3.5)))
    }

    @Test func effectsStayBehindTheClock() throws {
        // A solid white clock covers snow completely where it is fully opaque.
        let clock = LayerSettings(sceneID: "numeral", values: ["weight": .number(1), "scale": .number(2)])
        let without = try draw(look([], clock: clock)), with = try draw(look([LayerSettings(sceneID: "color", values: ["brightness": .number(-1)])], clock: clock))
        let white = without.indices.filter { $0 % 4 < 3 && without[$0] == 255 }
        #expect(white.count > 5000)
        #expect(white.filter { with[$0] == 255 }.count > white.count * 95 / 100)
    }

    @Test func unknownEffectsAreIgnored() throws { #expect(try draw(look([LayerSettings(sceneID: "future")])) == draw(look([]))) }

    @Test func lightningNeverFlashesFasterThanIsSafe() throws {
        // Count rises in average brightness over a minute at the most frequent setting.
        let storm = look([LayerSettings(sceneID: "lightning", values: ["often": .number(1), "strength": .number(1)])])
        let renderer = try FrameRenderer(composition: storm), pool = try FrameRenderer.makePool(width: 64, height: 40)
        var rises: [Double] = [], last = 0.0, isUp = false
        for frame in 0..<1800 {
            let time = Double(frame) / 30, buffer = try FrameRenderer.makeBuffer(from: pool)
            try renderer.render(into: buffer, date: noon, motion: time)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let bytes = UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 40)
            let level = Double(bytes.reduce(0) { $0 + Int($1) }) / Double(bytes.count)
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            if frame > 0, level > last + 1, !isUp { rises.append(time); isUp = true } else if level < last { isUp = false }
            last = level
        }
        #expect(rises.count > 5)
        for start in rises { #expect(rises.filter { $0 >= start && $0 < start + 1 }.count <= 2) }
    }

    @Test func parallaxFollowsThePointerUnlessCalm() throws {
        let clock = LayerSettings(sceneID: "numeral"), deep = look([LayerSettings(sceneID: "parallax")], clock: clock), flat = look([], clock: clock)
        let still = try draw(deep), left = try draw(deep) { $0.pointer = SIMD2(-1, 0) }, right = try draw(deep) { $0.pointer = SIMD2(1, 0) }
        #expect(try still == draw(flat))
        #expect(Set([still, left, right]).count == 3)
        #expect(try draw(deep) { $0.pointer = SIMD2(1, 0); $0.isCalm = true } == still)
        #expect(try draw(flat) { $0.pointer = SIMD2(1, 0) } == still)
    }

    @Test(arguments: BackdropSceneTests.ids) func everySceneHasDepth(id: String) throws {
        let scene = Composition(backdrop: LayerSettings(sceneID: id), clock: nil, effects: [LayerSettings(sceneID: "parallax")])
        #expect(try draw(scene) != draw(scene) { $0.pointer = SIMD2(1, 1) })
    }
}

@Suite(.serialized) struct OwnSceneTests {
    private let folder = MediaLibrary(folder: FileManager.default.temporaryDirectory.appending(path: "atmos-media-\(UUID().uuidString)"))
    private let device = MTLCreateSystemDefaultDevice()!
    private func finish() { try? FileManager.default.removeItem(at: folder.folder) }
    private func context(isIdle: Bool = false) -> FrameContext {
        var context = FrameContext(size: SIMD2(320, 200), daylight: DaylightClock(hour: 12), localHour: 12, motion: 0)
        context.isIdle = isIdle; context.scale = 1
        return context
    }
    private func options(_ values: [String: OptionValue] = [:]) -> ResolvedOptions { OwnScene.descriptor.resolve(values) }

    /// Average color of a texture, as blue, green, red.
    private func average(_ texture: any MTLTexture) throws -> [Int] {
        let queue = try #require(device.makeCommandQueue()), buffer = try #require(queue.makeCommandBuffer()), row = (texture.width * 4 + 255) / 256 * 256
        let store = try #require(device.makeBuffer(length: row * texture.height)), blit = try #require(buffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                  to: store, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * texture.height)
        blit.endEncoding(); buffer.commit(); buffer.waitUntilCompleted()
        let bytes = UnsafeRawBufferPointer(start: store.contents(), count: store.length)
        return (0..<3).map { channel in
            var sum = 0
            for y in 0..<texture.height { for x in 0..<texture.width { sum += Int(bytes[y * row + x * 4 + channel]) } }
            return sum / (texture.width * texture.height)
        }
    }

    private func photo(_ width: Int, _ height: Int, left: CGColor, right: CGColor) throws -> URL {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(left); context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(right); context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let url = FileManager.default.temporaryDirectory.appending(path: "atmos-\(UUID().uuidString).png")
        try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    @Test func photosLoadUprightInTheRightColors() throws {
        defer { finish() }
        let file = try photo(400, 100, left: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), right: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        defer { try? FileManager.default.removeItem(at: file) }
        let item = try folder.add(file)
        #expect(item.kind == .photo)
        let texture = try #require(PhotoSource(folder.url(of: item)!, item, device: device).picture(context(), options()))
        #expect(texture.width == 400 && texture.height == 100)
        let color = try average(texture)
        #expect(abs(color[0] - 127) < 3 && color[1] < 3 && abs(color[2] - 127) < 3)
    }

    @Test func everyOptionChangesAPhoto() throws {
        defer { finish(); OwnScene.library = .standard }
        OwnScene.library = folder
        let file = try photo(400, 100, left: CGColor(srgbRed: 1, green: 0.2, blue: 0, alpha: 1), right: CGColor(srgbRed: 0, green: 0.4, blue: 1, alpha: 1))
        defer { try? FileManager.default.removeItem(at: file) }
        let item = try folder.add(file)
        func look(_ values: [String: OptionValue], pointer: SIMD2<Float> = .zero, effects: [LayerSettings] = []) throws -> [UInt8] {
            let scene = Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(item.text)].merging(values) { $1 }), clock: nil, effects: effects)
            let renderer = try FrameRenderer(composition: scene), pixels = try FrameRenderer.makeBuffer(from: FrameRenderer.makePool(width: 320, height: 200))
            renderer.pointer = pointer
            try renderer.render(into: pixels, date: noon, motion: 0)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            return Array(UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(pixels)!, count: CVPixelBufferGetBytesPerRow(pixels) * 200))
        }
        func pixel(_ image: [UInt8], _ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(image[y * image.count / 200 + x * 4 + $0]) } }
        let plain = try look([:]), fit = try look(["fit": .text("fit")])
        // Covering the display: red on the left, blue on the right, at every height.
        for y in [2, 100, 197] { #expect(pixel(plain, 20, y) == [0, 51, 255] && pixel(plain, 300, y) == [255, 102, 0]) }
        // Showing all of it: 320 by 80 in the middle, and dark above.
        #expect(pixel(fit, 20, 100) == [0, 51, 255] && pixel(fit, 20, 5)[2] < 130)
        #expect(pixel(try look(["dim": .number(1)]), 20, 100)[2] < 40)
        #expect(try look(["blur": .number(1)]) != plain)
        let deep = [LayerSettings(sceneID: "parallax", values: ["strength": .number(1)])]
        let left = try look([:], pointer: SIMD2(-1, 0), effects: deep), right = try look([:], pointer: SIMD2(1, 0), effects: deep)
        #expect(left != right)
        // No edge shows, however far it moves.
        for y in [0, 199] { #expect(pixel(left, 0, y) == [0, 51, 255] && pixel(right, 319, y) == [255, 102, 0]) }
    }

    /// A second of red, then a second of green.
    private func film() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "atmos-\(UUID().uuidString).mp4"), writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 192])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for frame in 0..<40 {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 192, kCVPixelFormatType_32BGRA, nil, &made)
            let pixels = made!
            CVPixelBufferLockBaseAddress(pixels, [])
            var color: UInt32 = frame < 20 ? 0xFFE0_1010 : 0xFF10_E010
            memset_pattern4(CVPixelBufferGetBaseAddress(pixels)!, &color, CVPixelBufferGetBytesPerRow(pixels) * 192)
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: 20))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    @Test func videosPlayLoopAndRest() async throws {
        defer { finish() }
        let file = try await film()
        defer { try? FileManager.default.removeItem(at: file) }
        let item = try folder.add(file)
        #expect(item.kind == .video)
        let source = VideoSource(folder.url(of: item)!, item, device: device)
        var seen: [String] = []
        // Five seconds of a two-second film: both colors must come around again.
        for _ in 0..<100 {
            if let texture = source.picture(context(), options()) {
                let color = try average(texture), name = color[2] > color[1] ? "red" : "green"
                if seen.last != name { seen.append(name) }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(seen.count >= 4, "\(seen)")
        // Hidden behind windows it stops, and shows the picture it had.
        for _ in 0..<5 { _ = source.picture(context(isIdle: true), options()); try await Task.sleep(for: .milliseconds(600)) }
        let resting = try average(try #require(source.picture(context(isIdle: true), options())))
        try await Task.sleep(for: .milliseconds(1000))
        #expect(try average(try #require(source.picture(context(isIdle: true), options()))) == resting)
    }

    @Test func missingAndForeignSourcesShowAPlainScene() throws {
        for text in ["", "photo|gone.jpg|Gone", "photo|../settings.json|Sneaky", "video|gone.mp4|Gone"] {
            let look = Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(text)]), clock: nil)
            _ = try FrameRenderer.image(of: look, width: 64, height: 40, date: noon)
        }
    }

    /// A frame over YouTube's player, as blue, green, red and alpha for a pixel.
    private func overPlayer(_ link: String = "https://youtu.be/aqz-KE-bpKQ", clock: LayerSettings? = nil, effects: [String] = [], isStill: Bool = false, mark: CGImage? = nil) throws -> (Int, Int) -> [Int] {
        let item = try #require(MediaReference(link: link))
        let look = Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(item.text)]), clock: clock, effects: effects.map { LayerSettings(sceneID: $0) })
        let renderer = try FrameRenderer(composition: look, backdrops: BackdropPool()), pixels = try FrameRenderer.makeBuffer(from: FrameRenderer.makePool(width: 480, height: 300))
        renderer.scale = 1; renderer.isStill = isStill; renderer.markImage = mark
        #expect(renderer.showsPlayer == !isStill)
        try renderer.render(into: pixels, date: noon, motion: 3)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(pixels), bytes = Array(UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(pixels)!, count: row * 300))
        return { x, y in (0..<4).map { Int(bytes[y * row + x * 4 + $0]) } }
    }
    private func red() -> CGImage {
        let red = CGContext(data: nil, width: 264, height: 184, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        red.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); red.fill(CGRect(x: 0, y: 0, width: 264, height: 184))
        return red.makeImage()!
    }

    @Test func nothingButTheClockCoversYouTubesPlayer() throws {
        let clock = LayerSettings(sceneID: "numeral", values: ["weight": .number(1), "date": .bool(false)]), mark = red()
        // Clear everywhere, even with every effect on, except for the icon in the corner.
        let bare = try overPlayer(effects: SceneCatalog.effects.map(\.id), mark: mark)
        for y in stride(from: 0, to: 300, by: 7) { for x in stride(from: 0, to: 400, by: 7) { #expect(bare(x, y) == [0, 0, 0, 0]) } }
        // White at half strength, not red.
        #expect(bare(480 - 26 - 15, 300 - 26 - 10) == [128, 128, 128, 128])
        #expect(bare(480 - 26 - 31, 300 - 26 - 10) == [0, 0, 0, 0])
        // The clock is drawn with clean edges, and is solid even when glass is chosen.
        var glass = clock
        glass.values["material"] = .text("glass")
        let solid = try overPlayer(clock: clock, mark: mark), asGlass = try overPlayer(clock: glass, mark: mark)
        var opaque = 0, clear = 0
        for y in 0..<300 { for x in 0..<480 {
            let pixel = solid(x, y)
            #expect(pixel == asGlass(x, y))
            #expect(pixel[0] <= pixel[3] && pixel[1] <= pixel[3] && pixel[2] <= pixel[3])  // Premultiplied.
            if pixel[3] == 255 { opaque += 1 } else if pixel[3] == 0 { clear += 1 }
        } }
        #expect(opaque > 1000 && clear > 60_000)
    }

    @Test func theMenuBarStripIsNeverSolidOverYouTubeUnlessItShouldBe() throws {
        func top(amount: Float, plain: Float) throws -> Int {
            let item = try #require(MediaReference(link: "https://youtu.be/aqz-KE-bpKQ"))
            let renderer = try FrameRenderer(composition: Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(item.text)]), clock: nil), backdrops: BackdropPool())
            let pixels = try FrameRenderer.makeBuffer(from: FrameRenderer.makePool(width: 64, height: 64))
            renderer.markImage = red()
            renderer.menuBarShade = .init(light: 0, amount: amount, height: 10, plain: plain)
            try renderer.render(into: pixels, date: noon, motion: 0)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            return Int(CVPixelBufferGetBaseAddress(pixels)!.load(fromByteOffset: 3, as: UInt8.self))
        }
        #expect(try top(amount: 0, plain: 1) == 0)  // The lock screen.
        #expect(try top(amount: 1, plain: 1) == 255)
        #expect((100...200).contains(try top(amount: 1, plain: 0)))
    }

    @Test func clipsUseTheChosenTimes() throws {
        func clip(_ values: [String: OptionValue], link: String = "https://youtu.be/aqz-KE-bpKQ?t=9") throws -> PlayerClip {
            let item = try #require(MediaReference(link: link))
            return try #require(PlayerClip(Composition(backdrop: LayerSettings(sceneID: "own", values: values.merging(["source": .text(item.text)]) { $1 }), clock: nil)))
        }
        #expect(try clip([:]).start == 9 && clip([:]).end == nil)
        let both = try clip(["start": .text("0:15"), "end": .text("2:00")])
        #expect(both.start == 15 && both.end == 120)
        #expect(try clip(["start": .text("0:00")]).start == 0)
        #expect(try clip(["start": .text("1:00"), "end": .text("0:30")]).end == nil)
        #expect(try clip(["start": .text("0);alert(1"), "end": .number(4)]) == clip([:]))
    }

    @Test func videosGoOnWhereTheyWere() throws {
        let store = try #require(UserDefaults(suiteName: "atmos-test-\(UUID().uuidString)"))
        func clip(_ id: String, end: String = "") throws -> PlayerClip {
            let item = try #require(MediaReference(link: "https://youtu.be/\(id)"))
            return try #require(PlayerClip(Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(item.text), "start": .text("10"), "end": .text(end)]), clock: nil)))
        }
        let video = try clip("aqz-KE-bpKQ")
        #expect(PlayerMemory.position(in: video, in: store) == nil)
        PlayerMemory.keep(50, of: video, in: store, now: noon)
        #expect(PlayerMemory.position(in: video, in: store, now: noon.addingTimeInterval(4)) == 54)
        #expect(PlayerMemory.position(in: video, in: store, now: noon.addingTimeInterval(4000)) == nil)
        #expect(try PlayerMemory.position(in: clip("aqz-KE-bpKR"), in: store, now: noon) == nil)
        // Too close to the end to be seen before it starts over.
        let short = try clip("aqz-KE-bpKQ", end: "60")
        PlayerMemory.keep(50, of: short, in: store, now: noon)
        #expect(PlayerMemory.position(in: short, in: store, now: noon) == nil)
    }

    @Test func stillsOfYouTubeLooksAreNeverClear() throws {
        let still = try overPlayer(isStill: true)
        for (x, y) in [(0, 0), (240, 150), (479, 299)] { #expect(still(x, y)[3] == 255) }
    }

    @Test func pagesOnlyReachTheirOwnFolder() throws {
        defer { finish() }
        let page = folder.folder.appending(path: "page"), secret = folder.folder.appending(path: "secret.txt")
        try FileManager.default.createDirectory(at: page, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: page.appending(path: "index.html")); try Data("no".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: page.appending(path: "link.txt"), withDestinationURL: secret)
        let files = PageFiles(folder: page)
        #expect(files.file(for: files.address(of: "index.html")) != nil)
        for path in ["../secret.txt", "%2e%2e/secret.txt", "link.txt", "a/../../secret.txt"] { #expect(files.file(for: URL(string: "atmos-page://page/\(path)")!) == nil, "\(path)") }
    }
}

@Suite struct WaterTests {
    private func pane(_ amount: Float = 0.5, size: Float = 0.5, seed: UInt64 = 7) -> WaterSimulation { WaterSimulation(aspect: 1.6, rain: .init(amount: amount, size: size), seed: seed) }

    @Test func sameRainFallsTheSameWay() {
        var a = pane(), b = pane(), c = pane(seed: 8)
        a.advance(8); b.advance(8); c.advance(8)
        #expect(a.drops.map(\.position) == b.drops.map(\.position))
        #expect(a.drops.map(\.position) != c.drops.map(\.position))
    }

    @Test(arguments: [Float(0), 0.5, 1]) func staysHealthyForLong(amount: Float) {
        // Five minutes, in frames of uneven length.
        var pane = pane(amount, size: 1), runs = 0
        for step in 0..<3_000 {
            pane.advance(step % 3 == 0 ? 0.05 : 0.125, stepsPerSecond: 30)
            if pane.drops.contains(where: { $0.velocity.y < -0.02 }) { runs += 1 }
        }
        #expect(pane.drops.count > 100 && pane.drops.count <= WaterSimulation.most)
        #expect(runs > 30)
        for drop in pane.drops {
            #expect(drop.position.x.isFinite && drop.position.y.isFinite && drop.velocity.x.isFinite && drop.velocity.y.isFinite)
            #expect(drop.radius > 0 && drop.radius <= 0.030 && drop.position.y > -0.06 && drop.position.y < 1.1)
        }
    }

    @Test func onlyHeavyDropsRunAndTheyRunDown() {
        var pane = pane()
        var lightest: Float = 1, isDownward = true
        for _ in 0..<1200 {
            pane.advance(1 / 40)
            for drop in pane.drops where simd_length(drop.velocity) > 0.05 { lightest = min(lightest, drop.radius); if drop.velocity.y > 0 { isDownward = false } }
        }
        #expect(lightest > 0.003 && lightest < 0.02)
        #expect(isDownward)
    }

    @Test func runningDropsKeepChangingShape() {
        var pane = pane(), lengths: [Float: [Float]] = [:], widths: [Float: [Float]] = [:]
        for _ in 0..<1200 {
            pane.advance(1 / 60)
            for drop in pane.drops where drop.velocity.y < -0.05 {
                lengths[drop.seed, default: []].append(drop.length)
                widths[drop.seed, default: []].append(drop.frontRadius * (1 + drop.wobble) / drop.radius)
                #expect(drop.length < 3.7 && drop.tailRadius > 0 && drop.tailRadius <= drop.frontRadius)
            }
        }
        // Each drop that ran for at least half a second.
        let long = lengths.filter { $0.value.count > 30 }
        #expect(long.count > 5)
        for (seed, values) in long {
            #expect(values.max()! - values.min()! > 0.25, "length of \(seed)")
            #expect(widths[seed]!.max()! - widths[seed]!.min()! > 0.05, "width of \(seed)")
        }
    }

    @Test func moreAndLargerRainShows() {
        func volume(_ amount: Float, _ size: Float) -> Float { var pane = pane(amount, size: size); pane.advance(30, stepsPerSecond: 40); return pane.drops.reduce(0) { $0 + $1.volume } }
        #expect(volume(1, 0.5) > volume(0.2, 0.5) * 2)
        #expect(volume(0.5, 1) > volume(0.5, 0) * 1.5)
    }
}
