/// The speaker API as the client uses it, whatever the firmware's transport regime.
///
/// ``HTTPSpeakerTransport`` implements it over HTTP(S); tests use an in-memory speaker.
protocol SpeakerTransport: Sendable {
    /// IPv4 address the transport talks to.
    var host: String { get }
    func get(_ path: String) async throws -> TypedValue
    /// - Parameter timeout: `nil` for the transport's default (long enough for a slow 401).
    func set(_ path: String, to value: TypedValue, timeout: Duration?) async throws
    /// Creates our API user if the regime needs one (idempotent).
    func pair() async throws
    /// Creates an event queue following `paths`; returns its id.
    func subscribe(to paths: [String]) async throws -> String
    /// Long-polls the queue. Throws ``KEFError/http(status:message:)`` when the speaker lost it.
    func poll(queue: String, hold: Duration) async throws -> [SpeakerEvent]
    /// Closes connections (they reopen on demand).
    func disconnect()
}

extension SpeakerTransport {
    func set(_ path: String, to value: TypedValue) async throws {
        try await set(path, to: value, timeout: nil)
    }
}

/// Opens a transport to a host (probing which regime it speaks).
typealias TransportConnector = @Sendable (_ host: String) async throws -> any SpeakerTransport
