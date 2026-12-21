import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

extension Notification.Name {
    /// Open the MCP servers dialog; the object is the project path.
    static let houstonOpenMCPDialog = Notification.Name("houstonOpenMCPDialog")
}

/// The MCP servers dialog (2026-12-14): every server the project's
/// Claude Code knows about, where it is configured, whether it is
/// connected, and the one button that fixes it (Connect = browser
/// sign-in, Reconnect = look again). Opened from the status bar's MCP
/// menu and from the chat's reconnect notice.
struct MCPServersDialog: View {
    @ObservedObject var store: MCPStatusStore
    let path: String
    let onClose: () -> Void

    private var servers: [MCPStatusStore.Server] { store.statuses[path]?.servers ?? [] }
    private var checking: Bool { store.statuses[path]?.checking ?? true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 16)
            tableHeader
            Rectangle().fill(Theme.border).frame(height: 1)
            ScrollView {
                VStack(spacing: 0) {
                    if servers.isEmpty {
                        Text(checking ? "Checking servers…" : "No MCP servers configured.")
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.mutedForeground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 24)
                    }
                    ForEach(servers) { server in
                        row(server)
                        Rectangle().fill(Theme.border).frame(height: 1)
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            footer
                .padding(.top, 16)
        }
        .padding(24)
        .frame(width: 640)
        .dialogSurface()
        .onExitCommand(perform: onClose)
        .onAppear { store.refreshIfStale(path: path, maxAge: 20) }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("MCP servers")
                    .font(Theme.Fonts.dialogTitle)
                    .foregroundStyle(Theme.foreground)
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            // 12pt from the dialog's corner (the dialog pads 24).
            CornerCloseButton(action: onClose)
                .offset(x: 12, y: -12)
        }
    }

    private var tableHeader: some View {
        HStack(spacing: 0) {
            Text("Server").frame(maxWidth: .infinity, alignment: .leading)
            Text("Type").frame(width: 170, alignment: .leading)
            Text("Status").frame(width: 170, alignment: .leading)
        }
        .font(Theme.Fonts.secondaryMedium)
        .foregroundStyle(Theme.mutedForeground)
        .padding(.bottom, 8)
    }

    private func row(_ server: MCPStatusStore.Server) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                // The item's media tile: 32pt, radius sm, `muted`, edged.
                LucideIcon("blocks", size: 16)
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(width: 32, height: 32)
                    .background(SurfaceShape(fill: Theme.muted, radius: Theme.Radius.sm))
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                    if let problem = problem(server) {
                        Text(problem)
                            .font(Theme.Fonts.secondary)
                            .foregroundStyle(Theme.destructive)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Text(server.kind)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
                if !server.scope.isEmpty && server.scope != "Connector" {
                    Badge(title: server.scope)
                }
            }
            .frame(width: 170, alignment: .leading)
            status(server)
                .frame(width: 170, alignment: .leading)
        }
        .padding(.vertical, 12)
    }

    /// The red line under a name, only when something is wrong.
    private func problem(_ server: MCPStatusStore.Server) -> String? {
        switch server.state {
        case .connected, .unknown: nil
        case .needsAuth: store.authFailed.contains(server.name) ? "Couldn\u{2019}t sign in" : nil
        case .failed: store.authFailed.contains(server.name) ? "Couldn\u{2019}t sign in" : "Couldn\u{2019}t connect"
        }
    }

    @ViewBuilder
    private func status(_ server: MCPStatusStore.Server) -> some View {
        if store.authInFlight.contains(server.name) {
            HoustonButton(title: "Connecting…", variant: .outline, enabled: false) {}
        } else {
            switch server.state {
            case .connected:
                LucideIcon("check", size: 16)
                    .foregroundStyle(Theme.mutedForeground)
                    .padding(.leading, 6)
            case .needsAuth:
                HoustonButton(
                    title: store.authFailed.contains(server.name) ? "Reconnect" : "Connect",
                    variant: .outline
                ) {
                    store.login(server: server.name, path: path)
                }
            case .failed:
                HStack(spacing: 8) {
                    HoustonButton(title: "Reconnect", variant: .outline) {
                        // Remote servers that dropped usually just need the
                        // sign-in again; local ones a fresh look.
                        if server.kind == "Web" {
                            store.login(server: server.name, path: path)
                        } else {
                            store.refresh(path: path)
                        }
                    }
                    LucideIcon("triangle-alert", size: 16)
                        .foregroundStyle(Theme.warning)
                        .help(server.detail)
                }
            case .unknown:
                Text(server.detail)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HoustonButton(title: "Manage connectors", variant: .outline, size: .regular) {
                Actions.openExternal("https://claude.ai/settings/connectors")
            }
            HoustonButton(
                title: checking ? "Reloading…" : "Reload servers",
                variant: .outline, size: .regular, enabled: !checking
            ) {
                store.refresh(path: path)
            }
            Spacer(minLength: 8)
            HoustonButton(title: "Done", variant: .primary, size: .regular, action: onClose)
        }
    }
}

