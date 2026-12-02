import KEFKit
import KEFbarCore
import SwiftUI

// MARK: - First launch: pairing as the Settings page

/// "Add your KEF speaker", above the inline pairing sections.
struct PairingHero: View {
    var body: some View {
        VStack(spacing: 6) {
            SpeakerBadge(size: 54)
                .padding(.bottom, 4)
            Text("Add your KEF speaker")
                .font(.title3.weight(.semibold))
            Text("Speakers found on your network appear here. Pick yours to control its volume, input and power from the menu bar.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}

/// The pairing UI as grouped form sections, for the Settings page when nothing is paired.
/// Browses only while on screen.
struct InlinePairingSections: View {
    @State private var pairing: PairingModel
    @State private var showsManualEntry = false

    init(makePairing: () -> PairingModel) {
        _pairing = State(initialValue: makePairing())
    }

    var body: some View {
        if pairing.isLocalNetworkDenied {
            Section {
                LocalNetworkWarning()
            }
        }
        Section {
            if pairing.discovered.isEmpty {
                EmptyDiscoveryRow(pairing: pairing)
            }
            ForEach(pairing.discovered) { speaker in
                DiscoveredSpeakerRow(pairing: pairing, speaker: speaker, onAdded: { _ in })
            }
            if let error = pairing.addError {
                PairingErrorLabel(text: error)
            }
            if showsManualEntry {
                ManualAddressEntry(pairing: pairing, onAdded: { _ in })
            }
        } footer: {
            HStack {
                if !showsManualEntry {
                    Button("Enter Address Manually…") { showsManualEntry = true }
                        .buttonStyle(.link)
                }
                Spacer()
                SearchStatus(pairing: pairing)
            }
            .font(.callout)
        }
        .onAppear { pairing.start() }
        .onDisappear { pairing.stop() }
        // Back from System Settings, where the user may just have allowed local network access.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pairing.searchAgainIfAccessWasDenied()
        }
    }
}

// MARK: - "Add Another Speaker…" sheet

/// The same content as a sheet, once a speaker is paired.
struct PairingSheet: View {
    @State private var pairing: PairingModel
    @State private var showsManualEntry = false
    @Environment(\.dismiss) private var dismiss
    let onAdded: (String) -> Void

    init(makePairing: () -> PairingModel, onAdded: @escaping (String) -> Void) {
        _pairing = State(initialValue: makePairing())
        self.onAdded = onAdded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a Speaker")
                    .font(.title3.weight(.semibold))
                SearchStatus(pairing: pairing)
                    .font(.callout)
            }

            if pairing.isLocalNetworkDenied {
                LocalNetworkWarning()
                    .padding(10)
                    .background(.orange.opacity(0.1), in: .rect(cornerRadius: 8))
            }

            VStack(spacing: 0) {
                if pairing.discovered.isEmpty {
                    EmptyDiscoveryRow(pairing: pairing)
                        .padding(.horizontal, 16)
                }
                ForEach(Array(pairing.discovered.enumerated()), id: \.element.id) { index, speaker in
                    if index > 0 { Divider().padding(.leading, 44) }
                    DiscoveredSpeakerRow(pairing: pairing, speaker: speaker, onAdded: added)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
            }
            .background(.background, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))

            if let error = pairing.addError {
                PairingErrorLabel(text: error)
            }

            if showsManualEntry {
                ManualAddressEntry(pairing: pairing, onAdded: added)
            }

            HStack {
                if !showsManualEntry {
                    Button("Enter Address Manually…") { showsManualEntry = true }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: SettingsView.width - 20)
        .onAppear { pairing.start() }
        .onDisappear { pairing.stop() }
        // Back from System Settings, where the user may just have allowed local network access.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pairing.searchAgainIfAccessWasDenied()
        }
    }

    private func added(_ id: String) {
        onAdded(id)
        dismiss()
    }
}

// MARK: - Shared pieces

/// "Searching…" or what was found.
private struct SearchStatus: View {
    let pairing: PairingModel

    var body: some View {
        HStack(spacing: 6) {
            if pairing.isSearching { ProgressView().controlSize(.mini) }
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var text: String {
        if pairing.isSearching { return "Searching…" }
        if pairing.discovered.isEmpty { return "No speakers found" }
        return pairing.discovered.count == 1 ? "1 speaker found" : "\(pairing.discovered.count) speakers found"
    }
}

/// Shown while the list is empty.
private struct EmptyDiscoveryRow: View {
    let pairing: PairingModel

    var body: some View {
        Text(pairing.isSearching
            ? "Looking for KEF speakers on your network…"
            : "Make sure the speaker is on (or in standby) and connected to the same network as this Mac, or enter its address manually.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 52)
    }
}

/// One speaker found on the network, with its Add button.
private struct DiscoveredSpeakerRow: View {
    let pairing: PairingModel
    let speaker: DiscoveredSpeaker
    let onAdded: (String) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hifispeaker.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(speaker.identity.name)
                Text([speaker.identity.modelName ?? speaker.identity.modelCode, speaker.host].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if pairing.isPaired(speaker) {
                Label("Added", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else if pairing.addingID == speaker.id {
                ProgressView().controlSize(.small)
                    .frame(width: 50)
            } else {
                Button("Add") {
                    Task {
                        if await pairing.add(speaker) { onAdded(speaker.id) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pairing.addingID != nil)
            }
        }
    }
}

/// Address field for a speaker Bonjour doesn't find.
private struct ManualAddressEntry: View {
    @Bindable var pairing: PairingModel
    let onAdded: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Address", text: $pairing.manualAddress, prompt: Text("IP address, e.g. 192.168.1.20"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focused)
                    .onSubmit(add)
                    .onChange(of: pairing.manualAddress) { pairing.clearProbeError() }
                if pairing.isProbing {
                    ProgressView().controlSize(.small)
                }
                Button("Add", action: add)
                    .disabled(pairing.manualAddress.trimmingCharacters(in: .whitespaces).isEmpty || pairing.isProbing)
            }
            if let error = pairing.probeError {
                PairingErrorLabel(text: error)
            } else {
                Text("You can find the address in KEF Connect, under the speaker’s settings › About, or on your router.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { focused = true }
    }

    private func add() {
        Task {
            if let speaker = await pairing.addManually() { onAdded(speaker.id) }
        }
    }
}

/// Local Network privacy access is off for KEFbar.
private struct LocalNetworkWarning: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("KEFbar isn’t allowed to access your local network.", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.callout.weight(.semibold))
            Text("Turn on KEFbar in System Settings › Privacy & Security › Local Network, then come back here.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Local Network Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PairingErrorLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.circle.fill")
            .symbolRenderingMode(.multicolor)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}
