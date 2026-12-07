import CoreAudio
import Foundation

/// State shared with the real-time IOProc. Preallocated; the IOProc only reads/writes plain fields.
/// (Spike shortcut: plain Float fields instead of atomics. Benign races on aligned 32-bit values.)
struct RTState {
    var targetGain: Float = 1
    var currentGain: Float = 1
    var panL: Float = 1
    var panR: Float = 1
    var processOutput = true     // false = probe mode: read input only, output silence
    var tapNonInterleaved = false
    var inPeak: Float = 0
    var outPeak: Float = 0
    var callbacks: Int = 0
    var frameMismatches: Int = 0
    var lastInFrames: Int = 0
    var lastOutFrames: Int = 0
    var smoothK: Float = 0.0014   // one-pole gain smoothing per sample (~15 ms); set from the device rate
}

/// Spikes 1–4, 6, 10, 11: tap one app (all its processes), route it through a private aggregate, apply gain/pan.
final class TapSession {
    struct Options {
        var gain: Float = 0.5
        var pan: Float = 0
        var muteOnly = false
        var driftCompensation = true
        var followDefaultOutput = true
        var muteBehavior: CATapMuteBehavior = .mutedWhenTapped
        var global = false   // probe: global tap excluding nothing
        /// hard: muted tap, replay starts from unity. fade: replay fades in from silence.
        /// handoff: tap starts unmuted with replay at 0, then mute + fade in together.
        var startMode = "hard"
        /// hard: tear down immediately. handoff: unmute the tap + fade replay out together, then tear down.
        var exitMode = "hard"
    }

    let options: Options
    let state = UnsafeMutablePointer<RTState>.allocate(capacity: 1)
    private(set) var processIDs: [AudioObjectID]
    private var desc: CATapDescription!
    private(set) var tapID = AudioObjectID(kAudioObjectUnknown)
    private(set) var aggID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private(set) var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private(set) var overloads = 0
    private var builtRate: Double = 0
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var deviceListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init(processIDs: [AudioObjectID], options: Options) {
        self.processIDs = processIDs
        self.options = options
        state.initialize(to: RTState())
        setGain(options.gain)
        setPan(options.pan)
    }

    deinit { state.deallocate() }

    func setGain(_ g: Float) { state.pointee.targetGain = max(0, min(g, 2)) }
    func setPan(_ p: Float) {
        let p = max(-1, min(p, 1))
        state.pointee.panL = p <= 0 ? 1 : 1 - p
        state.pointee.panR = p >= 0 ? 1 : 1 + p
    }

    // MARK: Lifecycle

    func start() throws {
        if options.startMode == "fade" || options.startMode == "handoff" { state.pointee.currentGain = 0 }
        let target = state.pointee.targetGain
        if options.startMode == "handoff" { state.pointee.targetGain = 0 }
        try createTap(mute: options.startMode == "handoff" ? .unmuted : options.muteBehavior)
        if options.muteOnly {
            log("mute-only: tap created, no aggregate / IOProc")
            return
        }
        try buildAggregate()
        if options.startMode == "handoff" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                updateMute(.mutedWhenTapped)
                state.pointee.targetGain = target
                log("handoff: tap muted + replay fading in")
            }
        }
        if options.followDefaultOutput {
            addListener(systemObject, addr(kAudioHardwarePropertyDefaultOutputDevice), device: false) { [weak self] in
                self?.rebuild(reason: "default output changed")
            }
        }
    }

    func stop() {
        removeListeners(&listeners)
        if options.exitMode == "handoff", aggID != kAudioObjectUnknown {
            updateMute(.unmuted)
            state.pointee.targetGain = 0
            usleep(120_000)   // let the replay fade out while the app's own audio returns
            log("handoff: tap unmuted + replay faded out")
        }
        teardownAggregate()
        if tapID != kAudioObjectUnknown {
            let s = AudioHardwareDestroyProcessTap(tapID)
            log("tap destroyed (\(s))")
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func createTap(mute: CATapMuteBehavior) throws {
        let d: CATapDescription
        if options.global {
            d = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        } else {
            d = CATapDescription(stereoMixdownOfProcesses: processIDs)
        }
        d.uuid = UUID()
        d.name = "Silens spike tap"
        d.muteBehavior = mute
        d.isPrivate = true
        desc = d
        var id = AudioObjectID(kAudioObjectUnknown)
        let t0 = DispatchTime.now()
        try check(AudioHardwareCreateProcessTap(d, &id), "AudioHardwareCreateProcessTap")
        tapID = id
        let fmt = try getValue(tapID, addr(kAudioTapPropertyFormat), AudioStreamBasicDescription())
        state.pointee.tapNonInterleaved = fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        log("tap \(tapID) created in \(ms(since: t0)) ms — format: \(fmtDescription(fmt))")
    }

    private func buildAggregate() throws {
        let t0 = DispatchTime.now()
        outputDevice = try defaultOutputDevice()
        let outUID = try deviceUID(outputDevice)
        let tapUID = try getString(tapID, addr(kAudioTapPropertyUID))

        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Silens Spike",
            kAudioAggregateDeviceUIDKey: "cl.hint.Silens.spike." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceClockDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: options.driftCompensation,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg), "AudioHardwareCreateAggregateDevice")
        aggID = agg

        let outFormats = streamFormats(aggID, scope: kAudioObjectPropertyScopeOutput)
        let inFormats = streamFormats(aggID, scope: kAudioObjectPropertyScopeInput)
        if let f = outFormats.first, f.mFormatFlags & kAudioFormatFlagIsFloat == 0 || f.mBitsPerChannel != 32 {
            throw CAError(status: -1, what: "aggregate output is not Float32 (\(fmtDescription(f)))")
        }

        let rate = Float(nominalSampleRate(aggID) > 0 ? nominalSampleRate(aggID) : 48000)
        state.pointee.smoothK = 1 - expf(-1 / (0.015 * rate))
        let st = state
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { _, inData, _, outData, _ in
            render(st, inData, outData)
        }, "AudioDeviceCreateIOProcIDWithBlock")
        ioProc = procID
        try check(AudioDeviceStart(aggID, procID), "AudioDeviceStart")

        addListener(aggID, addr(kAudioDeviceProcessorOverload), device: true) { [weak self] in self?.overloads += 1 }
        builtRate = nominalSampleRate(outputDevice)
        addListener(outputDevice, addr(kAudioDevicePropertyNominalSampleRate), device: true) { [weak self] in
            guard let self else { return }
            let now = nominalSampleRate(self.outputDevice)
            // Coalesce duplicate notifications: rebuild only if the rate really differs from what we built for.
            guard now != self.builtRate else { log("rate notification ignored (still \(Int(now)) Hz)"); return }
            self.rebuild(reason: "output sample rate changed \(Int(self.builtRate)) → \(Int(now)) Hz")
        }

        log("aggregate \(aggID) on \"\(deviceName(outputDevice))\" started in \(ms(since: t0)) ms, drift comp \(options.driftCompensation ? "on" : "off")")
        log("  aggregate in : \(inFormats.map(fmtDescription))")
        log("  aggregate out: \(outFormats.map(fmtDescription))")
        reportLatency()
    }

    private func teardownAggregate() {
        removeListeners(&deviceListeners)
        guard aggID != kAudioObjectUnknown else { return }
        if let p = ioProc {
            AudioDeviceStop(aggID, p)
            AudioDeviceDestroyIOProcID(aggID, p)
        }
        ioProc = nil
        AudioHardwareDestroyAggregateDevice(aggID)
        aggID = AudioObjectID(kAudioObjectUnknown)
    }

    func rebuild(reason: String) {
        let t0 = DispatchTime.now()
        log("rebuild: \(reason)")
        teardownAggregate()
        do {
            try buildAggregate()
            log("rebuild done in \(ms(since: t0)) ms")
        } catch {
            log("rebuild FAILED: \(error)")
        }
    }

    /// Spike 10: change which processes the tap covers, without rebuilding anything.
    func updateProcesses(_ ids: [AudioObjectID]) {
        guard ids != processIDs, let d = desc else { return }
        let t0 = DispatchTime.now()
        d.processes = ids
        var ref = d
        var a = addr(kAudioTapPropertyDescription)
        let s = AudioObjectSetPropertyData(tapID, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), &ref)
        log("tap process list \(processIDs) → \(ids): status \(s) in \(ms(since: t0)) ms")
        if s == noErr { processIDs = ids }
    }

    /// Change the tap's mute behavior in place (start/exit handoff experiment).
    func updateMute(_ m: CATapMuteBehavior) {
        guard let d = desc else { return }
        d.muteBehavior = m
        var ref = d
        var a = addr(kAudioTapPropertyDescription)
        let s = AudioObjectSetPropertyData(tapID, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), &ref)
        log("tap mute behavior → \(m.rawValue): status \(s)")
    }

    private func reportLatency() {
        let out = latency(outputDevice, scope: kAudioObjectPropertyScopeOutput)
        let aggIn = latency(aggID, scope: kAudioObjectPropertyScopeInput)
        let aggOut = latency(aggID, scope: kAudioObjectPropertyScopeOutput)
        log("latency (spike 2, from properties — confirm with a loopback measurement):")
        log("  untapped path, output device : \(out)")
        log("  tapped path, aggregate input : \(aggIn)")
        log("  tapped path, aggregate output: \(aggOut)")
        log(String(format: "  estimated added latency ≈ aggregate input total = %.1f ms", aggIn.ms))
    }

    // MARK: Listeners

    private func addListener(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, device: Bool, _ fn: @escaping () -> Void) {
        var a = a
        let block: AudioObjectPropertyListenerBlock = { _, _ in fn() }
        guard AudioObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, block) == noErr else { return }
        if device { deviceListeners.append((obj, a, block)) } else { listeners.append((obj, a, block)) }
    }

    private func removeListeners(_ list: inout [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]) {
        for (obj, a, block) in list {
            var a = a
            AudioObjectRemovePropertyListenerBlock(obj, &a, DispatchQueue.main, block)
        }
        list.removeAll()
    }
}

// MARK: Real-time render (no allocation, no locks, no ObjC, no logging)

@inline(__always) private func softClip(_ x: Float) -> Float {
    let knee: Float = 0.9
    let a = abs(x)
    if a <= knee { return x }
    let y = knee + (1 - knee) * tanhf((a - knee) / (1 - knee))
    return x < 0 ? -y : y
}

private func render(_ st: UnsafeMutablePointer<RTState>,
                    _ inData: UnsafePointer<AudioBufferList>,
                    _ outData: UnsafeMutablePointer<AudioBufferList>) {
    st.pointee.callbacks &+= 1
    let inABL = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
    let outABL = UnsafeMutableAudioBufferListPointer(outData)

    // Tap buffers are the last input buffer(s): 1 interleaved stereo buffer or 2 mono buffers.
    let nonInter = st.pointee.tapNonInterleaved
    let tapBufCount = nonInter ? 2 : 1
    guard inABL.count >= tapBufCount, outABL.count >= 1 else { return }
    let firstTap = inABL.count - tapBufCount
    let inL: UnsafeMutablePointer<Float>?
    let inR: UnsafeMutablePointer<Float>?
    let inStride: Int
    let inFrames: Int
    if nonInter {
        inL = inABL[firstTap].mData?.assumingMemoryBound(to: Float.self)
        inR = inABL[firstTap + 1].mData?.assumingMemoryBound(to: Float.self)
        inStride = 1
        inFrames = Int(inABL[firstTap].mDataByteSize) / 4
    } else {
        let p = inABL[firstTap].mData?.assumingMemoryBound(to: Float.self)
        inL = p
        inR = p.map { $0 + 1 }
        inStride = Int(max(inABL[firstTap].mNumberChannels, 1))
        inFrames = Int(inABL[firstTap].mDataByteSize) / 4 / inStride
    }

    // Output: first buffer (interleaved, n ch) or first two buffers (non-interleaved).
    let outNonInter = outABL.count >= 2 && outABL[0].mNumberChannels == 1
    let outStride = outNonInter ? 1 : Int(max(outABL[0].mNumberChannels, 1))
    let outFrames = Int(outABL[0].mDataByteSize) / 4 / outStride
    for b in outABL { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }

    guard let l = inL, let r = inR else { return }
    st.pointee.lastInFrames = inFrames
    st.pointee.lastOutFrames = outFrames
    var inPeak = st.pointee.inPeak
    let frames = min(inFrames, outFrames)
    if inFrames != outFrames { st.pointee.frameMismatches &+= 1 }
    for i in 0..<frames {
        inPeak = max(inPeak, abs(l[i * inStride]), abs(r[i * inStride]))
    }
    st.pointee.inPeak = inPeak
    guard st.pointee.processOutput, frames > 0 else { return }

    var g = st.pointee.currentGain
    let g1 = st.pointee.targetGain
    let k = st.pointee.smoothK
    let pl = st.pointee.panL, pr = st.pointee.panR
    let boost = max(g, g1) > 1
    var outPeak = st.pointee.outPeak
    let o0 = outABL[0].mData!.assumingMemoryBound(to: Float.self)
    let o1 = outNonInter ? outABL[1].mData!.assumingMemoryBound(to: Float.self) : o0 + 1
    for i in 0..<frames {
        g += (g1 - g) * k
        var yl = l[i * inStride] * g * pl
        var yr = r[i * inStride] * g * pr
        if boost { yl = softClip(yl); yr = softClip(yr) }
        if outStride >= 2 || outNonInter {
            o0[i * outStride] = yl
            o1[i * outStride] = yr
        } else {
            o0[i] = 0.5 * (yl + yr)   // mono output device (e.g. Bluetooth headset/HFP mode)
        }
        outPeak = max(outPeak, abs(yl), abs(yr))
    }
    st.pointee.currentGain = abs(g1 - g) < 1e-5 ? g1 : g
    st.pointee.outPeak = outPeak
}

// MARK: Helpers

func ms(since t0: DispatchTime) -> String {
    String(format: "%.1f", Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e6)
}

let startTime = Date()
func log(_ s: String) {
    print(String(format: "[%7.2f] ", Date().timeIntervalSince(startTime)) + s)
    fflush(stdout)
}
