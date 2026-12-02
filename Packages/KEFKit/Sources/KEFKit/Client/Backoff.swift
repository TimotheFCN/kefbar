/// Exponential backoff: min, 2×min, … capped at max.
struct Backoff: Sendable {
    let minimum: Duration
    let maximum: Duration
    private var next: Duration?

    init(minimum: Duration, maximum: Duration) {
        self.minimum = minimum
        self.maximum = maximum
    }

    mutating func nextDelay() -> Duration {
        let delay = next ?? minimum
        next = Swift.min(delay * 2, maximum)
        return delay
    }

    mutating func reset() {
        next = nil
    }
}
