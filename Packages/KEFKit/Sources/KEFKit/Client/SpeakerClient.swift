import Foundation
import Network
import os

/// Controls one paired speaker.
///
/// Commands work at any time; they connect on demand. ``setLive(_:)`` additionally keeps
/// the state current through the speaker's event queue (one long poll, no periodic reads).
/// While not live the client does nothing on its own: no request, no timer, no task, apart
/// from one-shot reads in the 1–2 s after a command (echo check, volume after an input change).
///
/// Lifecycle: the live loop retains the client, so call `setLive(false)` before releasing it.
public actor SpeakerClient {
    public nonisolated let identity: SpeakerIdentity

    /// Snapshots of state, link status and host. Each access returns a new stream, starting
    /// with the current snapshot; any number of consumers may iterate concurrently, and a
    /// slow consumer only receives the newest snapshot.
    public nonisolated var updates: AsyncStream<SpeakerSnapshot> { broadcaster.subscribe() }

    /// The latest published snapshot.
    public nonisolated var snapshot: SpeakerSnapshot { broadcaster.current }

    private let open: Opener
    private let locate: Locator
    private let timing: Timing
    private let broadcaster: SnapshotBroadcaster
    private let log = Logger(subsystem: "KEFKit", category: "SpeakerClient")

    private var host: String?
    private var transport: (any SpeakerTransport)?
    /// The connection attempt in progress, shared by every caller that needs the transport.
    /// Only ``abandonConnect()`` cancels it; a caller's own cancellation never does.
    private var connecting: Task<any SpeakerTransport, Error>?
    /// Identifies the current attempt, so that an abandoned one can't install its transport.
    private var connectGeneration = 0
    private var state: SpeakerState?
    private var status: SpeakerLinkStatus = .idle
    private var lastActiveSource: SpeakerSource?
    /// Raw values behind ``SpeakerState/speakerVolumeLimit``.
    private var limitEnabled: Bool?
    private var limitMaximum: Int?

    private var liveTask: Task<Void, Never>?
    private var retryBackoff: Backoff

    private var pendingVolume: Int?
    private var volumeWriter: Task<Void, Never>?
    private var volumeGuard = EchoGuard<Int>()
    private var muteGuard = EchoGuard<Bool>()
    /// One-shot follow-up reads (echo verification, volume after an input change).
    private var followUps: [FollowUp: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - identity: the paired speaker (its `id`, the MAC address, is what is checked on connect).
    ///   - lastKnownHost: IPv4 address persisted from a previous ``SpeakerSnapshot/host``.
    ///   - lastActiveSource: input to wake on if none is seen before waking (persisted from the state).
    ///   - credentials: where the API username provisioned on the speaker is kept.
    public init(
        identity: SpeakerIdentity,
        lastKnownHost: String?,
        lastActiveSource: SpeakerSource? = nil,
        credentials: any CredentialStore
    ) {
        let probe = TransportProbe(speakerID: identity.id, credentials: credentials)
        let discovery = SpeakerDiscovery()
        self.init(
            identity: identity, lastKnownHost: lastKnownHost, lastActiveSource: lastActiveSource,
            open: { try await probe.open(host: $0) },
            locate: { await discovery.locate(mac: $0)?.host },
            timing: Timing())
    }

    init(
        identity: SpeakerIdentity,
        lastKnownHost: String?,
        lastActiveSource: SpeakerSource? = nil,
        open: @escaping Opener,
        locate: @escaping Locator,
        timing: Timing
    ) {
        self.identity = identity
        // Requests go to an IPv4 address only: the certificate names addresses, not `.local` names.
        self.host = lastKnownHost.flatMap { IPv4Address($0) == nil ? nil : $0 }
        self.lastActiveSource = lastActiveSource
        self.open = open
        self.locate = locate
        self.timing = timing
        self.retryBackoff = Backoff(minimum: timing.retryMinimum, maximum: timing.retryMaximum)
        self.broadcaster = SnapshotBroadcaster(SpeakerSnapshot(state: nil, status: .idle, host: host))
    }

    deinit {
        broadcaster.finish()
    }

    // MARK: - Live updates

    /// `true`: follow the speaker's events and keep the state current, reconnecting by itself.
    /// `false`: stop everything; no network activity and no scheduled work until the next call.
    public func setLive(_ live: Bool) {
        if live {
            guard liveTask == nil else { return }
            startLiveLoop()
        } else {
            liveTask?.cancel()
            liveTask = nil
            for task in followUps.values { task.cancel() }
            followUps = [:]
            abandonConnect()
            transport?.disconnect()
            status = .idle
            publish()
        }
    }

    /// Call when the network path changed or the Mac woke from sleep: the connections and the
    /// event queue are assumed gone, and a live client resynchronizes now instead of after its backoff.
    public func networkChanged() {
        transport?.disconnect()
        transport = nil
        // An attempt in progress may target the old network: start over. Commands waiting
        // for it reconnect by themselves (see `connection()`).
        abandonConnect()
        guard liveTask != nil else { return }
        liveTask?.cancel()
        startLiveLoop()
    }

    private func startLiveLoop() {
        retryBackoff.reset()
        if status == .idle {
            status = .connecting
            publish()
        }
        liveTask = Task { await self.runLiveLoop() }
    }

    private func runLiveLoop() async {
        var cancellationsInARow = 0
        while !Task.isCancelled {
            do {
                try await followEvents()
            } catch {
                guard !Task.isCancelled else { return }
                log.debug("live loop: \(String(describing: error), privacy: .public); retrying")
                if error is CancellationError {
                    // Something this loop was waiting for was abandoned (not the loop itself):
                    // not a speaker problem. Retry at once, then with backoff if it repeats.
                    cancellationsInARow += 1
                    if cancellationsInARow > 1 { try? await Task.sleep(for: retryBackoff.nextDelay()) }
                    continue
                }
                cancellationsInARow = 0
                switch error {
                case let error as KEFError where error.isConnectivity:
                    dropTransport()
                    status = .unreachable(error)
                case KEFError.http:
                    // Typically the queue was lost (an unknown queue answers HTTP 400):
                    // resubscribe and read everything again, without flagging the link.
                    break
                case let error as KEFError:
                    status = .unreachable(error)  // refused credentials, web login page…
                default:
                    status = .unreachable(.invalidResponse(String(describing: error)))
                }
                publish()
                try? await Task.sleep(for: retryBackoff.nextDelay())
            }
        }
    }

    /// Subscribe → full read → long-poll forever. Returns only by throwing.
    private func followEvents() async throws {
        let transport = try await connection()
        // The speaker doesn't replay current values to a new queue: subscribe first, then read.
        let queue = try await transport.subscribe(to: APIPath.followed)
        let fresh = try await readState(transport)
        try Task.checkCancellation()
        merge(fresh)
        status = .live
        publish()

        var quickEmptyPolls = Backoff(minimum: timing.minimumPollInterval, maximum: timing.retryMaximum)
        while true {
            let started = ContinuousClock.now
            let events = try await transport.poll(queue: queue, hold: timing.pollHold)
            try Task.checkCancellation()
            retryBackoff.reset()
            try await apply(events, from: transport)
            if events.isEmpty, ContinuousClock.now - started < timing.minimumPollInterval {
                // The hold wasn't honoured: don't spin.
                try await Task.sleep(for: quickEmptyPolls.nextDelay())
            } else {
                quickEmptyPolls.reset()
            }
        }
    }

    private func apply(_ events: [SpeakerEvent], from transport: any SpeakerTransport) async throws {
        for event in SpeakerEvent.latestPerPath(events) {
            // An event without a value only says "this changed": read it.
            let value: TypedValue
            if let eventValue = event.value {
                value = eventValue
            } else {
                value = try await transport.get(event.path)
                try Task.checkCancellation()
            }
            apply(value, at: event.path)
        }
        publish()
    }

    private func apply(_ value: TypedValue, at path: String) {
        guard var next = state else { return }
        switch path {
        case APIPath.volume:
            if let volume = value.intValue, !volumeGuard.shouldIgnore(volume) { next.volume = volume }
        case APIPath.mute:
            if let muted = value.boolValue, !muteGuard.shouldIgnore(muted) { next.isMuted = muted }
        case APIPath.physicalSource:
            if let raw = value.stringValue { next.apply(PhysicalSource(rawValue: raw)) }
        case APIPath.deviceName:
            if let name = value.stringValue { next.name = name }
        case APIPath.maximumVolume:
            limitMaximum = value.intValue
            next.speakerVolumeLimit = speakerVolumeLimit
        case APIPath.volumeLimitEnabled:
            limitEnabled = value.boolValue
            next.speakerVolumeLimit = speakerVolumeLimit
        default:
            break
        }
        lastActiveSource = next.lastActiveSource
        state = next
    }

    // MARK: - Commands

    /// Reads the full state (works whether live or not).
    @discardableResult
    public func refresh() async throws -> SpeakerState {
        let fresh = try await perform { try await self.readState($0) }
        merge(fresh)
        publish()
        return state ?? fresh
    }

    /// Whether the speaker answers right now: one bounded check, without changing the link status.
    ///
    /// Without a connection this is a single read (the identity check of a new connection: the
    /// speaker's MAC address, 3 s timeout, then up to 5 s of Bonjour if it moved); with one, a
    /// single read on it. A speaker in standby answers. When not live, the connection is closed
    /// afterwards, so nothing stays open.
    public func checkReachable() async -> Bool {
        defer { if liveTask == nil { dropTransport() } }
        do {
            if transport == nil {
                _ = try await connection()
            } else {
                _ = try await perform(reportsLinkLoss: false) { try await $0.get(APIPath.physicalSource) }
            }
            return true
        } catch {
            return false
        }
    }

    /// Creates this app's API user on the speaker if needed. Optional: writes do it lazily.
    public func pair() async throws {
        try await perform { try await $0.pair() }
    }

    /// Sets the volume (clamped to 0...100) without waiting.
    ///
    /// Coalesced: at most one request is in flight and only the latest value is sent next,
    /// so a slider drag or a held key never queues up. The state is updated at once.
    public func setVolume(_ level: Int) {
        let level = min(max(level, 0), 100)
        pendingVolume = level
        followUps[.echoCheck]?.cancel()
        state?.volume = level
        publish()
        if volumeWriter == nil {
            volumeGuard.willWrite(level)
            volumeWriter = Task { await self.writePendingVolumes() }
        } else {
            volumeGuard.update(level)  // joins the write in progress
        }
    }

    /// Returns once every volume passed to ``setVolume(_:)`` so far has been sent (or failed).
    public func waitForPendingVolume() async {
        while let writer = volumeWriter {
            await writer.value
        }
    }

    private func writePendingVolumes() async {
        while let level = pendingVolume {
            pendingVolume = nil
            do {
                log.debug("volume → \(level)")
                // A first attempt that doesn't answer quickly (a signed write takes about 15 ms)
                // means the speaker is gone; `perform` then marks the link and retries once
                // with the normal timeout, which also lets a slow 401 through.
                try await perform(firstAttemptTimeout: timing.volumeWriteTimeout) { transport, timeout in
                    try await transport.set(APIPath.volume, to: .i32(level), timeout: timeout)
                }
            } catch {
                log.error("volume write failed: \(String(describing: error), privacy: .public)")
                volumeGuard.markMismatch()  // the optimistic value is wrong: read it back
            }
        }
        volumeWriter = nil
        volumeGuard.didWrite(window: timing.echoWindow)
        scheduleEchoCheck()
    }

    public func setMuted(_ muted: Bool) async throws {
        let previous = state?.isMuted
        state?.isMuted = muted
        publish()
        muteGuard.willWrite(muted)
        defer { muteGuard.didWrite(window: timing.echoWindow) }
        do {
            try await perform { try await $0.set(APIPath.mute, to: .bool(muted)) }
        } catch {
            if let previous, state?.isMuted == muted { state?.isMuted = previous }
            publish()
            throw error
        }
    }

    /// Switches input, waking the speaker from standby if needed.
    public func setSource(_ source: SpeakerSource) async throws {
        let mayBeInStandby = state?.isOn != true || liveTask == nil
        try await perform { try await $0.set(APIPath.physicalSource, to: .physicalSource(.input(source))) }
        if mayBeInStandby {
            try await confirmWake(on: source)
        }
        state?.apply(.input(source))
        lastActiveSource = source
        publish()
        // The speaker keeps one volume per input and may apply its "default volume" about
        // a second after an input change or a wake: read again once that has settled.
        scheduleFollowUp(.refreshAfterSourceChange, after: timing.sourceSettleDelay) { client in
            try await client.refresh()
        }
    }

    /// Standby, or wake on the last input seen (`defaultSource` if none was ever seen).
    public func setPower(on: Bool, defaultSource: SpeakerSource) async throws {
        if on {
            if state == nil || liveTask == nil { try await refresh() }
            guard state?.isOn != true else { return }
            try await setSource(lastActiveSource ?? defaultSource)
        } else {
            try await perform { try await $0.set(APIPath.physicalSource, to: .physicalSource(.standby)) }
            state?.apply(.standby)
            publish()
        }
    }

    /// Waits for the speaker to leave standby after an input was written.
    ///
    /// Reports disagree on whether some LS50 Wireless II units ignore an input written in
    /// standby; KEF Connect-like clients write `powerOn` first. We write the input directly
    /// (one step on the units that accept it) and fall back to `powerOn` then the input.
    private func confirmWake(on source: SpeakerSource) async throws {
        if try await waitUntilOn() { return }
        log.info("still in standby after writing \(source.rawValue, privacy: .public); trying powerOn first")
        try await perform { try await $0.set(APIPath.physicalSource, to: .physicalSource(.powerOn)) }
        _ = try await waitUntilOn()
        try await perform { try await $0.set(APIPath.physicalSource, to: .physicalSource(.input(source))) }
        guard try await waitUntilOn() else { throw KEFError.wakeFailed }
    }

    /// Reads the input until it isn't `standby`, for at most ``Timing/wakeTimeout``.
    private func waitUntilOn() async throws -> Bool {
        let deadline = ContinuousClock.now + timing.wakeTimeout
        while true {
            do {
                // A waking speaker may drop connections: that doesn't mean the link is lost.
                let value = try await perform(reportsLinkLoss: false) { try await $0.get(APIPath.physicalSource) }
                if PhysicalSource(rawValue: value.stringValue ?? "standby").isOn { return true }
            } catch let error as KEFError where error.isConnectivity {
                // A waking speaker may drop connections; keep trying until the deadline.
                log.debug("read while waking failed: \(error, privacy: .public)")
            }
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: timing.wakeCheckInterval)
        }
    }

    // MARK: - Follow-up reads

    private enum FollowUp: Hashable {
        case echoCheck, refreshAfterSourceChange
    }

    private func scheduleEchoCheck() {
        scheduleFollowUp(.echoCheck, after: timing.echoWindow) { client in
            try await client.verifyEchoes()
        }
    }

    private func scheduleFollowUp(
        _ kind: FollowUp, after delay: Duration = .zero,
        _ body: @escaping @Sendable (isolated SpeakerClient) async throws -> Void
    ) {
        followUps[kind]?.cancel()
        // A finished task stays in the dictionary until replaced (at most one per kind).
        followUps[kind] = Task {
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                try await body(self)
            } catch is CancellationError {
            } catch {
                self.log.debug("follow-up \(String(describing: kind), privacy: .public) failed: \(error, privacy: .public)")
            }
        }
    }

    /// After the echo window: if the speaker reported a value we hid, read the real one.
    private func verifyEchoes() async throws {
        let volumeMismatch = volumeGuard.takeSuppressedMismatch()
        let muteMismatch = muteGuard.takeSuppressedMismatch()
        if volumeMismatch { try await rereadVolume() }
        if muteMismatch {
            let muted = try await perform { try await $0.get(APIPath.mute) }
            try Task.checkCancellation()
            if let muted = muted.boolValue, !muteGuard.shouldIgnore(muted) { state?.isMuted = muted }
            publish()
        }
    }

    private func rereadVolume() async throws {
        let volume = try await perform { try await $0.get(APIPath.volume) }
        try Task.checkCancellation()
        apply(volume, at: APIPath.volume)
        publish()
    }

    // MARK: - Reads

    private func readState(_ transport: any SpeakerTransport) async throws -> SpeakerState {
        let name = try await transport.get(APIPath.deviceName).stringValue
        let physical = try await transport.get(APIPath.physicalSource).stringValue.map(PhysicalSource.init(rawValue:))
        let volume = try await transport.get(APIPath.volume).intValue
        let muted = try await transport.get(APIPath.mute).boolValue
        guard let physical, let volume, let muted else {
            throw KEFError.invalidResponse("incomplete state")
        }
        // The speaker's own limit. Older firmware may lack these paths.
        limitEnabled = try await optionalGet(APIPath.volumeLimitEnabled, transport)?.boolValue
        limitMaximum = try await optionalGet(APIPath.maximumVolume, transport)?.intValue
        var state = SpeakerState(
            name: name ?? identity.name, isOn: false, source: nil, lastActiveSource: nil,
            volume: volume, isMuted: muted, speakerVolumeLimit: speakerVolumeLimit)
        state.apply(physical)
        return state
    }

    private var speakerVolumeLimit: Int? {
        limitEnabled == true ? limitMaximum : nil
    }

    /// `nil` when the speaker doesn't have the path (HTTP error).
    private func optionalGet(_ path: String, _ transport: any SpeakerTransport) async throws -> TypedValue? {
        do {
            return try await transport.get(path)
        } catch KEFError.http {
            return nil
        }
    }

    /// Adopts a full read, keeping local values a pending write is about to confirm.
    private func merge(_ fresh: SpeakerState) {
        var next = fresh
        if let current = state {
            if volumeGuard.shouldIgnore(fresh.volume) { next.volume = current.volume }
            if muteGuard.shouldIgnore(fresh.isMuted) { next.isMuted = current.isMuted }
        }
        next.lastActiveSource = fresh.source ?? lastActiveSource
        lastActiveSource = next.lastActiveSource
        state = next
    }

    // MARK: - Connection

    /// Runs `operation` on the current transport. A connectivity failure drops the transport,
    /// reconnects (re-locating the speaker if its address changed) and retries once.
    ///
    /// While live, a connectivity failure also marks the link unreachable at once and restarts
    /// the live loop, instead of leaving the status `.live` until the long poll times out.
    private func perform<T: Sendable>(
        reportsLinkLoss: Bool = true,
        _ operation: (any SpeakerTransport) async throws -> T
    ) async throws -> T {
        try await perform(reportsLinkLoss: reportsLinkLoss, firstAttemptTimeout: nil) { transport, _ in
            try await operation(transport)
        }
    }

    /// - Parameter firstAttemptTimeout: passed to the first attempt; the retry gets `nil` (the default timeout).
    private func perform<T: Sendable>(
        reportsLinkLoss: Bool = true,
        firstAttemptTimeout: Duration?,
        _ operation: (any SpeakerTransport, Duration?) async throws -> T
    ) async throws -> T {
        do {
            let current = try await connection()
            do {
                return try await operation(current, firstAttemptTimeout)
            } catch let error as KEFError where error.isConnectivity {
                log.debug("request failed (\(error, privacy: .public)), reconnecting")
                dropTransport()
                if reportsLinkLoss { linkLost(error) }
                return try await operation(try await connection(), nil)
            }
        } catch let error as KEFError where error.isConnectivity {
            if reportsLinkLoss { linkLost(error) }
            throw error
        }
    }

    /// A command found the speaker unreachable while live: say so now and resynchronize.
    private func linkLost(_ error: KEFError) {
        guard liveTask != nil, status == .live else { return }
        log.info("command failed while live (\(error, privacy: .public)); restarting the live loop")
        status = .unreachable(error)
        publish()
        liveTask?.cancel()
        startLiveLoop()
    }

    /// The transport, connecting if needed. Concurrent callers share one attempt.
    private func connection() async throws -> any SpeakerTransport {
        while true {
            if let transport { return transport }
            let attempt = connecting ?? startConnecting()
            do {
                // Waiting doesn't cancel the shared attempt when this caller is cancelled:
                // others may be waiting for it too.
                let established = try await attempt.value
                try Task.checkCancellation()
                return established
            } catch is CancellationError where !Task.isCancelled {
                // The attempt was abandoned (network change, live stopped): start a new one.
                continue
            }
        }
    }

    private func startConnecting() -> Task<any SpeakerTransport, Error> {
        connectGeneration += 1
        let generation = connectGeneration
        let task = Task { try await self.establishAndAdopt(generation) }
        connecting = task
        return task
    }

    private func establishAndAdopt(_ generation: Int) async throws -> any SpeakerTransport {
        do {
            let established = try await establish()
            guard !Task.isCancelled, generation == connectGeneration else {
                established.disconnect()
                throw CancellationError()
            }
            connecting = nil
            transport = established
            return established
        } catch {
            if generation == connectGeneration { connecting = nil }
            throw error
        }
    }

    /// Cancels the shared connection attempt; whoever waits for it starts a new one if still needed.
    private func abandonConnect() {
        connecting?.cancel()
        connecting = nil
        connectGeneration += 1
    }

    /// Connects at the last known address, else finds the speaker again by MAC through Bonjour.
    /// Any failure at the old address counts: after a DHCP change it may belong to a printer
    /// serving a web page, which says nothing about where the speaker went.
    private func establish() async throws -> any SpeakerTransport {
        var failure: Error = KEFError.notFound
        if let host {
            do {
                return try await openVerified(host)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error
            }
        }
        try Task.checkCancellation()
        log.info("looking for \(self.identity.id, privacy: .public) on the network")
        guard let found = await locate(identity.id) else { throw failure }
        try Task.checkCancellation()
        let transport: any SpeakerTransport
        do {
            transport = try await openVerified(found)
        } catch {
            throw found == host ? failure : error
        }
        if found != host {
            host = found
            publish()
        }
        return transport
    }

    private func openVerified(_ host: String) async throws -> any SpeakerTransport {
        let (transport, mac) = try await open(host)
        // A device that doesn't say which speaker it is can't be trusted with our commands.
        guard let mac else {
            transport.disconnect()
            throw KEFError.wrongDevice(found: nil)
        }
        if mac != identity.id {
            transport.disconnect()
            throw KEFError.wrongDevice(found: mac)
        }
        return transport
    }

    private func dropTransport() {
        transport?.disconnect()
        transport = nil
    }

    private func publish() {
        broadcaster.publish(SpeakerSnapshot(state: state, status: status, host: host))
    }
}

extension SpeakerClient {
    typealias Opener = @Sendable (_ host: String) async throws -> (transport: any SpeakerTransport, mac: String?)
    typealias Locator = @Sendable (_ mac: String) async -> String?

    struct Timing: Sendable {
        /// Long-poll hold requested from the speaker (`pollQueue?timeout=`). Measured on an
        /// LS50 Wireless II, firmware 4.1.192, 2026-12-02: holds of 25, 50, 100, 200 and 300 s
        /// are all honoured to within 0.1 s (`timeout=0` holds about 15 s), and back-to-back
        /// 100 s holds keep the same queue. An *unpolled* queue survives 55 s and is gone at
        /// 60 s ("Unknown queue id!"), which only bounds the gap between two polls.
        /// Longer holds are reliable but delay noticing a speaker that vanished silently
        /// (unplugged: no TCP reset) to hold + 15 s; 120 s is 30 wakeups an hour with that
        /// detection under about two minutes.
        var pollHold: Duration = .seconds(120)
        /// Polls answered faster than this without events are treated as a misbehaving hold.
        var minimumPollInterval: Duration = .seconds(1)
        var retryMinimum: Duration = .seconds(1)
        var retryMaximum: Duration = .seconds(30)
        /// Volume/mute events within this window after a local write are echoes.
        var echoWindow: Duration = .milliseconds(800)
        var wakeTimeout: Duration = .seconds(6)
        var wakeCheckInterval: Duration = .milliseconds(500)
        /// The speaker may apply its default volume about a second after an input change.
        var sourceSettleDelay: Duration = .milliseconds(1500)
        /// First attempt of a volume write. Signed writes took about 15 ms on an LS50 Wireless II
        /// (firmware 4.1.192), and a 401 for an unknown user came back at once; a speaker that
        /// stays silent this long is gone, and the UI should learn it now, not after 20 s.
        var volumeWriteTimeout: Duration = .seconds(3)
    }
}
