/// What the speaker is doing, as last read or reported by its events.
public struct SpeakerState: Equatable, Sendable {
    public var name: String
    /// Derived from the input (`standby` means off). `speakerStatus` lags by seconds and is ignored.
    public var isOn: Bool
    /// Current input; `nil` in standby, and while the speaker is on without naming one (just woken).
    public var source: SpeakerSource?
    /// Last input seen while on (survives standby); used to wake on the same input.
    public var lastActiveSource: SpeakerSource?
    /// 0...100. The speaker keeps one volume per input.
    public var volume: Int
    public var isMuted: Bool
    /// The speaker's own maximum volume when that limit is enabled (read-only for this client).
    public var speakerVolumeLimit: Int?

    public init(
        name: String,
        isOn: Bool,
        source: SpeakerSource?,
        lastActiveSource: SpeakerSource?,
        volume: Int,
        isMuted: Bool,
        speakerVolumeLimit: Int?
    ) {
        self.name = name
        self.isOn = isOn
        self.source = source
        self.lastActiveSource = lastActiveSource
        self.volume = volume
        self.isMuted = isMuted
        self.speakerVolumeLimit = speakerVolumeLimit
    }

    mutating func apply(_ physicalSource: PhysicalSource) {
        isOn = physicalSource.isOn
        source = physicalSource.input
        if let input = physicalSource.input { lastActiveSource = input }
    }
}

/// Health of the live connection of a ``SpeakerClient``.
public enum SpeakerLinkStatus: Equatable, Sendable {
    /// Not live: no connection is kept and no network activity happens.
    case idle
    /// Live, (re)connecting or resynchronizing.
    case connecting
    /// Live and receiving the speaker's change events.
    case live
    /// Live but the speaker can't be reached; retrying with backoff.
    case unreachable(KEFError)
}

/// Everything a ``SpeakerClient`` publishes.
public struct SpeakerSnapshot: Equatable, Sendable {
    /// `nil` until the first successful read.
    public var state: SpeakerState?
    public var status: SpeakerLinkStatus
    /// IPv4 address currently used. Persist it: it changes when the speaker is found at a new address.
    public var host: String?

    public init(state: SpeakerState?, status: SpeakerLinkStatus, host: String?) {
        self.state = state
        self.status = status
        self.host = host
    }
}
