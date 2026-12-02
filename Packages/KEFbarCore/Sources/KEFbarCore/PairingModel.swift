import Foundation
import KEFKit
import Network
import Observation

/// Whether macOS lets KEFbar talk to devices on the local network.
@MainActor
public protocol LocalNetworkAccessChecking: AnyObject {
    /// Values as they become known: `true` = denied. Runs only while iterated.
    func deniedUpdates() -> AsyncStream<Bool>
}

/// The "Add a Speaker" sheet: Bonjour results, manual address, pairing.
@MainActor
@Observable
public final class PairingModel {
    public private(set) var discovered: [DiscoveredSpeaker] = []
    /// True until the first browse result, or for a few seconds when nothing is found.
    public private(set) var isSearching = true
    /// The speaker being paired.
    public private(set) var addingID: String?
    public private(set) var addError: String?
    public var manualAddress = ""
    public private(set) var isProbing = false
    public private(set) var probeError: String?
    public private(set) var isLocalNetworkDenied = false

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let finder: any SpeakerFinding
    @ObservationIgnored private let localNetwork: (any LocalNetworkAccessChecking)?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    public init(app: AppModel, finder: any SpeakerFinding, localNetwork: (any LocalNetworkAccessChecking)?) {
        self.app = app
        self.finder = finder
        self.localNetwork = localNetwork
    }

    isolated deinit {
        // The browse must not outlive its window, even if the view's disappearance went unreported.
        for task in tasks { task.cancel() }
    }

    /// Starts browsing; call when the sheet appears.
    public func start() {
        guard tasks.isEmpty else { return }
        isSearching = true
        let stream = finder.speakers()
        tasks.append(Task { [weak self] in
            for await speakers in stream {
                guard let self else { return }
                self.discovered = speakers
                if !speakers.isEmpty { self.isSearching = false }
            }
        })
        tasks.append(Task { [weak self] in
            // Keep "Looking…" for a while, then say nothing was found.
            try? await Task.sleep(for: .seconds(8))
            self?.isSearching = false
        })
        if let updates = localNetwork?.deniedUpdates() {
            tasks.append(Task { [weak self] in
                for await denied in updates { self?.isLocalNetworkDenied = denied }
            })
        }
    }

    /// Stops browsing; call when the sheet disappears.
    public func stop() {
        for task in tasks { task.cancel() }
        tasks = []
    }

    /// Searches again if macOS was blocking local network access: a search that was blocked stays
    /// blocked after the user allows KEFbar in System Settings. Call when the app comes back to
    /// the front. The warning stays up until the new search reports that access works.
    public func searchAgainIfAccessWasDenied() {
        guard isLocalNetworkDenied, !tasks.isEmpty else { return }
        stop()
        start()
    }

    public func isPaired(_ speaker: DiscoveredSpeaker) -> Bool { app.isPaired(speaker.id) }

    /// Pairs and adds a speaker. Returns true on success.
    @discardableResult
    public func add(_ speaker: DiscoveredSpeaker) async -> Bool {
        guard addingID == nil else { return false }
        addingID = speaker.id
        addError = nil
        defer { addingID = nil }
        do {
            try await app.addSpeaker(speaker)
            return true
        } catch {
            addError = "Couldn’t add \(speaker.identity.name). " + UserFacingError.message(for: error)
            return false
        }
    }

    /// Identifies the speaker at `manualAddress`, then pairs it. Returns the speaker on success.
    public func addManually() async -> DiscoveredSpeaker? {
        let host = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !isProbing else { return nil }
        isProbing = true
        probeError = nil
        defer { isProbing = false }
        let found: DiscoveredSpeaker
        do {
            found = try await finder.probe(host: host)
        } catch {
            probeError = UserFacingError.probeMessage(for: error, host: host)
            return nil
        }
        if app.isPaired(found.id) {
            probeError = "\(found.identity.name) is already added."
            return nil
        }
        guard await add(found) else {
            probeError = addError
            addError = nil
            return nil
        }
        return found
    }

    public func clearProbeError() { probeError = nil }
}

/// Detects a Local Network privacy denial: a Bonjour browse then waits with `PolicyDenied`.
@MainActor
public final class LocalNetworkAccessMonitor: LocalNetworkAccessChecking {
    public init() {}

    public func deniedUpdates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        let browser = NWBrowser(for: .bonjour(type: "_kef-info._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { state in
            switch state {
            case .waiting(let error), .failed(let error):
                continuation.yield(Self.isPolicyDenied(error))
            case .ready:
                continuation.yield(false)
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            if !results.isEmpty { continuation.yield(false) }
        }
        continuation.onTermination = { _ in browser.cancel() }
        browser.start(queue: .main)
        return stream
    }

    nonisolated static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }
}
