import KEFKit
import SystemVolumeKit

/// What the app is doing that may need speakers to be live.
public struct ActivityState: Equatable, Sendable {
    public var isPanelOpen = false
    public var isSettingsOpen = false
    /// Between `willSleep` and `didWake`.
    public var isAsleep = false

    public init(isPanelOpen: Bool = false, isSettingsOpen: Bool = false, isAsleep: Bool = false) {
        self.isPanelOpen = isPanelOpen
        self.isSettingsOpen = isSettingsOpen
        self.isAsleep = isAsleep
    }
}

/// Which speaker the volume keys drive, if any.
public enum KeyRouting {
    /// The first speaker with key control enabled whose output device is the default output.
    /// (Settings prevent two speakers from sharing a device; the first wins if data says otherwise.)
    public static func target(
        speakers: [SpeakerSettings], isDefaultOutput: (PreferredOutputDevice) -> Bool
    ) -> SpeakerSettings.ID? {
        speakers.first { speaker in
            guard speaker.keyControlEnabled, let device = speaker.outputDevice else { return false }
            return isDefaultOutput(device)
        }?.id
    }
}

/// When a speaker's client keeps a live connection.
public enum LivePolicy {
    /// A speaker is live while the panel or Settings is open, or while it is the key target,
    /// so that a key press acts on a current state. Nothing is live while the Mac sleeps.
    public static func liveSpeakers(
        speakers: [SpeakerSettings], activity: ActivityState, keyTarget: SpeakerSettings.ID?
    ) -> Set<SpeakerSettings.ID> {
        if activity.isAsleep { return [] }
        if activity.isPanelOpen || activity.isSettingsOpen { return Set(speakers.map(\.id)) }
        return keyTarget.map { [$0] } ?? []
    }
}

/// Whether a speaker can take a command right now, from its client's snapshot.
public enum SpeakerAvailability: Equatable, Sendable {
    case on
    case standby
    case unreachable
    /// No state read yet (first connection in progress).
    case connecting

    public init(_ snapshot: SpeakerSnapshot) {
        switch (snapshot.state, snapshot.status) {
        case (_, .unreachable): self = .unreachable
        case (nil, _): self = .connecting
        case (let state?, _): self = state.isOn ? .on : .standby
        }
    }
}

/// What the volume indicator shows.
public enum IndicatorContent: Equatable, Sendable {
    /// `filledSegments` out of ``VolumeScale/segmentCount``; `fraction` (0...1) drives the symbol.
    case level(filledSegments: Int, fraction: Double, isMuted: Bool, isAtLimit: Bool)
    /// The key did nothing because the speaker can't take it.
    case unavailable(SpeakerAvailability)
}

/// What a volume key press does to the speaker.
public enum VolumeKeyCommand: Equatable, Sendable {
    case setVolume(Int)
    case setMuted(Bool)
}

/// The outcome of one volume key press.
public struct VolumeKeyResult: Equatable, Sendable {
    /// Commands to send, in order (possibly none: at a bound, or the speaker is unavailable).
    /// A volume change comes before an unmute, so the speaker never becomes audible at the old level.
    public var commands: [VolumeKeyCommand]
    public var indicator: IndicatorContent
    /// The speaker was unreachable: try to reconnect now instead of waiting for the backoff.
    public var reconnect: Bool

    public init(commands: [VolumeKeyCommand], indicator: IndicatorContent, reconnect: Bool = false) {
        self.commands = commands
        self.indicator = indicator
        self.reconnect = reconnect
    }
}

public enum VolumeKeyHandling {
    /// Decides what one key press does, given the speaker's current (optimistic) level and mute
    /// state and the user's maximum. Follows macOS: up while muted unmutes (and steps up), down
    /// while muted lowers the level and stays muted, mute toggles. Never wakes the speaker,
    /// never sends a level above the maximum, and never unmutes above it: a level set higher
    /// elsewhere (KEF app, remote) is brought down to the maximum first.
    public static func handle(
        _ event: VolumeKeyEvent,
        level: Int,
        isMuted: Bool,
        availability: SpeakerAvailability,
        maximum: Int
    ) -> VolumeKeyResult {
        guard availability == .on else {
            return VolumeKeyResult(
                commands: [], indicator: .unavailable(availability), reconnect: availability == .unreachable)
        }
        let scale = VolumeScale(maximum: maximum)
        var newLevel = level
        var newMuted = isMuted
        switch event.key {
        case .mute:
            newMuted.toggle()
        case .up, .down:
            let direction: VolumeScale.Direction = event.key == .up ? .up : .down
            if event.key == .up { newMuted = false }
            newLevel = scale.level(after: direction, fine: event.isFineStep, from: level)
        }
        if isMuted, !newMuted { newLevel = min(newLevel, scale.maximum) }
        var commands: [VolumeKeyCommand] = []
        if newLevel != level { commands.append(.setVolume(newLevel)) }
        if newMuted != isMuted { commands.append(.setMuted(newMuted)) }
        return VolumeKeyResult(commands: commands, indicator: indicator(level: newLevel, isMuted: newMuted, maximum: maximum))
    }

    /// The indicator for a level. The lock shows only when the user set a limit and the level is at it.
    public static func indicator(level: Int, isMuted: Bool, maximum: Int) -> IndicatorContent {
        let scale = VolumeScale(maximum: maximum)
        if isMuted {
            return .level(filledSegments: 0, fraction: 0, isMuted: true, isAtLimit: false)
        }
        return .level(
            filledSegments: scale.filledSegments(forLevel: level),
            fraction: scale.percent(forLevel: level) / 100,
            isMuted: false,
            isAtLimit: scale.maximum < SpeakerSettings.noLimit && scale.isAtLimit(level))
    }
}

/// The volume-keys line at the bottom of the panel.
public enum KeyStatus: Equatable, Sendable {
    /// No speaker has key control switched on.
    case notSetUp
    /// Key control is on but no Mac output was chosen.
    case needsOutputDevice(speakerName: String)
    /// Key control is on, but the chosen output isn't the current one.
    case otherOutput(currentOutputName: String?)
    /// The keys would control the speaker but macOS hasn't granted the permission.
    case permissionRequired(paneName: String?)
    /// The keys control this speaker.
    case active(speakerName: String)

    public static func evaluate(
        speakers: [SpeakerSettings],
        names: [SpeakerSettings.ID: String],
        keyTarget: SpeakerSettings.ID?,
        availability: VolumeKeyCaptureAvailability,
        permissionSettingsName: String?,
        currentOutputName: String?
    ) -> KeyStatus {
        let enabled = speakers.filter(\.keyControlEnabled)
        guard !enabled.isEmpty else { return .notSetUp }
        // Shown whenever key control is on, not only while the output is selected: the user
        // should fix it before the keys are needed.
        if availability == .permissionRequired { return .permissionRequired(paneName: permissionSettingsName) }
        if let keyTarget, let speaker = speakers.first(where: { $0.id == keyTarget }) {
            return .active(speakerName: names[speaker.id] ?? speaker.identity.name)
        }
        if enabled.allSatisfy({ $0.outputDevice == nil }), let first = enabled.first {
            return .needsOutputDevice(speakerName: names[first.id] ?? first.identity.name)
        }
        return .otherOutput(currentOutputName: currentOutputName)
    }
}
