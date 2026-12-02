import AppKit
import CoreGraphics
import Synchronization

/// Owns the CGEventTap and runs on `RunLoopThread.eventTap`.
///
/// Every stored property is touched only on that thread: public entry points hop there with
/// `perform`, and the tap callback runs there because its run loop source is attached there. That
/// confinement is what makes the `@unchecked Sendable` sound. Results go back through `send`,
/// asynchronously; nothing here ever waits for the main thread.
final class EventTapController: @unchecked Sendable {
    enum Message: Sendable {
        /// The tap is installed and swallowing volume keys.
        case capturing
        /// `CGEvent.tapCreate` returned nil: the permission is missing.
        case tapCreationFailed
        /// The tap is gone; keys belong to macOS again.
        case stopped
        case event(VolumeKeyEvent)
        /// macOS disabled the tap (timeout or user input) and it was re-enabled. A revoked
        /// permission shows up this way, so the owner should re-check it.
        case tapWasReenabled
    }

    /// How long a stopped tap may wait for the key up of a press it already swallowed.
    static let drainTimeout: CFTimeInterval = 2

    private let thread: RunLoopThread
    private let send: @Sendable (Message) -> Void

    private var port: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var drainTimer: CFRunLoopTimer?
    private var filter = VolumeKeyFilter()
    private var watchdog = ReportWatchdog()
    /// Reports the owner has handled; written by ``acknowledgeReport()`` on any thread.
    private let acknowledgedReports = Atomic<UInt64>(0)
    /// The tap's callback gets an unretained pointer to `self`; this keeps `self` alive while the tap exists.
    private var retainedForTap: Unmanaged<EventTapController>?

    init(thread: RunLoopThread = .eventTap, send: @escaping @Sendable (Message) -> Void) {
        self.thread = thread
        self.send = send
    }

    func start() {
        thread.perform { [self] in startOnTapThread() }
    }

    /// - Parameter immediately: tear down now instead of letting a held key finish its press.
    func stop(immediately: Bool) {
        thread.perform { [self] in stopOnTapThread(immediately: immediately) }
    }

    /// The owner calls this for every `.event` message it handled, on whatever thread.
    func acknowledgeReport() {
        acknowledgedReports.add(1, ordering: .relaxed)
    }

    // MARK: - Tap thread

    private func startOnTapThread() {
        cancelDrainTimer()
        if port != nil {
            // Still draining after a stop, or a redundant start: keep the existing tap.
            filter.isCapturing = true
            send(.capturing)
            return
        }

        let retained = Unmanaged.passRetained(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventMask(MediaKeyDecoding.systemDefinedEventType),
            callback: eventTapCallback,
            userInfo: retained.toOpaque()
        ) else {
            retained.release()
            send(.tapCreationFailed)
            return
        }

        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        runLoopSource = source
        retainedForTap = retained
        filter.reset()
        filter.isCapturing = true
        send(.capturing)
    }

    private func stopOnTapThread(immediately: Bool) {
        filter.isCapturing = false
        if port != nil, !immediately, filter.hasPendingKeyUps {
            // A volume key is held right now. Removing the tap would hand macOS an up without its
            // down, so wait for that up (or the timeout, in case it never comes).
            scheduleDrainTimer()
        } else {
            tearDown()
        }
    }

    private func tearDown() {
        cancelDrainTimer()
        if let port {
            // Disable before invalidating: a tap that stays enabled after its permission is
            // revoked can stall input for the whole session.
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        }
        port = nil
        runLoopSource = nil
        filter.reset()
        retainedForTap?.release()
        retainedForTap = nil
        send(.stopped)
    }

    private func scheduleDrainTimer() {
        guard drainTimer == nil else { return }
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + Self.drainTimeout, 0, 0, 0) {
            [self] _ in tearDown()
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        drainTimer = timer
    }

    private func cancelDrainTimer() {
        guard let drainTimer else { return }
        CFRunLoopTimerInvalidate(drainTimer)
        self.drainTimer = nil
    }

    /// The tap callback. Must stay trivial: macOS disables a tap whose callback is slow, and the
    /// event waits for us meanwhile.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passThrough = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            send(.tapWasReenabled)
            return passThrough
        }

        guard type.rawValue == MediaKeyDecoding.systemDefinedEventType,
              let nsEvent = NSEvent(cgEvent: event),
              let press = MediaKeyDecoding.press(subtype: nsEvent.subtype.rawValue, data1: nsEvent.data1),
              let key = MediaKeyDecoding.volumeKey(forKeyCode: press.keyCode)
        else { return passThrough }

        // On macOS 27 the modifier bits are sometimes missing from media key events; the combined
        // session state has them.
        let flags = event.flags.rawValue | CGEventSource.flagsState(.combinedSessionState).rawValue
        let responsive = watchdog.isAppResponsive(
            acknowledged: acknowledgedReports.load(ordering: .relaxed), now: event.timestamp)
        let decision = filter.decide(
            key: key,
            isDown: press.isDown,
            isRepeat: press.isRepeat,
            modifiers: VolumeKeyModifiers(eventFlags: flags),
            timestamp: event.timestamp,
            appIsResponsive: responsive
        )

        if !filter.isCapturing, !filter.hasPendingKeyUps, port != nil {
            // The press that delayed a stop has ended. Tear down after this callback returns.
            CFRunLoopPerformBlock(CFRunLoopGetCurrent(), CFRunLoopMode.commonModes.rawValue) { [self] in
                if !filter.isCapturing, port != nil { tearDown() }
            }
        }

        switch decision {
        case .passThrough:
            return passThrough
        case .swallow(let report):
            if let report {
                watchdog.didReport(at: event.timestamp)
                send(.event(report))
            }
            return nil
        }
    }
}

private func eventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<EventTapController>.fromOpaque(userInfo).takeUnretainedValue()
    return controller.handle(type: type, event: event)
}
