/// What identifies one speaker, independently of its (DHCP-assigned) IP address.
public struct SpeakerIdentity: Codable, Hashable, Sendable, Identifiable {
    /// Normalized MAC address (`84:17:15:AB:CD:EF`): the stable identity of the speaker.
    public var id: String
    /// Name chosen by the owner in KEF Connect.
    public var name: String
    /// KEF model code, e.g. `SP4025` for an LS50 Wireless II.
    public var modelCode: String?
    /// Marketing name, e.g. `LS50 Wireless II`.
    public var modelName: String?
    public var serialNumber: String?
    public var firmwareVersion: String?

    public init(
        id: String,
        name: String,
        modelCode: String? = nil,
        modelName: String? = nil,
        serialNumber: String? = nil,
        firmwareVersion: String? = nil
    ) {
        self.id = MACAddress.normalized(id) ?? id
        self.name = name
        self.modelCode = modelCode
        self.modelName = modelName ?? modelCode.flatMap(SpeakerModel.name(forCode:))
        self.serialNumber = serialNumber
        self.firmwareVersion = firmwareVersion
    }
}

/// A speaker found on the network (Bonjour or a manually entered address).
public struct DiscoveredSpeaker: Identifiable, Hashable, Sendable {
    public var identity: SpeakerIdentity
    /// IPv4 address the API is reached at.
    public var host: String

    public var id: String { identity.id }

    public init(identity: SpeakerIdentity, host: String) {
        self.identity = identity
        self.host = host
    }
}

enum MACAddress {
    /// Uppercase, colon-separated form of a MAC address written with any separator
    /// (`84:17:15:ab:cd:ef`, `84-17-15-AB-CD-EF`, `841715ABCDEF`), or `nil` if it isn't one.
    static func normalized(_ text: String) -> String? {
        let hex = text.filter { $0 != ":" && $0 != "-" && $0 != "." && !$0.isWhitespace }
        guard hex.count == 12, hex.allSatisfy(\.isHexDigit) else { return nil }
        let digits = Array(hex.uppercased())
        return stride(from: 0, to: 12, by: 2).map { String(digits[$0..<$0 + 2]) }.joined(separator: ":")
    }
}

/// Known KEF W2 models.
enum SpeakerModel {
    static func name(forCode code: String) -> String? {
        switch code.uppercased() {
        case "SP4025": "LS50 Wireless II"
        case "SP4017": "LS60 Wireless"
        case "SP4042": "LS LUXE"
        case "SP4041": "LSX II"
        case "SP4077": "LSX II LT"
        case "SP4083": "XIO"
        default: nil
        }
    }
}
