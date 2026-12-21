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
                .padding(.bottom, 20)
            tableHeader
            Rectangle().fill(Theme.borderSidebar).frame(height: 1)
            ScrollView {
                VStack(spacing: 0) {
                    if servers.isEmpty {
                        Text(checking ? "Checking servers…" : "No MCP servers configured.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 22)
                    }
                    ForEach(servers) { server in
                        row(server)
                        Rectangle().fill(Theme.borderSidebar).frame(height: 1)
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            footer
                .padding(.top, 20)
        }
        .padding(24)
        .frame(width: 640)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.menuFill))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.borderSidebar, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
        .onExitCommand(perform: onClose)
        .onAppear { store.refreshIfStale(path: path, maxAge: 20) }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MCP servers")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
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

    private var tableHeader: some View {
        HStack(spacing: 0) {
            Text("Server").frame(maxWidth: .infinity, alignment: .leading)
            Text("Type").frame(width: 170, alignment: .leading)
            Text("Status").frame(width: 170, alignment: .leading)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
        .padding(.bottom, 8)
    }

    private func row(_ server: MCPStatusStore.Server) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                LucideIcon("blocks", size: 15)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.text.opacity(0.06)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if let problem = problem(server) {
                        Text(problem)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textDanger)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Text(server.kind)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                if !server.scope.isEmpty && server.scope != "Connector" {
                    Text(server.scope)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(Theme.text.opacity(0.08)))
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
            HoustonButton(title: "Connecting…", enabled: false) {}
        } else {
            switch server.state {
            case .connected:
                LucideIcon("check", size: 16)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.leading, 6)
            case .needsAuth:
                HoustonButton(title: store.authFailed.contains(server.name) ? "Reconnect" : "Connect") {
                    store.login(server: server.name, path: path)
                }
            case .failed:
                HStack(spacing: 8) {
                    HoustonButton(title: "Reconnect") {
                        // Remote servers that dropped usually just need the
                        // sign-in again; local ones a fresh look.
                        if server.kind == "Web" {
                            store.login(server: server.name, path: path)
                        } else {
                            store.refresh(path: path)
                        }
                    }
                    LucideIcon("triangle-alert", size: 15)
                        .foregroundStyle(Theme.textWarning)
                        .help(server.detail)
                }
            case .unknown:
                Text(server.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HoustonButton(title: "Manage connectors") {
                Actions.openExternal("https://claude.ai/settings/connectors")
            }
            HoustonButton(title: checking ? "Reloading…" : "Reload servers", enabled: !checking) {
                store.refresh(path: path)
            }
            Spacer(minLength: 8)
            HoustonButton(title: "Done", variant: .primary, action: onClose)
        }
    }
}
