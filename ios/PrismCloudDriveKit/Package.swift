// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PrismCloudDriveKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PrismCloudDriveKit", targets: ["PrismCloudDriveKit"])
    ],
    targets: [
        .target(name: "PrismCloudDriveKit", path: "Sources/PrismCloudDriveKit"),
        .testTarget(name: "PrismCloudDriveKitTests", dependencies: ["PrismCloudDriveKit"], path: "Tests/PrismCloudDriveKitTests")
    ]
)
