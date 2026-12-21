import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// The MCPs workspace module (2026-12-18): the MCP servers of the chat on
/// screen, as its live Claude process reports them (`mcp_status`), each
/// with a switch that turns it on or off for the project. Without a live
/// Claude chat (a terminal, a new chat, another harness) it lists what
/// `claude mcp list` finds for the project instead. Same rows in both
/// homes: the bar dropdown and the side-panel card.
struct MCPModuleRows: View {
    /// The open chat's session, when it is a running Claude process.
    let session: ChatAgentSession?
    @ObservedObject var store: MCPStatusStore
    let path: String
    let onManage: () -> Void

    var body: some View {
        if let session, session.harness == .claude {
            SessionMCPRows(session: session, store: store, path: path, onManage: onManage)
        } else {
            ProjectMCPRows(store: store, path: path, onManage: onManage)
        }
    }

    /// Display name: claude.ai connectors drop their prefix.
    static func label(_ name: String) -> String {
        name.hasPrefix("claude.ai ") ? String(name.dropFirst(10)) : name
    }

    static func dotColor(_ status: String) -> Color {
        switch status {
        case "connected": Theme.dotActive
        case "needs-auth": Theme.dotDegraded
        case "failed": Theme.closeRed
        default: Theme.dotIdle
        }
    }

    static func statusText(_ status: String) -> String? {
        switch status {
        case "needs-auth": "Sign in"
        case "failed": "Failed"
        case "pending": "Connecting…"
        case "disabled": "Off"
        default: nil
        }
    }
}

/// One server row: status dot, name, a quiet trailing state or action.
private struct MCPRow<Trailing: View>: View {
    let name: String
    let status: String
    var detail: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(MCPModuleRows.dotColor(status))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(MCPModuleRows.label(name))
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(status == "disabled" ? Theme.mutedForeground : Theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let detail {
                    Text(detail)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: Theme.Control.md)
        .help(name)
    }
}

private struct MCPManageRow: View {
    let onManage: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onManage) {
            HStack(spacing: 8) {
                LucideIcon("settings", size: 16)
                Text("Manage MCPs")
                    .font(Theme.Fonts.body)
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
            .padding(.horizontal, 8)
            .frame(height: Theme.Control.sm)
            .background(
                ListRowWash(hovered: hovered)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A sign-in button for a server that needs one.
private struct MCPSignInButton: View {
    @ObservedObject var store: MCPStatusStore
    let name: String
    let path: String
    var after: () -> Void = {}

    var body: some View {
        let busy = store.authInFlight.contains(name)
        HoustonButton(
            title: busy ? "Waiting…" : "Sign in",
            variant: .outline, size: .xs, enabled: !busy
        ) {
            store.login(server: name, path: path)
            after()
        }
    }
}

/// The live session's servers, with on/off switches.
private struct SessionMCPRows: View {
    @ObservedObject var session: ChatAgentSession
    @ObservedObject var store: MCPStatusStore
    let path: String
    let onManage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let servers = session.mcpServers {
                if servers.isEmpty {
                    empty("No MCP servers in this chat")
                }
                ForEach(sorted(servers)) { server in
                    MCPRow(
                        name: server.name,
                        status: server.status,
                        detail: detail(server)
                    ) {
                        if server.status == "needs-auth" {
                            MCPSignInButton(store: store, name: server.name, path: path) {
                                // The sign-in runs outside the chat's
                                // process; ask it again once it's done.
                                Task { @MainActor in
                                    while store.authInFlight.contains(server.name) {
                                        try? await Task.sleep(for: .seconds(1))
                                    }
                                    session.refreshMCP()
                                }
                            }
                        }
                        Toggle("", isOn: Binding(
                            get: { server.status != "disabled" },
                            set: { session.setMCP(server.name, enabled: $0) }
                        ))
                        .toggleStyle(SwitchStyle())
                        .labelsHidden()
                        .help(server.status == "disabled"
                            ? "Turn on for this project"
                            : "Turn off for this project")
                    }
                }
            } else {
                empty("Starting the chat…")
            }
            MCPManageRow(onManage: onManage)
        }
        .onAppear { session.refreshMCP() }
    }

    /// Working ones first, then the ones that need you, then the rest.
    private func sorted(_ servers: [SessionMCP]) -> [SessionMCP] {
        let rank = ["connected": 0, "pending": 1, "needs-auth": 2, "failed": 3, "disabled": 4]
        return servers.sorted {
            let a = rank[$0.status] ?? 5, b = rank[$1.status] ?? 5
            return a != b ? a < b
                : MCPModuleRows.label($0.name).localizedCaseInsensitiveCompare(MCPModuleRows.label($1.name)) == .orderedAscending
        }
    }

    private func detail(_ server: SessionMCP) -> String? {
        if let text = MCPModuleRows.statusText(server.status) { return text }
        if let tools = server.toolCount { return "\(tools) tool\(tools == 1 ? "" : "s")" }
        return nil
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, 8)
            .frame(height: Theme.Control.sm)
    }
}

/// No live chat: what the project's Claude Code would load.
private struct ProjectMCPRows: View {
    @ObservedObject var store: MCPStatusStore
    let path: String
    let onManage: () -> Void

    var body: some View {
        let status = store.statuses[path]
        VStack(alignment: .leading, spacing: 0) {
            let servers = status?.servers ?? []
            if servers.isEmpty {
                Text(status?.checking != false ? "Checking…" : "No MCP servers")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
                    .padding(.horizontal, 8)
                    .frame(height: Theme.Control.sm)
            }
            ForEach(servers) { server in
                let state = Self.status(server.state)
                MCPRow(
                    name: server.name,
                    status: state,
                    detail: MCPModuleRows.statusText(state)
                ) {
                    if state == "needs-auth" {
                        MCPSignInButton(store: store, name: server.name, path: path)
                    }
                }
            }
            MCPManageRow(onManage: onManage)
        }
        .onAppear { store.refreshIfStale(path: path) }
    }

    private static func status(_ state: MCPStatusStore.ServerState) -> String {
        switch state {
        case .connected: "connected"
        case .needsAuth: "needs-auth"
        case .failed: "failed"
        case .unknown: "pending"
        }
    }
}
