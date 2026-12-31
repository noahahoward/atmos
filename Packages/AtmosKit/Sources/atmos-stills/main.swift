// Renders stills for visual review, or times drawing with your saved scene a glass clock with seconds, and every widget.
// usage: atmos-stills <output dir> [faces|scenes|widgets|effects|icon]
//        atmos-stills pace <width> <height> [storm|everything]
import AtmosCore
import AtmosRendering
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard let path = CommandLine.arguments.dropFirst().first else { print("usage: atmos-stills <output dir> [faces|scenes]"); exit(2) }
if path == "pace" {
    let size = CommandLine.arguments.dropFirst(2).compactMap(Double.init)
    guard size.count == 2 else { print("usage: atmos-stills pace <width> <height>"); exit(2) }
    let settings = try SettingsStore.standard.load() ?? AtmosSettings()
    var look = settings.look(forDisplay: nil).desktop
    look.clock = LayerSettings(sceneID: "numeral", values: ["material": .text("glass"), "seconds": .bool(true)])
    look.widgets = SceneCatalog.widgets.enumerated().map { WidgetSettings(layer: LayerSettings(sceneID: $1.id), x: Double($0 % 2), y: Double($0 / 2)) }
    if CommandLine.arguments.contains("storm") { look.effects = ["rain", "lightning", "raindrops"].map { LayerSettings(sceneID: $0) } }
    if CommandLine.arguments.contains("everything") { look.effects = SceneCatalog.effects.map { LayerSettings(sceneID: $0.id) } }
    let surface = try WallpaperSurface(look: Look(look), size: CGSize(width: size[0], height: size[1]), scale: 1)
    Thread.sleep(forTimeInterval: 1)
    for _ in 0..<6 {
        _ = surface.takePace()
        Thread.sleep(forTimeInterval: 2)
        print(surface.takePace().summary, "synced:", surface.status.isSynced)
    }
    surface.stop()
    exit(0)
}
let output = URL(filePath: path)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func write(_ name: String, hour: Double, backdrop: [String: OptionValue] = [:], clock: [String: OptionValue] = [:], scale: Int = 1, face: String = "numeral", scene: String = "ridgeline",
           widgets: [WidgetSettings] = [], effects: [LayerSettings] = [], motion: Double = 40) throws {
    let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(hour * 3600)
    let composition = Composition(backdrop: LayerSettings(sceneID: scene, values: backdrop), clock: LayerSettings(sceneID: face, values: clock), widgets: widgets, effects: effects)
    let image = try FrameRenderer.image(of: composition, width: 1512 * scale, height: 982 * scale, date: date, motion: motion)
    let url = output.appending(path: "\(name).png")
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

if CommandLine.arguments.dropFirst(2).first == "faces" {
    for (index, face) in SceneCatalog.clocks.enumerated() {
        try write("face-\(face.id)", hour: [10.153, 18.75, 22.153][index % 3], face: face.id)
        try write("glass-\(face.id)", hour: [18.75, 10.153, 6.62][index % 3], clock: ["material": .text("glass")], face: face.id)
    }
    exit(0)
}
if CommandLine.arguments.dropFirst(2).first == "scenes" {
    for scene in SceneCatalog.backdrops {
        for (name, hour) in [("morning", 7.2), ("noon", 12.6), ("night", 22.4)] { try write("scene-\(scene.id)-\(name)", hour: hour, scene: scene.id) }
    }
    exit(0)
}
if CommandLine.arguments.dropFirst(2).first == "icon" {
    let look = Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: ["time": .text("dusk"), "mist": .number(0.8)]),
                           clock: LayerSettings(sceneID: "minimal", values: ["seconds": .bool(false), "scale": .number(1.18)]))
    let image = try FrameRenderer.image(of: look, width: 1024, height: 1024, date: Calendar.current.startOfDay(for: Date()).addingTimeInterval(10 * 3600 + 9 * 60), motion: 40)
    guard let file = CGImageDestinationCreateWithURL(output.appending(path: "icon.png") as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
    exit(0)
}
if CommandLine.arguments.dropFirst(2).first == "effects" {
    for effect in SceneCatalog.effects {
        // Just after a flash, for lightning.
        for (name, hour, scene) in [("day", 12.6, "ridgeline"), ("night", 22.4, "planet")] {
            for step in effect.id == "lightning" ? Array(0..<120) : [0] {
                try write("effect-\(effect.id)-\(name)\(step == 0 ? "" : "-\(step)")", hour: hour, scene: scene, effects: [LayerSettings(sceneID: effect.id)], motion: 40 + Double(step) * 0.1)
            }
        }
    }
    exit(0)
}
if CommandLine.arguments.dropFirst(2).first == "widgets" {
    // Live weather for a sample city.
    let city = Place(name: "Paris", latitude: 48.85, longitude: 2.35)!
    _ = WeatherStore.shared.latest(for: city)
    Thread.sleep(forTimeInterval: 4)
    let looks: [(String, [String: OptionValue])] = [
        ("glass", [:]), ("solid", ["material": .text("solid")]), ("dark-text", ["color": .text("#10151C")]),
    ]
    for (name, values) in looks {
        let widgets = SceneCatalog.widgets.enumerated().map { index, widget in
            WidgetSettings(layer: LayerSettings(sceneID: widget.id, values: values.merging(["scale": .number(1.5), "place": .text(city.text)]) { $1 }), x: Double(index % 2), y: Double(index / 2) / 2)
        }
        try write("widgets-\(name)-day", hour: 12.6, scale: 2, widgets: widgets)
        try write("widgets-\(name)-night", hour: 22.4, clock: ["material": .text("glass")], scale: 2, scene: "silk", widgets: widgets)
    }
    exit(0)
}
try write("dawn", hour: 6.4)
try write("noon", hour: 12.6, clock: ["typeface": .text("serif")])
try write("dusk", hour: 18.7, clock: ["typeface": .text("rounded"), "position": .text("bottomLeft"), "scale": .number(0.8)])
try write("night", hour: 23.2, clock: ["seconds": .bool(true), "weight": .number(0.1), "format": .text("24")])
let glass: [String: OptionValue] = ["material": .text("glass"), "weight": .number(0.75)]
try write("glass-dawn", hour: 6.4, clock: glass, scale: 2)
try write("glass-noon", hour: 12.6, clock: glass.merging(["typeface": .text("rounded"), "frost": .number(0)]) { $1 }, scale: 2)
try write("glass-dusk", hour: 18.7, clock: glass.merging(["frost": .number(1), "color": .text("#FFC9A3")]) { $1 }, scale: 2)
try write("glass-night-light", hour: 23.2, clock: ["material": .text("glass")], scale: 2)
