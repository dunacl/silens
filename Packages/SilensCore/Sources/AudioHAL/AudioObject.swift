import CoreAudio

/// A handle to a Core Audio HAL object (the system object, a device, a stream, a process…).
/// A plain value: holding one does not retain anything; the object can disappear at any time,
/// in which case calls throw `HALError` with code `.badObject`.
public struct AudioObject: Sendable, Hashable, CustomStringConvertible {
    public let id: AudioObjectID

    public init(id: AudioObjectID) { self.id = id }

    public static let system = AudioObject(id: AudioObjectID(kAudioObjectSystemObject))
    public static let unknown = AudioObject(id: AudioObjectID(kAudioObjectUnknown))

    public var description: String { "AudioObject(\(id))" }

    // MARK: Generic property access

    public func has(_ address: PropertyAddress) -> Bool {
        var raw = address.raw
        return AudioObjectHasProperty(id, &raw)
    }

    public func isSettable(_ address: PropertyAddress) throws(HALError) -> Bool {
        var raw = address.raw
        var settable: DarwinBoolean = false
        try check(AudioObjectIsPropertySettable(id, &raw, &settable), .settable, id, address)
        return settable.boolValue
    }

    /// Reads a fixed-size value (`UInt32`, `Float64`, `AudioObjectID`, `AudioStreamBasicDescription`, …).
    public func read<T: BitwiseCopyable>(_ address: PropertyAddress, as type: T.Type = T.self) throws(HALError) -> T {
        var raw = address.raw
        var size = UInt32(MemoryLayout<T>.size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        try check(AudioObjectGetPropertyData(id, &raw, 0, nil, &size, buffer), .get, id, address)
        guard size == UInt32(MemoryLayout<T>.size) else {
            throw HALError(status: OSStatus(kAudioHardwareBadPropertySizeError), operation: .get, objectID: id,
                           selector: address.selector)
        }
        return buffer.load(as: T.self)
    }

    /// Reads a variable-length array property.
    public func readArray<T: BitwiseCopyable>(_ address: PropertyAddress, of type: T.Type = T.self) throws(HALError) -> [T] {
        var raw = address.raw
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &raw, 0, nil, &size), .size, id, address)
        let stride = MemoryLayout<T>.stride
        guard size >= UInt32(stride) else { return [] }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        try check(AudioObjectGetPropertyData(id, &raw, 0, nil, &size, buffer), .get, id, address)
        let count = Int(size) / stride
        return (0..<count).map { buffer.load(fromByteOffset: $0 * stride, as: T.self) }
    }

    /// Reads a `CFString` property as a Swift `String`.
    public func readString(_ address: PropertyAddress) throws(HALError) -> String {
        var raw = address.raw
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &raw, 0, nil, &size, ptr)
        }
        try check(status, .get, id, address)
        return value?.takeRetainedValue() as String? ?? ""
    }

    /// Writes a fixed-size value.
    public func write<T: BitwiseCopyable>(_ value: T, to address: PropertyAddress) throws(HALError) {
        var raw = address.raw
        var value = value
        let status = withUnsafeBytes(of: &value) { bytes in
            AudioObjectSetPropertyData(id, &raw, 0, nil, UInt32(bytes.count), bytes.baseAddress!)
        }
        try check(status, .set, id, address)
    }
}
