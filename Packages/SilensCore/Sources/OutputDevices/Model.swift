import CoreAudio

/// How a device is connected (from `kAudioDevicePropertyTransportType`). Drives the icon in the menu.
public enum Transport: Sendable, Hashable {
    case builtIn, usb, bluetooth, bluetoothLE, hdmi, displayPort, airPlay, thunderbolt, pci, fireWire,
         aggregate, virtual, unknown

    public init(rawValue: UInt32) {
        switch rawValue {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypePCI: self = .pci
        case kAudioDeviceTransportTypeFireWire: self = .fireWire
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: self = .aggregate
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        default: self = .unknown
        }
    }

    /// SF Symbol for the device row.
    public var symbolName: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .bluetooth, .bluetoothLE: "headphones"
        case .usb, .thunderbolt, .pci, .fireWire: "hifispeaker"
        case .hdmi, .displayPort: "display"
        case .airPlay: "airplayaudio"
        case .aggregate, .virtual, .unknown: "speaker.wave.2"
        }
    }
}

/// An output device the user can pick.
public struct OutputDevice: Sendable, Hashable, Identifiable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let transport: Transport
    /// True if the device's main (virtual) volume can be set. False for e.g. DisplayPort and many USB interfaces.
    public let hasSettableVolume: Bool

    public init(id: AudioObjectID, uid: String, name: String, transport: Transport, hasSettableVolume: Bool) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transport = transport
        self.hasSettableVolume = hasSettableVolume
    }
}

/// Everything the output section of the menu shows.
public struct DeviceSnapshot: Sendable, Equatable {
    public var devices: [OutputDevice]
    public var defaultDeviceID: AudioObjectID?
    /// Main volume of the default device (0…1), or `nil` if it has none.
    public var volume: Float?

    public init(devices: [OutputDevice] = [], defaultDeviceID: AudioObjectID? = nil, volume: Float? = nil) {
        self.devices = devices
        self.defaultDeviceID = defaultDeviceID
        self.volume = volume
    }

    public var defaultDevice: OutputDevice? { devices.first { $0.id == defaultDeviceID } }
}

/// What we read about a device before deciding whether to list it.
public struct RawDevice: Sendable, Hashable {
    public var id: AudioObjectID
    public var uid: String
    public var name: String
    public var transportRaw: UInt32
    public var outputStreamCount: Int
    public var canBeDefault: Bool
    public var isHidden: Bool
    public var hasSettableVolume: Bool

    public init(id: AudioObjectID, uid: String, name: String, transportRaw: UInt32, outputStreamCount: Int,
                canBeDefault: Bool, isHidden: Bool, hasSettableVolume: Bool) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportRaw = transportRaw
        self.outputStreamCount = outputStreamCount
        self.canBeDefault = canBeDefault
        self.isHidden = isHidden
        self.hasSettableVolume = hasSettableVolume
    }
}

public enum DeviceFilter {
    /// UID prefix of the private aggregate devices Silens creates for taps (Phase 3). Never listed.
    public static let silensAggregatePrefix = "cl.hint.Silens."

    public static func isUserSelectable(_ d: RawDevice) -> Bool {
        d.outputStreamCount > 0 && d.canBeDefault && !d.isHidden && !d.uid.hasPrefix(silensAggregatePrefix)
    }

    /// Selectable devices, sorted by name (stable).
    public static func outputDevices(from raw: [RawDevice]) -> [OutputDevice] {
        raw.filter(isUserSelectable)
            .map { OutputDevice(id: $0.id, uid: $0.uid, name: $0.name, transport: Transport(rawValue: $0.transportRaw),
                                hasSettableVolume: $0.hasSettableVolume) }
            .sorted { ($0.name.localizedLowercase, $0.uid) < ($1.name.localizedLowercase, $1.uid) }
    }
}
