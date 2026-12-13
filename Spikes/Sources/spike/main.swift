import AudioToolbox
import CoreAudio
import Foundation

let usage = """
Silens Phase 0 spikes

  spike list [--watch]          Audio process objects, owners, running-output flags (spikes 7, 10)
  spike devices                 Output devices, formats, latency properties (spike 2)
  spike tap <bundle-id|pid>     Tap an app (all its processes) and replay it with gain/pan (spikes 1–6, 10, 11)
        --gain <0…2>            default 0.5
        --pan <-1…1>            default 0
        --mute-only             muted tap, no aggregate/IOProc (tests "mute without aggregate")
        --no-drift              disable drift compensation (spike 11)
        --no-follow             don't rebuild when the default output changes (spike 3)
        --follow-helpers        re-scan every 250 ms and update the tap's process list in place (spike 10)
        --start hard|fade|handoff   how the replay takes over (click experiment)
        --exit hard|handoff         how the app's own audio is restored
        --schedule "5=g1,10=p-1"    timed gain/pan changes (r = rebuild)
        --seconds <n>           stop after n seconds (default: run until Ctrl-C / "q")
      While running, type:  g <gain>   p <pan>   r (force rebuild)   q
  spike probe [--seconds 3]     Audio-capture permission probe: global, non-muting tap (spike 12)
"""

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

var activeSession: TapSession?

func installSignalHandlers() {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { shutdown() }
        src.resume()
        signalSources.append(src)
    }
}
var signalSources: [DispatchSourceSignal] = []

var originalRate: (AudioObjectID, Double)?

func shutdown() -> Never {
    activeSession?.stop()
    if let (dev, rate) = originalRate {
        try? setValue(dev, addr(kAudioDevicePropertyNominalSampleRate), Float64(rate))
        log("restored \(deviceName(dev)) rate → \(Int(rate)) Hz")
    }
    log("bye")
    exit(0)
}

func startStatsTimer(_ s: TapSession) {
    var last = 0
    let t = DispatchSource.makeTimerSource(queue: .main)
    t.schedule(deadline: .now() + 1, repeating: 1)
    t.setEventHandler {
        let st = s.state
        let cb = st.pointee.callbacks
        log("in \(dBFS(st.pointee.inPeak)) dBFS  out \(dBFS(st.pointee.outPeak)) dBFS  gain \(String(format: "%.2f", st.pointee.targetGain))  callbacks/s \(cb - last)  overloads \(s.overloads)  frame-mismatch \(st.pointee.frameMismatches) (in \(st.pointee.lastInFrames)/out \(st.pointee.lastOutFrames))")
        last = cb
        st.pointee.inPeak = 0
        st.pointee.outPeak = 0
    }
    t.resume()
    timers.append(t)
}
var timers: [DispatchSourceTimer] = []

func readCommands(_ s: TapSession) {
    FileHandle.standardInput.readabilityHandler = { h in
        let data = h.availableData
        if data.isEmpty { h.readabilityHandler = nil; return }   // EOF (e.g. stdin is /dev/null) — stop, or this spins
        guard let line = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !line.isEmpty else { return }
        DispatchQueue.main.async {
            let parts = line.split(separator: " ")
            switch parts.first {
            case "g": if let v = parts.dropFirst().first.flatMap({ Float($0) }) { s.setGain(v); log("gain → \(v)") }
            case "p": if let v = parts.dropFirst().first.flatMap({ Float($0) }) { s.setPan(v); log("pan → \(v)") }
            case "r": s.rebuild(reason: "manual")
            case "q": shutdown()
            default: log("? \(line)")
            }
        }
    }
}

func runTap() throws {
    var opts = TapSession.Options()
    if let g = option("--gain").flatMap(Float.init) { opts.gain = g }
    if let p = option("--pan").flatMap(Float.init) { opts.pan = p }
    opts.muteOnly = flag("--mute-only")
    opts.driftCompensation = !flag("--no-drift")
    opts.followDefaultOutput = !flag("--no-follow")
    let followHelpers = flag("--follow-helpers")
    if let m = option("--start") { opts.startMode = m }
    if let m = option("--exit") { opts.exitMode = m }
    let seconds = option("--seconds").flatMap(Double.init)
    guard let target = args.first else { print(usage); exit(64) }

    var matches = processObjects(matching: target, in: try listAudioProcesses())
    if matches.isEmpty && followHelpers {
        log("waiting for an audio process belonging to \"\(target)\" (start playback in it)…")
        while matches.isEmpty {
            usleep(250_000)
            matches = processObjects(matching: target, in: try listAudioProcesses())
        }
    }
    guard !matches.isEmpty else {
        log("no audio process object for \"\(target)\" — is the app running and has it played audio since launch? Try `spike list`.")
        exit(1)
    }
    log("tapping \(matches.count) process object(s): " + matches.map { "\($0.objectID) (pid \($0.pid) \($0.bundleID))" }.joined(separator: ", "))

    let s = TapSession(processIDs: matches.map(\.objectID), options: opts)
    activeSession = s
    installSignalHandlers()
    try s.start()
    if !opts.muteOnly {
        startStatsTimer(s)
        readCommands(s)
    }
    if followHelpers {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler {
            guard let procs = try? listAudioProcesses() else { return }
            let ids = processObjects(matching: target, in: procs).map(\.objectID).sorted()
            if !ids.isEmpty { s.updateProcesses(ids) }
        }
        t.resume()
        timers.append(t)
    }
    // --schedule "5=g1.0,10=p-1,15=r" : at t seconds set gain (g), pan (p) or force a rebuild (r).
    if let schedule = option("--schedule") {
        for item in schedule.split(separator: ",") {
            let kv = item.split(separator: "=")
            guard kv.count == 2, let t = Double(kv[0]), let cmd = kv[1].first else { continue }
            let value = Float(kv[1].dropFirst())
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                switch cmd {
                case "g": if let v = value { s.setGain(v); log("▶ schedule: gain → \(v)") }
                case "p": if let v = value { s.setPan(v); log("▶ schedule: pan → \(v)") }
                case "r": s.rebuild(reason: "schedule")
                case "s":
                    // set the current output device's nominal sample rate (spike 4); restored on exit
                    if let v = value {
                        let dev = s.outputDevice
                        let ranges = (try? getArray(dev, addr(kAudioDevicePropertyAvailableNominalSampleRates), AudioValueRange())) ?? []
                        guard ranges.contains(where: { Double(v) >= $0.mMinimum && Double(v) <= $0.mMaximum }) else {
                            log("▶ schedule: \(Int(v)) Hz not supported by \(deviceName(dev)) (supports \(ranges.map { Int($0.mMinimum) })) — skipped")
                            return
                        }
                        if originalRate == nil { originalRate = (dev, nominalSampleRate(dev)) }
                        do { try setValue(dev, addr(kAudioDevicePropertyNominalSampleRate), Float64(v)); log("▶ schedule: \(deviceName(dev)) rate → \(Int(v)) Hz") }
                        catch { log("▶ schedule: rate change FAILED: \(error)") }
                    }
                default: break
                }
            }
        }
    }
    if let seconds { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { shutdown() } }
    log("running — type g/p/r/q + Enter, or Ctrl-C")
    dispatchMain()
}

func runProbe() throws {
    let seconds = option("--seconds").flatMap(Double.init) ?? 3
    var opts = TapSession.Options()
    opts.global = true
    opts.muteBehavior = .unmuted
    opts.followDefaultOutput = false
    let s = TapSession(processIDs: [], options: opts)
    s.state.pointee.processOutput = false
    activeSession = s
    do {
        try s.start()
    } catch {
        log("PROBE: tap/aggregate creation failed → \(error)")
        log("PROBE verdict: creation error (likely permission denied or unsupported)")
        exit(2)
    }
    var anyOutput = false
    var peak: Float = 0
    let t = DispatchSource.makeTimerSource(queue: .main)
    t.schedule(deadline: .now() + 0.25, repeating: 0.25)
    t.setEventHandler {
        if let procs = try? listAudioProcesses(), procs.contains(where: { $0.isRunningOutput && $0.pid != getpid() }) { anyOutput = true }
        peak = max(peak, s.state.pointee.inPeak)
    }
    t.resume()
    timers.append(t)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        let cb = s.state.pointee.callbacks
        log("PROBE: frames per callback in \(s.state.pointee.lastInFrames) / out \(s.state.pointee.lastOutFrames), mismatches \(s.state.pointee.frameMismatches)")
        log("PROBE: callbacks \(cb), input peak \(dBFS(peak)) dBFS, some other process running output: \(anyOutput)")
        let verdict: String
        if cb == 0 { verdict = "IOProc never ran" }
        else if peak > 0 { verdict = "GRANTED (non-silent audio captured)" }
        else if anyOutput { verdict = "LIKELY DENIED (digital silence while another process had output running)" }
        else { verdict = "UNKNOWN (silence, and nothing else was playing — play something and retry)" }
        log("PROBE verdict: \(verdict)")
        shutdown()
    }
    dispatchMain()
}

func runDevices() throws {
    let devs = try getArray(systemObject, addr(kAudioHardwarePropertyDevices), AudioObjectID(0))
    let def = try defaultOutputDevice()
    for d in devs where !streamFormats(d, scope: kAudioObjectPropertyScopeOutput).isEmpty {
        print("\(d == def ? "*" : " ") \(d) \(deviceName(d)) [\((try? deviceUID(d)) ?? "?")]")
        print("    format : \(streamFormats(d, scope: kAudioObjectPropertyScopeOutput).map(fmtDescription))")
        print("    latency: \(latency(d, scope: kAudioObjectPropertyScopeOutput))")
        let vmv = hasProp(d, addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput))
        let vol = hasProp(d, addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput))
        print("    volume : virtual-main \(vmv ? "yes" : "no"), main-element scalar \(vol ? "yes" : "no")")
    }
}

func runList() throws {
    let watch = flag("--watch")
    var previous: [AudioObjectID: AudioProc] = [:]
    func snapshot() {
        guard let procs = try? listAudioProcesses() else { return }
        let now = Dictionary(uniqueKeysWithValues: procs.map { ($0.objectID, $0) })
        if previous.isEmpty {
            printProcessTable(procs)
        } else {
            for (id, p) in now where previous[id] == nil {
                log("+ \(id) pid \(p.pid) \(p.bundleID) owner \(p.owner?.name ?? "-") (\(p.owner?.via ?? "-")) out=\(p.isRunningOutput)")
            }
            for (id, p) in previous where now[id] == nil { log("- \(id) pid \(p.pid) \(p.bundleID)") }
            for (id, p) in now {
                if let old = previous[id], old.isRunningOutput != p.isRunningOutput {
                    log("\(p.isRunningOutput ? "▶" : "■") \(id) pid \(p.pid) \(p.bundleID.isEmpty ? executablePath(p.pid) : p.bundleID) owner \(p.owner?.name ?? "-")")
                }
            }
        }
        previous = now
    }
    snapshot()
    guard watch else { return }
    log("watching (250 ms poll) — Ctrl-C to stop")
    let t = DispatchSource.makeTimerSource(queue: .main)
    t.schedule(deadline: .now() + 0.25, repeating: 0.25)
    t.setEventHandler { snapshot() }
    t.resume()
    timers.append(t)
    installSignalHandlers()
    dispatchMain()
}

do {
    switch args.isEmpty ? "" : args.removeFirst() {
    case "list": try runList()
    case "devices": try runDevices()
    case "tap": try runTap()
    case "probe": try runProbe()
    case "mutetest": try runMuteTest(target: CommandLine.arguments.dropFirst(2).first ?? "")
    case "poptest": try runPopTest(target: CommandLine.arguments.dropFirst(2).first ?? "")
    default: print(usage)
    }
} catch {
    log("error: \(error)")
    activeSession?.stop()
    exit(1)
}
