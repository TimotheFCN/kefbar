import AppKit
import KEFbarCore
import Network

/// Forwards sleep, wake and network path changes to the model. Purely event-driven.
@MainActor
final class SystemEventObserver {
    private let model: AppModel
    private var observers: [any NSObjectProtocol] = []
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature: String?

    init(model: AppModel) {
        self.model = model
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.willSleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.didWake() }
        })
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let signature = Self.signature(of: path)
            let isSatisfied = path.status == .satisfied
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.pathChanged(signature, isSatisfied: isSatisfied) }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    isolated deinit {
        pathMonitor.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private func pathChanged(_ signature: String, isSatisfied: Bool) {
        defer { lastPathSignature = signature }
        // The first update describes the path at start; repeats of the same path are noise.
        guard let lastPathSignature, lastPathSignature != signature else { return }
        model.networkChanged(isSatisfied: isSatisfied)
    }

    /// What matters for reaching a speaker: whether the network is up, and through which interfaces.
    private nonisolated static func signature(of path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ",")
        let gateways = path.gateways.map { "\($0)" }.joined(separator: ",")
        return "\(path.status)|\(interfaces)|\(gateways)"
    }
}
