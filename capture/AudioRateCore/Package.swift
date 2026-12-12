// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AudioRateCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "AudioRateCore", targets: ["AudioRateCore"]),
    ],
    targets: [
        .target(name: "AudioRateCore"),
        .testTarget(name: "AudioRateCoreTests", dependencies: ["AudioRateCore"], resources: [.copy("Fixtures")]),
    ]
)
