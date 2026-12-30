// Renders stills for visual review.  usage: atmos-stills <output dir>
import AtmosCore
import AtmosRendering
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard let path = CommandLine.arguments.dropFirst().first else { print("usage: atmos-stills <output dir>"); exit(2) }
let output = URL(filePath: path)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func write(_ name: String, hour: Double, backdrop: [String: OptionValue] = [:], clock: [String: OptionValue] = [:]) throws {
    let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(hour * 3600)
    let composition = Composition(backdrop: LayerSettings(sceneID: "ridgeline", values: backdrop), clock: LayerSettings(sceneID: "numeral", values: clock))
    let image = try FrameRenderer.image(of: composition, width: 1512, height: 982, date: date, motion: 40)
    let url = output.appending(path: "\(name).png")
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

try write("dawn", hour: 6.4)
try write("noon", hour: 12.6, clock: ["typeface": .text("serif")])
try write("dusk", hour: 18.7, clock: ["typeface": .text("rounded"), "position": .text("bottomLeft"), "scale": .number(0.8)])
try write("night", hour: 23.2, clock: ["seconds": .bool(true), "weight": .number(0.1), "format": .text("24")])
