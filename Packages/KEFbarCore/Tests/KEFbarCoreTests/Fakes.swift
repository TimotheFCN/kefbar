import Foundation
import KEFKit
import Observation
import Synchronization
import SystemVolumeKit

@testable import KEFbarCore

/// A speaker client that records commands and publishes snapshots on demand.
final class FakeSpeaker: SpeakerControlling {
    enum Call: Equatable {
        case setLive(Bool), networkChanged, refresh, checkReachable, pair, setVolume(Int), setMuted(Bool)
        case setSource(SpeakerSource), setPower(Bool)
        /// A volume write reached the speaker (only recorded with `volumeWriteDelay`).
        case volumeWritten(Int)
    }

    /// When set, volume writes reach the speaker this long after ``setVolume(_:)`` returns,
    /// like the real client's background writer.
    let volumeWriteDelay: Duration?
    private let pendingWrites = Mutex<[Task<Void, Never>]>([])

    let identity: SpeakerIdentity
    private let storage: Mutex<(snapshot: SpeakerSnapshot, calls: [Call], continuations: [AsyncStream<SpeakerSnapshot>.Continuation])>
    let failCommands = Atomic<Bool>(false)

    init(
        identity: SpeakerIdentity, state: SpeakerState?, status: SpeakerLinkStatus = .idle, host: String? = "10.0.0.2",
        volumeWriteDelay: Duration? = nil
    ) {
        self.identity = identity
        self.volumeWriteDelay = volumeWriteDelay
        storage = Mutex((SpeakerSnapshot(state: state, status: status, host: host), [], []))
    }

    var calls: [Call] { storage.withLock { $0.calls } }
    var snapshot: SpeakerSnapshot { storage.withLock { $0.snapshot } }

    var updates: AsyncStream<SpeakerSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: SpeakerSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        storage.withLock {
            continuation.yield($0.snapshot)
            $0.continuations.append(continuation)
        }
        return stream
    }

    /// Changes the published snapshot (as if the speaker reported something).
    func publish(_ change: (inout SpeakerSnapshot) -> Void) {
        let (snapshot, continuations) = storage.withLock { value in
            change(&value.snapshot)
            return (value.snapshot, value.continuations)
        }
        for continuation in continuations { continuation.yield(snapshot) }
    }

    private func record(_ call: Call) { storage.withLock { $0.calls.append(call) } }

    private func failIfAsked() throws {
        if failCommands.load(ordering: .relaxed) { throw KEFError.unreachable(detail: "fake") }
    }

    func setLive(_ live: Bool) async {
        record(.setLive(live))
        publish { $0.status = live ? .live : .idle }
    }
    func networkChanged() async { record(.networkChanged) }
    func refresh() async throws -> SpeakerState {
        record(.refresh)
        try failIfAsked()
        return snapshot.state!
    }
    func checkReachable() async -> Bool {
        record(.checkReachable)
        return !failCommands.load(ordering: .relaxed)
    }
    func pair() async throws {
        record(.pair)
        try failIfAsked()
    }
    func setVolume(_ level: Int) async {
        record(.setVolume(level))
        publish { $0.state?.volume = level }
        if let volumeWriteDelay {
            let write = Task { [self] in
                try? await Task.sleep(for: volumeWriteDelay)
                record(.volumeWritten(level))
            }
            pendingWrites.withLock { $0.append(write) }
        }
    }
    func waitForPendingVolume() async {
        for write in pendingWrites.withLock({ $0 }) { await write.value }
    }
    func setMuted(_ muted: Bool) async throws {
        record(.setMuted(muted))
        try failIfAsked()
        publish { $0.state?.isMuted = muted }
    }
    func setSource(_ source: SpeakerSource) async throws {
        record(.setSource(source))
        try failIfAsked()
        publish { $0.state?.isOn = true; $0.state?.source = source; $0.state?.lastActiveSource = source }
    }
    func setPower(on: Bool, defaultSource: SpeakerSource) async throws {
        record(.setPower(on))
        try failIfAsked()
        publish { $0.state?.isOn = on; $0.state?.source = on ? defaultSource : nil }
    }
}

@MainActor
@Observable
final class FakeOutputs: OutputDeviceProviding {
    var devices: [AudioOutputDevice]
    var defaultOutput: AudioOutputDevice?

    init(devices: [AudioOutputDevice], defaultOutput: AudioOutputDevice?) {
        self.devices = devices
        self.defaultOutput = defaultOutput
    }

    func device(matching preferred: PreferredOutputDevice) -> AudioOutputDevice? {
        preferred.match(in: devices)
    }

    func isDefaultOutput(_ preferred: PreferredOutputDevice) -> Bool {
        guard let defaultOutput, let match = device(matching: preferred) else { return false }
        return match.uid == defaultOutput.uid
    }
}

@MainActor
@Observable
final class FakeKeySource: VolumeKeySource {
    let events: AsyncStream<VolumeKeyEvent>
    let continuation: AsyncStream<VolumeKeyEvent>.Continuation
    private(set) var isStarted = false
    var isCapturing: Bool { isStarted && availability == .available }
    var availability: VolumeKeyCaptureAvailability = .available
    var permissionSettingsName: String? = "Device Control and Data Access"
    private(set) var startCount = 0
    private(set) var refreshCount = 0

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    func start() { isStarted = true; startCount += 1 }
    func stop() { isStarted = false }
    func refreshAvailability() { refreshCount += 1 }
    func requestPermission() {}
    func openPermissionSettings() {}
    func startWatchingForPermissionGrant() {}
    func stopWatchingForPermissionGrant() {}
}

@MainActor
final class FakeIndicator: VolumeIndicatorPresenting {
    private(set) var shown: [(IndicatorContent, String)] = []
    var last: IndicatorContent? { shown.last?.0 }
    func show(_ content: IndicatorContent, speakerName: String) { shown.append((content, speakerName)) }
}

enum Fixtures {
    static let adapter = AudioOutputDevice(uid: "usb-adapter", name: "USB Optical Adapter", transportType: .usb, hasVolumeControl: false)
    static let builtIn = AudioOutputDevice(uid: "builtin", name: "MacBook Pro Speakers", transportType: .builtIn, hasVolumeControl: true)
    static let identity = SpeakerIdentity(id: "84:17:15:AB:CD:EF", name: "Living Room", modelCode: "SP4025", firmwareVersion: "4.1.192")
    static let identity2 = SpeakerIdentity(id: "84:17:15:00:00:01", name: "Bureau", modelCode: "SP4041")

    static func state(volume: Int = 25, isOn: Bool = true, muted: Bool = false) -> SpeakerState {
        SpeakerState(
            name: "Living Room", isOn: isOn, source: isOn ? .optical : nil, lastActiveSource: .optical,
            volume: volume, isMuted: muted, speakerVolumeLimit: nil)
    }
}

/// Lets queued main-actor work and lane jobs run.
@MainActor
func settle(_ models: [SpeakerModel] = []) async {
    for _ in 0..<5 {
        for model in models { await model.drain() }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(5))
    }
}
