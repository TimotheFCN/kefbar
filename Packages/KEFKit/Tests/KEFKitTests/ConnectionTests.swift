import Foundation
import Security
import Synchronization
import Testing

@testable import KEFKit

/// The shared connection attempt, link-loss detection and device verification.
@Suite struct ConnectionTests {
    static let identity = SpeakerClientTests.identity

    /// A client whose connection takes `connectDelay` and counts the attempts.
    static func slowConnectClient(
        _ speaker: FakeSpeaker, connectDelay: Duration = .milliseconds(150), attempts: Counter = Counter()
    ) -> SpeakerClient {
        SpeakerClient(
            identity: identity, lastKnownHost: "10.0.0.9",
            open: { _ in
                attempts.increment()
                try await Task.sleep(for: connectDelay)
                return (speaker, identity.id)
            },
            locate: { _ in nil }, timing: SpeakerClientTests.fastTiming)
    }

    /// Every status the client publishes.
    final class StatusRecorder: Sendable {
        private let statuses = Mutex<[SpeakerLinkStatus]>([])
        private let task = Mutex<Task<Void, Never>?>(nil)

        init(_ client: SpeakerClient) {
            let updates = client.updates
            task.withLock {
                $0 = Task {
                    for await snapshot in updates { self.statuses.withLock { $0.append(snapshot.status) } }
                }
            }
        }

        func stop() -> [SpeakerLinkStatus] {
            task.withLock { $0?.cancel() }
            return statuses.withLock { $0 }
        }
    }

    @Test func networkChangeDuringAConnectNeitherDropsTheWriteNorFlagsTheLink() async throws {
        let speaker = FakeSpeaker()
        let attempts = Counter()
        let client = Self.slowConnectClient(speaker, attempts: attempts)
        let recorder = StatusRecorder(client)
        await client.setLive(true)
        try await Task.sleep(for: .milliseconds(30))
        await client.setVolume(30)  // waits for the same connection
        try await Task.sleep(for: .milliseconds(20))
        await client.networkChanged()  // abandons the attempt in progress

        #expect(await eventually { client.snapshot.status == .live })
        await client.waitForPendingVolume()
        #expect(speaker.volumeWrites == [30])
        #expect(attempts.count == 2)  // the abandoned attempt and its replacement, shared by both callers
        #expect(!recorder.stop().contains { if case .unreachable = $0 { true } else { false } })
        await client.setLive(false)
    }

    @Test func stoppingLiveDuringAConnectStillDeliversTheWrite() async throws {
        let speaker = FakeSpeaker()
        let client = Self.slowConnectClient(speaker)
        await client.setLive(true)
        try await Task.sleep(for: .milliseconds(30))
        await client.setVolume(31)
        try await Task.sleep(for: .milliseconds(20))
        await client.setLive(false)  // e.g. the panel closed mid-connect

        await client.waitForPendingVolume()
        #expect(speaker.volumeWrites == [31])
        #expect(client.snapshot.status == .idle)
    }

    @Test func aCancelledCallerDoesNotCancelTheSharedAttempt() async throws {
        let speaker = FakeSpeaker()
        let attempts = Counter()
        let client = Self.slowConnectClient(speaker, attempts: attempts)
        let impatient = Task { try await client.refresh() }
        try await Task.sleep(for: .milliseconds(30))
        await client.setVolume(12)
        impatient.cancel()
        await client.waitForPendingVolume()
        #expect(speaker.volumeWrites == [12])
        #expect(attempts.count == 1)
    }

    @Test func aSilentSpeakerMarksTheLinkAtTheFirstFailedWrite() async throws {
        let speaker = FakeSpeaker()
        var timing = SpeakerClientTests.fastTiming
        timing.pollHold = .seconds(30)  // the long poll alone would notice much later
        timing.volumeWriteTimeout = .milliseconds(40)
        let client = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { _ in
                if speaker.isSilent { throw KEFError.timedOut }
                return (speaker, Self.identity.id)
            },
            locate: { _ in nil }, timing: timing)
        await client.setLive(true)
        #expect(await eventually { client.snapshot.status == .live })

        speaker.state.withLock { $0.silent = true }
        await client.setVolume(40)
        #expect(await eventually(timeout: .milliseconds(150)) {
            if case .unreachable = client.snapshot.status { true } else { false }
        })
        await client.waitForPendingVolume()
        // A short first attempt; the retry found no speaker to connect to.
        #expect(speaker.state.withLock { $0.timedOutWrites } == [.milliseconds(40)])
        #expect(client.snapshot.status != .live)

        speaker.state.withLock { $0.silent = false }
        #expect(await eventually { client.snapshot.status == .live })  // the restarted loop resyncs
        await client.setLive(false)
    }

    @Test func aDeviceThatDoesNotNameItselfIsRefused() async throws {
        let speaker = FakeSpeaker()
        let client = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { _ in (speaker, nil) }, locate: { _ in nil }, timing: SpeakerClientTests.fastTiming)
        await #expect(throws: KEFError.wrongDevice(found: nil)) { try await client.refresh() }
        await client.setVolume(10)
        await client.waitForPendingVolume()
        #expect(speaker.writes.isEmpty)
    }
}

@Suite struct TransportFallbackTests {
    func probe(secureError: KEFError) -> (TransportProbe, FakeHTTPClient) {
        let http = FakeHTTPClient { request in
            if request.url.scheme == "https" { throw secureError }
            return .json(TransportProbeTests.mac)
        }
        let probe = TransportProbe(
            speakerID: "84:17:15:AB:CD:EF", credentials: InMemoryCredentialStore(), makeHTTPClient: { _ in http })
        return (probe, http)
    }

    @Test(arguments: [KEFError.untrustedCertificate, .timedOut, .unreachable(detail: "no network")])
    func onlyARefusedSecurePortFallsBackToPlainHTTP(error: KEFError) async throws {
        let (probe, http) = probe(secureError: error)
        await #expect(throws: error) { try await probe.open(host: "10.0.0.9") }
        #expect(http.requests.map { $0.url.scheme } == ["https"])
    }

    @Test func aRefusedSecurePortFallsBack() async throws {
        let (probe, http) = probe(secureError: .unreachable(detail: KEFError.connectionRefusedDetail))
        _ = try await probe.open(host: "10.0.0.9")
        #expect(http.requests.map { $0.url.scheme } == ["https", "http"])
    }
}

@Suite struct KEFTrustTests {
    /// Self-signed, `CN=KEF-device, O=KEF`, SAN `IP:10.0.0.9`, valid 2026-12-02 → 2046-11-27
    /// (made with `openssl req -x509 … -addext subjectAltName=IP:10.0.0.9`).
    static let selfSignedLeaf = Data(base64Encoded: """
        MIIBtzCCAV2gAwIBAgIUSc54CsSiDuE2cfkekbP+mPBzNikwCgYIKoZIzj0EAwIwMDELMAkGA1UEBhMCSEsxDDAKBgNVBAoM\
        A0tFRjETMBEGA1UEAwwKS0VGLWRldmljZTAeFw0yNjEyMDIwMDQyMzJaFw00NjExMjcwMDQyMzJaMDAxCzAJBgNVBAYTAkhL\
        MQwwCgYDVQQKDANLRUYxEzARBgNVBAMMCktFRi1kZXZpY2UwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATZQfwkiiML3cSr\
        Flmr8BH0ksQx1ln7AIOxuxLuRRE2JBJeTeubl24/MwgDKTHtA9++CrZb/fI/rD/zuxHT6MvDo1UwUzAdBgNVHQ4EFgQUi/Wn\
        z8h97YMoADWqUm+7T5H8Jz0wDwYDVR0RBAgwBocECgAACTAMBgNVHRMBAf8EAjAAMBMGA1UdJQQMMAoGCCsGAQUFBwMBMAoG\
        CCqGSM49BAMCA0gAMEUCIByy43MA8mVh1QwI2VNtzFrvaaYdRc1K+A467itiR05iAiEArUYoyJRyVnmxtECII0balp26GQcI\
        eVNGNAYI0MFMLhc=
        """)!

    static func trust(_ certificates: [SecCertificate]) throws -> SecTrust {
        var trust: SecTrust?
        let status = SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateBasicX509(), &trust)
        try #require(status == errSecSuccess)
        let created = try #require(trust)
        // Inside both certificates' validity, so only the checks under test can fail.
        SecTrustSetVerifyDate(created, Date(timeIntervalSince1970: 1_798_761_600) as CFDate)  // 2027-01-01
        return created
    }

    @Test func aSelfSignedCertificateNamingTheAddressIsRefused() throws {
        let leaf = try #require(SecCertificateCreateWithData(nil, Self.selfSignedLeaf as CFData))
        #expect(!KEFTrust.evaluate(try Self.trust([leaf]), ipAddress: "10.0.0.9"))
    }

    @Test func theKEFRootItselfDoesNotNameAnAddress() throws {
        #expect(!KEFTrust.evaluate(try Self.trust([KEFTrust.rootCertificate]), ipAddress: "10.0.0.9"))
    }

    @Test func aSelfSignedLeafPresentedWithTheKEFRootIsRefused() throws {
        // A chain that merely includes KEF's root doesn't make an unrelated leaf trusted.
        let leaf = try #require(SecCertificateCreateWithData(nil, Self.selfSignedLeaf as CFData))
        #expect(!KEFTrust.evaluate(try Self.trust([leaf, KEFTrust.rootCertificate]), ipAddress: "10.0.0.9"))
    }
}

@Suite struct ReachabilityCheckTests {
    @Test func aCheckIsOneReadAndLeavesNothingOpen() async throws {
        let speaker = FakeSpeaker()
        let opens = Counter()
        let client = SpeakerClient(
            identity: SpeakerClientTests.identity, lastKnownHost: "10.0.0.9",
            open: { _ in
                opens.increment()
                return (speaker, SpeakerClientTests.identity.id)
            },
            locate: { _ in nil }, timing: SpeakerClientTests.fastTiming)
        #expect(await client.checkReachable())
        #expect(opens.count == 1)
        #expect(speaker.state.withLock { $0.reads } == 0)  // the connection's identity read was the check
        #expect(await client.checkReachable())
        #expect(opens.count == 2)  // the first connection was closed afterwards
        #expect(client.snapshot.status == .idle)
    }

    @Test func anAbsentSpeakerFails() async throws {
        let client = SpeakerClient(
            identity: SpeakerClientTests.identity, lastKnownHost: "10.0.0.9",
            open: { _ in throw KEFError.timedOut }, locate: { _ in nil }, timing: SpeakerClientTests.fastTiming)
        #expect(await client.checkReachable() == false)
        #expect(client.snapshot.status == .idle)
    }
}
