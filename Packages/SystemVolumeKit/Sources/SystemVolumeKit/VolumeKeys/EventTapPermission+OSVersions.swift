import Foundation

// ALL macOS-version-specific knowledge about the event tap permission lives in this file.
//
// What the event tap needs: an active (`.defaultTap`) CGEventTap can modify and drop events, so
// macOS gates it behind the "post events" TCC service (kTCCServicePostEvent). That service has
// never had its own row in System Settings; it is listed with the Accessibility apps.
//
// macOS 27.0 – 27.2 (verified on 27.2.1, build 26B131):
//   - The list is titled "Device Control and Data Access" (it was "Accessibility" up to macOS 26)
//     under System Settings › Privacy & Security.
//   - Both `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` and
//     `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility`
//     open it directly (checked by opening each and reading the System Settings window title).
//     Neither URL is documented by Apple.
//   - `CGRequestPostEventAccess()` is the prompt API for this service; `AXIsProcessTrustedWithOptions`
//     is not needed because we use no Accessibility (AX) API. Apple DTS says the same:
//     https://developer.apple.com/forums/thread/744440
//
// macOS 27.3 (beta 3 as of 2026-12-02; final behaviour unknown). Sources:
//   - Apple, "Updates to Device Control and Data Access, and Full Disk Access in macOS" (2026-11-16):
//     https://developer.apple.com/news/?id=oqng0zjk
//   - macOS 27.3 beta release notes (192585326, 192728601):
//     https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes
//   - Developer forums: https://developer.apple.com/forums/thread/857997 (DTS replies) and
//     https://developer.apple.com/forums/thread/858535
//   Expected changes:
//   - "Device Control and Data Access" is split into "System & App Protection Override" and
//     "Accessibility". Per DTS, Accessibility becomes reserved for assistive technology; other
//     apps (us) are expected under System & App Protection Override.
//   - New grants go through "a single method ... selecting the requesting app from a list", users
//     may limit an app to specific apps, or choose "ask every time". Grants made before 27.3 stay.
//   - On beta 2, developers report `.defaultTap` creation failing even when granted, no consent
//     prompt, and the extension deep link above doing nothing. DTS called the tap failure probably
//     a PostEvent bug and the missing prompt "probably deliberate"; beta 3 "changes a number of
//     things in this space".
//   Where to adapt when 27.3 ships:
//   1. `settingsLocation(for:)` below: pane name and deep link for 27.3+ (today: unverified name,
//      and a fallback to the Privacy & Security root).
//   2. `requestUsesAccessibilityPrompt` below, if `CGRequestPostEventAccess()` no longer lists the app.
//   3. `EventTapPermission.check()` if tap creation stops being a reliable probe, and
//      `accessibilityChangedNotification` if the grant no longer posts it.
//   4. If an "ask every time" grant makes a long-lived tap impractical, add another
//      `VolumeKeySource` backend (for example HID key remapping plus hot keys); the app only
//      depends on the protocol.

/// Where the user grants the permission a `VolumeKeySource` needs.
public struct PermissionSettingsLocation: Sendable, Hashable {
    /// The pane's title, e.g. "Device Control and Data Access".
    public var paneName: String
    /// Full path for instructions, e.g. "System Settings › Privacy & Security › Device Control and Data Access".
    public var path: String
    public var url: URL
    /// False when the name and link are a best guess for this OS version (an unreleased or newer
    /// macOS); the app may want to word its instructions less precisely.
    public var isVerified: Bool
}

enum EventTapOSVersionSupport {
    static let privacyAndSecurityURL = URL(string: "x-apple.systempreferences:com.apple.preference.security")!
    static let deviceControlURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Undocumented distributed notification posted when the Accessibility / Device Control list
    /// changes (any app). Used only as a hint to re-check, never as the source of truth.
    static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")

    /// Whether `request()` should also call `AXIsProcessTrustedWithOptions` with the prompt option.
    static let requestUsesAccessibilityPrompt = false

    static var current: PermissionSettingsLocation {
        settingsLocation(for: ProcessInfo.processInfo.operatingSystemVersion)
    }

    static func settingsLocation(for version: OperatingSystemVersion) -> PermissionSettingsLocation {
        switch (version.majorVersion, version.minorVersion) {
        case (27, 0...2):
            let name = "Device Control and Data Access"
            return PermissionSettingsLocation(
                paneName: name,
                path: "System Settings › Privacy & Security › \(name)",
                url: deviceControlURL,
                isVerified: version.minorVersion == 2
            )
        default:
            // 27.3 and later: expected name from Apple's announcement; no known deep link yet.
            let name = "System & App Protection Override"
            return PermissionSettingsLocation(
                paneName: name,
                path: "System Settings › Privacy & Security › \(name)",
                url: privacyAndSecurityURL,
                isVerified: false
            )
        }
    }
}
