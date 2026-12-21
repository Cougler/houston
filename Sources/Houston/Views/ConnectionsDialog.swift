import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// The Connections dialog (2026-12-14): every service the chat models
/// run through, whether Houston is signed in to it, and the one button
/// that signs in. Opens by itself when a chat tries a model whose
/// service is signed out, and from the model menu.
struct ConnectionsDialog: View {
    @ObservedObject var store: ConnectionStore
    @ObservedObject private var auth = ProviderAuthStore.shared
    @ObservedObject private var claude = ClaudeAuthStore.shared
    let project: String
    /// The service that prompted this; listed first and tinted.
    let focus: ServiceID?
    let onClose: () -> Void

    private var services: [ServiceID] {
        var all = ServiceID.allCases
        if let focus, let index = all.firstIndex(of: focus) {
            all.remove(at: index)
            all.insert(focus, at: 0)
        }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 16)
            HStack(spacing: 0) {
                Text("Service").frame(maxWidth: .infinity, alignment: .leading)
                Text("Status").frame(width: 190, alignment: .leading)
            }
            .font(Theme.Fonts.secondaryMedium)
            .foregroundStyle(Theme.mutedForeground)
            .padding(.bottom, 8)
            Rectangle().fill(Theme.border).frame(height: 1)
            ForEach(services) { service in
                row(service)
                Rectangle().fill(Theme.border).frame(height: 1)
            }
            HStack(spacing: 8) {
                HoustonButton(title: "Check again", variant: .outline, size: .regular) {
                    store.recheck(includeClaude: true)
                }
                Spacer(minLength: 8)
                HoustonButton(title: "Done", variant: .primary, size: .regular, action: onClose)
            }
            .padding(.top, 16)
        }
        .padding(24)
        .frame(width: 600)
        .dialogSurface()
        .onExitCommand(perform: onClose)
        // The CLIs write their credentials when the user finishes in the
        // browser or the terminal; nothing announces it, so look.
        .task {
            var round = 0
            while !Task.isCancelled {
                store.recheck()
                // The tool lookups cost a shell each: every few rounds.
                if round % 3 == 0 { store.probeInstalled() }
                round += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
        // The service that prompted this is now signed in: carry on.
        .onChange(of: store.tick) { _, _ in
            if let focus, store.connected(focus) == true { onClose() }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connections")
                    .font(Theme.Fonts.dialogTitle)
                    .foregroundStyle(Theme.foreground)
                Text(focus.map {
                    store.isInstalled($0) == false
                        ? "\($0.name) isn\u{2019}t installed. Install it to use its models."
                        : "\($0.name) isn\u{2019}t connected. Sign in to use its models."
                } ?? "Install and sign in to the services your chats use.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 12)
            // 12pt from the dialog's corner (the dialog pads 24).
            CornerCloseButton(action: onClose)
                .offset(x: 12, y: -12)
        }
    }

    private func row(_ service: ServiceID) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                // The item's media tile: 32pt, radius sm, `muted`, edged.
                LucideIcon("key", size: 16)
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(width: 32, height: 32)
                    .background(SurfaceShape(fill: Theme.muted, radius: Theme.Radius.sm))
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.name)
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.foreground)
                    Text(service.unlocks)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            status(service)
                .frame(width: 190, alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, service == focus ? 12 : 0)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(service == focus ? Theme.accent : .clear)
        )
        .help(service.method)
    }

    @ViewBuilder
    private func status(_ service: ServiceID) -> some View {
        if store.isInstalled(service) == false {
            // Nothing to sign in to yet: put the tool on this Mac first.
            HoustonButton(title: "Install", variant: .outline) {
                store.install(service, project: project)
                onClose()
            }
            .help(store.installCommand(for: service) ?? "")
        } else {
            signInStatus(service)
        }
    }

    @ViewBuilder
    private func signInStatus(_ service: ServiceID) -> some View {
        switch store.connected(service) {
        case true:
            LucideIcon("check", size: 16)
                .foregroundStyle(Theme.mutedForeground)
                .padding(.leading, 6)
        case false:
            HStack(spacing: 8) {
                HoustonButton(title: "Connect", variant: .outline) {
                    store.connect(service, project: project)
                    // A terminal sign-in switches the app to the terminal;
                    // the dialog would cover it.
                    if service.usesTerminal { onClose() }
                }
                if service == .gemini {
                    HoustonButton(title: "API key", variant: .ghost) {
                        auth.beginSignIn(ChatProvider.gemini)
                        onClose()
                    }
                }
            }
        case nil:
            Text("Checking…")
                .font(Theme.Fonts.secondary)
                .foregroundStyle(Theme.mutedForeground)
        }
    }
}

