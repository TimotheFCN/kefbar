/// Errors reported by KEFKit.
public enum KEFError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No answer, connection refused, network down… (`detail` is for logs).
    case unreachable(detail: String)
    case timedOut
    /// Something answered with a certificate that isn't from KEF's private CA.
    case untrustedCertificate
    /// The address answers, but it is another speaker (or not a KEF speaker).
    case wrongDevice(found: String?)
    /// The speaker couldn't be found at its last address nor through Bonjour.
    case notFound
    /// The speaker answered with an HTTP error. `message` is the speaker's explanation.
    case http(status: Int, message: String?)
    /// The speaker rejected our signed request even after re-creating our API user.
    case authenticationFailed
    /// Old-style unsigned writes on port 80 are refused: this firmware requires signed writes.
    case signedWritesRequired
    /// Port 80 served a web login page instead of the API.
    case webLoginRequired
    /// The answer couldn't be understood.
    case invalidResponse(String)
    /// The speaker stayed in standby after the whole wake sequence.
    case wakeFailed

    /// Whether the error means the speaker can't be talked to at its current address,
    /// as opposed to a request it understood and refused.
    public var isConnectivity: Bool {
        switch self {
        case .unreachable, .timedOut, .untrustedCertificate, .wrongDevice, .notFound: true
        default: false
        }
    }

    /// `detail` of ``unreachable(detail:)`` when the host actively refused the connection (TCP reset).
    static let connectionRefusedDetail = "connection refused"

    /// The host answered, refusing the connection: nothing listens on that port.
    var isConnectionRefused: Bool {
        self == .unreachable(detail: Self.connectionRefusedDetail)
    }

    public var description: String {
        switch self {
        case .unreachable(let detail): "Speaker unreachable (\(detail))"
        case .timedOut: "The speaker did not answer in time"
        case .untrustedCertificate: "The device at this address is not a KEF speaker (untrusted certificate)"
        case .wrongDevice(let found): "Another device answers at this address" + (found.map { " (\($0))" } ?? "")
        case .notFound: "Speaker not found on the network"
        case .http(let status, let message): "Speaker error \(status)" + (message.map { ": \($0)" } ?? "")
        case .authenticationFailed: "The speaker rejected this app's credentials"
        case .signedWritesRequired: "This speaker firmware needs signed writes, which aren't supported on port 80"
        case .webLoginRequired: "The speaker asks for its web page password"
        case .invalidResponse(let detail): "Unexpected answer from the speaker (\(detail))"
        case .wakeFailed: "The speaker did not wake up"
        }
    }
}
