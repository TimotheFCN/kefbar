import Foundation
import KEFKit
import SystemVolumeKit

/// A quick control shown in the menu bar panel: the power button or one input button.
public enum QuickControl: Hashable, Sendable, Codable {
    case power
    case input(SpeakerSource)

    /// Stored form: `power` or `input.<source>`.
    public var storageKey: String {
        switch self {
        case .power: "power"
        case .input(let source): "input." + source.rawValue
        }
    }

    public init?(storageKey: String) {
        if storageKey == "power" {
            self = .power
        } else if storageKey.hasPrefix("input."), storageKey.count > 6 {
            self = .input(SpeakerSource(rawValue: String(storageKey.dropFirst(6))))
        } else {
            return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let control = QuickControl(storageKey: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown control \(raw)"))
        }
        self = control
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageKey)
    }
}

/// Everything KEFbar remembers about one paired speaker.
public struct SpeakerSettings: Identifiable, Equatable, Sendable {
    /// Identity as last read (the name and firmware are refreshed from the speaker).
    public var identity: SpeakerIdentity
    /// IPv4 address the speaker was last reached at.
    public var lastHost: String?
    /// Input to wake on when the speaker never reported one.
    public var lastActiveSource: SpeakerSource?
    /// The user's ceiling in speaker units (1...100), shown as 100 % everywhere. 100 = no limit.
    public var maximumVolume: Int
    /// Quick controls the user switched off. Stored as the hidden set, so that controls a newer
    /// version adds (or a model gains) show by default.
    public var hiddenControls: Set<QuickControl>
    /// Whether the volume keys control this speaker while `outputDevice` is the default output.
    public var keyControlEnabled: Bool
    /// The Mac output that stands for this speaker (the USB-to-optical adapter).
    public var outputDevice: PreferredOutputDevice?

    public var id: String { identity.id }

    public static let noLimit = 100

    public init(
        identity: SpeakerIdentity,
        lastHost: String? = nil,
        lastActiveSource: SpeakerSource? = nil,
        maximumVolume: Int = SpeakerSettings.noLimit,
        hiddenControls: Set<QuickControl> = [],
        keyControlEnabled: Bool = false,
        outputDevice: PreferredOutputDevice? = nil
    ) {
        self.identity = identity
        self.lastHost = lastHost
        self.lastActiveSource = lastActiveSource
        self.maximumVolume = VolumeScale(maximum: maximumVolume).maximum
        self.hiddenControls = hiddenControls
        self.keyControlEnabled = keyControlEnabled
        self.outputDevice = outputDevice
    }

    /// Whether the user chose a ceiling below the speaker's own maximum.
    public var hasLimit: Bool { maximumVolume < Self.noLimit }

    public var scale: VolumeScale { VolumeScale(maximum: maximumVolume) }

    /// Inputs of this model, in KEF Connect order.
    public var supportedInputs: [SpeakerSource] {
        SpeakerSource.supported(forModelCode: identity.modelCode)
    }

    /// Inputs the user left visible in the panel.
    public var visibleInputs: [SpeakerSource] {
        supportedInputs.filter { !hiddenControls.contains(.input($0)) }
    }

    public var showsPower: Bool { !hiddenControls.contains(.power) }

    public func isVisible(_ control: QuickControl) -> Bool { !hiddenControls.contains(control) }

    public mutating func setVisible(_ visible: Bool, _ control: QuickControl) {
        if visible { hiddenControls.remove(control) } else { hiddenControls.insert(control) }
    }
}

extension SpeakerSettings: Codable {
    private enum CodingKeys: String, CodingKey {
        case identity, lastHost, lastActiveSource, maximumVolume, hiddenControls, keyControlEnabled, outputDevice
    }

    /// Lenient: only `identity` is required; anything missing or unreadable takes its default.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            identity: try c.decode(SpeakerIdentity.self, forKey: .identity),
            lastHost: try? c.decodeIfPresent(String.self, forKey: .lastHost),
            lastActiveSource: try? c.decodeIfPresent(SpeakerSource.self, forKey: .lastActiveSource),
            maximumVolume: (try? c.decodeIfPresent(Int.self, forKey: .maximumVolume)) ?? Self.noLimit,
            hiddenControls: Set((try? c.decodeIfPresent(LossyArray<QuickControl>.self, forKey: .hiddenControls))?.elements ?? []),
            keyControlEnabled: (try? c.decodeIfPresent(Bool.self, forKey: .keyControlEnabled)) ?? false,
            outputDevice: try? c.decodeIfPresent(PreferredOutputDevice.self, forKey: .outputDevice))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(identity, forKey: .identity)
        try c.encodeIfPresent(lastHost, forKey: .lastHost)
        try c.encodeIfPresent(lastActiveSource, forKey: .lastActiveSource)
        try c.encode(maximumVolume, forKey: .maximumVolume)
        // Sorted so that saving the same settings twice produces the same bytes.
        try c.encode(hiddenControls.sorted { $0.storageKey < $1.storageKey }, forKey: .hiddenControls)
        try c.encode(keyControlEnabled, forKey: .keyControlEnabled)
        try c.encodeIfPresent(outputDevice, forKey: .outputDevice)
    }
}

/// All of KEFbar's settings. Persisted as one versioned JSON document.
public struct AppSettings: Equatable, Sendable {
    /// Bump when the meaning of a stored field changes, and migrate in `init(from:)`.
    public static let currentVersion = 1

    public var speakers: [SpeakerSettings]
    /// "Hide menu bar icon when no speaker is reachable" (see ``MenuBarIconVisibility``).
    public var hidesMenuBarIconWhenUnreachable: Bool

    public init(speakers: [SpeakerSettings] = [], hidesMenuBarIconWhenUnreachable: Bool = false) {
        self.speakers = speakers
        self.hidesMenuBarIconWhenUnreachable = hidesMenuBarIconWhenUnreachable
    }

    public subscript(speaker id: String) -> SpeakerSettings? {
        get { speakers.first { $0.id == id } }
        set {
            guard let index = speakers.firstIndex(where: { $0.id == id }) else {
                if let newValue { speakers.append(newValue) }
                return
            }
            if let newValue { speakers[index] = newValue } else { speakers.remove(at: index) }
        }
    }
}

extension AppSettings: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, speakers, hidesMenuBarIconWhenUnreachable
    }

    /// Never fails on content: unknown keys are ignored, unreadable speakers are skipped, a
    /// missing version is treated as version 1. Only data that isn't a JSON object throws.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        var speakers = (try? c.decodeIfPresent(LossyArray<SpeakerSettings>.self, forKey: .speakers))?.elements ?? []
        // Migrations go here, oldest first, e.g. `if version < 2 { ... }`.
        _ = version
        // One entry per speaker: a duplicate (hand-edited or merged data) would get two clients.
        var seen: Set<String> = []
        speakers = speakers.filter { seen.insert($0.id.uppercased()).inserted }
        let hidesIcon = (try? c.decodeIfPresent(Bool.self, forKey: .hidesMenuBarIconWhenUnreachable)) ?? false
        self.init(speakers: speakers, hidesMenuBarIconWhenUnreachable: hidesIcon)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(speakers, forKey: .speakers)
        try c.encode(hidesMenuBarIconWhenUnreachable, forKey: .hidesMenuBarIconWhenUnreachable)
    }
}

/// Decodes the elements it can and skips the others.
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else if (try? container.decode(AnyJSON.self)) == nil {
                break  // Can't step over it: stop rather than loop.
            }
        }
        self.elements = elements
    }
}

/// Decodes (and discards) any JSON value, to step over an unreadable array element.
private struct AnyJSON: Decodable {
    init(from decoder: any Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: AnyKey.self) {
            for key in keyed.allKeys { _ = try? keyed.decode(AnyJSON.self, forKey: key) }
            return
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            while !unkeyed.isAtEnd {
                guard (try? unkeyed.decode(AnyJSON.self)) != nil else { break }
            }
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { return }
        if (try? single.decode(Bool.self)) != nil { return }
        if (try? single.decode(Double.self)) != nil { return }
        _ = try single.decode(String.self)
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }
}
