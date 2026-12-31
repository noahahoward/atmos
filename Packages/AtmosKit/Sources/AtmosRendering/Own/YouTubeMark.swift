import AppKit
import AtmosCore
import Metal
import os

/// The official YouTube icon, shown unchanged over YouTube videos. Loaded from Google when first needed, since those videos need the
/// internet anyway, and kept in memory only.
final class YouTubeMark: Sendable {
    static let shared = YouTubeMark()
    private static let address = URL(string: "https://developers.google.com/static/site-assets/logo-youtube.svg")!
    private struct State { var image: CGImage?, isLoading = false, nextTry = Date.distantPast }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    static func isNeeded(_ composition: Composition) -> Bool {
        guard composition.backdrop.sceneID == OwnScene.descriptor.id, case .text(let text) = composition.backdrop.values["source"],
              let media = MediaReference(text), media.kind == .link else { return false }
        return YouTubeVideo(media.place) != nil
    }

    /// nil until it has arrived.
    func image() -> CGImage? {
        let (image, isDue) = state.withLockUnchecked { state in
            let isDue = state.image == nil && !state.isLoading && Date() >= state.nextTry
            if isDue { state.isLoading = true }
            return (state.image, isDue)
        }
        if isDue {
            Task.detached { [self] in
                let data = try? await URLSession(configuration: .ephemeral).data(from: Self.address), loaded = data.flatMap { Self.draw($0.0) }
                state.withLockUnchecked { $0.image = loaded; $0.isLoading = false; $0.nextTry = Date().addingTimeInterval(60) }
            }
        }
        return image
    }

    static func draw(_ data: Data) -> CGImage? {
        guard data.count < 100_000, let picture = NSImage(data: data), picture.size.width > 0, picture.size.height > 0 else { return nil }
        let width = 264, height = Int((264 * picture.size.height / picture.size.width).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        DrawingTurn.take {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            picture.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
        }
        return context.makeImage()
    }
}

/// Draws the mark in the lower right corner.
final class MarkLayer {
    private let pipeline: any MTLRenderPipelineState
    private let device: any MTLDevice
    private var texture: (any MTLTexture)?

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        pipeline = try makePipeline(device: device, source: """
        fragment float4 mark(float4 position [[position]], constant float4 &frame [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
            constexpr sampler smooth(filter::linear, mip_filter::linear);
            return image.sample(smooth, (position.xy - frame.xy) / frame.zw);
        }
        """, fragment: "mark", pixelFormat: pixelFormat, blended: true)
    }

    /// - Parameter scale: pixels for each point.
    func draw(_ image: CGImage, size: SIMD2<Float>, scale: Float, trailingInset: Float, in buffer: any MTLCommandBuffer, into encoder: any MTLRenderCommandEncoder) {
        if texture == nil { texture = PhotoSource.upload(image, to: device) }
        guard let texture else { return }
        let width = (40 * scale).rounded(), height = (width * Float(texture.height) / Float(texture.width)).rounded(), margin = (26 * scale).rounded()
        let left = size.x - trailingInset - margin - width, top = size.y - margin - height
        guard left > 0, top > 0 else { return }
        var frame = SIMD4(left.rounded(), top.rounded(), width, height)
        encoder.setViewport(MTLViewport(originX: Double(frame.x), originY: Double(frame.y), width: Double(width), height: Double(height), znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&frame, length: 16, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(size.x), height: Double(size.y), znear: 0, zfar: 1))
    }
}
