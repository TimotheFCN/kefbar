import KEFKit
import KEFbarCore
import SwiftUI
import SystemVolumeKit

/// The whole Settings window: one column of grouped sections at a fixed width. The speaker is
/// the page; with two or more speakers a switcher at the top picks which one. With none, the
/// page is the pairing UI. The app-wide switches come last.
struct SettingsView: View {
    static let width: CGFloat = 470

    let environment: AppEnvironment
    @Bindable var navigation: SettingsNavigation
    let loginItem: LoginItemModel
    @State private var topHeight: CGFloat = 0
    @State private var formHeight: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    private var model: AppModel { environment.model }

    var body: some View {
        VStack(spacing: 0) {
            top
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { topHeight = $0 }
            form
        }
        .frame(width: Self.width, height: windowHeight)
        // Light: a soft gray so the grouped boxes stand out, as in System Settings. Dark: the
        // plain window color (the secondary background is warm-tinted there).
        .background(colorScheme == .dark ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.background.secondary))
        .sheet(isPresented: $navigation.isPairingPresented) {
            PairingSheet(
                makePairing: makePairing,
                onAdded: { id in navigation.selectedSpeakerID = id })
        }
        .onAppear(perform: ensureSelection)
        .onChange(of: model.speakers.map(\.id)) { ensureSelection() }
    }

    /// The content's height, up to what the screen can show (then the form scrolls).
    private var windowHeight: CGFloat {
        let content = topHeight + formHeight
        guard content > 0 else { return 520 }
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return min(content, screen - 60)
    }

    private var selectedSpeaker: SpeakerModel? {
        model.speaker(navigation.selectedSpeakerID) ?? model.speakers.first
    }

    private func ensureSelection() {
        if navigation.selectedSpeakerID == nil || model.speaker(navigation.selectedSpeakerID) == nil {
            navigation.selectedSpeakerID = model.speakers.first?.id
        }
    }

    private func makePairing() -> PairingModel {
        PairingModel(app: model, finder: environment.finder, localNetwork: environment.localNetwork)
    }

    @ViewBuilder private var top: some View {
        if let speaker = selectedSpeaker {
            VStack(spacing: 14) {
                if model.speakers.count > 1 {
                    SpeakerSwitcher(speakers: model.speakers, selection: $navigation.selectedSpeakerID)
                }
                SpeakerHeader(speaker: speaker, onRemove: { model.removeSpeaker(speaker.id) })
            }
        } else {
            PairingHero()
        }
    }

    private var form: some View {
        ScrollViewReader { proxy in
            Form {
                if let speaker = selectedSpeaker {
                    SpeakerSections(environment: environment, speaker: speaker)
                        .id(speaker.id)
                } else {
                    InlinePairingSections(makePairing: makePairing)
                }
                AppSection(model: model, loginItem: loginItem, showsAddSpeaker: selectedSpeaker != nil) {
                    navigation.isPairingPresented = true
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: CGFloat.self, of: { geometry in
                geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
            }) { _, height in
                formHeight = height
            }
            .onAppear { scroll(proxy) }
            .onChange(of: navigation.scrollTarget) { scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let target = navigation.scrollTarget else { return }
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(target, anchor: .top) }
            navigation.scrollTarget = nil
        }
    }
}

// MARK: - Top of the page

/// Picks the speaker shown, only when there are several: segments for up to three, a pop-up beyond.
private struct SpeakerSwitcher: View {
    let speakers: [SpeakerModel]
    @Binding var selection: String?

    var body: some View {
        let picker = Picker("Speaker", selection: $selection) {
            ForEach(speakers) { speaker in
                Text(speaker.name).tag(Optional(speaker.id))
            }
        }
        .labelsHidden()
        .fixedSize()
        if speakers.count > 3 {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
    }
}

/// The speaker's identity: badge, real name, model and connection, and the "···" menu.
private struct SpeakerHeader: View {
    let speaker: SpeakerModel
    let onRemove: () -> Void
    @State private var confirmsRemoval = false

    var body: some View {
        HStack(spacing: 12) {
            SpeakerBadge(size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(speaker.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .help("The name set in the KEF Connect app.")
                HStack(spacing: 5) {
                    if let model = speaker.modelName {
                        Text(model).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                    }
                    ConnectionStatus(speaker: speaker)
                }
                .font(.subheadline)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            menu
        }
        .confirmationDialog(
            "Remove \(speaker.name) from KEFbar?", isPresented: $confirmsRemoval
        ) {
            Button("Remove Speaker", role: .destructive, action: onRemove)
        } message: {
            Text("KEFbar stops controlling it and forgets its settings. The speaker itself isn’t changed, and you can add it again later.")
        }
    }

    private var menu: some View {
        Menu {
            if let host = speaker.host {
                Text("Address: \(host)")
            }
            if let firmware = speaker.settings.identity.firmwareVersion {
                Text("Firmware \(Self.displayFirmware(firmware))")
            }
            Divider()
            Button("Remove Speaker…") { confirmsRemoval = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(.fill.tertiary, in: .circle)
                .contentShape(.circle)
                .accessibilityLabel("More")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Speaker details")
    }

    /// "4.1.192.0x869cad1" → "4.1.192": the version without the build hash.
    static func displayFirmware(_ raw: String) -> String {
        let parts = raw.split(separator: ".").prefix { $0.allSatisfy(\.isNumber) }
        return parts.isEmpty ? raw : parts.joined(separator: ".")
    }
}

/// "● Connected", "Connecting…", "● Not reachable · Try Again".
private struct ConnectionStatus: View {
    let speaker: SpeakerModel

    var body: some View {
        switch speaker.snapshot.status {
        case .live:
            dot(.green, speaker.availability == .standby ? "Connected · Standby" : "Connected")
        case .connecting:
            Text("Connecting…").foregroundStyle(.secondary)
        case .idle:
            Text("Not connected").foregroundStyle(.secondary)
        case .unreachable:
            HStack(spacing: 5) {
                dot(.orange, "Not reachable")
                    .help(UserFacingError.message(for: KEFError.timedOut))
                Button("Try Again") { speaker.retry() }
                    .buttonStyle(.link)
            }
        }
    }

    private func dot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(color == .green ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        }
    }
}

/// The speaker symbol in a rounded badge, like an app icon.
struct SpeakerBadge: View {
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(.primary)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "hifispeaker.fill")
                    .font(.system(size: size * 0.48, weight: .regular))
                    .foregroundStyle(.background)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - App-wide section and footer

/// "KEFbar": open at login, hide the icon when away, then add a speaker and the version.
private struct AppSection: View {
    let model: AppModel
    let loginItem: LoginItemModel
    let showsAddSpeaker: Bool
    let addSpeaker: () -> Void

    var body: some View {
        Section {
            Toggle("Open at login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.setOn($0) }))
            if loginItem.state == .requiresApproval {
                VStack(alignment: .leading, spacing: 6) {
                    Label("KEFbar needs your approval to open at login.", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                    Text("Turn KEFbar on in System Settings › General › Login Items & Extensions.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Login Items Settings…") { loginItem.openSystemSettings() }
                }
            }
            if let error = loginItem.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(isOn: Binding(
                get: { model.settings.hidesMenuBarIconWhenUnreachable },
                set: { model.setHidesMenuBarIconWhenUnreachable($0) })
            ) {
                Text("Hide menu bar icon when no speaker is reachable")
                Text("While it’s hidden, open KEFbar again to come here. It always shows while a speaker’s Mac output is connected.")
            }
        } header: {
            Text("KEFbar")
        } footer: {
            HStack {
                if showsAddSpeaker {
                    Button("Add Another Speaker…", action: addSpeaker)
                        .buttonStyle(.link)
                }
                Spacer()
                Text("Version \(Self.version)")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .font(.callout)
            .padding(.top, 4)
        }
        .onAppear { loginItem.refresh() }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
