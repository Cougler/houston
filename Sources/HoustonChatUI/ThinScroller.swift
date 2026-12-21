import HoustonChatEngine
import AppKit
import SwiftUI

/// A minimal scroller: a thin trackless knob that brightens under the
/// pointer. Swapped onto SwiftUI's backing NSScrollView by
/// `.thinScrollbar()` — SwiftUI offers no scroller styling of its own.
public final class ThinScroller: NSScroller {
    /// A hairline that never grows under the pointer (the thread panel).
    public var slim = false
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    public override class var isCompatibleWithOverlayScrollers: Bool { true }

    public override class func scrollerWidth(
        for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style
    ) -> CGFloat { 10 }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    public override func mouseEntered(with event: NSEvent) { hovered = true }
    public override func mouseExited(with event: NSEvent) { hovered = false }

    // No track — the knob floats alone.
    public override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    public override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.height > 0 else { return }
        let width: CGFloat = slim ? 2 : (hovered ? 5 : 3)
        let capsule = NSRect(
            x: bounds.maxX - width - (slim ? 2 : 3), y: knob.minY,
            width: width, height: knob.height
        )
        NSColor.labelColor
            .withAlphaComponent(hovered ? 0.55 : 0.25)
            .setFill()
        NSBezierPath(
            roundedRect: capsule, xRadius: width / 2, yRadius: width / 2
        ).fill()
    }
}

/// No scroller at all — for scroll views whose position is shown some
/// other way (the chat transcript's jump-dot rail). Scrolling itself is
/// untouched; only the indicator goes.
public final class HiddenScroller: NSScroller {
    public override class var isCompatibleWithOverlayScrollers: Bool { true }

    public override class func scrollerWidth(
        for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style
    ) -> CGFloat { 0 }

    public override func draw(_ dirtyRect: NSRect) {}
    public override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    public override func drawKnob() {}
}

extension View {
    /// Replaces the enclosing scroll view's vertical scroller with
    /// `ThinScroller`. Attach to the ScrollView's *content* — the
    /// installer resolves the scroll view via `enclosingScrollView`.
    public func thinScrollbar() -> some View {
        background(ScrollerInstaller(hidden: false))
    }

    /// A 2pt trackless bar that shows only while scrolling: the overlay
    /// style is forced, so it fades out on its own even when the system
    /// is set to always show scroll bars.
    public func slimScrollbar() -> some View {
        background(ScrollerInstaller(hidden: false, slim: true))
    }

    /// Removes the enclosing scroll view's vertical scroller entirely.
    public func hiddenScrollbar() -> some View {
        background(ScrollerInstaller(hidden: true))
    }
}

private struct ScrollerInstaller: NSViewRepresentable {
    public let hidden: Bool
    public var slim = false

    public func makeNSView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.wantsHiddenScroller = hidden
        view.slim = slim
        return view
    }
    public func updateNSView(_ view: InstallerView, context: Context) {}

    public final class InstallerView: NSView {
        public var wantsHiddenScroller = false
        public var slim = false

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The enclosing scroll view isn't wired up until after this
            // pass settles.
            DispatchQueue.main.async { [weak self] in self?.install() }
        }

        private func install() {
            guard let scroll = enclosingScrollView else { return }
            if wantsHiddenScroller {
                guard !(scroll.verticalScroller is HiddenScroller) else { return }
                scroll.verticalScroller = HiddenScroller()
            } else {
                if slim { scroll.scrollerStyle = .overlay }
                guard !(scroll.verticalScroller is ThinScroller) else { return }
                let scroller = ThinScroller()
                scroller.slim = slim
                scroll.verticalScroller = scroller
            }
        }
    }
}
