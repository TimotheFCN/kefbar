import KEFKit
import Testing

@testable import KEFbarCore

final class FakeFinder: SpeakerFinding {
    let found: [DiscoveredSpeaker]
    let probeResult: Result<DiscoveredSpeaker, KEFError>

    init(found: [DiscoveredSpeaker], probeResult: Result<DiscoveredSpeaker, KEFError>) {
        self.found = found
        self.probeResult = probeResult
    }

    func speakers() -> AsyncStream<[DiscoveredSpeaker]> {
        let found = found
        return AsyncStream { continuation in continuation.yield(found) }
    }

    func probe(host: String) async throws -> DiscoveredSpeaker { try probeResult.get() }
}

/// Blocked on the first search, allowed from the second: what happens when the user turns KEFbar
/// on under Local Network while the search is running.
@MainActor
final class AllowedOnSecondSearch: SpeakerFinding, LocalNetworkAccessChecking {
    let speaker: DiscoveredSpeaker
    private(set) var searches = 0
    private(set) var checks = 0

    init(speaker: DiscoveredSpeaker) { self.speaker = speaker }

    nonisolated func speakers() -> AsyncStream<[DiscoveredSpeaker]> {
        let speaker = speaker
        return AsyncStream { continuation in
            Task { @MainActor in
                self.searches += 1
                if self.searches > 1 { continuation.yield([speaker]) }
            }
        }
    }

    nonisolated func probe(host: String) async throws -> DiscoveredSpeaker { throw KEFError.notFound }

    func deniedUpdates() -> AsyncStream<Bool> {
        checks += 1
        let denied = checks == 1
        return AsyncStream { continuation in continuation.yield(denied) }
    }
}

@Suite @MainActor struct PairingTests {
    let speaker = DiscoveredSpeaker(identity: Fixtures.identity, host: "192.168.1.105")

    @Test func listsDiscoveredSpeakersAndAddsOne() async {
        let h = Harness(speakers: [])
        let pairing = PairingModel(app: h.model, finder: FakeFinder(found: [speaker], probeResult: .failure(.notFound)), localNetwork: nil)
        pairing.start()
        await settle()
        #expect(pairing.discovered == [speaker])
        #expect(!pairing.isSearching)
        #expect(!pairing.isPaired(speaker))
        #expect(await pairing.add(speaker))
        #expect(pairing.isPaired(speaker))
        pairing.stop()
    }

    @Test func manualAddressErrorsAreExplained() async {
        let h = Harness(speakers: [])
        let pairing = PairingModel(app: h.model, finder: FakeFinder(found: [], probeResult: .failure(.timedOut)), localNetwork: nil)
        pairing.manualAddress = " 192.168.1.99 "
        #expect(await pairing.addManually() == nil)
        #expect(pairing.probeError?.contains("Nothing answered at 192.168.1.99") == true)

        let notKEF = PairingModel(app: h.model, finder: FakeFinder(found: [], probeResult: .failure(.untrustedCertificate)), localNetwork: nil)
        notKEF.manualAddress = "192.168.1.1"
        #expect(await notKEF.addManually() == nil)
        #expect(notKEF.probeError?.contains("isn’t a KEF speaker") == true)
    }

    @Test func manualAddressPairs() async {
        let h = Harness(speakers: [])
        let pairing = PairingModel(app: h.model, finder: FakeFinder(found: [], probeResult: .success(speaker)), localNetwork: nil)
        pairing.manualAddress = "192.168.1.105"
        #expect(await pairing.addManually() == speaker)
        #expect(h.model.isPaired(speaker.id))
        #expect(await pairing.addManually() == nil)
        #expect(pairing.probeError == "Living Room is already added.")
    }

    @Test func searchesAgainOnceLocalNetworkAccessIsAllowed() async {
        let h = Harness(speakers: [])
        let network = AllowedOnSecondSearch(speaker: speaker)
        let pairing = PairingModel(app: h.model, finder: network, localNetwork: network)
        pairing.start()
        await settle()
        #expect(pairing.isLocalNetworkDenied)
        #expect(pairing.discovered.isEmpty)

        pairing.searchAgainIfAccessWasDenied()
        await settle()
        #expect(!pairing.isLocalNetworkDenied)
        #expect(pairing.discovered == [speaker])

        // Nothing was blocked any more: coming back to the app doesn't restart the search.
        pairing.searchAgainIfAccessWasDenied()
        await settle()
        #expect(network.searches == 2)
        pairing.stop()
    }
}
