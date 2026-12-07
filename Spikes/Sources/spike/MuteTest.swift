import CoreAudio
import Foundation

/// Phase 3 follow-up (2026-12-06): which way of creating a reader-less tap actually mutes the app?
/// Each variant is announced with `say`, holds 6 s, then the tap is destroyed and the app should be audible again.
func runMuteTest(target: String) throws {
    let matches = processObjects(matching: target, in: try listAudioProcesses())
    guard !matches.isEmpty else { log("no audio process for \(target) — start playback first"); exit(1) }
    let ids = matches.map(\.objectID)
    log("process objects: \(ids)")

    func speak(_ s: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = [s]
        try? p.run()
        p.waitUntilExit()
    }

    func makeTap(_ mute: CATapMuteBehavior) throws -> (AudioObjectID, CATapDescription) {
        let d = CATapDescription(stereoMixdownOfProcesses: ids)
        d.uuid = UUID()
        d.name = "Silens mute test"
        d.isPrivate = true
        d.muteBehavior = mute
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(d, &id), "AudioHardwareCreateProcessTap")
        return (id, d)
    }

    func setMute(_ tap: AudioObjectID, _ d: CATapDescription, _ m: CATapMuteBehavior) {
        d.muteBehavior = m
        var ref = d
        var a = addr(kAudioTapPropertyDescription)
        let s = AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), &ref)
        log("  set mute \(m.rawValue): status \(s)")
    }

    /// Runs an aggregate around the tap for `seconds` with a silent IOProc, then destroys it.
    func prime(_ tap: AudioObjectID, seconds: Double, beforeDestroy: () -> Void = {}) throws {
        let outUID = try deviceUID(try defaultOutputDevice())
        let tapUID = try getString(tap, addr(kAudioTapPropertyUID))
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Silens mute test",
            kAudioAggregateDeviceUIDKey: "cl.hint.Silens.spike." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg), "create aggregate")
        var proc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, _, _, out, _ in
            for b in UnsafeMutableAudioBufferListPointer(out) { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        }, "create IOProc")
        try check(AudioDeviceStart(agg, proc), "start")
        log("  aggregate running (silent replay)")
        Thread.sleep(forTimeInterval: seconds)
        beforeDestroy()
        AudioDeviceStop(agg, proc)
        AudioDeviceDestroyIOProcID(agg, proc!)
        AudioHardwareDestroyAggregateDevice(agg)
        log("  aggregate destroyed")
    }

    let variants: [(String, String, () throws -> AudioObjectID)] = [
        ("A", "created muted, nothing else (what Silens does now)", {
            try makeTap(.muted).0
        }),
        ("B", "created unmuted, then switched to muted", {
            let (t, d) = try makeTap(.unmuted)
            Thread.sleep(forTimeInterval: 0.2)
            setMute(t, d, .muted)
            return t
        }),
        ("C", "created muted, aggregate runs 0.5 s, then removed", {
            let (t, _) = try makeTap(.muted)
            try prime(t, seconds: 0.5)
            return t
        }),
        ("D", "muted-when-tapped inside an aggregate, switched to muted, aggregate removed (the path that worked)", {
            let (t, d) = try makeTap(.mutedWhenTapped)
            try prime(t, seconds: 0.5) { setMute(t, d, .muted) }
            return t
        }),
    ]

    for (name, what, make) in variants {
        speak("Variante \(name)")
        log("variant \(name): \(what)")
        let tap = try make()
        Thread.sleep(forTimeInterval: 6)
        AudioHardwareDestroyProcessTap(tap)
        log("  tap destroyed — music should be back")
        Thread.sleep(forTimeInterval: 3)
    }
    speak("Fin")
}
