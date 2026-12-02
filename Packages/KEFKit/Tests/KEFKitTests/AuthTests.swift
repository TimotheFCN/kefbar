import Foundation
import Testing

@testable import KEFKit

@Suite struct SigningTests {
    let credentials = APICredentials(username: "7f3c2a91-4d0b-4f65-9b3a-8e2f1c6d4a13")

    @Test func passwordDerivation() {
        #expect(credentials.password == "92313c2d5b721cd1541642a5f3db3db0")
    }

    @Test func referenceVector() {
        let header = RequestSigner(credentials: credentials).authorization(
            url: "https://192.168.1.20:4430/api/setData",
            body: Data(#"{"path":"player:volume","role":"value","value":{"type":"i32_","i32_":30}}"#.utf8),
            nonce: "AbCdEf12", timestamp: 1_700_000_000_000)
        #expect(header == "HMAC_SHA256 N2YzYzJhOTEtNGQwYi00ZjY1LTliM2EtOGUyZjFjNmQ0YTEz.QWJDZEVmMTI=.1700000000000.4vSRaLUe/1tOYpPZ83g2KqfImCRZ1PoV4CTV+Teex9M=")
    }

    @Test func freshNonceIsSixBytes() {
        #expect(Data(base64Encoded: RequestSigner.makeNonce())?.count == 6)
        #expect(RequestSigner.makeNonce() != RequestSigner.makeNonce())
    }
}

@Suite struct ProvisioningTests {
    static let host = "192.168.1.20"
    static let speakerID = "84:17:15:AB:CD:EF"

    func transport(_ http: FakeHTTPClient, store: any CredentialStore) -> HTTPSpeakerTransport {
        let base = APIRequests.baseURL(host: Self.host, secure: true)
        return HTTPSpeakerTransport(
            host: Self.host, baseURL: base, commands: http, longPoll: http,
            authorizer: SignedWrites(speakerID: Self.speakerID, store: store, http: http, baseURL: base))
    }

    static func isAddUser(_ request: HTTPRequest) -> Bool {
        request.body.map { String(decoding: $0, as: UTF8.self).contains("webserver:addUser") } ?? false
    }

    @Test func firstWriteProvisionsThenSigns() async throws {
        let http = FakeHTTPClient { _ in .json("true") }
        let store = InMemoryCredentialStore()
        try await transport(http, store: store).set(APIPath.volume, to: .i32(20))

        let requests = http.requests
        #expect(requests.count == 2)
        #expect(Self.isAddUser(requests[0]) && requests[0].headers["Authorization"] == nil)
        let username = try #require(store.username(forSpeaker: Self.speakerID))
        let addUser = try JSONValue(parsing: requests[0].body!)
        #expect(addUser["role"] == .string("activate"))
        #expect(addUser["value"]?["name"] == .string(username))
        #expect(addUser["value"]?["password"] == .string(APICredentials(username: username).password))
        let authorization = try #require(requests[1].headers["Authorization"])
        #expect(authorization.hasPrefix("HMAC_SHA256 \(Data(username.utf8).base64EncodedString())."))
        #expect(requests[1].timeout >= .seconds(15))  // the speaker delays a 401 by ~10 s
    }

    @Test func alreadyExistsCountsAsProvisioned() async throws {
        let http = FakeHTTPClient { request in
            Self.isAddUser(request)
                ? HTTPResponse(status: 500, body: Data(#"{"error":{"message":"Error while adding a new user: given name already exists","name":"error"}}"#.utf8))
                : .json("true")
        }
        let store = InMemoryCredentialStore()
        try await transport(http, store: store).pair()
        #expect(store.username(forSpeaker: Self.speakerID) != nil)
    }

    @Test func unauthorizedReprovisionsAndRetriesOnce() async throws {
        let store = InMemoryCredentialStore()
        store.setUsername("known-user", forSpeaker: Self.speakerID)
        let setDataCalls = Counter()
        let http = FakeHTTPClient { request in
            if Self.isAddUser(request) { return .json("null") }
            return setDataCalls.increment() == 1 ? HTTPResponse(status: 401, body: Data()) : .json("true")
        }
        try await transport(http, store: store).set(APIPath.mute, to: .bool(true))
        let requests = http.requests
        #expect(requests.count == 3)
        #expect(!Self.isAddUser(requests[0]))  // stored user: no provisioning up front
        #expect(Self.isAddUser(requests[1]))
        #expect(requests[1].body.map { String(decoding: $0, as: UTF8.self).contains("known-user") } == true)
        #expect(requests[2].headers["Authorization"] != requests[0].headers["Authorization"])
    }

    @Test func persistentUnauthorizedFails() async throws {
        let http = FakeHTTPClient { request in
            Self.isAddUser(request) ? .json("null") : HTTPResponse(status: 401, body: Data())
        }
        await #expect(throws: KEFError.authenticationFailed) {
            try await transport(http, store: InMemoryCredentialStore()).set(APIPath.volume, to: .i32(1))
        }
        #expect(http.requests.count == 4)  // addUser, write, addUser again, write
    }

    @Test func unsignedWriteRefusedMeansSignedWritesRequired() async throws {
        let http = FakeHTTPClient { _ in HTTPResponse(status: 401, body: Data()) }
        let transport = HTTPSpeakerTransport(
            host: "h", baseURL: APIRequests.baseURL(host: "h", secure: false), commands: http, longPoll: http,
            authorizer: UnsignedWrites())
        await #expect(throws: KEFError.signedWritesRequired) { try await transport.set(APIPath.volume, to: .i32(1)) }
    }
}

@Suite struct TransportProbeTests {
    static let mac = #"[{"type":"string_","string_":"84:17:15:ab:cd:ef"}]"#

    func probe(secureAnswers: Bool, store: any CredentialStore = InMemoryCredentialStore()) -> (TransportProbe, FakeHTTPClient) {
        let http = FakeHTTPClient { request in
            if request.url.scheme == "https", !secureAnswers { throw KEFError.unreachable(detail: "connection refused") }
            return .json(Self.mac)
        }
        let probe = TransportProbe(speakerID: "84:17:15:AB:CD:EF", credentials: store, makeHTTPClient: { _ in http })
        return (probe, http)
    }

    @Test func prefersSecureAPI() async throws {
        let (probe, http) = probe(secureAnswers: true)
        let opened = try await probe.open(host: "10.0.0.9")
        #expect(opened.mac == "84:17:15:AB:CD:EF")
        #expect(http.requests.map(\.url.absoluteString) == [
            "https://10.0.0.9:4430/api/getData?path=settings%3A%2Fsystem%2FprimaryMacAddress&roles=value"
        ])
        #expect(http.requests[0].timeout == TransportProbe.timeout)
    }

    @Test func fallsBackToPlainHTTP() async throws {
        let (probe, http) = probe(secureAnswers: false)
        _ = try await probe.open(host: "10.0.0.9")
        #expect(http.requests.map { $0.url.scheme } == ["https", "http"])
    }

    @Test func neverDowngradesOnceSecureIsKnown() async throws {
        let store = InMemoryCredentialStore()
        store.setUsername("user", forSpeaker: "84:17:15:AB:CD:EF")
        let (probe, http) = probe(secureAnswers: false, store: store)
        await #expect(throws: KEFError.unreachable(detail: "connection refused")) { try await probe.open(host: "10.0.0.9") }
        #expect(http.requests.map { $0.url.scheme } == ["https"])
    }
}
