import KEFKit
import KEFbarCore
import SwiftUI

/// One speaker in the panel: header with power, volume tile, input tile.
struct SpeakerCard: View {
    let speaker: SpeakerModel
    var showsModelInSubtitle: Bool
    let router: AppRouter

    var body: some View {
        VStack(spacing: 8) {
            header
            switch speaker.availability {
            case .on, .standby:
                VolumeTile(speaker: speaker)
                if !speaker.settings.visibleInputs.isEmpty {
                    InputTile(speaker: speaker)
                }
            case .connecting:
                PanelTile {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Connecting to \(speaker.name)…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
            case .unreachable:
                UnreachableTile(speaker: speaker)
            }
            if let error = speaker.lastError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var isOn: Bool { speaker.availability == .on }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "hifispeaker.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.gray), in: .rect(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(speaker.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(speaker.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if speaker.settings.showsPower, speaker.availability == .on || speaker.availability == .standby {
                PowerButton(speaker: speaker)
            }
        }
        .padding(.horizontal, 2)
    }
}

private struct PowerButton: View {
    let speaker: SpeakerModel

    var body: some View {
        let isOn = speaker.availability == .on
        let isBusy = if case .power = speaker.pendingAction { true } else { false }
        Button {
            speaker.togglePower()
        } label: {
            ZStack {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "power")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(CircleToggleButtonStyle(isOn: isOn))
        .disabled(speaker.pendingAction != nil)
        .help(isOn ? "Put \(speaker.name) in standby" : "Turn \(speaker.name) on")
        .accessibilityLabel(isOn ? "Standby" : "Turn On")
    }
}

/// Round Control Center toggle: accent-filled when on, translucent when off.
struct CircleToggleButtonStyle: ButtonStyle {
    var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.secondary), in: .circle)
            .opacity(isEnabled ? 1 : 0.6)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .contentShape(.circle)
    }
}

private struct VolumeTile: View {
    let speaker: SpeakerModel

    var body: some View {
        let isOn = speaker.availability == .on
        let settings = speaker.settings
        PanelTile {
            HStack(spacing: 6) {
                Text("Volume")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(speaker.isMuted ? "Muted" : "\(Int(speaker.percent.rounded()))%")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: speaker.percent))
                if settings.hasLimit {
                    LimitChip(maximum: settings.maximumVolume)
                }
            }
            // Dragging while muted unmutes, like the volume keys.
            ControlCenterSlider(
                percent: speaker.isMuted ? 0 : speaker.percent,
                symbolName: speaker.isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill",
                symbolValue: speaker.isMuted ? nil : speaker.percent / 100,
                showsLimit: settings.hasLimit,
                accessibilityLabel: "Volume of \(speaker.name)"
            ) { percent in
                if speaker.isMuted { speaker.setMuted(false) }
                speaker.setPercent(percent)
            }
        }
        .disabled(!isOn)
        .opacity(isOn ? 1 : 0.55)
    }
}

/// "Limit 60" with a lock: says that 100 % is a ceiling the user chose.
struct LimitChip: View {
    var maximum: Int

    var body: some View {
        Label("Limit \(maximum)", systemImage: "lock.fill")
            .font(.caption2.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .imageScale(.small)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.orange.opacity(0.16), in: .capsule)
            .help("100% is the limit you set in KEFbar Settings: speaker level \(maximum) of 100.")
            .accessibilityLabel("Your limit: speaker level \(maximum) of 100")
    }
}

private struct InputTile: View {
    let speaker: SpeakerModel

    var body: some View {
        let inputs = speaker.settings.visibleInputs
        let isStandby = speaker.availability == .standby
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: min(max(inputs.count, 1), 4))
        PanelTile {
            Text(isStandby ? "Wake on Input" : "Input")
                .font(.subheadline.weight(.semibold))
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(inputs, id: \.self) { source in
                    InputButton(
                        source: source,
                        isSelected: !isStandby && speaker.state?.source == source,
                        isBusy: speaker.pendingAction == .source(source)
                            || (speaker.pendingAction == .power(on: true) && source == speaker.defaultSource)
                    ) {
                        speaker.select(source)
                    }
                    .disabled(speaker.pendingAction != nil)
                }
            }
        }
    }
}

private struct InputButton: View {
    var source: SpeakerSource
    var isSelected: Bool
    var isBusy: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: source.symbolName)
                            .font(.system(size: 14, weight: .medium))
                    }
                }
                .frame(width: 36, height: 36)
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.secondary), in: .circle)
                Text(source.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct UnreachableTile: View {
    let speaker: SpeakerModel

    var body: some View {
        PanelTile {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(speaker.name) isn’t responding")
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Try Again") { speaker.retry() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
    }

    private var detail: String {
        let address = speaker.host.map { " (last seen at \($0))" } ?? ""
        return "Check that it’s plugged in and on the same network as this Mac\(address). KEFbar keeps trying."
    }
}
