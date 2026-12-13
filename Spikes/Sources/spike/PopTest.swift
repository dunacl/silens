import CoreAudio
import Foundation

/// Phase 3 follow-up (2026-12-13): a dry pop on every mute and unmute of an adjusted app (AIR 192 4).
/// The app stays muted throughout and the replay is silent, so any pop comes from the step being isolated.
/// Each variant is announced with `say`, then repeats its step 3 times (a beep-free terminal log marks each one).
func runPopTest(target: String) throws {
    let matches = processObjects(matching: target, in: try listAudioProcesses())
    guard !matches.isEmpty else { log("no audio process for \(target) — start playback first"); exit(1) }
    let ids = matches.map(\.objectID)
    let outUID = try deviceUID(try defaultOutputDevice())
    log("process objects: \(ids); output \(deviceName(try defaultOutputDevice()))")

    func speak(_ s: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = [s]
        try? p.run()
        p.waitUntilExit()
    }

    final class Tap {
        let id: AudioObjectID
        let description: CATapDescription
        init(_ ids: [AudioObjectID], _ mute: CATapMuteBehavior) throws {
            description = CATapDescription(stereoMixdownOfProcesses: ids)
            description.uuid = UUID()
            description.name = "Silens pop test"
            description.isPrivate = true
            description.muteBehavior = mute
            var id = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateProcessTap(description, &id), "AudioHardwareCreateProcessTap")
            self.id = id
        }
        func setMute(_ m: CATapMuteBehavior) {
            description.muteBehavior = m
            var ref = description
            var a = addr(kAudioTapPropertyDescription)
            let s = AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), &ref)
            log("    set mute \(m == .muted ? "muted" : m == .mutedWhenTapped ? "mutedWhenTapped" : "unmuted") (\(s))")
        }
        deinit { AudioHardwareDestroyProcessTap(id) }
    }

    /// Same layout as Silens (output device main + clock, tap with drift compensation), silent IOProc.
    final class Aggregate {
        let id: AudioObjectID
        var proc: AudioDeviceIOProcID?
        init(outUID: String, tap: Tap) throws {
            let tapUID = try getString(tap.id, addr(kAudioTapPropertyUID))
            let dict: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Silens pop test",
                kAudioAggregateDeviceUIDKey: "cl.hint.Silens.spike." + UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outUID,
                kAudioAggregateDeviceClockDeviceKey: outUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
            ]
            var agg = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg), "create aggregate")
            id = agg
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, _, _, out, _ in
                for b in UnsafeMutableAudioBufferListPointer(out) { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
            }, "create IOProc")
            try check(AudioDeviceStart(agg, proc), "start")
            log("    aggregate started")
        }
        deinit {
            AudioDeviceStop(id, proc)
            AudioDeviceDestroyIOProcID(id, proc!)
            AudioHardwareDestroyAggregateDevice(id)
            log("    aggregate destroyed")
        }
    }

    func pause() { Thread.sleep(forTimeInterval: 2) }

    /// A muted tap that holds without a reader (primed: run inside an aggregate once).
    func primedMutedTap() throws -> Tap {
        let tap = try Tap(ids, .mutedWhenTapped)
        var agg: Aggregate? = try Aggregate(outUID: outUID, tap: tap)
        Thread.sleep(forTimeInterval: 0.3)
        tap.setMute(.muted)
        Thread.sleep(forTimeInterval: 0.2)
        agg = nil
        _ = agg
        return tap
    }

    let variants: [(String, String, () throws -> Void)] = [
        ("1", "aggregate created and destroyed, no mute changes", {
            let tap = try primedMutedTap()
            pause()
            for i in 1...3 {
                log("  \(i): create"); var agg: Aggregate? = try Aggregate(outUID: outUID, tap: tap); pause()
                log("  \(i): destroy"); agg = nil; _ = agg; pause()
            }
        }),
        ("2", "mute setting switched, aggregate kept running", {
            let tap = try Tap(ids, .mutedWhenTapped)
            let agg = try Aggregate(outUID: outUID, tap: tap)
            pause()
            for i in 1...3 {
                log("  \(i): → muted"); tap.setMute(.muted); pause()
                log("  \(i): → mutedWhenTapped"); tap.setMute(.mutedWhenTapped); pause()
            }
            _ = agg
        }),
        ("3", "what Silens does now: switch and destroy at once; create and switch at once", {
            let tap = try Tap(ids, .mutedWhenTapped)
            var agg: Aggregate? = try Aggregate(outUID: outUID, tap: tap)
            pause()
            for i in 1...3 {
                log("  \(i): mute"); tap.setMute(.muted); agg = nil; pause()
                log("  \(i): unmute"); agg = try Aggregate(outUID: outUID, tap: tap); tap.setMute(.mutedWhenTapped); pause()
            }
            _ = agg
        }),
        ("4", "same, with 100 ms between the switch and the aggregate change", {
            let tap = try Tap(ids, .mutedWhenTapped)
            var agg: Aggregate? = try Aggregate(outUID: outUID, tap: tap)
            pause()
            for i in 1...3 {
                log("  \(i): mute"); tap.setMute(.muted); Thread.sleep(forTimeInterval: 0.1); agg = nil; pause()
                log("  \(i): unmute"); agg = try Aggregate(outUID: outUID, tap: tap)
                Thread.sleep(forTimeInterval: 0.1); tap.setMute(.mutedWhenTapped); pause()
            }
            _ = agg
        }),
    ]

    let only = CommandLine.arguments.dropFirst(3).first
    for (name, what, run) in variants where only == nil || only == name {
        speak("Variant \(name)")
        log("variant \(name): \(what)")
        try run()
        log("  tap destroyed — the app is audible again")
        Thread.sleep(forTimeInterval: 3)
    }
    speak("Done")
}
