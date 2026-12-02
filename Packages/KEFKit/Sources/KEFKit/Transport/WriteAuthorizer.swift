import Foundation

/// How POST requests are authorized: the only thing that differs between the firmware regimes.
///
/// * Secure API, port 4430 (current firmware, KEF Connect): ``SignedWrites``.
/// * Plain HTTP on port 80 with open writes (old firmware): ``UnsignedWrites``.
/// * Port 80 with signed *and* AES-encrypted writes (`settings:/webserver/authMode` = `setData`)
///   is not implemented; it would be another authorizer rewriting the body in ``authorize(_:)``.
protocol WriteAuthorizer: Sendable {
    /// Last step before a POST is sent: sign it, encrypt it… The body must not change afterwards.
    func authorize(_ request: inout HTTPRequest) async throws
    /// Called once when a POST got HTTP 401. Returns whether to authorize again and retry.
    func recoverFromUnauthorized() async throws -> Bool
    /// Makes sure the speaker knows us (no-op when the regime has no users).
    func pair() async throws
}

/// Old firmware: writes are open on port 80.
struct UnsignedWrites: WriteAuthorizer {
    func authorize(_ request: inout HTTPRequest) async throws {}

    func recoverFromUnauthorized() async throws -> Bool {
        throw KEFError.signedWritesRequired
    }

    func pair() async throws {}
}

/// Secure API: every POST carries an HMAC signature by a user we create on the speaker.
actor SignedWrites: WriteAuthorizer {
    private let speakerID: String
    private let store: any CredentialStore
    private let http: any HTTPClient
    private let setDataURL: URL
    private var credentials: APICredentials?
    private var provisioning: Task<APICredentials, Error>?

    init(speakerID: String, store: any CredentialStore, http: any HTTPClient, baseURL: URL) {
        self.speakerID = speakerID
        self.store = store
        self.http = http
        self.setDataURL = baseURL.appending(path: "api/setData")
        self.credentials = store.username(forSpeaker: speakerID).map(APICredentials.init(username:))
    }

    func authorize(_ request: inout HTTPRequest) async throws {
        let signer = RequestSigner(credentials: try await currentCredentials())
        request.headers["Authorization"] = signer.authorization(
            url: request.url.absoluteString, body: request.body ?? Data())
    }

    func recoverFromUnauthorized() async throws -> Bool {
        // The speaker forgot our user (factory reset, user list cleared…): create it again.
        try await provision(credentials ?? .generate())
        return true
    }

    func pair() async throws {
        try await provision(credentials ?? .generate())
    }

    private func currentCredentials() async throws -> APICredentials {
        if let credentials { return credentials }
        return try await provision(.generate())
    }

    /// Creates the user; concurrent callers share one request.
    @discardableResult
    private func provision(_ candidate: APICredentials) async throws -> APICredentials {
        if let provisioning { return try await provisioning.value }
        let task = Task { try await Self.addUser(candidate, http: http, url: setDataURL) }
        provisioning = task
        defer { provisioning = nil }
        let created = try await task.value
        credentials = created
        store.setUsername(created.username, forSpeaker: speakerID)
        return created
    }

    /// Unauthenticated `webserver:addUser`. "Already exists" (HTTP 500) counts as success.
    private static func addUser(_ credentials: APICredentials, http: any HTTPClient, url: URL) async throws
        -> APICredentials
    {
        let value: JSONValue = .object([
            ("name", .string(credentials.username)),
            ("password", .string(credentials.password)),
            ("title", .string("")),
        ])
        let body = APIRequests.setDataBody(path: APIPath.addUser, role: "activate", value: value)
        let request = HTTPRequest(
            method: .post, url: url, headers: APIRequests.jsonHeaders, body: body, timeout: APIRequests.signedTimeout)
        let response = try await http.send(request)
        let message = APIRequests.errorMessage(response.body)
        guard response.isSuccess || message?.contains("already exists") == true else {
            throw KEFError.http(status: response.status, message: message)
        }
        return credentials
    }
}
