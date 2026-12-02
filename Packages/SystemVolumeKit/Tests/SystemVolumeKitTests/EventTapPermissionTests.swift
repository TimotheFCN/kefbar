import CoreGraphics
import Foundation
import Observation
import Testing
@testable import SystemVolumeKit

@Suite("Permission settings per macOS version")
struct PermissionSettingsLocationTests {
    private func location(_ major: Int, _ minor: Int, _ patch: Int = 0) -> PermissionSettingsLocation {
        EventTapOSVersionSupport.settingsLocation(
            for: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
    }

    @Test func macOS27_2IsVerifiedDeviceControl() {
        let location = location(27, 2, 1)
        #expect(location.paneName == "Device Control and Data Access")
        #expect(location.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(location.path == "System Settings › Privacy & Security › Device Control and Data Access")
        #expect(location.isVerified)
    }

    @Test func earlierMacOS27ReleasesUseTheSamePaneUnverified() {
        #expect(location(27, 0).paneName == "Device Control and Data Access")
        #expect(location(27, 1).url == location(27, 2).url)
        #expect(!location(27, 0).isVerified)
    }

    @Test(arguments: [(27, 3), (27, 4), (28, 0)])
    func laterReleasesFallBackToPrivacyAndSecurity(major: Int, minor: Int) {
        let location = location(major, minor)
        #expect(location.paneName == "System & App Protection Override")
        #expect(location.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security")
        #expect(!location.isVerified)
    }
}

/// Runs only where the permission is missing (as in CI and in this package's development
/// environment), so it never installs a live tap that would swallow the user's volume keys.
@Suite("Event tap without permission", .enabled(if: !CGPreflightPostEventAccess() && !EventTapPermission.canCreateEventTap()))
@MainActor
struct EventTapWithoutPermissionTests {
    @Test func permissionReportsNotGranted() {
        let permission = EventTapPermission()
        #expect(permission.status == .unknown)
        permission.refresh()
        #expect(permission.status == .notGranted)
        #expect(!permission.preflightReportsAccess)
    }

    @Test func startFailsCleanlyAndCanBeRetried() async throws {
        let source = EventTapVolumeKeySource()
        #expect(source.availability == .unknown)
        source.start()
        #expect(source.isStarted)
        try await waitUntil { source.availability == .permissionRequired }
        #expect(!source.isCapturing)
        #expect(source.permissionSettingsName != nil)

        // Starting again (as the app does on every default output change) retries and fails the same way.
        source.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.availability == .permissionRequired)
        #expect(!source.isCapturing)

        source.stop()
        #expect(!source.isStarted)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!source.isCapturing)
    }

    @Test func watchingForTheGrantStartsAndStops() async throws {
        let source = EventTapVolumeKeySource()
        source.startWatchingForPermissionGrant()
        try await Task.sleep(for: .milliseconds(1200))
        #expect(source.availability == .permissionRequired)
        source.stopWatchingForPermissionGrant()
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            try #require(ContinuousClock.now < deadline, "timed out")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
