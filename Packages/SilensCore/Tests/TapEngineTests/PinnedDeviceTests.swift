import AudioHAL
import CoreAudio
import Foundation
import ProcessMonitor
import Testing
@testable import TapEngine

/// Output devices other than the default that can be played to.
private let otherOutputs: [AudioObject] = {
    guard ProcessInfo.processInfo.environment["SILENS_LIVE_TAP_TESTS"] == "1",
          let def = try? AudioObject.system.defaultOutputDevice(),
          let all = try? AudioObject.system.devices() else { return [] }
    return all.filter { $0 != def && (try? $0.hasOutput()) == true && !((try? $0.deviceUID())?.hasPrefix("cl.hint.Silens") ?? true) }
}()

/// PLAN Phase 3 / spike 11: an app pinned to a non-default device gets its aggregate on *that* device
/// (same clock as the app: no cross-clock drift). Needs two output devices.
extension LiveCoreAudio {
    @Suite("Pinned device", .enabled(if: !otherOutputs.isEmpty, "needs SILENS_LIVE_TAP_TESTS=1 and a second output device"))
    struct PinnedDeviceTests {
        @Test(.timeLimit(.minutes(1)))
        func aggregateFollowsTheAppsOwnDevice() async throws {
            let pinned = otherOutputs[0]
            let speaker = Process()
            speaker.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            // Near-silent speech (volume 0.01) long enough for the test.
            speaker.arguments = ["-a", String(pinned.id), "[[volm 0.01]]" + String(repeating: "silens test ", count: 60)]
            try speaker.run()
            defer { speaker.terminate() }

            var object: AudioObject?
            for _ in 0..<250 where object == nil {
                object = (try? AudioObject.system.processObjects())?.first {
                    (try? $0.pid()) == speaker.processIdentifier && (try? $0.isRunningOutput()) == true
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let app = AudioApp(id: .path("/usr/bin/say"), name: "say", kind: .process, pid: speaker.processIdentifier,
                               bundlePath: nil, processObjects: [try #require(object).id], isPlaying: true)
            let engine = TapEngine(permissionGranted: true)
            var book = VolumeBook()
            book[app.id] = AppVolume(gain: 0.5)
            await engine.apply(apps: [app], volumes: book)
            let device = await engine.aggregateOutputDevice(app.id)
            await engine.shutdown()
            print("pinned to \((try? pinned.name()) ?? "?"); aggregate on \(device.map(String.init) ?? "none")")
            #expect(device == pinned.id)
        }
    }
}
