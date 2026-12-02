import Foundation
import Security

/// Trust evaluation for the HTTPS API on port 4430.
///
/// Speakers present a certificate issued by KEF's private root CA, whose subjectAltName
/// lists only IP addresses. Like KEF Connect, the client trusts that CA alone (anchor-only
/// evaluation, no system roots) and requires the IP address it connected to in the SAN.
enum KEFTrust {
    /// `C=HK, O=KEF, CN=KEF-CA`, valid 2025-04-16 → 2045-04-11, SHA-256
    /// E5:F2:CE:C7:92:26:CC:3E:3C:88:24:38:74:7B:4F:BD:AE:89:33:86:BD:40:DA:7F:1C:13:FC:7D:7C:B1:E4:5B.
    private static let rootDER = Data(base64Encoded: """
        MIIDiTCCAnGgAwIBAgIUPdcMVcifwg5uyfe947k0f9j84wswDQYJKoZIhvcNAQELBQAwVDELMAkGA1UEBhMCSEsxEjAQ\
        BgNVBAgMCUhvbmcgS29uZzESMBAGA1UEBwwJSG9uZyBLb25nMQwwCgYDVQQKDANLRUYxDzANBgNVBAMMBktFRi1DQTAe\
        Fw0yNTA0MTYxMTIxMjRaFw00NTA0MTExMTIxMjRaMFQxCzAJBgNVBAYTAkhLMRIwEAYDVQQIDAlIb25nIEtvbmcxEjAQ\
        BgNVBAcMCUhvbmcgS29uZzEMMAoGA1UECgwDS0VGMQ8wDQYDVQQDDAZLRUYtQ0EwggEiMA0GCSqGSIb3DQEBAQUAA4IB\
        DwAwggEKAoIBAQCvW6BZZo6/yXIKnW/MjfH98poFgqeU1LD2OuSotMJ7wK6Zs3gvrQwNxBhjLYyxnY8xTkWndjn2ZO9f\
        4MNs+KfJKQAGs9bnBmOyR86iPIoGKQeVlbxvMqijR107Qm6/Nc5qNuzpwvVQP4Y8fHSLlLckUjwPQXJVDp8jXzC42Ksc\
        1QdFXU5RB3WW4ZJ2/An6dlEQX63e1YbroXf8PNCsJCtL8cTM4L4tOVGX7fkSbd1evIT5ov6Y64NW2Vfn8GoLMxtNvoFI\
        03SqnZtyQFse1e/qz4zEPg4st8R4mHLvAElVRgIXFoRr8GgghlpKs2dwgGPQyaQp5GxyDxhE7OmCJeuhAgMBAAGjUzBR\
        MB0GA1UdDgQWBBR04vp9Ece9c2/OzmhcPtBNFZR7AjAfBgNVHSMEGDAWgBR04vp9Ece9c2/OzmhcPtBNFZR7AjAPBgNV\
        HRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBAQAl//C1SiRnENWzAY5tr2GxS9pSlf4HeizrJQ5jKB/8Vmk1dxJJ\
        sX0OGHAgOJC73mHppi2nxOkwf5q5sYZwPVMXD4osL0D4qzIB175CyGMaW2GqUkevlUdjjjA9CGZEinRrL1Qic97nGVUA\
        8icqHmJVV2Dpsyjh2wkNhoInk8acLeWzPGTNhoywLFNTXdPaxzjHFgqYFcf4p72QLb7u+3l17OS1gjd3nDle9sS+8jXg\
        aPudOZg16DbgXUMF6R1oI+Gi2VueBjEz2zq598uSTX4VbEuNEj0PUhU5xbB2eTeE+jqBlizhVwkeKyFAm5/7tXA3PH9x\
        LY1rM7kJb7phrvir
        """)!

    static let rootCertificate: SecCertificate = SecCertificateCreateWithData(nil, rootDER as CFData)!

    /// Whether `trust` chains to the KEF root and names `ipAddress`.
    static func evaluate(_ trust: SecTrust, ipAddress: String) -> Bool {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, ipAddress as CFString))
        SecTrustSetAnchorCertificates(trust, [rootCertificate] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        SecTrustSetNetworkFetchAllowed(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }
}
