import AtmosCore
import Metal

public struct FrameContext {
    public var size: SIMD2<Float>
    public var daylight: DaylightClock
    /// The time of day as people read it, 0 up to 24.
    public var localHour: Double
    /// Seconds of visible animation. Does not advance while paused, so motion never jumps.
    public var motion: Double
    /// How far the view has moved to follow the pointer, as a share of the height for things of normal depth.
    public var look = SIMD2<Float>()
    /// Whether the user asked macOS for less motion.
    public var isCalm = false
}

/// A full-screen scene. Implementations are used from one queue at a time.
public protocol BackdropScene: AnyObject, SendableMetatype {
    static var descriptor: SceneDescriptor { get }
    init(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws
    func encode(into encoder: any MTLRenderCommandEncoder, context: FrameContext, options: ResolvedOptions)
}

public enum RenderingError: Error { case noMetalDevice, resourceCreationFailed(String) }

/// The scenes Atmos ships. Unknown ids, such as from a newer version, use the first entry.
public enum SceneCatalog {
    static let backdropTypes: [any BackdropScene.Type] = [
        Ridgeline.self, ShaderScene<Planet>.self, ShaderScene<Silk>.self, ShaderScene<Glow>.self, ShaderScene<Tide>.self,
        ShaderScene<Threads>.self, ShaderScene<Prism>.self, ShaderScene<Orbs>.self, ShaderScene<Sunray>.self,
    ]
    static let clockFaces: [any ClockFace] = [NumeralFace()] + DigitalFaces.all + AnalogFaces.all

    public static var backdrops: [SceneDescriptor] { backdropTypes.map { $0.descriptor } }
    public static var clocks: [SceneDescriptor] { clockFaces.map(\.descriptor) }

    static func backdropType(_ id: String) -> any BackdropScene.Type { backdropTypes.first { $0.descriptor.id == id } ?? backdropTypes[0] }
    /// Every effect, with parallax first because it is part of the scene itself.
    public static var effects: [SceneDescriptor] { [Parallax.descriptor] + Effects.all.map(\.descriptor) }
    public static var widgets: [SceneDescriptor] { Widgets.all.map(\.descriptor) }
    /// For lists, even when the widget is from a newer version.
    public static func widgetName(_ id: String) -> String { widget(id)?.descriptor.name ?? "Unknown widget" }
    static func widget(_ id: String) -> Widget? { Widgets.all.first { $0.descriptor.id == id } }
    static func clockFace(_ id: String) -> any ClockFace { clockFaces.first { $0.descriptor.id == id } ?? clockFaces[0] }
    public static func backdrop(_ id: String) -> SceneDescriptor { backdropType(id).descriptor }
    public static func clock(_ id: String) -> SceneDescriptor { clockFace(id).descriptor }
}
