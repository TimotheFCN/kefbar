import AppKit
import KEFbarCore
import SwiftUI
import SystemVolumeKit

/// The Settings window: one plain AppKit window ("KEFbar Settings") hosting a single SwiftUI
/// page, so that opening and closing are reliable. While it is open KEFbar is a regular app
/// with a Dock icon and a menu bar; when it really closes, KEFbar goes back to being a menu
/// bar–only app and the controller is released.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private unowned let environment: AppEnvironment
    let navigation = SettingsNavigation()
    private var keyObserver: (any NSObjectProtocol)?
    private let loginItem: LoginItemModel
    /// Called after the window closed (the controller can then be released).
    var onClose: (() -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
        self.loginItem = LoginItemModel(item: environment.loginItem)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: SettingsView.width, height: 480),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: true)
        window.title = "KEFbar Settings"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone]
        super.init(window: window)

        let hosting = NSHostingController(
            rootView: SettingsView(environment: environment, navigation: navigation, loginItem: loginItem))
        // The page sets its own size (fixed width, height of its content up to the screen's).
        hosting.sizingOptions = [.preferredContentSize]
        window.contentViewController = hosting
        window.delegate = self
        // Reopen where the user left it (top-left corner; the height follows the content).
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)

        // The keyboard permission and the login item may have changed in System Settings.
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak environment, loginItem] _ in
            MainActor.assumeIsolated {
                environment?.model.keySource.refreshAvailability()
                loginItem.refresh()
            }
        }
    }

    private static let frameName = "KEFbarSettingsWindow"

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ destination: AppRouter.SettingsDestination) {
        let speakers = environment.model.speakers
        switch destination {
        case .speaker(let id):
            navigation.select(id)
        case .volumeKeys(let id):
            navigation.select(id ?? speakers.first?.id)
            navigation.scrollTarget = .volumeKeys
        case .addSpeaker:
            break
        }
        guard let window else { return }
        environment.model.setSettingsOpen(true)
        // The Dock icon and menu bar appear first; activation can need the next run-loop turn.
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            self.keepOnScreen()
            // macOS may decline the activation (cooperative activation, e.g. when KEFbar was
            // launched in the background): show the window anyway, it becomes key on click.
            if !NSApp.isActive { window.orderFrontRegardless() }
            // With no speaker the page itself is the pairing UI; otherwise it's a sheet,
            // attached once the window is on screen.
            if destination == .addSpeaker, !speakers.isEmpty {
                self.navigation.isPairingPresented = true
                // Attaching a sheet re-orders an inactive app's window; keep it in front.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if !NSApp.isActive { window.orderFrontRegardless() }
                }
            }
        }
    }

    // The page grows downward when its content does (a speaker was just added, a warning showed
    // up): AppKit keeps the top-left corner and would let the bottom run off the screen.
    func windowDidResize(_ notification: Notification) { keepOnScreen() }

    /// Moves the window up just enough for its bottom edge to be on screen; a window taller than
    /// the screen keeps its title bar visible instead.
    private func keepOnScreen() {
        guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let frame = window.frame
        guard frame.minY < visible.minY else { return }
        window.setFrameOrigin(NSPoint(x: frame.minX, y: min(visible.minY, visible.maxY - frame.height)))
    }

    // Only a real close reverts to a menu bar app: hiding the app or minimizing doesn't.
    func windowWillClose(_ notification: Notification) {
        navigation.isPairingPresented = false
        // The 1 Hz permission watcher runs only while its row is on screen; don't rely on
        // SwiftUI's disappearance callbacks for a window being torn down.
        environment.model.keySource.stopWatchingForPermissionGrant()
        environment.model.setSettingsOpen(false)
        DispatchQueue.main.async { [onClose] in
            NSApp.setActivationPolicy(.accessory)
            onClose?()
        }
    }

    isolated deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    }
}

/// Which speaker Settings shows, the pairing sheet, and where to scroll.
@MainActor
@Observable
final class SettingsNavigation {
    enum ScrollTarget: Hashable { case volumeKeys }

    var selectedSpeakerID: String?
    var isPairingPresented = false
    var scrollTarget: ScrollTarget?

    func select(_ id: String?) {
        if let id { selectedSpeakerID = id }
    }
}
