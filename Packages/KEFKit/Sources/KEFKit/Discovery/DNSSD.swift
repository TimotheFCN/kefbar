import Foundation
import dnssd

/// Resolves a Bonjour service instance to an IPv4 address with the dns_sd API.
///
/// Requests go to the IPv4 address rather than the `.local` name: the speaker's
/// certificate lists IP addresses only, and an address avoids an mDNS lookup per request.
enum DNSSD {
    private static let queue = DispatchQueue(label: "KEFKit.dnssd")

    static func ipv4Address(
        ofService name: String, type: String, domain: String, interfaceIndex: UInt32, timeout: Duration = .seconds(3)
    ) async -> String? {
        let target = await lookup(timeout: timeout) { ref, context in
            DNSServiceResolve(&ref, 0, interfaceIndex, name, type, domain, { _, _, _, error, _, target, _, _, _, context in
                Lookup.from(context).finish(error == kDNSServiceErr_NoError ? target.map { String(cString: $0) } : nil)
            }, context)
        }
        guard let target else { return nil }
        return await lookup(timeout: timeout) { ref, context in
            DNSServiceGetAddrInfo(
                &ref, 0, interfaceIndex, DNSServiceProtocol(kDNSServiceProtocol_IPv4), target,
                { _, flags, _, error, _, address, _, context in
                    guard error == kDNSServiceErr_NoError, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0,
                        let address, address.pointee.sa_family == sa_family_t(AF_INET)
                    else { return }
                    Lookup.from(context).finish(DNSSD.ipv4String(address))
                }, context)
        }
    }

    fileprivate static func ipv4String(_ address: UnsafePointer<sockaddr>) -> String? {
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { socketAddress in
            var inAddress = socketAddress.pointee.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &inAddress, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
    }

    /// Runs one dns_sd operation until its first answer, the timeout or cancellation.
    private static func lookup(
        timeout: Duration,
        start: @escaping @Sendable (inout DNSServiceRef?, UnsafeMutableRawPointer) -> DNSServiceErrorType
    ) async -> String? {
        let lookup = Lookup()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    lookup.continuation = continuation
                    // `lookup` outlives the operation: this frame keeps it until `finish`,
                    // which deallocates the service ref, so no callback can follow.
                    let error = start(&lookup.ref, Unmanaged.passUnretained(lookup).toOpaque())
                    guard error == kDNSServiceErr_NoError, let ref = lookup.ref else {
                        lookup.ref = nil
                        return lookup.finish(nil)
                    }
                    DNSServiceSetDispatchQueue(ref, queue)
                    queue.asyncAfter(deadline: .now() + timeout.seconds) { lookup.finish(nil) }
                }
            }
        } onCancel: {
            queue.async { lookup.finish(nil) }
        }
    }

    /// State of one operation, confined to `DNSSD.queue`.
    private final class Lookup: @unchecked Sendable {
        var ref: DNSServiceRef?
        var continuation: CheckedContinuation<String?, Never>?

        static func from(_ context: UnsafeMutableRawPointer?) -> Lookup {
            Unmanaged<Lookup>.fromOpaque(context!).takeUnretainedValue()
        }

        func finish(_ result: String?) {
            if let ref {
                DNSServiceRefDeallocate(ref)
                self.ref = nil
            }
            continuation?.resume(returning: result)
            continuation = nil
        }
    }
}
