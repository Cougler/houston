import HoustonChatEngine
import AppKit
import SwiftUI

/// A turn that failed because the CLI is signed out. For Claude, when the
/// composer's own signed-out row is already up, that row owns sign-in and
/// this shows only Retry / Dismiss: two stacked warnings with two "Sign
/// in again" buttons read as a broken chat. Other harnesses keep the full
/// notice, their only way back in.
public struct LoginFailureNotice: View {
    @ObservedObject public var session: ChatAgentSession
    public let error: String
    @ObservedObject private var claudeAuth = ClaudeAuthStore.shared

    private var composerOwnsSignIn: Bool {
        session.harness == .claude && claudeAuth.loggedIn == false
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if !composerOwnsSignIn {
                // A signed-out CLI, not a failed turn: offer the login
                // flow instead of a dead end. The button opens the
                // project's terminal and starts the provider's own
                // sign-in (claude /login or codex login).
                InlineNotice(
                    kind: .error,
                    title: "\(session.harness.rawValue) isn't signed in",
                    message: error
                )
            }
            // Sign in is the notice's one main action; without it (the
            // composer's row owns sign-in) nothing here is primary.
            HStack(spacing: Theme.Space.xs) {
                if !composerOwnsSignIn {
                    HoustonButton(title: "Sign in again", variant: .primary, size: .sm) {
                        if session.harness == .claude {
                            ClaudeAuthStore.shared.signIn(project: session.projectPath)
                        } else {
                            ChatEngine.signIn(session.harness, session.projectPath)
                        }
                    }
                    .help("Opens the project's terminal and runs the "
                        + "provider's sign-in; retry once you're in")
                }
                HoustonButton(title: "Retry", variant: .outline, size: .sm) { session.retryLast() }
                    .help("Send the last message again")
                HoustonButton(title: "Dismiss", variant: .ghost, size: .sm) { session.dismissError() }
            }
        }
    }

    public init(session: ChatAgentSession, error: String) {
        self._session = ObservedObject(wrappedValue: session)
        self.error = error
    }
}
public struct QueuedMessageRow: View {
    public let text: String
    /// The newest held message answers the composer's ⌘↩ / Esc, so only
    /// its actions wear the key hints.
    public var showsShortcuts = false
    /// Interrupt the running turn and send this held message now.
    public let onSendNow: () -> Void
    public let onCancel: () -> Void

    public var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            // An item row on the `muted` fill: padding 8 / 12, radius md.
            HStack(alignment: .top, spacing: 8) {
                LucideIcon("clock", size: 16)
                    .foregroundStyle(Theme.subtleForeground)
                Text(text)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.foreground)
                    // No clamp — a clipped queued message read as the
                    // input being truncated (it never was on the wire).
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(Theme.muted)
            )
            .opacity(0.65)
            .help("Queued. Sends when the current turn finishes.")
            HStack(spacing: 4) {
                QueuedAction(
                    title: "Send Now", keys: showsShortcuts ? "⌘↩" : nil,
                    help: "Stop the current turn and send this now",
                    action: onSendNow
                )
                QueuedAction(
                    title: "Cancel", keys: showsShortcuts ? "Esc" : nil,
                    help: "Remove this message",
                    action: onCancel
                )
            }
        }
        .padding(.leading, 40)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    public init(text: String, showsShortcuts: Bool = false, onSendNow: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.text = text
        self.showsShortcuts = showsShortcuts
        self.onSendNow = onSendNow
        self.onCancel = onCancel
    }
}
/// One of a held message's actions: a quiet text button with its key.
public struct QueuedAction: View {
    public let title: String
    public let keys: String?
    public let help: String
    public let action: () -> Void
    @State private var hovered = false

    public var body: some View {
        // An xs ghost button (24pt, radius sm, 12pt medium); the key
        // hint rides in the label as shortcut text.
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Theme.Fonts.secondaryMedium)
                    .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
                if let keys {
                    Text(keys)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
        }
        .buttonStyle(HoustonButtonStyle(variant: .ghost, size: .xs, hovered: hovered))
        .onHover { hovered = $0 }
        .help(help)
    }

    public init(title: String, keys: String?, help: String, action: @escaping () -> Void) {
        self.title = title
        self.keys = keys
        self.help = help
        self.action = action
    }
}
/// A capsule attachment in a chat: icon + short title. Click (or the
/// context menu) opens the capsule view in the right sheet, which shows
/// the sealed chat's full transcript.
public struct CapsuleChip: View {
    public let title: String
    public let file: String
    /// On the user bubble — chip chrome adapts to the bubble color.
    public var accent = false
    /// Staged in the composer: shows the remove ✕.
    public var onRemove: (() -> Void)? = nil

    @State private var hovered = false

    public var body: some View {
        // The chip recipe: 24pt pill, 12pt medium, the raised fill with a
        // 1pt border (one wash past the bubble when it rides on it); the
        // hover wash layers on top.
        HStack(spacing: 4) {
            LucideIcon("pill", size: 14)
            Text(title)
                .font(Theme.Fonts.secondaryMedium)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    LucideIcon("x", size: 12)
                        .foregroundStyle(Theme.mutedForeground)
                        .frame(width: 16, height: Theme.Control.xs)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .foregroundStyle(Theme.foreground)
        .padding(.leading, 10)
        .padding(.trailing, onRemove == nil ? 10 : 6)
        .frame(height: Theme.Control.xs)
        .background(
            Capsule()
                .fill(accent ? Theme.onUserBubbleFill : Theme.raisedBg)
                .overlay(Capsule().fill(hovered ? Theme.hoverBg : .clear))
        )
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
        .contentShape(Capsule())
        .onHover { hovered = $0 }
        .onTapGesture { openCapsuleView() }
        .dropdownContextMenu {
            MenuEntry.item("Open Capsule View") { openCapsuleView() }
        }
        .help("Open the capsule view — the sealed chat's full transcript")
    }

    private func openCapsuleView() {
        NotificationCenter.default.post(name: .houstonOpenCapsule, object: file)
    }

    public init(title: String, file: String, accent: Bool = false, onRemove: (() -> Void)? = nil) {
        self.title = title
        self.file = file
        self.accent = accent
        self.onRemove = onRemove
    }
}
/// A quoted fragment in a chat or the composer: quote icon + a short
/// label. Just a marker — the quote itself is for the model, not the
/// reader (rendering 6KB of it froze the transcript).
public struct FragmentChip: View {
    public let title: String
    /// On the user bubble — chip chrome adapts to the bubble color.
    public var accent = false
    /// Staged in the composer: shows the remove ✕.
    public var onRemove: (() -> Void)? = nil

    public var body: some View {
        // The chip recipe, as `CapsuleChip`.
        HStack(spacing: 4) {
            LucideIcon("text-quote", size: 14)
            Text(title)
                .font(Theme.Fonts.secondaryMedium)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    LucideIcon("x", size: 12)
                        .foregroundStyle(Theme.mutedForeground)
                        .frame(width: 16, height: Theme.Control.xs)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .foregroundStyle(Theme.foreground)
        .padding(.leading, 10)
        .padding(.trailing, onRemove == nil ? 10 : 6)
        .frame(height: Theme.Control.xs)
        .background(Capsule().fill(accent ? Theme.onUserBubbleFill : Theme.raisedBg))
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
        .help("A quoted piece of an earlier chat, attached as context")
    }

    public init(title: String, accent: Bool = false, onRemove: (() -> Void)? = nil) {
        self.title = title
        self.accent = accent
        self.onRemove = onRemove
    }
}
/// A row riding above the composer. Docked, the composer card is the
/// transcript's 800 column centered in the pane, so these rows take the
/// same column and 14pt gutter instead of the pane's left edge.
public struct AboveInputRow: ViewModifier {
    public let attached: Bool

    public func body(content: Content) -> some View {
        if attached {
            content
                .padding(.horizontal, 14)
                .frame(maxWidth: 800, alignment: .leading)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
    }

    public init(attached: Bool) {
        self.attached = attached
    }
}

/// The activity indicator: the empty state's solar system at icon size —
/// sun, four planets, quick orbits. Drawn with Core Animation, NOT SwiftUI
/// animation (2026-12-19): a `repeatForever` rotation is interpolated on
/// the main thread, so the indicator drove a SwiftUI graph update of the
/// whole chat window every display frame for the length of every turn.
/// CA layers spin in the render server with no per-frame main-thread work.
public struct OrbitIndicator: View {
    public var size: CGFloat = 30

    public var body: some View {
        OrbitIndicatorLayers(size: size)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    public init(size: CGFloat = 30) {
        self.size = size
    }
}
public struct OrbitIndicatorLayers: NSViewRepresentable {
    public let size: CGFloat

    public func makeNSView(context: Context) -> OrbitIndicatorView {
        OrbitIndicatorView(size: size)
    }

    public func updateNSView(_ view: OrbitIndicatorView, context: Context) {
        view.setSize(size)
    }

    public init(size: CGFloat) {
        self.size = size
    }
}
/// The indicator's layers: rings, sun, and per planet a full-size arm
/// layer spinning about the center with its dot at the orbit radius
/// (the same offset-then-rotate as the SwiftUI drawing).
public final class OrbitIndicatorView: NSView {
    private struct Body {
        public let hex: UInt32
        public let dot: CGFloat
        public let orbit: CGFloat
        public let period: Double
        public let startAngle: Double
    }

    private static let bodies: [Body] = [
        Body(hex: 0xA8A29E, dot: 0.07, orbit: 0.34, period: 1.6, startAngle: 40),
        Body(hex: 0x3F86D9, dot: 0.09, orbit: 0.54, period: 2.7, startAngle: 190),
        Body(hex: 0xD2613A, dot: 0.08, orbit: 0.74, period: 4.1, startAngle: 305),
        Body(hex: 0xC98F4C, dot: 0.12, orbit: 0.93, period: 6.2, startAngle: 120),
    ]

    private var size: CGFloat
    private var rings: [CAShapeLayer] = []

    public init(size: CGFloat) {
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        build()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    public func setSize(_ new: CGFloat) {
        guard new != size else { return }
        size = new
        invalidateIntrinsicContentSize()
        build()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyRingColor()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Animations are dropped when a layer tree leaves a window on
        // some paths; rebuilding on re-entry keeps the planets moving.
        if window != nil { build() }
    }

    private func applyRingColor() {
        var color: CGColor = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor(Theme.orbitRing).cgColor
        }
        for ring in rings { ring.strokeColor = color }
    }

    private func build() {
        guard let root = layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        rings = []
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let center = CGPoint(x: size / 2, y: size / 2)
        let r = size / 2
        // Dot sizes hold a readable floor at the smallest sizes.
        func dot(_ fraction: CGFloat) -> CGFloat { max(2, size * fraction) }
        for body in Self.bodies {
            let radius = r * body.orbit
            let ring = CAShapeLayer()
            ring.frame = bounds
            ring.path = CGPath(
                ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                ),
                transform: nil
            )
            ring.fillColor = nil
            ring.lineWidth = 0.75
            root.addSublayer(ring)
            rings.append(ring)
        }
        applyRingColor()
        let sunSize = max(4, size * 0.17)
        let sun = CALayer()
        sun.frame = CGRect(
            x: center.x - sunSize / 2, y: center.y - sunSize / 2,
            width: sunSize, height: sunSize
        )
        sun.cornerRadius = sunSize / 2
        sun.backgroundColor = NSColor(hex: 0xF5B546).cgColor
        root.addSublayer(sun)
        for body in Self.bodies {
            let arm = CALayer()
            arm.frame = bounds
            let d = dot(body.dot)
            let planet = CALayer()
            planet.frame = CGRect(
                x: center.x + r * body.orbit - d / 2, y: center.y - d / 2,
                width: d, height: d
            )
            planet.cornerRadius = d / 2
            planet.backgroundColor = NSColor(hex: body.hex).cgColor
            arm.addSublayer(planet)
            // SwiftUI's rotationEffect turns clockwise on screen; layer
            // space here is y-up, where clockwise is a negative angle.
            let start = -body.startAngle * .pi / 180
            arm.transform = CATransform3DMakeRotation(start, 0, 0, 1)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = start
            spin.toValue = start - 2 * .pi
            spin.duration = body.period
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            spin.isRemovedOnCompletion = false
            arm.add(spin, forKey: "orbit")
            root.addSublayer(arm)
        }
    }
}
