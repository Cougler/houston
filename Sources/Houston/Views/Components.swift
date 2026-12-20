import AppKit
import CoreImage
import SwiftUI

/// An inline text link in the brand rose (`Theme.link`) — use instead of
/// `.buttonStyle(.link)`, whose system blue sat outside the palette. The
/// hover underline and hand cursor keep the "this is a link" affordance the
/// color change takes away.
struct LinkButton: View {
    let title: String
    var size: CGFloat = 12
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size))
                .foregroundStyle(Theme.link)
                .underline(hovered)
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
}

/// A searchable, scrolling list for any menu too long for a native NSMenu
/// (the terminal theme catalog is ~485 entries): a search field pinned on
/// top, an optional Recents section while the query is empty, and a hard max
/// height so the list scrolls instead of running past the screen. Present it
/// from a `.popover`; native menus can't host a text field.
struct SearchableMenuList<Item: Identifiable, Row: View>: View {
    var items: [Item]
    var recents: [Item] = []
    var allTitle = "All"
    var matches: (Item, String) -> Bool
    var select: (Item) -> Void
    @ViewBuilder var row: (Item) -> Row

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filtered: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { matches($0, q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                LucideIcon("search", size: 13)
                    .foregroundStyle(Theme.textSecondary)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        LucideIcon("circle-x", size: 13)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Rectangle()
                .fill(Theme.borderSidebar)
                .frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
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
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    ForEach(filtered) { item in
                        MenuListRow(action: { select(item) }) { row(item) }
                    }
                }
                .padding(6)
            }
            // The whole point: the list scrolls, the popover never grows
            // past a screenful.
            .frame(maxHeight: 340)
        }
        .frame(width: 248)
        .onAppear { searchFocused = true }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 9, weight: .semibold))
            .kerning(0.5)
            .foregroundStyle(Theme.heading)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 3)
    }
}

/// One row of `SearchableMenuList` — quiet hover fill over caller content.
private struct MenuListRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A small circular icon button on the chip chrome: quiet at rest, the
/// shared hover wash under the pointer. THE hover-circle control — reach
/// for this instead of hand-rolling the ✕/+/chip pattern per view.
struct CircleIconButton: View {
    let icon: String
    var size: CGFloat = 20
    var iconSize: CGFloat = 10
    let help: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: iconSize + 2)
                .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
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
}

/// THE text button (2026-12-14). Sizes, spacing and states follow
/// shadcn/ui's Button so every one behaves the same: `sm` is 32pt tall
/// with 12pt gutters and 12pt medium text, `regular` 36pt / 16pt / 13pt;
/// 6pt corners; one line, never wrapped (a row that can't fit its
/// buttons stacks them, see `ButtonRow`); hover dims a filled button to
/// 90% (80% for secondary) and washes an outline or ghost one; pressed
/// dims further; disabled is 50% and inert. New text buttons use this,
/// not a hand-rolled label.
struct HoustonButton: View {
    enum Variant { case primary, secondary, outline, ghost, destructive }
    enum Size { case xs, sm, regular }

    let title: String
    var variant: Variant = .secondary
    var size: Size = .sm
    var enabled = true
    /// Stretch across the container.
    var fullWidth = false
    /// Quiet at rest, primary (blue) under the pointer: a row's action
    /// repeated down a list.
    var hoverPrimary = false
    let action: () -> Void

    @State private var hovered = false

    private var style: Variant { hoverPrimary && hovered ? .primary : variant }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size == .regular ? 13 : 12, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: !fullWidth, vertical: false)
                .foregroundStyle(ink)
                .padding(.horizontal, size == .xs ? 10 : size == .sm ? 12 : 16)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .frame(height: size == .xs ? 24 : size == .sm ? 32 : 36)
                .background(RoundedRectangle(cornerRadius: Theme.radiusControl).fill(fill))
                .overlay {
                    if variant == .outline {
                        RoundedRectangle(cornerRadius: Theme.radiusControl)
                            .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hovered = $0 && enabled }
    }

    private var ink: Color {
        switch style {
        case .primary: Theme.primaryText
        case .destructive: .white
        case .secondary, .outline: Theme.text
        case .ghost: hovered ? Theme.text : Theme.textSecondary
        }
    }

    private var fill: Color {
        switch style {
        case .primary: Theme.primaryFill.opacity(hovered && !hoverPrimary ? 0.9 : 1)
        case .destructive: Theme.closeRed.opacity(hovered ? 0.9 : 1)
        case .secondary: Theme.buttonFill.opacity(hovered ? 0.8 : 1)
        case .outline, .ghost: hovered ? Theme.buttonFill : .clear
        }
    }

    private struct PressDim: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// A row of buttons that never squeezes them: side by side with 8pt
/// between when they fit, otherwise stacked full width in the same
/// order (shadcn's footer rule on a narrow surface).
struct ButtonRow<Content: View>: View {
    @ViewBuilder var content: (_ stacked: Bool) -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content(false) }
            VStack(spacing: 6) { content(true) }
        }
    }
}

/// A dialog's footer button: `HoustonButton` at the regular size.
struct DialogButton: View {
    let title: String
    var primary = false
    let action: () -> Void

    var body: some View {
        HoustonButton(
            title: title, variant: primary ? .primary : .secondary,
            size: .regular, action: action
        )
    }
}

/// Copy-to-clipboard icon button that confirms: the doc glyph flips to a
/// green check for a beat after copying. Hover chrome matches
/// `ControlIconButton`'s quiet square.
struct CopyIconButton: View {
    let text: String
    var help: String = "Copy"

    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            withAnimation(.easeOut(duration: 0.12)) { copied = true }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(.easeOut(duration: 0.3)) { copied = false }
            }
        } label: {
            LucideIcon(copied ? "check" : "copy", size: 12)
                .foregroundStyle(
                    copied ? Theme.dotActive : hovered ? Theme.text : Theme.textSecondary
                )
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// Horizontal context-usage bar. The only piece kept from the old popover's
/// component set.
struct ContextBar: View {
    let pct: Double
    let color: Color
    var trackWidth: CGFloat = 72
    var trackHeight: CGFloat = 5

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.secondary.opacity(0.22))
                .frame(width: trackWidth, height: trackHeight)
            Capsule()
                .fill(color)
                .frame(width: trackWidth * CGFloat(max(0, min(1, pct))), height: trackHeight)
                .animation(.easeOut(duration: 0.2), value: pct)
        }
        .frame(width: trackWidth, height: trackHeight)
    }
}

/// `<1k` exact, `<10k` one decimal, `<1M` rounded k, else M.
func formatTokens(_ n: Int) -> String {
    if n <= 0 { return "0" }
    if n < 1_000 { return "\(n)" }
    if n < 10_000 { return String(format: "%.1fk", Double(n) / 1_000) }
    if n < 1_000_000 { return "\(Int((Double(n) / 1_000).rounded()))k" }
    return String(format: "%.1fM", Double(n) / 1_000_000)
}

/// Inline notice for panel sections — THE feedback pattern, app-wide: a
/// quiet color wash (no border), the signal icon and hue in the chrome,
/// title in the primary text color with the body at 60% so the color
/// stays out of the words. One shape for error, success, and warning, so
/// feedback reads the same everywhere.
struct InlineNotice: View {
    enum Kind {
        case error, success, warning

        var icon: String {
            switch self {
            case .error: "triangle-alert"
            case .success: "circle-check"
            case .warning: "circle-alert"
            }
        }

        var tint: Color {
            switch self {
            case .error: Theme.textDanger
            case .success: Theme.textPositive
            case .warning: Theme.textWarning
            }
        }

        var wash: Color {
            switch self {
            case .error: Theme.closeRed.opacity(0.07)
            case .success: Theme.textPositive.opacity(0.08)
            case .warning: Theme.textWarning.opacity(0.08)
            }
        }
    }

    var kind: Kind = .error
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            LucideIcon(kind.icon, size: 13)
                .foregroundStyle(kind.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.text)
                Text(message)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.text.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.s)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(kind.wash)
        )
    }
}


/// QR code for a share URL, shown from the Wi-Fi row's "View QR Code"
/// button so a phone can jump straight to the link.
struct QRCodePopover: View {
    let url: String

    var body: some View {
        VStack(spacing: 10) {
            if let image = Self.qrImage(for: url) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 180, height: 180)
                    .accessibilityLabel("QR code for \(url)")
            } else {
                Text("Could not render a QR code.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(url.replacingOccurrences(of: "http://", with: ""))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(16)
    }

    static func qrImage(for string: String) -> NSImage? {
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
}

/// Small-caps marker for the public-link share tier that isn't built yet —
/// plain text, no chrome, per the Figma server page.
struct ComingSoonBadge: View {
    var body: some View {
        Text("COMING SOON")
            .font(.system(size: 9, weight: .semibold))
            .kerning(0.5)
            .foregroundStyle(Theme.textSecondary)
    }
}

/// The server-rack glyph from `Resources/icons/servers.svg`, drawn as a path
/// so it tints like an SF Symbol: two rounded units with a power dash
/// each, stroked at the SVG's 1pt (scaled from its 18pt box).
struct ServerGlyph: View {
    var color: Color
    var size: CGFloat = 16

    var body: some View {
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
}

private struct ServerGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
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
struct SheetListRow<Icon: View>: View {
    let title: String
    var subtitle: String? = nil
    var titleTint: Color = Theme.text
    /// Amber attention dot beside the title.
    var dot: Bool = false
    let onTap: () -> Void
    @ViewBuilder let icon: () -> Icon

    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                icon()
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(titleTint)
                            .lineLimit(1)
                        if dot {
                            Circle()
                                .fill(Theme.dotDegraded)
                                .frame(width: 5, height: 5)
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
                LucideIcon("chevron-right", size: 11)
                    .foregroundStyle(Theme.heading)
                    .opacity(hovered ? 1 : 0.4)
            }
            .padding(.horizontal, 10)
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
}

/// The caps section label above a sheet list's rows ("RUNNING",
/// "PROJECTS", …).
func sheetSectionLabel(_ title: String) -> some View {
    Text(title)
        .font(Theme.Fonts.label)
        .kerning(0.5)
        .foregroundStyle(Theme.heading)
        .padding(.horizontal, 10)
        .padding(.top, 10)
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
struct LoadingSplash: View {
    @State private var lit = false

    var body: some View {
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
}

struct LucideIcon: View {
    let name: String
    var size: CGFloat = 14

    init(_ name: String, size: CGFloat = 14) {
        self.name = name
        self.size = size
    }

    var body: some View {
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
struct SVGIcon: View {
    let name: String
    var size: CGFloat = 14

    var body: some View {
        if let image = Self.template(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// Full-color bundled art (the rail's app icon) — loaded as-is, no
    /// template masking, so its own colors survive.
    @MainActor static func flat(named name: String) -> NSImage? {
        if let hit = cache["flat:\(name)"] { return hit }
        let image = ["png", "svg"].lazy
            .compactMap { ext in
                Bundle.module.resourceURL
                    .map { $0.appendingPathComponent("icons/\(name).\(ext)") }
                    .flatMap { NSImage(contentsOf: $0) }
            }
            .first
        guard let image else { return nil }
        cache["flat:\(name)"] = image
        return image
    }

    // Exposed for non-square art (the sidebar's Houston wordmark).
    @MainActor static func template(named name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        // SVG first, PNG as the fallback (alpha-masked art templates the
        // same way).
        let image = ["svg", "png"].lazy
            .compactMap { ext in
                Bundle.module.resourceURL
                    .map { $0.appendingPathComponent("icons/\(name).\(ext)") }
                    .flatMap { NSImage(contentsOf: $0) }
            }
            .first
        guard let image else { return nil }
        image.isTemplate = true
        cache[name] = image
        return image
    }
}

/// The ONE surface for side chrome: the left sidebar, the right sheet, the
/// workspace panel's module cards and the project top bar. Frosted glass
/// with a 70% `sidebarFill` wash, so the four read as the same faded,
/// subtle color (before this, the bar was solid `sidebarFill`, the cards a
/// lighter solid `menuFill` and the sheet a darker wash of `background`).
/// `flat` is the terminal view's seamless mode: the page behind is the
/// terminal's own background, so the glass gives way to a flat fill.
struct ChromeGlass<S: Shape>: View {
    let shape: S
    var flat = false

    var body: some View {
        if flat {
            shape.fill(Theme.sidebarFill)
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Theme.sidebarFill.opacity(0.7))
            }
        }
    }
}

/// Small square icon control on a row or card.
struct ControlIconButton: View {
    let icon: String
    let help: String
    /// No resting chrome — the glyph sits bare, hover still fills.
    var bare = false
    /// Round background of this size instead of the 20pt rounded square.
    var circleSize: CGFloat? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            // ZStack, not `.background` on the glyph: the chrome fills the
            // fixed frame and the glyph centers in the same frame, so the
            // two can never drift apart.
            ZStack {
                chrome
                LucideIcon(icon, size: circleSize == nil ? 11 : 14)
                    .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
            }
            .frame(width: circleSize ?? 20, height: circleSize ?? 20)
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
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(Theme.controlChip)
                }
                if hovered {
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(Theme.rowHovered)
                }
            }
        }
    }
}
