import Foundation
import Synchronization

@testable import KEFKit

/// Scripted ``HTTPClient`` recording what it was asked to send.
final class FakeHTTPClient: HTTPClient {
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse
    private let log = Mutex<[HTTPRequest]>([])

    init(_ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    var requests: [HTTPRequest] { log.withLock { $0 } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        log.withLock { $0.append(request) }
        return try await handler(request)
    }

    func disconnect() {}
}

extension HTTPResponse {
    static func json(_ text: String) -> HTTPResponse {
        HTTPResponse(status: 200, body: Data(text.utf8), contentType: "application/json")
    }
}

final class Counter: Sendable {
    private let value = Mutex(0)
    @discardableResult func increment() -> Int { value.withLock { $0 += 1; return $0 } }
    var count: Int { value.withLock { $0 } }
}

/// In-memory speaker implementing the API like the real one: values, writes, event queues.
final class FakeSpeaker: SpeakerTransport {
    enum WakeBehaviour: Sendable {
        /// An input written in standby wakes the speaker.
        case direct
        /// An input written in standby is ignored until `powerOn` was written.
        case needsPowerOn
    }

    struct Storage {
        var values: [String: TypedValue]
        var writes: [(path: String, value: TypedValue)] = []
        var queues: [String: [SpeakerEvent]] = [:]
        var subscriptions = 0
        var polls = 0
        var reads = 0
        var writesBlocked = false
        var writesInFlight = 0
        var wake: WakeBehaviour = .direct
        /// Requests get no answer and time out (unplugged speaker).
        var silent = false
        /// Timeouts of the writes that timed out (`nil` = the transport's default).
        var timedOutWrites: [Duration?] = []
    }

    let host: String
    let state: Mutex<Storage>

    init(host: String = "10.0.0.9", volume: Int = 20, source: String = "wifi") {
        self.host = host
        state = Mutex(Storage(values: [
            APIPath.deviceName: .string("Desk"),
            APIPath.physicalSource: .physicalSource(PhysicalSource(rawValue: source)),
            APIPath.volume: .i32(volume),
            APIPath.mute: .bool(false),
            APIPath.volumeLimitEnabled: .bool(false),
            APIPath.maximumVolume: .i32(100),
        ]))
    }

    var writes: [(path: String, value: TypedValue)] { state.withLock { $0.writes } }
    var volumeWrites: [Int] { writes.filter { $0.path == APIPath.volume }.compactMap { $0.value.intValue } }
    var sourceWrites: [String] { writes.filter { $0.path == APIPath.physicalSource }.compactMap { $0.value.stringValue } }

    /// A change made by someone else (another app, the remote).
    func externalChange(_ path: String, _ value: TypedValue, notify: Bool = true) {
        state.withLock { storage in
            storage.values[path] = value
            if notify { Self.notify(&storage, SpeakerEvent(path: path, value: value)) }
        }
    }

    func emit(_ event: SpeakerEvent) {
        state.withLock { Self.notify(&$0, event) }
    }

    /// Forgets every queue, as the speaker does for queues nobody polled for a minute.
    func expireQueues() {
        state.withLock { $0.queues = [:] }
    }

    private static func notify(_ storage: inout Storage, _ event: SpeakerEvent) {
        for id in storage.queues.keys { storage.queues[id]!.append(event) }
    }

    // MARK: SpeakerTransport

    var isSilent: Bool { state.withLock { $0.silent } }

    /// Unplugged: no answer and no reset, so the request times out.
    private func timeOut(after timeout: Duration?) async throws -> Never {
        try await Task.sleep(for: timeout ?? .milliseconds(200))
        throw KEFError.timedOut
    }

    func get(_ path: String) async throws -> TypedValue {
        if isSilent { try await timeOut(after: nil) }
        return try state.withLock { storage in
            storage.reads += 1
            guard let value = storage.values[path] else { throw KEFError.http(status: 500, message: "no node \(path)") }
            return value
        }
    }

    func set(_ path: String, to value: TypedValue, timeout: Duration?) async throws {
        if isSilent {
            state.withLock { $0.timedOutWrites.append(timeout) }
            try await timeOut(after: timeout)
        }
        state.withLock { $0.writesInFlight += 1 }
        while state.withLock({ $0.writesBlocked }) { try await Task.sleep(for: .milliseconds(2)) }
        state.withLock { storage in
            storage.writesInFlight -= 1
            storage.writes.append((path, value))
            var applied = value
            if path == APIPath.physicalSource, storage.wake == .needsPowerOn,
                storage.values[path]?.stringValue == "standby", value.stringValue != "powerOn"
            {
                return  // ignored in standby
            }
            if path == APIPath.physicalSource, value.stringValue == "powerOn" {
                applied = .physicalSource(.powerOn)
            }
            storage.values[path] = applied
            Self.notify(&storage, SpeakerEvent(path: path, value: applied))
        }
    }

    func pair() async throws {}

    func subscribe(to paths: [String]) async throws -> String {
        if isSilent { try await timeOut(after: nil) }
        return state.withLock { storage in
            storage.subscriptions += 1
            let id = "{q\(storage.subscriptions)}"
            storage.queues[id] = []
            return id
        }
    }

    func poll(queue: String, hold: Duration) async throws -> [SpeakerEvent] {
        let deadline = ContinuousClock.now + hold
        state.withLock { $0.polls += 1 }
        while true {
            let events: [SpeakerEvent]? = state.withLock { storage in
                guard let pending = storage.queues[queue] else { return nil }
                storage.queues[queue] = []
                return pending
            }
            guard let events else { throw KEFError.http(status: 400, message: "Unknown queue id!") }
            if isSilent { try await timeOut(after: hold) }
            if !events.isEmpty || ContinuousClock.now >= deadline { return events }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func disconnect() {}
}

/// Polls `condition` until it holds or the timeout expires.
func eventually(
    timeout: Duration = .seconds(3), _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
