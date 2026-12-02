import KEFKit
import KEFbarCore

extension SpeakerSource {
    /// Name as KEF Connect shows it.
    var displayName: String {
        switch self {
        case .wifi: "Wi‑Fi"
        case .bluetooth: "Bluetooth"
        case .tv: "TV"
        case .optical: "Optical"
        case .coaxial: "Coaxial"
        case .analog: "Analog"
        case .usb: "USB"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    var symbolName: String {
        switch self {
        case .wifi: "wifi"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .tv: "tv"
        case .optical: "cable.connector"
        case .coaxial: "cable.coaxial"
        case .analog: "waveform"
        case .usb: "cable.connector.horizontal"
        default: "hifispeaker"
        }
    }
}

extension QuickControl {
    var displayName: String {
        switch self {
        case .power: "Power"
        case .input(let source): source.displayName
        }
    }
}

extension SpeakerModel {
    /// "Optical · LS50 Wireless II", "Standby", "Not reachable", "Connecting…".
    var subtitle: String {
        switch availability {
        case .on:
            let input = state?.source?.displayName ?? "On"
            return [input, modelName].compactMap { $0 }.joined(separator: " · ")
        case .standby: return "Standby"
        case .unreachable: return "Not reachable"
        case .connecting: return "Connecting…"
        }
    }

    /// For Settings: "Connected", "Standby"... with the address and firmware.
    var connectionSummary: String {
        switch snapshot.status {
        case .live: availability == .standby ? "Connected · Standby" : "Connected"
        case .connecting: "Connecting…"
        case .unreachable: "Not reachable"
        case .idle: state == nil ? "Not connected" : "Connected"
        }
    }
}
