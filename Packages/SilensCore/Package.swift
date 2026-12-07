// swift-tools-version: 6.2
import PackageDescription

/// Every target: Swift 6 language mode (default for tools 6.x) and warnings as errors.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "SilensCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AudioHAL", targets: ["AudioHAL"]),
    ],
    targets: [
        .target(name: "AudioHAL", swiftSettings: strict),
        .testTarget(name: "AudioHALTests", dependencies: ["AudioHAL"], swiftSettings: strict),
    ]
)
