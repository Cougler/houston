import Foundation

/// The engine's link to the app hosting it. Everything app-specific the
/// chat engine needs (its own tools, a system prompt, what's on screen,
/// where to keep files) comes in through here, so the engine never
/// imports the app. Set these once at launch, before the first chat.
@MainActor
public enum ChatEngine {
    /// Appended to every Claude chat's system prompt
    /// (`--append-system-prompt`). nil sends none.
    public static var claudeSystemPrompt: String?

    /// The app's own tools, served to Claude in-process as an SDK MCP
    /// server. nil = no in-process server.
    public static var toolServer: ChatToolServer?

    /// Spawn Claude with `--chrome` (Claude in Chrome). Read on every
    /// spawn; a change respawns the warm process.
    public static var claudeInChrome: () -> Bool = { false }

    /// The chat file on screen: kept warm, never swept, never pre-parsed
    /// behind the user's back.
    public static var onScreenChatFile: () -> String? = { nil }

    /// Called with a project's newest sessions after the index refreshes
    /// (Houston names the weak titles from here).
    public static var sessionsListed: ([ChatSessionRef]) -> Void = { _ in }

    /// Runs a CLI's sign-in for a project (Houston types it into the
    /// project's terminal).
    public static var signIn: (ChatHarness, String) -> Void = { _, _ in }

    /// Runs a command where the user can watch and answer it (a CLI's
    /// login or installer). Houston types it into a terminal pane.
    public static var runInTerminal: (String) -> Void = { _ in }

    /// A project's stored default model (harness / arg / provider keys),
    /// read and written by the composer's "Default for <project>".
    public static var readProjectDefault: (String) -> [String: String]? = { _ in nil }
    public static var writeProjectDefault: (String, [String: String]?) -> Void = { _, _ in }

    /// A session file the chat list must skip (Houston's terminal-thread
    /// forks). Called off the main thread.
    nonisolated(unsafe) public static var hidesSession: @Sendable (String) -> Bool = { _ in false }

    /// Where the engine keeps its own files (ACP transcripts, chat
    /// metadata, provider keys, caches). Tilde-expanded on use.
    nonisolated(unsafe) public static var supportDirectory = "~/Library/Application Support/Houston"

    public nonisolated static var supportPath: String {
        (supportDirectory as NSString).expandingTildeInPath
    }

    public nonisolated static func supportFile(_ name: String) -> URL {
        URL(fileURLWithPath: supportPath).appendingPathComponent(name)
    }
}

/// An in-process MCP server the app hands the engine: Claude sees its
/// tools as `mcp__<name>__*` and calls them through the stream-json
/// control channel, with no port or helper process.
@MainActor
public protocol ChatToolServer: AnyObject {
    /// The server's name in `--mcp-config` and in tool ids.
    var name: String { get }
    /// One JSON-RPC message in, its response out.
    func handle(
        _ message: [String: Any], session: ChatAgentSession, projectPath: String
    ) -> [String: Any]
}

extension ChatToolServer {
    public var mcpConfig: String {
        #"{"mcpServers":{""# + name + #"":{"type":"sdk","name":""# + name + #""}}}"#
    }
}

public extension Notification.Name {
    /// A chat's permission mode changed outside its composer (the approval
    /// card's "Auto"). Object: the `ChatAgentSession`; userInfo "mode":
    /// the `ChatPermissionMode` raw value. The composer on that session
    /// adopts it so its chip reads true.
    static let houstonChatPermissionChanged = Notification.Name("houstonChatPermissionChanged")
}
