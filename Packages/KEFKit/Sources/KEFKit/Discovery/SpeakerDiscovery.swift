import Foundation
import Network

/// Finds KEF speakers on the local network.
public final class SpeakerDiscovery: Sendable {
    public init() {}

    /// The speakers currently advertised, updated as they come and go. Browsing runs only
    /// while the stream is iterated, and stops when iteration ends.
    public func speakers() -> AsyncStream<[DiscoveredSpeaker]> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [DiscoveredSpeaker].self, bufferingPolicy: .bufferingNewest(1))
        let session = BrowseSession { continuation.yield($0) }
        continuation.onTermination = { _ in session.cancel() }
        session.start()
        return stream
    }

    /// Finds a speaker by MAC address (e.g. a paired speaker whose IP address changed).
    public func locate(mac: String, timeout: Duration = .seconds(5)) async -> DiscoveredSpeaker? {
        guard let wanted = MACAddress.normalized(mac) else { return nil }
        return await withTaskGroup(of: DiscoveredSpeaker?.self) { group in
            group.addTask {
                for await speakers in self.speakers() {
                    if let match = speakers.first(where: { $0.id == wanted }) { return match }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Identifies the speaker at a manually entered IPv4 address by reading it over the API.
    public func probe(host: String) async throws -> DiscoveredSpeaker {
        var address = in_addr()
        guard inet_pton(AF_INET, host, &address) == 1 else {
            throw KEFError.unreachable(detail: "\(host) is not an IPv4 address")
        }
        let (transport, mac) = try await TransportProbe(speakerID: nil, credentials: InMemoryCredentialStore())
            .open(host: host)
        defer { transport.disconnect() }
        guard let mac else { throw KEFError.wrongDevice(found: nil) }
        func text(_ path: String) async -> String? {
            try? await transport.get(path).stringValue
        }
        let identity = SpeakerIdentity(
            id: mac,
            name: await text(APIPath.deviceName) ?? host,
            modelCode: await text(APIPath.modelCode),
            serialNumber: await text(APIPath.serialNumber),
            firmwareVersion: await text(APIPath.firmwareVersion))
        return DiscoveredSpeaker(identity: identity, host: host)
    }
}

/// One Bonjour browse. All mutable state is confined to `queue`.
private final class BrowseSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "KEFKit.discovery")
    private let browser = NWBrowser(
        for: .bonjourWithTXTRecord(type: SpeakerAdvertisement.serviceType, domain: nil), using: .tcp)
    private let onChange: @Sendable ([DiscoveredSpeaker]) -> Void
    /// Resolved speakers by service instance name.
    private var speakers: [String: DiscoveredSpeaker] = [:]
    /// Identity being resolved, by service instance name.
    private var resolving: [String: (identity: SpeakerIdentity, task: Task<Void, Never>)] = [:]
    private var isCancelled = false

    init(onChange: @escaping @Sendable ([DiscoveredSpeaker]) -> Void) {
        self.onChange = onChange
    }

    func start() {
        browser.browseResultsChangedHandler = { [weak self] results, _ in self?.update(results) }
        browser.start(queue: queue)
    }

    func cancel() {
        queue.async { [self] in
            isCancelled = true
            browser.cancel()
            for entry in resolving.values { entry.task.cancel() }
            resolving = [:]
        }
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var advertised: Set<String> = []
        for result in results {
            guard case .service(let name, let type, let domain, let interface) = result.endpoint,
                case .bonjour(let txt) = result.metadata,
                let identity = SpeakerAdvertisement.identity(serviceName: name, txt: txt.dictionary)
            else { continue }
            advertised.insert(name)
            if speakers[name]?.identity == identity || resolving[name]?.identity == identity { continue }
            resolving[name]?.task.cancel()
            let interfaceIndex = UInt32(interface?.index ?? 0)
            let task = Task { [weak self] in
                let host = await DNSSD.ipv4Address(
                    ofService: name, type: type, domain: domain, interfaceIndex: interfaceIndex)
                guard let self else { return }
                self.queue.async { self.resolved(name, identity: identity, host: host) }
            }
            resolving[name] = (identity, task)
        }
        let before = speakers.count
        speakers = speakers.filter { advertised.contains($0.key) }
        resolving = resolving.filter { advertised.contains($0.key) }
        if speakers.count != before { emit() }
    }

    private func resolved(_ name: String, identity: SpeakerIdentity, host: String?) {
        guard !isCancelled, resolving[name]?.identity == identity else { return }
        resolving[name] = nil
        guard let host else { return }
        speakers[name] = DiscoveredSpeaker(identity: identity, host: host)
        emit()
    }

    private func emit() {
        onChange(speakers.values.sorted { $0.identity.name.localizedStandardCompare($1.identity.name) == .orderedAscending })
    }
}
