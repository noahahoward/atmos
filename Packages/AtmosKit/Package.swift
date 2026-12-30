// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AtmosKit",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "AtmosCore", type: .static, targets: ["AtmosCore"]),
        .library(name: "AtmosRendering", type: .static, targets: ["AtmosRendering"]),
    ],
    targets: [
        .target(name: "AtmosCore"),
        .target(name: "AtmosRendering", dependencies: ["AtmosCore"]),
        .executableTarget(name: "atmos-stills", dependencies: ["AtmosRendering"]),
        .testTarget(name: "AtmosCoreTests", dependencies: ["AtmosCore"]),
        .testTarget(name: "AtmosRenderingTests", dependencies: ["AtmosRendering"]),
    ]
)
