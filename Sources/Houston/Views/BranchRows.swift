import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

extension BranchPull.Status {
    /// Text-grade tokens: the glyph is small and sits on the chrome.
    var color: Color {
        switch self {
        case .merged: Theme.brand
        case .closed, .checksFailing, .changesRequested: Theme.destructive
        case .draft: Theme.mutedForeground
        case .checksPending: Theme.textWarning
        case .open, .approved: Theme.textPositive
        }
    }
}

/// A row's leading glyph: its pull request's status, or the plain branch
/// mark when the branch has none.
struct PullStatusIcon: View {
    let pulls: [BranchPull]
    /// Merged into the default branch without a pull request to say so.
    var merged = false

    var body: some View {
        if let pull = BranchPull.lead(pulls) {
            LucideIcon(pull.status.icon, size: 14)
                .foregroundStyle(pull.status.color)
        } else if merged {
            LucideIcon("git-merge", size: 14)
                .foregroundStyle(Theme.brand)
        } else {
            LucideIcon("git-branch", size: 14)
                .foregroundStyle(Theme.mutedForeground)
        }
    }
}

/// A local branch nested under its project in the sidebar. Hovering (or
/// clicking) a branch that has pull requests opens their link cards.
struct BranchSidebarRow: View {
    let name: String
    /// The branch the project's checkout has out.
    let current: Bool
    let pulls: [BranchPull]
    let hovered: Bool
    /// The repo's default branch (main): it wears its own mark.
    var isDefault = false
    /// Its work is in the default branch.
    var merged = false
    /// Old and merged (listed under the fold): drawn quieter than live
    /// branches.
    var muted = false
    /// Its history is the page on screen.
    var selected = false
    /// Open the branch's history.
    var onOpen: () -> Void = {}

    @State private var anchor = PullHoverAnchor()

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isDefault {
                    // Home base: where every other branch starts and ends.
                    LucideIcon("house", size: 14)
                        .foregroundStyle(Theme.mutedForeground)
                } else {
                    PullStatusIcon(pulls: pulls, merged: merged)
                }
            }
            // Glyph-wide, so it starts exactly 8pt in from the project
            // name above it (the leading padding below).
            .frame(width: 14, height: 18)
            // A nested nav row: one step quieter than the 14pt project
            // row it hangs under.
            Text(name)
                .font(.system(size: 13))
                .foregroundStyle(current ? Theme.foreground : Theme.mutedForeground)
                .lineLimit(1)
                .truncationMode(.middle)
            if current { CheckedOutDot() }
            Spacer(minLength: 0)
            if let pull = BranchPull.lead(pulls) {
                Text("#\(pull.number)")
                    .font(Theme.Fonts.meta)
                    .monospacedDigit()
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .opacity(muted ? 0.6 : 1)
        .padding(.leading, 8)
        .modifier(RowChrome(hovered: hovered, selected: selected))
        .modifier(PullHover(hovered: hovered, pulls: pulls, shared: anchor))
        .onTapGesture(perform: onOpen)
    }
}

/// "3 merged": the fold that holds a project's old merged branches.
struct MergedBranchesRow: View {
    let count: Int
    let expanded: Bool
    let hovered: Bool

    var body: some View {
        // A quiet caption, not a row: small chevron in the icon column,
        // "Merged" and its count in the muted meta size.
        HStack(spacing: 8) {
            LucideIcon(expanded ? "chevron-down" : "chevron-right", size: 12)
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 14, height: 18)
            Text("Merged")
                .font(Theme.Fonts.secondaryMedium)
                .foregroundStyle(Theme.mutedForeground)
            CountBubble(count: count, fill: Theme.controlChip, ink: Theme.mutedForeground)
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .modifier(RowChrome(hovered: hovered, selected: false))
        .contentShape(Rectangle())
    }
}

// MARK: - Hover → link cards

/// The row's NSView, for placing the cards beside it.
final class PullHoverAnchor {
    weak var view: NSView?
}

struct PullHoverAnchorView: NSViewRepresentable {
    let anchor: PullHoverAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// Opens the pull-request cards while the row is hovered. Closing is the
/// panel's own job (it watches the pointer), so the pointer can travel
/// from the row into the cards.
struct PullHover: ViewModifier {
    let hovered: Bool
    let pulls: [BranchPull]
    /// The row's own anchor when it needs one too (click-to-open).
    var shared: PullHoverAnchor? = nil
    @State private var own = PullHoverAnchor()

    func body(content: Content) -> some View {
        let anchor = shared ?? own
        content
            .background(PullHoverAnchorView(anchor: anchor).allowsHitTesting(false))
            .onChange(of: hovered, initial: true) { _, now in
                guard let view = anchor.view else { return }
                if now {
                    PullHoverPanel.shared.hover(anchor: view, pulls: pulls)
                } else {
                    PullHoverPanel.shared.left(anchor: view)
                }
            }
    }
}

private final class PullHoverHostingView: NSHostingView<PullCardList> {
    // The panel never becomes key; a card must still take the first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The floating card list: a borderless, non-activating child window
/// beside the hovered row (the slash-menu pattern). Not a SwiftUI
/// popover — that takes key, which stops the sidebar's hover tracking
/// and leaves the popover stuck open. The panel stays up while the
/// pointer is over the row, the cards, or the gap between them, decided
/// by polling the pointer (hover tracking in a non-key window isn't
/// dependable).
@MainActor
final class PullHoverPanel {
    static let shared = PullHoverPanel()

    private var panel: NSPanel?
    private weak var anchor: NSView?
    private var shown: [BranchPull] = []
    private var pending: DispatchWorkItem?
    private var watchdog: Timer?
    private var outsideSince: Date?

    static let openDelay: TimeInterval = 0.35
    static let closeDelay: TimeInterval = 0.25

    func hover(anchor view: NSView, pulls: [BranchPull], immediately: Bool = false) {
        guard !pulls.isEmpty else { return }
        if panel?.isVisible == true, anchor === view, shown == pulls { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, let rect = Self.screenRect(of: view),
                  rect.contains(NSEvent.mouseLocation) else { return }
            self.show(pulls, beside: view, rect: rect)
        }
        pending = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + (immediately ? 0 : Self.openDelay), execute: work
        )
    }

    /// The pointer left a row before its cards opened.
    func left(anchor view: NSView) {
        if panel?.isVisible != true || anchor !== view { pending?.cancel() }
    }

    func hide() {
        pending?.cancel()
        watchdog?.invalidate()
        watchdog = nil
        outsideSince = nil
        anchor = nil
        shown = []
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func show(_ pulls: [BranchPull], beside view: NSView, rect: NSRect) {
        guard let window = view.window else { return }
        let panel = self.panel ?? {
            let p = NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: true
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isReleasedWhenClosed = false
            self.panel = p
            return p
        }()
        panel.appearance = window.effectiveAppearance
        let host = PullHoverHostingView(rootView: PullCardList(pulls: pulls) { [weak self] pull in
            Actions.openExternal(pull.url)
            self?.hide()
        })
        panel.contentView = host
        let size = host.fittingSize
        // Beside the row, tops aligned (less the list's own padding).
        var origin = NSPoint(x: rect.maxX + 6, y: rect.maxY - size.height + PullCardList.padding)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(origin.x, visible.maxX - size.width - 4)
            origin.y = min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        anchor = view
        shown = pulls
        outsideSince = nil
        if watchdog == nil {
            watchdog = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkPointer() }
            }
        }
    }

    private func checkPointer() {
        guard let panel, panel.isVisible, let anchor,
              let row = Self.screenRect(of: anchor), NSApp.isActive else {
            hide()
            return
        }
        let point = NSEvent.mouseLocation
        let cards = panel.frame.insetBy(dx: -4, dy: -4)
        // The strip between row and cards, so crossing it doesn't close.
        let bridge = NSRect(
            x: row.maxX - 1, y: min(row.minY, cards.minY),
            width: max(cards.minX - row.maxX + 2, 0),
            height: max(row.maxY, cards.maxY) - min(row.minY, cards.minY)
        )
        if row.contains(point) || cards.contains(point) || bridge.contains(point) {
            outsideSince = nil
            return
        }
        let since = outsideSince ?? Date()
        outsideSince = since
        if Date().timeIntervalSince(since) >= Self.closeDelay { hide() }
    }

    private static func screenRect(of view: NSView) -> NSRect? {
        guard let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

/// One clickable card per pull request: number, title, status. A click
/// opens the PR in the browser.
struct PullCardList: View {
    let pulls: [BranchPull]
    let onOpen: (BranchPull) -> Void

    /// A floating list: 4pt padding around rows at the concentric radius.
    static let padding: CGFloat = 4
    static let width: CGFloat = 300

    var body: some View {
        VStack(spacing: 2) {
            ForEach(pulls.prefix(6)) { pull in
                PullCard(pull: pull) { onOpen(pull) }
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        // The floating surface without its SwiftUI shadow: the panel is
        // sized to this view, so a drawn shadow would be cut off at its
        // edges. The window's own shadow is the elevation.
        .background(SurfaceShape(fill: Theme.popover, radius: Theme.Radius.lg))
    }
}

private struct PullCard: View {
    let pull: BranchPull
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            // A row in a floating list: padding 6 / 8, gap 8, the
            // concentric 6pt radius, `accent` under the pointer.
            HStack(alignment: .top, spacing: 8) {
                LucideIcon(pull.status.icon, size: 16)
                    .foregroundStyle(pull.status.color)
                    .frame(width: 16, height: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pull.title)
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text("#\(pull.number)")
                            .foregroundStyle(Theme.mutedForeground)
                        Text("·")
                            .foregroundStyle(Theme.mutedForeground)
                        Text(pull.status.label)
                            .foregroundStyle(pull.status.color)
                    }
                    .font(Theme.Fonts.secondary)
                }
                Spacer(minLength: 0)
                LucideIcon("external-link", size: 14)
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(height: 20)
                    .opacity(hovered ? 1 : 0.5)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.item, style: .continuous)
                    .fill(hovered ? Theme.accent : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Open #\(pull.number) on GitHub")
    }
}

/// Marks the branch the project folder has checked out, wherever
/// branches are listed.
struct CheckedOutDot: View {
    var body: some View {
        // The small status dot (6pt): it sits inline beside a name.
        Circle()
            .fill(Theme.success)
            .frame(width: 6, height: 6)
            .help("Checked out")
    }
}
