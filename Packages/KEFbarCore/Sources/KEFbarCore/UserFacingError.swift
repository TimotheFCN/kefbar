import Foundation
import KEFKit

/// Short, plain-English explanations of failures, for the panel and Settings.
public enum UserFacingError {
    public static func message(for error: any Error) -> String {
        guard let error = error as? KEFError else {
            if error is CancellationError { return "Cancelled." }
            return "Something went wrong (\(error.localizedDescription))."
        }
        switch error {
        case .unreachable, .timedOut, .notFound:
            return "The speaker isn’t responding. Check that it’s plugged in and on the same network as this Mac."
        case .untrustedCertificate, .wrongDevice:
            return "The device at this address isn’t a KEF speaker."
        case .http(let status, let message):
            return "The speaker refused the request (\(message ?? "error \(status)"))."
        case .authenticationFailed:
            return "The speaker refused KEFbar’s credentials. Remove the speaker and add it again."
        case .signedWritesRequired:
            return "This speaker’s firmware needs a newer KEFbar."
        case .webLoginRequired:
            return "The speaker’s web page is password-protected. Turn the password off in KEF Connect."
        case .invalidResponse:
            return "The speaker sent an answer KEFbar doesn’t understand."
        case .wakeFailed:
            return "The speaker didn’t wake up. Try again, or use its remote."
        }
    }

    /// Errors when identifying a speaker at a typed address.
    public static func probeMessage(for error: any Error, host: String) -> String {
        if let error = error as? KEFError {
            switch error {
            case .unreachable(let detail) where detail.contains("not an IPv4 address"):
                return "“\(host)” isn’t an IPv4 address. Type it like 192.168.1.20."
            case .unreachable, .timedOut, .notFound:
                return "Nothing answered at \(host). Check the address, and that the speaker is on and on the same network."
            case .untrustedCertificate, .wrongDevice, .webLoginRequired, .invalidResponse, .http:
                return "The device at \(host) isn’t a KEF speaker that KEFbar supports."
            default:
                break
            }
        }
        return message(for: error)
    }
}
