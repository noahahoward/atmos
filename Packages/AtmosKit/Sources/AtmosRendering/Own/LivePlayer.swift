import AppKit
import AtmosCore
import os
import QuartzCore

/// What YouTube's player plays: a video, or a stretch of it over and over.
struct PlayerClip: Hashable, Sendable {
    let reference: MediaReference, video: YouTubeVideo
    /// Seconds. Without an end it plays to the end of the video.
    let start: Int, end: Int?

    /// The clip a look shows, if any.
    init?(_ composition: Composition) {
        guard composition.backdrop.sceneID == OwnScene.descriptor.id, case .text(let text) = composition.backdrop.values["source"],
              let media = MediaReference(text), media.kind == .link, let video = YouTubeVideo(media.place) else { return nil }
        func time(_ key: String) -> Int? { if case .text(let text) = composition.backdrop.values[key] { ClipTime.seconds(text) } else { nil } }
        reference = media
        self.video = video
        start = time("start") ?? video.start
        // An end before the start would leave nothing to play.
        end = time("end").flatMap { [start] in $0 > start + 1 ? $0 : nil }
    }
}

/// YouTube's own player, shown as it is: a real web view whose window the wallpaper hosts as a layer. Atmos draws only the clock and
/// YouTube's icon, on a clear layer above it.
///
/// Nobody can touch the player. Its window lies beyond every display, ignores the mouse and never takes the keyboard, the page ignores
/// clicks and keys, and if anything pauses it all the same, it goes on by itself.
///
/// One of these belongs to one surface, while the player itself is shared, so every desktop and the lock screen show the same moment.
final class LivePlayer: @unchecked Sendable {
    let clip: PlayerClip
    /// Everything below is touched only on the main thread.
    private var stage: PlayerStage?
    private let host: CALayer?
    /// Hides the player while YouTube's title and buttons show, which they do whenever it starts.
    private let cover = CALayer()
    private var size = CGSize.zero, isShowing = false, isClosed = false
    fileprivate private(set) var wantsToPlay = false, wantedSize = CGSize.zero

    init(_ clip: PlayerClip, in root: CALayer) {
        self.clip = clip
        // Private, like the rest of the wallpaper extension's drawing. Without it the wallpaper stays plain.
        host = (NSClassFromString("CALayerHost") as? CALayer.Type)?.init()
        nonisolated(unsafe) let root = root
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated {
            guard !isClosed else { return }
            guard let host else { return MediaStatus.post("This version of macOS can't show YouTube's player in the wallpaper.", about: clip.reference) }
            cover.backgroundColor = CGColor(srgbRed: 0.05, green: 0.055, blue: 0.075, alpha: 1)
            cover.contentsGravity = .resizeAspectFill
            cover.masksToBounds = true
            host.isHidden = true
            cover.isHidden = true
            Self.change { root.insertSublayer(host, at: 0); root.insertSublayer(cover, above: host) }
            stage = PlayerStage.join(self)
        } }
    }

    /// - Parameter isPlaying: whether it should run.
    func update(size: CGSize, isShowing: Bool, isPlaying: Bool, showsAll: Bool) {
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated {
            self.size = size; self.isShowing = isShowing
            wantedSize = size; wantsToPlay = isPlaying
            guard let stage else { return }
            if isShowing { stage.showAll(showsAll) }
            stage.follow()
            layOut()
        } }
    }

    @MainActor fileprivate func layOut() {
        guard let stage, let host else { return }
        Self.change {
            // The player has one size. Displays of another shape show its middle, never stretched.
            let inner = stage.size, scale = max(size.width / max(inner.width, 1), size.height / max(inner.height, 1))
            host.bounds = CGRect(origin: .zero, size: inner)
            host.position = CGPoint(x: size.width / 2, y: size.height / 2)
            host.transform = CATransform3DMakeScale(scale, scale, 1)
            host.isHidden = !isShowing
            cover.frame = CGRect(origin: .zero, size: size)
            cover.isHidden = !isShowing
        }
    }

    @MainActor fileprivate func connect(_ id: UInt32) { Self.change { host?.setValue(id, forKey: "contextId") } }

    /// - Parameter picture: what to show meanwhile, or nil for a plain dark cover.
    @MainActor fileprivate func setCovered(_ isCovered: Bool, _ picture: CGImage?) {
        if isCovered { Self.change { cover.contents = picture; cover.opacity = 1 } } else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.8)
            CATransaction.setCompletionBlock { [cover] in if cover.opacity == 0 { cover.contents = nil } }
            cover.opacity = 0
            CATransaction.commit()
            CATransaction.flush()
        }
    }

    func close() {
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated {
            isClosed = true
            Self.change { host?.removeFromSuperlayer(); cover.removeFromSuperlayer() }
            stage?.leave(self)
            stage = nil
        } }
    }

    private static func change(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
        CATransaction.flush()
    }
}

/// One running player, for every surface that shows its clip.
@MainActor private final class PlayerStage {
    private static var open: [PlayerClip: PlayerStage] = [:]
    private static let log = Logger(subsystem: "io.github.noahahoward.atmos", category: "player")
    /// How long YouTube's title and buttons stay once a video starts, and once it goes on after a rest or from the start again.
    private static let startCover = 10.0, resumeCover = 5.0
    /// Then people should see whatever YouTube is showing, such as a notice.
    private static let longestCover = 25.0

    private let clip: PlayerClip, web: WebStage
    private var players: [LivePlayer] = []
    private var context: UInt32?
    private var isPlaying = true, hasPlayed = false
    private var isCovered = true, picture: CGImage?
    /// Counts starts and rests, so that whatever an earlier one left waiting does nothing.
    private var turn = 0, isRevealing = false
    var size: CGSize { web.size }

    static func join(_ player: LivePlayer) -> PlayerStage {
        let stage = open[player.clip] ?? PlayerStage(player.clip)
        open[player.clip] = stage
        stage.players.append(player)
        if let id = stage.context { player.connect(id) }
        player.setCovered(stage.isCovered, stage.picture)
        return stage
    }

    func leave(_ player: LivePlayer) {
        players.removeAll { $0 === player }
        guard players.isEmpty else { return follow() }
        turn += 1
        Self.open[clip] = nil
        web.close()
    }

    private init(_ clip: PlayerClip) {
        self.clip = clip
        web = WebStage(clip.reference, library: OwnScene.library, clip: clip)
        web.onPlayer = { [weak self] in self?.hear($0) }
        attach(tries: 25)
    }

    /// The window's drawing can be hosted only once it has begun.
    private func attach(tries: Int) {
        if let id = web.drawingContext {
            context = id
            return players.forEach { $0.connect(id) }
        }
        guard tries > 0 else { return Self.log.error("the player's window never began drawing") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in MainActor.assumeIsolated { self?.attach(tries: tries - 1) } }
    }

    func showAll(_ showsAll: Bool) { web.showAll(showsAll) }

    func follow() {
        let largest = players.map(\.wantedSize).max { $0.width * $0.height < $1.width * $1.height } ?? .zero
        if largest.width >= 1, largest != web.size { web.resize(to: largest); players.forEach { $0.layOut() } }
        // Always let it start, so that it is ready when first seen.
        let plays = players.contains(where: \.wantsToPlay) || !hasPlayed
        guard plays != isPlaying else { return }
        isPlaying = plays
        turn += 1
        isRevealing = false
        Self.log.notice("player \(plays ? "goes on" : "rests", privacy: .public)")
        if plays { return web.play(true) }
        // A picture of where it stopped stands in until it runs again.
        let now = turn, wasCovered = isCovered
        web.shoot(width: web.size.width) { [weak self] image in
            guard let self, turn == now else { return }
            if !wasCovered { picture = image }
            setCovered(true)
            web.play(false)
        }
    }

    private func hear(_ message: String) {
        if !message.hasPrefix("at ") { Self.log.info("heard \(message, privacy: .public)") }
        switch message {
        case "loading":
            turn += 1; isRevealing = false; hasPlayed = false; picture = nil
            setCovered(true)
        case "playing": if isCovered, isPlaying, !isRevealing { reveal(after: picture == nil ? Self.startCover : Self.resumeCover) }
        case "state ready":
            let now = turn
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestCover) { [weak self] in MainActor.assumeIsolated {
                guard let self, self.turn == now, !self.hasPlayed, !self.isRevealing else { return }
                self.reveal(after: 0)
            } }
        case "turn": goBack()
        case _ where message.hasPrefix("at "): Int(message.dropFirst(3)).map { PlayerMemory.keep($0, of: clip) }
        case _ where message.hasPrefix("state"): break
        default: reveal(after: 0)  // YouTube's own message explains the error.
        }
    }

    /// Jumping brings YouTube's buttons back, so the last picture stays until they are gone.
    private func goBack() {
        guard isPlaying, !isCovered else { return web.goBackToStart() }
        turn += 1
        let now = turn
        web.shoot(width: web.size.width) { [weak self] image in
            guard let self, turn == now else { return }
            if let image {
                picture = image
                setCovered(true)
                // Lifted once YouTube says it plays again, or in any case after a while.
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in MainActor.assumeIsolated {
                    guard let self, self.turn == now, self.isCovered, !self.isRevealing else { return }
                    self.reveal(after: 0)
                } }
            }
            web.goBackToStart()
        }
    }

    private func reveal(after seconds: Double) {
        isRevealing = true
        let now = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in MainActor.assumeIsolated {
            guard let self, self.turn == now else { return }
            self.isRevealing = false
            self.hasPlayed = true
            self.setCovered(false)
            Self.log.notice("player shown")
            self.follow()
        } }
    }

    private func setCovered(_ isCovered: Bool) {
        self.isCovered = isCovered
        players.forEach { $0.setCovered(isCovered, picture) }
        if !isCovered { picture = nil }
    }
}

/// Where a video was. macOS ends the wallpaper's process now and then, such as whenever Atmos is opened, and the video should go on
/// from there rather than start over.
enum PlayerMemory {
    private static let key = "player-position"
    private static func name(_ clip: PlayerClip) -> String { "\(clip.video.id) \(clip.start) \(clip.end ?? 0)" }

    static func keep(_ seconds: Int, of clip: PlayerClip, in store: UserDefaults = .standard, now: Date = Date()) {
        store.set(["clip": name(clip), "seconds": seconds, "date": now], forKey: key)
    }

    /// nil when it was another clip, or too long ago to matter.
    static func position(in clip: PlayerClip, in store: UserDefaults = .standard, now: Date = Date()) -> Int? {
        guard let kept = store.dictionary(forKey: key), kept["clip"] as? String == name(clip), let seconds = kept["seconds"] as? Int, let date = kept["date"] as? Date,
              (0...300).contains(now.timeIntervalSince(date)) else { return nil }
        let position = seconds + Int(now.timeIntervalSince(date))
        return position >= clip.start && position < (clip.end ?? .max) - 12 ? position : nil
    }
}
