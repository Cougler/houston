import AppKit
import SwiftUI

// The Super DS paradigm's surface recipes (`~/Apps/Super DS/paradigm.md`
// §3 Elevation, §4.3–4.5), as modifiers. A component picks the ROLE it
// plays (in-flow card, floating layer, modal, field) and takes that
// role's fill, edge, radius and shadow from here, never its own.

// MARK: - Elevation

extension View {
    /// The paradigm's shadow for a layer. Put it on the surface's
    /// BACKGROUND SHAPE (`.background(shape.fill(…).elevation(.md))`), not
    /// on the content: a shadow on content draws under every glyph.
    /// SwiftUI has no spread, and `radius` is half a CSS blur.
    @ViewBuilder
    public func elevation(_ level: Theme.Elevation) -> some View {
        switch level {
        case .xs:
            shadow(color: .black.opacity(0.05), radius: 1, x: 0, y: 1)
        case .sm:
            shadow(color: .black.opacity(0.10), radius: 1.5, x: 0, y: 1)
                .shadow(color: .black.opacity(0.06), radius: 1, x: 0, y: 1)
        case .md:
            shadow(color: .black.opacity(0.10), radius: 3, x: 0, y: 4)
                .shadow(color: .black.opacity(0.06), radius: 2, x: 0, y: 2)
        case .lg:
            shadow(color: .black.opacity(0.10), radius: 7.5, x: 0, y: 10)
                .shadow(color: .black.opacity(0.06), radius: 3, x: 0, y: 4)
        case .xl:
            shadow(color: .black.opacity(0.10), radius: 12.5, x: 0, y: 20)
                .shadow(color: .black.opacity(0.06), radius: 5, x: 0, y: 8)
        }
    }
}

// MARK: - Surfaces

/// A filled, edged, shadowed rounded rect: the body of every surface
/// recipe below. Use it directly as a `.background` when a modifier
/// doesn't fit.
public struct SurfaceShape: View {
    public var fill: Color
    public var stroke: Color? = Theme.border
    public var radius: CGFloat
    public var elevation: Theme.Elevation? = nil

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let elevation {
                shape.fill(fill).elevation(elevation)
            } else {
                shape.fill(fill)
            }
        }
        .overlay {
            if let stroke {
                shape.strokeBorder(stroke, lineWidth: 1)
            }
        }
    }

    public init(fill: Color, stroke: Color? = Theme.border, radius: CGFloat, elevation: Theme.Elevation? = nil) {
        self.fill = fill
        self.stroke = stroke
        self.radius = radius
        self.elevation = elevation
    }
}

extension View {
    /// An in-flow CARD: `card` fill, 1pt `border`, `sm` shadow. `xl`
    /// radius for a full card (24pt padding), `lg` for a small card
    /// (16pt padding). `flat` drops the shadow: tool calls, alerts,
    /// settings groups and other in-flow surfaces that are edged only.
    public func cardSurface(radius: CGFloat = Theme.Radius.xl, flat: Bool = false) -> some View {
        background(SurfaceShape(
            fill: Theme.card, radius: radius, elevation: flat ? nil : .sm
        ))
    }

    /// A quiet inset section inside a panel or another card: `muted`
    /// wash, no border, no shadow.
    public func mutedSurface(radius: CGFloat = Theme.Radius.lg) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Theme.attachedWellFill)
        )
    }

    /// A FLOATING layer anchored to a trigger (menu, flyout, popover,
    /// hover card, floating toolbar): `popover` fill, 1pt `border`, `lg`
    /// radius, `md` shadow.
    public func floatingSurface(radius: CGFloat = Theme.Radius.lg) -> some View {
        background(SurfaceShape(fill: Theme.popover, radius: radius, elevation: .md))
    }

    /// A TOAST: the floating surface one layer up (`lg` shadow).
    public func toastSurface() -> some View {
        background(SurfaceShape(fill: Theme.popover, radius: Theme.Radius.lg, elevation: .lg))
    }

    /// A MODAL layer (dialog, command palette, inspector panel):
    /// `background` fill, 1pt `border`, `xl` radius, `xl` shadow.
    public func dialogSurface(radius: CGFloat = Theme.Radius.xl) -> some View {
        background(SurfaceShape(fill: Theme.background, radius: radius, elevation: .xl))
    }

    /// The FIELD box (text field, select trigger, the composer):
    /// `fieldBg` fill, 1pt `input` edge, `xs` shadow. The edge turns
    /// `ring` with the focus halo while `focused`, and `destructive`
    /// while `invalid`.
    public func fieldSurface(
        radius: CGFloat = Theme.Radius.md, focused: Bool = false,
        invalid: Bool = false, hovered: Bool = false, fill: Color = Theme.fieldBg
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let edge = invalid ? Theme.destructive
            : focused ? Theme.ring
            : hovered ? Theme.fieldBorderHover : Theme.input
        return background(shape.fill(fill).elevation(.xs))
            .overlay(shape.strokeBorder(edge, lineWidth: 1))
            .focusRing(focused, radius: radius, invalid: invalid)
    }

    /// THE focus ring: a 1pt `ring` edge plus a 4pt halo of `ring` at
    /// 35% (`destructive` at 30% when invalid). Drawn outside the
    /// control, so it never changes layout.
    public func focusRing(_ active: Bool, radius: CGFloat = Theme.Radius.md, invalid: Bool = false) -> some View {
        overlay {
            if active {
                let tone = invalid ? Theme.destructive : Theme.ring
                ZStack {
                    RoundedRectangle(cornerRadius: radius + 2, style: .continuous)
                        .strokeBorder(tone.opacity(invalid ? 0.30 : 0.35), lineWidth: 4)
                        .padding(-4)
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(tone, lineWidth: 1)
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// The 3pt inset accent bar on a surface's leading edge: alerts, and
    /// tool calls that need approval or failed. It follows the surface's own corners.
    public func accentBar(_ tone: Color = Theme.brand, radius: CGFloat = Theme.Radius.lg) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tone)
                .mask(alignment: .leading) { Rectangle().frame(width: 3) }
                .allowsHitTesting(false)
        }
    }

    /// An uppercase section label: 11pt semibold, +0.05em, on the muted
    /// text colour. Pass the string already uppercased or not; this
    /// uppercases it.
    public func sectionLabelStyle() -> some View {
        font(Theme.Fonts.label)
            .kerning(Theme.Fonts.labelKerning)
            .textCase(.uppercase)
            .foregroundStyle(Theme.subtleForeground)
    }
}

// MARK: - Small display

/// A BADGE: a pill with 12pt medium text (padding 2 / 8).
public struct Badge: View {
    public enum Variant { case primary, secondary, destructive, outline, ghost }

    public let title: String
    public var variant: Variant = .secondary
    public var icon: String? = nil

    public var body: some View {
        HStack(spacing: 4) {
            if let icon {
                LucideIcon(icon, size: 12)
            }
            Text(title)
                .font(Theme.Fonts.secondaryMedium)
                .lineLimit(1)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(fill))
        .overlay {
            if variant == .outline {
                Capsule().strokeBorder(Theme.border, lineWidth: 1)
            }
        }
    }

    private var ink: Color {
        switch variant {
        case .primary: Theme.primaryForeground
        case .destructive: .white
        case .secondary, .outline: Theme.foreground
        case .ghost: Theme.mutedForeground
        }
    }

    private var fill: Color {
        switch variant {
        case .primary: Theme.primary
        case .destructive: Theme.destructiveSolid
        case .secondary: Theme.secondary
        case .outline, .ghost: .clear
        }
    }

    public init(title: String, variant: Variant = .secondary, icon: String? = nil) {
        self.title = title
        self.variant = variant
        self.icon = icon
    }
}

/// A status CHIP tinted in its tone: the tone at 14% behind the tone's
/// text-grade colour. For states (connected, failed, pending).
public struct TintChip: View {
    public let title: String
    public var tone: Color
    public var ink: Color? = nil

    public var body: some View {
        Text(title)
            .font(Theme.Fonts.secondaryMedium)
            .lineLimit(1)
            .foregroundStyle(ink ?? tone)
            .padding(.horizontal, 10)
            .frame(height: Theme.Control.xs)
            .background(Capsule().fill(tone.opacity(0.14)))
    }

    public init(title: String, tone: Color, ink: Color? = nil) {
        self.title = title
        self.tone = tone
        self.ink = ink
    }
}

/// A KEYCAP: 20pt tall, `muted` fill, 1pt border with a 2pt bottom edge.
public struct Kbd: View {
    public let key: String

    public var body: some View {
        Text(key)
            .font(Theme.Fonts.secondaryMedium)
            .foregroundStyle(Theme.subtleForeground)
            .padding(.horizontal, 4)
            .frame(minWidth: 20, minHeight: 20)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .fill(Theme.muted)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .fill(Theme.border)
                    .mask(alignment: .bottom) { Rectangle().frame(height: 2) }
            }
    }

    public init(_ key: String) {
        self.key = key
    }
}

/// A count BUBBLE: 16pt tall pill, 10pt semibold tabular digits.
public struct CountBubble: View {
    public let count: Int
    public var fill: Color = Theme.primary
    public var ink: Color = Theme.primaryForeground

    public var body: some View {
        Text("\(count)")
            .font(Theme.Fonts.count)
            .monospacedDigit()
            .foregroundStyle(ink)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(fill))
    }

    public init(count: Int, fill: Color = Theme.primary, ink: Color = Theme.primaryForeground) {
        self.count = count
        self.fill = fill
        self.ink = ink
    }
}

/// THE switch: a 32×20 pill, 16pt knob. Off is a `controlBorder` track
/// with a white knob; on is a solid `primary` track with a
/// `primaryForeground` knob. `Toggle(…).toggleStyle(SwitchStyle())`.
public struct SwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    public func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.primary : Theme.controlBorder)
                    .frame(width: 32, height: 20)
                Circle()
                    .fill(configuration.isOn ? Theme.primaryForeground : Color.white)
                    .elevation(.sm)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            // 24pt minimum pointer target around the 20pt visual.
            .frame(minHeight: Theme.Control.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .animation(Theme.quick, value: configuration.isOn)
    }

    public init() {}
}

/// THE checkbox, drawn (display only: the row or card around it is the
/// button): 16pt, radius 4, a 1pt `controlBorder` edge on the field fill;
/// checked is a solid `primary` fill with a 12pt `primaryForeground`
/// tick.
public struct Checkbox: View {
    public let checked: Bool
    public var hovered = false

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.checkbox, style: .continuous)
        ZStack {
            if checked {
                shape.fill(Theme.primary)
                LucideIcon("check", size: 12)
                    .foregroundStyle(Theme.primaryForeground)
            } else {
                shape.fill(Theme.fieldBg)
                shape.strokeBorder(
                    hovered ? Theme.foreground : Theme.controlBorder, lineWidth: 1
                )
            }
        }
        .frame(width: 16, height: 16)
    }

    public init(checked: Bool, hovered: Bool = false) {
        self.checked = checked
        self.hovered = hovered
    }
}

/// A choice row on that checkbox: the box, 8, a 14pt label. The whole
/// row toggles, in a 24pt target. `Toggle(…).toggleStyle(CheckboxStyle())`.
public struct CheckboxStyle: ToggleStyle {
    public func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                Checkbox(checked: configuration.isOn)
                configuration.label
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
            }
            .frame(minHeight: Theme.Control.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    public init() {}
}

/// A dialog's or popover's corner close: 28 square, radius sm, a 14pt
/// muted glyph, `hoverBg` under the pointer. Sits 12 from the corner.
public struct CornerCloseButton: View {
    public let action: () -> Void
    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            LucideIcon("x", size: 14)
                .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(hovered ? Theme.hoverBg : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Close")
    }

    public init(action: @escaping () -> Void) {
        self.action = action
    }
}
