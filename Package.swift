// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Clip",
    defaultLocalization: "en",
    // ScreenCaptureKit microphone capture needs macOS 15.
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "Clip", targets: ["Clip"]),
        .library(name: "ClipKit", targets: ["ClipKit"])
    ],
    targets: [
        .target(name: "ClipKit", path: "Sources/ClipKit"),
        .executableTarget(
            name: "Clip",
            dependencies: ["ClipKit"],
            path: "Sources/Clip"
        ),
        .testTarget(
            name: "ClipKitTests",
            dependencies: ["ClipKit"],
            path: "Tests/ClipKitTests"
        )
    ]
)
