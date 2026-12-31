import AppKit
import AtmosCore
import os
import QuartzCore

/// YouTube's own player, shown as it is: a real web view whose window the wallpaper hosts as a layer. Atmos draws only the clock, on a
/// clear layer above it.
///
/// Nobody can touch the player. Its window lies beyond every display, ignores the mouse and never takes the keyboard, the page ignores
/// clicks and keys, and if anything pauses it all the same, it goes on by itself.
final class LivePlayer: @unchecked Sendable {
    let video: YouTubeVideo
    /// Everything below is touched only on the main thread.
    private var stage: WebStage?
    private let host: CALayer?
    private var isShowing = false, isWanted = false, isPlaying: Bool?, isWarm = false, isClosed = false

    init(_ video: YouTubeVideo, _ reference: MediaReference, in root: CALayer) {
        self.video = video
        // Private, like the rest of the wallpaper extension's drawing. Without it the wallpaper stays plain.
        host = (NSClassFromString("CALayerHost") as? CALayer.Type)?.init()
        nonisolated(unsafe) let root = root
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated {
            guard !isClosed else { return }
            let stage = WebStage(reference, library: OwnScene.library)
            self.stage = stage
            guard let host else { return MediaStatus.post("This version of macOS can't show YouTube's player in the wallpaper.", about: reference) }
            host.isHidden = !isShowing
            Self.change { root.insertSublayer(host, at: 0) }
            attach(tries: 25)
            // Even behind windows, let it start, so that it never appears as a black picture.
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in MainActor.assumeIsolated { self?.isWarm = true; self?.follow() } }
        } }
    }

    /// The window's drawing can be hosted only once it has begun.
    @MainActor private func attach(tries: Int) {
        guard !isClosed, let host, let stage else { return }
        if let id = stage.drawingContext { return Self.change { host.setValue(id, forKey: "contextId") } }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in MainActor.assumeIsolated { self?.attach(tries: tries - 1) } }
    }

    /// - Parameter isPlaying: whether anyone can see it. It pauses behind windows, as every scene does.
    func update(size: CGSize, isShowing: Bool, isPlaying: Bool, showsAll: Bool) {
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated {
            self.isShowing = isShowing
            guard let stage else { return }
            stage.resize(to: size)
            stage.showAll(showsAll)
            Self.change { host?.frame = CGRect(origin: .zero, size: size); host?.isHidden = !isShowing }
            isWanted = isPlaying
            follow()
        } }
    }

    @MainActor private func follow() {
        let plays = isWanted || (isShowing && !isWarm)
        guard plays != isPlaying, let stage else { return }
        isPlaying = plays
        stage.play(plays)
    }

    func close() {
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated {
            isClosed = true
            Self.change { host?.removeFromSuperlayer() }
            stage?.close()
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

    /// The video a look shows in YouTube's player, if any.
    static func source(of composition: Composition) -> (video: YouTubeVideo, reference: MediaReference)? {
        guard composition.backdrop.sceneID == OwnScene.descriptor.id, case .text(let text) = composition.backdrop.values["source"],
              let media = MediaReference(text), media.kind == .link, let video = YouTubeVideo(media.place) else { return nil }
        return (video, media)
    }
}
