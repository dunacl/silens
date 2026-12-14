import AudioHAL
import CoreAudio
import Foundation
import OSLog
import SilensDSP

/// `log stream --predicate 'subsystem == "cl.hint.Silens"'` — what the soak test summarises — and the in-app log window.
let engineLog = EngineLog(category: "TapEngine")

/// A failed Core Audio create/start call.
public struct TapError: Error, Sendable, Equatable, CustomStringConvertible {
    public let operation: String
    public let status: OSStatus

    public var description: String { "\(operation) failed: \(status) \(FourCC(UInt32(bitPattern: status)))" }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws(TapError) {
    if status != noErr { throw TapError(operation: operation(), status: status) }
}

/// UID prefix of everything Silens creates; `OutputDevices` hides devices with it.
let silensUIDPrefix = "cl.hint.Silens.tap."

/// A private process tap over a set of process objects. Confined to the engine's queue.
final class ProcessTap {
    let id: AudioObjectID
    let uid: String
    /// Tap stream layout (decides how the kernel reads the tap buffers).
    let nonInterleaved: Bool
    private let tapDescription: CATapDescription
    private(set) var processes: [AudioObjectID]
    private(set) var mute: CATapMuteBehavior
    /// Bundle IDs of the tapped processes (macOS 26+): with process restore on, a relaunched app rejoins the tap
    /// by itself — no loud gap while Silens notices it (a known limitation on macOS 15).
    private(set) var bundleIDs: Set<String>

    /// - Parameter mute: `.unmuted` (handoff start), `.mutedWhenTapped` (with an aggregate reading the tap: if Silens
    ///   stops reading — hang, crash — the app is heard again), or `.muted` (mute-only, no reader). Verified by ear
    ///   2026-12-06: `.mutedWhenTapped` without a reader does **not** mute.
    init(processes: [AudioObjectID], mute: CATapMuteBehavior) throws(TapError) {
        let d = CATapDescription(stereoMixdownOfProcesses: processes)
        d.uuid = UUID()
        d.name = "Silens"
        d.isPrivate = true
        d.muteBehavior = mute
        let bundleIDs = Self.bundleIDs(of: processes)
        if #available(macOS 26, *), !bundleIDs.isEmpty {
            d.bundleIDs = bundleIDs.sorted()
            d.isProcessRestoreEnabled = true
        }
        var tapID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(d, &tapID), "AudioHardwareCreateProcessTap")
        let object = AudioObject(id: tapID)
        do {
            uid = try object.readString(.global(kAudioTapPropertyUID))
            let format = try object.read(.global(kAudioTapPropertyFormat), as: AudioStreamBasicDescription.self)
            nonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        } catch {
            AudioHardwareDestroyProcessTap(tapID)
            throw TapError(operation: "read tap properties", status: error.status)
        }
        id = tapID
        tapDescription = d
        self.processes = processes
        self.mute = mute
        self.bundleIDs = bundleIDs
    }

    /// True if the tap follows its app across relaunches (macOS 26+, app has a bundle ID).
    var restoresProcesses: Bool {
        if #available(macOS 26, *) { return !bundleIDs.isEmpty }
        return false
    }

    static func bundleIDs(of processes: [AudioObjectID]) -> Set<String> {
        Set(processes.compactMap { try? AudioObject(id: $0).bundleID() }.filter { !$0.isEmpty })
    }

    /// Changes which processes the tap covers, in place (spike 10: ~4 ms, no rebuild, no gap).
    func update(processes: [AudioObjectID]) throws(TapError) {
        guard processes != self.processes else { return }
        tapDescription.processes = processes
        if #available(macOS 26, *) {
            let merged = bundleIDs.union(Self.bundleIDs(of: processes))
            if merged != bundleIDs {
                tapDescription.bundleIDs = merged.sorted()
                tapDescription.isProcessRestoreEnabled = true
                bundleIDs = merged
            }
        }
        try writeDescription("update tap processes")
        self.processes = processes
    }

    /// Changes how the app's own output is muted, in place (handoff, spike 1).
    func setMute(_ mute: CATapMuteBehavior) throws(TapError) {
        guard mute != self.mute else { return }
        tapDescription.muteBehavior = mute
        try writeDescription("set tap mute")
        self.mute = mute
    }

    private func writeDescription(_ what: String) throws(TapError) {
        var address = PropertyAddress.global(kAudioTapPropertyDescription).raw
        var ref = tapDescription
        let status = withUnsafeMutablePointer(to: &ref) { p in
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), p)
        }
        try check(status, what)
    }

    func destroy() {
        AudioHardwareDestroyProcessTap(id)
    }
}

/// The DSP state pointer, handed to the IOProc block. The kernel's state is only touched through atomics.
struct DSPHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

/// A private aggregate device: the output device (main + clock) plus one tap, with an IOProc running the kernel.
final class TapAggregate {
    let id: AudioObjectID
    let outputDeviceID: AudioObjectID
    let sampleRate: Double
    private var ioProc: AudioDeviceIOProcID?
    /// Overloads (logged) and abnormal IO stops (logged, reported to the engine), removed in `destroy`.
    private var listeners: [(AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []
    private static let listenerQueue = DispatchQueue(label: "cl.hint.Silens.TapEngine.overloads", qos: .utility)

    /// Creates, configures and starts. The first start in a session can block on the permission prompt.
    /// `onIOStopped`: the aggregate's IO stopped abnormally (device reset or gone, e.g. around sleep); called on a
    /// utility queue.
    init(output: AudioObject, tap: ProcessTap, dsp: DSPHandle,
         onIOStopped: @escaping @Sendable () -> Void = {}) throws(TapError) {
        let outputUID: String
        do { outputUID = try output.deviceUID() } catch { throw TapError(operation: "read output UID", status: error.status) }

        let description = Self.description(outputUID: outputUID, tapUID: tap.uid)
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
                  "AudioHardwareCreateAggregateDevice")
        id = aggregateID
        outputDeviceID = output.id
        let aggregate = AudioObject(id: aggregateID)
        sampleRate = (try? aggregate.nominalSampleRate()) ?? 48_000

        do {
            // The kernel writes Float32; anything else would be noise.
            for stream in try aggregate.streams(.output) {
                let f = try stream.read(.global(kAudioStreamPropertyVirtualFormat), as: AudioStreamBasicDescription.self)
                guard f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32 else {
                    throw TapError(operation: "aggregate output is not Float32", status: -1)
                }
            }
            silens_dsp_set_sample_rate(dsp.pointer, sampleRate)
            silens_dsp_set_tap_non_interleaved(dsp.pointer, tap.nonInterleaved)

            var procID: AudioDeviceIOProcID?
            try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, _, output, _ in
                silens_dsp_render(dsp.pointer, input, output)
            }, "AudioDeviceCreateIOProcIDWithBlock")
            ioProc = procID
            try check(AudioDeviceStart(aggregateID, procID), "AudioDeviceStart")
            // Overloads = the IO thread missed a deadline (an audible glitch). Logged for the soak test.
            let deviceName = (try? output.name()) ?? "?"
            let aggregate = aggregateID
            listen(kAudioDeviceProcessorOverload) { engineLog.error("IO overload on aggregate \(aggregate) (\(deviceName))") }
            listen(kAudioDevicePropertyIOStoppedAbnormally) {
                engineLog.error("IO stopped abnormally on aggregate \(aggregate) (\(deviceName))")
                onIOStopped()
            }
            engineLog.info("aggregate \(aggregateID) started on \(deviceName) at \(self.sampleRate) Hz")
        } catch let error as TapError {
            destroy()
            throw error
        } catch {
            destroy()
            throw TapError(operation: "configure aggregate", status: (error as? HALError)?.status ?? -1)
        }
    }

    /// The aggregate's layout: the output device (main sub-device and clock) plus the tap as its **last** input.
    /// Shared with the hardware tests, which check that the tap really arrives last on devices with inputs.
    static func description(outputUID: String, tapUID: String) -> [String: Any] {
        [
            kAudioAggregateDeviceNameKey: "Silens",
            kAudioAggregateDeviceUIDKey: silensUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceClockDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true,   // always on (spike 11 decision)
            ]],
        ]
    }

    /// Stops and destroys the IOProc **before** the aggregate (and before the DSP state is freed).
    private func listen(_ selector: AudioObjectPropertySelector, _ action: @escaping @Sendable () -> Void) {
        let listener: AudioObjectPropertyListenerBlock = { _, _ in action() }
        var address = PropertyAddress.global(selector).raw
        if AudioObjectAddPropertyListenerBlock(id, &address, Self.listenerQueue, listener) == noErr {
            listeners.append((selector, listener))
        }
    }

    func destroy() {
        for (selector, listener) in listeners {
            var address = PropertyAddress.global(selector).raw
            AudioObjectRemovePropertyListenerBlock(id, &address, Self.listenerQueue, listener)
        }
        listeners.removeAll()
        if let ioProc {
            AudioDeviceStop(id, ioProc)
            AudioDeviceDestroyIOProcID(id, ioProc)
            self.ioProc = nil
        }
        AudioHardwareDestroyAggregateDevice(id)
    }
}

enum DeviceLookup {
    /// The output device an app plays to: the first output device its processes use (not one of ours),
    /// else the system default. Design: each app's aggregate uses the device that app plays to (spike 11).
    static func outputDevice(for processes: [AudioObjectID]) -> AudioObject? {
        playingDevice(for: processes) ?? (try? AudioObject.system.defaultOutputDevice())
    }

    /// The first output device the processes play to (not one of ours); nil while they play nowhere.
    static func playingDevice(for processes: [AudioObjectID]) -> AudioObject? {
        for p in processes {
            guard let devices = try? AudioObject(id: p).readArray(.output(kAudioProcessPropertyDevices), of: AudioObjectID.self)
            else { continue }
            for d in devices {
                let device = AudioObject(id: d)
                guard let uid = try? device.deviceUID(), !uid.hasPrefix(silensUIDPrefix),
                      (try? device.hasOutput()) == true else { continue }
                return device
            }
        }
        return nil
    }

    static func isRunningOutput(_ processes: [AudioObjectID]) -> Bool {
        processes.contains { (try? AudioObject(id: $0).isRunningOutput()) == true }
    }
}
