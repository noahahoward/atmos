import AtmosCore
import AVFoundation
import CoreVideo
import ImageIO
import Metal
import os

/// Supplies pictures for a scene that Atmos does not draw itself.
protocol FrameSource: AnyObject, Sendable {
    /// The newest picture, or nil before the first one. Called for every frame on the drawing queue.
    func picture(_ context: FrameContext, _ options: ResolvedOptions) -> (any MTLTexture)?
}

/// Tells the editor about trouble with the user's own media. nil means that all is well.
public enum MediaStatus {
    public static let changed = Notification.Name("io.github.noahahoward.atmos.media-status")
    static func post(_ message: String?, about source: MediaReference) {
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil, userInfo: ["source": source.text, "message": message as Any]) }
    }
}

/// Turns pixel buffers into textures, and keeps the last few alive while the GPU may still read them.
final class PictureBuffers {
    private var cache: CVMetalTextureCache?
    private var recent: [(CVPixelBuffer, CVMetalTexture)] = []
    init(device: any MTLDevice) { CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) }

    func texture(_ pixels: CVPixelBuffer) -> (any MTLTexture)? {
        guard let cache else { return nil }
        var wrapped: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, .bgra8Unorm, CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), 0, &wrapped)
        guard let wrapped else { return nil }
        recent.append((pixels, wrapped))
        if recent.count > 4 { recent.removeFirst() }
        return CVMetalTextureGetTexture(wrapped)
    }
}

final class PhotoSource: FrameSource, @unchecked Sendable {
    private let texture: (any MTLTexture)?

    init(_ url: URL, _ reference: MediaReference, device: any MTLDevice) {
        // Large enough for a 6K display, and turned upright.
        let limits = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 6016] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, limits) else {
            texture = nil
            MediaStatus.post("The photo couldn't be opened.", about: reference)
            return
        }
        texture = Self.upload(image, to: device)
        MediaStatus.post(nil, about: reference)
    }

    private static func upload(_ image: CGImage, to device: any MTLDevice) -> (any MTLTexture)? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        DrawingTurn.take { context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: true)
        descriptor.usage = [.shaderRead]
        return withExtendedLifetime(context) {
            guard let data = context.data, let texture = device.makeTexture(descriptor: descriptor), let commands = device.makeCommandQueue(),
                  let buffer = commands.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return nil }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            return texture
        }
    }

    func picture(_ context: FrameContext, _ options: ResolvedOptions) -> (any MTLTexture)? { texture }
}

/// Plays a video silently, over and over without a gap.
final class VideoSource: FrameSource, @unchecked Sendable {
    private let player = AVPlayer()
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
    ])
    private let buffers: PictureBuffers
    private var latest: (any MTLTexture)?
    private var rate: Float = 0
    private var lastUse = 0.0
    private var watcher: (any DispatchSourceTimer)?
    private let lock = NSLock()
    private var observer: (any NSObjectProtocol)?

    init(_ url: URL, _ reference: MediaReference, device: any MTLDevice) {
        buffers = PictureBuffers(device: device)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .none
        Task { @MainActor [weak self] in
            do {
                let item = try await Self.endless(AVURLAsset(url: url))
                self?.start(item)
                MediaStatus.post(nil, about: reference)
            } catch { MediaStatus.post("macOS can't play this video. MP4 and MOV files work best.", about: reference) }
        }
        // Pauses once nobody has asked for a picture for a while.
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock { if self.rate != 0, CACurrentMediaTime() - self.lastUse > 1.5 { self.rate = 0; self.player.rate = 0 } }
        }
        watcher = timer
        timer.resume()
    }

    deinit {
        watcher?.cancel()
        observer.map(NotificationCenter.default.removeObserver)
        player.replaceCurrentItem(with: nil)
    }

    /// The video laid end to end for hours, because starting over takes long enough to see.
    @MainActor private static func endless(_ asset: AVURLAsset) async throws -> AVPlayerItem {
        guard try await asset.load(.isPlayable), let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let range = try await track.load(.timeRange), transform = try await track.load(.preferredTransform), film = AVMutableComposition()
        guard range.duration.seconds > 0.05, let line = film.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileReadCorruptFile) }
        line.preferredTransform = transform
        for _ in 0..<min(max(Int(14_400 / range.duration.seconds), 1), 3000) { try line.insertTimeRange(range, of: track, at: film.duration) }
        return AVPlayerItem(asset: film)
    }

    @MainActor private func start(_ item: AVPlayerItem) {
        item.add(output)
        observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil) { [weak player] _ in
            player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.replaceCurrentItem(with: item)
        lock.withLock { if rate != 0 { player.rate = rate } }
    }

    func picture(_ context: FrameContext, _ options: ResolvedOptions) -> (any MTLTexture)? {
        // Even behind windows, get a first picture to have ready.
        let wanted = Float(options.number("speed")), isIdle = context.isIdle && latest != nil
        lock.withLock {
            if !isIdle { lastUse = CACurrentMediaTime() }
            if !isIdle, rate != wanted { rate = wanted; if player.currentItem != nil { player.rate = wanted } }
        }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: time) || latest == nil, let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            latest = buffers.texture(pixels) ?? latest
        }
        return latest
    }
}
