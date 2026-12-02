import Foundation

/// The speaker API over HTTP(S):
///
///     GET  /api/getData?path=<p>&roles=value          -> [ {typed value} ]
///     POST /api/setData {"path","role","value"}        -> true, null or an echo (any 2xx is success)
///     POST /api/event/modifyQueue {subscribe, unsubscribe} -> "{queue-id}"
///     GET  /api/event/pollQueue?queueId=<id>&timeout=<s> -> [ events ] ([] or empty when the hold expires)
///
/// Errors are HTTP 500 with `{"error":{"name":…,"message":…}}`.
struct HTTPSpeakerTransport: SpeakerTransport {
    let host: String
    private let baseURL: URL
    /// Commands and reads: one keep-alive connection.
    private let commands: any HTTPClient
    /// The long poll gets its own connection so it never delays a command.
    private let longPoll: any HTTPClient
    private let authorizer: any WriteAuthorizer

    init(host: String, baseURL: URL, commands: any HTTPClient, longPoll: any HTTPClient, authorizer: any WriteAuthorizer) {
        self.host = host
        self.baseURL = baseURL
        self.commands = commands
        self.longPoll = longPoll
        self.authorizer = authorizer
    }

    func get(_ path: String) async throws -> TypedValue {
        try await get(path, timeout: APIRequests.readTimeout)
    }

    func get(_ path: String, timeout: Duration) async throws -> TypedValue {
        let url = APIRequests.url(baseURL, "api/getData", query: [("path", path), ("roles", "value")])
        let body = try await send(HTTPRequest(method: .get, url: url, timeout: timeout), on: commands)
        switch body {
        case .array(let items)? where !items.isEmpty: return try TypedValue(json: items[0])
        case let value? where value["type"] != nil: return try TypedValue(json: value)  // tolerated: a bare value
        default: throw KEFError.invalidResponse("getData \(path): \(body?.text.prefix(120) ?? "empty")")
        }
    }

    func set(_ path: String, to value: TypedValue, timeout: Duration?) async throws {
        let body = APIRequests.setDataBody(path: path, role: "value", value: value.json)
        _ = try await post("api/setData", body: body, timeout: timeout ?? APIRequests.signedTimeout)
    }

    func pair() async throws {
        try await authorizer.pair()
    }

    func subscribe(to paths: [String]) async throws -> String {
        let subscriptions = paths.map { JSONValue.object([("path", .string($0)), ("type", .string("itemWithValue"))]) }
        let body = JSONValue.object([("subscribe", .array(subscriptions)), ("unsubscribe", .array([]))])
        // The answer is a JSON string holding the id with its braces; it is passed back verbatim.
        guard let id = try await post("api/event/modifyQueue", body: body.serialized)?.stringValue, !id.isEmpty else {
            throw KEFError.invalidResponse("modifyQueue returned no queue id")
        }
        return id
    }

    func poll(queue: String, hold: Duration) async throws -> [SpeakerEvent] {
        let seconds = Int(hold.seconds.rounded())
        let url = APIRequests.url(
            baseURL, "api/event/pollQueue", query: [("queueId", queue), ("timeout", String(seconds))])
        // The speaker answers only when something changes or the hold expires, so the
        // client-side timeout must be longer than the hold.
        let request = HTTPRequest(method: .get, url: url, timeout: hold + APIRequests.pollMargin)
        return try SpeakerEvent.parse(try await send(request, on: longPoll))
    }

    func disconnect() {
        commands.disconnect()
        longPoll.disconnect()
    }

    // MARK: - Plumbing

    private func post(_ endpoint: String, body: Data, timeout: Duration = APIRequests.signedTimeout) async throws
        -> JSONValue?
    {
        var request = HTTPRequest(
            method: .post, url: baseURL.appending(path: endpoint), headers: APIRequests.jsonHeaders, body: body,
            timeout: timeout)
        let unsigned = request
        try await authorizer.authorize(&request)
        do {
            return try await send(request, on: commands)
        } catch KEFError.http(status: 401, _) {
            guard try await authorizer.recoverFromUnauthorized() else { throw KEFError.authenticationFailed }
            request = unsigned
            try await authorizer.authorize(&request)
            do {
                return try await send(request, on: commands)
            } catch KEFError.http(status: 401, _) {
                throw KEFError.authenticationFailed
            }
        }
    }

    /// Sends and decodes the JSON answer (`nil` for an empty body).
    private func send(_ request: HTTPRequest, on client: any HTTPClient) async throws -> JSONValue? {
        let response = try await client.send(request)
        if response.contentType?.contains("text/html") == true || response.body.first == UInt8(ascii: "<") {
            throw KEFError.webLoginRequired
        }
        guard response.isSuccess else {
            throw KEFError.http(status: response.status, message: APIRequests.errorMessage(response.body))
        }
        if response.body.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return nil }
        return try JSONValue(parsing: response.body)
    }
}

/// Request building shared by the transport and provisioning.
enum APIRequests {
    static let securePort = 4430
    static let readTimeout: Duration = .seconds(8)
    /// Default for writes. Some firmware is reported to delay a 401 for an unknown user by about
    /// 10 s (4.1.192 answers at once); the timeout must let that answer through so the user is re-created.
    static let signedTimeout: Duration = .seconds(20)
    static let pollMargin: Duration = .seconds(15)
    static let jsonHeaders = ["Content-Type": "application/json"]

    static func baseURL(host: String, secure: Bool) -> URL {
        URL(string: secure ? "https://\(host):\(securePort)/" : "http://\(host)/")!
    }

    static func setDataBody(path: String, role: String, value: JSONValue) -> Data {
        JSONValue.object([("path", .string(path)), ("role", .string(role)), ("value", value)]).serialized
    }

    /// Query values are percent-encoded strictly (RFC 3986 unreserved set): queue ids contain braces.
    static func url(_ base: URL, _ endpoint: String, query: [(String, String)]) -> URL {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = query.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        return URL(string: base.appending(path: endpoint).absoluteString + "?" + encoded.joined(separator: "&"))!
    }

    /// The `message` of an error answer, or its text.
    static func errorMessage(_ body: Data) -> String? {
        if let json = try? JSONValue(parsing: body), let message = json["error"]?["message"]?.stringValue {
            return message
        }
        let text = String(decoding: body.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
