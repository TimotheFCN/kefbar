import KEFKit
import KEFbarCore
import SwiftUI
import SystemVolumeKit

/// One speaker's settings: volume limit, quick controls, Mac volume keys.
struct SpeakerSections: View {
    let environment: AppEnvironment
    let speaker: SpeakerModel
    private var model: AppModel { environment.model }
    private var settings: SpeakerSettings { speaker.settings }

    var body: some View {
        limitSection
        quickControlsSection
        VolumeKeysSection(environment: environment, speaker: speaker)
            .id(SettingsNavigation.ScrollTarget.volumeKeys)
    }

    private var limitSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 12) {
                    Slider(
                        value: Binding(
                            get: { Double(settings.maximumVolume) },
                            set: { value in model.update(speaker.id) { $0.maximumVolume = Int(value.rounded()) } }),
                        in: 1...100
                    ) {
                        Text("Maximum volume")
                    }
                    .labelsHidden()
                    Text(settings.hasLimit ? "\(settings.maximumVolume)" : "No limit")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
                .frame(maxWidth: 290)
            } label: {
                Text("Maximum")
            }
        } header: {
            Text("Volume Limit")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Speaker level (1–100) shown as 100% in the menu bar and with the volume keys. KEFbar never goes above it, but the KEF app and the remote still can.")
                if let speakerLimit = speaker.state?.speakerVolumeLimit {
                    Text("The speaker also has its own limit of \(speakerLimit), set in KEF Connect.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var quickControlsSection: some View {
        let controls: [QuickControl] = [.power] + settings.supportedInputs.map(QuickControl.input)
        return Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 8) {
                ForEach(controls, id: \.self) { control in
                    Toggle(control.displayName, isOn: Binding(
                        get: { settings.isVisible(control) },
                        set: { visible in model.update(speaker.id) { $0.setVisible(visible, control) } }))
                    .toggleStyle(.checkbox)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Quick Controls")
        } footer: {
            Text("Shown in the menu bar panel.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// "Mac volume keys": toggle, output device, keyboard permission.
private struct VolumeKeysSection: View {
    let environment: AppEnvironment
    let speaker: SpeakerModel
    private var model: AppModel { environment.model }
    private var keySource: any VolumeKeySource { model.keySource }
    private var settings: SpeakerSettings { speaker.settings }

    var body: some View {
        Section {
            Toggle("Control this speaker with the volume keys", isOn: Binding(
                get: { settings.keyControlEnabled },
                set: { enabled in model.update(speaker.id) { $0.keyControlEnabled = enabled } }))
            if settings.keyControlEnabled {
                outputPicker
                if let note = outputNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                KeyboardAccessRow(keySource: keySource)
            }
        } header: {
            Text("Mac Volume Keys")
        } footer: {
            Text("The keys are only taken over while that output is selected in Sound settings. On any other output they work as usual.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var outputPicker: some View {
        let outputs = model.outputs
        let stored = settings.outputDevice
        let storedIsConnected = stored.flatMap { outputs.device(matching: $0) } != nil
        return Picker("When the Mac’s output is", selection: Binding<String?>(
            get: { stored.flatMap { outputs.device(matching: $0)?.uid } ?? stored?.uid },
            set: { uid in
                guard let uid else {
                    model.setOutputDevice(nil, for: speaker.id)
                    return
                }
                if let device = outputs.devices.first(where: { $0.uid == uid }) {
                    model.setOutputDevice(PreferredOutputDevice(device), for: speaker.id)
                }
            })
        ) {
            Text("Choose…").tag(String?.none)
            Divider()
            ForEach(outputs.devices) { device in
                let owner = model.speaker(using: PreferredOutputDevice(device), except: speaker.id)
                Text(owner.map { "\(device.name) (used by \(model.speaker($0.id)?.name ?? $0.identity.name))" } ?? device.name)
                    .tag(Optional(device.uid))
                    .selectionDisabled(owner != nil)
            }
            if let stored, !storedIsConnected {
                Text("\(stored.name) (not connected)").tag(Optional(stored.uid))
            }
        }
    }

    private var outputNote: String? {
        guard let stored = settings.outputDevice else {
            return "Choose the output that feeds this speaker, such as your USB-to-optical adapter."
        }
        guard let device = model.outputs.device(matching: stored) else {
            return "\(stored.name) isn’t connected. The keys will control the speaker when it is connected and selected."
        }
        if device.hasVolumeControl {
            return "\(device.name) has its own volume control, so macOS would normally handle the keys for it. While it’s the output, KEFbar takes them over for the speaker."
        }
        return nil
    }
}

/// Shows whether KEFbar may receive the volume keys, and how to allow it. Watches for the
/// grant only while it is on screen.
private struct KeyboardAccessRow: View {
    let keySource: any VolumeKeySource

    var body: some View {
        Group {
            switch keySource.availability {
            case .available:
                LabeledContent("Keyboard access") {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.multicolor)
                }
            case .unknown:
                LabeledContent("Keyboard access") {
                    ProgressView().controlSize(.small)
                }
            case .permissionRequired:
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Keyboard access") {
                        Button("Allow…") {
                            keySource.requestPermission()
                            keySource.openPermissionSettings()
                        }
                    }
                    Label {
                        Text(instructions)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { updateWatching() }
        .onChange(of: keySource.availability) { updateWatching() }
        .onDisappear { keySource.stopWatchingForPermissionGrant() }
    }

    private var instructions: String {
        let pane = keySource.permissionSettingsName.map { "Privacy & Security › \($0)" } ?? "Privacy & Security"
        return "macOS must allow KEFbar to receive the volume keys. Click Allow, then turn on KEFbar in System Settings › \(pane). KEFbar notices the change by itself."
    }

    private func updateWatching() {
        if keySource.availability == .available {
            keySource.stopWatchingForPermissionGrant()
        } else {
            keySource.startWatchingForPermissionGrant()
        }
    }
}
