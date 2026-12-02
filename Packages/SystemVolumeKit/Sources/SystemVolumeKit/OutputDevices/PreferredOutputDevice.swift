/// The output device the user picked in settings (the USB-to-optical adapter feeding the speaker).
/// Persist it with `Codable`.
public struct PreferredOutputDevice: Codable, Hashable, Sendable {
    public var uid: String
    public var name: String
    public var transportType: AudioTransportType
    /// Whether the device had its own volume control. `nil` in settings saved before it was recorded.
    public var hasVolumeControl: Bool?

    public init(uid: String, name: String, transportType: AudioTransportType, hasVolumeControl: Bool? = nil) {
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.hasVolumeControl = hasVolumeControl
    }

    public init(_ device: AudioOutputDevice) {
        self.init(
            uid: device.uid, name: device.name, transportType: device.transportType,
            hasVolumeControl: device.hasVolumeControl)
    }

    /// Finds this device among `devices`.
    ///
    /// Matches by UID first. If no device has that UID, falls back to the one device that is
    /// this device moved to another USB port: USB adapters without a serial number get a UID
    /// derived from the USB port, so plugging the adapter into another port changes its UID.
    /// The fallback is strict, because a wrong match hands the volume keys to the speaker while
    /// another device plays: same name, transport type and volume control, and the same UID
    /// apart from its port part. Generic names ("USB Audio Device") are shared by adapters and
    /// headsets alike. When the fallback is ambiguous (two identical adapters), nothing matches
    /// rather than guessing.
    ///
    /// After a fallback match, consider re-saving `PreferredOutputDevice(match)` so the next lookup
    /// hits by UID again.
    public func match(in devices: [AudioOutputDevice]) -> AudioOutputDevice? {
        if let exact = devices.first(where: { $0.uid == uid }) {
            return exact
        }
        let moved = devices.filter(couldBeThisDeviceOnAnotherPort)
        return moved.count == 1 ? moved[0] : nil
    }

    func couldBeThisDeviceOnAnotherPort(_ device: AudioOutputDevice) -> Bool {
        guard device.name == name, device.transportType == transportType else { return false }
        if let hasVolumeControl, device.hasVolumeControl != hasVolumeControl { return false }
        return Self.portIndependentUID(device.uid) == Self.portIndependentUID(uid)
    }

    /// The UID without its USB location, for UIDs of Apple's USB audio driver
    /// (`AppleUSBAudioEngine:<manufacturer>:<product>:<serial number or location ID>:<interfaces>`);
    /// `nil` for other UIDs, which don't depend on the port.
    static func portIndependentUID(_ uid: String) -> String? {
        var parts = uid.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 5, parts[0] == "AppleUSBAudioEngine" else { return nil }
        parts.remove(at: parts.count - 2)
        return parts.joined(separator: ":")
    }
}
