import AtmosCore
import CoreVideo
import Foundation
import Metal

/// Scenes in use, kept so that switching between two looks neither recompiles a shader nor restarts its motion.
public final class BackdropPool {
    private var scenes: [String: any BackdropScene] = [:]
    public init() {}
    func scene(_ type: any BackdropScene.Type, device: any MTLDevice, pixelFormat: MTLPixelFormat) throws -> any BackdropScene {
        if let scene = scenes[type.descriptor.id] { return scene }
        let scene = try type.init(device: device, pixelFormat: pixelFormat)
        scenes[type.descriptor.id] = scene
        return scene
    }
}

/// Draws a whole composition into one image. Use from one queue at a time.
public final class FrameRenderer {
    private static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private let device: any MTLDevice
    private let commands: any MTLCommandQueue
    private let clock: ClockLayer
    private let backdrops: BackdropPool
    private let overlayPipeline: any MTLRenderPipelineState
    private var textures: CVMetalTextureCache?
    public var composition: Composition
    /// Pixels at the right edge the clock keeps clear of, for controls floating over a preview.
    public var clockTrailingInset: Float = 0
    public var clockRedrawCount: Int { clock.redrawCount }

    public init(composition: Composition, backdrops: BackdropPool = BackdropPool()) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { throw RenderingError.noMetalDevice }
        self.device = device
        self.commands = commands
        self.composition = composition
        self.backdrops = backdrops
        clock = try ClockLayer(device: device, pixelFormat: Self.pixelFormat)
        overlayPipeline = try makePipeline(device: device, source: """
        fragment float4 overlay(float4 position [[position]], constant float &opacity [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
            return float4(image.read(uint2(position.xy)).rgb, 1) * opacity;
        }
        """, fragment: "overlay", pixelFormat: Self.pixelFormat, blended: true)
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &textures) == kCVReturnSuccess else { throw RenderingError.resourceCreationFailed("texture cache") }
    }

    /// Draws the parts of the clock that change by `date` ahead of time.
    public func prepareClock(for date: Date, width: Int, height: Int) {
        if let settings = composition.clock { clock.prepare(settings, date: date, size: SIMD2(Float(width), Float(height))) }
    }

    /// - Parameter overlay: an image of the same size to lay on top, for fading between two looks.
    /// - Parameter completion: called on another thread once the GPU has finished. Without it, this blocks until then.
    ///   Either way, only hand the pixels to another process afterwards.
    public func render(into pixels: CVPixelBuffer, date: Date, motion: Double, overlay: (pixels: CVPixelBuffer, opacity: Float)? = nil,
                       completion: (@Sendable ((any Error)?) -> Void)? = nil) throws {
        let type = SceneCatalog.backdropType(composition.backdrop.sceneID)
        let backdrop = try backdrops.scene(type, device: device, pixelFormat: Self.pixelFormat)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let wrapped = try wrap(pixels), wrappedOverlay = try overlay.map { try wrap($0.pixels) }
        guard let target = CVMetalTextureGetTexture(wrapped), let buffer = commands.makeCommandBuffer()
        else { throw RenderingError.resourceCreationFailed("frame target") }
        defer { CVMetalTextureCacheFlush(textures!, 0) }
        let size = SIMD2(Float(width), Float(height))
        var placed = try composition.clock.map {
            try clock.place($0, date: date, size: size, trailingInset: clockTrailingInset, in: buffer)
        }
        var encoder = try Self.beginPass(on: target, keeping: false, in: buffer)
        backdrop.encode(into: encoder, context: FrameContext(size: size, daylight: DaylightClock(date: date), localHour: DaylightClock.localHour(of: date), motion: motion),
                        options: type.descriptor.resolve(composition.backdrop.values))
        if let placed { clock.drawUnder(placed, into: encoder) }
        if placed?.isGlass == true {
            // Glass needs everything beneath it finished to look through.
            encoder.endEncoding()
            try clock.captureBackground(for: &placed!, target: target, in: buffer)
            encoder = try Self.beginPass(on: target, keeping: true, in: buffer)
        }
        if let placed { clock.draw(placed, into: encoder) }
        if var opacity = overlay?.opacity, let wrappedOverlay {
            encoder.setRenderPipelineState(overlayPipeline)
            encoder.setFragmentBytes(&opacity, length: 4, index: 0)
            encoder.setFragmentTexture(CVMetalTextureGetTexture(wrappedOverlay), index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        // The GPU still needs these after this returns.
        nonisolated(unsafe) let inUse = (wrapped, wrappedOverlay)
        buffer.addCompletedHandler { buffer in withExtendedLifetime(inUse) { completion?(buffer.error) } }
        buffer.commit()
        guard completion == nil else { return }
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
    }

    private func wrap(_ pixels: CVPixelBuffer) throws -> CVMetalTexture {
        var wrapped: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textures!, pixels, nil, Self.pixelFormat, CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), 0, &wrapped)
        guard let wrapped else { throw RenderingError.resourceCreationFailed("frame texture") }
        return wrapped
    }

    private static func beginPass(on target: any MTLTexture, keeping: Bool, in buffer: any MTLCommandBuffer) throws -> any MTLRenderCommandEncoder {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = keeping ? .load : .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw RenderingError.resourceCreationFailed("encoder") }
        return encoder
    }

    public static func makePool(width: Int, height: Int) throws -> CVPixelBufferPool {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        guard let pool else { throw RenderingError.resourceCreationFailed("pixel buffer pool") }
        return pool
    }

    public static func makeBuffer(from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels)
        guard let pixels else { throw RenderingError.resourceCreationFailed("pixel buffer") }
        CVBufferSetAttachment(pixels, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
        return pixels
    }

    /// A still image, for thumbnails and tests.
    public static func image(of composition: Composition, width: Int, height: Int, date: Date, motion: Double = 0) throws -> CGImage {
        let pixels = try makeBuffer(from: makePool(width: width, height: height))
        try FrameRenderer(composition: composition).render(into: pixels, date: date, motion: motion)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info),
              let image = context.makeImage() else { throw RenderingError.resourceCreationFailed("image") }
        return image
    }
}
