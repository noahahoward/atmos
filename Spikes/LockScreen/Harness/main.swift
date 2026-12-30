// Exercises the spike without installing it.
//   harness produce        prints a remote context id and renders into it for 8 s
//   harness host <id> dir  hosts that context from another process and captures it twice
//   harness models         checks the private classes still accept our replies
import AppKit
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
let size = CGSize(width: 640, height: 400)
var dumped = ""

switch arguments.dropFirst().first {
case "models":
    print("framework loaded:", loadWallpaperKit())
    print("remote context reply:", makeRemoteContextReply(contextID: 7).map { "\(type(of: $0))" } ?? "FAILED")
    let reply = makeSettingsReply(spikeSettings(thumbnail: URL(filePath: "/tmp/none.png"), provider: "test"))
    print("settings reply:", reply.map { "\(type(of: $0))" } ?? "FAILED")
    dump(reply, to: &dumped, maxDepth: 14); print("settings keep our tile:", dumped.contains("Atmos Live Spike"))
case "produce":
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    guard let context = makeRemoteContext(displayID: CGMainDisplayID()) else { print("FAILED"); exit(1) }
    let scene = try LiveScene(size: size, scale: 2)
    context.layer = scene.root
    scene.prime()
    CATransaction.flush()
    print(context.contextId); fflush(stdout)
    scene.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
        FileHandle.standardError.write(Data("frames enqueued in 8 s: \(scene.frameCount())\n".utf8)); exit(0)
    }
    withExtendedLifetime((context, scene)) { app.run() }
case "host":
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.level = .floating
    window.ignoresMouseEvents = true
    window.backgroundColor = .magenta
    let host = (NSClassFromString("CALayerHost") as! CALayer.Type).init()
    host.setValue(UInt32(arguments[2])!, forKey: "contextId")
    let view = NSView(frame: CGRect(origin: .zero, size: size))
    view.wantsLayer = true
    view.layer!.addSublayer(host)
    window.contentView = view
    window.orderFrontRegardless()
    for (index, delay) in [2.0, 4.0].enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let shot = Process()
            shot.executableURL = URL(filePath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", "\(arguments[3])/host\(index).png"]
            try? shot.run(); shot.waitUntilExit()
            print("capture \(index): exit \(shot.terminationStatus)")
            if index == 1 { exit(0) }
        }
    }
    app.run()
default:
    print("usage: harness models | produce | host <context id> <output dir>")
}
