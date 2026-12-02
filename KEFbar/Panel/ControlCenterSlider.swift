import AppKit
import SwiftUI

/// The wide Control Center volume slider: a capsule track filled from the left, the symbol
/// inside the track, no thumb. Drag or click anywhere, scroll, or use the arrow keys when
/// focused. VoiceOver sees a standard slider.
struct ControlCenterSlider: View {
    /// 0...100 on the user's scale.
    var percent: Double
    var symbolName: String
    var symbolValue: Double?
    /// Shows a lock at the end of the track (the user's limit).
    var showsLimit: Bool
    var accessibilityLabel: String
    var onChange: (Double) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool
    static let height: CGFloat = 26

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fillWidth = Self.height + (width - Self.height) * percent / 100
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.fill.secondary)
                Capsule()
                    .fill(isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.5)))
                    .frame(width: fillWidth)
                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                Image(systemName: symbolName, variableValue: symbolValue)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(white: 0.35))
                    .frame(width: Self.height, height: Self.height)
                    .contentTransition(.symbolEffect(.replace))
                if showsLimit {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(fillWidth > width - Self.height * 0.8 ? AnyShapeStyle(Color(white: 0.4)) : AnyShapeStyle(.secondary))
                        .frame(width: Self.height, height: Self.height)
                        .offset(x: width - Self.height)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let usable = max(width - Self.height, 1)
                        let position = (value.location.x - Self.height / 2) / usable
                        onChange(min(max(position, 0), 1) * 100)
                    }
            )
            .background(ScrollWheelReader { delta in step(by: delta) })
        }
        .frame(height: Self.height)
        .overlay {
            if isFocused {
                Capsule().strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 2.5).padding(-2.5)
            }
        }
        // Focusable like a control: only with keyboard navigation on, so the panel doesn't
        // open with a focus ring.
        .focusable(interactions: .activate)
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow]) { press in
            let up = press.key == .rightArrow || press.key == .upArrow
            step(by: up ? 1 : -1)
            return .handled
        }
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { percent }, set: { onChange($0) }),
                in: 0...100, step: 1
            ) {
                Text(accessibilityLabel)
            }
            .accessibilityValue(Text("\(Int(percent.rounded())) percent" + (showsLimit ? ", of your limit" : "")))
        }
    }

    /// One keyboard/scroll step: 1/16 of the scale, like the volume keys.
    private func step(by steps: Double) {
        let next = (percent / 6.25).rounded() * 6.25 + steps * 6.25
        onChange(min(max(next, 0), 100))
    }
}

/// Receives scroll-wheel events over its area without taking clicks: it is hit only while the
/// current event is a scroll.
private struct ScrollWheelReader: NSViewRepresentable {
    var onScroll: (Double) -> Void

    func makeNSView(context: Context) -> ScrollView {
        let view = ScrollView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: ScrollView, context: Context) {
        view.onScroll = onScroll
    }

    final class ScrollView: NSView {
        var onScroll: ((Double) -> Void)?
        private var accumulated: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
        }

        override func scrollWheel(with event: NSEvent) {
            // Horizontal or vertical, natural direction as the user configured it.
            let raw = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : -event.scrollingDeltaX
            let delta = event.isDirectionInvertedFromDevice ? -raw : raw
            accumulated += event.hasPreciseScrollingDeltas ? delta / 12 : delta
            if event.phase == .began || event.phase == .ended { accumulated = 0 }
            let steps = accumulated.rounded(.towardZero)
            guard steps != 0 else { return }
            accumulated -= steps
            onScroll?(Double(steps))
        }
    }
}
