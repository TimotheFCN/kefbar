// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "KEFKit",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "KEFKit", targets: ["KEFKit"]),
    ],
    targets: [
        // Client for the local HTTP/JSON API of second-generation ("W2") KEF wireless speakers.
        .target(name: "KEFKit"),
        .testTarget(name: "KEFKitTests", dependencies: ["KEFKit"]),
    ]
)
