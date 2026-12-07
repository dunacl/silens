import AudioHAL
import AudioToolbox
import CoreAudio
import Foundation

/// Watches output devices, the default output and its main volume (PLAN F3). Hot-plug aware.
public actor OutputDeviceMonitor {
    public enum Failure: Error, Sendable, Equatable {
        case deviceNotAvailable
        case notApplied   // the HAL accepted the write but the value didn't change
    }

    public nonisolated let updates: AsyncStream<DeviceSnapshot>
    private let continuation: AsyncStream<DeviceSnapshot>.Continuation
    private let debounce: Duration

    private var systemWatchers: [Task<Void, Never>] = []
    private var volumeWatchers: [Task<Void, Never>] = []
    private var volumeWatchedDevice: AudioObjectID?
    private var pending: Task<Void, Never>?
    private(set) public var snapshot = DeviceSnapshot()

    public init(debounce: Duration = .milliseconds(30)) {
        self.debounce = debounce
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public func start() {
        guard systemWatchers.isEmpty else { return }
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            guard let changes = try? AudioObject.system.changes(of: .global(selector)) else { continue }
            systemWatchers.append(Task { [weak self] in
                for await _ in changes { await self?.schedule() }
            })
        }
        rescan()
    }

    public func stop() {
        for t in systemWatchers + volumeWatchers { t.cancel() }
        systemWatchers.removeAll()
        volumeWatchers.removeAll()
        pending?.cancel()
        continuation.finish()
    }

    /// Makes `device` the system default output. Validated and verified (AudioHAL rejects unknown devices).
    public func setDefaultDevice(_ device: AudioObjectID) throws(Failure) {
        guard snapshot.devices.contains(where: { $0.id == device }) else { throw .deviceNotAvailable }
        do {
            try AudioObject.system.setDefaultOutputDevice(AudioObject(id: device))
        } catch {
            throw .deviceNotAvailable
        }
        rescan()
        guard snapshot.defaultDeviceID == device else { throw .notApplied }
    }

    /// Sets the default device's main volume (0…1).
    public func setVolume(_ volume: Float) throws(Failure) {
        guard let device = snapshot.defaultDevice, device.hasSettableVolume else { throw .deviceNotAvailable }
        guard MainVolume.set(device.id, volume) else { throw .notApplied }
        snapshot.volume = MainVolume.get(device.id)
        continuation.yield(snapshot)
    }

    private func schedule() {
        guard pending == nil else { return }
        pending = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            await self?.runPending()
        }
    }

    private func runPending() {
        pending = nil
        rescan()
    }

    private func rescan() {
        let raw = Self.readDevices()
        let devices = DeviceFilter.outputDevices(from: raw)
        let defaultID = (try? AudioObject.system.defaultOutputDevice()).map(\.id).flatMap { id in
            devices.contains { $0.id == id } ? id : nil
        }
        let volume = defaultID.flatMap { id in
            devices.first { $0.id == id }?.hasSettableVolume == true ? MainVolume.get(id) : nil
        }
        watchVolume(of: defaultID)
        let next = DeviceSnapshot(devices: devices, defaultDeviceID: defaultID, volume: volume)
        guard next != snapshot else { return }
        snapshot = next
        continuation.yield(next)
    }

    /// Volume changes (keys, Control Center) arrive as changes to the virtual main volume or to channel scalars.
    private func watchVolume(of device: AudioObjectID?) {
        guard device != volumeWatchedDevice else { return }
        for t in volumeWatchers { t.cancel() }
        volumeWatchers.removeAll()
        volumeWatchedDevice = device
        guard let device else { return }
        let object = AudioObject(id: device)
        var addresses = [PropertyAddress.output(kAudioHardwareServiceDeviceProperty_VirtualMainVolume),
                         PropertyAddress.output(kAudioDevicePropertyMute)]
        for element: AudioObjectPropertyElement in 0...2 {
            addresses.append(PropertyAddress(kAudioDevicePropertyVolumeScalar, scope: .output, element: element))
        }
        for address in addresses where object.has(address) {
            guard let changes = try? object.changes(of: address) else { continue }
            volumeWatchers.append(Task { [weak self] in
                for await _ in changes { await self?.schedule() }
            })
        }
    }

    static func readDevices() -> [RawDevice] {
        guard let devices = try? AudioObject.system.devices() else { return [] }
        return devices.compactMap { d in
            guard let uid = try? d.deviceUID() else { return nil }
            let outputs = (try? d.streams(.output).count) ?? 0
            guard outputs > 0 else { return nil }
            let canBeDefault = (try? d.read(.output(kAudioDevicePropertyDeviceCanBeDefaultDevice), as: UInt32.self)) ?? 1
            let hidden = (try? d.read(.global(kAudioDevicePropertyIsHidden), as: UInt32.self)) ?? 0
            let transport = (try? d.read(.global(kAudioDevicePropertyTransportType), as: UInt32.self)) ?? 0
            return RawDevice(id: d.id, uid: uid, name: (try? d.name()) ?? uid, transportRaw: transport,
                             outputStreamCount: outputs, canBeDefault: canBeDefault != 0, isHidden: hidden != 0,
                             hasSettableVolume: MainVolume.isSettable(d.id))
        }
    }
}
