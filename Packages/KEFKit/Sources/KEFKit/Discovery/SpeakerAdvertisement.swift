/// Reads a speaker's Bonjour advertisement (`_kef-info._tcp`).
///
/// Instance names look like `841715ABCDEF@LS50WII`; the TXT record carries
/// `name mac model modelName manufacturer serialNumber version …`.
enum SpeakerAdvertisement {
    static let serviceType = "_kef-info._tcp"

    static func identity(serviceName: String, txt: [String: String]) -> SpeakerIdentity? {
        let parts = serviceName.split(separator: "@", maxSplits: 1).map(String.init)
        guard let mac = txt["mac"].flatMap(MACAddress.normalized) ?? parts.first.flatMap(MACAddress.normalized) else {
            return nil
        }
        return SpeakerIdentity(
            id: mac,
            name: nonEmpty(txt["name"]) ?? parts.last ?? serviceName,
            modelCode: nonEmpty(txt["model"]),
            modelName: nonEmpty(txt["modelName"]),
            serialNumber: nonEmpty(txt["serialNumber"]),
            firmwareVersion: nonEmpty(txt["version"]))
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text != "N/A" else { return nil }
        return text
    }
}
