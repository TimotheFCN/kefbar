import Foundation
import KEFKit
import Observation
import SystemVolumeKit

/// KEFbar's coordinator: owns the settings and one ``SpeakerModel`` per paired speaker, decides
/// which clients are live and when the volume keys are captured, and turns key presses into
/// speaker commands and indicator updates. Event-driven: it reacts to the output device
/// monitor, the key source, the UI and the system (sleep, network). The only periodic work is
/// the menu bar icon's reachability check, and only while that option is on (``menuBarIcon``).
@MainActor
@Observable
public final class AppModel {
    public private(set) var settings: AppSettings
    public private(set) var speakers: [SpeakerModel] = []
    public private(set) var activity = ActivityState()
    /// The speaker the volume keys currently drive.
    public private(set) var keyTarget: SpeakerSettings.ID?
    /// Whether the status item is shown ("Hide menu bar icon when no speaker is reachable").
    public let menuBarIcon: MenuBarIconVisibility

    @ObservationIgnored public let outputs: any OutputDeviceProviding
    @ObservationIgnored public let keySource: any VolumeKeySource
    @ObservationIgnored private let store: any SettingsStore
    @ObservationIgnored private weak var indicator: (any VolumeIndicatorPresenting)?
    @ObservationIgnored private let makeClient: @MainActor (SpeakerSettings) -> any SpeakerControlling
    @ObservationIgnored private var outputsTask: Task<Void, Never>?
    @ObservationIgnored private var keysTask: Task<Void, Never>?
    @ObservationIgnored private var lastKeyReconnect: ContinuousClock.Instant?
    @ObservationIgnored private var isStarted = false

    public init(
        store: any SettingsStore,
        outputs: any OutputDeviceProviding,
        keySource: any VolumeKeySource,
        indicator: (any VolumeIndicatorPresenting)?,
        speakerBrowser: (any SpeakerFinding)? = nil,
        iconScheduler: any OneShotScheduling = TaskScheduler(),
        iconTiming: MenuBarIconVisibility.Timing = .init(),
        makeClient: @escaping @MainActor (SpeakerSettings) -> any SpeakerControlling
    ) {
        self.store = store
        self.outputs = outputs
        self.keySource = keySource
        self.indicator = indicator
        self.makeClient = makeClient
        self.settings = store.load()
        let owner = WeakAppModel()
        menuBarIcon = MenuBarIconVisibility(
            timing: iconTiming, scheduler: iconScheduler, browser: speakerBrowser,
            check: { id in await owner.model?.speaker(id)?.client.checkReachable() ?? false },
            linkInfo: { id in owner.model?.linkInfo(id) ?? .notLive })
        owner.model = self
    }

    public func setIndicator(_ indicator: any VolumeIndicatorPresenting) {
        self.indicator = indicator
    }

    /// Creates the speakers' clients and starts reacting. Call once.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        speakers = settings.speakers.map(makeModel)
        menuBarIcon.launched(
            enabled: settings.hidesMenuBarIconWhenUnreachable, speakerIDs: settings.speakers.map(\.id),
            isAudioDeviceConnected: isSpeakerAudioDeviceConnected)
        keySource.refreshAvailability()
        let outputs = outputs
        outputsTask = Task { [weak self] in
            let changes = Observations { @MainActor in (outputs.defaultOutput, outputs.devices) }
            for await _ in changes {
                self?.outputsDidChange()
            }
        }
        let events = keySource.events
        keysTask = Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
        outputsDidChange()
    }

    /// Stops every live connection and the key capture (before quitting).
    public func shutDown() {
        outputsTask?.cancel()
        keysTask?.cancel()
        keySource.stop()
        menuBarIcon.shutDown()
        for speaker in speakers { speaker.shutDown() }
    }

    public func speaker(_ id: SpeakerSettings.ID?) -> SpeakerModel? {
        speakers.first { $0.id == id }
    }

    // MARK: - What the app is doing

    public func setPanelOpen(_ open: Bool) {
        guard activity.isPanelOpen != open else { return }
        activity.isPanelOpen = open
        reconcile()
        menuBarIcon.setUIOpen(activity.isPanelOpen || activity.isSettingsOpen)
    }

    public func setSettingsOpen(_ open: Bool) {
        guard activity.isSettingsOpen != open else { return }
        activity.isSettingsOpen = open
        reconcile()
        menuBarIcon.setUIOpen(activity.isPanelOpen || activity.isSettingsOpen)
    }

    public func willSleep() {
        activity.isAsleep = true
        reconcile()
        menuBarIcon.willSleep()
    }

    public func didWake() {
        activity.isAsleep = false
        for speaker in speakers { speaker.networkChanged() }
        reconcile()
        menuBarIcon.didWake()
    }

    /// The network path changed (interface up/down, new address).
    /// - Parameter isSatisfied: whether the new path can reach anything at all.
    public func networkChanged(isSatisfied: Bool = true) {
        for speaker in speakers { speaker.networkChanged() }
        menuBarIcon.networkPathChanged(isSatisfied: isSatisfied)
    }

    /// The default output or the device list changed.
    public func outputsDidChange() {
        // The same adapter found on another USB port (new UID): store the new UID. `device(matching:)`
        // only accepts that strict match, so a lookalike device is never adopted. Settings saved
        // before volume control was recorded get it filled in.
        for speaker in settings.speakers {
            guard let stored = speaker.outputDevice, let match = outputs.device(matching: stored),
                match.uid != stored.uid || stored.hasVolumeControl == nil
            else { continue }
            update(speaker.id) { $0.outputDevice = PreferredOutputDevice(match) }
        }
        reconcile()
    }

    /// Applies the live policy and starts/stops the key capture.
    func reconcile() {
        let outputs = outputs
        let target = KeyRouting.target(speakers: settings.speakers, isDefaultOutput: { outputs.isDefaultOutput($0) })
        if keyTarget != target { keyTarget = target }
        if target != nil { keySource.start() } else { keySource.stop() }
        let live = LivePolicy.liveSpeakers(speakers: settings.speakers, activity: activity, keyTarget: target)
        for speaker in speakers { speaker.setLive(live.contains(speaker.id)) }
        menuBarIcon.setAudioDeviceConnected(isSpeakerAudioDeviceConnected)
    }

    /// Whether a paired speaker's chosen Mac output (its adapter) is connected, selected or not.
    var isSpeakerAudioDeviceConnected: Bool {
        settings.speakers.contains { speaker in
            speaker.outputDevice.flatMap { outputs.device(matching: $0) } != nil
        }
    }

    func linkInfo(_ id: SpeakerSettings.ID) -> MenuBarIconVisibility.LinkInfo {
        guard let speaker = speaker(id), speaker.isLive else { return .notLive }
        switch speaker.snapshot.status {
        case .live: return .live(reachable: true)
        case .unreachable: return .live(reachable: false)
        case .connecting, .idle: return .live(reachable: nil)
        }
    }

    // MARK: - Volume keys

    public func handle(_ event: VolumeKeyEvent) {
        guard let speaker = speaker(keyTarget) else { return }
        let result = VolumeKeyHandling.handle(
            event, level: speaker.level, isMuted: speaker.isMuted, availability: speaker.availability,
            maximum: speaker.settings.maximumVolume)
        for command in result.commands {
            switch command {
            case .setVolume(let level): speaker.setLevel(level)
            case .setMuted(let muted): speaker.setMuted(muted)
            }
        }
        if result.reconnect, !event.isRepeat {
            // One immediate attempt per burst of presses, not one per key repeat.
            let now = ContinuousClock.now
            if lastKeyReconnect.map({ now - $0 > .seconds(5) }) ?? true {
                lastKeyReconnect = now
                speaker.retry()
            }
        }
        indicator?.show(result.indicator, speakerName: speaker.name)
    }

    /// What the panel's volume-keys line says.
    public var keyStatus: KeyStatus {
        KeyStatus.evaluate(
            speakers: settings.speakers,
            names: Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.name) }),
            keyTarget: keyTarget,
            availability: keySource.availability,
            permissionSettingsName: keySource.permissionSettingsName,
            currentOutputName: outputs.defaultOutput?.name)
    }

    // MARK: - Settings

    public func setHidesMenuBarIconWhenUnreachable(_ hides: Bool) {
        guard settings.hidesMenuBarIconWhenUnreachable != hides else { return }
        settings.hidesMenuBarIconWhenUnreachable = hides
        store.save(settings)
        menuBarIcon.setEnabled(hides)
    }

    /// Changes one speaker's settings and saves them.
    public func update(_ id: SpeakerSettings.ID, _ change: (inout SpeakerSettings) -> Void) {
        guard var speakerSettings = settings[speaker: id] else { return }
        let before = speakerSettings
        change(&speakerSettings)
        speakerSettings.maximumVolume = VolumeScale(maximum: speakerSettings.maximumVolume).maximum
        guard speakerSettings != before else { return }
        settings[speaker: id] = speakerSettings
        speaker(id)?.settings = speakerSettings
        store.save(settings)
        if speakerSettings.keyControlEnabled != before.keyControlEnabled
            || speakerSettings.outputDevice != before.outputDevice
        {
            reconcile()
        }
    }

    /// The other speaker already using `device` for its volume keys, if any.
    public func speaker(using device: PreferredOutputDevice, except id: SpeakerSettings.ID?) -> SpeakerSettings? {
        settings.speakers.first { $0.id != id && $0.outputDevice?.uid == device.uid }
    }

    /// Assigns the Mac output for a speaker's volume keys. Refused (returns false) when another
    /// speaker already uses that device: the keys can only drive one speaker per output.
    @discardableResult
    public func setOutputDevice(_ device: PreferredOutputDevice?, for id: SpeakerSettings.ID) -> Bool {
        if let device, speaker(using: device, except: id) != nil { return false }
        update(id) { $0.outputDevice = device }
        return true
    }

    public func isPaired(_ id: SpeakerSettings.ID) -> Bool {
        settings[speaker: id] != nil
    }

    /// Pairs a speaker (creates KEFbar's API user on it) and adds it. Throws if the speaker
    /// can't be paired; nothing is stored then.
    public func addSpeaker(_ found: DiscoveredSpeaker) async throws {
        guard !isPaired(found.id) else { return }
        var newSettings = SpeakerSettings(identity: found.identity, lastHost: found.host, keyControlEnabled: true)
        newSettings.outputDevice = suggestedOutputDevice()
        let client = makeClient(newSettings)
        try await client.pair()
        guard !isPaired(found.id) else { return }
        // Take what pairing learned (current address, name).
        if let host = client.snapshot.host { newSettings.lastHost = host }
        if let state = client.snapshot.state {
            newSettings.identity.name = state.name
            newSettings.lastActiveSource = state.lastActiveSource
        }
        settings.speakers.append(newSettings)
        speakers.append(makeModel(newSettings, client: client))
        store.save(settings)
        reconcile()
        menuBarIcon.setSpeakers(settings.speakers.map(\.id))
    }

    public func removeSpeaker(_ id: SpeakerSettings.ID) {
        speaker(id)?.shutDown()
        speakers.removeAll { $0.id == id }
        settings[speaker: id] = nil
        store.save(settings)
        reconcile()
        menuBarIcon.setSpeakers(settings.speakers.map(\.id))
    }

    /// A Mac output that is very likely a digital adapter feeding a speaker: the only USB
    /// output without its own volume control, not used by another speaker. Shown (and changeable)
    /// in Settings; nil when there is no single obvious candidate.
    func suggestedOutputDevice() -> PreferredOutputDevice? {
        let candidates = outputs.devices.filter { device in
            device.transportType == .usb && !device.hasVolumeControl
                && speaker(using: PreferredOutputDevice(device), except: nil) == nil
        }
        return candidates.count == 1 ? PreferredOutputDevice(candidates[0]) : nil
    }

    // MARK: - Private

    private func makeModel(_ speakerSettings: SpeakerSettings) -> SpeakerModel {
        makeModel(speakerSettings, client: makeClient(speakerSettings))
    }

    private func makeModel(_ speakerSettings: SpeakerSettings, client: any SpeakerControlling) -> SpeakerModel {
        let model = SpeakerModel(settings: speakerSettings, client: client)
        model.onSnapshot = { [weak self] model in self?.speakerDidUpdate(model) }
        return model
    }

    /// Keeps the stored name, address and last input current, so the next launch starts from them.
    private func speakerDidUpdate(_ model: SpeakerModel) {
        let snapshot = model.snapshot
        update(model.id) { stored in
            if let host = snapshot.host { stored.lastHost = host }
            if let state = snapshot.state {
                if !state.name.isEmpty { stored.identity.name = state.name }
                if let source = state.lastActiveSource { stored.lastActiveSource = source }
            }
        }
        menuBarIcon.linkStatusChanged(model.id)
    }
}

/// Lets the menu bar icon's closures reach the app model without retaining it.
@MainActor
private final class WeakAppModel {
    weak var model: AppModel?
}
