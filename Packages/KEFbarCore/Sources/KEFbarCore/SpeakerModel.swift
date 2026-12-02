import Foundation
import KEFKit
import Observation
import SystemVolumeKit

/// One paired speaker as the UI sees it: its settings, its client's latest snapshot, and the
/// commands the panel and the keys send. Volume and mute are optimistic: the UI shows the new
/// value at once and the client coalesces the network writes.
@MainActor
@Observable
public final class SpeakerModel: Identifiable {
    public enum PendingAction: Equatable, Sendable {
        case power(on: Bool)
        case source(SpeakerSource)
    }

    public nonisolated let id: String
    @ObservationIgnored public let client: any SpeakerControlling
    /// Mirror of the stored settings, pushed by ``AppModel``. Change settings through the app model.
    public internal(set) var settings: SpeakerSettings
    public private(set) var snapshot: SpeakerSnapshot
    /// A power or input change in progress (they can take seconds when the speaker wakes).
    public private(set) var pendingAction: PendingAction?
    /// The last command failure, for display; cleared by the next success.
    public private(set) var lastError: String?
    /// Whether the app currently asks the client to stay live.
    public private(set) var isLive = false

    /// Local values shown until the speaker confirms them (or a short grace period ends).
    private var volumeOverride: Int?
    private var muteOverride: Bool?
    @ObservationIgnored private var overrideExpiry: Task<Void, Never>?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    /// Quick, ordered actor calls (live switch, volume): never wait on the network.
    @ObservationIgnored private let fastLane: SerialLane
    /// Ordered commands that wait on the network (mute, input, power).
    @ObservationIgnored private let slowLane: SerialLane
    @ObservationIgnored var onSnapshot: ((SpeakerModel) -> Void)?
    /// How long a local volume/mute value wins over contradicting snapshots.
    @ObservationIgnored var overrideGracePeriod: Duration = .milliseconds(1500)

    public init(settings: SpeakerSettings, client: any SpeakerControlling) {
        self.id = settings.id
        self.settings = settings
        self.client = client
        self.snapshot = client.snapshot
        self.fastLane = SerialLane()
        self.slowLane = SerialLane()
        updatesTask = Task { [weak self, updates = client.updates] in
            for await snapshot in updates {
                guard let self else { return }
                self.receive(snapshot)
            }
        }
    }

    isolated deinit {
        updatesTask?.cancel()
        overrideExpiry?.cancel()
    }

    // MARK: - State for display

    /// The speaker's real name, as set in KEF Connect.
    public var name: String { snapshot.state?.name ?? settings.identity.name }
    public var availability: SpeakerAvailability { SpeakerAvailability(snapshot) }
    public var state: SpeakerState? { snapshot.state }
    /// Current speaker level (0...100), including a local change not confirmed yet.
    public var level: Int { volumeOverride ?? snapshot.state?.volume ?? 0 }
    public var isMuted: Bool { muteOverride ?? snapshot.state?.isMuted ?? false }
    /// 0...100 on the user's scale (100 = their maximum). Above the maximum reads as 100.
    public var percent: Double { settings.scale.percent(forLevel: level) }
    public var host: String? { snapshot.host ?? settings.lastHost }
    public var modelName: String? { settings.identity.modelName ?? settings.identity.modelCode }
    /// The input to wake on when none is known.
    public var defaultSource: SpeakerSource {
        snapshot.state?.lastActiveSource ?? settings.lastActiveSource ?? settings.supportedInputs.first ?? .wifi
    }

    // MARK: - Commands

    /// Sets the volume from the user's scale (slider). Never exceeds the maximum.
    public func setPercent(_ percent: Double) {
        let scale = settings.scale
        let target = scale.level(forPercent: percent)
        // Above the maximum (set elsewhere) the display already says 100 %: only a real move lowers it.
        if target == min(level, scale.maximum) { return }
        setLevel(target)
    }

    /// Sets the speaker level, clamped to 0...maximum.
    public func setLevel(_ level: Int) {
        let clamped = min(max(level, 0), settings.maximumVolume)
        volumeOverride = clamped
        extendOverrides()
        let client = client
        fastLane.enqueue { await client.setVolume(clamped) }
    }

    /// Unmuting never makes the speaker audible above the maximum: a higher level (set from the
    /// KEF app or the remote) is lowered first, and the unmute is written only after every volume
    /// change sent before it.
    public func setMuted(_ muted: Bool) {
        if !muted, level > settings.maximumVolume { setLevel(settings.maximumVolume) }
        muteOverride = muted
        extendOverrides()
        let client = client
        slowLane.enqueue { [weak self] in
            do {
                // The lanes run independently: wait for the volume writes queued so far.
                if !muted { await self?.volumeWritesSent() }
                try await client.setMuted(muted)
                await self?.commandSucceeded()
            } catch {
                await self?.commandFailed(error, revertingMute: true)
            }
        }
    }

    public func toggleMute() { setMuted(!isMuted) }

    /// Switches input; from standby this wakes the speaker on that input.
    public func select(_ source: SpeakerSource) {
        guard pendingAction == nil else { return }
        pendingAction = .source(source)
        let client = client
        slowLane.enqueue { [weak self] in
            do {
                try await client.setSource(source)
                await self?.commandSucceeded()
            } catch {
                await self?.commandFailed(error)
            }
        }
    }

    public func setPower(on: Bool) {
        guard pendingAction == nil else { return }
        pendingAction = .power(on: on)
        let client = client
        let source = defaultSource
        slowLane.enqueue { [weak self] in
            do {
                try await client.setPower(on: on, defaultSource: source)
                await self?.commandSucceeded()
            } catch {
                await self?.commandFailed(error)
            }
        }
    }

    public func togglePower() { setPower(on: snapshot.state?.isOn != true) }

    /// Reconnect now (unreachable speaker): skips the client's retry backoff.
    public func retry() {
        lastError = nil
        let client = client
        let live = isLive
        fastLane.enqueue {
            await client.networkChanged()
            if !live { _ = try? await client.refresh() }
        }
    }

    // MARK: - Lifecycle (driven by AppModel)

    func setLive(_ live: Bool) {
        guard live != isLive else { return }
        isLive = live
        let client = client
        fastLane.enqueue { await client.setLive(live) }
    }

    func networkChanged() {
        let client = client
        fastLane.enqueue { await client.networkChanged() }
    }

    /// Before removal: stop the live loop (it retains the client) and drain the lanes.
    func shutDown() {
        isLive = false
        let client = client
        fastLane.enqueue { await client.setLive(false) }
        fastLane.finish()
        slowLane.finish()
        updatesTask?.cancel()
        overrideExpiry?.cancel()
    }

    /// Waits until every command enqueued so far has run (tests).
    func drain() async {
        await fastLane.drain()
        await slowLane.drain()
    }

    // MARK: - Private

    /// Returns once every volume enqueued so far has been sent (or failed).
    private func volumeWritesSent() async {
        await fastLane.drain()
        await client.waitForPendingVolume()
    }

    private func receive(_ snapshot: SpeakerSnapshot) {
        if let override = volumeOverride, snapshot.state?.volume == override { volumeOverride = nil }
        if let override = muteOverride, snapshot.state?.isMuted == override { muteOverride = nil }
        if snapshot != self.snapshot {
            self.snapshot = snapshot
            onSnapshot?(self)
        }
    }

    private func extendOverrides() {
        overrideExpiry?.cancel()
        let grace = overrideGracePeriod
        overrideExpiry = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            self.volumeOverride = nil
            self.muteOverride = nil
            // Show whatever the client has now (a speaker-side clamp, a failed write).
            self.receive(self.client.snapshot)
        }
    }

    private func commandSucceeded() {
        pendingAction = nil
        lastError = nil
    }

    private func commandFailed(_ error: any Error, revertingMute: Bool = false) {
        pendingAction = nil
        if revertingMute { muteOverride = nil }
        lastError = UserFacingError.message(for: error)
    }
}

/// Runs async closures one after another, in the order they were enqueued.
@MainActor
final class SerialLane {
    private let continuation: AsyncStream<@Sendable () async -> Void>.Continuation
    private let worker: Task<Void, Never>
    private var enqueued = 0
    private var completed = 0
    private var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init() {
        let (stream, continuation) = AsyncStream<@Sendable () async -> Void>.makeStream()
        self.continuation = continuation
        let counter = Counter()
        worker = Task.detached {
            for await job in stream {
                await job()
                await counter.tick()
            }
        }
        counter.lane = self
    }

    func enqueue(_ job: @escaping @Sendable () async -> Void) {
        enqueued += 1
        continuation.yield(job)
    }

    func finish() { continuation.finish() }

    func drain() async {
        guard completed < enqueued else { return }
        let target = enqueued
        await withCheckedContinuation { waiters.append((target, $0)) }
    }

    fileprivate func didComplete() {
        completed += 1
        let ready = waiters.filter { $0.target <= completed }
        waiters.removeAll { $0.target <= completed }
        for waiter in ready { waiter.continuation.resume() }
    }

    @MainActor
    private final class Counter: Sendable {
        weak var lane: SerialLane?
        func tick() { lane?.didComplete() }
    }
}
