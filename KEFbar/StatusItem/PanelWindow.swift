import AppKit
import SwiftUI

/// The Control Center–style panel under the status item: a borderless, non-activating panel
/// with a real Liquid Glass background hosting SwiftUI. It can become key (keyboard control of
/// its slider) without activating the app or stealing focus from the frontmost app.
///
/// The window is larger than the glass: the margin around it holds the shadow, which the panel
/// draws itself. The system's window shadow can't be used here, because it is derived from what
/// the window has drawn and comes out with the wrong outline around a glass view that resizes.
@MainActor
final class PanelWindow: NSPanel {
    static let cornerRadius: CGFloat = 24
    static let gapBelowMenuBar: CGFloat = 6
    static let screenMargin: CGFloat = 8
    /// Room for the shadow around the glass. The top stays within the gap under the menu bar,
    /// so the window never covers the menu bar.
    static let shadowInsets = NSEdgeInsets(top: gapBelowMenuBar, left: 40, bottom: 48, right: 40)

    /// Screen rect of the status item button the panel hangs from.
    var anchor: NSRect?
    var onCancel: (() -> Void)?
    private let hostingView: SizeReportingHostingView<AnyView>

    init<Content: View>(rootView: Content) {
        hostingView = SizeReportingHostingView(rootView: AnyView(rootView))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = Self.cornerRadius
        hostingView.sizingOptions = [.intrinsicContentSize]
        glass.contentView = hostingView
        let backdrop = GlassShadowView(glass: glass, cornerRadius: Self.cornerRadius, insets: Self.shadowInsets)
        backdrop.onClickOutsideGlass = { [weak self] in self?.onCancel?() }
        contentView = backdrop
        hostingView.onIntrinsicSizeChange = { [weak self] in self?.layoutForContent() }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    func present() {
        layoutForContent()
        alphaValue = 1
        makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        orderOut(nil)
    }

    /// Sizes the panel to its content, top edge under the item, left-aligned with it like a
    /// menu, kept inside the screen.
    private func layoutForContent() {
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let screen = anchor.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } } ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        let top = (anchor?.minY ?? visible.maxY) - Self.gapBelowMenuBar
        var x = (anchor?.minX ?? visible.midX - size.width / 2) - 10
        x = min(max(x, visible.minX + Self.screenMargin), visible.maxX - Self.screenMargin - size.width)
        let insets = Self.shadowInsets
        setFrame(
            NSRect(
                x: x - insets.left, y: top - size.height - insets.bottom,
                width: size.width + insets.left + insets.right,
                height: size.height + insets.top + insets.bottom),
            display: true)
    }
}

/// Holds a glass view inset from its edges and draws a soft shadow around it, in the margin.
private final class GlassShadowView: NSView {
    var onClickOutsideGlass: (() -> Void)?
    private let glass: NSView
    private let cornerRadius: CGFloat
    private let insets: NSEdgeInsets
    private let shadowLayer = CALayer()
    private let cutout = CAShapeLayer()

    init(glass: NSView, cornerRadius: CGFloat, insets: NSEdgeInsets) {
        self.glass = glass
        self.cornerRadius = cornerRadius
        self.insets = insets
        super.init(frame: .zero)
        wantsLayer = true
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.26
        shadowLayer.shadowRadius = 16
        shadowLayer.shadowOffset = CGSize(width: 0, height: -8)
        // The shadow stays out from under the glass, which would otherwise show it as a tint.
        cutout.fillRule = .evenOdd
        shadowLayer.mask = cutout
        layer?.addSublayer(shadowLayer)
        addSubview(glass)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var glassFrame: NSRect {
        NSRect(
            x: insets.left, y: insets.bottom,
            width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - insets.top - insets.bottom))
    }

    override func layout() {
        super.layout()
        let frame = glassFrame
        glass.frame = frame
        let outline = CGPath(roundedRect: frame, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        let around = CGMutablePath()
        around.addRect(bounds)
        around.addPath(outline)
        // No implicit animation: the shadow moves with the glass when the panel resizes.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = bounds
        shadowLayer.shadowPath = outline
        cutout.frame = bounds
        cutout.path = around
        CATransaction.commit()
    }

    /// A click that lands on the shadow is a click outside the panel.
    override func mouseDown(with event: NSEvent) {
        cancelIfOutsideGlass(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        cancelIfOutsideGlass(event)
    }

    private func cancelIfOutsideGlass(_ event: NSEvent) {
        guard !glassFrame.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClickOutsideGlass?()
    }
}

/// Reports changes of its SwiftUI content's ideal size, so the window can follow it while
/// keeping its top edge in place.
final class SizeReportingHostingView<Content: View>: NSHostingView<Content> {
    var onIntrinsicSizeChange: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.onIntrinsicSizeChange?() }
    }
}
