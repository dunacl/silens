import AudioHAL
import Darwin
import Foundation
import ProcessMonitor
import AllocProbe
import Testing
@testable import TapEngine

// MARK: Allocation probe on Core Audio IO threads (C hook in AllocProbe: never allocates itself)

private let probedThreadPrefix = "com.apple.audio.IOThread"

private func withAllocationProbe<T>(_ body: () async throws -> T) async rethrows -> (T, allocations: Int) {
    guard alloc_probe_start(probedThreadPrefix) else {
        Issue.record("malloc_logger not found")
        return (try await body(), 0)
    }
    let result = try await body()
    return (result, Int(alloc_probe_stop()))
}

private let liveTapsEnabled: Bool = {
    guard ProcessInfo.processInfo.environment["SILENS_LIVE_TAP_TESTS"] == "1",
          let dev = try? AudioObject.system.defaultOutputDevice() else { return false }
    return dev != .unknown
}()

@Suite("Real-time safety", .serialized)
struct RealTimeSafetyTests {
    /// Positive control: the probe really sees allocations on a thread with the IO thread name.
    @Test func probeDetectsAllocationsOnANamedThread() async {
        let (_, count) = await withAllocationProbe {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let t = Thread {
                    pthread_setname_np("\(probedThreadPrefix).control")
                    for _ in 0..<10 { _ = malloc(64).map { free($0) } }
                    done.resume()
                }
                t.start()
            }
        }
        #expect(count >= 10)
    }

    /// PLAN Phase 3: "no allocations on the IO thread". Plays near-silence through afplay at 50 % (full path:
    /// IOProc block → C kernel) for 2 s while counting allocations on Core Audio IO threads.
    @Test(.enabled(if: liveTapsEnabled, "set SILENS_LIVE_TAP_TESTS=1"), .timeLimit(.minutes(1)))
    func ioThreadDoesNotAllocateWhileTapping() async throws {
        let player = Process()
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("silens-rt-\(UUID().uuidString).wav")
        try QuietWAV.write(to: wav, seconds: 10)
        defer { try? FileManager.default.removeItem(at: wav) }
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [wav.path]
        try player.run()
        defer { player.terminate() }

        var object: AudioObject?
        for _ in 0..<250 where object == nil {
            object = (try? AudioObject.system.processObjects())?.first {
                (try? $0.pid()) == player.processIdentifier && (try? $0.isRunningOutput()) == true
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let app = AudioApp(id: .path("/usr/bin/afplay"), name: "afplay", kind: .process, pid: player.processIdentifier,
                           bundlePath: nil, processObjects: [try #require(object).id], isPlaying: true)
        let engine = TapEngine(permissionGranted: true)
        var book = VolumeBook()
        book[app.id] = AppVolume(gain: 0.5, pan: 0.3)
        await engine.apply(apps: [app], volumes: book)
        for _ in 0..<100 where await engine.currentStatus.states[app.id] != .active {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await engine.currentStatus.states[app.id] == .active)

        // Steady state only: setup/teardown happen on the engine queue, not the IO thread.
        let (_, allocations) = await withAllocationProbe {
            try? await Task.sleep(for: .seconds(2))
            book[app.id].gain = 1.5   // parameter changes cross to the IO thread via atomics only
            await engine.apply(apps: [app], volumes: book)
            try? await Task.sleep(for: .seconds(1))
        }
        await engine.shutdown()
        print("allocations on IO threads during 3 s of rendering: \(allocations)")
        #expect(allocations == 0)
    }
}

/// Near-silent noise (≈ −60 dBFS) as a 48 kHz stereo WAV.
enum QuietWAV {
    static func write(to url: URL, seconds: Int) throws {
        let frames = 48_000 * seconds
        var data = Data()
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + frames * 4))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(2))
        le(UInt32(48_000)); le(UInt32(48_000 * 4)); le(UInt16(4)); le(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); le(UInt32(frames * 4))
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<(frames * 2) { le(Int16.random(in: -30...30, using: &rng)) }
        try data.write(to: url)
    }
}
