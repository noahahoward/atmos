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

    @Test func namesNeverReachTheLockScreenOrSnapshots() async throws {
        // Two surfaces that differ only in the event's name. Both share the desktop's look with the lock screen.
        func calendar(_ title: String, isUnlocked: Bool = true) throws -> WallpaperSurface {
            let surface = try surface()
            surface.setDateSource { noon }
            surface.setReadings { _ in
                SystemReadings(calendar: .events([CalendarEvent(title: title, start: noon.addingTimeInterval(600), end: noon.addingTimeInterval(1800))]))
            }
            let widget = WidgetSettings(layer: LayerSettings(sceneID: "calendar", values: ["scale": .number(2)]), x: 0.5, y: 0.5)
            surface.setLook(Look(Composition(backdrop: Self.still, clock: nil, widgets: [widget])))
            if isUnlocked { surface.setPlayback { $0.mayShowPrivateDetails = true } }
            return surface
        }
        func bytes(_ frame: CVPixelBuffer?) throws -> Data {
            let frame = try #require(frame)
            CVPixelBufferLockBaseAddress(frame, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            return Data(bytes: CVPixelBufferGetBaseAddress(frame)!, count: CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame))
        }
        let first = try calendar("Oncology"), second = try calendar("Lunch")
        try await Task.sleep(for: .milliseconds(300))
        #expect(try bytes(first.currentFrame()) != bytes(second.currentFrame()))
        #expect(try bytes(first.snapshot()) == bytes(second.snapshot()))
        // The desktop goes on showing names after a snapshot.
        try await Task.sleep(for: .milliseconds(100))
        #expect(try bytes(first.currentFrame()) != bytes(second.currentFrame()))
        for surface in [first, second] { surface.setPlayback { $0.mode = .locked } }
        // At once, while the last unlocked frame may still be the newest one.
        #expect(try bytes(first.snapshot()) == bytes(second.snapshot()))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try bytes(first.currentFrame()) == bytes(second.currentFrame()))
        // Covered by windows, the desktop barely draws, yet locking must still hide names at once.
        for surface in [first, second] { surface.setPlayback { $0.mode = .desktop; $0.isCovered = true } }
        try await Task.sleep(for: .milliseconds(100))
        for surface in [first, second] { surface.setPlayback { $0.isActive = false; $0.mode = .locked } }
        #expect(try bytes(first.currentFrame()) == bytes(second.currentFrame()))
        first.stop(); second.stop()

        // New surfaces, and modes this version does not know, hide names.
        let third = try calendar("Oncology", isUnlocked: false), fourth = try calendar("Lunch", isUnlocked: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try bytes(third.currentFrame()) == bytes(fourth.currentFrame()))
        for surface in [third, fourth] { surface.setPlayback { $0.mayShowPrivateDetails = true; $0.mode = .unknown } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try bytes(third.currentFrame()) == bytes(fourth.currentFrame()))
        third.stop(); fourth.stop()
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
        running.prepareFaces(for: next, width: 480, height: 300)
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

@Suite struct WidgetTests {
    static let ids = SceneCatalog.widgets.map(\.id)
    private static let reading = SystemReadings(battery: .init(percent: 64, minutesLeft: 190), weather: [
        Place("Paris|48.85|2.35")!: sample(12), Place("Oslo|59.91|10.75")!: sample(-3),
    ], calendar: .events([
        CalendarEvent(title: "Dentist", start: noon.addingTimeInterval(-600), end: noon.addingTimeInterval(1800), color: RGB(1, 0, 0)),
        CalendarEvent(title: "Dinner", start: noon.addingTimeInterval(9 * 3600), end: noon.addingTimeInterval(10 * 3600)),
        CalendarEvent(title: "Trip", start: Calendar.current.startOfDay(for: noon).addingTimeInterval(86_400), end: noon.addingTimeInterval(86_400), isAllDay: true),
    ]))
    private static func sample(_ temperature: Double) -> Weather {
        let start = Calendar.current.startOfDay(for: noon), skies: [Weather.Sky] = [.rain, .clear, .snow, .thunder, .fog, .partlyCloudy, .cloudy]
        return Weather(temperature: temperature, sky: .partlyCloudy, isDay: true, days: skies.enumerated().map {
            .init(start: start.addingTimeInterval(Double($0) * 86_400), sky: $1, high: temperature + Double($0), low: temperature - 5)
        }, secondsFromGMT: TimeZone.current.secondsFromGMT(for: noon))
    }
    /// Weather widgets show nothing to compare until a city is chosen.
    private func base(_ id: String) -> [String: OptionValue] { ["weather", "forecast"].contains(id) ? ["place": .text("Paris|48.85|2.35")] : [:] }
    private func renderer(_ widgets: [WidgetSettings], readings: SystemReadings = reading) throws -> FrameRenderer {
        let still = LayerSettings(sceneID: "ridgeline", values: ["time": .text("day")])
        let renderer = try FrameRenderer(composition: Composition(backdrop: still, clock: nil, widgets: widgets))
        renderer.readings = { _ in readings }
        renderer.isLocked = false
        return renderer
    }
    private func draw(_ renderer: FrameRenderer, date: Date = noon) throws -> Data {
        let buffer = try FrameRenderer.makeBuffer(from: FrameRenderer.makePool(width: 960, height: 600))
        try renderer.render(into: buffer, date: date, motion: 0)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: CVPixelBufferGetBytesPerRow(buffer) * 600)
    }
    private func widget(_ id: String, _ values: [String: OptionValue] = [:], x: Double = 0.5, y: Double = 0.5) -> WidgetSettings {
        WidgetSettings(layer: LayerSettings(sceneID: id, values: values), x: x, y: y)
    }

    @Test func identifiersAreUnique() { #expect(Set(Self.ids).count == Self.ids.count) }

    @Test(arguments: ids) func everyOptionChangesTheWidget(id: String) throws {
        for option in try #require(SceneCatalog.widget(id)).descriptor.options {
            var base = base(id)
            if let condition = option.shownWhen { base[condition.option] = condition.value }
            let candidates: [OptionValue] = switch option.kind {
            case .toggle: [.bool(true), .bool(false)]
            case .range(let range): [.number(range.lowerBound), .number(range.upperBound)]
            case .choice(let choices): choices.map { .text($0.id) }
            case .place: [.text("Oslo|59.91|10.75")]
            default: [.text("#5BB8FF")]
            }
            func look(_ values: [String: OptionValue]) throws -> Data {
                let renderer = try renderer([widget(id, values)])
                renderer.isLocked = option.id == "lockNames"
                return try draw(renderer, date: noon.addingTimeInterval(8 * 3600))
            }
            let before = try look(base)
            #expect(try candidates.contains { try look(base.merging([option.id: $0]) { $1 }) != before }, "\(option.id) has no effect on \(id)")
        }
    }

    @Test(arguments: ids) func contentCoversEverythingThatIsDrawn(id: String) throws {
        let settings = [widget(id, base(id))], running = try renderer(settings)
        for step in [0, 61, 10_800, 39_600, 93_600, 3_456_000] as [TimeInterval] {
            let date = noon.addingTimeInterval(step)
            #expect(try draw(running, date: date) == draw(renderer(settings), date: date), "\(id) is stale after \(step) s")
        }
    }

    @Test func batteryFollowsItsReading() throws {
        let states: [SystemReadings.Battery?] = [.init(percent: 64), .init(percent: 15), .init(percent: 15, isPluggedIn: true), .init(percent: 64, isCharging: true, isPluggedIn: true), nil]
        let looks = try states.map { try draw(renderer([widget("battery")], readings: SystemReadings(battery: $0))) }
        #expect(Set(looks).count == states.count)
        #expect(Widgets.batteryStatus(.init(percent: 40, minutesLeft: 125)) == "2 h 5 min left")
        #expect(Widgets.batteryStatus(.init(percent: 40, isCharging: true, isPluggedIn: true, minutesLeft: 45)) == "Full in 45 min")
        #expect(Widgets.batteryStatus(.init(percent: 100, isPluggedIn: true)) == "Charged")
    }

    @Test func lockedCalendarDependsOnlyOnTimes() throws {
        // Two calendars that differ in every private detail must look identical while locked.
        func events(_ title: String, _ color: RGB) -> SystemReadings {
            SystemReadings(calendar: .events([CalendarEvent(title: title, start: noon.addingTimeInterval(600), end: noon.addingTimeInterval(1800), color: color)]))
        }
        func look(_ readings: SystemReadings, locked: Bool, _ values: [String: OptionValue] = [:]) throws -> Data {
            let renderer = try renderer([widget("calendar", values)], readings: readings)
            renderer.isLocked = locked
            return try draw(renderer)
        }
        let first = events("Oncology", RGB(1, 0, 0)), second = events("Lunch", RGB(0, 0, 1)), shown: [String: OptionValue] = ["lockNames": .bool(true)]
        #expect(try look(first, locked: true) == look(second, locked: true))
        #expect(try look(first, locked: false) != look(second, locked: false))
        #expect(try look(first, locked: true, shown) != look(second, locked: true, shown))
        // Drawn unlocked first, then locked: nothing private may linger in a cached layer.
        let running = try renderer([widget("calendar")], readings: first)
        _ = try draw(running)
        running.prepareFaces(for: noon.addingTimeInterval(1), width: 960, height: 600)
        running.isLocked = true
        #expect(try draw(running) == look(second, locked: true))
    }

    @Test func savedImagesNeverReadTheCalendar() throws {
        // Even with names allowed on the lock screen, a still shows an empty calendar.
        let look = Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: ["time": .text("day")]), clock: nil, widgets: [widget("calendar", ["lockNames": .bool(true)])])
        let still = try FrameRenderer.image(of: look, width: 960, height: 600, date: noon).dataProvider!.data! as Data
        #expect(try still == draw(renderer(look.widgets, readings: SystemReadings(calendar: .events([])))))
    }

    @Test func calendarExplainsWhatIsMissing() throws {
        let states: [CalendarReading?] = [nil, .notAsked, .denied, .events([])]
        #expect(Set(try states.map { try draw(renderer([widget("calendar")], readings: SystemReadings(calendar: $0))) }).count == 4)
    }

    @Test func weatherWaitsForACityAndData() throws {
        let unset = try draw(renderer([widget("weather")])), known = try draw(renderer([widget("weather", base("weather"))]))
        let offline = try draw(renderer([widget("weather", base("weather"))], readings: SystemReadings()))
        #expect(Set([unset, known, offline]).count == 3)
    }

    @Test func everySkyHasASymbol() {
        for sky in [Weather.Sky.clear, .partlyCloudy, .cloudy, .fog, .drizzle, .rain, .sleet, .snow, .thunder] {
            for isDay in [true, false] {
                let name = WeatherWidgets.symbol(sky, isDay: isDay, ink: RGB(1, 1, 1)).name
                #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
            }
        }
        #expect(WeatherWidgets.degrees(-0.4, "c") == "0°")
        #expect(WeatherWidgets.degrees(100, "f") == "212°")
    }

    @Test func removedAndUnknownWidgetsDisappear() throws {
        let empty = try draw(renderer([])), running = try renderer([widget("sun"), widget("month", x: 0)])
        #expect(try draw(running) != empty)
        running.composition.widgets = [widget("from-the-future")]
        #expect(try draw(running) == empty)
    }

    @Test(arguments: ids) func everyPlaceKeepsTheWidgetOnScreen(id: String) throws {
        for size in [CGSize(width: 1000, height: 600), CGSize(width: 300, height: 900), CGSize(width: 60, height: 40)] {
            for (x, y) in [(0.0, 0.0), (1, 1), (0.3, 0.8)] {
                let widget = widget(id, ["scale": .number(2)], x: x, y: y), layout = WidgetLayout(.standard, in: size, trailingInset: 20)
                let frame = try #require(layout.frame(of: widget))
                #expect(CGRect(x: 0, y: 0, width: size.width - 20, height: size.height).insetBy(dx: -0.01, dy: -0.01).contains(frame))
                let back = layout.position(at: frame.origin, extent: frame.size)
                if size.width == 1000 { #expect(abs(back.x - x) < 0.001 && abs(back.y - y) < 0.001) }
            }
        }
    }

    private func grid(_ clock: [String: OptionValue], _ widgets: [WidgetSettings] = []) -> Composition {
        Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: ["time": .text("day")]), clock: LayerSettings(sceneID: "grid", values: clock), widgets: widgets)
    }

    @Test func widgetsFillOpenPanelsOnly() throws {
        let size = CGSize(width: 1600, height: 1000)
        var battery = widget("battery", x: 0, y: 0)
        battery.slot = 1
        let closed = WidgetLayout(grid([:]), in: size), open = WidgetLayout(grid(["dayPanel": .bool(false)]), in: size)
        #expect(closed.slots.count == 3 && closed.slots.allSatisfy { !$0.isOpen })
        #expect(closed.frame(of: battery) == closed.freeFrame(of: battery))
        #expect(open.slots.map(\.isOpen) == [false, true, false])
        let slot = open.slots[1].frame, frame = try #require(open.frame(of: battery)), margin = min(frame.width, frame.height) * Widget.margin
        let panel = frame.insetBy(dx: margin, dy: margin)
        #expect(abs(panel.minX - slot.minX) < 0.01 && abs(panel.maxY - slot.maxY) < 0.01 && abs(panel.width - slot.width) < 0.01)
        // Follows the clock, and goes back to its own place when the clock has no panels.
        #expect(WidgetLayout(grid(["dayPanel": .bool(false), "position": .text("bottom")]), in: size).slots[1].frame.minY > slot.minY)
        #expect(WidgetLayout(.standard, in: size).frame(of: battery) == open.freeFrame(of: battery))
    }

    @Test func slotsMatchThePanelsThatAreDrawn() throws {
        // Switching a panel off may only change pixels in and right around its slot.
        let size = CGSize(width: 960, height: 600), whole = try draw(FrameRenderer(composition: grid([:])))
        for (index, option) in ["moonPanel", "dayPanel", "yearPanel"].enumerated() {
            let without = try draw(FrameRenderer(composition: grid([option: .bool(false)]))), row = whole.count / 600
            let changed = whole.indices.filter { whole[$0] != without[$0] }.map { CGPoint(x: $0 % row / 4, y: $0 / row) }
            let slot = WidgetLayout(grid([:]), in: size).slots[index].frame
            let box = CGRect(x: changed.map(\.x).min()!, y: changed.map(\.y).min()!, width: 0, height: 0).union(CGRect(x: changed.map(\.x).max()!, y: changed.map(\.y).max()!, width: 0, height: 0))
            #expect(slot.insetBy(dx: -30, dy: -30).contains(box) && box.insetBy(dx: -2, dy: -2).contains(slot), "\(option)")
        }
    }

    @Test(arguments: ids) func everyWidgetDrawsInsideASlot(id: String) throws {
        var filled = widget(id, base(id)), other = widget("moon-landing")
        filled.slot = 0; other.slot = 0
        let open: [String: OptionValue] = ["moonPanel": .bool(false)]
        func look(_ widgets: [WidgetSettings]) throws -> Data {
            let renderer = try FrameRenderer(composition: grid(open, widgets))
            renderer.readings = { _ in Self.reading }
            return try draw(renderer)
        }
        #expect(try look([filled]) != look([]))
        #expect(try look([other]) == look([]))
    }

    @Test func draggingSnapsToNeighbors() {
        let layout = WidgetLayout(.standard, in: CGSize(width: 1000, height: 1000)), other = CGRect(x: 200, y: 300, width: 150, height: 150), extent = CGSize(width: 150, height: 150)
        #expect(layout.snapped(CGPoint(x: 205, y: 468), extent: extent, to: [other]) == CGPoint(x: 200, y: 462))
        #expect(layout.snapped(CGPoint(x: 370, y: 306), extent: extent, to: [other]) == CGPoint(x: 362, y: 300))
        #expect(layout.snapped(CGPoint(x: 700, y: 700), extent: extent, to: [other]) == CGPoint(x: 700, y: 700))
        #expect(layout.snapped(CGPoint(x: 430, y: 700), extent: extent, to: []).x == 425)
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

    @Test func youTubeIconStaysOnTopAndUnchanged() throws {
        let red = CGContext(data: nil, width: 264, height: 184, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        red.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); red.fill(CGRect(x: 0, y: 0, width: 264, height: 184))
        // A source that never loads: the marks must not depend on the video.
        func corner(_ link: String) throws -> [Int] {
            let item = try #require(MediaReference(link: link))
            let look = Composition(backdrop: LayerSettings(sceneID: "own", values: ["source": .text(item.text)]), clock: nil, effects: ["raindrops", "vignette", "grain", "fog"].map { LayerSettings(sceneID: $0) })
            #expect(YouTubeMark.isNeeded(look) == (YouTubeVideo(link) != nil))
            let renderer = try FrameRenderer(composition: look, backdrops: BackdropPool()), pixels = try FrameRenderer.makeBuffer(from: FrameRenderer.makePool(width: 480, height: 300))
            renderer.markImage = red.makeImage(); renderer.scale = 1; renderer.isIdle = true
            try renderer.render(into: pixels, date: noon, motion: 0)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let bytes = UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(pixels)!, count: CVPixelBufferGetBytesPerRow(pixels) * 300), row = CVPixelBufferGetBytesPerRow(pixels)
            return (0..<3).map { Int(bytes[(300 - 26 - 14) * row + (480 - 26 - 20) * 4 + $0]) }
        }
        #expect(try corner("https://youtu.be/aqz-KE-bpKQ") == [0, 0, 255])
        #expect(try corner("https://example.invalid/") != [0, 0, 255])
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
