// swift-tools-version: 5.9
import PackageDescription

// A separate portable harness, not the iOS application (generated from project.yml).
let package = Package(
    name: "PrismPolicyTests",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [.package(path: "PrismCloudDriveKit")],
    targets: [
        .target(name: "Prism4K", dependencies: ["PrismCloudDriveKit"], path: "Prism4K",
                exclude: ["Prism4KApp.swift","Library","UI","CloudDrive/Pan115.swift","Assets.xcassets",
                          "Player/Anime4K.glsl","Player/Decoder.swift","Player/Panels.swift",
                          "Player/Playback.swift","Player/PlayerScreen.swift","Player/Telemetry.swift","Player/DanmakuOverlayView.swift"]),
        .testTarget(name: "Prism4KTests", dependencies: ["Prism4K", "PrismCloudDriveKit"], path: "Prism4KTests")
    ]
)
