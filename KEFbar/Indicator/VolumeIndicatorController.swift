import AppKit
import KEFbarCore
import SwiftUI

/// The on-screen volume indicator, modelled on the macOS 27 system one: a clear Liquid Glass
/// capsule under the status item. Never takes focus or clicks, shows on every Space and over
/// full-screen apps, and fades out 1.5 s after the last key press (a one-shot, restarted on
/// each press). The window exists only while visible.
@MainActor
final class VolumeIndicatorController: VolumeIndicatorPresenting {
    struct Anchor {
        var screen: NSScreen
        var midX: CGFloat
        /// Bottom edge of the status item, in screen coordinates.
        var top: CGFloat
    }

    static let size = CGSize(width: 300, height: 62)
    static let visibleDuration: Duration = .milliseconds(1500)

    /// Where the status item is; nil when it's hidden (then: top centre of the active screen).
    var anchorProvider: (() -> Anchor?)?

    private var window: NSPanel?
    private let state = IndicatorViewState()
    private var hideTask: Task<Void, Never>?
    /// Incremented on every show, so a fade that finishes after a new press doesn't hide it.
    private var generation = 0

    func show(_ content: IndicatorContent, speakerName: String) {
        state.content = content
        state.speakerName = speakerName
        let window = self.window ?? makeWindow()
        self.window = window
        generation += 1
        window.setFrame(frame(), display: false)
        window.alphaValue = 1
        window.orderFrontRegardless()
        announce(content, speakerName: speakerName)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.visibleDuration)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    private func fadeOut() {
        guard let window else { return }
        let fading = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            window.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { [weak self] in
                // A press during the fade brought it back: keep it.
                guard let self, self.generation == fading else { return }
                window.orderOut(nil)
                self.window = nil
            }
        }
    }

    private func frame() -> NSRect {
        let size = Self.size
        if let anchor = anchorProvider?() {
            let visible = anchor.screen.frame
            var x = anchor.midX - size.width / 2
            x = min(max(x, visible.minX + 8), visible.maxX - 8 - size.width)
            return NSRect(x: x, y: anchor.top - 4 - size.height, width: size.width, height: size.height)
        }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let top = screen.visibleFrame.maxY - 4
        return NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    private func makeWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.alphaValue = 0
        // Above full-screen apps and the menu bar, on every Space, never in Mission Control or ⌘`.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle, .transient]
        panel.sharingType = .readOnly

        let glass = NSGlassEffectView()
        glass.style = .clear
        glass.cornerRadius = Self.size.height / 2
        // Clear glass over a bright window would wash out light glyphs (and vice versa): a light
        // dimming in the glyphs' opposite tone keeps them legible on any background.
        glass.tintColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor.black.withAlphaComponent(0.28) : NSColor.white.withAlphaComponent(0.22)
        }
        let hosting = NSHostingView(rootView: VolumeIndicatorView(state: state))
        hosting.sizingOptions = []
        glass.contentView = hosting
        panel.contentView = glass
        return panel
    }

    /// VoiceOver users get the information the capsule shows.
    private func announce(_ content: IndicatorContent, speakerName: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let text: String
        switch content {
        case .level(_, let fraction, let muted, let atLimit):
            text = muted ? "Muted" : "Volume \(Int((fraction * 100).rounded())) percent" + (atLimit ? ", at your limit" : "")
        case .unavailable(let availability):
            text = VolumeIndicatorView.unavailableText(availability, speakerName: speakerName)
        }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

@MainActor
@Observable
final class IndicatorViewState {
    var content: IndicatorContent = .level(filledSegments: 0, fraction: 0, isMuted: false, isAtLimit: false)
    var speakerName = ""
}

struct VolumeIndicatorView: View {
    let state: IndicatorViewState
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            switch state.content {
            case .level(let filled, let fraction, let muted, let atLimit):
                symbol(muted ? "speaker.slash" : fraction <= 0 ? "speaker" : "speaker.wave.3", value: muted || fraction <= 0 ? nil : fraction)
                Segments(filled: filled)
                    .padding(.leading, 14)
                    .padding(.trailing, atLimit ? 8 : 4)
                if atLimit {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(scheme == .dark ? Color.white : Color.black.opacity(0.8))
                        .transition(.opacity)
                }
            case .unavailable(let availability):
                symbol(availability == .unreachable ? "wifi.exclamationmark" : "hifispeaker", value: nil)
                    .opacity(0.6)
                Text(Self.unavailableText(availability, speakerName: state.speakerName))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(scheme == .dark ? Color.white.opacity(0.75) : Color.black.opacity(0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.leading, 12)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 24)
        .frame(width: VolumeIndicatorController.size.width, height: VolumeIndicatorController.size.height)
        .accessibilityHidden(true)
    }

    @Environment(\.colorScheme) private var scheme

    private func symbol(_ name: String, value: Double?) -> some View {
        Image(systemName: name, variableValue: value)
            .font(.system(size: 25, weight: .regular))
            .foregroundStyle(scheme == .dark ? Color.white : Color.black.opacity(0.8))
            .frame(width: 38, alignment: .leading)
    }

    static func unavailableText(_ availability: SpeakerAvailability, speakerName: String) -> String {
        switch availability {
        case .standby: "\(speakerName) is in standby"
        case .unreachable: "\(speakerName) isn’t responding"
        case .connecting: "Connecting to \(speakerName)…"
        case .on: speakerName
        }
    }
}

/// The thin line of 16 flat segments.
private struct Segments: View {
    var filled: Int
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Flat, solid tones like the system indicator (not vibrant: vibrancy fades them).
        let ink: Color = scheme == .dark ? .white : .black
        HStack(spacing: 2) {
            ForEach(0..<16, id: \.self) { index in
                RoundedRectangle(cornerRadius: 0.75)
                    .fill(index < filled ? ink.opacity(scheme == .dark ? 1 : 0.8) : ink.opacity(contrast == .increased ? 0.32 : 0.16))
                    .frame(height: 4)
            }
        }
    }
}
