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
            header.padding(.bottom, 20)
            HStack(spacing: 0) {
                Text("Service").frame(maxWidth: .infinity, alignment: .leading)
                Text("Status").frame(width: 190, alignment: .leading)
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .padding(.bottom, 8)
            Rectangle().fill(Theme.borderSidebar).frame(height: 1)
            ForEach(services) { service in
                row(service)
                Rectangle().fill(Theme.borderSidebar).frame(height: 1)
            }
            HStack(spacing: 8) {
                HoustonButton(title: "Check again") { store.recheck(includeClaude: true) }
                Spacer(minLength: 8)
                HoustonButton(title: "Done", variant: .primary, action: onClose)
            }
            .padding(.top, 20)
        }
        .padding(24)
        .frame(width: 600)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.menuFill))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.borderSidebar, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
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
            VStack(alignment: .leading, spacing: 4) {
                Text("Connections")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(focus.map {
                    store.isInstalled($0) == false
                        ? "\($0.name) isn\u{2019}t installed. Install it to use its models."
                        : "\($0.name) isn\u{2019}t connected. Sign in to use its models."
                } ?? "Install and sign in to the services your chats use.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 12)
            Button(action: onClose) {
                LucideIcon("x", size: 16)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
        }
    }

    private func row(_ service: ServiceID) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                LucideIcon("key", size: 15)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.text.opacity(0.06)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.name)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text)
                    Text(service.unlocks)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            status(service)
                .frame(width: 190, alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, service == focus ? 10 : 0)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(service == focus ? Theme.buttonActiveFill.opacity(0.5) : .clear)
        )
        .help(service.method)
    }

    @ViewBuilder
    private func status(_ service: ServiceID) -> some View {
        if store.isInstalled(service) == false {
            // Nothing to sign in to yet: put the tool on this Mac first.
            HoustonButton(title: "Install") {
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
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 6)
        case false:
            HStack(spacing: 8) {
                HoustonButton(title: "Connect") {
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
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}
