import HoustonChatEngine
import AppKit
import SwiftUI

/// Design tokens. Retheme 2026-09-22: values follow shadcn's zinc design
/// system (surfaces/borders/muted text on the Tailwind zinc scale, light =
/// white-on-zinc, dark = zinc-950), with Houston's brand violet surviving as
/// the accent (`buttonActive*`, `ctaFill`, `link`). Every token is a
/// dynamic color, so switching the app appearance restyles everything live.
/// The app's accent (gear ▸ Accent Color…): the chat bubble color, and
/// the fill of every primary button. Dynamic-color providers run off the
/// main actor, so the current values live behind a lock; `ChatStyleStore`
/// writes them.
public final class AccentBox: @unchecked Sendable {
    public static let shared = AccentBox()
    public static let defaultFill: UInt32 = 0x2563EB

    private let lock = NSLock()
    private var fill: UInt32?
    private var text: UInt32?

    private init() {}

    public func set(fillHex: String, textHex: String) {
        lock.lock()
        fill = fillHex.count == 6 ? UInt32(fillHex, radix: 16) : nil
        text = textHex.count == 6 ? UInt32(textHex, radix: 16) : nil
        lock.unlock()
    }

    private var values: (fill: UInt32?, text: UInt32?) {
        lock.lock()
        defer { lock.unlock() }
        return (fill, text)
    }

    public var fillColor: NSColor { NSColor(hex: values.fill ?? Self.defaultFill) }
    public var textColor: NSColor { values.text.map { NSColor(hex: $0) } ?? .white }
    /// The accent as text or a stroke on the chrome. The default blue is
    /// lifted on dark, where it reads too dim as small text.
    public func strokeColor(dark: Bool) -> NSColor {
        if let fill = values.fill { return NSColor(hex: fill) }
        return NSColor(hex: dark ? 0x60A5FA : Self.defaultFill)
    }
}

public enum Theme {

    // MARK: - Surfaces (shadcn: background / card / muted)

    /// Window / detail background — shadcn `background`.
    public static let background = Color(light: 0xFFFFFF, dark: 0x1A1A1D)
    /// The sidebar panel (and the chat composer, which matches it) —
    /// shadcn's sidebar surface: zinc-50 on light, zinc-900 on dark, so
    /// the column reads as its own surface either way.
    public static let sidebarFill = Color(light: 0xFAFAFA, dark: 0x212125)
    /// The titlebar plate over the sidebar's top-left (traffic lights,
    /// collapse, settings): one step off `sidebarFill`, darker in light
    /// and lighter in dark, so the notch reads as part of the sidebar
    /// whatever the content surface is showing.
    public static let notchFill = Color(light: 0xEEEEF0, dark: 0x2A2A2F)
    /// The sidebar's top tiles — shadcn `muted` (zinc-100 / zinc-800);
    /// active lifts a step (white / zinc-700).
    public static let tileFill = Color(light: 0xF4F4F5, dark: 0x2D2D32)
    public static let tileActive = Color(light: 0xFFFFFF, dark: 0x3A3A40)
    /// The empty state's sky AND the chat page (2026-09-21, one content
    /// surface) — the plain background, so content reads a step apart
    /// from the zinc side panels in both modes.
    public static let emptyStateBackground = Color(light: 0xFFFFFF, dark: 0x1A1A1D)
    /// Text sitting directly on the sky (empty state, onboarding chrome) —
    /// tracks the appearance along with it.
    public static let skyText = Color(light: 0x09090B, dark: 0xE8E8EA)
    public static let skyTextSecondary = Color(light: 0x71717A, dark: 0xA1A1AA)
    /// Floating cards (skills panel, rail flyouts) — shadcn `card` /
    /// `popover`: white on light, zinc-900 on dark (a card on zinc-950
    /// needs the step plus the border to separate).
    public static let panelFill = Color(light: 0xFFFFFF, dark: 0x212125)
    /// Floating menu/dropdown cards (tasks flyout, bar dropdowns, the
    /// servers/rail flyouts, hover pills) — a step lighter than
    /// panelFill in the dark theme so the card separates from the page.
    public static let menuFill = Color(light: 0xFFFFFF, dark: 0x2A2A2F)
    /// The git panel / sheet surface: zinc-50 in light, the deep
    /// background in dark.
    public static let gitPanelFill = Color(light: 0xFAFAFA, dark: 0x1A1A1D)
    /// The viewer-code row attached under the live-link field: barely off
    /// the drawer background so the row reads as recessed, not as a
    /// second field.
    /// The chat input card: a step above the page, in both modes (the
    /// page is the background; the card is one lift off it).
    public static let inputFill = Color(light: 0xF4F4F5, dark: 0x2B2B30)
    public static let inputBorder = Color(light: 0xE4E4E7, dark: 0x3A3A40)
    public static let attachedWellFill = Color(light: 0xF4F4F5, dark: 0x212125)
    /// The faded helmet on the empty state — a whisper, not a shape.
    public static let watermark = Color(light: 0xF4F4F5, dark: 0x2D2D32)

    // MARK: - Text (shadcn: foreground / muted-foreground)

    public static let text = Color(light: 0x09090B, dark: 0xE8E8EA)
    /// Server row subtitle — shadcn `muted-foreground`.
    public static let textSecondary = Color(light: 0x71717A, dark: 0xA1A1AA)
    /// Section headings — same muted-foreground; hierarchy comes from
    /// weight and kerning, not another gray.
    public static let heading = Color(light: 0x71717A, dark: 0xA1A1AA)
    /// Path line under the header title.
    public static let textPath = Color(light: 0x71717A, dark: 0xA1A1AA)

    // MARK: - Borders (shadcn `border`: zinc-200 / zinc-800)

    /// Sidebar → detail split line.
    public static let borderSidebar = Color(light: NSColor(hex: 0xE4E4E7), dark: NSColor(hex: 0x333338))
    /// Header underline.
    public static let borderHeader = Color(light: NSColor(hex: 0xE4E4E7), dark: NSColor(hex: 0x333338))
    /// Sidebar footer top line.
    public static let borderFooter = Color(light: NSColor(hex: 0xE4E4E7), dark: NSColor(hex: 0x333338))
    /// Solar-system orbit rings on the empty state.
    public static let orbitRing = Color(
        light: .black.withAlphaComponent(0.08),
        dark: NSColor(hex: 0x333338).withAlphaComponent(0.6)
    )

    // MARK: - Controls

    /// Secondary button fill — shadcn `secondary` (zinc-100 / zinc-800).
    public static let buttonFill = Color(light: 0xF4F4F5, dark: 0x2D2D32)
    /// Header button while its menu/panel is open: the accent, washed.
    public static let buttonActiveFill = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return AccentBox.shared.strokeColor(dark: dark)
            .withAlphaComponent(dark ? 0.18 : 0.12)
    })
    public static let buttonActiveStroke = Color(nsColor: NSColor(name: nil) { appearance in
        AccentBox.shared.strokeColor(
            dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        )
    })
    /// Input/control border — shadcn `input` (zinc-200 / zinc-700).
    public static let buttonStroke = Color(light: 0xE4E4E7, dark: 0x3F3F46)
    /// Close button glyph — shadcn `destructive` red, both appearances.
    public static let closeRed = Color(hex: 0xEF4444)

    /// Selected / hovered sidebar row pills.
    public static let rowSelected = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.08)
            : NSColor.black.withAlphaComponent(0.05)
    })
    /// THE hover fill, app-wide — NEUTRAL now (shadcn convention: hover
    /// is a whisper of ink, color is reserved for meaning). Every control
    /// that tints under the pointer uses this wash (or `controlHovered`
    /// when it sits on an already-washed surface).
    public static let rowHovered = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.05)
    })
    /// A small inline control (icon/pill button) under the pointer while
    /// its ROW is also washed — the same ink, stepped up so it still reads
    /// on top of `rowHovered`.
    public static let controlHovered = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.13)
            : NSColor.black.withAlphaComponent(0.10)
    })
    /// Resting chip behind always-chromed icon buttons (the sheet header's
    /// close circle, the tracked panel's menu chips) — neutral, NOT the
    /// hover wash; the wash layers on top under the pointer.
    public static let controlChip = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.11)
    })

    /// Status dots — saturated enough to hold on both surfaces. The active
    /// green darkens in light mode: #00DD21 on white sat under 2:1 contrast,
    /// invisible to low-vision users; #15803D clears 3:1 (WCAG for non-text
    /// UI) while the dark surface keeps the bright signal color.
    public static let dotActive = Color(light: 0x15803D, dark: 0x22C55E)
    /// The sidebar status dot's idle state — a quiet gray, non-signal.
    public static let dotIdle = Color(light: 0xA1A1AA, dark: 0x52525B)
    /// A branch's glyph: uncommitted changes (orange) or clean (green).
    public static let branchDirty = Color(light: 0xF79009, dark: 0xF79009)
    public static let branchClean = Color(light: 0x17B26A, dark: 0x17B26A)
    /// The selected segment of a switch (Chat | Terminal): white on the
    /// light track, a clearly lighter wash on the dark one.
    public static let segmentActive = Color(
        light: NSColor.white,
        dark: NSColor.white.withAlphaComponent(0.14)
    )
    /// The workspace panel's left rule: 5% ink.
    public static let moduleRail = Color(
        light: NSColor.black.withAlphaComponent(0.05),
        dark: NSColor.white.withAlphaComponent(0.05)
    )
    /// The chat view's user bubble — blue (white text clears 4.5:1 in
    /// both modes — don't lighten without rechecking).
    public static let chatUserFill = Color(light: 0x2563EB, dark: 0x2563EB)
    /// The user's chat bubble (2026-12-17): a quiet neutral wash, white
    /// 10% on dark, black 5% on light, carrying body text.
    public static let chatUserBubble = Color(nsColor: NSColor(name: nil) { _ in
        NSColor(red: 0x2F / 255, green: 0x61 / 255, blue: 0xDB / 255, alpha: 0.12)
    })
    /// Chips and inline code ON the user bubble: one step past it.
    public static let onUserBubbleFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.06)
    })
    /// Assistant chat prose. Dark mode steps down from full foreground —
    /// full-brightness paragraphs glare at 16pt reading size; zinc-300
    /// still clears 10:1 on the chat background.
    public static let chatProse = Color(light: 0x09090B, dark: 0xCFCFD4)
    /// Deepened in light mode: its only text use (diff hunk headers) sat at
    /// 3.1:1 with the fixed #3B82F6.
    public static let dotServer = Color(light: 0x1D4ED8, dark: 0x3B82F6)
    public static let dotShell = Color(hex: 0xA1A1AA)
    /// Degraded / warning status. The classic amber #D97706 read 2.7:1 on
    /// the light chrome; the light value deepens to clear 3:1 (non-text)
    /// and 4.5:1 when it colors small text.
    public static let dotDegraded = Color(light: 0xB45309, dark: 0xD97706)

    /// Inline text links — the brand violet (2026-09-28, was a muted rose),
    /// the chrome being neutral zinc. Light clears 4.5:1 on white; dark is
    /// lifted to clear it on zinc-950.
    public static let link = Color(light: 0x5B3FE0, dark: 0xA99BFF)
    /// The switch's off-state track (zinc-200 / zinc-800); the knob is
    /// white in both states.
    public static let switchTrack = Color(light: 0xE4E4E7, dark: 0x2D2D32)
    /// On-state track — green, per the server-card design (toggles read
    /// as "live"), deep enough that the white knob holds.
    public static let switchTrackOn = Color(hex: 0x16A34A)
    /// The server page's card hover — a whisper of ink, not the blue wash:
    /// 5% white on dark, 5% black on light.
    public static let cardHovered = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.05)
            : NSColor.black.withAlphaComponent(0.05)
    })
    /// Filled CTA buttons carrying white text (the composer's send button,
    /// onboarding's Continue). The brand violet, deep enough that white
    /// clears 4.5:1 in both modes: `link`'s dark value (#A99BFF) is tuned
    /// for text *on* the chrome and is far too light under white text.
    public static let ctaFill = Color(nsColor: NSColor(name: nil) { _ in
        AccentBox.shared.fillColor
    })
    /// Primary buttons (everything but the composer's send): white on
    /// dark, zinc-900 on light, shadcn's primary. Text is the inverse.
    public static let primaryFill = Color(light: 0x18181B, dark: 0xFFFFFF)
    public static let primaryText = Color(light: 0xFAFAFA, dark: 0x09090B)
    /// Text and glyphs ON `ctaFill` (the accent's text color).
    public static let ctaText = Color(nsColor: NSColor(name: nil) { _ in
        AccentBox.shared.textColor
    })
    /// Red *text* (deleted-line counts, destructive commands). `closeRed`
    /// stays for glyphs and fills, but as small text it read 2.4:1 on the
    /// light chrome.
    public static let textDanger = Color(light: 0xB91C1C, dark: 0xF87171)
    /// Green *text* (added-line counts, diff additions). The raw #16A34A
    /// sat at 2.8:1 on the light chrome; green-400 carries the dark side.
    public static let textPositive = Color(light: 0x166534, dark: 0x4ADE80)
    /// Amber *text* ("not pushed"). Text-grade amber has to go brown —
    /// #D97706 can't reach 4.5:1 on the light chrome at any small size.
    public static let textWarning = Color(light: 0x92400E, dark: 0xFBBF24)

    // MARK: - Metrics

    /// Default sidebar width (user-draggable around it).
    public static let sidebarWidth: CGFloat = 239
    /// Horizontal inset of a row pill from the sidebar edges. The design's
    /// 220pt-in-239pt pill (inset 9) read too padded in use; tightened to 5,
    /// then 3 in the 2026-08 density pass.
    public static let rowInset: CGFloat = 3

    // MARK: - Shape

    /// The three corner radii, app-wide. Every rounded rect picks one of
    /// these (or `Capsule`) — no ad-hoc radii, so nothing reads as coming
    /// from a different app.
    /// Small controls: chips, icon buttons, hover washes, menu rows.
    public static let radiusControl: CGFloat = 6
    /// Content surfaces: fields, wells, grouped tints, bubbles.
    public static let radiusSurface: CGFloat = 10
    /// Floating layers: flyouts, popovers, the composer, full sheets.
    public static let radiusFloat: CGFloat = 12

    /// The one shadow, reserved for layers that genuinely float above the
    /// canvas (flyouts, popovers). In-flow content never casts one — space
    /// and tint do the separating.
    /// shadcn-grade: soft and close, not a glow.
    public static let floatShadowColor = SwiftUI.Color.black.opacity(0.10)
    public static let floatShadowRadius: CGFloat = 14
    public static let floatShadowY: CGFloat = 4

    // MARK: - Spacing

    /// The spacing scale. Related things sit `xs`/`s` apart, groups get
    /// `l`/`xl`, and page margins use `xxl` — grouping by whitespace is
    /// what lets the chrome drop its boxes.
    public enum Space {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let s: CGFloat = 12
        public static let m: CGFloat = 16
        public static let l: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
    }

    // MARK: - Type ramp

    /// UI text sizes. Hierarchy comes from weight and spacing, not size
    /// jumps; nothing readable dips below `metaSize`, and the only text
    /// smaller than that is the uppercase kerned section label.
    public enum Fonts {
        /// Panel / section titles.
        public static let title = Font.system(size: 13, weight: .semibold)
        /// Reading text: descriptions, list titles, transcript prose.
        public static let body = Font.system(size: 12)
        public static let bodyMedium = Font.system(size: 12, weight: .medium)
        /// Secondary lines: subtitles, timestamps, counts.
        public static let secondary = Font.system(size: 11)
        public static let secondaryMedium = Font.system(size: 11, weight: .medium)
        /// Dense metadata — the floor for anything that must be read.
        public static let meta = Font.system(size: 10)
        /// Uppercase section labels; pair with `.kerning(0.5)`.
        public static let label = Font.system(size: 9, weight: .semibold)
        /// Paths, tokens, code fragments.
        public static let mono = Font.system(size: 12, design: .monospaced)
        public static let monoSmall = Font.system(size: 11, design: .monospaced)

        public static let metaSize: CGFloat = 10
    }

    // MARK: - Motion

    /// The one UI transition: quick settle for hover washes, state flips,
    /// and reveals. Longer choreography (onboarding, artwork) keeps its
    /// own timing.
    public static let quick = Animation.easeOut(duration: 0.15)

    // MARK: - Context bar

    /// Context-bar colour by usage fraction. Currently unreferenced — the
    /// replicated design has no context UI yet — kept with `ContextBar` for
    /// when it returns.
    ///
    /// **Takes a fraction (0–1), not a percentage.** `ActiveSession
    /// .contextPercent` already returns 0.0–1.0; multiplying by 100 here makes
    /// every session read as "danger".
    public enum Context {
        public static let warnPct = 0.25
        public static let dangerPct = 0.60

        public static func color(for fraction: Double) -> Color {
            if fraction >= dangerPct { return .red }
            if fraction >= warnPct { return .orange }
            return Theme.dotActive
        }
    }
}

extension NSAppearance {
    public var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

extension NSColor {
    public convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    /// `Color(hex: 0x111111)` — a fixed color, same in both appearances.
    public init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }

    /// A dynamic color that resolves per appearance.
    public init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.isDark ? dark : light)
        })
    }

    /// A dynamic color from full NSColor values, for tokens that need alpha.
    public init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.isDark ? dark : light
        })
    }
}
