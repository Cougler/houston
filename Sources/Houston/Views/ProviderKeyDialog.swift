import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// The provider API-key dialog: shown centered over a scrim (like the
/// capsule dialog) when the user picks "Use an API Key…" / "Sign in to …"
/// for a cloud provider. The browser is already open at the provider's
/// key console; this is where the minted key lands. Replaces an NSAlert.
struct ProviderKeyDialog: View {
    let provider: ChatProvider
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var key = ""
    @FocusState private var fieldFocused: Bool

    private var trimmedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 16) {
            // The dialog's media tile: 40pt, radius lg, `muted`.
            LucideIcon("key", size: 20)
                .foregroundStyle(Theme.foreground)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .fill(Theme.muted)
                )
            VStack(spacing: 6) {
                Text("Sign in to \(provider.name)")
                    .font(Theme.Fonts.dialogTitle)
                    .foregroundStyle(Theme.foreground)
                Text("Your browser is open at \(provider.name)'s console. "
                    + "Sign in there, create an API key, and paste it below. "
                    + "The key stays on this Mac and is handed to the agent "
                    + "only when a \(provider.name) chat runs.")
                    .font(Theme.Fonts.body)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.mutedForeground)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SecureField("API key", text: $key)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.mono)
                .focused($fieldFocused)
                .onSubmit(save)
                .padding(.horizontal, 12)
                .frame(height: Theme.Control.md)
                .fieldSurface(focused: fieldFocused)

            HStack(spacing: 8) {
                LinkButton(title: "Reopen the key console") {
                    ProviderAuthStore.shared.openConsole(provider)
                }
                Spacer(minLength: 4)
                DialogButton(title: "Cancel", action: onCancel)
                HoustonButton(
                    title: "Save Key", variant: .primary, size: .regular,
                    enabled: !trimmedKey.isEmpty, action: save
                )
            }
        }
        .padding(24)
        .frame(width: 420)
        .dialogSurface()
        .onExitCommand(perform: onCancel)
        // One hop past the mount, like every focus claim in Houston — a
        // same-pass claim lands before the field is in the window.
        .onAppear {
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    private func save() {
        let value = trimmedKey
        guard !value.isEmpty else { return }
        onSave(value)
    }
}
