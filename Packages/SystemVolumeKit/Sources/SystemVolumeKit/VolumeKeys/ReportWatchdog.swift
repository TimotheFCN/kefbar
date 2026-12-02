/// Notices, without a timer, that the app stopped taking the key presses the tap reports.
///
/// The tap swallows a press and reports it to the main thread. If the main thread is stuck,
/// swallowed presses would do nothing until the app is killed. The main thread acknowledges
/// every report it handles; when the next key event arrives and a report has waited longer than
/// ``stallThreshold``, the tap passes presses through until acknowledgements catch up.
/// Lives on the tap thread; only the acknowledgement count crosses threads.
struct ReportWatchdog {
    /// How long a report may wait for its acknowledgement before the app counts as stuck.
    static let stallThreshold: UInt64 = 1_000_000_000

    /// Send times (event timestamps, nanoseconds) of the reports not acknowledged yet, oldest first.
    private var unacknowledged: [UInt64] = []
    private var acknowledgedSoFar: UInt64 = 0

    mutating func didReport(at timestamp: UInt64) {
        unacknowledged.append(timestamp)
    }

    /// - Parameters:
    ///   - acknowledged: total acknowledgements received so far (monotonic).
    ///   - now: the current event's timestamp.
    mutating func isAppResponsive(acknowledged: UInt64, now: UInt64) -> Bool {
        if acknowledged > acknowledgedSoFar {
            let newly = Int(min(acknowledged - acknowledgedSoFar, UInt64(unacknowledged.count)))
            unacknowledged.removeFirst(newly)
            acknowledgedSoFar = acknowledged
        }
        guard let oldest = unacknowledged.first, now > oldest else { return true }
        return now - oldest < Self.stallThreshold
    }
}
