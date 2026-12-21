import HoustonTerminal
import HoustonChatUI
import HoustonChatEngine
import AppKit
import Foundation

/// Houston's own MCP server: tools that let the Claude in a chat act on
/// Houston itself — pin a task list, open a file or document, run and
/// read a terminal (2026-12-20). It runs IN-PROCESS over the chat's
/// existing stream-json channel, the Agent SDK's "sdk" server type: the
/// spawn names it in `--mcp-config` as `{"type":"sdk","name":"houston"}`,
/// Houston sends `initialize` with `sdkMcpServers: ["houston"]`, and the
/// CLI then sends every JSON-RPC message for it as a `control_request`
/// of subtype `mcp_message`, which `handle` answers. No port, no helper
/// process, and each chat's server already knows its session. All of it
/// verified on CLI 2.1.353 (initialize → notifications/initialized →
/// tools/list → tools/call, a real turn's tool result).
///
/// The tools go through Claude Code's permission system like any other
/// (`mcp__houston__<name>`): in Ask first, running a terminal command
/// shows Houston's approval card.
@MainActor
enum HoustonMCP {
    static let serverName = "houston"

    /// The `--mcp-config` value naming the in-process server.
    static let mcpConfig = #"{"mcpServers":{"houston":{"type":"sdk","name":"houston"}}}"#

    /// What a tool acts on: the chat's session and working directory.
    struct Context {
        let session: ChatAgentSession
        let projectPath: String
    }

    /// One JSON-RPC message in, its response out (nil for a notification
    /// that needs none — the caller still acknowledges the control
    /// request).
    static func handle(_ message: [String: Any], context: Context) -> [String: Any] {
        let id = message["id"]
        func reply(_ result: [String: Any]) -> [String: Any] {
            var out: [String: Any] = ["jsonrpc": "2.0", "result": result]
            if let id { out["id"] = id }
            return out
        }
        func failure(_ code: Int, _ text: String) -> [String: Any] {
            var out: [String: Any] = [
                "jsonrpc": "2.0", "error": ["code": code, "message": text],
            ]
            if let id { out["id"] = id }
            return out
        }
        switch message["method"] as? String {
        case "initialize":
            let params = message["params"] as? [String: Any]
            return reply([
                "protocolVersion": params?["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": serverName, "version": "1"],
            ])
        case "tools/list":
            return reply(["tools": tools.map(\.definition)])
        case "tools/call":
            let params = message["params"] as? [String: Any] ?? [:]
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard let tool = tools.first(where: { $0.name == name }) else {
                return failure(-32602, "Unknown tool: \(name)")
            }
            let outcome = tool.run(arguments, context)
            return reply([
                "content": [["type": "text", "text": outcome.text]],
                "isError": outcome.isError,
            ])
        case "ping":
            return reply([:])
        default:
            // Notifications (`notifications/initialized`, cancellations)
            // need no answer; an unknown request gets method-not-found.
            return id == nil ? reply([:]) : failure(-32601, "Method not found")
        }
    }

    // MARK: - Tools

    struct Outcome {
        let text: String
        var isError = false
        static func error(_ text: String) -> Outcome { Outcome(text: text, isError: true) }
    }

    struct Tool {
        let name: String
        let description: String
        let properties: [String: Any]
        var required: [String] = []
        let run: @MainActor ([String: Any], Context) -> Outcome

        var definition: [String: Any] {
            [
                "name": name,
                "description": description,
                "inputSchema": [
                    "type": "object",
                    "properties": properties,
                    "required": required,
                ],
            ]
        }
    }

    static let tools: [Tool] = [
        Tool(
            name: "update_task_list",
            description: "Pin a task list above the chat's composer so the user can follow multi-step work. Send the WHOLE list every time (it replaces the previous one): each item's content is a short imperative phrase, status is pending, in_progress or completed. Keep exactly one item in_progress while working. Send an empty list to clear it.",
            properties: [
                "items": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "content": ["type": "string"],
                            "status": ["type": "string", "enum": ["pending", "in_progress", "completed"]],
                        ],
                        "required": ["content", "status"],
                    ],
                ],
            ],
            required: ["items"],
            run: { args, context in
                let items = (args["items"] as? [[String: Any]] ?? []).compactMap { item -> ToolCall.TodoItem? in
                    guard let content = item["content"] as? String, !content.isEmpty else { return nil }
                    let state = ToolCall.TodoItem.State(rawValue: item["status"] as? String ?? "") ?? .pending
                    return ToolCall.TodoItem(content: content, state: state)
                }
                context.session.pinTasks(items)
                let done = items.filter { $0.state == .completed }.count
                return Outcome(text: items.isEmpty
                    ? "Task list cleared."
                    : "Task list pinned (\(done) of \(items.count) done).")
            }
        ),
        Tool(
            name: "open_file",
            description: "Open a file in the user's code editor (VS Code or Cursor when installed), at a line if given. Use it when the user asks to see a file, or to point them at the exact spot you changed. path is relative to the working directory or absolute.",
            properties: [
                "path": ["type": "string"],
                "line": ["type": "integer", "minimum": 1],
            ],
            required: ["path"],
            run: { args, context in
                guard let raw = args["path"] as? String,
                      let path = resolve(raw, in: context.projectPath) else {
                    return .error("path is required")
                }
                guard FileManager.default.fileExists(atPath: path) else {
                    return .error("No file at \(path)")
                }
                let line = args["line"] as? Int
                Actions.openInEditor(path: path, line: line)
                return Outcome(text: "Opened \(path)" + (line.map { " at line \($0)" } ?? "") + ".")
            }
        ),
        Tool(
            name: "open_document",
            description: "Open a markdown (.md) file in Houston's own document editor, a dialog over the chat. Use it for docs, plans and notes the user will read or edit, not for code. path is relative to the working directory or absolute.",
            properties: ["path": ["type": "string"]],
            required: ["path"],
            run: { args, context in
                guard let raw = args["path"] as? String,
                      let path = resolve(raw, in: context.projectPath) else {
                    return .error("path is required")
                }
                guard path.lowercased().hasSuffix(".md") else {
                    return .error("Houston's editor opens .md files only; use open_file for other files.")
                }
                guard FileManager.default.fileExists(atPath: path) else {
                    return .error("No file at \(path)")
                }
                NotificationCenter.default.post(
                    name: .houstonOpenDocument, object: nil, userInfo: ["path": path]
                )
                return Outcome(text: "Opened \(path) in Houston's editor.")
            }
        ),
        Tool(
            name: "run_in_terminal",
            description: "Run a shell command in a real terminal tab in Houston, named \"Claude\", in the working directory — for long-running or interactive things the user should be able to watch: dev servers, watchers, builds with live output. The tab is reused across calls. It returns at once; call read_terminal to see output. For a quick command whose output you need, use your Bash tool instead.",
            properties: [
                "command": ["type": "string"],
                "show": ["type": "boolean", "description": "Also bring the terminal on screen. Default false: the chat stays in front."],
            ],
            required: ["command"],
            run: { args, context in
                guard let command = args["command"] as? String,
                      !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .error("command is required")
                }
                guard let pane = claudePane(for: context, create: true) else {
                    return .error("Couldn't open a terminal in \(context.projectPath).")
                }
                pane.pane.send(command.strippingTerminalControls + "\n")
                if args["show"] as? Bool == true {
                    showTerminal(context.projectPath, tab: pane.tabID)
                }
                return Outcome(text: "Running in the \"Claude\" terminal tab. Call read_terminal for its output.")
            }
        ),
        Tool(
            name: "read_terminal",
            description: "Read the text of a Houston terminal: the \"Claude\" tab that run_in_terminal uses (default), or the project's main terminal (tab: \"main\"), where the user runs their own commands. Returns the last lines, scrollback included.",
            properties: [
                "tab": ["type": "string", "enum": ["claude", "main"]],
                "lines": ["type": "integer", "minimum": 1, "maximum": 2000, "description": "How many trailing lines. Default 120."],
            ],
            run: { args, context in
                let main = args["tab"] as? String == "main"
                let terminals = TerminalSessionManager.shared
                let pane: TerminalPane? = main
                    ? terminals.mainPane(in: context.projectPath)
                    : claudePane(for: context, create: false)?.pane
                guard let pane else {
                    return .error(main
                        ? "The project has no terminal open."
                        : "No \"Claude\" terminal yet — run_in_terminal opens it.")
                }
                guard let text = pane.view.screenText() else {
                    return .error("Couldn't read the terminal's text.")
                }
                let count = min(max(args["lines"] as? Int ?? 120, 1), 2000)
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                // Trailing blank rows are the unused part of the screen.
                var end = lines.count
                while end > 0, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
                let tail = lines[max(0, end - count)..<end].joined(separator: "\n")
                return Outcome(text: tail.isEmpty ? "(the terminal is empty)" : tail)
            }
        ),
        Tool(
            name: "show_terminal",
            description: "Bring a Houston terminal on screen in place of the chat: the \"Claude\" tab (default, when it exists) or the project's main terminal (tab: \"main\"). Only when the user asks to see it.",
            properties: ["tab": ["type": "string", "enum": ["claude", "main"]]],
            run: { args, context in
                if args["tab"] as? String != "main",
                   let pane = claudePane(for: context, create: false) {
                    showTerminal(context.projectPath, tab: pane.tabID)
                    return Outcome(text: "Showing the \"Claude\" terminal tab.")
                }
                showTerminal(context.projectPath, tab: nil)
                return Outcome(text: "Showing the project's terminal.")
            }
        ),
    ]

    // MARK: - Helpers

    /// A path the tool was given, absolute (relative ones against the cwd).
    static func resolve(_ raw: String, in root: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("~") { return NSString(string: trimmed).expandingTildeInPath }
        if trimmed.hasPrefix("/") { return URL(fileURLWithPath: trimmed).standardizedFileURL.path }
        return URL(fileURLWithPath: root).appendingPathComponent(trimmed).standardizedFileURL.path
    }

    /// The chat's "Claude" terminal tab: found by the id the session
    /// remembers, opened (and named) on first use.
    private static func claudePane(
        for context: Context, create: Bool
    ) -> (pane: TerminalPane, tabID: UUID)? {
        let terminals = TerminalSessionManager.shared
        let path = context.projectPath
        if let id = context.session.terminalTabID,
           let tab = terminals.tab(id: id, in: path), let pane = tab.panes.first {
            return (pane, tab.id)
        }
        guard create else { return nil }
        // A tab needs the project's main terminal to exist first.
        if !terminals.hasPane(for: path) { _ = terminals.pane(for: path) }
        guard let tab = terminals.newTab(in: path), let pane = tab.panes.first else { return nil }
        terminals.renameTab(path: path, tabID: tab.id, to: "Claude")
        context.session.terminalTabID = tab.id
        return (pane, tab.id)
    }

    private static func showTerminal(_ path: String, tab: UUID?) {
        var info: [String: Any] = ["path": path]
        if let tab { info["tab"] = tab }
        NotificationCenter.default.post(name: .houstonShowTerminal, object: nil, userInfo: info)
    }
}

extension Notification.Name {
    /// Open a `.md` file in Houston's document dialog. userInfo: path.
    static let houstonOpenDocument = Notification.Name("houstonOpenDocument")
    /// Bring a project's terminal on screen. userInfo: path, tab (UUID, optional).
    static let houstonShowTerminal = Notification.Name("houstonShowTerminal")
}

/// `HoustonMCP`, handed to the chat engine as its in-process tool server.
@MainActor
final class HoustonToolServer: ChatToolServer {
    let name = HoustonMCP.serverName
    func handle(
        _ message: [String: Any], session: ChatAgentSession, projectPath: String
    ) -> [String: Any] {
        HoustonMCP.handle(message, context: .init(session: session, projectPath: projectPath))
    }
}

/// Connects the chat engine to Houston: its tools, system prompt, what's
/// on screen, sign-in, settings. Runs once at launch, before any chat.
@MainActor
enum HoustonChatSetup {
    static func install() {
        ChatEngine.claudeSystemPrompt = HoustonSystemPrompt.claude
        ChatEngine.toolServer = HoustonToolServer()
        ChatEngine.claudeInChrome = { HoustonSettings.read().chatChrome }
        ChatEngine.onScreenChatFile = { CapsuleStore.shared.activeChatFile }
        ChatEngine.sessionsListed = { refs in
            for ref in refs { ChatTitler.shared.ensure(ref) }
        }
        ChatEngine.signIn = { harness, project in
            PromptDelivery.login(harness, project: project)
        }
        ChatEngine.runInTerminal = { command in
            NotificationCenter.default.post(
                name: .houstonRunLoginCommand, object: nil,
                userInfo: ["command": command]
            )
        }
        ChatEngine.readProjectDefault = { HoustonSettings.read().projectDefaultModels[$0] }
        ChatEngine.writeProjectDefault = { path, stored in
            var s = HoustonSettings.read()
            s.projectDefaultModels[path] = stored
            HoustonSettings.write(s)
        }
        ChatEngine.hidesSession = { TerminalThreadStore.shared.isFork(file: $0) }

        // The chat UI kit.
        ChatUI.openFile = { path, line in Actions.openInEditor(path: path, line: line) }
        ChatUI.loadStyle = {
            let s = HoustonSettings.read()
            return (s.chatBubbleColor, s.chatTextColor)
        }
        ChatUI.saveStyle = { style in
            var s = HoustonSettings.read()
            s.chatBubbleColor = style.bubble
            s.chatTextColor = style.text
            HoustonSettings.write(s)
        }
        // Houston's own art (provider logos, the rocket) after the kit's icons.
        if let root = Bundle.module.resourceURL { SVGIcon.resourceRoots.append(root) }
        // The terminal package.
        TerminalKit.onClick = {
            NotificationCenter.default.post(name: .houstonTerminalClicked, object: nil)
        }
        TerminalKit.onSurfaceAttached = { TerminalSessionManager.shared.noteSurfaceAttached($0) }
        TerminalKit.onTeardown = { StatusLineFeed.removeSnapshot(paneID: $0) }
        TerminalKit.presentContextMenu = { menu, _, _ in MenuPresenter.popUpContextMenu(menu) }
        // Vite (≥6.1) blocks non-localhost Host headers, which breaks the
        // share proxy's `<project>.local` tier ("Blocked request"). This is
        // Vite's official escape hatch: any Vite dev server started from a
        // Houston pane accepts `.local` names. `.local` resolves only via
        // mDNS on the LAN, so the DNS-rebinding guard stays intact.
        TerminalEnvironment.extraEnvironment["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"] = ".local"
        // The accent tokens before the first view draws.
        _ = ChatStyleStore.shared
    }
}
