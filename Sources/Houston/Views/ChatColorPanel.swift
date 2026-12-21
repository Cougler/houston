import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

/// The gear's "Accent Color…" card (Figma node 840:118): the app accent
/// (chat bubble + primary buttons) and the text on it. A Background /
/// Text switch, eight preset swatches, a hue bar and a shade bar. The
/// chat itself is the preview: every change lands live.
struct ChatColorPanel: View {
    @ObservedObject var style: ChatStyleStore
    let onClose: () -> Void

    private enum Target { case bubble, text }

    @State private var target: Target = .bubble
    /// 0–1 around the wheel.
    @State private var hue: Double = 0.6
    /// 0 = white, 0.5 = the pure hue, 1 = its darkest.
    @State private var shade: Double = 0.5

    /// How far the shade bar's dark end drops the brightness.
    private static let darkDrop = 0.41

    private static let presets: [UInt32] = [
        0xFF1A1A, 0xFF9500, 0x9DFF00, 0x00F5B0, 0x00C8FF, 0x2563EB, 0xFF00E6, 0xFF0066,
    ]

    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 13) {
                HStack(spacing: 0) {
                    segment("Accent", .bubble)
                    segment("Text", .text)
                }
                .padding(4)
                .background(Capsule().fill(Theme.background))
                .overlay(Capsule().strokeBorder(Theme.buttonStroke.opacity(0.6), lineWidth: 1))

                Button(action: onClose) {
                    LucideIcon("x", size: 16)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Theme.text.opacity(0.05)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close")
            }

            HStack(spacing: 0) {
                ForEach(Array(Self.presets.enumerated()), id: \.offset) { index, hex in
                    if index > 0 { Spacer(minLength: 0) }
                    Button {
                        set(Color(hex: hex))
                        sync()
                    } label: {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
            }

            ColorTrack(
                value: $hue,
                gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
                    Color(hue: $0, saturation: 1, brightness: 1)
                }),
                knob: Color(hue: hue, saturation: 1, brightness: 1)
            ) { set(Self.color(hue: hue, shade: shade)) }

            ColorTrack(
                value: $shade,
                gradient: Gradient(colors: [
                    .white,
                    Color(hue: hue, saturation: 1, brightness: 1),
                    Color(hue: hue, saturation: 1, brightness: 1 - Self.darkDrop),
                ]),
                knob: Self.color(hue: hue, shade: shade)
            ) { set(Self.color(hue: hue, shade: shade)) }

            // Back to the defaults, both colors.
            HStack {
                Spacer(minLength: 0)
                Button {
                    style.reset()
                    sync()
                } label: {
                    HStack(spacing: 4) {
                        LucideIcon("undo-2", size: 17)
                        Text("Revert")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(style.isDefault ? 0.4 : 1)
                .disabled(style.isDefault)
                .help("Back to the default colors")
            }
        }
        .padding(12)
        .frame(width: 260)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusFloat)
                .fill(Theme.menuFill)
                .shadow(color: Theme.floatShadowColor, radius: Theme.floatShadowRadius, x: 0, y: Theme.floatShadowY)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusFloat)
                .strokeBorder(Theme.borderSidebar, lineWidth: 1)
        )
        .onAppear(perform: sync)
    }

    private func segment(_ title: String, _ value: Target) -> some View {
        let selected = target == value
        return Text(title)
            .font(.system(size: 12))
            .foregroundStyle(selected ? Theme.text : Theme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(Capsule().fill(selected ? Theme.menuFill : .clear))
            .overlay(
                Capsule().strokeBorder(
                    selected ? Theme.buttonStroke.opacity(0.6) : .clear, lineWidth: 1
                )
            )
            .contentShape(Capsule())
            .onTapGesture {
                target = value
                sync()
            }
    }

    private func set(_ color: Color) {
        switch target {
        case .bubble: style.setBubble(color)
        case .text: style.setText(color)
        }
    }

    /// Puts the knobs where the target's current color sits.
    private func sync() {
        let color = target == .bubble ? style.bubble : style.text
        guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // A gray has no hue: keep the bar where it was.
        guard s > 0.02 else {
            shade = 0
            return
        }
        hue = Double(h)
        shade = b >= 0.995
            ? Double(s) * 0.5
            : 0.5 + min(1, Double(1 - b) / Self.darkDrop) * 0.5
    }

    private static func color(hue: Double, shade: Double) -> Color {
        shade <= 0.5
            ? Color(hue: hue, saturation: shade * 2, brightness: 1)
            : Color(hue: hue, saturation: 1, brightness: 1 - (shade - 0.5) * 2 * darkDrop)
    }
}

/// A gradient bar with a round knob; drag or click anywhere on it.
private struct ColorTrack: View {
    @Binding var value: Double
    let gradient: Gradient
    let knob: Color
    let onChange: () -> Void

    private static let height: CGFloat = 24
    private static let knobSize: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.width - Self.knobSize - 2, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(
                    LinearGradient(gradient: gradient, startPoint: .leading, endPoint: .trailing)
                )
                Circle()
                    .fill(.white)
                    .overlay(Circle().fill(knob).padding(5))
                    .frame(width: Self.knobSize, height: Self.knobSize)
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 2)
                    .offset(x: 1 + value * travel)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let next = min(max((drag.location.x - Self.knobSize / 2 - 1) / travel, 0), 1)
                    guard next != value else { return }
                    value = next
                    onChange()
                }
            )
        }
        .frame(height: Self.height)
    }
}
