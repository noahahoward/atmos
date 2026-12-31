import AtmosCore
@preconcurrency import AVFoundation
import CoreGraphics
import os
import QuartzCore

/// A live look in a layer. Works in a window and in another process's remote context.
///
/// All mutable state is confined to `queue`; the root layer is only laid out there too.
public final class WallpaperSurface: @unchecked Sendable {
    public let root = CALayer()
    private let video = AVSampleBufferDisplayLayer()
    private let queue = DispatchQueue(label: "io.github.noahahoward.atmos.surface", qos: .userInteractive)
    private let log = Logger(subsystem: "io.github.noahahoward.atmos", category: "surface")
    /// The desktop's look, and the lock screen's when it differs.
    private let desktop: FrameRenderer
    private var lock: FrameRenderer?
    private let backdrops = BackdropPool()
    /// 0 shows the desktop's look, 1 the lock screen's.
    private var lockAmount: Float = 0
    private static let fadeSeconds = 0.35
    private let displayID: CGDirectDisplayID?
    private var pool: CVPixelBufferPool
    private var size: CGSize, scale: CGFloat, resolution = 1.0
    private var pixelSize: (width: Int, height: Int)
    private var state: PlaybackState
    private var driver: FrameDriver?
    private var lastTick: UInt64?
    private var motion = 0.0
    private var trailingInset: CGFloat = 0
    private var preparedSecond = 0.0
    private var menuBarText = MenuBarText.automatic, menuBarStrip = MenuBarStrip.none
    private var lastPixels: CVPixelBuffer?
    /// YouTube's player for each video that a look shows, beneath the picture.
    private var players: [LivePlayer] = []
    private var frames = 0
    /// Frames are numbered so that one finishing late never replaces a newer one.
    private var started = 0, shown = 0
    /// Drawing the next frame while the GPU finishes the last keeps the pace when other apps use the GPU too.
    private var inFlight = 0
    private static let mostInFlight = 2
    private var lastShown: UInt64?
    private var pace = Pace()
    private var lastError: String?
    private var dateSource: @Sendable () -> Date = { Date() }
    private var pointerSource: (@Sendable () -> SIMD2<Float>)?
    private var pointer = SIMD2<Float>()
    private var isCalm = false, movesFaces = true

    /// - Parameter displayID: when set, drawing follows that display, and stops while it sleeps.
    public init(look: Look, quality: Quality = Quality(), size: CGSize, scale: CGFloat, displayID: CGDirectDisplayID? = nil, state: PlaybackState = .init()) throws {
        desktop = try FrameRenderer(composition: look.desktop, backdrops: backdrops)
        lock = try look.lock.map { [backdrops] in try FrameRenderer(composition: $0, backdrops: backdrops) }
        self.displayID = displayID
        self.state = state
        self.size = size
        self.scale = scale
        resolution = Self.usable(quality.resolution)
        pixelSize = Self.pixels(size, scale * resolution)
        pool = try FrameRenderer.makePool(width: pixelSize.width, height: pixelSize.height)
        lockAmount = state.showsLockLook ? 1 : 0
        self.state.frameRateLimit = quality.frameRate.map { max($0, 1) }
        self.state.displayRate = Self.refreshRate(displayID)
        video.videoGravity = .resizeAspectFill
        root.addSublayer(video)
        layOut()
        driver = FrameDriver(queue: queue, displayID: displayID) { [weak self] in self?.tick() }
        // Draw before anyone can show the layer, so it never appears empty.
        try queue.sync { try draw(elapsed: 0) }
        queue.async { self.updateDriver() }
    }

    deinit { players.forEach { $0.close() } }

    public func setLook(_ look: Look) {
        queue.async { [self] in
            guard look != Look(desktop.composition, lock: lock?.composition) else { return }
            desktop.composition = look.desktop
            if let composition = look.lock {
                if let lock { lock.composition = composition } else {
                    do { lock = try FrameRenderer(composition: composition, backdrops: backdrops) } catch { report(error) }
                }
            } else { lock = nil }
            backdrops.keepOnly([look.desktop, look.lock].compactMap { $0 })
            applyInset()
            preparedSecond = 0
            updateDriver()
            redrawIfStopped()
        }
    }

    public func setQuality(_ quality: Quality) {
        queue.async { [self] in
            state.frameRateLimit = quality.frameRate.map { max($0, 1) }
            resolution = Self.usable(quality.resolution)
            resizePixels()
            updateDriver()
        }
    }

    public func setMenuBarText(_ text: MenuBarText) {
        queue.async { [self] in
            guard text != menuBarText else { return }
            menuBarText = text
            redrawIfStopped()
        }
    }

    /// How to treat the strip behind the menu bar, given its height in points.
    public enum MenuBarStrip: Hashable, Sendable {
        /// Left as it is.
        case none
        /// A shade of the scene's own color, for a strip people can see.
        case tinted(CGFloat)
        /// Solid black or white, for a strip that another app covers. It still shows for a moment while the wallpaper slides
        /// between desktops, over a cover that is most likely plain too.
        case plain(CGFloat)
    }

    public func setMenuBarStrip(_ strip: MenuBarStrip) {
        queue.async { [self] in
            guard strip != menuBarStrip else { return }
            menuBarStrip = strip
            // At once even when hardly drawing, since macOS takes a moment to follow.
            if isBarelyDrawing { do { try draw(elapsed: 0) } catch { report(error) } }
        }
    }

    private var menuBarShade: FrameRenderer.MenuBarShade? {
        guard menuBarText != .automatic, !state.isPreview else { return nil }
        let (height, plain): (CGFloat, Float)
        switch menuBarStrip {
        case .none: return nil
        case .tinted(let points): (height, plain) = (points, 0)
        case .plain(let points): (height, plain) = (points, 1)
        }
        return .init(light: menuBarText == .black ? 1 : 0, amount: 1, height: Float((height * scale * resolution).rounded()), plain: plain)
    }

    public func setPlayback(_ change: @escaping @Sendable (inout PlaybackState) -> Void) {
        queue.async { [self] in
            let before = state
            change(&state)
            updateDriver()
            guard state.showsLockLook != before.showsLockLook, isBarelyDrawing else { return }
            // Too slow to fade, so switch at once. Otherwise the wrong look would linger.
            lockAmount = state.showsLockLook ? 1 : 0
            do { try draw(elapsed: 0) } catch { report(error) }
        }
    }

    /// Overrides the clock, for previewing other times of day.
    public func setDateSource(_ source: @escaping @Sendable () -> Date) {
        queue.async { [self] in dateSource = source; redrawIfStopped() }
    }

    /// Where the pointer is, see `FrameRenderer.pointer`. Asked only while a look follows it.
    public func setPointerSource(movesFaces: Bool = true, _ source: @escaping @Sendable () -> SIMD2<Float>) {
        queue.async { [self] in pointerSource = source; self.movesFaces = movesFaces }
    }

    /// For people who asked macOS for less motion: no parallax, and gentler lightning.
    public func setCalm(_ isCalm: Bool) { queue.async { [self] in self.isCalm = isCalm; redrawIfStopped() } }

    /// Keeps the clock clear of controls floating over the right edge of a preview.
    public func setClockTrailingInset(_ points: CGFloat) {
        queue.async { [self] in
            guard points != trailingInset else { return }
            trailingInset = points
            applyInset()
            redrawIfStopped()
        }
    }

    public func resize(to size: CGSize, scale: CGFloat) {
        queue.async { [self] in
            self.size = size
            self.scale = scale
            layOut()
            state.displayRate = Self.refreshRate(displayID)
            resizePixels()
            updateDriver()
        }
    }

    public func stop() { queue.sync { driver?.stop() } }

    /// How evenly frames were drawn over a stretch of time.
    public struct Pace: Sendable {
        public internal(set) var frames = 0, seconds = 0.0
        /// Longest wait between two frames, and longest time spent drawing one.
        public internal(set) var longestGap = 0.0, slowestDraw = 0.0
        public var summary: String {
            String(format: "%.1f fps, longest gap %.1f ms, slowest draw %.1f ms", seconds > 0 ? Double(frames) / seconds : 0, longestGap * 1000, slowestDraw * 1000)
        }
    }
    /// The pace since the last call.
    public func takePace() -> Pace { queue.sync { defer { pace = Pace() }; return pace } }

    public struct Status: Sendable { public let frames: Int, frameRate: Int, isSynced: Bool, width: Int, height: Int, clockRedraws: Int, state: PlaybackState }
    public var status: Status {
        queue.sync {
            Status(frames: frames, frameRate: driver?.rate ?? 0, isSynced: driver?.isSynced ?? false, width: pixelSize.width, height: pixelSize.height,
                   clockRedraws: desktop.clockRedrawCount + (lock?.clockRedrawCount ?? 0), state: state)
        }
    }

    /// The most recent frame. The pool never reuses it while the caller holds it.
    public func currentFrame() -> CVPixelBuffer? { queue.sync { lastPixels } }

    /// A picture macOS may keep and show in place of the wallpaper. Never clear, even over YouTube's player.
    public func snapshot() -> CVPixelBuffer? {
        queue.sync {
            let main = lockAmount > 0 ? lock ?? desktop : desktop
            guard main.showsPlayer else { return lastPixels }
            main.isStill = true
            defer { main.isStill = false }
            do {
                let pixels = try FrameRenderer.makeBuffer(from: pool)
                try main.render(into: pixels, date: dateSource(), motion: motion)
                return pixels
            } catch { report(error); return nil }
        }
    }

    // MARK: - On `queue`

    private static func usable(_ resolution: Double) -> Double { resolution.isFinite ? min(max(resolution, 0.25), 1) : 1 }

    private static func pixels(_ size: CGSize, _ scale: CGFloat) -> (width: Int, height: Int) {
        (max(Int((size.width * scale).rounded()), 1), max(Int((size.height * scale).rounded()), 1))
    }

    private static func refreshRate(_ displayID: CGDirectDisplayID?) -> Int {
        let rate = CGDisplayCopyDisplayMode(displayID ?? CGMainDisplayID())?.refreshRate ?? 0
        return rate >= 24 ? Int(rate.rounded()) : 60  // Some displays report 0.
    }

    private func layOut() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.bounds = CGRect(origin: .zero, size: size)
        root.position = CGPoint(x: size.width / 2, y: size.height / 2)
        root.contentsScale = scale
        video.contentsScale = scale
        video.frame = root.bounds
        CATransaction.commit()
        CATransaction.flush()
    }

    private func applyInset() {
        for renderer in [desktop, lock] { renderer?.clockTrailingInset = Float(trailingInset * scale * resolution) }
    }

    private func resizePixels() {
        let pixels = Self.pixels(size, scale * resolution)
        applyInset()
        guard pixels != pixelSize else { return }
        do {
            pool = try FrameRenderer.makePool(width: pixels.width, height: pixels.height)
            pixelSize = pixels
            preparedSecond = 0
            try draw(elapsed: 0)
        } catch { report(error) }
    }

    private var isBarelyDrawing: Bool { state.isDisplayAsleep || state.frameRate <= 1 }

    private var current: FrameRenderer { state.showsLockLook ? lock ?? desktop : desktop }

    private func updatePlayers() {
        // Previews in System Settings are too small and short-lived for a player.
        let looks = state.isPreview ? [] : [desktop, lock].compactMap { $0.flatMap { LivePlayer.source(of: $0.composition) } }
        for player in players where !looks.contains(where: { $0.video == player.video }) { player.close() }
        players.removeAll { player in !looks.contains { $0.video == player.video } }
        for look in looks where !players.contains(where: { $0.video == look.video }) { players.append(LivePlayer(look.video, look.reference, in: root)) }
        let shown = LivePlayer.source(of: current.composition)?.video, showsAll = current.composition.backdrop.values["fit"] == .text("fit")
        for player in players {
            player.update(size: size, isShowing: player.video == shown, isPlaying: player.video == shown && !state.isDisplayAsleep && state.frameRate > 1, showsAll: showsAll)
        }
        video.isOpaque = players.isEmpty
    }

    private func updateDriver() {
        updatePlayers()
        // While the display sleeps, a slow poll notices it waking even if no notification arrives. Over YouTube's player only the
        // clock is left to draw.
        let rate = state.isDisplayAsleep ? 1 : current.showsPlayer ? min(state.frameRate, 10) : state.frameRate
        guard rate != driver?.rate else { return }
        lastTick = nil
        driver?.run(at: rate, displayRate: state.displayRate)
    }

    private func tick() {
        if let displayID {
            let asleep = CGDisplayIsAsleep(displayID) != 0
            if asleep != state.isDisplayAsleep {
                state.isDisplayAsleep = asleep
                updateDriver()
            }
            if asleep { return }
        }
        guard inFlight < Self.mostInFlight else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = lastTick.map { Double(now - $0) / 1e9 } ?? 0
        lastTick = now
        do { try draw(elapsed: elapsed, waiting: false) } catch { report(error) }
    }

    private func redrawIfStopped() {
        guard driver?.rate == 0 || state.isDisplayAsleep else { return }
        do { try draw(elapsed: 0) } catch { report(error) }
    }

    /// - Parameter waiting: whether to return only once the frame is showing.
    private func draw(elapsed: Double, waiting: Bool = true) throws {
        motion += min(elapsed, 0.25)  // After a pause, continue rather than jump.
        let step = Float(min(elapsed / Self.fadeSeconds, 1))
        lockAmount = state.showsLockLook ? min(lockAmount + step, 1) : max(lockAmount - step, 0)
        // YouTube's player is a layer of its own, which a picture cannot fade into.
        if !players.isEmpty { lockAmount = state.showsLockLook ? 1 : 0 }

        // Eases toward the pointer, so the view glides.
        if let pointerSource, desktop.followsPointer || lock?.followsPointer == true {
            pointer += (pointerSource() - pointer) * Float(1 - exp(-min(elapsed, 0.25) * 6))
        }
        for renderer in [desktop, lock] {
            renderer?.isCalm = isCalm; renderer?.movesFaces = movesFaces; renderer?.pointer = pointer
            renderer?.isIdle = state.frameRate <= 1; renderer?.scale = Float(scale * resolution)
        }
        // There is no menu bar on the lock screen, so its look needs no shade.
        let shade = menuBarShade
        desktop.menuBarShade = lock == nil ? shade.map { var fading = $0; fading.amount *= 1 - lockAmount; return fading } : shade
        let date = dateSource(), pixels = try FrameRenderer.makeBuffer(from: pool)
        let main = lockAmount > 0 ? lock ?? desktop : desktop
        var overlay: (pixels: CVPixelBuffer, opacity: Float)?
        if lock != nil, lockAmount > 0, lockAmount < 1 {
            let fading = try FrameRenderer.makeBuffer(from: pool)
            try desktop.render(into: fading, date: date, motion: motion)
            overlay = (fading, 1 - lockAmount * lockAmount * (3 - 2 * lockAmount))
        }
        started += 1
        let number = started, begun = DispatchTime.now().uptimeNanoseconds
        if waiting {
            try main.render(into: pixels, date: date, motion: motion, overlay: overlay)
            try show(pixels, number: number, begun: begun)
        } else {
            nonisolated(unsafe) let finished = pixels
            try main.render(into: pixels, date: date, motion: motion, overlay: overlay) { [weak self, queue] error in
                queue.async {
                    guard let self else { return }
                    self.inFlight -= 1
                    do {
                        if let error { throw error }
                        try self.show(finished, number: number, begun: begun)
                    } catch { self.report(error) }
                }
            }
            inFlight += 1
        }

        let second = date.timeIntervalSince1970.rounded(.down)
        if second != preparedSecond {
            preparedSecond = second
            main.prepareClock(for: Date(timeIntervalSince1970: second + 1), width: pixelSize.width, height: pixelSize.height)
        }
    }

    private func show(_ pixels: CVPixelBuffer, number: Int, begun: UInt64) throws {
        guard number > shown else { return }
        let sample = try Self.sample(pixels)
        let output = video.sampleBufferRenderer
        if output.status == .failed || output.requiresFlushToResumeDecoding { output.flush() }
        output.enqueue(sample)
        CATransaction.flush()
        shown = number
        lastPixels = pixels
        frames += 1
        lastError = nil

        let now = DispatchTime.now().uptimeNanoseconds, gap = lastShown.map { Double(now - $0) / 1e9 } ?? 0
        lastShown = now
        pace.frames += 1
        pace.seconds += gap
        pace.longestGap = max(pace.longestGap, gap)
        pace.slowestDraw = max(pace.slowestDraw, Double(now - begun) / 1e9)
    }

    private func report(_ error: any Error) {
        let message = String(describing: error)
        guard message != lastError else { return }  // Avoid one line per frame.
        lastError = message
        log.error("Drawing failed: \(message, privacy: .public)")
    }

    private static func sample(_ pixels: CVPixelBuffer) throws -> CMSampleBuffer {
        let format = try CMVideoFormatDescription(imageBuffer: pixels)
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClock.hostTimeClock.time, decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
        sample.sampleAttachments[0][.displayImmediately] = true
        return sample
    }
}
