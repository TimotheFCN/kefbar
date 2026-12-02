import KEFKit
import Observation
import SystemVolumeKit

/// The speaker commands KEFbar uses. ``SpeakerClient`` is the real one; tests use fakes.
public protocol SpeakerControlling: AnyObject, Sendable {
    var identity: SpeakerIdentity { get }
    var updates: AsyncStream<SpeakerSnapshot> { get }
    var snapshot: SpeakerSnapshot { get }
    func setLive(_ live: Bool) async
    func networkChanged() async
    @discardableResult func refresh() async throws -> SpeakerState
    /// One bounded check that the speaker answers, without changing the link status.
    func checkReachable() async -> Bool
    func pair() async throws
    func setVolume(_ level: Int) async
    /// Returns once every volume passed to ``setVolume(_:)`` so far has been sent (or failed).
    func waitForPendingVolume() async
    func setMuted(_ muted: Bool) async throws
    func setSource(_ source: SpeakerSource) async throws
    func setPower(on: Bool, defaultSource: SpeakerSource) async throws
}

extension SpeakerClient: SpeakerControlling {}

/// The Mac's output devices. ``OutputDeviceMonitor`` is the real one.
@MainActor
public protocol OutputDeviceProviding: AnyObject, Observable {
    var devices: [AudioOutputDevice] { get }
    var defaultOutput: AudioOutputDevice? { get }
    func device(matching preferred: PreferredOutputDevice) -> AudioOutputDevice?
    func isDefaultOutput(_ preferred: PreferredOutputDevice) -> Bool
}

extension OutputDeviceMonitor: OutputDeviceProviding {}

/// Finds speakers to pair. ``SpeakerDiscovery`` is the real one.
public protocol SpeakerFinding: Sendable {
    func speakers() -> AsyncStream<[DiscoveredSpeaker]>
    func probe(host: String) async throws -> DiscoveredSpeaker
}

extension SpeakerDiscovery: SpeakerFinding {}

/// Shows the on-screen volume indicator.
@MainActor
public protocol VolumeIndicatorPresenting: AnyObject {
    func show(_ content: IndicatorContent, speakerName: String)
}
