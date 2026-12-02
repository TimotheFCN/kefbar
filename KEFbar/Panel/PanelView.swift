import KEFKit
import KEFbarCore
import SwiftUI

/// Content of the menu bar panel: one card per paired speaker and the volume keys footer.
struct PanelView: View {
    let model: AppModel
    let router: AppRouter
    static let width: CGFloat = 320

    var body: some View {
        VStack(spacing: 10) {
            if model.speakers.isEmpty {
                EmptyPanelView(router: router)
            } else {
                ForEach(model.speakers) { speaker in
                    SpeakerCard(speaker: speaker, showsModelInSubtitle: true, router: router)
                    if speaker.id != model.speakers.last?.id {
                        Divider().padding(.horizontal, 4)
                    }
                }
            }
            PanelFooter(model: model, router: router)
        }
        .padding(12)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// No speaker yet: a clear call to action.
private struct EmptyPanelView: View {
    let router: AppRouter

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "hifispeaker.2.fill")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            VStack(spacing: 3) {
                Text("No Speaker Added")
                    .font(.headline)
                Text("Add your KEF speaker to control its volume, input and power from the menu bar.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Add Speaker…") { router.openSettings(.addSpeaker) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(.bottom, 6)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }
}

/// A rounded tile inside the panel, like a Control Center module.
struct PanelTile<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.quaternary, in: .rect(cornerRadius: 14))
    }
}

/// The volume keys status line and the Settings button.
private struct PanelFooter: View {
    let model: AppModel
    let router: AppRouter

    var body: some View {
        HStack(spacing: 8) {
            status
            Spacer(minLength: 4)
            Button {
                router.openSettings(.speaker(id: nil))
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .background(.fill.tertiary, in: .circle)
            .help("KEFbar Settings")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var status: some View {
        switch model.keyStatus {
        case .active(let name):
            activeLine(name: name, availability: model.speaker(model.keyTarget)?.availability ?? .connecting)
        case .otherOutput(let output):
            line(dot: .secondary, text: output.map { "Mac output: \($0)" } ?? "Volume keys: speaker output not selected")
                .help("The volume keys control the speaker while its Mac output is selected in Sound settings.")
        case .notSetUp:
            line(dot: .secondary, text: "Volume keys aren’t set up")
        case .needsOutputDevice:
            hint(symbol: "slider.horizontal.3", color: .secondary, text: "Choose a Mac output for the volume keys…") {
                router.openSettings(.volumeKeys(id: model.speakers.first { $0.settings.keyControlEnabled }?.id))
            }
        case .permissionRequired:
            hint(symbol: "exclamationmark.triangle.fill", color: .orange, text: "Allow keyboard access to use the volume keys…") {
                router.openSettings(.volumeKeys(id: model.keyTarget ?? model.speakers.first { $0.settings.keyControlEnabled }?.id))
            }
        }
    }

    /// Green only while the keys really reach the speaker.
    @ViewBuilder private func activeLine(name: String, availability: SpeakerAvailability) -> some View {
        let speaker = model.speakers.count == 1 ? "this speaker" : name
        switch availability {
        case .on:
            line(dot: .green, text: "Volume keys control \(speaker)")
        case .connecting:
            line(dot: .secondary, text: "Volume keys: connecting to \(speaker)…")
        case .standby:
            line(dot: .secondary, text: model.speakers.count == 1 ? "Volume keys: speaker in standby" : "Volume keys: \(name) in standby")
                .help("The volume keys work once the speaker is on.")
        case .unreachable:
            line(dot: .orange, text: "Volume keys: \(model.speakers.count == 1 ? "speaker" : name) not responding")
                .help("The volume keys can’t reach the speaker. Check that it’s plugged in and on the same network as this Mac.")
        }
    }

    private func line(dot: some ShapeStyle, text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 7, height: 7)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func hint(symbol: String, color: Color, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(text)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
