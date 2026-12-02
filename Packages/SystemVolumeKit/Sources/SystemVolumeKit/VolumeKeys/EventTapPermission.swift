import AppKit
import ApplicationServices
import CoreGraphics
import Observation

public enum KeyCapturePermissionStatus: Sendable, Hashable {
    case unknown
    case granted
    case notGranted
}

/// The permission an active event tap needs. Version-specific details (pane names, deep links,
/// what changes in macOS 27.3) are in `EventTapPermission+OSVersions.swift`.
@MainActor
@Observable
public final class EventTapPermission {
    public private(set) var status: KeyCapturePermissionStatus = .unknown
    /// What `CGPreflightPostEventAccess()` said at the last check. Diagnostic only: it has been
    /// reported to stay true after the user removes the app from the list, so `status` relies on
    /// whether a tap can actually be created.
    public private(set) var preflightReportsAccess = false
    public let settingsLocation = EventTapOSVersionSupport.current

    @ObservationIgnored var onStatusChange: ((KeyCapturePermissionStatus) -> Void)?
    /// Whether the user asked for access during this run of the app.
    @ObservationIgnored private var hasRequested = false
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var notificationObserver: (any NSObjectProtocol)?

    public init() {
        // Event-driven hint that the list changed. Not documented, so it only triggers a re-check.
        notificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: EventTapOSVersionSupport.accessibilityChangedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // TCC applies the change shortly after the notification is posted.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.refresh()
            }
        }
    }

    isolated deinit {
        if let notificationObserver {
            DistributedNotificationCenter.default().removeObserver(notificationObserver)
        }
        watchTask?.cancel()
    }

    /// Re-checks now. Cheap (one short-lived tap); call it when the app's settings window becomes key.
    ///
    /// Creating a tap makes macOS ask the user for access if it never has. So that a check alone
    /// never brings up that prompt, the tap is only tried once macOS reports access or the user
    /// has asked for it here (`request()`).
    public func refresh() {
        preflightReportsAccess = CGPreflightPostEventAccess()
        guard hasRequested || preflightReportsAccess else {
            update(.notGranted)
            return
        }
        update(Self.canCreateEventTap() ? .granted : .notGranted)
    }

    /// Prompts for access (once per app; afterwards macOS just keeps the app listed, switched off).
    public func request() {
        hasRequested = true
        _ = CGRequestPostEventAccess()
        if EventTapOSVersionSupport.requestUsesAccessibilityPrompt {
            let prompt = "AXTrustedCheckOptionPrompt" as CFString  // kAXTrustedCheckOptionPrompt
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
        refresh()
    }

    public func openSystemSettings() {
        NSWorkspace.shared.open(settingsLocation.url)
    }

    /// Re-checks once a second until granted or `stopWatchingForGrant()`. Use only while the app's
    /// permission UI is on screen: the grant is not reliably announced (see `refresh()` triggers).
    public func startWatchingForGrant() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.refresh()
                if self.status == .granted {
                    self.watchTask = nil
                    return
                }
            }
        }
    }

    public func stopWatchingForGrant() {
        watchTask?.cancel()
        watchTask = nil
    }

    /// Called by the event tap source with first-hand results, saving a probe.
    func update(_ newStatus: KeyCapturePermissionStatus) {
        guard newStatus != status else { return }
        status = newStatus
        onStatusChange?(newStatus)
    }

    /// The ground truth: try to create the same kind of tap the source uses, then drop it at once.
    /// It is never added to a run loop, so it cannot hold up events.
    nonisolated static func canCreateEventTap() -> Bool {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventMask(MediaKeyDecoding.systemDefinedEventType),
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) else { return false }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        return true
    }
}
