import Foundation
import Synchronization

/// ``HTTPClient`` over one `URLSession`, pinned to KEF's CA for one IP address.
///
/// The session is created on first use and dropped by ``disconnect()``, so an idle
/// client holds no socket. It keeps a single keep-alive connection: the speaker
/// copes badly with many TLS handshakes.
final class URLSessionHTTPClient: HTTPClient {
    private let host: String
    private let session = Mutex<URLSession?>(nil)

    init(host: String) {
        self.host = host
    }

    deinit {
        disconnect()
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            return try await sendOnce(request)
        } catch KEFError.unreachable(let detail) where detail == Self.connectionLost {
            // The first request on a keep-alive socket the speaker silently closed fails:
            // retry once on a fresh connection. Every request we send is idempotent.
            disconnect()
            return try await sendOnce(request)
        }
    }

    func disconnect() {
        session.withLock { session in
            // In-flight requests finish (a long poll is cancelled through its task instead).
            session?.finishTasksAndInvalidate()
            session = nil
        }
    }

    private func sendOnce(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        urlRequest.timeoutInterval = request.timeout.seconds
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        do {
            let (data, response) = try await currentSession().data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw KEFError.invalidResponse("not HTTP")
            }
            return HTTPResponse(
                status: http.statusCode, body: data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        } catch let error as URLError {
            throw Self.map(error)
        }
    }

    private func currentSession() -> URLSession {
        session.withLock { session in
            if let session { return session }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpMaximumConnectionsPerHost = 1
            configuration.waitsForConnectivity = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.connectionProxyDictionary = [:]  // a LAN device: never through a proxy
            configuration.timeoutIntervalForResource = 7 * 24 * 3600
            let created = URLSession(
                configuration: configuration, delegate: PinnedSessionDelegate(ipAddress: host), delegateQueue: nil)
            session = created
            return created
        }
    }

    private static let connectionLost = "connection lost"

    private static func map(_ error: URLError) -> Error {
        switch error.code {
        case .cancelled:
            // Our delegate cancels the challenge when the certificate isn't KEF's;
            // otherwise the task itself was cancelled.
            return Task.isCancelled ? CancellationError() : KEFError.untrustedCertificate
        case .timedOut: return KEFError.timedOut
        case .networkConnectionLost: return KEFError.unreachable(detail: connectionLost)
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot, .secureConnectionFailed:
            return KEFError.untrustedCertificate
        case .badServerResponse, .cannotParseResponse, .zeroByteResource:
            return KEFError.invalidResponse(error.code.description)
        default: return KEFError.unreachable(detail: error.code.description)
        }
    }
}

/// Pins TLS to KEF's CA and refuses redirects.
private final class PinnedSessionDelegate: NSObject, URLSessionTaskDelegate {
    let ipAddress: String

    init(ipAddress: String) {
        self.ipAddress = ipAddress
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.cancelAuthenticationChallenge, nil)  // the API never asks for HTTP auth
        }
        guard space.host == ipAddress, KEFTrust.evaluate(trust, ipAddress: ipAddress) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

private extension URLError.Code {
    var description: String {
        switch self {
        case .cannotConnectToHost: KEFError.connectionRefusedDetail
        case .cannotFindHost: "unknown host"
        case .notConnectedToInternet: "no network"
        case .networkConnectionLost: "connection lost"
        default: "URL error \(rawValue)"
        }
    }
}

extension Duration {
    var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
