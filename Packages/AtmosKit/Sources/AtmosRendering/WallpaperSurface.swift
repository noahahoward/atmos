import AtmosCore
@preconcurrency import AVFoundation
import CoreGraphics
import os
import QuartzCore

/// A live composition in a layer. Works in a window and in another process's remote context.
///
/// All mutable state is confined to `queue`; the root layer is only laid out there too.
public final class WallpaperSurface: @unchecked Sendable {
    public let root = CALayer()
    private let video = AVSampleBufferDisplayLayer()
    private let queue = DispatchQueue(label: "io.github.noahahoward.atmos.surface", qos: .userInteractive)
    private let log = Logger(subsystem: "io.github.noahahoward.atmos", category: "surface")
    private let renderer: FrameRenderer
    private let displayID: CGDirectDisplayID?
    private var pool: CVPixelBufferPool
    private var pixelSize: (width: Int, height: Int)
    private var state: PlaybackState
    private var timer: (any DispatchSourceTimer)?
    private var timerRate = 0
    private var lastTick: UInt64?
    private var motion = 0.0
    private var clockOpacity: Float = 1
    private var lastPixels: CVPixelBuffer?
    private var frames = 0
    private var lastError: String?
    private var dateSource: @Sendable () -> Date = { Date() }

    /// - Parameter displayID: when set, drawing stops while that display sleeps.
    public init(composition: Composition, size: CGSize, scale: CGFloat, displayID: CGDirectDisplayID? = nil, state: PlaybackState = .init()) throws {
        renderer = try FrameRenderer(composition: composition)
        self.displayID = displayID
        self.state = state
        pixelSize = Self.pixels(size, scale)
        pool = try FrameRenderer.makePool(width: pixelSize.width, height: pixelSize.height)
        video.videoGravity = .resizeAspectFill
        root.addSublayer(video)
        layOut(size, scale)
        // Draw before anyone can show the layer, so it never appears empty.
        try queue.sync { try draw(elapsed: 0) }
        queue.async { self.updateTimer() }
    }

    deinit { timer?.cancel() }

    public func setComposition(_ composition: Composition) {
        queue.async { [self] in
            guard composition != renderer.composition else { return }
            renderer.composition = composition
            clockOpacity = clockTarget
            redrawIfStopped()
        }
    }

    public func setPlayback(_ change: @escaping @Sendable (inout PlaybackState) -> Void) {
        queue.async { [self] in change(&state); updateTimer() }
    }

    /// Overrides the clock, for previewing other times of day.
    public func setDateSource(_ source: @escaping @Sendable () -> Date) {
        queue.async { [self] in dateSource = source; redrawIfStopped() }
    }

    /// Keeps the clock clear of controls floating over the right edge of a preview.
    public func setClockTrailingInset(_ pixels: Float) {
        queue.async { [self] in
            guard pixels != renderer.clockTrailingInset else { return }
            renderer.clockTrailingInset = pixels
            redrawIfStopped()
        }
    }

    public func resize(to size: CGSize, scale: CGFloat) {
        queue.async { [self] in
            layOut(size, scale)
            let pixels = Self.pixels(size, scale)
            guard pixels != pixelSize else { return }
            do {
                pool = try FrameRenderer.makePool(width: pixels.width, height: pixels.height)
                pixelSize = pixels
                try draw(elapsed: 0)
            } catch { report(error) }
        }
    }

    public func stop() { queue.sync { timer?.cancel(); timer = nil; timerRate = 0 } }

    public struct Status: Sendable { public let frames: Int, frameRate: Int, clockRedraws: Int, state: PlaybackState }
    public var status: Status { queue.sync { Status(frames: frames, frameRate: timerRate, clockRedraws: renderer.clockRedrawCount, state: state) } }

    /// The most recent frame. The pool never reuses it while the caller holds it.
    public func currentFrame() -> CVPixelBuffer? { queue.sync { lastPixels } }

    // MARK: - On `queue`

    private static func pixels(_ size: CGSize, _ scale: CGFloat) -> (width: Int, height: Int) {
        (max(Int((size.width * scale).rounded()), 1), max(Int((size.height * scale).rounded()), 1))
    }

    private func layOut(_ size: CGSize, _ scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.bounds = CGRect(origin: .zero, size: size)
        root.position = CGPoint(x: size.width / 2, y: size.height / 2)
        root.contentsScale = scale
        video.frame = root.bounds
        CATransaction.commit()
        CATransaction.flush()
    }

    private var clockTarget: Float {
        guard state.mode == .locked, let clock = renderer.composition.clock else { return 1 }
        return SceneCatalog.clock(clock.sceneID).resolve(clock.values).bool("lock") ? 1 : 0
    }

    private func updateTimer() {
        // While the display sleeps, a slow poll notices it waking even if no notification arrives.
        let rate = state.isDisplayAsleep ? 1 : state.frameRate
        guard rate != timerRate || (rate > 0 && timer == nil) else { return }
        timer?.cancel()
        timer = nil
        timerRate = rate
        lastTick = nil
        guard rate > 0 else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 1 / Double(rate), leeway: .milliseconds(3))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    private func tick() {
        if let displayID {
            let asleep = CGDisplayIsAsleep(displayID) != 0
            if asleep != state.isDisplayAsleep {
                state.isDisplayAsleep = asleep
                updateTimer()
            }
            if asleep { return }
        }
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = lastTick.map { min(Double(now - $0) / 1e9, 0.25) } ?? 0
        lastTick = now
        do { try draw(elapsed: elapsed) } catch { report(error) }
    }

    private func redrawIfStopped() {
        guard timer == nil || state.isDisplayAsleep else { return }
        do { try draw(elapsed: 0) } catch { report(error) }
    }

    private func draw(elapsed: Double) throws {
        motion += elapsed
        clockOpacity += (clockTarget - clockOpacity) * Float(1 - exp(-elapsed * 6))
        let pixels = try FrameRenderer.makeBuffer(from: pool)
        try renderer.render(into: pixels, date: dateSource(), motion: motion, clockOpacity: clockOpacity)
        let sample = try Self.sample(pixels)
        let output = video.sampleBufferRenderer
        if output.status == .failed || output.requiresFlushToResumeDecoding { output.flush() }
        output.enqueue(sample)
        CATransaction.flush()
        lastPixels = pixels
        frames += 1
        lastError = nil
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
