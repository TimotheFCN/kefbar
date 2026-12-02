import Dispatch
import Foundation
import Observation

/// Captures the volume keys with an active CGEventTap (`NX_SYSDEFINED` events only).
///
/// - The tap exists only between `start()` and `stop()`; when stopped, nothing is installed and
///   all keys go to macOS. If the process dies the tap dies with it.
/// - The tap runs on its own thread (`RunLoopThread.eventTap`); events reach `events` asynchronously.
/// - While capturing, App Nap is disabled for the process so the tap is serviced in time.
@MainActor
@Observable
public final class EventTapVolumeKeySource: VolumeKeySource {
    public let events: AsyncStream<VolumeKeyEvent>
    public private(set) var isStarted = false
    public private(set) var isCapturing = false
    public let permission: EventTapPermission

    public var availability: VolumeKeyCaptureAvailability {
        switch permission.status {
        case .unknown: .unknown
        case .granted: .available
        case .notGranted: .permissionRequired
        }
    }

    public var permissionSettingsName: String? { permission.settingsLocation.paneName }

    @ObservationIgnored private let continuation: AsyncStream<VolumeKeyEvent>.Continuation
    @ObservationIgnored private var controller: EventTapController?
    @ObservationIgnored private var appNapActivity: (any NSObjectProtocol)?

    public init() {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        permission = EventTapPermission()
        controller = EventTapController { [weak self] message in
            // Main queue, not a Task: keeps messages in order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(message) }
            }
        }
        permission.onStatusChange = { [weak self] status in self?.permissionDidChange(status) }
    }

    isolated deinit {
        controller?.stop(immediately: true)
        continuation.finish()
        if let appNapActivity {
            ProcessInfo.processInfo.endActivity(appNapActivity)
        }
    }

    public func start() {
        isStarted = true
        // Idempotent and cheap; also retries if an earlier attempt lacked the permission.
        controller?.start()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        controller?.stop(immediately: false)
    }

    public func refreshAvailability() {
        permission.refresh()
    }

    public func requestPermission() {
        permission.request()
    }

    public func openPermissionSettings() {
        permission.openSystemSettings()
    }

    public func startWatchingForPermissionGrant() {
        permission.startWatchingForGrant()
    }

    public func stopWatchingForPermissionGrant() {
        permission.stopWatchingForGrant()
    }

    private func receive(_ message: EventTapController.Message) {
        switch message {
        case .capturing:
            setCapturing(true)
            permission.update(.granted)
        case .tapCreationFailed:
            setCapturing(false)
            permission.update(.notGranted)
        case .stopped:
            setCapturing(false)
        case .event(let event):
            // The tap stops swallowing presses while reports go unacknowledged (stuck main thread).
            controller?.acknowledgeReport()
            // Drop stragglers that were in flight when stop() was called.
            if isStarted { continuation.yield(event) }
        case .tapWasReenabled:
            // A tap whose permission was revoked keeps getting disabled by timeout; check, and
            // remove it if so (permissionDidChange) rather than keep stalling input.
            permission.refresh()
        }
    }

    private func permissionDidChange(_ status: KeyCapturePermissionStatus) {
        switch status {
        case .granted where isStarted && !isCapturing:
            controller?.start()
        case .notGranted where isCapturing:
            controller?.stop(immediately: true)
        default:
            break
        }
    }

    private func setCapturing(_ capturing: Bool) {
        if isCapturing != capturing { isCapturing = capturing }
        if capturing, appNapActivity == nil {
            // App Nap would throttle the tap thread until macOS disables the tap by timeout.
            appNapActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Capturing the volume keys")
        } else if !capturing, let activity = appNapActivity {
            ProcessInfo.processInfo.endActivity(activity)
            appNapActivity = nil
        }
    }
}
