import AppKit
import KEFbarCore
import SwiftUI

/// The menu bar item. A primary click opens the panel through the macOS 27 expanded-interface
/// session (so the item participates in menu bar tracking and keyboard navigation); a secondary
/// click (or Control-click) shows a small menu.
@MainActor
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    /// Created when opened and released after it closes: the SwiftUI hierarchy and its model
    /// observation cost memory, and an idle KEFbar should cost nothing.
    private var loadedPanel: PanelWindow?
    private var panel: PanelWindow {
        if let loadedPanel { return loadedPanel }
        let panel = PanelWindow(rootView: PanelView(model: environment.model, router: environment.router))
        panel.onCancel = { [weak self] in self?.closePanel() }
        loadedPanel = panel
        return panel
    }
    private unowned let environment: AppEnvironment
    private var monitors: [Any] = []
    private lazy var menu = makeMenu()
    /// Set by the first expanded-interface session; disables the primary-click fallback.
    private var hasSeenSession = false
    private var menuClosedAt: ContinuousClock.Instant?
    private var visibilityTask: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        // The autosave name keeps the position the user dragged the item to. It also persists
        // `isVisible`, which KEFbar sets itself when the icon hides away from home: set it
        // explicitly right away, so a hidden state saved by an earlier run never sticks.
        statusItem.autosaveName = "KEFbar"
        statusItem.isVisible = environment.model.menuBarIcon.isIconVisible
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "hifispeaker.fill", accessibilityDescription: "KEFbar")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "KEFbar"
            // With an expanded-interface delegate a primary click begins a session instead of
            // sending the action; the secondary click still sends it.
            button.target = self
            button.action = #selector(buttonAction(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.expandedInterfaceDelegate = self
        let icon = environment.model.menuBarIcon
        visibilityTask = Task { [weak self] in
            for await visible in Observations({ icon.isIconVisible }) {
                self?.syncVisibility(visible)
            }
        }
    }

    isolated deinit {
        visibilityTask?.cancel()
    }

    /// Shows or hides the item ("Hide menu bar icon when no speaker is reachable"). The model
    /// never hides it while the panel is open.
    func syncVisibility(_ visible: Bool? = nil) {
        let visible = visible ?? environment.model.menuBarIcon.isIconVisible
        guard statusItem.isVisible != visible else { return }
        statusItem.isVisible = visible
    }

    var isPanelOpen: Bool { loadedPanel?.isVisible == true }

    /// Closes the panel through the session, so the menu bar knows it ended.
    func closePanel() {
        if let session = statusItem.expandedInterfaceSession {
            session.cancel()
        } else {
            hidePanel()
        }
    }

    /// Opens the panel without a click (the fallback if no session begins).
    func openPanel() {
        guard !isPanelOpen else { return }
        showPanel()
    }

    /// Where the volume indicator goes: under the item, or nil when the item isn't on screen.
    func indicatorAnchor() -> VolumeIndicatorController.Anchor? {
        guard statusItem.isVisible, let button = statusItem.button, let window = button.window,
            window.occlusionState.contains(.visible), let screen = window.screen
        else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard screen.frame.intersects(rect) else { return nil }
        return .init(screen: screen, midX: rect.midX, top: rect.minY)
    }

    // MARK: - Panel

    private func showPanel() {
        environment.model.setPanelOpen(true)
        panel.anchor = anchorRect()
        panel.present()
        statusItem.button?.highlight(true)
        installMonitors()
    }

    private func hidePanel() {
        removeMonitors()
        statusItem.button?.highlight(false)
        loadedPanel?.dismiss()
        environment.model.setPanelOpen(false)
        // Release it once AppKit is done with the order-out (next turn), unless it reopened.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.loadedPanel, !panel.isVisible else { return }
            self.loadedPanel = nil
        }
    }

    private func anchorRect() -> NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// The session must be ended by us when the user clicks elsewhere or presses Escape.
    /// Resigning key alone doesn't close the panel (a menu opened from inside it takes key).
    private func installMonitors() {
        removeMonitors()
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown], handler: { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleLocal(event) ?? false }
            return consumed ? nil : event
        }) {
            monitors.append(local)
        }
    }

    /// Returns true when the event was used up (Escape).
    private func handleLocal(_ event: NSEvent) -> Bool {
        if event.type == .keyDown {
            if event.keyCode == 53, event.window === loadedPanel {  // Escape
                closePanel()
                return true
            }
            return false
        }
        // Clicks in the panel stay; the status item handles its own clicks through the
        // session. A click in any other window of this app (Settings) closes the panel.
        if event.window === loadedPanel || event.window === statusItem.button?.window { return false }
        closePanel()
        return false
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
    }

    // MARK: - Secondary click menu

    @objc private func buttonAction(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isSecondary {
            showMenu()
        } else if !hasSeenSession, statusItem.expandedInterfaceSession == nil {
            // Safety net, only until the session API has proven to work on this system: a
            // primary click that reached the action without beginning a session toggles the panel.
            if isPanelOpen { hidePanel() } else { showPanel() }
        }
    }

    private func showMenu() {
        // A Control-click can arrive both as a session and as an action: show the menu once.
        if let menuClosedAt, ContinuousClock.now - menuClosedAt < .milliseconds(400) { return }
        closePanel()
        guard let button = statusItem.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
        menuClosedAt = ContinuousClock.now  // popUp returns when the menu closes
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit KEFbar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }

    @objc private func openSettingsFromMenu() {
        environment.router.openSettings()
    }
}

extension StatusItemController: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        hasSeenSession = true
        // Control-click is the secondary click for one-button mice and trackpads.
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.control) {
            session.cancel()
            DispatchQueue.main.async { [weak self] in self?.showMenu() }
            return
        }
        showPanel()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        hidePanel()
    }
}
