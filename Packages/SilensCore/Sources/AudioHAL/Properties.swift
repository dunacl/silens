import CoreAudio
import Darwin

// Typed accessors for the properties Silens uses. Each throws `HALError`.

// MARK: System object

extension AudioObject {
    public func devices() throws(HALError) -> [AudioObject] {
        try readArray(.global(kAudioHardwarePropertyDevices), of: AudioObjectID.self).map(AudioObject.init(id:))
    }

    public func defaultOutputDevice() throws(HALError) -> AudioObject {
        AudioObject(id: try read(.global(kAudioHardwarePropertyDefaultOutputDevice), as: AudioObjectID.self))
    }

    /// Validates first: the HAL returns noErr for a nonexistent device ID and silently ignores it.
    public func setDefaultOutputDevice(_ device: AudioObject) throws(HALError) {
        let address = PropertyAddress.global(kAudioHardwarePropertyDefaultOutputDevice)
        guard try devices().contains(device), try device.hasOutput() else {
            throw HALError(status: OSStatus(kAudioHardwareBadObjectError), operation: .set, objectID: id,
                           selector: address.selector)
        }
        try write(device.id, to: address)
    }

    /// Core Audio process objects (macOS 14.2+), one per process that has used audio.
    public func processObjects() throws(HALError) -> [AudioObject] {
        try readArray(.global(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self).map(AudioObject.init(id:))
    }
}

// MARK: Any object

extension AudioObject {
    public func name() throws(HALError) -> String {
        try readString(.global(kAudioObjectPropertyName))
    }

    public func classID() throws(HALError) -> AudioClassID {
        try read(.global(kAudioObjectPropertyClass), as: AudioClassID.self)
    }
}

// MARK: Devices

extension AudioObject {
    public func deviceUID() throws(HALError) -> String {
        try readString(.global(kAudioDevicePropertyDeviceUID))
    }

    public func nominalSampleRate() throws(HALError) -> Float64 {
        try read(.global(kAudioDevicePropertyNominalSampleRate), as: Float64.self)
    }

    public func streams(_ scope: PropertyAddress.Scope) throws(HALError) -> [AudioObject] {
        try readArray(.init(kAudioDevicePropertyStreams, scope: scope), of: AudioObjectID.self).map(AudioObject.init(id:))
    }

    /// True if the device has at least one output stream.
    public func hasOutput() throws(HALError) -> Bool {
        try !streams(.output).isEmpty
    }
}

// MARK: Process objects

extension AudioObject {
    public func pid() throws(HALError) -> pid_t {
        try read(.global(kAudioProcessPropertyPID), as: pid_t.self)
    }

    /// Empty for processes without a bundle identifier.
    public func bundleID() throws(HALError) -> String {
        try readString(.global(kAudioProcessPropertyBundleID))
    }

    public func isRunningOutput() throws(HALError) -> Bool {
        try read(.global(kAudioProcessPropertyIsRunningOutput), as: UInt32.self) != 0
    }

    public func isRunningInput() throws(HALError) -> Bool {
        try read(.global(kAudioProcessPropertyIsRunningInput), as: UInt32.self) != 0
    }
}
