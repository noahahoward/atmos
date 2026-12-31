import AtmosCore
import CoreVideo
import Foundation
import Metal

/// Scenes in use, kept so that switching between two looks neither recompiles a shader nor restarts its motion.
public final class BackdropPool {
    private var scenes: [String: any BackdropScene] = [:]
    private var sharedEffects: EffectLayer?
    public init() {}

    /// Shared too, so that the same drops are on the glass before and after locking.
    func effects(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws -> EffectLayer {
        if let sharedEffects { return sharedEffects }
        let made = try EffectLayer(device: device, pixelFormat: pixelFormat)
        sharedEffects = made
        return made
    }

    private static func key(_ type: any BackdropScene.Type, _ options: ResolvedOptions) -> String { type.descriptor.id + "|" + type.instance(options) }

    /// Lets go of videos and pages that no look shows any more.
    func keepOnly(_ looks: [Composition]) {
        let wanted = Set(looks.map { look in
            let type = SceneCatalog.backdropType(look.backdrop.sceneID)
            return Self.key(type, type.descriptor.resolve(look.backdrop.values))
        })
        scenes = scenes.filter { wanted.contains($0.key) || $0.key.hasSuffix("|") }
    }

    func scene(_ type: any BackdropScene.Type, _ options: ResolvedOptions, device: any MTLDevice, pixelFormat: MTLPixelFormat) throws -> any BackdropScene {
        let key = Self.key(type, options)
        if let scene = scenes[key] { return scene }
        let scene = try type.init(device: device, pixelFormat: pixelFormat)
        scenes[key] = scene
        return scene
    }
}

/// Draws a whole composition into one image. Use from one queue at a time.
public final class FrameRenderer {
    private static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private let device: any MTLDevice
    private let commands: any MTLCommandQueue
    private let pipelines: FacePipelines
    private let clock: FaceLayer
    private var widgets: [UUID: FaceLayer] = [:]
    private var mark: MarkLayer?
    /// For tests, which stay off the internet.
    var markImage: CGImage?
    private let backdrops: BackdropPool
    private let overlayPipeline: any MTLRenderPipelineState
    private let shadePipeline: any MTLRenderPipelineState
    private var textures: CVMetalTextureCache?
    public var composition: Composition
    /// Pixels at the right edge the clock and widgets keep clear of, for controls floating over a preview.
    public var clockTrailingInset: Float = 0
    public var clockRedrawCount: Int { clock.redrawCount }
    /// Where widgets get facts about this Mac.
    var readings: @Sendable (SystemReadings.Needs) -> SystemReadings = { SystemReadings.latest($0) }
    /// A strip behind the menu bar that makes macOS choose a certain color for its text.
    public struct MenuBarShade: Hashable, Sendable {
        /// 0 for a dark strip, 1 for a light one.
        var light: Float
        var amount: Float
        /// Pixels from the top.
        var height: Float
        /// 1 for solid black or white, 0 for a shade of the scene's own color.
        var plain: Float
    }
    public var menuBarShade: MenuBarShade?

    /// Hides what only the user should see. On until the caller knows that nobody else can look.
    public var isLocked = true
    private var currentReadings: SystemReadings {
        let places = composition.widgets.compactMap { widget -> Place? in
            guard case .text(let text) = widget.layer.values["place"] else { return nil }
            return Place(text)
        }
        var readings = readings(.init(places: places, calendar: showsPrivateDetails))
        readings.isLocked = isLocked
        return readings
    }
    /// Where the pointer is, -1 to 1 from the middle to each edge, with y pointing up. Ease it for a smooth view.
    public var pointer = SIMD2<Float>()
    public var isCalm = false, isIdle = false, isStill = false
    /// Pixels for each point.
    public var scale: Float = 2
    /// Whether the clock and widgets may move with the pointer. Off in the editor, where they must stay under their handles.
    public var movesFaces = true
    public var followsPointer: Bool { !isCalm && (Parallax.options(composition) != nil || composition.backdrop.sceneID == OwnScene.descriptor.id) }
    private var parallax: (scene: SIMD2<Float>, faces: SIMD2<Float>, range: Float) {
        guard !isCalm, let options = Parallax.options(composition) else { return (.zero, .zero, 0) }
        let range = Float(options.number("strength")) * 0.030, look = pointer * range
        return (look, options.bool("faces") && movesFaces ? look * 0.45 : .zero, range)
    }
    var showsPrivateDetails: Bool { composition.widgets.contains { $0.layer.sceneID == CalendarWidget.id } }

    public init(composition: Composition, backdrops: BackdropPool = BackdropPool()) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { throw RenderingError.noMetalDevice }
        self.device = device
        self.commands = commands
        self.composition = composition
        self.backdrops = backdrops
        pipelines = try FaceLayer.makePipelines(device: device, pixelFormat: Self.pixelFormat)
        clock = FaceLayer(device: device, pipelines: pipelines)
        overlayPipeline = try makePipeline(device: device, source: """
        fragment float4 overlay(float4 position [[position]], constant float &opacity [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
            return float4(image.read(uint2(position.xy)).rgb, 1) * opacity;
        }
        """, fragment: "overlay", pixelFormat: Self.pixelFormat, blended: true)
        shadePipeline = try makePipeline(device: device, source: """
        struct Shade { float light, amount, height, plain; };
        fragment float4 menuBarShade(float4 position [[position]], constant Shade &u [[buffer(0)]], float4 scene [[color(0)]]) {
            if (position.y >= u.height) discard_fragment();
            float3 color = scene.rgb;
            float brightness = dot(color, float3(0.2126, 0.7152, 0.0722));
            // Deepens the scene's own color rather than graying it, and hardly touches what already suits the text.
            float3 deep = pow(color, 2.6) * 0.34, pale = mix(color, float3(1), 0.8);
            float3 dark = mix(color, deep, mix(0.25, 0.86, smoothstep(0.04, 0.32, brightness)));
            float3 bright = mix(color, pale, mix(1.0, 0.25, smoothstep(0.55, 0.92, brightness)));
            float3 tinted = u.plain > 0.5 ? float3(u.light) : u.light > 0.5 ? bright : dark;
            return float4(mix(color, tinted, u.amount), 1);
        }
        """, fragment: "menuBarShade", pixelFormat: Self.pixelFormat, blended: false)
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &textures) == kCVReturnSuccess else { throw RenderingError.resourceCreationFailed("texture cache") }
    }

    /// Draws the parts of the clock and widgets that change by `date` ahead of time.
    public func prepareFaces(for date: Date, width: Int, height: Int) {
        let size = SIMD2(Float(width), Float(height)), readings = currentReadings
        if let settings = composition.clock { clock.prepare(SceneCatalog.clockFace(settings.sceneID), settings, date: date, readings: readings, size: size) }
        let layout = layout(size)
        for widget in composition.widgets {
            if let placed = layout.placed(widget) { widgets[widget.id]?.prepare(placed.face, widget.layer, date: date, readings: readings, size: size) }
        }
    }

    /// - Parameter overlay: an image of the same size to lay on top, for fading between two looks.
    /// - Parameter completion: called on another thread once the GPU has finished. Without it, this blocks until then.
    ///   Either way, only hand the pixels to another process afterwards.
    public func render(into pixels: CVPixelBuffer, date: Date, motion: Double, overlay: (pixels: CVPixelBuffer, opacity: Float)? = nil,
                       completion: (@Sendable ((any Error)?) -> Void)? = nil) throws {
        let type = SceneCatalog.backdropType(composition.backdrop.sceneID)
        let backdropOptions = type.descriptor.resolve(composition.backdrop.values)
        let backdrop = try backdrops.scene(type, backdropOptions, device: device, pixelFormat: Self.pixelFormat)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let wrapped = try wrap(pixels), wrappedOverlay = try overlay.map { try wrap($0.pixels) }
        guard let target = CVMetalTextureGetTexture(wrapped), let buffer = commands.makeCommandBuffer()
        else { throw RenderingError.resourceCreationFailed("frame target") }
        defer { CVMetalTextureCacheFlush(textures!, 0) }
        let size = SIMD2(Float(width), Float(height))
        let parallax = parallax, active = EffectLayer.active(composition)
        let context = FrameContext(size: size, daylight: DaylightClock(date: date), localHour: DaylightClock.localHour(of: date), motion: motion, look: parallax.scene, lookRange: parallax.range,
                                   pointer: pointer, isCalm: isCalm, isIdle: isIdle, isStill: isStill, scale: scale)
        // Things in front move against the view. Pixels count down the screen, and `look` counts up.
        var faces = try placeFaces(date: date, size: size, shift: SIMD2(-parallax.faces.x, parallax.faces.y) * size.y, in: buffer)
        let effects = active.isEmpty ? nil : try backdrops.effects(device: device, pixelFormat: Self.pixelFormat)
        var encoder = try Self.beginPass(on: active.isEmpty ? target : effects!.sceneTexture(like: target), keeping: false, in: buffer)
        backdrop.encode(into: encoder, context: context, options: backdropOptions)
        if let effects, !active.isEmpty {
            encoder.endEncoding()
            try effects.draw(active, context: context, target: target, in: buffer)
            encoder = try Self.beginPass(on: target, keeping: true, in: buffer)
        }
        for face in faces { face.layer.drawUnder(face.placed, into: encoder) }
        if faces.contains(where: \.placed.isGlass) {
            // Glass needs everything beneath it finished to look through.
            encoder.endEncoding()
            for index in faces.indices where faces[index].placed.isGlass { try faces[index].layer.captureBackground(for: &faces[index].placed, target: target, in: buffer) }
            encoder = try Self.beginPass(on: target, keeping: true, in: buffer)
        }
        for face in faces { face.layer.draw(face.placed, into: encoder) }
        // Over everything, because it must be shown as it is.
        if !isStill, YouTubeMark.isNeeded(composition), let image = markImage ?? YouTubeMark.shared.image() {
            if mark == nil { mark = try MarkLayer(device: device, pixelFormat: Self.pixelFormat) }
            mark?.draw(image, size: size, scale: scale, trailingInset: clockTrailingInset, in: buffer, into: encoder)
        }
        if var shade = menuBarShade {
            encoder.setRenderPipelineState(shadePipeline)
            encoder.setFragmentBytes(&shade, length: MemoryLayout<MenuBarShade>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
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

    private func layout(_ size: SIMD2<Float>) -> WidgetLayout {
        WidgetLayout(composition, in: CGSize(width: Double(size.x), height: Double(size.y)), trailingInset: CGFloat(clockTrailingInset))
    }

    /// The clock, then the widgets, bottom to top.
    private func placeFaces(date: Date, size: SIMD2<Float>, shift: SIMD2<Float>, in buffer: any MTLCommandBuffer) throws -> [(layer: FaceLayer, placed: FaceLayer.Placed)] {
        let readings = currentReadings
        var faces: [(layer: FaceLayer, placed: FaceLayer.Placed)] = []
        if let settings = composition.clock {
            faces.append((clock, try clock.place(SceneCatalog.clockFace(settings.sceneID), settings, at: .named(trailingInset: clockTrailingInset), shift: shift,
                                                 date: date, readings: readings, size: size, in: buffer)))
        }
        if widgets.count > composition.widgets.count { widgets = widgets.filter { id, _ in composition.widgets.contains { $0.id == id } } }
        let layout = layout(size)
        for widget in composition.widgets {
            guard let (face, frame) = layout.placed(widget) else { continue }
            let layer = widgets[widget.id] ?? FaceLayer(device: device, pipelines: pipelines)
            widgets[widget.id] = layer
            faces.append((layer, try layer.place(face, widget.layer, at: .frame(frame), shift: shift, date: date, readings: readings, size: size, in: buffer)))
        }
        return faces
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

    /// A still image, for thumbnails and tests. May be saved, so it never contains calendar events.
    public static func image(of composition: Composition, width: Int, height: Int, date: Date, motion: Double = 0) throws -> CGImage {
        let pixels = try makeBuffer(from: makePool(width: width, height: height))
        let renderer = try FrameRenderer(composition: composition), readings = renderer.readings
        renderer.readings = { needs in
            var needs = needs
            needs.calendar = false
            var result = readings(needs)
            result.calendar = .events([])
            return result
        }
        renderer.isStill = true
        try renderer.render(into: pixels, date: date, motion: motion)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info),
              let image = context.makeImage() else { throw RenderingError.resourceCreationFailed("image") }
        return image
    }
}
