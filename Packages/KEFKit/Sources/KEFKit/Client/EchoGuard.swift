/// Hides the speaker's echoes of our own writes.
///
/// While a value is being written, and for a short window after the last write, the
/// speaker reports intermediate values (each step of a slider drag). Applying them
/// would make the UI jump backwards, so values that differ from the last one written
/// locally are ignored; ``suppressedMismatch`` tells the client to verify once the
/// window has passed.
struct EchoGuard<Value: Equatable & Sendable>: Sendable {
    private(set) var lastWritten: Value?
    private var writesInFlight = 0
    private var quietUntil: ContinuousClock.Instant?
    /// A differing value was ignored since the last ``takeSuppressedMismatch()``.
    private(set) var suppressedMismatch = false

    mutating func willWrite(_ value: Value) {
        lastWritten = value
        writesInFlight += 1
    }

    /// A newer local value replaces the one being written (coalesced writes).
    mutating func update(_ value: Value) {
        lastWritten = value
    }

    mutating func didWrite(window: Duration, now: ContinuousClock.Instant = .now) {
        writesInFlight = max(0, writesInFlight - 1)
        quietUntil = now + window
    }

    func isActive(now: ContinuousClock.Instant = .now) -> Bool {
        writesInFlight > 0 || quietUntil.map { now < $0 } == true
    }

    /// Whether `remote` (from an event or a read) must be ignored.
    mutating func shouldIgnore(_ remote: Value, now: ContinuousClock.Instant = .now) -> Bool {
        guard isActive(now: now), remote != lastWritten else { return false }
        suppressedMismatch = true
        return true
    }

    /// Forces a verification read after the window (e.g. after a failed write).
    mutating func markMismatch() {
        suppressedMismatch = true
    }

    mutating func takeSuppressedMismatch() -> Bool {
        defer { suppressedMismatch = false }
        return suppressedMismatch
    }
}
