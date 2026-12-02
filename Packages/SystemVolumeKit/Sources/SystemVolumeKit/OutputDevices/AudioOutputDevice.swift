import CoreAudio

/// An audio device that can play sound, as reported by CoreAudio.
public struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    /// `kAudioDevicePropertyDeviceUID`. Stable across reboots for most devices, but USB devices
    /// without a serial number get a UID that changes with the USB port (see `PreferredOutputDevice`).
    public var uid: String
    public var name: String
    public var transportType: AudioTransportType
    /// Whether macOS can change this device's volume, i.e. whether the keyboard volume keys do anything.
    public var hasVolumeControl: Bool
    /// The runtime CoreAudio object ID. Only valid while the device stays connected; persist `uid` instead.
    public var objectID: AudioObjectID

    public var id: String { uid }

    public init(
        uid: String,
        name: String,
        transportType: AudioTransportType,
        hasVolumeControl: Bool,
        objectID: AudioObjectID = kAudioObjectUnknown
    ) {
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.hasVolumeControl = hasVolumeControl
        self.objectID = objectID
    }
}

/// `kAudioDevicePropertyTransportType`: how a device is connected (USB, built-in, Bluetooth, ...).
public struct AudioTransportType: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let unknown = Self(rawValue: kAudioDeviceTransportTypeUnknown)
    public static let builtIn = Self(rawValue: kAudioDeviceTransportTypeBuiltIn)
    public static let aggregate = Self(rawValue: kAudioDeviceTransportTypeAggregate)
    public static let virtual = Self(rawValue: kAudioDeviceTransportTypeVirtual)
    public static let pci = Self(rawValue: kAudioDeviceTransportTypePCI)
    public static let usb = Self(rawValue: kAudioDeviceTransportTypeUSB)
    public static let fireWire = Self(rawValue: kAudioDeviceTransportTypeFireWire)
    public static let bluetooth = Self(rawValue: kAudioDeviceTransportTypeBluetooth)
    public static let bluetoothLE = Self(rawValue: kAudioDeviceTransportTypeBluetoothLE)
    public static let hdmi = Self(rawValue: kAudioDeviceTransportTypeHDMI)
    public static let displayPort = Self(rawValue: kAudioDeviceTransportTypeDisplayPort)
    public static let airPlay = Self(rawValue: kAudioDeviceTransportTypeAirPlay)
    public static let avb = Self(rawValue: kAudioDeviceTransportTypeAVB)
    public static let thunderbolt = Self(rawValue: kAudioDeviceTransportTypeThunderbolt)
    public static let continuityCaptureWired = Self(rawValue: kAudioDeviceTransportTypeContinuityCaptureWired)
    public static let continuityCaptureWireless = Self(rawValue: kAudioDeviceTransportTypeContinuityCaptureWireless)

    public var description: String {
        switch self {
        case .unknown: "Unknown"
        case .builtIn: "Built-in"
        case .aggregate: "Aggregate"
        case .virtual: "Virtual"
        case .pci: "PCI"
        case .usb: "USB"
        case .fireWire: "FireWire"
        case .bluetooth: "Bluetooth"
        case .bluetoothLE: "Bluetooth LE"
        case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"
        case .airPlay: "AirPlay"
        case .avb: "AVB"
        case .thunderbolt: "Thunderbolt"
        case .continuityCaptureWired, .continuityCaptureWireless: "Continuity"
        default: Self.fourCharacterCode(rawValue)
        }
    }

    private static func fourCharacterCode(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return String(value) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
