import AudioHAL
import CoreAudio
import Foundation
import ProcessMonitor
@testable import TapEngine

/// Shared by the live suites (`SILENS_LIVE_TAP_TESTS=1`): a near-silent afplay, its app row, and state polling.

let hasOutputDevice: Bool = {
    guard let dev = try? AudioObject.system.defaultOutputDevice() else { return false }
    return dev != .unknown
}()

/// Tapping needs "System Audio Recording" for the test runner (the terminal). Opt-in, never in CI.
let liveTapsEnabled = hasOutputDevice && ProcessInfo.processInfo.environment["SILENS_LIVE_TAP_TESTS"] == "1"

/// What the quiet WAV contains, both at ≈ −60 dBFS (non-zero samples for the tap, inaudible in practice).
enum QuietSignal {
    case noise
    /// A sine: lets a test tell the tap's stream apart from a device input (hardware checks).
    case tone(hertz: Double)
}

/// 48 kHz 16-bit stereo WAV in the temporary directory.
func writeQuietWAV(seconds: Int = 20, signal: QuietSignal = .noise) throws -> URL {
    let frames = 48_000 * seconds
    var data = Data()
    func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + frames * 4))
    data.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(2))
    le(UInt32(48_000)); le(UInt32(48_000 * 4)); le(UInt16(4)); le(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); le(UInt32(frames * 4))
    var rng = SystemRandomNumberGenerator()
    for frame in 0..<frames {
        let sample: Int16
        switch signal {
        case .noise: sample = Int16.random(in: -30...30, using: &rng)
        case .tone(let hz): sample = Int16(30 * sin(2 * .pi * hz * Double(frame) / 48_000))
        }
        le(sample); le(sample)
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("silens-tap-\(UUID().uuidString).wav")
    try data.write(to: url)
    return url
}

/// afplay of a quiet WAV on the default output device; stopped and cleaned up on deinit.
final class LivePlayer {
    let process = Process()
    let wav: URL
    init(signal: QuietSignal = .noise) throws {
        wav = try writeQuietWAV(signal: signal)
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
func liveApp(for pid: pid_t) async throws -> AudioApp {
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

func waitForState(_ engine: TapEngine, _ id: AppIdentity, timeout: Duration = .seconds(8),
                  _ predicate: (TapState?) -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if predicate(await engine.currentStatus.states[id]) { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}
