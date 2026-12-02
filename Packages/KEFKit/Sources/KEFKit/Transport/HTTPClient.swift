import Foundation

struct HTTPRequest: Equatable, Sendable {
    enum Method: String, Sendable { case get = "GET", post = "POST" }

    var method: Method
    var url: URL
    var headers: [String: String] = [:]
    var body: Data?
    /// Longest silence tolerated while waiting for the answer.
    var timeout: Duration
}

struct HTTPResponse: Equatable, Sendable {
    var status: Int
    var body: Data
    var contentType: String?

    var isSuccess: Bool { (200..<300).contains(status) }
}

/// Sends raw HTTP requests. Throws ``KEFError`` (connectivity cases) or `CancellationError`.
protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Closes every connection; the client stays usable and reconnects on the next request.
    func disconnect()
}
