import HoustonChatUI
import HoustonChatEngine
import AppKit
import Foundation

/// One-stop prompt submission from anywhere in Houston: ensure the
/// project's terminal pane exists, type the prompt (submitted), and surface
/// the main window on that project. Used by the web preview's inspector.
@MainActor
enum PromptDelivery {
    static func send(_ prompt: String, toProject path: String) {
        let manager = TerminalSessionManager.shared
        // send() is a silent no-op without a pane — create the shell first.
        if !manager.hasPane(for: path) { manager.pane(for: path) }
        // The prompt embeds page-controlled data (element ids, outerHTML,
        // URLs). Strip control characters BEFORE quoting: a smuggled ESC
        // can end the bracketed paste and a raw CR then executes whatever
        // the page put after it.
        let safe = prompt.strippingTerminalControls
        if manager.agents[path] == nil {
            // No agent in the pane — the prompt would land at the shell
            // prompt as plain text. Launch claude with it as the argument.
            manager.send("claude " + safe.shellQuoted + "\n", to: path)
        } else {
            manager.send(safe + "\n", to: path)
        }
        // present() is idempotent and makes sure MainWindowView exists to
        // catch the selection notification.
        MainWindowController.present()
        NotificationCenter.default.post(
            name: .houstonOpenProject, object: nil, userInfo: ["path": path]
        )
    }

    /// A chat hit a "not signed in" error: put the user in front of the
    /// provider's login flow in the project's terminal. Claude Code signs
    /// in through its /login dialog (sent straight into a running claude,
    /// or `claude /login` at the shell); Codex through `codex login`. A
    /// pane busy with a *different* agent gets a fresh tab so the command
    /// can't land inside the wrong REPL.
    /// Runs a command in the project's terminal, where the user watches
    /// it (an install, say). A pane busy with an agent gets a fresh tab.
    static func runCommand(_ command: String, project path: String) {
        let manager = TerminalSessionManager.shared
        if !manager.hasPane(for: path) { _ = manager.pane(for: path) }
        var tabID: UUID?
        if manager.agents[path] == nil {
            manager.send(command + "\n", to: path)
        } else if let tab = manager.newTab(in: path) {
            tab.panes.first?.send(command + "\n")
            tabID = tab.id
        } else {
            manager.send(command + "\n", to: path)
        }
        MainWindowController.present()
        var info: [String: Any] = ["path": path]
        if let tabID { info["tab"] = tabID.uuidString }
        NotificationCenter.default.post(
            name: .houstonOpenProject, object: nil, userInfo: info
        )
    }

    static func login(_ harness: ChatHarness, project path: String) {
        // Gemini's sign-in is Google OAuth driven through the CLI's ACP
        // surface, not a terminal command — hand it to ProviderAuthStore.
        if harness == .gemini {
            Task { @MainActor in ProviderAuthStore.shared.signInGemini() }
            return
        }
        let manager = TerminalSessionManager.shared
        if !manager.hasPane(for: path) { _ = manager.pane(for: path) }
        let command: String
        switch harness {
        case .claude: command = "claude /login\n"
        case .grok: command = "grok login --oauth\n"
        // Pi's auth setup is its own interactive TUI (API keys or
        // provider OAuth via /login, stored under ~/.pi) — the same
        // surface `pi-acp --terminal-login` opens.
        case .pi: command = "pi\n"
        default: command = "codex login\n"
        }
        let running = manager.agents[path]
        var tabID: UUID?
        if harness == .claude, running == .claude {
            manager.send("/login\n", to: path)
        } else if running == nil {
            manager.send(command, to: path)
        } else if let tab = manager.newTab(in: path) {
            tab.panes.first?.send(command)
            tabID = tab.id
        } else {
            manager.send(command, to: path)
        }
        MainWindowController.present()
        var info: [String: Any] = ["path": path]
        if let tabID { info["tab"] = tabID.uuidString }
        NotificationCenter.default.post(
            name: .houstonOpenProject, object: nil, userInfo: info
        )
    }
}
