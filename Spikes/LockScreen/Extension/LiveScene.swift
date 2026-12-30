import AVFoundation
import CoreImage
import Metal
import QuartzCore

/// Draws a sweep hand from the real clock, so a looped or frozen frame is obvious.
final class SweepRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var cache: CVMetalTextureCache?

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Uniforms { float2 size; float seconds; float hue; };
    vertex float4 full(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        return float4(p * 2 - 1, 0, 1);
    }
    fragment float4 sweep(float4 pos [[position]], constant Uniforms &u [[buffer(0)]]) {
        float2 p = (pos.xy - 0.5 * u.size) / min(u.size.x, u.size.y);
        float r = length(p);
        float angle = u.seconds / 60.0 * 2.0 * M_PI_F;
        float2 dir = float2(sin(angle), -cos(angle));
        float along = clamp(dot(p, dir), 0.0, 0.30);
        float hand = 1.0 - smoothstep(0.003, 0.005, length(p - dir * along));
        float ring = 1.0 - smoothstep(0.001, 0.003, abs(r - 0.33));
        float wave = 0.5 + 0.5 * sin(p.x * 6.0 + p.y * 3.0 + u.seconds * 1.5);
        float3 base = mix(float3(0.03, 0.06, 0.12), float3(0.10, 0.24 + u.hue, 0.34), wave * 0.6);
        return float4(mix(base, float3(1.0, 0.93, 0.82), max(hand, ring * 0.7)), 1);
    }
    """

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "full")
        descriptor.fragmentFunction = library.makeFunction(name: "sweep")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    private func encode(into texture: MTLTexture, hue: Float) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = (SIMD2<Float>(Float(texture.width), Float(texture.height)),
                        Float(Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)), hue)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: 16, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return buffer
    }

    func render(into pixels: CVPixelBuffer) -> Bool {
        guard let cache else { return false }
        var wrapped: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), 0, &wrapped)
        guard let wrapped, let texture = CVMetalTextureGetTexture(wrapped), let buffer = encode(into: texture, hue: 0) else { return false }
        buffer.commit()
        buffer.waitUntilCompleted()
        return buffer.status == .completed
    }

    func present(on layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let buffer = encode(into: drawable.texture, hue: 0.3) else { return }
        buffer.present(drawable)
        buffer.commit()
    }
}

/// One wallpaper surface carrying three candidate rendering paths:
/// full-screen IOSurface sample buffers, a CAMetalLayer (left), a CA animation (right).
final class LiveScene {
    let root = CALayer()
    private(set) var framesEnqueued = 0
    private(set) var lastPixels: CVPixelBuffer?
    private let video = AVSampleBufferDisplayLayer()
    private let metal = CAMetalLayer()
    private let animated = CALayer()
    private let renderer: SweepRenderer
    private var pool: CVPixelBufferPool?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "atmos.spike.frames", qos: .userInteractive)

    init(size: CGSize, scale: CGFloat) throws {
        renderer = try SweepRenderer()
        root.frame = CGRect(origin: .zero, size: size)
        root.contentsScale = scale
        video.frame = root.bounds
        video.videoGravity = .resizeAspectFill
        let side = min(size.width, size.height) * 0.16
        metal.device = renderer.device
        metal.pixelFormat = .bgra8Unorm
        metal.frame = CGRect(x: size.width * 0.08, y: size.height * 0.4, width: side, height: side)
        metal.drawableSize = CGSize(width: side * scale, height: side * scale)
        metal.allowsNextDrawableTimeout = true
        animated.frame = CGRect(x: size.width * 0.92 - side, y: size.height * 0.4, width: side, height: side)
        animated.backgroundColor = CGColor(srgbRed: 0.95, green: 0.55, blue: 0.3, alpha: 1)
        root.sublayers = [video, metal, animated]
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.byValue = 2 * Double.pi
        spin.duration = 6
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        animated.add(spin, forKey: "spin")
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(size.width * scale), kCVPixelBufferHeightKey: Int(size.height * scale),
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true,
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }

    /// Renders one frame synchronously so the surface is never handed over empty.
    func prime() { queue.sync { tick() } }

    func start(fps: Int = 30) {
        queue.async { [self] in
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: 1 / Double(fps), leeway: .milliseconds(2))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()
        }
    }

    func stop() { queue.sync { timer?.cancel(); timer = nil } }

    func currentFrame() -> CVPixelBuffer? { queue.sync { lastPixels } }

    func frameCount() -> Int { queue.sync { framesEnqueued } }

    private func tick() {
        guard let pool else { return }
        var pixels: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels)
        guard let pixels, renderer.render(into: pixels), let sample = Self.sample(pixels) else { return }
        if video.sampleBufferRenderer.status == .failed { spikeLog("display layer failed; flushing"); video.sampleBufferRenderer.flush() }
        video.sampleBufferRenderer.enqueue(sample)
        renderer.present(on: metal)
        CATransaction.flush()
        lastPixels = pixels
        framesEnqueued += 1
    }

    private static func sample(_ pixels: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample, let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return nil }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        return sample
    }
}
