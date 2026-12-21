import HoustonChatEngine
import AppKit
import CoreImage
import SwiftUI

/// An inline text link: the text colour, medium weight, underlined
/// always (40% at rest, full under the pointer). Use instead of
/// `.buttonStyle(.link)`, whose system blue sits outside the palette.
/// `tint` is for the rare link that must carry a tone (destructive).
public struct LinkButton: View {
    public let title: String
    public var size: CGFloat = 14
    public var tint: Color = Theme.foreground
    public let action: () -> Void

    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint)
                .underline(true, color: tint.opacity(hovered ? 1 : 0.4))
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
            // set(), not push()/pop() — a view that disappears mid-hover
            // (sheet closing) would leave a pushed cursor stranded.
            (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
        }
    }

    public init(title: String, size: CGFloat = 14, tint: Color = Theme.foreground, action: @escaping () -> Void) {
        self.title = title
        self.size = size
        self.tint = tint
        self.action = action
    }
}

/// A searchable, scrolling list for any menu too long for a native NSMenu
/// (the terminal theme catalog is ~485 entries): a search field pinned on
/// top, an optional Recents section while the query is empty, and a hard max
/// height so the list scrolls instead of running past the screen. Present it
/// from a `.popover`; native menus can't host a text field.
public struct SearchableMenuList<Item: Identifiable, Row: View>: View {
    public var items: [Item]
    public var recents: [Item] = []
    public var allTitle = "All"
    public var matches: (Item, String) -> Bool
    public var select: (Item) -> Void
    @ViewBuilder public var row: (Item) -> Row

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filtered: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { matches($0, q) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                LucideIcon("search", size: 16)
                    .foregroundStyle(Theme.mutedForeground)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        LucideIcon("circle-x", size: 14)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Theme.Control.md)
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty,
                       !recents.isEmpty {
                        sectionHeader("Recents")
                        ForEach(recents) { item in
                            MenuListRow(action: { select(item) }) { row(item) }
                        }
                        sectionHeader(allTitle)
                    }
                    if filtered.isEmpty {
                        Text("No matches")
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.mutedForeground)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    ForEach(filtered) { item in
                        MenuListRow(action: { select(item) }) { row(item) }
                    }
                }
                .padding(4)
            }
            // The whole point: the list scrolls, the popover never grows
            // past a screenful.
            .frame(maxHeight: 340)
        }
        .frame(width: 248)
        .onAppear { searchFocused = true }
    }

    private func sectionHeader(_ title: String) -> some View {
        // A floating list's group label: 12pt medium, muted.
        Text(title)
            .font(Theme.Fonts.secondaryMedium)
            .foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, 8)
            .frame(height: 28)
    }

    public init(items: [Item], recents: [Item] = [], allTitle: String = "All", matches: @escaping (Item, String) -> Bool, select: @escaping (Item) -> Void, @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.recents = recents
        self.allTitle = allTitle
        self.matches = matches
        self.select = select
        self.row = row
    }
}

/// One row of `SearchableMenuList` — quiet hover fill over caller content.
private struct MenuListRow<Content: View>: View {
    public let action: () -> Void
    @ViewBuilder public let content: Content

    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            // A row in a floating list: padding 6 / 8, the concentric
            // 6pt radius, `accent` under the pointer.
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.item, style: .continuous)
                        .fill(hovered ? Theme.accent : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A small circular icon button on the chip chrome: quiet at rest, the
/// shared hover wash under the pointer. THE hover-circle control — reach
/// for this instead of hand-rolling the ✕/+/chip pattern per view. 24pt
/// (the smallest control height) with a 12pt glyph.
public struct CircleIconButton: View {
    public let icon: String
    public var size: CGFloat = Theme.Control.xs
    public var iconSize: CGFloat = 10
    public let help: String
    public let action: () -> Void

    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: iconSize + 2)
                .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
                .frame(width: size, height: size)
                .background(Circle().fill(
                    hovered ? Theme.controlHovered : Theme.controlChip
                ))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }

    public init(icon: String, size: CGFloat = Theme.Control.xs, iconSize: CGFloat = 10, help: String, action: @escaping () -> Void) {
        self.icon = icon
        self.size = size
        self.iconSize = iconSize
        self.help = help
        self.action = action
    }
}

/// THE text button. Sizes and states follow the Super DS paradigm
/// (§4.1): `xs` 24pt / 8pt gutters / 12pt text / radius sm, `sm` 32 / 12,
/// `regular` 36 / 16 (the default height), `lg` 40 / 24, all 14pt medium
/// on radius md; with an icon the gutters step in and the gap is 8 (6 at
/// sm, 4 at xs). One line, never wrapped (a row that can't fit its
/// buttons stacks them, see `ButtonRow`). Solid buttons are slightly
/// raised (xs shadow, inner top highlight, inner bottom edge), mix 12%
/// toward the page under the pointer and 22% pressed, and move 1pt down
/// when pressed; outline is the raised surface; ghost and outline wash
/// with `hoverBg` and press to `accent`. Disabled is 50% and inert. New
/// text buttons use this, not a hand-rolled label.
public struct HoustonButton: View {
    public enum Variant { case primary, secondary, outline, ghost, destructive, link }
    public enum Size { case xs, sm, regular, lg }

    public let title: String
    public var variant: Variant = .secondary
    public var size: Size = .sm
    public var enabled = true
    /// Stretch across the container.
    public var fullWidth = false
    /// Quiet at rest, primary under the pointer: a row's action repeated
    /// down a list.
    public var hoverPrimary = false
    /// A leading Lucide glyph, in the label's colour.
    public var icon: String? = nil
    /// The label gives way to a centred spinner; the width is kept.
    public var loading = false
    public let action: () -> Void

    @State private var hovered = false

    private var style: Variant { hoverPrimary && hovered ? .primary : variant }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: size == .xs ? 4 : size == .sm ? 6 : 8) {
                if let icon {
                    LucideIcon(icon, size: size == .xs ? 12 : 16)
                }
                Text(title)
                    .font(.system(size: size == .xs ? 12 : 14, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: !fullWidth, vertical: false)
            }
            .opacity(loading ? 0 : 1)
            .overlay {
                if loading { Spinner(size: 16) }
            }
        }
        .buttonStyle(HoustonButtonStyle(
            variant: style, size: size, hovered: hovered,
            fullWidth: fullWidth, hasIcon: icon != nil
        ))
        .disabled(!enabled || loading)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hovered = $0 && enabled }
    }

    public init(title: String, variant: Variant = .secondary, size: Size = .sm, enabled: Bool = true, fullWidth: Bool = false, hoverPrimary: Bool = false, icon: String? = nil, loading: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.variant = variant
        self.size = size
        self.enabled = enabled
        self.fullWidth = fullWidth
        self.hoverPrimary = hoverPrimary
        self.icon = icon
        self.loading = loading
        self.action = action
    }
}

/// The button recipe as a `ButtonStyle`, for a custom label that should
/// still be THE button: `Button { … } label: { … }.buttonStyle(
/// HoustonButtonStyle(variant: .outline, size: .sm, hovered: hovered))`.
/// The caller tracks hover (a style cannot) and passes it in.
public struct HoustonButtonStyle: ButtonStyle {
    public var variant: HoustonButton.Variant = .secondary
    public var size: HoustonButton.Size = .sm
    public var hovered = false
    public var fullWidth = false
    public var hasIcon = false
    /// A square icon button of the size's height.
    public var square = false
    /// Hold the hover look: the button's menu or popover is open.
    public var open = false

    public init(variant: HoustonButton.Variant = .secondary, size: HoustonButton.Size = .sm, hovered: Bool = false, fullWidth: Bool = false, hasIcon: Bool = false, square: Bool = false, open: Bool = false) {
        self.variant = variant
        self.size = size
        self.hovered = hovered
        self.fullWidth = fullWidth
        self.hasIcon = hasIcon
        self.square = square
        self.open = open
    }

    private var height: CGFloat {
        switch size {
        case .xs: Theme.Control.xs
        case .sm: Theme.Control.sm
        case .regular: Theme.Control.md
        case .lg: Theme.Control.lg
        }
    }

    private var gutter: CGFloat {
        if variant == .link { return 0 }
        switch size {
        case .xs: return hasIcon ? 6 : 8
        case .sm: return hasIcon ? 10 : 12
        case .regular: return hasIcon ? 12 : 16
        case .lg: return hasIcon ? 16 : 24
        }
    }

    private var radius: CGFloat { size == .xs ? Theme.Radius.sm : Theme.Radius.md }

    private var solid: Bool { variant == .primary || variant == .destructive }

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let lit = hovered || open
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return configuration.label
            .foregroundStyle(ink)
            .underline(variant == .link && lit)
            .padding(.horizontal, square ? 0 : gutter)
            .frame(width: square ? height : nil)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: height)
            .background {
                switch variant {
                case .primary, .destructive:
                    shape.fill(variant == .primary ? Theme.primary : Theme.destructiveSolid)
                        .overlay(shape.fill(
                            (variant == .primary ? Theme.background : Color.black)
                                .opacity(pressed ? 0.22 : lit ? 0.12 : 0)
                        ))
                        .elevation(.xs)
                        // The raised signature: a top highlight and a
                        // bottom edge inside the fill.
                        .overlay(shape.strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(0.16), location: 0),
                                    .init(color: .clear, location: 0.3),
                                    .init(color: .clear, location: 0.7),
                                    .init(color: .black.opacity(0.12), location: 1),
                                ],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        ))
                case .outline:
                    shape.fill(Theme.raisedBg)
                        .elevation(.xs)
                        .overlay(shape.fill(pressed ? Theme.accent : lit ? Theme.hoverBg : .clear))
                        .overlay(shape.strokeBorder(Theme.raisedBorder, lineWidth: 1))
                case .secondary:
                    shape.fill(Theme.secondary)
                        .overlay(shape.fill(
                            Theme.foreground.opacity(pressed ? 0.14 : lit ? 0.08 : 0)
                        ))
                case .ghost:
                    shape.fill(pressed ? Theme.accent : lit ? Theme.hoverBg : .clear)
                case .link:
                    Color.clear
                }
            }
            .offset(y: solid && pressed ? 1 : 0)
            .contentShape(Rectangle())
            .animation(Theme.quick, value: lit)
    }

    private var ink: Color {
        switch variant {
        case .primary: Theme.primaryForeground
        case .destructive: .white
        case .secondary, .outline, .ghost, .link: Theme.foreground
        }
    }
}

/// THE spinner: a 2pt ring in the current colour with one quarter clear,
/// 0.7s a turn (2s under Reduce Motion). 16pt by default; 12 small, 24
/// large.
public struct Spinner: View {
    public var size: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    public var body: some View {
        Circle()
            .trim(from: 0, to: 0.75)
            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onAppear {
                withAnimation(
                    .linear(duration: reduceMotion ? 2 : 0.7).repeatForever(autoreverses: false)
                ) { turning = true }
            }
    }

    public init(size: CGFloat = 16) {
        self.size = size
    }
}

/// A row of buttons that never squeezes them: side by side with 8pt
/// between when they fit, otherwise stacked full width in the same
/// order (shadcn's footer rule on a narrow surface).
public struct ButtonRow<Content: View>: View {
    @ViewBuilder public var content: (_ stacked: Bool) -> Content

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content(false) }
            VStack(spacing: 6) { content(true) }
        }
    }

    public init(@ViewBuilder content: @escaping (_ stacked: Bool) -> Content) {
        self.content = content
    }
}

/// A dialog's footer button: `HoustonButton` at the regular size.
public struct DialogButton: View {
    public let title: String
    public var primary = false
    public let action: () -> Void

    public var body: some View {
        HoustonButton(
            title: title, variant: primary ? .primary : .secondary,
            size: .regular, action: action
        )
    }

    public init(title: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.primary = primary
        self.action = action
    }
}

/// Copy-to-clipboard icon button that confirms: the doc glyph flips to a
/// green check for a beat after copying. Hover chrome matches
/// `ControlIconButton`'s quiet square.
public struct CopyIconButton: View {
    public let text: String
    public var help: String = "Copy"

    @State private var hovered = false
    @State private var copied = false

    public var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            withAnimation(Theme.quick) { copied = true }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(Theme.slow) { copied = false }
            }
        } label: {
            LucideIcon(copied ? "check" : "copy", size: 12)
                .foregroundStyle(
                    copied ? Theme.success : hovered ? Theme.foreground : Theme.mutedForeground
                )
                .frame(width: Theme.Control.xs, height: Theme.Control.xs)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }

    public init(text: String, help: String = "Copy") {
        self.text = text
        self.help = help
    }
}

/// Horizontal context-usage bar. The only piece kept from the old popover's
/// component set.
public struct ContextBar: View {
    public let pct: Double
    public let color: Color
    public var trackWidth: CGFloat = 72
    public var trackHeight: CGFloat = 4

    public var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Theme.track)
                .frame(width: trackWidth, height: trackHeight)
            Capsule()
                .fill(color)
                .frame(width: trackWidth * CGFloat(max(0, min(1, pct))), height: trackHeight)
                .animation(Theme.slow, value: pct)
        }
        .frame(width: trackWidth, height: trackHeight)
    }

    public init(pct: Double, color: Color, trackWidth: CGFloat = 72, trackHeight: CGFloat = 4) {
        self.pct = pct
        self.color = color
        self.trackWidth = trackWidth
        self.trackHeight = trackHeight
    }
}

/// `<1k` exact, `<10k` one decimal, `<1M` rounded k, else M.
public func formatTokens(_ n: Int) -> String {
    if n <= 0 { return "0" }
    if n < 1_000 { return "\(n)" }
    if n < 10_000 { return String(format: "%.1fk", Double(n) / 1_000) }
    if n < 1_000_000 { return "\(Int((Double(n) / 1_000).rounded()))k" }
    return String(format: "%.1fM", Double(n) / 1_000_000)
}

/// Inline notice for panel sections — THE feedback pattern, app-wide,
/// in the paradigm's ALERT shape: a `card` surface with a 1pt border,
/// radius lg, padding 12 / 16, and a 3pt inset bar on the leading edge in
/// the notice's tone. The icon carries the tone; the title is 14pt
/// medium in the text colour and the body 14pt muted, so the colour
/// stays out of the words. One shape for error, success, warning and
/// info, so feedback reads the same everywhere.
public struct InlineNotice: View {
    public enum Kind {
        case error, success, warning, info

        public var icon: String {
            switch self {
            case .error: "triangle-alert"
            case .success: "circle-check"
            case .warning: "circle-alert"
            case .info: "info"
            }
        }

        public var tint: Color {
            switch self {
            case .error: Theme.destructive
            case .success: Theme.success
            case .warning: Theme.warning
            case .info: Theme.brand
            }
        }

        /// The tone as a 10% wash (the rich toast's fill).
        public var wash: Color { tint.opacity(0.10) }
    }

    public var kind: Kind = .error
    public let title: String
    public let message: String

    public var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            LucideIcon(kind.icon, size: 16)
                .foregroundStyle(kind.tint)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                if !message.isEmpty {
                    Text(message)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(radius: Theme.Radius.lg, flat: true)
        .accentBar(kind.tint, radius: Theme.Radius.lg)
    }

    public init(kind: Kind = .error, title: String, message: String) {
        self.kind = kind
        self.title = title
        self.message = message
    }
}


/// QR code for a share URL, shown from the Wi-Fi row's "View QR Code"
/// button so a phone can jump straight to the link.
public struct QRCodePopover: View {
    public let url: String

    public var body: some View {
        VStack(spacing: 12) {
            if let image = Self.qrImage(for: url) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 180, height: 180)
                    .accessibilityLabel("QR code for \(url)")
            } else {
                Text("Could not render a QR code.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
            }
            Text(url.replacingOccurrences(of: "http://", with: ""))
                .font(Theme.Fonts.monoSmall)
                .foregroundStyle(Theme.mutedForeground)
                .lineLimit(1)
        }
        .padding(16)
    }

    public static func qrImage(for string: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    public init(url: String) {
        self.url = url
    }
}

/// Small-caps marker for the public-link share tier that isn't built yet —
/// plain text, no chrome, per the Figma server page.
public struct ComingSoonBadge: View {
    public var body: some View {
        Text("COMING SOON")
            .font(Theme.Fonts.label)
            .kerning(Theme.Fonts.labelKerning)
            .foregroundStyle(Theme.mutedForeground)
    }

    public init() {
    }
}

/// The server-rack glyph from `Resources/icons/servers.svg`, drawn as a path
/// so it tints like an SF Symbol: two rounded units with a power dash
/// each, stroked at the SVG's 1pt (scaled from its 18pt box).
public struct ServerGlyph: View {
    public var color: Color
    public var size: CGFloat = 16

    public var body: some View {
        ServerGlyphShape()
            .stroke(
                color,
                style: StrokeStyle(
                    lineWidth: 1.1 * size / 18,
                    lineCap: .round,
                    lineJoin: .round
                )
            )
            .frame(width: size, height: size)
    }

    public init(color: Color, size: CGFloat = 16) {
        self.color = color
        self.size = size
    }
}

private struct ServerGlyphShape: Shape {
    public func path(in rect: CGRect) -> Path {
        let s = rect.width / 18
        var p = Path()
        for y: CGFloat in [3.375, 10.125] {
            p.addRoundedRect(
                in: CGRect(x: 2.25 * s, y: y * s, width: 13.5 * s, height: 4.5 * s),
                cornerSize: CGSize(width: 0.8 * s, height: 0.9 * s)
            )
            p.move(to: CGPoint(x: 4.5 * s, y: (y + 2.25) * s))
            p.addLine(to: CGPoint(x: 6 * s, y: (y + 2.25) * s))
        }
        return p
    }
}

/// A linear right-sheet list row, shared by the SERVERS and TASKS pages:
/// 48pt tall, icon centered in a fixed 26pt leading slot, title over
/// subtitle, a full-width hairline underneath that hides beneath the
/// hover pill, and a trailing chevron that firms up on hover.
public struct SheetListRow<Icon: View>: View {
    public let title: String
    public var subtitle: String? = nil
    public var titleTint: Color = Theme.text
    /// Amber attention dot beside the title.
    public var dot: Bool = false
    public let onTap: () -> Void
    @ViewBuilder public let icon: () -> Icon

    @State private var hovered = false

    public var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                icon()
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(Theme.Fonts.bodyMedium)
                            .foregroundStyle(titleTint)
                            .lineLimit(1)
                        if dot {
                            Circle()
                                .fill(Theme.warning)
                                .frame(width: 6, height: 6)
                        }
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(Theme.Fonts.secondary)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                LucideIcon("chevron-right", size: 14)
                    .foregroundStyle(Theme.mutedForeground)
                    .opacity(hovered ? 1 : 0.4)
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .fill(hovered ? Theme.rowHovered : .clear)
            )
            // The divider hides under the hover pill instead of cutting
            // through it. Faded well back — full-strength hairlines read
            // as heavy rules between rows.
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.borderSidebar.opacity(0.45))
                    .frame(height: 1)
                    .opacity(hovered ? 0 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    public init(title: String, subtitle: String? = nil, titleTint: Color = Theme.text, dot: Bool = false, onTap: @escaping () -> Void, @ViewBuilder icon: @escaping () -> Icon) {
        self.title = title
        self.subtitle = subtitle
        self.titleTint = titleTint
        self.dot = dot
        self.onTap = onTap
        self.icon = icon
    }
}

/// The caps section label above a sheet list's rows ("RUNNING",
/// "PROJECTS", …).
public func sheetSectionLabel(_ title: String) -> some View {
    Text(title)
        .font(Theme.Fonts.label)
        .kerning(Theme.Fonts.labelKerning)
        .foregroundStyle(Theme.subtleForeground)
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
}

/// A bundled Lucide icon (Resources/icons/lucide/<name>.svg) rendered as a
/// template image, so `foregroundStyle` tints it like the SF Symbols these
/// replaced. Names are Lucide's kebab-case ids; the SVG must be vendored
/// into Resources/icons/lucide (from node_modules/lucide-static/icons) —
/// a missing name renders nothing. Custom 24-grid UI glyphs that aren't
/// Lucide's (dock-top, dock-right) live in Resources/icons/ and resolve
/// via the fallback below, so every icon-name call site accepts them.
/// A page that is still reading its content: the Houston mark, centered
/// and breathing, in place of rows that would jump as they arrive.
public struct LoadingSplash: View {
    @State private var lit = false

    public var body: some View {
        Group {
            if let logo = SVGIcon.template(named: "houstonlogo") {
                Image(nsImage: logo)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 28)
                    .foregroundStyle(Theme.text)
                    .opacity(lit ? 0.45 : 0.15)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                lit = true
            }
        }
    }

    public init() {
    }
}

public struct LucideIcon: View {
    public let name: String
    public var size: CGFloat = 14

    public init(_ name: String, size: CGFloat = 14) {
        self.name = name
        self.size = size
    }

    public var body: some View {
        if let image = SVGIcon.template(named: "lucide/\(name)")
            ?? SVGIcon.template(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
    }
}

/// A bundled SVG icon (Resources/icons/<name>.svg) rendered as a template
/// image, so `foregroundStyle` tints it like an SF Symbol. NSImage decodes
/// SVG natively on macOS 11+; the black fills become the tint mask.
public struct SVGIcon: View {
    public let name: String
    public var size: CGFloat = 14

    public var body: some View {
        if let image = Self.template(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// Folders holding an `icons/` directory, searched in order: this
    /// package's own (the Lucide set), then whatever the host app adds
    /// (`SVGIcon.resourceRoots.append(Bundle.main.resourceURL!)`).
    @MainActor public static var resourceRoots: [URL] = [Bundle.module.resourceURL].compactMap { $0 }

    /// Full-color bundled art (the rail's app icon) — loaded as-is, no
    /// template masking, so its own colors survive.
    @MainActor public static func flat(named name: String) -> NSImage? {
        if let hit = cache["flat:\(name)"] { return hit }
        let image = ["png", "svg"].lazy
            .flatMap { ext in
                resourceRoots.lazy.map { $0.appendingPathComponent("icons/\(name).\(ext)") }
            }
            .compactMap { NSImage(contentsOf: $0) }
            .first
        guard let image else { return nil }
        cache["flat:\(name)"] = image
        return image
    }

    // Exposed for non-square art (the sidebar's Houston wordmark).
    @MainActor public static func template(named name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        // SVG first, PNG as the fallback (alpha-masked art templates the
        // same way).
        let image = ["svg", "png"].lazy
            .flatMap { ext in
                resourceRoots.lazy.map { $0.appendingPathComponent("icons/\(name).\(ext)") }
            }
            .compactMap { NSImage(contentsOf: $0) }
            .first
        guard let image else { return nil }
        image.isTemplate = true
        cache[name] = image
        return image
    }

    public init(name: String, size: CGFloat = 14) {
        self.name = name
        self.size = size
    }
}

/// The ONE surface for side chrome: the left sidebar, the right sheet, the
/// workspace panel's module cards and the project top bar. Frosted glass
/// with a 70% `sidebarFill` wash, so the four read as the same faded,
/// subtle color (before this, the bar was solid `sidebarFill`, the cards a
/// lighter solid `menuFill` and the sheet a darker wash of `background`).
/// `flat` is the terminal view's seamless mode: the page behind is the
/// terminal's own background, so the glass gives way to a flat fill.
public struct ChromeGlass<S: Shape>: View {
    public let shape: S
    public var flat = false

    public var body: some View {
        if flat {
            shape.fill(Theme.sidebarFill)
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Theme.sidebarFill.opacity(0.7))
            }
        }
    }

    public init(shape: S, flat: Bool = false) {
        self.shape = shape
        self.flat = flat
    }
}

/// Small square icon control on a row or card: 24pt (the smallest
/// control height), radius sm, a 12pt glyph.
public struct ControlIconButton: View {
    public let icon: String
    public let help: String
    /// No resting chrome — the glyph sits bare, hover still fills.
    public var bare = false
    /// Round background of this size instead of the 24pt rounded square.
    public var circleSize: CGFloat? = nil
    public let action: () -> Void
    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            // ZStack, not `.background` on the glyph: the chrome fills the
            // fixed frame and the glyph centers in the same frame, so the
            // two can never drift apart.
            ZStack {
                chrome
                LucideIcon(icon, size: circleSize == nil ? 12 : 14)
                    .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
            }
            .frame(width: circleSize ?? Theme.Control.xs, height: circleSize ?? Theme.Control.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }

    /// Resting chip (unless `bare`), the hover wash layered on top — never
    /// a swap, so hovering always steps the fill up.
    @ViewBuilder
    private var chrome: some View {
        if circleSize != nil {
            ZStack {
                if !bare { Circle().fill(Theme.controlChip) }
                if hovered { Circle().fill(Theme.rowHovered) }
            }
        } else {
            ZStack {
                if !bare {
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(Theme.controlChip)
                }
                if hovered {
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(Theme.rowHovered)
                }
            }
        }
    }

    public init(icon: String, help: String, bare: Bool = false, circleSize: CGFloat? = nil, action: @escaping () -> Void) {
        self.icon = icon
        self.help = help
        self.bare = bare
        self.circleSize = circleSize
        self.action = action
    }
}
