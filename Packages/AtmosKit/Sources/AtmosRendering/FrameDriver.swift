import CoreVideo
import Foundation
import os

/// Calls back on a queue at a steady rate.
///
/// Animation follows the display's own refresh, since a plain timer drifts against it and looks uneven. Slow rates use a
/// timer, which also takes over if the display's signal ever stops: a stalled signal would freeze the lock screen.
final class FrameDriver {
    private let queue: DispatchQueue
    private let displayID: CGDirectDisplayID?
    private let tick: @Sendable () -> Void
    private var link: CVDisplayLink?
    private var timer: (any DispatchSourceTimer)?
    private(set) var rate = 0
    /// Whether frames follow the display. For diagnostics.
    var isSynced: Bool { link != nil }
    private var lastTick = DispatchTime.now().uptimeNanoseconds

    /// Use every method on `queue`. nil follows the main display.
    init(queue: DispatchQueue, displayID: CGDirectDisplayID?, tick: @escaping @Sendable () -> Void) {
        self.queue = queue; self.displayID = displayID; self.tick = tick
    }
    deinit { stop() }

    func stop() {
        if let link { CVDisplayLinkStop(link) }
        timer?.cancel()
        link = nil; timer = nil; rate = 0
    }

    func run(at newRate: Int, displayRate: Int) {
        guard newRate != rate else { return }
        stop()
        rate = newRate
        guard rate > 0 else { return }
        lastTick = DispatchTime.now().uptimeNanoseconds
        if rate >= 24, startLink(displayRate: displayRate) { watchLink() } else { startTimer() }
    }

    private func startTimer() {
        let source = DispatchSource.makeTimerSource(flags: rate >= 24 ? .strict : [], queue: queue)
        source.schedule(deadline: .now(), repeating: 1 / Double(rate), leeway: rate >= 24 ? .nanoseconds(0) : .milliseconds(3))
        source.setEventHandler(handler: tick)
        timer = source
        source.resume()
    }

    private func startLink(displayRate: Int) -> Bool {
        var created: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(displayID ?? CGMainDisplayID(), &created) == kCVReturnSuccess, let created else { return false }
        // Below the display's rate, draw on the refresh nearest to each frame's turn.
        let spacing = rate >= displayRate ? 0 : UInt64(1e9 / Double(rate) - 0.5e9 / Double(displayRate))
        // Skips a refresh while the last frame is still being drawn, so work never piles up.
        let isBusy = OSAllocatedUnfairLock(initialState: false)
        CVDisplayLinkSetOutputHandler(created) { [weak self, queue] _, _, _, _, _ in
            guard isBusy.withLock({ busy in defer { busy = true }; return !busy }) else { return kCVReturnSuccess }
            queue.async {
                defer { isBusy.withLock { $0 = false } }
                guard let self, self.link === created else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                guard now - self.lastTick >= spacing else { return }
                self.lastTick = now
                self.tick()
            }
            return kCVReturnSuccess
        }
        guard CVDisplayLinkStart(created) == kCVReturnSuccess else { return false }
        link = created
        return true
    }

    private func watchLink() {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            guard let self, DispatchTime.now().uptimeNanoseconds - self.lastTick > 900_000_000 else { return }
            if let link = self.link { CVDisplayLinkStop(link) }
            self.link = nil
            self.timer?.cancel()
            self.startTimer()
        }
        timer = source
        source.resume()
    }
}
