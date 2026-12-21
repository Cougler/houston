import HoustonChatEngine
import AppKit
import SwiftUI

/// Design tokens. Retheme 2026-12-21: values follow the Super DS paradigm
/// (`~/Apps/Super DS/paradigm.md`): neutral-first colour roles, four
/// control heights, the 5 / 7 / 10 / 16 radius ladder, five elevations and
/// 14pt default type. The paradigm's own names (`Theme.card`, `.popover`,
/// `.muted`, `.hoverBg`, `Theme.Radius`, `Theme.Control`, `.elevation(_:)`)
/// are the ones to reach for; the older Houston names below alias them.
/// Every token is a dynamic color, so switching the app appearance
/// restyles everything live.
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

    /// Whether the user picked an accent. Without one the accent tokens
    /// fall back to the paradigm's neutral `primary`.
    public var isCustom: Bool { values.fill != nil }

    public func fillColor(dark: Bool) -> NSColor {
        NSColor(hex: values.fill ?? (dark ? 0xE9E7E1 : 0x171717))
    }
    public func textColor(dark: Bool) -> NSColor {
        if let text = values.text { return NSColor(hex: text) }
        // A picked fill with no picked text keeps white, as it always has.
        if values.fill != nil { return .white }
        return NSColor(hex: dark ? 0x1E1E1C : 0xFAFAFA)
    }
    /// The accent as text or a stroke on the chrome: the picked color, or
    /// `foreground`.
    public func strokeColor(dark: Bool) -> NSColor {
        NSColor(hex: values.fill ?? (dark ? 0xF3F2ED : 0x0A0A0A))
    }
}

public enum Theme {

    // MARK: - Paradigm colour roles (Super DS §2)

    /// Page, dialogs, panels.
    public static let background = Color(light: 0xFFFFFF, dark: 0x1E1E1C)
    /// Primary text.
    public static let foreground = Color(light: 0x0A0A0A, dark: 0xF3F2ED)
    /// In-flow surfaces.
    public static let card = Color(light: 0xFFFFFF, dark: 0x242422)
    /// Floating surfaces: menus, flyouts, toasts.
    public static let popover = Color(light: 0xFFFFFF, dark: 0x2B2B29)
    /// Solid buttons and every "on" state.
    public static let primary = Color(light: 0x171717, dark: 0xE9E7E1)
    public static let primaryForeground = Color(light: 0xFAFAFA, dark: 0x1E1E1C)
    /// Secondary buttons, badges.
    public static let secondary = Color(light: 0xF5F5F5, dark: 0x2B2B29)
    /// Tracks, inset areas, tiles, code.
    public static let muted = Color(light: 0xF5F5F5, dark: 0x2B2B29)
    /// Secondary text on the page.
    public static let mutedForeground = Color(light: 0x737373, dark: 0xA5A39B)
    /// Highlighted list item, current nav, pressed.
    public static let accent = Color(light: 0xF5F5F5, dark: 0x3B3B38)
    /// Destructive text and glyphs, invalid borders.
    public static let destructive = Color(light: 0xE7000B, dark: 0xFF6467)
    /// The fill behind white text (dark is deepened to pass 4.5:1).
    public static let destructiveSolid = Color(light: 0xE7000B, dark: 0x933F3F)
    /// Surface edges, dividers.
    public static let border = Color(
        light: NSColor(hex: 0xE5E5E5), dark: NSColor.white.withAlphaComponent(0.10)
    )
    /// Field edges.
    public static let input = Color(
        light: NSColor(hex: 0xE5E5E5), dark: NSColor.white.withAlphaComponent(0.15)
    )
    /// Focus ring, info, AI activity, featured. The one colour in the UI.
    public static let brand = Color(light: 0x5B5BD6, dark: 0x8E8EF5)
    public static let ring = brand
    /// App shell / sidebar background.
    public static let sidebar = Color(light: 0xFAFAFA, dark: 0x191918)

    // Derived roles.

    /// Inside inputs, checkboxes, outline controls.
    public static let fieldBg = Color(
        light: NSColor.clear, dark: NSColor.white.withAlphaComponent(0.045)
    )
    /// Outline buttons, the selected tab or segment.
    public static let raisedBg = Color(
        light: NSColor.white, dark: NSColor.white.withAlphaComponent(0.045)
    )
    public static let raisedBorder = input
    /// Hover on ghost / outline controls and rows.
    public static let hoverBg = Color(
        light: NSColor(hex: 0xF5F5F5), dark: NSColor(hex: 0x4A4A46).withAlphaComponent(0.5)
    )
    /// Modal scrim.
    public static let overlay = Color(
        light: NSColor.black.withAlphaComponent(0.5), dark: NSColor.black.withAlphaComponent(0.7)
    )
    /// Checkbox / radio / switch edge, and the switch's off track (3:1).
    public static let controlBorder = Color(
        light: NSColor(hex: 0x0A0A0A).withAlphaComponent(0.45),
        dark: NSColor(hex: 0xF3F2ED).withAlphaComponent(0.45)
    )
    /// Field edge under the pointer.
    public static let fieldBorderHover = Color(
        light: NSColor(hex: 0x0A0A0A).withAlphaComponent(0.3),
        dark: NSColor(hex: 0xF3F2ED).withAlphaComponent(0.3)
    )
    /// Secondary text ON a `muted` surface (`mutedForeground` fails there).
    public static let subtleForeground = Color(
        light: NSColor(hex: 0x0A0A0A).withAlphaComponent(0.7),
        dark: NSColor(hex: 0xF3F2ED).withAlphaComponent(0.7)
    )
    /// Unfilled slider / progress.
    public static let track = Color(
        light: NSColor(hex: 0x171717).withAlphaComponent(0.2),
        dark: NSColor(hex: 0xE9E7E1).withAlphaComponent(0.2)
    )
    /// Status colours: icons, dots, trends. Not body text.
    public static let success = Color(light: 0x00A63E, dark: 0x00BC7D)
    public static let warning = Color(light: 0xF54900, dark: 0xFDC700)

    // MARK: - Surfaces (Houston names over the roles)

    /// The sidebar panel.
    public static let sidebarFill = sidebar
    /// The titlebar plate over the sidebar's top-left (traffic lights,
    /// collapse, settings): one step off `sidebarFill`.
    public static let notchFill = muted
    /// The sidebar's top tiles: `muted`; active lifts a step.
    public static let tileFill = muted
    public static let tileActive = Color(light: 0xFFFFFF, dark: 0x3B3B38)
    /// The empty state's sky AND the chat page: the plain background.
    public static let emptyStateBackground = background
    /// Text sitting directly on the sky (empty state, onboarding chrome).
    public static let skyText = foreground
    public static let skyTextSecondary = mutedForeground
    /// In-flow cards: `card`.
    public static let panelFill = card
    /// Floating menu / dropdown cards: `popover`.
    public static let menuFill = popover
    /// The git panel / sheet surface.
    public static let gitPanelFill = Color(light: 0xFAFAFA, dark: 0x1E1E1C)
    /// The chat input card: the field box. Opaque (the transcript scrolls
    /// under it), so dark is `fieldBg` resolved over the page.
    public static let inputFill = Color(light: 0xFFFFFF, dark: 0x282826)
    public static let inputBorder = input
    /// A quiet inset well inside a card or panel: `muted`, as a wash in
    /// dark so it still reads on a `popover` surface.
    public static let attachedWellFill = Color(
        light: NSColor(hex: 0xF5F5F5), dark: NSColor.white.withAlphaComponent(0.06)
    )
    /// The faded helmet on the empty state.
    public static let watermark = muted

    // MARK: - Text

    public static let text = foreground
    public static let textSecondary = mutedForeground
    /// Section headings: muted; hierarchy comes from weight and tracking.
    public static let heading = mutedForeground
    /// Path line under the header title.
    public static let textPath = mutedForeground

    // MARK: - Borders

    /// Sidebar → detail split line.
    public static let borderSidebar = border
    /// Header underline.
    public static let borderHeader = border
    /// Sidebar footer top line.
    public static let borderFooter = border
    /// Solar-system orbit rings on the empty state.
    public static let orbitRing = Color(
        light: .black.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.08)
    )

    // MARK: - Controls

    /// Secondary button fill.
    public static let buttonFill = secondary
    /// A header button while its menu / panel is open. It holds the hover
    /// look (`accent`); a picked accent color washes it instead.
    public static let buttonActiveFill = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.isDark
        guard AccentBox.shared.isCustom else {
            return NSColor(hex: dark ? 0x3B3B38 : 0xF5F5F5)
        }
        return AccentBox.shared.strokeColor(dark: dark)
            .withAlphaComponent(dark ? 0.18 : 0.12)
    })
    public static let buttonActiveStroke = Color(nsColor: NSColor(name: nil) { appearance in
        AccentBox.shared.strokeColor(dark: appearance.isDark)
    })
    /// Input / control border.
    public static let buttonStroke = input
    /// Destructive glyphs.
    public static let closeRed = destructive

    /// The current / selected sidebar row: `accent`, as a wash so it holds
    /// on the frosted chrome.
    public static let rowSelected = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.12)
            : NSColor.black.withAlphaComponent(0.05)
    })
    /// THE hover fill, app-wide: `hoverBg` as a neutral wash (it sits on
    /// frosted and tinted surfaces as often as on the page).
    public static let rowHovered = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.04)
    })
    /// A small inline control under the pointer while its ROW is also
    /// washed: the same ink, stepped up so it still reads on `rowHovered`.
    public static let controlHovered = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.13)
            : NSColor.black.withAlphaComponent(0.09)
    })
    /// Resting chip behind always-chromed icon buttons: `secondary` as a
    /// wash; the hover wash layers on top under the pointer.
    public static let controlChip = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.05)
    })

    /// Status dots.
    public static let dotActive = success
    /// The sidebar status dot's idle state: a quiet gray, non-signal.
    public static let dotIdle = Color(light: 0xA1A1A1, dark: 0x5A5A55)
    /// A branch's glyph: uncommitted changes or clean.
    public static let branchDirty = warning
    public static let branchClean = success
    /// The selected segment of a track (Chat | Terminal): raised.
    public static let segmentActive = raisedBg
    /// The workspace panel's left rule.
    public static let moduleRail = border
    /// The default accent fill: `primary`. The color panel shows it as
    /// the starting point.
    public static let chatUserFill = primary
    /// The user's chat bubble: `muted`.
    public static let chatUserBubble = muted
    /// Chips and inline code ON the user bubble: one step past it.
    public static let onUserBubbleFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.06)
    })
    /// Assistant chat prose. Dark steps down from full foreground:
    /// full-brightness paragraphs glare at reading size.
    public static let chatProse = Color(light: 0x0A0A0A, dark: 0xE2E0D9)
    /// Info: `brand`.
    public static let dotServer = brand
    public static let dotShell = Color(hex: 0xA1A1A1)
    /// Degraded / warning status.
    public static let dotDegraded = warning

    /// Brand-coloured marks (info, AI activity). Links in running text
    /// are underlined in the text colour, not tinted; see `LinkButton`.
    public static let link = brand
    /// The switch's off track; the knob is white.
    public static let switchTrack = controlBorder
    /// On = a solid `primary` track.
    public static let switchTrackOn = primary
    /// A clickable card under the pointer.
    public static let cardHovered = hoverBg
    /// The composer's send button and the accent's other fills: the
    /// picked accent color, else `primary`.
    public static let ctaFill = Color(nsColor: NSColor(name: nil) { appearance in
        AccentBox.shared.fillColor(dark: appearance.isDark)
    })
    /// Primary buttons.
    public static let primaryFill = primary
    public static let primaryText = primaryForeground
    /// Text and glyphs ON `ctaFill`.
    public static let ctaText = Color(nsColor: NSColor(name: nil) { appearance in
        AccentBox.shared.textColor(dark: appearance.isDark)
    })
    /// Red *text*: `destructive` clears 4.5:1 on both pages.
    public static let textDanger = destructive
    /// Green *text* (added-line counts, diff additions). `success` is an
    /// icon colour (3.2:1 on white), so small text keeps a deeper green.
    public static let textPositive = Color(light: 0x166534, dark: 0x00BC7D)
    /// Amber *text* ("not pushed"). `warning` is an icon colour; text-grade
    /// amber has to go brown on the light page.
    public static let textWarning = Color(light: 0x92400E, dark: 0xFDC700)

    // MARK: - Metrics

    /// Default sidebar width (user-draggable around it).
    public static let sidebarWidth: CGFloat = 240
    /// Horizontal inset of a row pill from the sidebar edges.
    public static let rowInset: CGFloat = 4

    /// The four control heights. Every interactive control snaps to one;
    /// `md` is the default.
    public enum Control {
        public static let xs: CGFloat = 24
        public static let sm: CGFloat = 32
        public static let md: CGFloat = 36
        public static let lg: CGFloat = 40
    }

    // MARK: - Shape

    /// The radius ladder. Radius follows size and role, and nested radii
    /// are concentric: inner = outer − the gap between them.
    public enum Radius {
        /// Things at 24pt or inside another control: xs buttons, kbd,
        /// inline code, corner close buttons, small tiles.
        public static let sm: CGFloat = 5
        /// Standard controls (32–40pt): buttons, inputs, toggles,
        /// segments, nav and list rows.
        public static let md: CGFloat = 7
        /// Small surfaces and tracks: popover, menu, toast, alert, small
        /// card, settings group, segmented track, code block, tool call.
        public static let lg: CGFloat = 10
        /// Large surfaces: card, dialog, panel, composer.
        public static let xl: CGFloat = 16
        /// A row inside a floating list: `lg` − its 4pt padding.
        public static let item: CGFloat = 6
        /// Checkbox.
        public static let checkbox: CGFloat = 4
    }

    /// Controls and rows: `Radius.md`.
    public static let radiusControl: CGFloat = Radius.md
    /// Small surfaces, wells, tracks: `Radius.lg`.
    public static let radiusSurface: CGFloat = Radius.lg
    /// Floating layers (flyouts, popovers, menus): `Radius.lg`. Large
    /// surfaces (dialogs, cards, the composer) take `Radius.xl`.
    public static let radiusFloat: CGFloat = Radius.lg

    /// Elevation tells you the layer: fields `xs`, in-flow cards `sm`,
    /// floating layers `md`, toasts `lg`, modals `xl`. Apply with
    /// `.elevation(_:)` on the surface's background shape.
    public enum Elevation: Sendable {
        case xs, sm, md, lg, xl
    }

    /// One-layer stand-in for `Elevation.md`, for the call sites that
    /// still take the three values apart. Prefer `.elevation(.md)`.
    public static let floatShadowColor = SwiftUI.Color.black.opacity(0.14)
    public static let floatShadowRadius: CGFloat = 4
    public static let floatShadowY: CGFloat = 4

    // MARK: - Spacing

    /// The spacing scale (2 4 6 8 10 12 14 16 20 24 28 32 …). 8 is the
    /// default between controls, 12 between sections' parts, 16 inside a
    /// dialog's stack, 24 is card and dialog padding.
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

    /// The type scale. 14 is the default for everything; bigger is for
    /// titles only, smaller for metadata only. Weight: regular reads,
    /// medium names or acts (buttons, labels, row titles), semibold
    /// titles.
    public enum Fonts {
        /// Page title (20, −0.02em).
        public static let pageTitle = Font.system(size: 20, weight: .semibold)
        /// Dialog and empty-state titles (18).
        public static let dialogTitle = Font.system(size: 18, weight: .semibold)
        /// Card, panel and settings titles (16).
        public static let title = Font.system(size: 16, weight: .semibold)
        /// THE default: body, buttons, inputs, menu items, list rows,
        /// descriptions.
        public static let body = Font.system(size: 14)
        public static let bodyMedium = Font.system(size: 14, weight: .medium)
        public static let bodySemibold = Font.system(size: 14, weight: .semibold)
        /// AI secondary: reasoning, tool calls, sources.
        public static let ai = Font.system(size: 13)
        public static let aiMedium = Font.system(size: 13, weight: .medium)
        /// Metadata: badges, chips, timestamps, counts, subtitles,
        /// shortcuts, footers.
        public static let secondary = Font.system(size: 12)
        public static let secondaryMedium = Font.system(size: 12, weight: .medium)
        /// Same step as `secondary`: the floor for anything read.
        public static let meta = Font.system(size: 12)
        /// Uppercase section labels; pair with `.kerning(labelKerning)`.
        public static let label = Font.system(size: 11, weight: .semibold)
        public static let labelKerning: CGFloat = 0.55
        /// Count bubbles only.
        public static let count = Font.system(size: 10, weight: .semibold)
        /// Code blocks, paths, tokens.
        public static let mono = Font.system(size: 13, design: .monospaced)
        public static let monoSmall = Font.system(size: 12, design: .monospaced)

        public static let metaSize: CGFloat = 12
    }

    // MARK: - Motion

    /// The default transition: colour, border, shadow and state changes,
    /// popover and dialog entrances. 150ms on the one ease curve.
    public static let quick = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.15)
    /// Exits.
    public static let fast = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.10)
    /// Height and width changes, chevrons, progress.
    public static let slow = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.25)
    /// Sheets, drawers, panels sliding from an edge.
    public static let sheet = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.25)

    // MARK: - Context bar

    /// Context-bar colour by usage fraction.
    ///
    /// **Takes a fraction (0–1), not a percentage.** `ActiveSession
    /// .contextPercent` already returns 0.0–1.0; multiplying by 100 here makes
    /// every session read as "danger".
    public enum Context {
        public static let warnPct = 0.25
        public static let dangerPct = 0.60

        public static func color(for fraction: Double) -> Color {
            if fraction >= dangerPct { return Theme.destructive }
            if fraction >= warnPct { return Theme.warning }
            return Theme.success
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
