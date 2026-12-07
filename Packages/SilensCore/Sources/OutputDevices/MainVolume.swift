import AudioHAL
import AudioToolbox
import CoreAudio

/// The device's main volume as shown in Control Center: `kAudioHardwareServiceDeviceProperty_VirtualMainVolume`.
/// Read/written through the AudioObject API (the old AudioHardwareService functions are deprecated);
/// the HAL resolves the virtual property for devices that support it (verified in Phase 0, spike 2).
enum MainVolume {
    static let address = PropertyAddress.output(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)

    static func isSettable(_ device: AudioObjectID) -> Bool {
        let object = AudioObject(id: device)
        guard object.has(address) else { return false }
        return (try? object.isSettable(address)) ?? false
    }

    static func get(_ device: AudioObjectID) -> Float? {
        let object = AudioObject(id: device)
        guard object.has(address) else { return nil }
        return try? object.read(address, as: Float32.self)
    }

    /// Sets and reads back: the HAL can return noErr without applying a value (Phase 0/1 findings).
    static func set(_ device: AudioObjectID, _ volume: Float) -> Bool {
        let value = Float32(max(0, min(1, volume)))
        let before = get(device)
        do {
            try AudioObject(id: device).write(value, to: address)
        } catch {
            return false
        }
        guard let readBack = get(device) else { return false }
        return isApplied(requested: value, before: before, after: readBack)
    }

    /// Many devices store volume in coarse steps, so the read-back can differ from the request by more than a
    /// rounding error. Applied = it reached the request, or it moved toward it.
    static func isApplied(requested: Float, before: Float?, after: Float) -> Bool {
        if abs(after - requested) < 0.02 { return true }
        guard let before, after != before else { return false }
        return (after - before).sign == (requested - before).sign
    }
}
