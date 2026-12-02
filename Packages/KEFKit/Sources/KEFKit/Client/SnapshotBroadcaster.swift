import Foundation
import Synchronization

/// Fans snapshots out to any number of `AsyncStream`s. A new stream starts with the
/// current snapshot; a slow consumer only ever sees the newest one.
final class SnapshotBroadcaster: Sendable {
    private struct Storage {
        var current: SpeakerSnapshot
        var continuations: [UUID: AsyncStream<SpeakerSnapshot>.Continuation] = [:]
    }

    private let storage: Mutex<Storage>

    init(_ initial: SpeakerSnapshot) {
        storage = Mutex(Storage(current: initial))
    }

    var current: SpeakerSnapshot {
        storage.withLock { $0.current }
    }

    func subscribe() -> AsyncStream<SpeakerSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: SpeakerSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.storage.withLock { _ = $0.continuations.removeValue(forKey: id) }
        }
        let current = storage.withLock { storage in
            storage.continuations[id] = continuation
            return storage.current
        }
        continuation.yield(current)
        return stream
    }

    /// Callers must serialize calls (the client publishes from its actor).
    func publish(_ snapshot: SpeakerSnapshot) {
        let continuations = storage.withLock { storage -> [AsyncStream<SpeakerSnapshot>.Continuation] in
            guard storage.current != snapshot else { return [] }
            storage.current = snapshot
            return Array(storage.continuations.values)
        }
        for continuation in continuations { continuation.yield(snapshot) }
    }

    func finish() {
        let continuations = storage.withLock { storage in
            defer { storage.continuations = [:] }
            return Array(storage.continuations.values)
        }
        for continuation in continuations { continuation.finish() }
    }
}
