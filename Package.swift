// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FaceAnimationStudio",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "StudioKit", targets: ["StudioKit"]),
        .library(name: "CompanionFormat", targets: ["CompanionFormat"]),
        .library(name: "CompanionFixtures", targets: ["CompanionFixtures"]),
        .library(name: "FaceCaptureCore", targets: ["FaceCaptureCore"]),
        .library(name: "CompanionLink", targets: ["CompanionLink"]),
        .executable(name: "face-animation", targets: ["CommandLineTool"])
    ],
    targets: [
        .target(name: "FaceRuntime", path: "Runtime", publicHeadersPath: "."),
        .target(name: "CompanionFormat", path: "Sources/CompanionFormat"),
        .target(name: "CompanionFixtures", dependencies: ["CompanionFormat"], path: "Sources/CompanionFixtures"),
        .target(name: "CompanionLink", path: "Sources/CompanionLink"),
        .target(name: "FaceCaptureCore", dependencies: ["CompanionFormat"], path: "Sources/FaceCaptureCore"),
        .target(name: "StudioKit", dependencies: ["FaceRuntime", "CompanionFormat"], path: "Sources/Kit"),
        .executableTarget(name: "CommandLineTool", dependencies: ["StudioKit"], path: "Sources/CLI"),
        .testTarget(name: "KitTests", dependencies: ["StudioKit", "CompanionFixtures", "CompanionLink"], path: "Tests/KitTests"),
        .testTarget(name: "CompanionFormatTests", dependencies: ["CompanionFormat", "CompanionFixtures"],
                    path: "Tests/CompanionFormatTests"),
        .testTarget(name: "FaceCaptureCoreTests", dependencies: ["FaceCaptureCore", "CompanionFixtures"],
                    path: "Tests/FaceCaptureCoreTests"),
        .testTarget(name: "CompanionLinkTests", dependencies: ["CompanionLink"], path: "Tests/CompanionLinkTests")
    ]
)
