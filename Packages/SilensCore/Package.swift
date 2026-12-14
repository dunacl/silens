// swift-tools-version: 6.2
import PackageDescription

/// Every target: Swift 6 language mode (default for tools 6.x). Warnings are errors, but NOT set here: Xcode 26.3 builds
/// this package as a dependency of the app with `-suppress-warnings`, and `.treatAllWarnings(as: .error)` then fails
/// the app build ("conflicting options", seen in CI 2026-12-14). Scripts/test-core.sh (CI, `make test`) passes
/// `-Xswiftc -warnings-as-errors` instead; the app target sets SWIFT_TREAT_WARNINGS_AS_ERRORS itself.
let strict: [SwiftSetting] = []

let package = Package(
    name: "SilensCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AudioHAL", targets: ["AudioHAL"]),
        .library(name: "ProcessMonitor", targets: ["ProcessMonitor"]),
        .library(name: "OutputDevices", targets: ["OutputDevices"]),
        .library(name: "Preferences", targets: ["Preferences"]),
        .library(name: "TapEngine", targets: ["TapEngine"]),
    ],
    targets: [
        .target(name: "AudioHAL", swiftSettings: strict),
        .target(name: "ProcessMonitor", dependencies: ["AudioHAL"], swiftSettings: strict),
        .target(name: "OutputDevices", dependencies: ["AudioHAL"], swiftSettings: strict),
        .target(name: "Preferences", swiftSettings: strict),
        // Real-time render kernel in C: allocation-, lock- and ARC-free by construction (docs/audio-engine.md §10).
        .target(name: "SilensDSP", cSettings: [.unsafeFlags(["-Werror", "-Wall", "-Wextra", "-O3"])]),
        .target(name: "TapEngine", dependencies: ["AudioHAL", "ProcessMonitor", "SilensDSP"], swiftSettings: strict),

        .testTarget(name: "AudioHALTests", dependencies: ["AudioHAL"], swiftSettings: strict),
        .testTarget(name: "ProcessMonitorTests", dependencies: ["ProcessMonitor"], swiftSettings: strict),
        .testTarget(name: "OutputDevicesTests", dependencies: ["OutputDevices"], swiftSettings: strict),
        .testTarget(name: "PreferencesTests", dependencies: ["Preferences"], swiftSettings: strict),
        .testTarget(name: "SilensDSPTests", dependencies: ["SilensDSP"], swiftSettings: strict),
        .target(name: "AllocProbe", path: "Tests/AllocProbe"),   // test-only: IO-thread allocation counter
        .testTarget(name: "TapEngineTests", dependencies: ["TapEngine", "AllocProbe", "SilensDSP"], swiftSettings: strict),
    ]
)
