import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// Houston's own consent dialog (2026-09-29), replacing the system alerts
/// for the status bar, notifications, and notifications-denied offers.
/// The system alert put a paragraph of settings.json mechanics in front of
/// a yes/no; this leads with what the user gets, keeps what changes on
/// disk to a one-line footnote, and draws in the app's own dialog grammar
/// (card fill, hairline, soft shadow, accent primary).
struct ConsentCard: View {
    let icon: String
    let title: String
    let message: String
    /// The fine print: what changes on disk and how to undo it. nil = none.
    var footnote: String? = nil
    let primary: String
    let secondary: String
    let onPrimary: () -> Void
    let onSecondary: () -> Void

    @State private var secondaryHovered = false
    @State private var primaryHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The dialog's media tile: 40pt, radius lg, `muted`; the
            // glyph is the brand's info mark.
            LucideIcon(icon, size: 20)
                .foregroundStyle(Theme.brand)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .fill(Theme.muted)
                )

            Text(title)
                .font(Theme.Fonts.dialogTitle)
                .foregroundStyle(Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            Text(message)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.mutedForeground)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            if let footnote {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    LucideIcon("file-cog", size: 12)
                        .foregroundStyle(Theme.subtleForeground)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    Text(footnote)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.subtleForeground)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mutedSurface(radius: Theme.Radius.lg)
                .padding(.top, 16)
            }

            // Plain `Button`s wearing the button recipe, so the Return /
            // Esc shortcuts stay on the controls themselves.
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(action: onSecondary) {
                    Text(secondary)
                        .font(Theme.Fonts.bodyMedium)
                        .lineLimit(1)
                }
                .buttonStyle(HoustonButtonStyle(
                    variant: .outline, size: .regular, hovered: secondaryHovered
                ))
                .onHover { secondaryHovered = $0 }
                .keyboardShortcut(.cancelAction)
                Button(action: onPrimary) {
                    Text(primary)
                        .font(Theme.Fonts.bodyMedium)
                        .lineLimit(1)
                }
                .buttonStyle(HoustonButtonStyle(
                    variant: .primary, size: .regular, hovered: primaryHovered
                ))
                .onHover { primaryHovered = $0 }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 24)
        }
        .padding(24)
        .frame(width: 400)
        .dialogSurface()
    }
}

/// Presents at most one `ConsentCard` over the window on a dim scrim —
/// modal like the alert it replaced: the scrim swallows clicks, so the
/// user answers the card (or Esc) before going on.
struct ConsentLayer<Card: View>: View {
    let isPresented: Bool
    @ViewBuilder let card: () -> Card

    var body: some View {
        ZStack {
            if isPresented {
                Theme.overlay
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .transition(.opacity)
                card()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(Theme.quick, value: isPresented)
    }
}
