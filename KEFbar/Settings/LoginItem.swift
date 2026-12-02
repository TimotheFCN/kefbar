import Foundation
import ServiceManagement

/// "Open at login". The state is always read from the system, never mirrored in defaults.
@MainActor
protocol LoginItemControlling: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

@MainActor
final class MainAppLoginItem: LoginItemControlling {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// View state for the "Open at login" row.
@MainActor
@Observable
final class LoginItemModel {
    enum State: Equatable {
        case off
        case on
        /// Registered, but the user must allow it in System Settings › General › Login Items.
        case requiresApproval
    }

    private(set) var state: State = .off
    private(set) var errorMessage: String?
    @ObservationIgnored private let item: any LoginItemControlling

    init(item: any LoginItemControlling) {
        self.item = item
        refresh()
    }

    /// Re-reads the system state (call whenever the window appears).
    func refresh() {
        switch item.status {
        case .enabled: state = .on
        case .requiresApproval: state = .requiresApproval
        default: state = .off  // .notRegistered, and .notFound (treated as not registered)
        }
    }

    var isOn: Bool { state != .off }

    func setOn(_ on: Bool) {
        errorMessage = nil
        do {
            if on { try item.register() } else { try item.unregister() }
        } catch {
            errorMessage = on
                ? "KEFbar couldn’t be added to your login items (\(error.localizedDescription))."
                : "KEFbar couldn’t be removed from your login items (\(error.localizedDescription))."
        }
        refresh()
    }

    func openSystemSettings() { item.openSystemSettings() }
}
