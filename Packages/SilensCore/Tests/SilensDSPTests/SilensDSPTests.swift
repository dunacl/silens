import CoreAudio
import Foundation
import Testing
import SilensDSP

/// Owns an AudioBufferList with its own sample storage, for feeding the kernel synthetic buffers.
final class Buffers {
    let list: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutablePointer<Float>] = []

    /// `layout`: channels per buffer, e.g. [2] = one interleaved stereo buffer, [1, 1] = non-interleaved stereo.
    init(layout: [Int], frames: Int) {
        list = AudioBufferList.allocate(maximumBuffers: layout.count)
        for (i, ch) in layout.enumerated() {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: ch * frames)
            p.initialize(repeating: 0, count: ch * frames)
            storage.append(p)
            list[i] = AudioBuffer(mNumberChannels: UInt32(ch), mDataByteSize: UInt32(ch * frames * 4), mData: p)
        }
    }

    deinit {
        storage.forEach { $0.deallocate() }
        free(list.unsafeMutablePointer)
    }

    func samples(_ buffer: Int) -> UnsafeMutableBufferPointer<Float> {
        UnsafeMutableBufferPointer(start: storage[buffer], count: Int(list[buffer].mDataByteSize) / 4)
    }

    func fill(_ buffer: Int, _ value: (Int) -> Float) {
        let s = samples(buffer)
        for i in s.indices { s[i] = value(i) }
    }
}

private func render(_ dsp: OpaquePointer, _ input: Buffers, _ output: Buffers) {
    silens_dsp_render(dsp, input.list.unsafePointer, output.list.unsafeMutablePointer)
}

@Suite("SilensDSP kernel")
struct SilensDSPTests {
    @Test func unityPassesInterleavedStereoThrough() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        let input = Buffers(layout: [2], frames: 256)
        input.fill(0) { i in i % 2 == 0 ? 0.25 : -0.5 }
        let output = Buffers(layout: [2], frames: 256)
        render(dsp, input, output)
        #expect(Array(output.samples(0)) == Array(input.samples(0)))
        #expect(silens_dsp_callbacks(dsp) == 1)
    }

    @Test func tapIsTheLastInputBuffer() {
        // Aggregate on a device with inputs: [device input (2 ch), tap (2 ch)] → only the tap is rendered.
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        let input = Buffers(layout: [2, 2], frames: 64)
        input.fill(0) { _ in 0.9 }      // microphone — must not leak into the output
        input.fill(1) { _ in 0.1 }      // tap
        let output = Buffers(layout: [2], frames: 64)
        render(dsp, input, output)
        #expect(output.samples(0).allSatisfy { $0 == 0.1 })
    }

    @Test func nonInterleavedTapAndOutput() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_tap_non_interleaved(dsp, true)
        let input = Buffers(layout: [1, 1], frames: 32)
        input.fill(0) { _ in 0.2 }
        input.fill(1) { _ in -0.3 }
        let output = Buffers(layout: [1, 1], frames: 32)
        render(dsp, input, output)
        #expect(output.samples(0).allSatisfy { $0 == 0.2 })
        #expect(output.samples(1).allSatisfy { $0 == -0.3 })
    }

    @Test func monoOutputDeviceGetsTheAverage() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        let input = Buffers(layout: [2], frames: 16)
        input.fill(0) { i in i % 2 == 0 ? 0.4 : 0.2 }
        let output = Buffers(layout: [1], frames: 16)
        render(dsp, input, output)
        #expect(output.samples(0).allSatisfy { abs($0 - 0.3) < 1e-6 })
    }

    @Test func multichannelOutputUsesFirstTwoChannelsOnly() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        let input = Buffers(layout: [2], frames: 8)
        input.fill(0) { _ in 0.5 }
        let output = Buffers(layout: [4], frames: 8)
        render(dsp, input, output)
        let o = output.samples(0)
        for f in 0..<8 {
            #expect(o[f * 4] == 0.5 && o[f * 4 + 1] == 0.5 && o[f * 4 + 2] == 0 && o[f * 4 + 3] == 0)
        }
    }

    @Test func gainChangeIsSmoothedOverAbout15ms() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_gain(dsp, 0)
        let frames = 4_800   // 100 ms
        let input = Buffers(layout: [2], frames: frames)
        input.fill(0) { _ in 1 }
        let output = Buffers(layout: [2], frames: frames)
        render(dsp, input, output)
        let o = output.samples(0)
        // One-pole with τ = 15 ms: after τ (720 frames) the gain is at e⁻¹ ≈ 0.368; no step on the first sample.
        #expect(o[0] > 0.99)
        #expect(abs(o[720 * 2] - 0.368) < 0.01)
        #expect(o[(frames - 1) * 2] < 0.002)
        // Monotonic: no zipper steps back up.
        for f in 1..<frames { #expect(o[f * 2] <= o[(f - 1) * 2]) }
    }

    @Test func currentGainCanBeSetForAFadeIn() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_current_gain(dsp, 0)
        silens_dsp_set_gain(dsp, 0.5)
        let input = Buffers(layout: [2], frames: 48_000)
        input.fill(0) { _ in 1 }
        let output = Buffers(layout: [2], frames: 48_000)
        render(dsp, input, output)
        #expect(output.samples(0)[0] < 0.001)
        #expect(silens_dsp_current_gain(dsp) == 0.5)   // settled exactly
    }

    @Test func panAttenuatesTheOppositeSide() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_pan(dsp, 0.5)   // half right → left at 50 %
        let input = Buffers(layout: [2], frames: 4)
        input.fill(0) { _ in 0.8 }
        let output = Buffers(layout: [2], frames: 4)
        render(dsp, input, output)
        let o = output.samples(0)
        #expect(abs(o[0] - 0.4) < 1e-6)
        #expect(abs(o[1] - 0.8) < 1e-6)
    }

    @Test func boostIsSoftLimited() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_gain(dsp, 2)
        silens_dsp_set_current_gain(dsp, 2)
        let input = Buffers(layout: [2], frames: 64)
        input.fill(0) { i in i % 2 == 0 ? 0.9 : 0.2 }
        let output = Buffers(layout: [2], frames: 64)
        render(dsp, input, output)
        let o = output.samples(0)
        #expect(o.allSatisfy { abs($0) <= 1 })  // 1.8 would hard-clip; limited to full scale
        #expect(abs(o[0]) > 0.99)                // but still loud
        #expect(abs(o[1] - 0.4) < 1e-6)          // below the knee: untouched
    }

    @Test(arguments: [0.0, 0.5, 0.9, 1.0, 1.5, 4.0, -3.0])
    func softClipIsBoundedMonotonicAndOdd(x: Float) {
        let y = silens_dsp_soft_clip(x)
        #expect(abs(y) <= 1)
        #expect(silens_dsp_soft_clip(-x) == -y)
        #expect(silens_dsp_soft_clip(x + 0.01) >= y)
        if abs(x) <= 0.9 { #expect(y == x) }
    }

    @Test func signalDetectionDistinguishesDigitalSilence() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        let silent = Buffers(layout: [2], frames: 128)
        let output = Buffers(layout: [2], frames: 128)
        render(dsp, silent, output)
        #expect(!silens_dsp_take_signal_seen(dsp))   // permission denied looks like this

        let quiet = Buffers(layout: [2], frames: 128)
        quiet.fill(0) { i in i == 77 ? 1e-7 : 0 }
        render(dsp, quiet, output)
        #expect(silens_dsp_take_signal_seen(dsp))
        #expect(!silens_dsp_take_signal_seen(dsp))   // reset by the read
    }

    @Test func mismatchedFrameCountsRenderTheOverlapAndSilenceTheRest() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        let input = Buffers(layout: [2], frames: 100)
        input.fill(0) { _ in 0.5 }
        let output = Buffers(layout: [2], frames: 128)
        output.fill(0) { _ in 9 }   // stale garbage must be cleared
        render(dsp, input, output)
        let o = output.samples(0)
        #expect(o[0..<200].allSatisfy { $0 == 0.5 })
        #expect(o[200...].allSatisfy { $0 == 0 })
    }

    @Test func malformedBuffersAreIgnoredSafely() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_tap_non_interleaved(dsp, true)
        let input = Buffers(layout: [2], frames: 8)   // claims non-interleaved but only one buffer
        let output = Buffers(layout: [2], frames: 8)
        output.fill(0) { _ in 1 }
        render(dsp, input, output)
        #expect(output.samples(0).allSatisfy { $0 == 0 })

        let empty = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(empty.unsafeMutablePointer) }
        empty[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil)
        silens_dsp_render(dsp, empty.unsafePointer, output.list.unsafeMutablePointer)
    }

    @Test func parametersAreClampedAndNaNSafe() {
        let dsp = silens_dsp_create(48_000)
        defer { silens_dsp_destroy(dsp) }
        silens_dsp_set_gain(dsp, 10)
        silens_dsp_set_current_gain(dsp, .nan)
        let input = Buffers(layout: [2], frames: 48_000)
        input.fill(0) { _ in 0.1 }
        let output = Buffers(layout: [2], frames: 48_000)
        render(dsp, input, output)
        #expect(silens_dsp_current_gain(dsp) == 2)
        #expect(output.samples(0).allSatisfy { $0.isFinite })
    }
}
