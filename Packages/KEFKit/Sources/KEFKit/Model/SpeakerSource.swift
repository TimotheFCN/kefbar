/// An input of the speaker.
///
/// Open to values this version doesn't know, so a new input added by a firmware
/// update decodes instead of failing.
public struct SpeakerSource: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        // Some clients and firmware spell optical `optic`; the speaker accepts `optical`.
        self.rawValue = rawValue == "optic" ? "optical" : rawValue
    }

    public static let wifi = SpeakerSource(rawValue: "wifi")
    public static let bluetooth = SpeakerSource(rawValue: "bluetooth")
    public static let tv = SpeakerSource(rawValue: "tv")
    public static let optical = SpeakerSource(rawValue: "optical")
    public static let coaxial = SpeakerSource(rawValue: "coaxial")
    public static let analog = SpeakerSource(rawValue: "analog")
    public static let usb = SpeakerSource(rawValue: "usb")

    /// Every input known to exist on some model.
    public static let allKnown: [SpeakerSource] = [.wifi, .bluetooth, .tv, .optical, .coaxial, .analog, .usb]

    /// Inputs of a model, in the order KEF Connect lists them. Unknown models get every known input.
    public static func supported(forModelCode code: String?) -> [SpeakerSource] {
        switch code?.uppercased() {
        case "SP4025", "SP4017", "SP4042": [.wifi, .bluetooth, .tv, .optical, .coaxial, .analog]  // LS50 Wireless II, LS60, LS LUXE
        case "SP4041": [.wifi, .bluetooth, .tv, .optical, .usb, .analog]  // LSX II
        case "SP4077": [.wifi, .bluetooth, .tv, .optical, .usb]  // LSX II LT
        case "SP4083": [.wifi, .bluetooth, .tv, .optical]  // XIO
        default: allKnown
        }
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Value of `settings:/kef/play/physicalSource`, which doubles as the power switch.
enum PhysicalSource: Equatable, Sendable {
    case standby
    /// On, without naming an input. Seen right after a wake through `powerOn`, sometimes for minutes.
    case powerOn
    case input(SpeakerSource)

    init(rawValue: String) {
        switch rawValue {
        case "standby": self = .standby
        case "powerOn": self = .powerOn
        default: self = .input(SpeakerSource(rawValue: rawValue))
        }
    }

    var rawValue: String {
        switch self {
        case .standby: "standby"
        case .powerOn: "powerOn"
        case .input(let source): source.rawValue
        }
    }

    var isOn: Bool { self != .standby }

    var input: SpeakerSource? {
        if case .input(let source) = self { source } else { nil }
    }
}
