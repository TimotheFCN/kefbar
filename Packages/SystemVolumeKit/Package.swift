// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SystemVolumeKit",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "SystemVolumeKit", targets: ["SystemVolumeKit"]),
    ],
    targets: [
        .target(name: "SystemVolumeKit"),
        .testTarget(name: "SystemVolumeKitTests", dependencies: ["SystemVolumeKit"]),
    ],
    swiftLanguageModes: [.v6]
)
