import AtmosCore
import CoreVideo
import Foundation
import Metal

/// Draws a whole composition into one image. Use from one queue at a time.
public final class FrameRenderer {
    private static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private let device: any MTLDevice
    private let commands: any MTLCommandQueue
    private let clock: ClockLayer
    private var backdrop: any BackdropScene
    private var textures: CVMetalTextureCache?
    public var composition: Composition
    /// Pixels at the right edge the clock keeps clear of, for controls floating over a preview.
    public var clockTrailingInset: Float = 0
    public var clockRedrawCount: Int { clock.redrawCount }

    public init(composition: Composition) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { throw RenderingError.noMetalDevice }
        self.device = device
        self.commands = commands
        self.composition = composition
        clock = try ClockLayer(device: device, pixelFormat: Self.pixelFormat)
        backdrop = try SceneCatalog.backdropType(composition.backdrop.sceneID).init(device: device, pixelFormat: Self.pixelFormat)
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &textures) == kCVReturnSuccess else { throw RenderingError.resourceCreationFailed("texture cache") }
    }

    /// Blocks until the GPU has finished, so the pixels are safe to hand to another process.
    public func render(into pixels: CVPixelBuffer, date: Date, motion: Double, clockOpacity: Float = 1) throws {
        let type = SceneCatalog.backdropType(composition.backdrop.sceneID)
        if type.descriptor.id != Swift.type(of: backdrop).descriptor.id { backdrop = try type.init(device: device, pixelFormat: Self.pixelFormat) }

        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        var wrapped: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textures!, pixels, nil, Self.pixelFormat, width, height, 0, &wrapped)
        guard let wrapped, let target = CVMetalTextureGetTexture(wrapped), let buffer = commands.makeCommandBuffer()
        else { throw RenderingError.resourceCreationFailed("frame target") }
        defer { CVMetalTextureCacheFlush(textures!, 0) }
        let size = SIMD2(Float(width), Float(height))
        var placed = try composition.clock.flatMap {
            try clock.place($0, date: date, size: size, trailingInset: clockTrailingInset, opacity: clockOpacity, in: buffer)
        }
        var encoder = try Self.beginPass(on: target, keeping: false, in: buffer)
        backdrop.encode(into: encoder, context: FrameContext(size: size, daylight: DaylightClock(date: date), motion: motion),
                        options: type.descriptor.resolve(composition.backdrop.values))
        if let placed { clock.drawUnder(placed, into: encoder) }
        if placed?.isGlass == true {
            // Glass needs everything beneath it finished to look through.
            encoder.endEncoding()
            try clock.captureBackground(for: &placed!, target: target, in: buffer)
            encoder = try Self.beginPass(on: target, keeping: true, in: buffer)
        }
        if let placed { clock.draw(placed, into: encoder) }
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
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
