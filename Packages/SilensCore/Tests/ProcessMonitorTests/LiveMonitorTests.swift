import AVFoundation
import AudioHAL
import CoreAudio
import Foundation
import Testing
@testable import ProcessMonitor

private let hasOutputDevice: Bool = {
    guard let dev = try? AudioObject.system.defaultOutputDevice() else { return false }
    return dev != .unknown
}()

/// Writes a 3 s, 48 kHz stereo WAV of near-silent noise (≈ −60 dBFS) so tests make no audible sound.
private func writeQuietWAV() throws -> URL {
    let frames = 48_000 * 3
    var data = Data()
    func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + frames * 4))
    data.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(2))
    le(UInt32(48_000)); le(UInt32(48_000 * 4)); le(UInt16(4)); le(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); le(UInt32(frames * 4))
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<(frames * 2) { le(Int16.random(in: -30...30, using: &rng)) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("silens-test-\(UUID().uuidString).wav")
    try data.write(to: url)
    return url
}

@Suite("Live ProcessMonitor", .enabled(if: hasOutputDevice, "needs an output device"), .serialized)
struct LiveMonitorTests {
    /// Polling reads only the objects of listed apps: each read is an IPC to coreaudiod, so system services that can
    /// never be listed are skipped (2026-12-14: 32 objects → the listed ones).
    @Test func pollsOnlyListedProcessObjects() async throws {
        let monitor = ProcessMonitor()
        await monitor.start()
        let listed = Set(await monitor.apps.flatMap(\.processObjects))
        let all = try AudioObject.system.processObjects().count
        let polled = await monitor.polledObjectCount
        print("process objects: \(all), listed and polled: \(polled)")
        #expect(polled == listed.count)
        #expect(polled <= all)
        await monitor.stop()
    }

    /// Phase 2 acceptance: "starting/stopping audio in any app updates the list within 250 ms".
    /// Measured from the moment Core Audio first reports the process as running output (5 ms polling)
    /// to the moment the monitor publishes it.
    @Test(.timeLimit(.minutes(1)))
    func detectsNewPlaybackWithin250ms() async throws {
        let wav = try writeQuietWAV()
        defer { try? FileManager.default.removeItem(at: wav) }

        let monitor = ProcessMonitor()
        await monitor.start()

        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [wav.path]
        try player.run()
        defer { if player.isRunning { player.terminate() } }
        let pid = player.processIdentifier

        // Reference: first time the HAL itself says afplay is running output.
        let reference = Task.detached { () -> ContinuousClock.Instant? in
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if let objects = try? AudioObject.system.processObjects(),
                   objects.contains(where: { (try? $0.pid()) == pid && (try? $0.isRunningOutput()) == true }) {
                    return ContinuousClock.now
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return nil
        }

        var published: ContinuousClock.Instant?
        let deadline = ContinuousClock.now + .seconds(5)
        for await apps in monitor.updates {
            if apps.contains(where: { $0.pid == pid && $0.isPlaying }) { published = .now; break }
            if ContinuousClock.now > deadline { break }
        }
        await monitor.stop()

        let halSaw = try #require(await reference.value, "HAL never reported afplay as running output")
        let monitorSaw = try #require(published, "monitor never published afplay as playing")
        let latency = monitorSaw - halSaw
        print("ProcessMonitor latency after HAL: \(latency)")
        #expect(latency < .milliseconds(250))
    }

    /// Regression (2026-12-06): an app whose audio object already exists starts playing. The HAL sends no
    /// notification for `IsRunningOutput`, so only polling catches it. The test process plays silence itself.
    @Test(.timeLimit(.minutes(1)))
    func detectsExistingProcessStartingAndStopping() async throws {
        let engine = AVAudioEngine()
        engine.mainMixerNode.outputVolume = 0          // silence: no player node is ever scheduled anyway
        _ = engine.outputNode.outputFormat(forBus: 0)  // touches the HAL so our process object exists, idle

        let me = getpid()
        let monitor = ProcessMonitor(excludingPID: -1)
        await monitor.start()
        #expect(await !monitor.apps.contains { $0.pid == me && $0.isPlaying })

        func waitFor(playing: Bool) async -> Duration? {
            let start = ContinuousClock.now
            while ContinuousClock.now - start < .seconds(3) {
                if await monitor.apps.contains(where: { $0.pid == me && $0.isPlaying == playing }) {
                    return ContinuousClock.now - start
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return nil
        }

        try engine.start()
        let started = try #require(await waitFor(playing: true), "monitor never saw playback start")
        engine.stop()
        let stopped = try #require(await waitFor(playing: false), "monitor never saw playback stop")
        await monitor.stop()

        print("existing process: start seen after \(started), stop after \(stopped)")
        #expect(started < .milliseconds(250))
        #expect(stopped < .milliseconds(250))
        // It played until it stopped, so it counts as recent from the stop, not the start.
        let last = try #require(await monitor.playHistory.lastPlayed.values.max())
        #expect(Date().timeIntervalSince(last) < 1)
    }

    @Test func excludesOwnProcess() async {
        let monitor = ProcessMonitor()
        await monitor.start()
        let apps = await monitor.apps
        #expect(!apps.contains { $0.pid == getpid() })
        await monitor.stop()
    }
}
