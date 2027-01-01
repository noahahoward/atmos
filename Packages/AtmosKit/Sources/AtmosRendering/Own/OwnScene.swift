import AtmosCore
import Metal

/// The user's own photo, video or web page.
final class OwnScene: BackdropScene {
    static let descriptor = SceneDescriptor(id: "own", name: "Photo, Video or Web", options: [
        SceneOption("source", "Source", .media, default: .text("")),
        SceneOption("fit", "Size", .choice([.init("fill", "Fill the screen"), .init("fit", "Show all of it")]), default: .text("fill")),
        // Only for YouTube links.
        SceneOption("start", "Start at", .time, default: .text(""), shownWhen: .init("source", startingWith: "web-link")),
        SceneOption("end", "End at", .time, default: .text(""), shownWhen: .init("source", startingWith: "web-link")),
        SceneOption("speed", "Speed", .range(0.25...2), default: .number(1), shownWhen: .init("source", startingWith: "video")),
        SceneOption("quality", "Quality", .choice([.init("smooth", "Smooth"), .init("sharp", "Sharp")]), default: .text("smooth"), shownWhen: .init("source", startingWith: "web")),
        SceneOption("pointer", "Follow the pointer", .toggle, default: .bool(true), shownWhen: .init("source", startingWith: "web")),
        SceneOption("dim", "Dim", .range(0...1), default: .number(0)),
        SceneOption("blur", "Blur", .range(0...1), default: .number(0)),
    ])
    /// Each source plays on its own, so two looks can show different ones.
    static func instance(_ options: ResolvedOptions) -> String { options.text("source") }

    /// Tests use their own.
    nonisolated(unsafe) static var library = MediaLibrary.standard

    private struct Uniforms { var size: SIMD2<Float>, picture: SIMD2<Float>, look: SIMD2<Float>, zoom: Float, dim: Float, blur: Float, fits: Float }
    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState, empty: any MTLRenderPipelineState
    private var source: (any FrameSource)?, sourceText: String?

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        pipeline = try makePipeline(device: device, source: """
        struct Uniforms { float2 size, picture, look; float zoom, dim, blur, fits; };
        fragment float4 own(float4 position [[position]], constant Uniforms &u [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
            constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
            float2 centered = (position.xy / u.size - 0.5) / u.zoom + float2(u.look.x * u.size.y / u.size.x, -u.look.y);
            float2 ratio = (u.size / u.size.y) / (u.picture / u.picture.y);
            float covering = max(ratio.x, ratio.y), fitting = min(ratio.x, ratio.y);
            // 0 to 1 across the picture, for the size that covers the display and the size that shows all of it.
            float2 cover = centered * ratio / covering + 0.5, fit = centered * ratio / fitting + 0.5;
            float2 texel = u.picture * (u.fits > 0.5 ? ratio / fitting : ratio / covering) / (u.size * u.zoom);
            float level = log2(max(max(texel.x, texel.y), 1.0));
            float2 at = u.fits > 0.5 ? fit : cover;
            float3 color;
            if (u.blur > 0.01) {
                // A spiral of samples: pictures from videos and pages have no smaller versions to blend.
                float3 sum = 0; float total = 0;
                for (int i = 0; i < 40; i++) {
                    float r = sqrt((i + 0.5) / 40) * u.blur * 0.055, a = i * 2.39996;
                    float weight = exp(-2.0 * (i + 0.5) / 40);
                    sum += image.sample(smooth, at + float2(cos(a) * u.size.y / u.size.x, sin(a)) * r, metal::level(level + u.blur * 3)).rgb * weight; total += weight;
                }
                color = sum / total;
            } else { color = image.sample(smooth, at, metal::level(level)).rgb; }
            if (u.fits > 0.5) {
                float2 edge = abs(fit - 0.5);
                if (edge.x > 0.5 || edge.y > 0.5) {
                    // Around the picture, a dark and blurred copy of it.
                    float3 around = 0;
                    for (int i = 0; i < 24; i++) { float r = sqrt((i + 0.5) / 24) * 0.09, a = i * 2.39996; around += image.sample(smooth, cover + float2(cos(a), sin(a)) * r, metal::level(5)).rgb; }
                    color = around / 24 * 0.45;
                }
            }
            return float4(color * (1 - u.dim * 0.9), 1);
        }
        """, fragment: "own", pixelFormat: pixelFormat, blended: false)
        empty = try makePipeline(device: device, source: """
        fragment float4 waiting(float4 position [[position]], constant float2 &size [[buffer(0)]]) {
            float2 uv = position.xy / size;
            return float4(mix(float3(0.10, 0.11, 0.15), float3(0.03, 0.035, 0.05), length(uv - float2(0.5, 0.35))), 1);
        }
        """, fragment: "waiting", pixelFormat: pixelFormat, blended: false)
    }

    private func open(_ text: String) -> (any FrameSource)? {
        guard let reference = MediaReference(text) else { return nil }
        let library = Self.library
        return switch reference.kind {
        case .photo: PhotoSource(library.url(of: reference)!, reference, device: device)
        case .video: VideoSource(library.url(of: reference)!, reference, device: device)
        // YouTube never gets here: its own player shows instead. See `LivePlayer`.
        case .link where YouTubeVideo(reference.place) != nil: nil
        case .page, .link: WebSource(reference, library: library, device: device)
        }
    }

    func encode(into encoder: any MTLRenderCommandEncoder, context: FrameContext, options: ResolvedOptions) {
        let text = options.text("source")
        // Stills, such as the one for System Settings, must not start a page or a video.
        if sourceText != text, !(context.isStill && !text.hasPrefix("photo")) { source = open(text); sourceText = text }
        var size = context.size
        guard let picture = source?.picture(context, options) else {
            encoder.setRenderPipelineState(empty)
            encoder.setFragmentBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            return encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        // A little larger while it can move, so that no edge ever shows.
        var uniforms = Uniforms(size: size, picture: SIMD2(Float(picture.width), Float(picture.height)), look: context.look, zoom: 1 / (1 - 2 * context.lookRange),
                                dim: Float(options.number("dim")), blur: Float(options.number("blur")), fits: options.text("fit") == "fit" ? 1 : 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(picture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
