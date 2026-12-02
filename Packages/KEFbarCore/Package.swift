// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "KEFbarCore",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "KEFbarCore", targets: ["KEFbarCore"]),
    ],
    dependencies: [
        .package(path: "../KEFKit"),
        .package(path: "../SystemVolumeKit"),
    ],
    targets: [
        // KEFbar's decision logic and state, independent of AppKit/SwiftUI views:
        // settings model, live-link policy, volume key handling, the app coordinator.
        .target(
            name: "KEFbarCore",
            dependencies: [
                .product(name: "KEFKit", package: "KEFKit"),
                .product(name: "SystemVolumeKit", package: "SystemVolumeKit"),
            ]),
        .testTarget(name: "KEFbarCoreTests", dependencies: ["KEFbarCore"]),
    ],
    swiftLanguageModes: [.v6]
)
