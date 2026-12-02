import Observation

public enum VolumeKey: Sendable, Hashable {
    case up
    case down
    case mute
}

/// One captured key press (or auto-repeat) of a volume key.
public struct VolumeKeyEvent: Sendable, Hashable {
    public var key: VolumeKey
    /// The key is being held and macOS is auto-repeating it.
    public var isRepeat: Bool
    /// Option+Shift was held: macOS treats this as a quarter step.
    public var isFineStep: Bool

    public init(key: VolumeKey, isRepeat: Bool = false, isFineStep: Bool = false) {
        self.key = key
        self.isRepeat = isRepeat
        self.isFineStep = isFineStep
    }
}

public enum VolumeKeyCaptureAvailability: Sendable, Hashable {
    /// Not checked yet.
    case unknown
    /// Capturing works (or will, as soon as `start()` is called).
    case available
    /// The user must grant a permission first; see `permissionSettingsName`.
    case permissionRequired
}

/// A way to intercept the keyboard volume keys so they drive the speaker instead of macOS.
///
/// The app calls `start()` while the speaker's output device is the default output and `stop()`
/// otherwise; both are cheap and idempotent. Captured keys arrive on `events` and do not reach
/// macOS while started. Everything else passes through untouched.
@MainActor
public protocol VolumeKeySource: AnyObject, Observable {
    /// Captured key events. Single consumer: iterate it from one task for the source's lifetime.
    var events: AsyncStream<VolumeKeyEvent> { get }
    /// `start()` was called and `stop()` was not.
    var isStarted: Bool { get }
    /// Keys are actually being intercepted right now (started and permitted).
    var isCapturing: Bool { get }
    var availability: VolumeKeyCaptureAvailability { get }
    /// The System Settings pane where the user grants access, or nil if the backend needs none.
    var permissionSettingsName: String? { get }

    func start()
    func stop()
    /// Re-checks availability, e.g. when the app's settings window becomes key or the app activates.
    func refreshAvailability()
    /// Asks macOS to prompt for (or list the app for) the permission.
    func requestPermission()
    func openPermissionSettings()
    /// While the app's permission UI is on screen, notice the grant promptly. Pair with `stopWatchingForPermissionGrant()`.
    func startWatchingForPermissionGrant()
    func stopWatchingForPermissionGrant()
}
