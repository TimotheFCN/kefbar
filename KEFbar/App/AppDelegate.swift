import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, SettingsResponder {
    private var environment: AppEnvironment?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        let environment = AppEnvironment.live()
        self.environment = environment
        environment.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment?.shutDown()
    }

    /// Opening KEFbar again (Finder, Spotlight, Launchpad) while it runs shows Settings: the
    /// app has no other window, and this is how people look for a menu bar app's settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        environment?.router.openSettings()
        return false
    }

    @objc func showKEFbarSettings(_ sender: Any?) {
        environment?.router.openSettings()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
