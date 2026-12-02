import AppKit
import KEFKit
import KEFbarCore
import SystemVolumeKit

/// The composition point: the one place that picks concrete implementations
/// (speaker client, output monitor, volume key backend) and wires the UI to the model.
@MainActor
final class AppEnvironment {
    let model: AppModel
    let router: AppRouter
    let finder: any SpeakerFinding
    let localNetwork: any LocalNetworkAccessChecking
    let loginItem: any LoginItemControlling
    private(set) var statusItem: StatusItemController!
    /// Created when shown and released when closed, so a closed Settings window costs nothing.
    private(set) var settingsWindow: SettingsWindowController?
    let indicator: VolumeIndicatorController
    private var systemEvents: SystemEventObserver?

    init(
        model: AppModel,
        finder: any SpeakerFinding,
        localNetwork: any LocalNetworkAccessChecking,
        loginItem: any LoginItemControlling
    ) {
        self.model = model
        self.finder = finder
        self.localNetwork = localNetwork
        self.loginItem = loginItem
        self.router = AppRouter()
        self.indicator = VolumeIndicatorController()
        model.setIndicator(indicator)
        statusItem = StatusItemController(environment: self)
        indicator.anchorProvider = { [weak statusItem] in statusItem?.indicatorAnchor() }
        router.openSettingsHandler = { [weak self] destination in
            self?.statusItem.closePanel()
            self?.showSettings(destination)
        }
        router.closePanelHandler = { [weak self] in self?.statusItem.closePanel() }
    }

    /// The real app.
    static func live() -> AppEnvironment {
        let credentials = UserDefaultsCredentialStore()
        // The volume key backend. macOS 27.3 changes the permission behind event taps; another
        // `VolumeKeySource` can be swapped in here without touching anything else.
        let keySource: any VolumeKeySource = EventTapVolumeKeySource()
        let model = AppModel(
            store: UserDefaultsSettingsStore(),
            outputs: OutputDeviceMonitor(),
            keySource: keySource,
            indicator: nil,
            speakerBrowser: SpeakerDiscovery(),
            makeClient: { settings in
                SpeakerClient(
                    identity: settings.identity, lastKnownHost: settings.lastHost,
                    lastActiveSource: settings.lastActiveSource, credentials: credentials)
            })
        return AppEnvironment(
            model: model, finder: SpeakerDiscovery(), localNetwork: LocalNetworkAccessMonitor(),
            loginItem: MainAppLoginItem())
    }

    private func showSettings(_ destination: AppRouter.SettingsDestination) {
        let controller = settingsWindow ?? SettingsWindowController(environment: self)
        controller.onClose = { [weak self] in self?.settingsWindow = nil }
        settingsWindow = controller
        controller.show(destination)
    }

    func start(opensPairingWhenEmpty: Bool = true) {
        model.start()
        // With "hide when unreachable" on, KEFbar starts hidden: apply it before the first display.
        statusItem.syncVisibility()
        systemEvents = SystemEventObserver(model: model)
        if opensPairingWhenEmpty, model.speakers.isEmpty {
            // Nothing to control yet: show where to start.
            router.openSettings(.addSpeaker)
        }
    }

    func shutDown() {
        systemEvents = nil
        model.shutDown()
    }
}

/// Navigation requests from anywhere in the UI.
@MainActor
@Observable
final class AppRouter {
    enum SettingsDestination: Equatable {
        /// A speaker's page (`nil`: the one shown last, else the first).
        case speaker(id: String?)
        /// The speaker's volume keys section (permission, output device).
        case volumeKeys(id: String?)
        /// Pairing: the page itself when nothing is paired, else a sheet.
        case addSpeaker
    }

    @ObservationIgnored var openSettingsHandler: ((SettingsDestination) -> Void)?
    @ObservationIgnored var closePanelHandler: (() -> Void)?

    func openSettings(_ destination: SettingsDestination = .speaker(id: nil)) {
        openSettingsHandler?(destination)
    }

    func closePanel() { closePanelHandler?() }

    func quit() { NSApp.terminate(nil) }
}
