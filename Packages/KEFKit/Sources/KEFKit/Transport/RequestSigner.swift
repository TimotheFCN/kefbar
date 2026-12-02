import CryptoKit
import Foundation

/// An API user of the secure API (port 4430).
struct APICredentials: Equatable, Sendable {
    var username: String

    /// KEF Connect derives the password from the username: `md5("yek_<name>_user")` in hex.
    /// It is therefore not a secret, and only the username needs to be stored.
    var password: String {
        Insecure.MD5.hash(data: Data("yek_\(username)_user".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func generate() -> APICredentials {
        APICredentials(username: UUID().uuidString.lowercased())
    }
}

/// Builds the `Authorization: HMAC_SHA256 …` header KEF Connect puts on every POST to port 4430.
struct RequestSigner: Sendable {
    var credentials: APICredentials

    /// - Parameters:
    ///   - url: the full URL exactly as sent.
    ///   - body: the exact body bytes sent.
    ///   - nonce: base64 of 6 random bytes (fixed only in tests).
    ///   - timestamp: Unix time in milliseconds (fixed only in tests).
    func authorization(url: String, body: Data, nonce: String = Self.makeNonce(), timestamp: Int64 = Self.now())
        -> String
    {
        // The nonce is itself base64 text, and the header carries the base64 of that text.
        let nonceField = Data(nonce.utf8).base64EncodedString()
        let key = SymmetricKey(data: SHA256.hash(data: Data((nonce + credentials.password).utf8)))
        var message = Data("\(credentials.username).\(nonceField).\(timestamp).\(url).".utf8)
        message.append(body)
        let signature = Data(HMAC<SHA256>.authenticationCode(for: message, using: key)).base64EncodedString()
        let user = Data(credentials.username.utf8).base64EncodedString()
        return "HMAC_SHA256 \(user).\(nonceField).\(timestamp).\(signature)"
    }

    static func makeNonce() -> String {
        Data((0..<6).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
    }

    static func now() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}
