import CoreAudio

/// A failed Core Audio HAL call, with enough context to tell what was asked of which object.
public struct HALError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Operation: String, Sendable {
        case get, set, size, addListener, settable
    }

    /// Well-known HAL error codes. `nil` from `code` means some other status.
    public enum Code: Sendable, Equatable {
        case badObject, unknownProperty, badPropertySize, illegalOperation, unsupportedOperation, notRunning, unspecified
    }

    public let status: OSStatus
    public let operation: Operation
    public let objectID: AudioObjectID
    public let selector: AudioObjectPropertySelector

    public init(status: OSStatus, operation: Operation, objectID: AudioObjectID, selector: AudioObjectPropertySelector) {
        self.status = status
        self.operation = operation
        self.objectID = objectID
        self.selector = selector
    }

    public var code: Code? {
        switch status {
        case OSStatus(kAudioHardwareBadObjectError): .badObject
        case OSStatus(kAudioHardwareUnknownPropertyError): .unknownProperty
        case OSStatus(kAudioHardwareBadPropertySizeError): .badPropertySize
        case OSStatus(kAudioHardwareIllegalOperationError): .illegalOperation
        case OSStatus(kAudioHardwareUnsupportedOperationError): .unsupportedOperation
        case OSStatus(kAudioHardwareNotRunningError): .notRunning
        case OSStatus(kAudioHardwareUnspecifiedError): .unspecified
        default: nil
        }
    }

    public var description: String {
        "AudioHAL \(operation.rawValue) \(FourCC(selector)) on object \(objectID) failed: \(status) \(FourCC(UInt32(bitPattern: status)))"
    }
}

/// Renders a four-character code (`'dOut'`) when printable, otherwise the number.
public struct FourCC: CustomStringConvertible, Sendable, Equatable {
    public let value: UInt32
    public init(_ value: UInt32) { self.value = value }

    public var description: String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
        guard bytes.allSatisfy({ (0x20..<0x7F).contains($0) }) else { return String(value) }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: HALError.Operation, _ object: AudioObjectID,
           _ address: PropertyAddress) throws(HALError) {
    guard status == noErr else {
        throw HALError(status: status, operation: operation, objectID: object, selector: address.selector)
    }
}
