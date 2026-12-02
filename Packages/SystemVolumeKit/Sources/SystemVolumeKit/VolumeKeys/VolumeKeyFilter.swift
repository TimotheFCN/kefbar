/// Decides, per volume key event, whether to swallow it and whether to report it. Pure state machine
/// driven by the event tap; holds no system resources.
///
/// Rules:
/// - The decision is made on key down. A key up (and any auto-repeat) is swallowed only if the down
///   of the same press was swallowed: on macOS 27, Control Center acts as if a key is stuck when
///   it sees a down without its up, or an up without its down.
/// - Option alone + a volume key is the macOS shortcut for Sound settings and always passes through.
/// - While the app can't take reports (`appIsResponsive` false: its main thread is stuck), new
///   presses pass through so the keys keep working as usual; presses already swallowed still
///   complete, silently.
/// - Some keyboards emit a duplicate press 2–4 ms after the real one (seen on macOS 27.2). A
///   non-repeat down of the same key within `duplicateWindow` gets the same swallow decision as the
///   original but is not reported.
struct VolumeKeyFilter {
    enum Decision: Equatable {
        case passThrough
        /// Swallow the event; report `event` to the app if non-nil.
        case swallow(VolumeKeyEvent?)
    }

    static let duplicateWindowNanoseconds: UInt64 = 20_000_000

    /// When false, no new press is swallowed, but presses already swallowed are completed (their
    /// repeats and ups are swallowed silently) so macOS never sees half a press.
    var isCapturing = false

    /// Swallowed downs per key still waiting for their up. More than one only with duplicate presses.
    private var pendingUps: [VolumeKey: Int] = [:]
    private var lastPress: [VolumeKey: (timestamp: UInt64, swallowed: Bool)] = [:]

    var hasPendingKeyUps: Bool { !pendingUps.isEmpty }

    mutating func reset() {
        pendingUps = [:]
        lastPress = [:]
    }

    /// - Parameters:
    ///   - timestamp: event time in nanoseconds (`CGEvent.timestamp`).
    ///   - appIsResponsive: whether the app is taking the reports (see ``ReportWatchdog``).
    mutating func decide(
        key: VolumeKey, isDown: Bool, isRepeat: Bool, modifiers: VolumeKeyModifiers, timestamp: UInt64,
        appIsResponsive: Bool = true
    ) -> Decision {
        guard isDown else {
            guard let count = pendingUps[key] else { return .passThrough }
            pendingUps[key] = count > 1 ? count - 1 : nil
            return .swallow(nil)
        }

        if isRepeat {
            guard pendingUps[key] != nil else { return .passThrough }
            let event = VolumeKeyEvent(key: key, isRepeat: true, isFineStep: modifiers.isFineStep)
            return .swallow(isCapturing && appIsResponsive ? event : nil)
        }

        if let last = lastPress[key], timestamp >= last.timestamp,
           timestamp - last.timestamp < Self.duplicateWindowNanoseconds {
            guard last.swallowed else { return .passThrough }
            pendingUps[key, default: 0] += 1
            return .swallow(nil)
        }

        let swallow = isCapturing && appIsResponsive && !modifiers.isSystemShortcut
        lastPress[key] = (timestamp, swallow)
        // A fresh press ends any earlier press of this key, even if its up was never seen.
        pendingUps[key] = swallow ? 1 : nil
        guard swallow else { return .passThrough }
        return .swallow(VolumeKeyEvent(key: key, isRepeat: false, isFineStep: modifiers.isFineStep))
    }
}
