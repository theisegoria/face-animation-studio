// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FaceAnimationStudio",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "StudioKit", targets: ["StudioKit"]),
        .executable(name: "face-animation", targets: ["CommandLineTool"])
    ],
    targets: [
        .target(name: "FaceRuntime", path: "Runtime", publicHeadersPath: "."),
        .target(name: "StudioKit", dependencies: ["FaceRuntime"], path: "Sources/Kit"),
        .executableTarget(name: "CommandLineTool", dependencies: ["StudioKit"], path: "Sources/CLI"),
        .testTarget(name: "KitTests", dependencies: ["StudioKit"], path: "Tests/KitTests")
    ]
)
