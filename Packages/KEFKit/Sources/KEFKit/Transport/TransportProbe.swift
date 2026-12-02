import Foundation
import os

/// Chooses the transport regime for a host.
///
/// Port 4430 (secure API) is tried first with a short timeout. When it answers it is used,
/// and once a speaker is known to have it (we hold an API user for it) plain HTTP is never
/// used again: a speaker never downgrades. Plain HTTP on port 80 is used only when port 4430
/// refuses the connection (older firmware has nothing listening there). Any other failure
/// (an untrusted certificate, a timeout) is reported: falling back on those would let a device
/// that isn't KEF's, or a network that drops TLS, steer us to the unauthenticated port.
struct TransportProbe: Sendable {
    static let timeout: Duration = .seconds(3)
    private static let log = Logger(subsystem: "KEFKit", category: "TransportProbe")

    var speakerID: String?
    var credentials: any CredentialStore
    var makeHTTPClient: @Sendable (_ host: String) -> any HTTPClient = { URLSessionHTTPClient(host: $0) }

    /// Opens a transport to `host` and returns it with the MAC address the speaker reported.
    func open(host: String) async throws -> (transport: any SpeakerTransport, mac: String?) {
        let secure = transport(host: host, secure: true)
        do {
            let mac = try await macAddress(secure)
            Self.log.info("\(host, privacy: .public): secure API on port 4430")
            return (secure, mac)
        } catch let error as KEFError where error.isConnectionRefused && !knownSecure {
            secure.disconnect()
            let plain = transport(host: host, secure: false)
            do {
                let mac = try await macAddress(plain)
                Self.log.info("\(host, privacy: .public): no secure API (\(error)), using plain HTTP")
                return (plain, mac)
            } catch {
                plain.disconnect()
                throw error
            }
        } catch {
            secure.disconnect()
            throw error
        }
    }

    private var knownSecure: Bool {
        speakerID.map { credentials.username(forSpeaker: $0) != nil } ?? false
    }

    private func macAddress(_ transport: HTTPSpeakerTransport) async throws -> String? {
        let value = try await transport.get(APIPath.macAddress, timeout: Self.timeout)
        return value.stringValue.flatMap(MACAddress.normalized)
    }

    private func transport(host: String, secure: Bool) -> HTTPSpeakerTransport {
        let baseURL = APIRequests.baseURL(host: host, secure: secure)
        let commands = makeHTTPClient(host)
        let authorizer: any WriteAuthorizer =
            if secure, let speakerID {
                SignedWrites(speakerID: speakerID, store: credentials, http: commands, baseURL: baseURL)
            } else if secure {
                SignedWrites(speakerID: "", store: InMemoryCredentialStore(), http: commands, baseURL: baseURL)
            } else {
                UnsignedWrites()
            }
        return HTTPSpeakerTransport(
            host: host, baseURL: baseURL, commands: commands, longPoll: makeHTTPClient(host), authorizer: authorizer)
    }
}
