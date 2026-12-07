import AudioHAL
import CoreAudio
import Foundation
import ProcessMonitor
import Testing
@testable import TapEngine

private let hasOutputDevice: Bool = {
    guard let dev = try? AudioObject.system.defaultOutputDevice() else { return false }
    return dev != .unknown
}()

/// Tapping needs "System Audio Recording" for the test runner (the terminal). Opt-in, never in CI:
/// `SILENS_LIVE_TAP_TESTS=1 swift test --filter LiveTap`.
private let liveTapsEnabled = hasOutputDevice && ProcessInfo.processInfo.environment["SILENS_LIVE_TAP_TESTS"] == "1"

/// 20 s of near-silent noise (≈ −60 dBFS): real non-zero samples for the tap, inaudible in practice.
private func writeQuietWAV(seconds: Int = 20) throws -> URL {
    let frames = 48_000 * seconds
    var data = Data()
    func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + frames * 4))
    data.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(2))
    le(UInt32(48_000)); le(UInt32(48_000 * 4)); le(UInt16(4)); le(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); le(UInt32(frames * 4))
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<(frames * 2) { le(Int16.random(in: -30...30, using: &rng)) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("silens-tap-\(UUID().uuidString).wav")
    try data.write(to: url)
    return url
}

extension LiveCoreAudio {
    @Suite("Live TapEngine", .enabled(if: liveTapsEnabled, "set SILENS_LIVE_TAP_TESTS=1 (needs audio + permission)"), .serialized)
    struct LiveTapTests {
        final class Player {
            let process = Process()
            let wav: URL
            init() throws {
                wav = try writeQuietWAV()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
                process.arguments = [wav.path]
                try process.run()
            }
            deinit {
                if process.isRunning { process.terminate() }
                try? FileManager.default.removeItem(at: wav)
            }
        }

        /// Waits until afplay has a running-output process object, and describes it as an app row.
        private func app(for pid: pid_t) async throws -> AudioApp {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                let objects = (try? AudioObject.system.processObjects()) ?? []
                if let o = objects.first(where: { (try? $0.pid()) == pid && (try? $0.isRunningOutput()) == true }) {
                    return AudioApp(id: .path("/usr/bin/afplay"), name: "afplay", kind: .process, pid: pid, bundlePath: nil,
                                    processObjects: [o.id], isPlaying: true)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CancellationError()
        }

        private func waitFor(_ engine: TapEngine, _ id: AppIdentity, timeout: Duration = .seconds(8),
                             _ predicate: (TapState?) -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if predicate(await engine.currentStatus.states[id]) { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        @Test(.timeLimit(.minutes(1)))
        func fullLifecycle() async throws {
            let player = try Player()
            let app = try await app(for: player.process.processIdentifier)
            let engine = TapEngine()
            var book = VolumeBook()

            // Handoff → active once the tap delivers audio (this also proves permission).
            book[app.id] = AppVolume(gain: 0.5)
            let t0 = ContinuousClock.now
            await engine.apply(apps: [app], volumes: book)
            let becameActive = await waitFor(engine, app.id) { $0 == .active }
            let stateAfterHandoff = await engine.currentStatus.states[app.id]
            #expect(becameActive, "never became active: \(String(describing: stateAfterHandoff))")
            print("handoff → active after \(ContinuousClock.now - t0)")
            #expect(await engine.currentStatus.permission == .granted)

            // Mute: fade, then the aggregate is dropped and only the muted tap stays.
            book[app.id].muted = true
            await engine.apply(apps: [app], volumes: book)
            #expect(await waitFor(engine, app.id) { $0 == .muted })

            // Unmute to a gain: the muted tap is reused inside a new aggregate.
            book[app.id].muted = false
            book[app.id].gain = 1.5
            await engine.apply(apps: [app], volumes: book)
            #expect(await waitFor(engine, app.id) { $0 == .active })

            // Back to 100 %: release with a fade, then no session at all.
            book.reset(app.id)
            await engine.apply(apps: [app], volumes: book)
            #expect(await waitFor(engine, app.id) { $0 == nil })

            await engine.shutdown()
        }

        @Test(.timeLimit(.minutes(1)))
        func muteOnlyNeedsNoAggregateAndEndsWithTheApp() async throws {
            let player = try Player()
            let app = try await app(for: player.process.processIdentifier)
            let engine = TapEngine()
            var book = VolumeBook()
            book[app.id] = AppVolume(muted: true)
            await engine.apply(apps: [app], volumes: book)
            #expect(await engine.currentStatus.states[app.id] == .muted)
            // Priming: the aggregate must run (IOProc called back) before it's dropped — then the muted tap holds alone.
            try await Task.sleep(for: .milliseconds(400))
            #expect(await engine.hasAggregate(app.id) == false)

            // The app quits → its row disappears → the session goes away.
            player.process.terminate()
            await engine.apply(apps: [], volumes: book)
            #expect(await engine.currentStatus.states[app.id] == nil)
            await engine.shutdown()
        }

        /// spec F2 known limitation: an adjusted app relaunches loud until Silens re-taps it. Measures the gap.
        @Test(.timeLimit(.minutes(1)))
        func relaunchGap() async throws {
            let engine = TapEngine(permissionGranted: true)
            var book = VolumeBook()
            book[.path("/usr/bin/afplay")] = AppVolume(gain: 0.5)
            for round in 1...3 {
                let player = try Player()
                let t0 = ContinuousClock.now
                let app = try await app(for: player.process.processIdentifier)
                let seen = ContinuousClock.now - t0
                await engine.apply(apps: [app], volumes: book)
                let created = ContinuousClock.now - t0
                #expect(await waitFor(engine, app.id) { $0 == .active })
                let active = ContinuousClock.now - t0
                print("relaunch \(round): running-output seen \(seen), tap+aggregate ready \(created), muted+replaying \(active)")
                player.process.terminate()
                await engine.apply(apps: [], volumes: book)
            }
            await engine.shutdown()
        }

        @Test func untouchedAppsAreNeverTapped() async throws {
            let player = try Player()
            let app = try await app(for: player.process.processIdentifier)
            let engine = TapEngine()
            await engine.apply(apps: [app], volumes: VolumeBook())
            #expect(await engine.currentStatus.states.isEmpty)
            await engine.shutdown()
        }
    }
}
