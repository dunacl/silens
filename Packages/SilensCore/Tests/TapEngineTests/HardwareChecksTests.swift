import AudioHAL
import CoreAudio
import Foundation
import ProcessMonitor
import Testing
@testable import TapEngine

/// Phase 3 checks that need particular hardware (the AIR 192 4: an output device that also has inputs and several
/// sample rates). Run them with that device as the **default output**: `make test-hardware`.
/// The by-ear counterparts are in docs/hardware-checks.md.

private let defaultOutput: AudioObject? = liveTapsEnabled ? try? AudioObject.system.defaultOutputDevice() : nil

private let defaultOutputHasInputs: Bool = (try? defaultOutput?.streams(.input).isEmpty == false) ?? false

/// A supported nominal rate other than the current one (48 k ↔ 44.1 k preferred), if the rate can be set.
private let otherSampleRate: Double? = {
    guard let device = defaultOutput,
          (try? device.isSettable(.global(kAudioDevicePropertyNominalSampleRate))) == true,
          let current = try? device.nominalSampleRate(),
          let ranges = try? device.readArray(.global(kAudioDevicePropertyAvailableNominalSampleRates),
                                             of: AudioValueRange.self) else { return nil }
    let preferred: [Double] = current == 48_000 ? [44_100, 96_000, 88_200] : [48_000, 44_100, 96_000, 88_200]
    return preferred.first { rate in rate != current && ranges.contains { $0.mMinimum <= rate && rate <= $0.mMaximum } }
}()

private func dBFS(_ x: Double) -> String { x > 0 ? String(format: "%.1f dBFS", 20 * log10(x)) : "-inf" }

/// Per-input-buffer statistics gathered on the IO thread (test-only: no allocation, no locks; read after stop).
private final class InputRecorder: @unchecked Sendable {
    static let maxBuffers = 16
    let frames = UnsafeMutablePointer<Int>.allocate(capacity: maxBuffers)
    let crossings = UnsafeMutablePointer<Int>.allocate(capacity: maxBuffers)
    let sumSquares = UnsafeMutablePointer<Double>.allocate(capacity: maxBuffers)
    let channels = UnsafeMutablePointer<Int>.allocate(capacity: maxBuffers)
    let lastNonNegative = UnsafeMutablePointer<Bool>.allocate(capacity: maxBuffers)
    var bufferCount = 0
    var callbacks = 0

    init() {
        for p in [frames, crossings, channels] { p.initialize(repeating: 0, count: Self.maxBuffers) }
        sumSquares.initialize(repeating: 0, count: Self.maxBuffers)
        lastNonNegative.initialize(repeating: true, count: Self.maxBuffers)
    }

    deinit {
        for p in [frames, crossings, channels] { p.deallocate() }
        sumSquares.deallocate()
        lastNonNegative.deallocate()
    }

    /// Channel 0 of every input buffer: frame count, zero crossings (2 per cycle of a tone), energy.
    func record(_ input: UnsafePointer<AudioBufferList>) {
        callbacks += 1
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        bufferCount = min(list.count, Self.maxBuffers)
        for b in 0..<bufferCount {
            let buffer = list[b]
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = max(Int(buffer.mNumberChannels), 1)
            let n = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / stride
            channels[b] = stride
            frames[b] += n
            for i in 0..<n {
                let x = data[i * stride]
                sumSquares[b] += Double(x * x)
                let nonNegative = x >= 0
                if nonNegative != lastNonNegative[b] { crossings[b] += 1 }
                lastNonNegative[b] = nonNegative
            }
        }
    }

    func hertz(_ b: Int, sampleRate: Double) -> Double {
        frames[b] == 0 ? 0 : Double(crossings[b]) / 2 / (Double(frames[b]) / sampleRate)
    }

    func rms(_ b: Int) -> Double { frames[b] == 0 ? 0 : (sumSquares[b] / Double(frames[b])).squareRoot() }
}

extension LiveCoreAudio {
    @Suite("Hardware checks", .serialized)
    struct HardwareChecksTests {
        /// Spike 8 / Phase 3: on an output device with inputs, the aggregate's input has the device's own input
        /// stream(s) **and** the tap. The kernel reads the last buffer(s) as the tap; this proves that position with
        /// a 1 kHz tone played by afplay: it must arrive in the last buffer(s), and only there.
        @Test(.enabled(if: defaultOutputHasInputs, "needs SILENS_LIVE_TAP_TESTS=1 and a default output device with inputs"),
              .timeLimit(.minutes(1)))
        func tapArrivesAsTheLastInputStream() async throws {
            let output = try #require(defaultOutput)
            let toneHz = 1_000.0
            let player = try LivePlayer(signal: .tone(hertz: toneHz))
            let app = try await liveApp(for: player.process.processIdentifier)

            // The engine's own tap and aggregate layout; only the IOProc is the test's (it records, plays nothing).
            let tap = try ProcessTap(processes: app.processObjects, mute: .unmuted)
            defer { tap.destroy() }
            let description = TapAggregate.description(outputUID: try output.deviceUID(), tapUID: tap.uid)
            var aggregateID = AudioObjectID(kAudioObjectUnknown)
            try #require(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID) == noErr)
            defer { AudioHardwareDestroyAggregateDevice(aggregateID) }
            let sampleRate = try AudioObject(id: aggregateID).nominalSampleRate()

            let recorder = InputRecorder()
            var procID: AudioDeviceIOProcID?
            try #require(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, _, _, _ in
                recorder.record(input)
            } == noErr)
            try #require(AudioDeviceStart(aggregateID, procID) == noErr)
            try await Task.sleep(for: .seconds(2))
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID!)

            let tapBuffers = tap.nonInterleaved ? 2 : 1
            let count = recorder.bufferCount
            print("device \((try? output.name()) ?? "?") at \(sampleRate) Hz, \(recorder.callbacks) callbacks, "
                  + "\(count) input buffers (tap = last \(tapBuffers)):")
            for b in 0..<count {
                let role = b >= count - tapBuffers ? "tap   " : "device"
                print(String(format: "  [%d] %@ %d ch  %7.1f Hz  %@", b, role, recorder.channels[b],
                             recorder.hertz(b, sampleRate: sampleRate), dBFS(recorder.rms(b))))
            }

            try #require(recorder.callbacks > 0, "the IOProc never ran")
            #expect(count > tapBuffers, "no device input buffers: the aggregate shows no inputs, nothing to tell apart")
            for b in max(count - tapBuffers, 0)..<count {
                #expect(recorder.rms(b) > 0, "tap buffer \(b) is digital silence: is capture permission granted to the terminal?")
                #expect(abs(recorder.hertz(b, sampleRate: sampleRate) - toneHz) < 50,
                        "the 1 kHz tone is not in tap buffer \(b): the tap is not the last input")
            }
            for b in 0..<max(count - tapBuffers, 0) {
                // The device input may carry noise or whatever is plugged in, but not the tone.
                #expect(abs(recorder.hertz(b, sampleRate: sampleRate) - toneHz) >= 50 || recorder.rms(b) == 0,
                        "device input buffer \(b) carries the tap's tone")
            }
        }

        /// Phase 3: changing the output device's sample rate while an app is adjusted rebuilds its aggregate at the
        /// new rate, and the app ends up active again. Restores the original rate.
        @Test(.enabled(if: otherSampleRate != nil, "needs SILENS_LIVE_TAP_TESTS=1 and a default output with a settable second rate"),
              .timeLimit(.minutes(1)))
        func sampleRateChangeRebuildsTheAggregate() async throws {
            let device = try #require(defaultOutput)
            let target = try #require(otherSampleRate)
            let original = try device.nominalSampleRate()
            let rateAddress = PropertyAddress.global(kAudioDevicePropertyNominalSampleRate)

            let player = try LivePlayer()
            let app = try await liveApp(for: player.process.processIdentifier)
            let engine = TapEngine(permissionGranted: true)
            var book = VolumeBook()
            book[app.id] = AppVolume(gain: 0.5)
            await engine.apply(apps: [app], volumes: book)
            #expect(await waitForState(engine, app.id) { $0 == .active })
            #expect(await engine.aggregateSampleRate(app.id) == original)

            try device.write(Float64(target), to: rateAddress)
            defer { try? device.write(Float64(original), to: rateAddress) }
            let t0 = ContinuousClock.now
            var rebuilt = false
            while ContinuousClock.now - t0 < .seconds(8), !rebuilt {
                let rate = await engine.aggregateSampleRate(app.id)
                let current = await engine.currentStatus.states[app.id]
                rebuilt = rate == target && current == .active
                try await Task.sleep(for: .milliseconds(20))
            }
            let state = await engine.currentStatus.states[app.id]
            print("\(original) → \(target) Hz: rebuilt \(rebuilt) after \(ContinuousClock.now - t0), state \(String(describing: state))")
            #expect((try? device.nominalSampleRate()) == target, "the device ignored the new rate")
            #expect(rebuilt, "aggregate not rebuilt at \(target) Hz: \(String(describing: state))")

            // And back: the second change rebuilds too.
            try device.write(Float64(original), to: rateAddress)
            #expect(await waitForState(engine, app.id) { $0 == .active })
            let back = ContinuousClock.now
            var restored = false
            while ContinuousClock.now - back < .seconds(8), !restored {
                restored = await engine.aggregateSampleRate(app.id) == original
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(restored, "aggregate not rebuilt back at \(original) Hz")
            await engine.shutdown()
        }
    }
}
