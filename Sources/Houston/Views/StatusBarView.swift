import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// The native status strip under the terminal, shown only while an agent
/// session runs. Left-justified status cluster — model (a menu — picking one
/// runs `/model` in the session), context, MCP health, peak/off-peak hours,
/// account rate-limit meters. The chart toggle collapses the cluster down to
/// the model. Mission controls live up in the header. Fed by
/// `StatusLineFeed` instead of an in-terminal status line.
struct StatusBarView: View {
    /// Nil until a claude session has produced a feed payload.
    let snapshot: StatusLineSnapshot?
    /// Collapse everything but the model (and the mission buttons).
    @Binding var collapsed: Bool
    /// MCP health for this project, when a check has run.
    let mcp: MCPStatusStore.Status?
    /// Server names whose OAuth flow is currently open in the browser.
    let mcpAuthInFlight: Set<String>
    /// Called with the `/model` argument when the user picks a model.
    let onSelectModel: (String) -> Void
    /// Called with the `/effort` argument when the user picks an effort
    /// level (Claude sessions only — Codex has no in-session command).
    let onSelectEffort: (String) -> Void
    /// Types `/mcp` into the session — manual reconnects live there.
    let onManageMCP: () -> Void
    /// Opens the MCP servers dialog.
    var onOpenMCPDialog: () -> Void = {}
    let onRefreshMCP: () -> Void
    /// Run `claude mcp login/logout <name>` for a server.
    let onAuthenticateMCP: (String) -> Void
    let onLogoutMCP: (String) -> Void
    /// Item keys the settings menu has switched off ("model", "context",
    /// "cost", "mcp", "peak", "limits").
    var hiddenItems: Set<String> = []
    /// Without a session the bar keeps its place but shows nothing — the
    /// layout never jumps when a session starts.
    var sessionRunning = false
    /// The running harness — its model catalog fills the switcher.
    var agent: CodingAgent? = nil
    /// The project the bar belongs to — where "Sign in again" opens the
    /// login terminal.
    var projectPath: String? = nil
    /// The context meter's account-limits popover.
    @State private var showLimits = false
    /// The bar's trigger under the pointer ("model", "context", "mcp").
    @State private var hoveredTrigger: String?
    @ObservedObject private var claudeAuth = ClaudeAuthStore.shared

    /// The CLI reports signed out: a pill with the way back in, shown
    /// whether or not a session is running — a signed-out CLI is why the
    /// next one won't start.
    private var signedOutPill: some View {
        Button {
            claudeAuth.signIn(project: projectPath ?? NSHomeDirectory())
        } label: {
            // A tint chip: 24pt pill, the warning tone at 14% behind its
            // text-grade ink.
            HStack(spacing: 4) {
                LucideIcon("key", size: 12)
                Text("Claude signed out · Sign in again")
                    .font(Theme.Fonts.secondaryMedium)
            }
            .foregroundStyle(Theme.textWarning)
            .padding(.horizontal, 10)
            .frame(height: Theme.Control.xs)
            .background(Capsule().fill(Theme.warning.opacity(0.14)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("The Claude CLI isn't signed in. Opens the project's terminal and runs claude /login.")
    }

    /// The running harness's model catalog (see `CodingAgent.modelOptions`).
    private var models: [(label: String, arg: String)] {
        agent?.modelOptions ?? []
    }

    private func shows(_ key: String) -> Bool { !hiddenItems.contains(key) }

    var body: some View {
        GeometryReader { geo in
            // Tight windows drop the detail text (tokens, countdown); the
            // tooltips keep it one hover away.
            let compact = geo.size.width < 620
            HStack(spacing: 0) {
                if claudeAuth.loggedIn == false {
                    signedOutPill
                    Spacer(minLength: 12)
                }
                if !sessionRunning {
                    Spacer(minLength: 0)
                } else if collapsed {
                    if shows("model"), !models.isEmpty {
                        modelMenu
                    }
                    Spacer(minLength: 0)
                } else {
                    // Model + context travel as one group, as do the meters;
                    // flexible gaps spread the groups across the window.
                    if (shows("model") && !models.isEmpty)
                        || (shows("context") && snapshot?.usedFraction != nil) {
                        HStack(spacing: 14) {
                            if shows("model"), !models.isEmpty {
                                modelMenu
                            }
                            if shows("context"), let snapshot,
                               let fraction = snapshot.usedFraction {
                                contextDropdown(fraction, compact: compact, meters: snapshot.meters)
                            }
                            if shows("cost"), let cost = snapshot?.costUSD {
                                costReadout(cost)
                            }
                        }
                    }
                    if shows("mcp") {
                        Spacer(minLength: 12)
                        mcpMenu
                    }
                    if shows("peak") {
                        Spacer(minLength: 12)
                        PeakHoursPill(compact: compact)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .lineLimit(1)
        .padding(.leading, 24)
        .padding(.trailing, 24)
        .frame(height: 26)
        .padding(.bottom, 4)
    }

    /// The live model's own account meters — the per-model weekly caps
    /// (e.g. Fable's) whose label appears in the reported model name.
    /// Session and all-models stay in the context dropdown; this is the
    /// "how much of THIS model do I have left" readout, next to the
    /// control that switches away from it.
    private var currentModelMeters: [StatusLineSnapshot.Meter] {
        guard let snapshot else { return [] }
        return snapshot.meters.filter { meter in
            !["five_hour", "seven_day"].contains(meter.key)
                && snapshot.modelName.localizedCaseInsensitiveContains(meter.label)
        }
    }

    private var modelMenu: some View {
        DropdownMenu {
            // A disabled item: a readout row above the switch targets.
            for meter in currentModelMeters {
                .item("\(meter.label) limit · \(Int(meter.pct))% used", enabled: false) {}
            }
            if !currentModelMeters.isEmpty { .separator }
            for model in models {
                .item(model.label) { onSelectModel(model.arg) }
            }
            // Claude's `/effort` switches the running session's reasoning
            // effort; other harnesses have no equivalent command.
            if agent == .claude {
                .separator
                .submenu("Effort") {
                    for level in [
                        ("Auto", "auto"), ("Low", "low"), ("Medium", "medium"),
                        ("High", "high"), ("XHigh", "xhigh"), ("Max", "max"),
                    ] {
                        .item(level.0) { onSelectEffort(level.1) }
                    }
                }
                .separator
                // Always reachable: an expired login shows up as a failed
                // turn, and the fix is one click, not a hunt for /login.
                .item("Sign in to Claude again…") {
                    claudeAuth.signIn(project: projectPath ?? NSHomeDirectory())
                }
            }
        } label: { open in
            HStack(spacing: 4) {
                // Claude's feed reports the live model; other harnesses
                // publish nothing, so the menu is just "Model".
                Text(snapshot?.modelName ?? "Model")
                    .font(Theme.Fonts.secondaryMedium)
                    .foregroundStyle(Theme.foreground)
                LucideIcon("chevron-down", size: 12)
                    .foregroundStyle(Theme.mutedForeground)
            }
            .modifier(StatusBarTrigger(hovered: hoveredTrigger == "model" || open))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hoveredTrigger = $0 ? "model" : (hoveredTrigger == "model" ? nil : hoveredTrigger) }
        .padding(.horizontal, -StatusBarTrigger.gutter)
        .help("Switch this session's model")
    }

    /// What this session's tokens would have cost at API prices — Claude's
    /// own running total from the feed payload.
    private func costReadout(_ cost: Double) -> some View {
        Text(cost < 0.01 ? "<$0.01" : String(format: "$%.2f", cost))
            .font(Theme.Fonts.secondary)
            .monospacedDigit()
            .foregroundStyle(Theme.mutedForeground)
            .help("Session cost so far (API-equivalent)")
    }

    /// The context meter, doubling as the dropdown for the account limit
    /// meters (Session / All models / per-model) — they live in this popover
    /// now, not on the bar.
    private func contextDropdown(
        _ fraction: Double,
        compact: Bool,
        meters: [StatusLineSnapshot.Meter]
    ) -> some View {
        Button {
            showLimits.toggle()
        } label: {
            HStack(spacing: 6) {
                ContextBar(
                    pct: fraction,
                    color: Theme.Context.color(for: fraction),
                    trackWidth: compact ? 56 : 84,
                    trackHeight: 4
                )
                Text(compact
                    ? "\(Int((fraction * 100).rounded()))%"
                    : contextLabel(fraction))
                    .font(Theme.Fonts.secondary)
                    .monospacedDigit()
                    .foregroundStyle(Theme.mutedForeground)
                if shows("limits") {
                    LucideIcon("chevron-down", size: 12)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            .modifier(StatusBarTrigger(
                hovered: (hoveredTrigger == "context" && shows("limits")) || showLimits
            ))
        }
        .buttonStyle(.plain)
        .onHover { hoveredTrigger = $0 ? "context" : (hoveredTrigger == "context" ? nil : hoveredTrigger) }
        .padding(.horizontal, -StatusBarTrigger.gutter)
        .disabled(!shows("limits"))
        .help(compact
            ? "\(contextLabel(fraction)) of the context window used"
            : "Context window used — click for account limits")
        .popover(isPresented: $showLimits, arrowEdge: .bottom) {
            // The popover recipe: padding 16, a 14pt medium title.
            VStack(alignment: .leading, spacing: 12) {
                Text("Account Limits")
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.foreground)
                if meters.isEmpty {
                    // Claude's payload carries rate_limits only once it has
                    // them — a fresh session shows this until its next
                    // response.
                    Text("No limit data from this session yet.")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.mutedForeground)
                }
                ForEach(meters, id: \.key) { meter in
                    HStack(spacing: 8) {
                        Text(meter.label)
                            .font(Theme.Fonts.secondaryMedium)
                            .foregroundStyle(Theme.foreground)
                            .frame(width: 80, alignment: .leading)
                        ContextBar(
                            pct: meter.pct / 100,
                            color: Self.meterColor(meter.pct),
                            trackWidth: 90,
                            trackHeight: 4
                        )
                        Text("\(Int(meter.pct))%")
                            .font(Theme.Fonts.secondary)
                            .monospacedDigit()
                            .foregroundStyle(Theme.mutedForeground)
                            .frame(width: 32, alignment: .trailing)
                    }
                    .help("\(meter.label) rate limit used")
                }
            }
            .padding(16)
        }
    }

    // MARK: - MCP

    private var mcpMenu: some View {
        DropdownMenu {
            if let mcp, !mcp.servers.isEmpty {
                for server in mcp.servers {
                    mcpServerItem(server)
                }
                .separator
            } else if mcp?.checking == true {
                .item("Checking servers…", enabled: false) {}
                .separator
            } else if mcp != nil {
                .item("No MCP servers configured", enabled: false) {}
                .separator
            }
            .item("MCP Servers…") { onOpenMCPDialog() }
            .item("Manage in Session (/mcp)") { onManageMCP() }
            .item(
                mcp?.checking == true ? "Checking…" : "Refresh Status",
                enabled: mcp?.checking != true
            ) {
                onRefreshMCP()
            }
        } label: { open in
            HStack(spacing: 6) {
                Circle()
                    .fill(mcpDotColor)
                    .frame(width: 8, height: 8)
                Text("MCP")
                    .font(Theme.Fonts.secondaryMedium)
                    .foregroundStyle(Theme.mutedForeground)
                LucideIcon("chevron-down", size: 12)
                    .foregroundStyle(Theme.mutedForeground)
            }
            .modifier(StatusBarTrigger(hovered: hoveredTrigger == "mcp" || open))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hoveredTrigger = $0 ? "mcp" : (hoveredTrigger == "mcp" ? nil : hoveredTrigger) }
        .padding(.horizontal, -StatusBarTrigger.gutter)
        .help(mcpHelp)
    }

    /// One server row: needs-auth rows authenticate in one click (browser
    /// OAuth via `claude mcp login`), connected rows tuck Log Out behind a
    /// submenu so it can't be hit by accident, failed rows open /mcp, the
    /// only place a manual reconnect exists.
    @MenuBuilder
    private func mcpServerItem(_ server: MCPStatusStore.Server) -> [MenuEntry] {
        switch server.state {
        case .needsAuth:
            if mcpAuthInFlight.contains(server.name) {
                .item("⚠ \(server.name): authenticating…", enabled: false) {}
            } else {
                .item(
                    "⚠ \(server.name): Authenticate",
                    subtitle: "Opens the browser sign-in"
                ) {
                    onAuthenticateMCP(server.name)
                }
            }
        case .connected:
            .submenu("✓ \(server.name)") {
                .item("Log Out") { onLogoutMCP(server.name) }
            }
        case .failed:
            // The detail is the error text: this row is the only place
            // it shows.
            .item(
                "✗ \(server.name): Open /mcp",
                subtitle: server.detail.isEmpty ? nil : server.detail
            ) { onManageMCP() }
        case .unknown:
            .item(
                "· \(server.name)",
                subtitle: server.detail.isEmpty ? nil : server.detail
            ) { onManageMCP() }
        }
    }

    private var mcpDotColor: Color {
        guard let mcp, !mcp.checking || !mcp.servers.isEmpty else { return Theme.dotShell }
        if mcp.servers.isEmpty { return Theme.dotShell }
        if mcp.servers.contains(where: { $0.state == .failed }) { return Theme.destructive }
        if mcp.servers.contains(where: { $0.state == .needsAuth }) { return Theme.warning }
        if mcp.servers.allSatisfy({ $0.state == .connected }) { return Theme.success }
        return Theme.dotShell
    }

    private var mcpHelp: String {
        guard let mcp, !mcp.servers.isEmpty else { return "MCP servers" }
        let auth = mcp.servers.filter { $0.state == .needsAuth }.count
        let failed = mcp.servers.filter { $0.state == .failed }.count
        if auth == 0, failed == 0 { return "All MCP servers connected" }
        var parts: [String] = []
        if failed > 0 { parts.append("\(failed) failed") }
        if auth > 0 { parts.append("\(auth) need authentication") }
        return "MCP: " + parts.joined(separator: ", ")
    }

    private static func mcpSymbol(_ state: MCPStatusStore.ServerState) -> String {
        switch state {
        case .connected: "✓"
        case .needsAuth: "⚠"
        case .failed: "✗"
        case .unknown: "·"
        }
    }

    private func contextLabel(_ fraction: Double) -> String {
        let pct = "\(Int((fraction * 100).rounded()))%"
        guard let used = snapshot?.usedTokens, let window = snapshot?.windowSize else {
            return pct
        }
        return "\(formatTokens(used)) / \(formatTokens(window)) · \(pct)"
    }

    /// Rate limits run hotter than context before they hurt — green until
    /// 60%, orange until 85%.
    private static func meterColor(_ pct: Double) -> Color {
        if pct >= 85 { return Theme.destructive }
        if pct >= 60 { return Theme.warning }
        return Theme.success
    }
}

/// A status-bar trigger's label as a ghost xs control: 24pt tall, radius
/// sm, the hover wash under the pointer (or while its popover is open).
/// The caller pulls the control back out by `gutter` on each side, so the
/// label stays on the bar's own margins and only the wash overhangs.
private struct StatusBarTrigger: ViewModifier {
    static let gutter: CGFloat = 8
    let hovered: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Self.gutter)
            .frame(height: Theme.Control.xs)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .fill(hovered ? Theme.rowHovered : .clear)
            )
            .contentShape(Rectangle())
    }
}

/// Peak / off-peak indicator, ported from the user's original statusline
/// script: peak is 09:00–18:00 local, with a countdown to the transition.
/// Wall-clock derived — the statusline payload carries no peak-hours data —
/// so a timeline keeps the countdown honest while the bar sits idle.
private struct PeakHoursPill: View {
    var compact: Bool = false
    private static let peakStart = 9
    private static let peakEnd = 18

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let info = Self.info(at: timeline.date)
            // The chip recipe: 24pt pill, 12pt medium, raised with an edge.
            HStack(spacing: 4) {
                Text(info.icon)
                    .font(Theme.Fonts.meta)
                Text(info.label)
                    .font(Theme.Fonts.secondaryMedium)
                    .foregroundStyle(Theme.foreground)
                if !compact {
                    Text("· \(info.message)")
                        .font(Theme.Fonts.secondary)
                        .monospacedDigit()
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.Control.xs)
            .background(Capsule().fill(Theme.raisedBg))
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            .help(
                (compact ? "\(info.message.capitalized) — p" : "P")
                + "eak hours are \(Self.peakStart):00–\(Self.peakEnd):00 local"
            )
        }
    }

    private static func info(at date: Date) -> (icon: String, label: String, message: String) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        if hour >= peakStart, hour < peakEnd {
            let left = (peakEnd - hour) * 60 - minute
            return ("☀️", "Peak", "off-peak in \(left / 60)h \(left % 60)m")
        }
        let hoursToPeak = hour < peakStart ? peakStart - hour : 24 - hour + peakStart
        let left = hoursToPeak * 60 - minute
        return ("🌙", "Off-peak", "peak in \(left / 60)h \(left % 60)m")
    }
}
