// swift-tools-version: 6.0
// Phase 0 throwaway spikes. Not shipped. Results: FINDINGS.md.
import PackageDescription

let package = Package(
    name: "SilensSpikes",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "spike",
            path: "Sources/spike",
            linkerSettings: [
                // Embed an Info.plist (NSAudioCaptureUsageDescription) in the bare CLI binary.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "Support/Info.plist"]),
            ]
        ),
    ],
    // Spikes trade strict concurrency for speed of iteration; the real package uses Swift 6 mode.
    swiftLanguageModes: [.v5]
)
