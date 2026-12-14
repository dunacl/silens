import AudioHAL
import CoreAudio
import Testing
@testable import OutputDevices

private func raw(_ id: UInt32, _ name: String, uid: String? = nil, transport: UInt32 = kAudioDeviceTransportTypeUSB,
                 outputs: Int = 1, canBeDefault: Bool = true, hidden: Bool = false, volume: Bool = true) -> RawDevice {
    RawDevice(id: id, uid: uid ?? "uid-\(id)", name: name, transportRaw: transport, outputStreamCount: outputs,
              canBeDefault: canBeDefault, isHidden: hidden, hasSettableVolume: volume)
}

@Suite("Device filtering")
struct DeviceFilterTests {
    @Test func listsOnlySelectableOutputDevices() {
        let devices = DeviceFilter.outputDevices(from: [
            raw(1, "Speakers", transport: kAudioDeviceTransportTypeBuiltIn),
            raw(2, "Mic only", outputs: 0),
            raw(3, "Not default-able", canBeDefault: false),
            raw(4, "Hidden", hidden: true),
            raw(5, "Silens tap", uid: "cl.hint.Silens.tap.ABC", transport: kAudioDeviceTransportTypeAggregate),
        ])
        #expect(devices.map(\.id) == [1])
    }

    @Test func sortedByNameCaseInsensitively() {
        let names = DeviceFilter.outputDevices(from: [raw(1, "zeta"), raw(2, "Alpha"), raw(3, "beta")]).map(\.name)
        #expect(names == ["Alpha", "beta", "zeta"])
    }

    @Test func keepsVolumeCapability() {
        // Phase 0: DisplayPort and the AIR 192 had no settable volume → slider hidden.
        let d = DeviceFilter.outputDevices(from: [raw(1, "Monitor", transport: kAudioDeviceTransportTypeDisplayPort, volume: false)])
        #expect(d.first?.hasSettableVolume == false)
        #expect(d.first?.transport == .displayPort)
    }
}

@Suite("Transport")
struct TransportTests {
    @Test(arguments: [
        (kAudioDeviceTransportTypeBuiltIn, Transport.builtIn),
        (kAudioDeviceTransportTypeBluetooth, .bluetooth),
        (kAudioDeviceTransportTypeBluetoothLE, .bluetoothLE),
        (kAudioDeviceTransportTypeUSB, .usb),
        (kAudioDeviceTransportTypeHDMI, .hdmi),
        (kAudioDeviceTransportTypeDisplayPort, .displayPort),
        (kAudioDeviceTransportTypeAirPlay, .airPlay),
        (kAudioDeviceTransportTypeAggregate, .aggregate),
        (UInt32(0x1234_5678), .unknown),
    ])
    func mapsRawTransport(raw: UInt32, expected: Transport) {
        #expect(Transport(rawValue: raw) == expected)
    }

    @Test func everyTransportHasASymbol() {
        let all: [Transport] = [.builtIn, .usb, .bluetooth, .bluetoothLE, .hdmi, .displayPort, .airPlay, .thunderbolt,
                                .pci, .fireWire, .aggregate, .virtual, .unknown]
        #expect(all.allSatisfy { !$0.symbolName.isEmpty })
    }
}

@Suite("Snapshot")
struct SnapshotTests {
    @Test func defaultDeviceLookup() {
        let devices = DeviceFilter.outputDevices(from: [raw(1, "A"), raw(2, "B")])
        #expect(DeviceSnapshot(devices: devices, defaultDeviceID: 2).defaultDevice?.name == "B")
        #expect(DeviceSnapshot(devices: devices, defaultDeviceID: 9).defaultDevice == nil)
    }
}

@Suite("Volume read-back")
struct VolumeReadBackTests {
    @Test func exactOrWithinRounding() {
        #expect(MainVolume.isApplied(requested: 0.5, before: 0.2, after: 0.5))
        #expect(MainVolume.isApplied(requested: 0.5, before: 0.2, after: 0.51))
    }

    @Test func coarseStepsCountWhenTheyMoveTowardTheRequest() {
        // A device with 1/16 steps: 0.53 is stored as 0.5625.
        #expect(MainVolume.isApplied(requested: 0.53, before: 0.5, after: 0.5625))
        #expect(MainVolume.isApplied(requested: 0.3, before: 0.5, after: 0.3125))
    }

    @Test func ignoredOrWrongWayIsNotApplied() {
        #expect(!MainVolume.isApplied(requested: 0.8, before: 0.5, after: 0.5))      // HAL said noErr, nothing changed
        #expect(!MainVolume.isApplied(requested: 0.8, before: 0.5, after: 0.4))      // moved away
        #expect(!MainVolume.isApplied(requested: 0.8, before: nil, after: 0.5))
    }
}

private let hasOutputDevice: Bool = {
    guard let dev = try? AudioObject.system.defaultOutputDevice() else { return false }
    return dev != .unknown
}()

@Suite("Live OutputDeviceMonitor (read-only)", .enabled(if: hasOutputDevice, "needs an output device"), .serialized)
struct LiveDeviceTests {
    @Test func initialSnapshotIncludesTheDefaultDevice() async throws {
        let monitor = OutputDeviceMonitor()
        await monitor.start()
        let snapshot = await monitor.snapshot
        await monitor.stop()
        let expected = try AudioObject.system.defaultOutputDevice().id
        #expect(snapshot.defaultDeviceID == expected)
        #expect(snapshot.devices.contains { $0.id == expected })
        if snapshot.defaultDevice?.hasSettableVolume == true {
            #expect(snapshot.volume.map { (0...1).contains($0) } == true)
        } else {
            #expect(snapshot.volume == nil)
        }
    }

    @Test func rejectsUnknownDefaultDevice() async {
        let monitor = OutputDeviceMonitor()
        await monitor.start()
        await #expect(throws: OutputDeviceMonitor.Failure.deviceNotAvailable) {
            try await monitor.setDefaultDevice(0xDEAD_BEEF)
        }
        await monitor.stop()
    }

    @Test func settingTheCurrentVolumeRoundTrips() async throws {
        // Writes the value that is already set, so nothing audible changes; exercises write + read-back.
        let monitor = OutputDeviceMonitor()
        await monitor.start()
        let snapshot = await monitor.snapshot
        guard let current = snapshot.volume else { await monitor.stop(); return }
        try await monitor.setVolume(current)
        let after = await monitor.snapshot.volume
        await monitor.stop()
        #expect(after.map { abs($0 - current) < 0.02 } == true)
    }
}

/// F4: the system alert volume. Moves it by one percent and puts it back (inaudible, nothing plays).
@Suite("Alert volume (live)", .enabled(if: hasOutputDevice, "needs an output device"), .serialized)
@MainActor
struct AlertVolumeTests {
    @Test func readsAndWritesTheSystemAlertVolume() throws {
        let original = try #require(AlertVolume.get())
        #expect((0...1).contains(original))
        defer { AlertVolume.set(original) }
        let target = original >= 0.5 ? original - 0.01 : original + 0.01
        #expect(AlertVolume.set(target))
        let readBack = try #require(AlertVolume.get())
        #expect(abs(readBack - target) < 0.006)
    }

    @Test func clampsOutOfRangeValues() throws {
        let original = try #require(AlertVolume.get())
        defer { AlertVolume.set(original) }
        #expect(AlertVolume.set(1.7))
        #expect(AlertVolume.get() == 1)
    }
}
