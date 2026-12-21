import AppKit
import Foundation

/// Persistent chat engines — the architecture the desktop apps use.
///
/// One long-lived agent process per open chat instead of a CLI boot per
/// message: Claude Code speaks its `--input-format stream-json` protocol
/// (user messages in, streaming events out, permissions and interrupts as
/// control requests — verified against the live CLI), Codex speaks the
/// `codex app-server` JSON-RPC v2 protocol (thread/start, turn/start,
/// item deltas, approval server-requests — shapes from
/// `codex app-server generate-json-schema`). No file polling: the UI
/// renders the stream, and re-reads the transcript once per finished turn.

// MARK: - Transport

/// Owns one child process and its pipes. All I/O lands on a private
/// queue; the owner gets raw stdout lines and an exit callback there and
/// hops to the main actor itself.
public final class AgentTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "houston.chat.transport")
    /// Queue-confined, like `buffer`/`stderrTail`: `write`/`writeRaw`
    /// read these on `queue` while `start`/`terminate` assign them from
    /// the caller — every access goes through `queue` or it's a race.
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var stderrTail = Data()

    public var onLine: (@Sendable (Data) -> Void)?
    public var onExit: (@Sendable (Int32, String) -> Void)?

    public var isRunning: Bool {
        queue.sync { process?.isRunning ?? false }
    }

    /// Resolved through a login shell once — the CLIs are npm globals that
    /// aren't on a GUI app's default PATH. Misses are cached too: a CLI
    /// that isn't installed used to re-run `zsh -ilc` (a full `.zshrc`)
    /// on the MAIN thread on every send and chat open.
    private struct Resolved {
        public let path: String?
        public let at: Date
    }
    nonisolated(unsafe) private static var binaryCache: [String: Resolved] = [:]
    nonisolated(unsafe) private static var probing: Set<String> = []
    nonisolated(unsafe) private static var shellPATHState: (done: Bool, value: String?) = (false, nil)
    nonisolated(unsafe) private static var shellPATHProbing = false
    /// Guards everything above; waiters join a probe already in flight
    /// instead of spawning a second shell for the same answer.
    private static let cacheLock = NSCondition()

    /// Both caches already answered for `name` — a lookup is a dictionary
    /// hit, safe on the main thread.
    public static func isResolved(_ name: String) -> Bool {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return binaryCache[name] != nil && shellPATHState.done
    }

    /// Resolve the chat CLIs and the shell PATH off the main thread, so
    /// the first chat open or send of a launch never waits on a shell.
    public static func warmCaches() {
        let names = ["claude", "codex", "gemini", "grok", "pi-acp"]
        DispatchQueue.concurrentPerform(iterations: names.count + 1) { index in
            if index == names.count {
                _ = userShellPATH()
            } else {
                _ = resolveBinary(names[index])
            }
        }
    }

    public static func resolveBinary(_ name: String) -> String? {
        let onMain = Thread.isMainThread
        cacheLock.lock()
        // Join a probe in flight. The main thread only waits when there's
        // no answer at all yet; a cached miss is answered at once.
        while probing.contains(name), binaryCache[name] == nil || !onMain {
            cacheLock.wait()
        }
        if let hit = binaryCache[name] {
            let age = Date().timeIntervalSince(hit.at)
            if hit.path != nil || age < 2 {
                cacheLock.unlock()
                return hit.path
            }
            if onMain {
                // A cached miss on main: answer it, and re-check in the
                // background so a CLI installed since is found next time.
                let revalidate = !probing.contains(name) && age > 20
                if revalidate { probing.insert(name) }
                cacheLock.unlock()
                if revalidate {
                    DispatchQueue.global(qos: .utility).async {
                        _ = finishProbe(name)
                    }
                }
                return nil
            }
            // Off main (the Connections probe): re-check a miss, as before.
        }
        probing.insert(name)
        cacheLock.unlock()
        return finishProbe(name)
    }

    private static func finishProbe(_ name: String) -> String? {
        let path = probeBinary(name)
        cacheLock.lock()
        binaryCache[name] = Resolved(path: path, at: Date())
        probing.remove(name)
        cacheLock.broadcast()
        cacheLock.unlock()
        return path
    }

    private static func probeBinary(_ name: String) -> String? {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // INTERACTIVE login shell (`-i`): a plain `-lc` login shell does
        // NOT source `.zshrc`, where user-installed CLIs put their PATH
        // (grok → ~/.grok/bin, added only there). System CLIs on the
        // default path resolved fine, hiding this. `-i` sources `.zshrc`.
        probe.arguments = ["-ilc", "command -v \(name)"]
        let out = Pipe()
        probe.standardOutput = out
        probe.standardError = Pipe()
        guard (try? probe.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        // A chatty `.zshrc` can print to stdout ahead of the answer, so
        // take the last line that's an absolute path to a real file
        // rather than trusting the whole output.
        let text = String(data: data, encoding: .utf8) ?? ""
        let path = text
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
        guard let path, !path.isEmpty else { return nil }
        return path
    }

    /// The user's real shell PATH, resolved once through an interactive
    /// login zsh. Spawns must use THIS, not the app's inherited PATH: a
    /// GUI (or nohup) launch carries a minimal PATH, and codex is a node
    /// shim — `env: node: No such file or directory` killed every spawn
    /// when node lived behind `.zshrc` (nvm). Resolved once per launch,
    /// a failure included; concurrent callers share one probe.
    public static func userShellPATH() -> String? {
        cacheLock.lock()
        while shellPATHProbing { cacheLock.wait() }
        if shellPATHState.done {
            let hit = shellPATHState.value
            cacheLock.unlock()
            return hit
        }
        shellPATHProbing = true
        cacheLock.unlock()
        let path = probeShellPATH()
        cacheLock.lock()
        shellPATHState = (true, path)
        shellPATHProbing = false
        cacheLock.broadcast()
        cacheLock.unlock()
        return path
    }

    private static func probeShellPATH() -> String? {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/bin/zsh")
        probe.arguments = ["-ilc", "printf %s \"$PATH\""]
        let out = Pipe()
        probe.standardOutput = out
        probe.standardError = Pipe()
        guard (try? probe.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        // Last line, in case a chatty .zshrc printed above the answer.
        let path = (String(data: data, encoding: .utf8) ?? "")
            .split(separator: "\n").map(String.init)
            .last { $0.contains("/") }
        guard let path, !path.isEmpty else { return nil }
        return path
    }

    /// The environment every CLI spawn gets (chat processes, the auth
    /// probe): the app's own, scrubbed of inherited Claude Code markers
    /// and with the user's real shell PATH.
    public static func spawnEnvironment(extra: [String: String] = [:]) -> [String: String] {
        // Same scrub as terminal panes: an inherited child-session marker
        // silently disables transcript saving, and the transcript IS the
        // chat.
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("CLAUDE_CODE_") {
            env.removeValue(forKey: key)
        }
        // Provider API keys ride the spawn env (codex reads them via
        // `env_key`) — never written to any config file.
        env.merge(extra) { _, new in new }
        // The user's real shell PATH: node-shim CLIs (codex) die without
        // it when the app was launched with a minimal environment.
        if let shellPATH = userShellPATH() {
            env["PATH"] = shellPATH
        }
        return env
    }

    public func start(
        binary: String, arguments: [String], cwd: String,
        extraEnvironment: [String: String] = [:]
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let env = Self.spawnEnvironment(extra: extraEnvironment)
        process.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.queue.async { self.consume(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.queue.async {
                self.stderrTail.append(data)
                if self.stderrTail.count > 4096 {
                    self.stderrTail = self.stderrTail.suffix(4096)
                }
            }
        }
        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.queue.async {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                let tail = String(data: self.stderrTail, encoding: .utf8) ?? ""
                self.onExit?(proc.terminationStatus,
                             tail.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        try process.run()
        queue.sync {
            self.process = process
            self.stdinHandle = stdin.fileHandleForWriting
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { onLine?(line) }
        }
    }

    public func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        queue.async { [weak self] in
            guard let self, let handle = self.stdinHandle else { return }
            try? handle.write(contentsOf: data + Data([0x0A]))
        }
    }

    /// Raw line write — for JSON-RPC responses whose id must be echoed
    /// byte-for-byte (it may be a number or a string).
    public func writeRaw(_ line: String) {
        queue.async { [weak self] in
            guard let self, let handle = self.stdinHandle,
                  let data = (line + "\n").data(using: .utf8) else { return }
            try? handle.write(contentsOf: data)
        }
    }

    public func terminate() {
        var detached: Process?
        queue.sync {
            detached = self.process
            let stdin = self.stdinHandle
            self.process = nil
            self.stdinHandle = nil
            try? stdin?.close()
        }
        let process = detached
        // Give a closing stdin a moment, then make sure.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process?.isRunning == true { process?.terminate() }
        }
    }
}

// MARK: - Session

/// One live conversation: the persistent process, the current turn's
/// streaming state, and the approval/interrupt controls. UI-facing state
/// is all `@Published` on the main actor.
@MainActor
public final class ChatAgentSession: ObservableObject, Identifiable {
    public struct ApprovalRequest: Identifiable, Equatable, Sendable {
        /// What the agent is asking for — the card renders each
        /// differently (2026-10-21): a permission shows the typed call
        /// (the diff, the command) with Allow/Auto/Deny; a question shows
        /// its options and sends the picks back as the tool's answer; a
        /// plan shows the markdown with Approve/Reject.
        public enum Kind: Equatable, Sendable { case permission, question, plan }
        public let id: String
        public let title: String
        public let detail: String
        /// Claude: the tool input to echo back on allow (JSON).
        public let claudeInputJSON: String?
        public var kind: Kind = .permission
        /// The call being approved, typed, when the harness gave enough
        /// to type it (Claude always does).
        public var call: ToolCall? = nil
        /// Codex: the raw JSON-RPC id to echo in the response.
        public let codexIDRaw: String?
        /// Gemini (ACP): the request's raw JSON-RPC id, plus the option
        /// ids the agent offered for allow / deny.
        public var geminiIDRaw: String? = nil
        public var geminiAllowOption: String? = nil
        public var geminiDenyOption: String? = nil

        public init(id: String, title: String, detail: String, claudeInputJSON: String?, kind: Kind = .permission, call: ToolCall? = nil, codexIDRaw: String?, geminiIDRaw: String? = nil, geminiAllowOption: String? = nil, geminiDenyOption: String? = nil) {
            self.id = id
            self.title = title
            self.detail = detail
            self.claudeInputJSON = claudeInputJSON
            self.kind = kind
            self.call = call
            self.codexIDRaw = codexIDRaw
            self.geminiIDRaw = geminiIDRaw
            self.geminiAllowOption = geminiAllowOption
            self.geminiDenyOption = geminiDenyOption
        }
    }

    /// A send parked while a turn was running.
    public struct QueuedSend: Identifiable, Sendable {
        public let id = UUID()
        public let text: String
        public let model: ChatModelChoice

        public init(text: String, model: ChatModelChoice) {
            self.text = text
            self.model = model
        }
    }

    public let harness: ChatHarness
    public let projectPath: String

    /// Claude session id / Codex thread id, once known.
    @Published public private(set) var sessionID: String?
    /// Terminal threads: the pane session this one forks from. Set by the
    /// hub when `forkFile` doesn't exist yet; the first spawn then runs
    /// `--resume <forkFromID> --fork-session --session-id <sessionID>`
    /// (the CLI's own /btw mechanism, hosted here) and every later spawn
    /// resumes the fork like any chat. Cleared once the fork transcript
    /// exists — until then a respawn must fork again, not resume a file
    /// that isn't there.
    public var forkFromID: String?
    public var forkFile: String?
    /// A history thread: a brand-new session whose id was chosen up
    /// front (`--session-id`), so its transcript lands at this path.
    /// Once the file exists it resumes like any chat.
    public var newSessionFile: String?
    @Published public private(set) var running = false
    /// The MCP servers this session's process loaded (Claude only): the
    /// init event's list, then the live `mcp_status` answer. nil until
    /// the process has reported.
    @Published public private(set) var mcpServers: [SessionMCP]?
    @Published public private(set) var pendingUserText: String?
    /// Finished blocks of the running turn (text runs + tool chips).
    @Published public private(set) var liveBlocks: [ChatMessage.Block] = []
    /// The currently-streaming text tail.
    @Published public private(set) var streamText = ""
    /// Extended-thinking progress for the block in flight: the CLI's
    /// running token estimate (`system/thinking_tokens`), 0 the instant a
    /// thinking block opens, nil once a text or tool block lands. On an
    /// open-ended build prompt at high/xhigh, Opus 5.5 and Fable 5.1 think
    /// for MINUTES after the first tool result (measured 2026-09-24:
    /// 10k+ tokens, still going at two minutes) — the terminal shows a
    /// climbing counter, and without this the chat showed a bare
    /// "Working…" and read as frozen.
    @Published public private(set) var thinkingTokens: Int?
    /// What the open thinking block is about — the first sentence of the
    /// summary streamed so far (`thinking_delta`), shown in place of a
    /// bare "Thinking…" (2026-09-27). nil until the first delta lands.
    @Published public private(set) var thinkingLabel: String?
    private var thinkingText = ""
    /// What the agent is doing right now when it ISN'T thinking — the
    /// running tool in plain words ("Reading ChatView.swift", "Running
    /// npm test"), or "Writing" while the reply streams. The loader row
    /// shows this; a bare "Working…" told the user nothing (2026-09-28).
    @Published public private(set) var activity: String?
    /// A background shell or subagent the CLI is still running OUTSIDE a
    /// turn (Claude only).
    public struct BackgroundTask: Equatable, Sendable {
        public let id: String
        public let isAgent: Bool

        public init(id: String, isAgent: Bool) {
            self.id = id
            self.isAgent = isAgent
        }
    }
    /// Claude ends the turn (`result`) while these keep going, then starts
    /// a NEW turn on its own when one finishes (`resumeAutonomousTurn`).
    /// From `system/background_tasks_changed`, which always carries the
    /// full list (verified against the live CLI 2026-10-01).
    @Published public private(set) var backgroundTasks: [BackgroundTask] = []
    /// The task list pinned above the composer: Houston's MCP
    /// `update_task_list`, or the CLI's own TodoWrite (2026-12-20).
    @Published public private(set) var pinnedTasks: [ToolCall.TodoItem] = []
    /// The "Claude" terminal tab Houston's MCP `run_in_terminal` opened
    /// for this chat, reused across calls.
    public var terminalTabID: UUID?

    /// Replace the pinned task list (empty clears it).
    public func pinTasks(_ items: [ToolCall.TodoItem]) {
        if items != pinnedTasks { pinnedTasks = items }
    }
    /// What a background subagent is doing right now, in the CLI's own
    /// words (`system/task_progress`).
    @Published public private(set) var backgroundActivity: String?
    /// A subagent is working with no turn in flight — the chat shows the
    /// working row for it, same as the terminal's task line.
    public var hasBackgroundAgent: Bool { backgroundTasks.contains { $0.isAgent } }
    /// A background task just finished and Claude is about to start a turn
    /// on its own: `system/task_notification`, then the first stream event
    /// an API round trip later. This only bridges the working row across
    /// that gap — `running` stays the truth and comes on with the stream —
    /// and it times out, so a notification that leads nowhere can't strand
    /// the row.
    @Published public private(set) var turnImminent = false
    private var imminentToken = 0
    /// Text deltas land here and reach `streamText` through `revealStep`,
    /// a frame-paced reveal (2026-12-20). The old 50ms batch dumped each
    /// network burst at once — several words or a line per jump, at
    /// uneven intervals. Publishing per TOKEN was worse (the whole live
    /// message re-rendered dozens of times a second); the reveal
    /// publishes at most once a frame and only on a word boundary.
    private var streamBuffer = ""
    private var revealTask: Task<Void, Never>?
    /// Exchanges superseded by a newer send before the transcript
    /// re-read absorbed them — rendered ahead of the pending message so
    /// back-to-back sends never make the earlier one vanish.
    @Published public private(set) var carriedTurns: [ChatMessage] = []
    /// Messages the user sent while a turn was running — held (like the
    /// terminal's line editor) and sent one at a time as each turn ends.
    @Published public private(set) var queued: [QueuedSend] = []
    @Published public private(set) var approval: ApprovalRequest?
    @Published public private(set) var lastError: String?
    /// Bumps when a turn finishes — the transcript view reloads on it.
    @Published public private(set) var completedTurns = 0
    /// The most recent send's model — composers open on it instead of
    /// snapping back to the harness default (the pick must survive the
    /// empty state → draft → transcript view changes).
    @Published public private(set) var lastModel: ChatModelChoice?
    /// The chat file sends are remembered under (`ChatMetaStore.models`)
    /// — set by the hub once the session is keyed to a file, nil while
    /// it's a draft. Setting it seeds `lastModel` from that memory, so
    /// a re-created (TTL-swept, relaunched) session opens on its model.
    public var modelMemoryKey: String? {
        didSet {
            guard let modelMemoryKey else { return }
            if let lastModel {
                ChatModelChoice.remember(lastModel, for: modelMemoryKey)
            } else {
                lastModel = ChatModelChoice.remembered(for: modelMemoryKey)
            }
        }
    }

    private var transport: AgentTransport?
    /// The claude process is pinned to its launch model/effort; a change
    /// respawns with --resume — or, for model and most permission
    /// changes, is applied to the live process (`applyPick`).
    private var claudeModelKey: String?
    /// What the live claude process is running with: `claudeModelKey`'s
    /// unpacked form, so `applyPick` can tell which parts changed.
    private var claudeLiveModel: ChatModelChoice?
    /// A pick made while a turn ran — applied when it ends.
    private var pendingPick: ChatModelChoice?
    /// Live-switch control requests in flight, with the pick each serves:
    /// a refusal falls back to a respawn.
    private var liveSwitchRequests: [String: ChatModelChoice] = [:]
    private var interrupting = false
    private var currentTurnID: String?
    private var controlCounter = 0

    // Codex JSON-RPC bookkeeping.
    private var rpcCounter = 0
    private var threadReady = false
    /// Provider the running thread was started with — `thread/start` is
    /// the only place `modelProvider` can be set (`turn/start` takes just
    /// the model), so a provider switch respawns and re-resumes, same as
    /// claude's model pin.
    private var codexProviderKey: String?
    private var queuedTurns: [(String, ChatModelChoice)] = []
    private var startRequestID: Int?

    // Gemini ACP bookkeeping. The agent is pinned to its launch model
    // (respawn on change, like claude); the prompt request id marks the
    // turn's end (its response carries the stopReason).
    private var acpModelKey: String?
    private var acpSessionReady = false
    private var acpNewSessionID: Int?
    private var acpPromptID: Int?
    private var acpQueuedPrompts: [String] = []
    /// Pi only: the model to select once the session is open. Pi's model
    /// isn't a spawn flag — it's set per session via
    /// `session/set_config_option`, and the session isn't "ready" (queued
    /// prompts held) until that request answers, or the first turn could
    /// race onto pi's default model.
    private var acpPendingModelArg: String?
    private var acpSetModelID: Int?
    /// The exchange being streamed — accumulated so the whole turn can be
    /// written to the Houston-owned transcript when it ends.
    private var acpTurnUser: String?
    private var acpTurnBlocks: [ChatMessage.Block] = []

    public init(harness: ChatHarness, projectPath: String, resumeID: String?) {
        self.harness = harness
        self.projectPath = projectPath
        self.sessionID = resumeID
    }

    public var hasLiveContent: Bool {
        pendingUserText != nil || !liveBlocks.isEmpty || !streamText.isEmpty
            || approval != nil || lastError != nil || !carriedTurns.isEmpty
            || !queued.isEmpty
    }

    /// Content a transcript re-read should absorb — the finished (or
    /// superseded) exchange still rendering from the live section. Unlike
    /// `hasLiveContent` this excludes queued sends and errors, which no
    /// re-read can absorb. Views trigger absorption off this LEVEL, never
    /// off the `completedTurns` edge alone: an edge that fires while the
    /// observer is unmounted is gone, a level is re-checked on mount.
    public var hasUnabsorbedTurn: Bool {
        pendingUserText != nil || !liveBlocks.isEmpty || !streamText.isEmpty
            || !carriedTurns.isEmpty
    }

    /// The agent's state, made explicit so no view has to infer it:
    /// `working` = a turn is in flight; `settling` = the turn finished but
    /// the transcript re-read hasn't absorbed it yet; `idle` = fully
    /// caught up. A background subagent counts as working even between
    /// turns: its process must survive the warm-cap and TTL sweeps (both
    /// reclaim `idle` only), and the sidebar should show the chat busy.
    public enum Phase: Sendable { case idle, working, settling }
    public var phase: Phase {
        if running || hasBackgroundAgent { return .working }
        return hasUnabsorbedTurn ? .settling : .idle
    }

    // MARK: Public controls

    /// Every send goes through the queue — one turn runs at a time, like
    /// the terminal's line editor. Idle with an empty queue means the
    /// message starts immediately; otherwise it's HELD and drains FIFO
    /// (so a fresh composer send can never jump ahead of messages already
    /// shown as queued). The session drains itself on each successful
    /// turn end — no view needs to be mounted.
    public func send(text: String, model: ChatModelChoice) {
        lastModel = model
        if let modelMemoryKey { ChatModelChoice.remember(model, for: modelMemoryKey) }
        lastUsed = Date()
        queued.append(QueuedSend(text: text, model: model))
        drainQueue()
    }

    /// When this session last did anything the user asked for — the warm
    /// TTL sweep reads it, so an untouched process is reclaimed while an
    /// active lane stays hot.
    public private(set) var lastUsed = Date()
    private var resolvingForWarm = false

    /// Boot the agent process (and resume its session) WITHOUT sending,
    /// so the first send costs a keystroke instead of a CLI cold start +
    /// session load — the single biggest reason chat felt slower than a
    /// terminal pane. No-op when a live transport already exists; a model
    /// mismatch is left for the send to resolve (a warm wrong-model
    /// process still beats a cold right-model one for perceived latency).
    public func warmUp(model: ChatModelChoice) {
        // Attention refreshes the TTL even when the process is already
        // warm — opening a chat IS using it.
        lastUsed = Date()
        guard !running, transport?.isRunning != true else { return }
        // A cold binary/PATH cache means a `zsh -ilc` probe — never on
        // the main thread for a mere chat open. Resolve off-main, then
        // warm; a send in the meantime spawns as before (and joins the
        // probe in flight rather than starting another).
        let cli = harness.cliBinary
        guard AgentTransport.isResolved(cli) else {
            guard !resolvingForWarm else { return }
            resolvingForWarm = true
            Task { [weak self] in
                await Task.detached(priority: .userInitiated) {
                    _ = AgentTransport.resolveBinary(cli)
                    _ = AgentTransport.userShellPATH()
                }.value
                guard let self else { return }
                self.resolvingForWarm = false
                guard AgentTransport.isResolved(cli) else { return }
                self.warmUp(model: model)
            }
            return
        }
        switch harness {
        case .claude:
            ensureClaudeTransport(model: model)
        case .codex:
            // A local-engine chat would boot the MLX server off a mere
            // row click — only cloud codex warms ahead of the send.
            guard model.provider == nil else { return }
            ensureCodexTransport(model: model)
        case .gemini, .grok, .pi:
            ensureACPTransport(model: model)
        }
    }

    /// Drop a held message before it runs (the ✕ on a queued bubble).
    public func cancelQueued(_ id: UUID) {
        queued.removeAll { $0.id == id }
    }

    private func drainQueue() {
        guard !running, !queued.isEmpty else { return }
        let next = queued.removeFirst()
        begin(text: next.text, model: next.model)
    }

    private func begin(text: String, model: ChatModelChoice) {
        lastError = nil
        interrupting = false
        // A send while the previous exchange exists only in the live
        // section (mid-turn, or inside the transcript flush lag) must
        // not wipe it — the message visibly vanished until the next
        // reload. Carry it until a transcript re-read absorbs it.
        carryLiveTurn()
        pendingUserText = text
        lastPrompt = text
        liveBlocks = []
        resetStream()
        activity = nil
        running = true
        turnImminent = false
        ChatSessionHub.shared.noteActivity()
        // The sidebar lists chats from the on-disk index, and its only
        // unthrottled refreshes used to live in the chat view — navigate
        // away and a new message didn't surface for up to 30s. A turn
        // starting is exactly when this chat's recency changes (and when
        // a brand-new chat's file is created), so re-index shortly after
        // the CLI's first transcript flush, no view required.
        let project = projectPath
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.reindex(project)
        }
        switch harness {
        case .claude:
            sendClaude(text: text, model: model)
        case .codex:
            sendCodex(text: text, model: model)
        case .gemini, .grok, .pi:
            sendACP(text: text, model: model)
        }
    }

    public func interrupt() {
        guard running else { return }
        interrupting = true
        switch harness {
        case .claude:
            controlCounter += 1
            transport?.write([
                "type": "control_request",
                "request_id": "houston-\(controlCounter)",
                "request": ["subtype": "interrupt"],
            ])
        case .codex:
            guard let sessionID, let currentTurnID else { return }
            rpcCounter += 1
            transport?.write([
                "jsonrpc": "2.0", "id": rpcCounter, "method": "turn/interrupt",
                "params": ["threadId": sessionID, "turnId": currentTurnID],
            ])
        case .gemini, .grok, .pi:
            guard let sessionID else { return }
            // ACP cancel is a notification (no id); the in-flight
            // session/prompt then resolves with stopReason "cancelled".
            transport?.write([
                "jsonrpc": "2.0", "method": "session/cancel",
                "params": ["sessionId": sessionID],
            ])
        }
    }

    /// Ask the live process for its MCP servers' current status
    /// (`mcp_status`, verified on the CLI 2026-12-18).
    public func refreshMCP() {
        guard harness == .claude, transport?.isRunning == true else { return }
        controlCounter += 1
        transport?.write([
            "type": "control_request",
            "request_id": "houston-\(controlCounter)",
            "request": ["subtype": "mcp_status"],
        ])
    }

    /// Turn one server on or off (`mcp_toggle`). The CLI saves it for
    /// the project (`disabledMcpServers` in ~/.claude.json), so it holds
    /// for later sessions there too.
    public func setMCP(_ name: String, enabled: Bool) {
        guard harness == .claude, transport?.isRunning == true else { return }
        controlCounter += 1
        transport?.write([
            "type": "control_request",
            "request_id": "houston-\(controlCounter)",
            "request": ["subtype": "mcp_toggle", "serverName": name, "enabled": enabled],
        ])
        if let index = mcpServers?.firstIndex(where: { $0.name == name }) {
            mcpServers?[index].status = enabled ? "pending" : "disabled"
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.refreshMCP()
        }
    }

    /// Whether the approval card can offer "Auto": the harnesses whose
    /// permission mode Houston drives (the ACP agents own theirs).
    public var canSwitchToAuto: Bool { harness == .claude || harness == .codex }

    /// The approval card's "Auto": allow this request AND give the chat
    /// Full access — nothing asks again (2026-12-04; it used to stop at
    /// Auto edits, which still asked for commands). Three layers, because
    /// no single one is guaranteed: Claude's LIVE process gets the
    /// `set_permission_mode` control request (the CLI may refuse bypass
    /// on a process not spawned with it); `autoApproveIfFull` answers
    /// any permission request that still arrives, for either harness;
    /// and the remembered mode makes the next spawn / codex turn start
    /// in Full access. Questions and plans are not permissions — they
    /// still reach the user.
    public func allowAndSwitchToAuto(_ request: ApprovalRequest) {
        respond(to: request, allow: true)
        guard var model = lastModel, model.permission != .full else { return }
        model.permission = .full
        lastModel = model
        if let modelMemoryKey { ChatModelChoice.remember(model, for: modelMemoryKey) }
        if harness == .claude, transport?.isRunning == true {
            controlCounter += 1
            transport?.write([
                "type": "control_request",
                "request_id": "houston-\(controlCounter)",
                "request": ["subtype": "set_permission_mode", "mode": "bypassPermissions"],
            ])
            claudeModelKey = Self.claudeKey(model)
            claudeLiveModel = model
        }
        NotificationCenter.default.post(
            name: .houstonChatPermissionChanged, object: self,
            userInfo: ["mode": ChatPermissionMode.full.rawValue]
        )
    }

    /// In Full access a permission request is answered the moment it
    /// arrives — the card never shows. Called right after `approval` is
    /// set by the harnesses whose mode Houston drives.
    private func autoApproveIfFull() {
        guard canSwitchToAuto, lastModel?.permission == .full,
              let request = approval, request.kind == .permission else { return }
        respond(to: request, allow: true)
    }

    /// Answer an AskUserQuestion: the picks per question (labels, several
    /// joined for a multi-select, or the typed "Other" text) go back as
    /// `updatedInput.answers` keyed by the question's text — the SDK's
    /// answer shape — on an allow.
    public func answer(_ request: ApprovalRequest, answers: [String: String]) {
        respond(to: request, allow: true, extraInput: ["answers": answers])
    }

    /// Reject a plan with the user's reason, so the model revises instead
    /// of guessing why.
    public func reject(_ request: ApprovalRequest, feedback: String) {
        let trimmed = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        respond(
            to: request, allow: false,
            message: trimmed.isEmpty
                ? "The user rejected the plan. Ask what to change."
                : "The user rejected the plan with this feedback: " + trimmed
        )
    }

    public func respond(
        to request: ApprovalRequest, allow: Bool,
        extraInput: [String: Any] = [:], message: String? = nil
    ) {
        guard approval?.id == request.id else { return }
        approval = nil
        switch harness {
        case .claude:
            var inner: [String: Any] = allow
                ? ["behavior": "allow"]
                : ["behavior": "deny", "message": message ?? "User denied this in Houston"]
            if allow, let json = request.claudeInputJSON,
               let data = json.data(using: .utf8),
               var input = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (key, value) in extraInput { input[key] = value }
                inner["updatedInput"] = input
            } else if allow, !extraInput.isEmpty {
                inner["updatedInput"] = extraInput
            }
            transport?.write([
                "type": "control_response",
                "response": [
                    "subtype": "success",
                    "request_id": request.id,
                    "response": inner,
                ],
            ])
        case .codex:
            guard let idRaw = request.codexIDRaw else { return }
            let decision = allow ? "accept" : "decline"
            transport?.writeRaw(
                #"{"jsonrpc":"2.0","id":\#(idRaw),"result":{"decision":"\#(decision)"}}"#
            )
        case .gemini, .grok, .pi:
            guard let idRaw = request.geminiIDRaw else { return }
            // ACP permission response: a "selected" outcome carrying the
            // chosen optionId, or "cancelled" for deny.
            if allow, let option = request.geminiAllowOption {
                transport?.writeRaw(
                    #"{"jsonrpc":"2.0","id":\#(idRaw),"result":{"outcome":{"outcome":"selected","optionId":"\#(option)"}}}"#
                )
            } else if !allow, let option = request.geminiDenyOption {
                transport?.writeRaw(
                    #"{"jsonrpc":"2.0","id":\#(idRaw),"result":{"outcome":{"outcome":"selected","optionId":"\#(option)"}}}"#
                )
            } else {
                transport?.writeRaw(
                    #"{"jsonrpc":"2.0","id":\#(idRaw),"result":{"outcome":{"outcome":"cancelled"}}}"#
                )
            }
        }
    }

    public func dismissError() { lastError = nil }

    // MARK: - Context meter

    /// Context occupancy from the last usage-bearing event — the full
    /// prompt footprint (input + cache read/create + output), the same
    /// math the terminal status pipeline uses. Claude only: Codex's
    /// app-server publishes no cumulative usage, so codex chats show no
    /// meter rather than a guess.
    @Published public private(set) var contextTokens: Int?
    private var contextModel: String?
    /// The window the CLI itself reported (result.modelUsage) — exact,
    /// beats the model-name allowlist guess whenever we have it.
    private var reportedWindow: Int?
    public var contextWindow: Int {
        reportedWindow ?? ClaudeUsage.contextWindow(for: contextModel)
    }

    /// Initial value for a resumed chat, read off the transcript tail by
    /// the hub — live events overwrite it and always win.
    public func seedUsage(tokens: Int, model: String?) {
        guard contextTokens == nil, tokens > 0 else { return }
        contextTokens = tokens
        if contextModel == nil { contextModel = model }
    }

    private func captureUsage(_ usage: [String: Any]?, model: String?) {
        if let model { contextModel = model }
        guard let usage else { return }
        let total = ((usage["input_tokens"] as? Int) ?? 0)
            + ((usage["cache_read_input_tokens"] as? Int) ?? 0)
            + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
            + ((usage["output_tokens"] as? Int) ?? 0)
        if total > 0 { contextTokens = total }
    }

    /// The last error reads as "not signed in" — the CLIs phrase it many
    /// ways ("Invalid API key · Please run /login", "Not logged in, run
    /// codex login", 401s), so this is a hint match, not a protocol field.
    /// When it fires, the chat offers the terminal login flow instead of
    /// a dead-end error line.
    public var needsLogin: Bool {
        guard let message = lastError?.lowercased() else { return false }
        let hints = [
            "login", "log in", "logged in", "logged out", "sign in",
            "api key", "unauthorized", "401", "authentication",
            "not authenticated", "credential", "oauth", "token expired",
            "expired", "forbidden", "403",
        ]
        return hints.contains { message.contains($0) }
    }

    /// The prompt of the last turn this session started — what "Retry"
    /// re-sends after a failed (signed-out) turn.
    public private(set) var lastPrompt: String?

    /// Send the last prompt again (after signing back in).
    public func retryLast() {
        guard let lastPrompt, let lastModel, !running else { return }
        lastError = nil
        send(text: lastPrompt, model: lastModel)
    }

    /// Absorb the finished turn (the transcript re-read now shows it).
    public func clearTurn() {
        guard !running else { return }
        pendingUserText = nil
        liveBlocks = []
        resetStream()
        carriedTurns = []
        // Settling → idle is a phase change the sidebar badge reads.
        ChatSessionHub.shared.noteActivity()
    }

    /// The live exchange as finished messages: any carried turns, the
    /// user's message, the reply so far. A host without a transcript
    /// re-read (`ChatPanel`) appends these on turn end, then `clearTurn`.
    public func snapshotTurn() -> [ChatMessage] {
        var out = carriedTurns
        if let pending = pendingUserText {
            out.append(ChatMessage(role: .user, blocks: ChatArchive.userBlocks(pending)))
        }
        flushStream()
        var blocks = liveBlocks
        if !streamText.isEmpty { blocks.append(.text(streamText)) }
        if !blocks.isEmpty { out.append(ChatMessage(role: .assistant, blocks: blocks)) }
        return out
    }

    /// Snapshot the current live exchange into `carriedTurns`.
    private func carryLiveTurn() {
        if let pending = pendingUserText {
            carriedTurns.append(ChatMessage(
                role: .user, blocks: ChatArchive.userBlocks(pending)
            ))
        }
        flushStream()
        var blocks = liveBlocks
        if !streamText.isEmpty { blocks.append(.text(streamText)) }
        if !blocks.isEmpty {
            carriedTurns.append(ChatMessage(role: .assistant, blocks: blocks))
        }
    }

    /// Drop carried turns a fresh transcript parse now contains, so an
    /// exchange never renders twice while a later turn is still running
    /// (`clearTurn` can't run then — it's gated on idle).
    public func dropCarried(absorbedBy parsed: [ChatMessage]) {
        guard !carriedTurns.isEmpty else { return }
        carriedTurns.removeAll { turn in
            guard let needle = Self.matchText(turn) else { return true }
            return parsed.contains { message in
                message.role == turn.role && message.blocks.contains { block in
                    if case let .text(text) = block { return text.contains(needle) }
                    return false
                }
            }
        }
    }

    private static func matchText(_ message: ChatMessage) -> String? {
        for block in message.blocks {
            if case let .text(text) = block, !text.isEmpty {
                return String(text.prefix(60))
            }
        }
        return nil
    }

    public func shutdown() {
        transport?.terminate()
        transport = nil
        claudeModelKey = nil
        codexProviderKey = nil
        acpModelKey = nil
        acpSessionReady = false
        threadReady = false
        running = false
        backgroundTasks = []
        backgroundActivity = nil
        turnImminent = false
    }

    // MARK: Claude driver

    private func sendClaude(text: String, model: ChatModelChoice) {
        guard ensureClaudeTransport(model: model) else { return }
        // Attached images go as real `image` blocks (see
        // `ImageAttachment`): the model sees the picture in the message
        // itself, like a paste in the TUI or Claude desktop, instead of
        // a bare path it has to Read. Encoding resamples big screenshots
        // off the main thread; the live bubble meanwhile renders the
        // paths from `pendingUserText`, and the transcript re-read swaps
        // in the stored bytes — same pictures, no jump.
        let split = ChatArchive.imagePaths(in: text)
        guard !split.paths.isEmpty else {
            writeClaudeUser([["type": "text", "text": text]])
            return
        }
        let paths = split.paths
        Task { [weak self] in
            let encoded = await Task.detached(priority: .userInitiated) {
                paths.map { ($0, ImageAttachment.encode(path: $0)) }
            }.value
            guard let self else { return }
            var prose = split.prose
            var images: [[String: Any]] = []
            for (path, image) in encoded {
                if let image {
                    images.append(["type": "image", "source": [
                        "type": "base64",
                        "media_type": image.mediaType,
                        "data": image.base64,
                    ]])
                } else {
                    // Not a bitmap the system decodes (SVG, a broken
                    // file): the path stays in the text, the old route.
                    prose += (prose.isEmpty ? "" : " ")
                        + (path.contains(" ") ? "\"\(path)\"" : path)
                }
            }
            var content: [[String: Any]] = []
            if !prose.isEmpty { content.append(["type": "text", "text": prose]) }
            content += images
            if content.isEmpty { content = [["type": "text", "text": text]] }
            self.writeClaudeUser(content)
        }
    }

    private func writeClaudeUser(_ content: [[String: Any]]) {
        transport?.write([
            "type": "user",
            "message": ["role": "user", "content": content],
        ])
    }

    /// The claude process, spawned if absent (or pinned to a different
    /// model/effort/permission — it can't change those mid-flight, so a
    /// mismatch respawns with --resume). Shared by `sendClaude` and
    /// `warmUp`.
    private static func claudeKey(_ model: ChatModelChoice) -> String {
        (model.arg ?? "") + "|" + (model.effort ?? "") + "|" + model.permission.rawValue
            + (ChatEngine.claudeInChrome() ? "|chrome" : "")
    }

    @discardableResult
    private func ensureClaudeTransport(model: ChatModelChoice) -> Bool {
        let key = Self.claudeKey(model)
        if transport == nil || claudeModelKey != key || transport?.isRunning != true {
            transport?.terminate()
            guard let binary = AgentTransport.resolveBinary("claude") else {
                fail("claude CLI not found on PATH")
                return false
            }
            var args = [
                "-p", "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--verbose", "--include-partial-messages",
                "--permission-prompt-tool", "stdio",
            ]
            // The host app's chat surface and its own in-process tools.
            if let prompt = ChatEngine.claudeSystemPrompt {
                args += ["--append-system-prompt", prompt]
            }
            if let server = ChatEngine.toolServer {
                args += ["--mcp-config", server.mcpConfig]
            }
            if let fork = forkFromID, let id = sessionID,
               !(forkFile.map { FileManager.default.fileExists(atPath: $0) } ?? false) {
                args += ["--resume", fork, "--fork-session", "--session-id", id]
            } else if let file = newSessionFile, let id = sessionID,
                      !FileManager.default.fileExists(atPath: file) {
                args += ["--session-id", id]
            } else if let id = sessionID {
                forkFromID = nil
                args += ["--resume", id]
            }
            if let arg = model.arg { args += ["--model", arg] }
            if let effort = model.effort { args += ["--effort", effort] }
            switch model.permission {
            case .ask: break
            case .edits: args += ["--permission-mode", "acceptEdits"]
            case .auto: args += ["--permission-mode", "auto"]
            case .full: args += ["--permission-mode", "bypassPermissions"]
            }
            if ChatEngine.claudeInChrome() { args.append("--chrome") }
            let transport = AgentTransport()
            wire(transport)
            do {
                try transport.start(binary: binary, arguments: args, cwd: projectPath)
            } catch {
                fail(error.localizedDescription)
                return false
            }
            self.transport = transport
            claudeModelKey = key
            claudeLiveModel = model
            // First on stdin: names the in-process MCP server, so the CLI
            // routes its messages back here as `mcp_message` requests.
            if let server = ChatEngine.toolServer {
                controlCounter += 1
                transport.write([
                    "type": "control_request",
                    "request_id": "houston-\(controlCounter)",
                    "request": ["subtype": "initialize", "sdkMcpServers": [server.name]],
                ])
            }
        }
        return true
    }

    /// The composer's model, effort or permission pick changed. Bring the
    /// warm process in line NOW (2026-12-20): the next send used to find
    /// a mismatched key and pay a full CLI restart + session load, which
    /// read as a long "Thinking…" before the first word. Model and
    /// Ask/Auto-edits changes go to the LIVE process (`set_model`,
    /// `set_permission_mode`, both verified on CLI 2.1.353); effort has
    /// no live control (`set_effort` is unsupported) and Full access
    /// needs a process launched with it (`bypass_not_launched`), so those
    /// restart in the background while the user is still typing. Never
    /// while work runs — a restart would kill a turn or a background
    /// shell — those wait for the turn to end. Claude only: codex takes
    /// its policy per turn, and the ACP harnesses pin the model on spawn.
    public func applyPick(_ model: ChatModelChoice) {
        guard harness == .claude else { return }
        let key = Self.claudeKey(model)
        guard claudeModelKey != key || transport?.isRunning != true else {
            pendingPick = nil
            return
        }
        guard !running, !turnImminent, approval == nil, backgroundTasks.isEmpty else {
            pendingPick = model
            return
        }
        pendingPick = nil
        guard transport?.isRunning == true, let live = claudeLiveModel else {
            warmUp(model: model)
            return
        }
        let canSwitchLive = live.effort == model.effort
            // --chrome is spawn-only: the LIVE key says what it has.
            && (claudeModelKey?.hasSuffix("|chrome") ?? false) == key.hasSuffix("|chrome")
            && (live.arg == model.arg || (live.arg != nil && model.arg != nil))
            && (model.permission != .full || live.permission == .full)
        guard canSwitchLive else {
            ensureClaudeTransport(model: model)
            return
        }
        if live.arg != model.arg, let arg = model.arg {
            sendLiveSwitch(["subtype": "set_model", "model": arg], for: model)
        }
        if live.permission != model.permission {
            let mode = switch model.permission {
            case .ask: "default"
            case .edits: "acceptEdits"
            case .auto: "auto"
            case .full: "bypassPermissions"
            }
            sendLiveSwitch(["subtype": "set_permission_mode", "mode": mode], for: model)
        }
        claudeModelKey = key
        claudeLiveModel = model
    }

    private func sendLiveSwitch(_ request: [String: Any], for model: ChatModelChoice) {
        controlCounter += 1
        let id = "houston-\(controlCounter)"
        liveSwitchRequests[id] = model
        transport?.write([
            "type": "control_request", "request_id": id, "request": request,
        ])
    }

    /// Whether a Claude stdout line can change anything on the main
    /// actor. Subagent stream events (every subagent token, with
    /// --include-partial-messages) and the deltas nothing renders — a big
    /// Write streams its whole file as `input_json_delta` — used to take
    /// one main-queue hop each just to be dropped there. Block and
    /// message STARTS still pass: they're what `resumeAutonomousTurn`
    /// sees an unsent turn begin by.
    nonisolated private static func claudeLineMatters(_ o: [String: Any]) -> Bool {
        guard o["type"] as? String == "stream_event" else { return true }
        if o["parent_tool_use_id"] as? String != nil { return false }
        guard let event = o["event"] as? [String: Any] else { return false }
        switch event["type"] as? String {
        case "content_block_delta":
            let kind = (event["delta"] as? [String: Any])?["type"] as? String
            return kind == "text_delta" || kind == "thinking_delta"
        case "content_block_stop", "message_delta", "message_stop":
            return false
        default:
            return true
        }
    }

    /// `ToolCall.fromClaude` for every call a line carries — an Edit's
    /// LCS diff, a Write's whole file split into lines, the sorted-keys
    /// input JSON — on the transport queue instead of the main thread.
    nonisolated private static func precomputeClaudeCalls(
        _ o: [String: Any]
    ) -> [String: ToolCall] {
        var out: [String: ToolCall] = [:]
        switch o["type"] as? String {
        case "assistant":
            guard o["parent_tool_use_id"] as? String == nil,
                  let message = o["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { break }
            for block in content where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String else { continue }
                out[id] = ToolCall.fromClaude(
                    id: id, name: block["name"] as? String ?? "tool",
                    input: block["input"] as? [String: Any] ?? [:]
                )
            }
        case "control_request":
            guard let id = o["request_id"] as? String,
                  let request = o["request"] as? [String: Any],
                  let subtype = request["subtype"] as? String,
                  subtype == "can_use_tool" || subtype == "permission"
            else { break }
            out["request:" + id] = ToolCall.fromClaude(
                id: request["tool_use_id"] as? String ?? id,
                name: request["tool_name"] as? String ?? "tool",
                input: request["input"] as? [String: Any] ?? [:]
            )
        default:
            break
        }
        return out
    }

    private func handleClaude(_ o: [String: Any], calls: [String: ToolCall] = [:]) {
        switch o["type"] as? String {
        case "system":
            switch o["subtype"] as? String {
            case "init":
                if let id = o["session_id"] as? String { sessionID = id }
                if let list = o["mcp_servers"] as? [[String: Any]] {
                    mcpServers = list.compactMap(SessionMCP.init)
                    // Init reports most as "pending"; the live status
                    // lands a beat later.
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        self?.refreshMCP()
                    }
                }
            case "thinking_tokens":
                // The CLI's own running estimate for the open thinking
                // block — the same number the terminal's spinner shows.
                // Batched like `streamText`: the estimate ticks per event
                // for minutes on a long think.
                if let n = o["estimated_tokens"] as? Int { noteThinkingTokens(n) }
            case "background_tasks_changed":
                let tasks = (o["tasks"] as? [[String: Any]] ?? []).compactMap { task in
                    (task["task_id"] as? String).map {
                        BackgroundTask(
                            id: $0,
                            isAgent: task["task_type"] as? String == "local_agent"
                        )
                    }
                }
                if tasks != backgroundTasks { backgroundTasks = tasks }
                if !hasBackgroundAgent, backgroundActivity != nil { backgroundActivity = nil }
                // The sidebar's busy badge covers a working subagent too.
                ChatSessionHub.shared.noteActivity()
            case "task_notification":
                if !running { expectTurn() }
            case "task_progress":
                if let text = o["description"] as? String, !text.isEmpty,
                   text != backgroundActivity {
                    backgroundActivity = text
                }
            default:
                break
            }
        case "stream_event":
            // Subagent traffic is not the reply (see "assistant" below).
            guard o["parent_tool_use_id"] as? String == nil,
                  let event = o["event"] as? [String: Any] else { return }
            resumeAutonomousTurn()
            switch event["type"] as? String {
            case "content_block_start":
                // A thinking block opening shows "Thinking…" at once, before
                // the first token estimate; any other block ends the phase.
                // Every write guarded: a @Published set publishes even
                // when the value is unchanged.
                let block = event["content_block"] as? [String: Any]
                let kind = block?["type"] as? String
                pendingThinkingTokens = nil
                let tokens = kind == "thinking" ? (thinkingTokens ?? 0) : nil
                if thinkingTokens != tokens { thinkingTokens = tokens }
                thinkingText = ""
                if thinkingLabel != nil { thinkingLabel = nil }
                switch kind {
                case "tool_use":
                    setActivity(Self.toolActivity(block?["name"] as? String ?? "tool", nil))
                case "text":
                    setActivity("Writing")
                default:
                    break
                }
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any] else { return }
                switch delta["type"] as? String {
                case "text_delta":
                    if let text = delta["text"] as? String { appendStream(text) }
                case "thinking_delta":
                    // The summary streams in; its first sentence is the
                    // live description of what this step is doing.
                    if let text = delta["thinking"] as? String, !text.isEmpty {
                        thinkingText += text
                        let brief = ChatArchive.thinkingBrief(thinkingText)
                        if !brief.isEmpty, brief != thinkingLabel { thinkingLabel = brief }
                    }
                default:
                    break
                }
            default:
                break
            }
        case "assistant":
            // A subagent's messages arrive on the same stream, tagged with
            // the Agent call that spawned it — and keep arriving after the
            // turn's `result` when it runs in the background. They are NOT
            // the reply: the transcript files them as sidechains, so taking
            // them here put text in the live turn that vanished on the
            // re-read, wiped the main reply's streaming tail, and fed a
            // subagent's usage to the context meter (2026-10-01).
            guard o["parent_tool_use_id"] as? String == nil,
                  let message = o["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { return }
            resumeAutonomousTurn()
            captureUsage(
                message["usage"] as? [String: Any],
                model: message["model"] as? String
            )
            for block in content {
                switch block["type"] as? String {
                case "text":
                    if let text = block["text"] as? String, !text.isEmpty {
                        // One publish: the finished block replaces the
                        // streamed copy in the same render.
                        streamBuffer = ""
                        var blocks = liveBlocks
                        blocks.append(.text(text))
                        liveBlocks = blocks
                        streamText = ""
                    }
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    let input = block["input"] as? [String: Any]
                    let call = (block["id"] as? String).flatMap { calls[$0] }
                        ?? ToolCall.fromClaude(
                            id: block["id"] as? String ?? UUID().uuidString,
                            name: name, input: input ?? [:]
                        )
                    liveBlocks.append(.tool(call))
                    setActivity(Self.toolActivity(name, input))
                    // The CLI's own plan tool pins like Houston's.
                    if name == "TodoWrite" { pinTasks(call.todos) }
                case "thinking":
                    // A finished thinking block becomes a step in the
                    // run (same as the transcript parser), so the
                    // accordion shows what each think was about.
                    if let text = block["thinking"] as? String,
                       !ChatArchive.thinkingBrief(text).isEmpty {
                        liveBlocks.append(.tool(.thinking(text: text)))
                    }
                default:
                    break
                }
            }
        case "user":
            // A tool's result (verified live 2026-10-21): `tool_result`
            // blocks keyed by the call id, plus the structured
            // `tool_use_result` beside the message — the same object the
            // transcript stores as `toolUseResult`. Lands on the call's
            // card in the live turn; subagent results (a parent id) are
            // the subagent's business.
            guard o["parent_tool_use_id"] as? String == nil,
                  let message = o["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { return }
            for block in content where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String,
                      let index = liveBlocks.firstIndex(where: {
                          if case let .tool(call) = $0 { return call.id == id }
                          return false
                      }),
                      case var .tool(call) = liveBlocks[index] else { continue }
                call.applyClaudeResult(block: block, structured: o["tool_use_result"])
                liveBlocks[index] = .tool(call)
            }
        case "control_response":
            // A refused live switch (`applyPick`): the process kept its
            // old setting, so forget the key — the next send (or right
            // now, when idle) respawns with the pick instead.
            if let response = o["response"] as? [String: Any],
               let id = response["request_id"] as? String,
               let model = liveSwitchRequests.removeValue(forKey: id),
               response["subtype"] as? String == "error" {
                claudeModelKey = nil
                if !running, !turnImminent, backgroundTasks.isEmpty {
                    ensureClaudeTransport(model: model)
                }
                return
            }
            // Answers to OUR control requests; only mcp_status carries a
            // payload Houston reads.
            if let response = o["response"] as? [String: Any],
               let body = response["response"] as? [String: Any],
               let list = body["mcpServers"] as? [[String: Any]] {
                let servers = list.compactMap(SessionMCP.init)
                if servers != mcpServers { mcpServers = servers }
                if servers.contains(where: { $0.status == "pending" }) {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        self?.refreshMCP()
                    }
                }
            }
        case "control_request":
            guard let id = o["request_id"] as? String,
                  let request = o["request"] as? [String: Any] else { return }
            let subtype = request["subtype"] as? String
            if subtype == "mcp_message" {
                // The host app's in-process MCP server.
                let message = request["message"] as? [String: Any] ?? [:]
                let answer: [String: Any]
                if let server = ChatEngine.toolServer,
                   request["server_name"] as? String == server.name {
                    answer = server.handle(message, session: self, projectPath: projectPath)
                } else {
                    var error: [String: Any] = [
                        "jsonrpc": "2.0",
                        "error": ["code": -32601, "message": "Unknown server"],
                    ]
                    if let mid = message["id"] { error["id"] = mid }
                    answer = error
                }
                transport?.write([
                    "type": "control_response",
                    "response": [
                        "subtype": "success", "request_id": id,
                        "response": ["mcp_response": answer],
                    ],
                ])
                return
            }
            if subtype == "can_use_tool" || subtype == "permission" {
                let tool = request["tool_name"] as? String ?? "tool"
                let input = request["input"] as? [String: Any]
                // AskUserQuestion and ExitPlanMode reach the client as
                // permission requests for those tools (the SDK's own
                // route): the answer rides back as `updatedInput`, a
                // rejected plan as a deny with the feedback. The call
                // (diff and all) was built off-main; its input JSON is the
                // echo (key order is irrelevant — it's parsed back).
                let call = calls["request:" + id] ?? ToolCall.fromClaude(
                    id: request["tool_use_id"] as? String ?? id, name: tool, input: input ?? [:]
                )
                let inputJSON = input == nil ? nil : call.inputJSON
                let kind: ApprovalRequest.Kind = switch tool {
                case "AskUserQuestion": .question
                case "ExitPlanMode": .plan
                default: .permission
                }
                approval = ApprovalRequest(
                    id: id,
                    title: kind == .permission ? "Allow \(call.title)?"
                        : (kind == .plan ? "Ready to start?" : "Claude has a question"),
                    detail: Self.toolDetail(input),
                    claudeInputJSON: inputJSON,
                    kind: kind,
                    call: call,
                    codexIDRaw: nil
                )
                autoApproveIfFull()
            } else {
                // Unknown control traffic must not hang the CLI.
                transport?.write([
                    "type": "control_response",
                    "response": [
                        "subtype": "error", "request_id": id,
                        "error": "unsupported in Houston",
                    ],
                ])
            }
        case "control_cancel_request":
            if let id = o["request_id"] as? String, approval?.id == id {
                approval = nil
            }
        case "result":
            // Do NOT capture result.usage as context occupancy: it is
            // CUMULATIVE across every API call in the turn (verified
            // against the live CLI — a 3-call turn reported ~86k there
            // vs ~29k real footprint), so it inflated the meter after
            // every multi-tool turn and tripped rollover far too early.
            // The last assistant message's usage is the true footprint.
            // result.modelUsage does carry the model's exact context
            // window, though — take that over the allowlist guess.
            if let modelUsage = o["modelUsage"] as? [String: [String: Any]] {
                let entry = contextModel.flatMap { model in
                    modelUsage[model] ?? modelUsage.values.first {
                        $0["canonicalModel"] as? String == model
                    }
                }
                if let window = entry?["contextWindow"] as? Int, window > 0 {
                    reportedWindow = window
                }
            }
            let subtype = o["subtype"] as? String
            // The CLI's own words first ("Invalid API key · Please run
            // /login"): `result` carries the message on an error subtype,
            // `errors` the list — a bare "(error_during_execution)" hid
            // every auth failure from `needsLogin` (2026-10-23).
            var detail = (o["result"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty, let errors = o["errors"] as? [String] {
                detail = errors.joined(separator: " ")
            }
            let failed = !(subtype == "success" || interrupting)
                || (o["is_error"] as? Bool == true && !interrupting)
            endTurn(error: failed
                ? (detail.isEmpty ? "The turn failed (\(subtype ?? "unknown"))." : detail)
                : nil)
        default:
            break
        }
    }

    // MARK: Codex driver

    private func sendCodex(text: String, model: ChatModelChoice) {
        // A local model needs its server answering before codex tries to
        // connect; the check is instant when it's already up.
        if model.provider == LocalModelStore.mlxProviderID {
            Task { [weak self] in
                let up = await LocalModelStore.shared.ensureMLXRunning()
                guard let self else { return }
                if up {
                    self.sendCodexNow(text: text, model: model)
                } else {
                    self.fail("MLX Core's server didn't start "
                        + "(port \(LocalModelStore.mlxPort)).")
                }
            }
        } else {
            sendCodexNow(text: text, model: model)
        }
    }

    private func sendCodexNow(text: String, model: ChatModelChoice) {
        guard ensureCodexTransport(model: model) else { return }
        if threadReady {
            startCodexTurn(text: text, model: model)
        } else {
            queuedTurns.append((text, model))
        }
    }

    /// The codex app-server, spawned + initialized + thread started (or
    /// resumed) if absent. Shared by `sendCodexNow` and `warmUp`.
    @discardableResult
    private func ensureCodexTransport(model: ChatModelChoice) -> Bool {
        if transport == nil || transport?.isRunning != true
            || codexProviderKey != model.provider {
            transport?.terminate()
            threadReady = false
            guard let binary = AgentTransport.resolveBinary("codex") else {
                fail("codex CLI not found on PATH")
                return false
            }
            var arguments = ["app-server"]
            var extraEnv: [String: String] = [:]
            if model.provider == LocalModelStore.mlxProviderID {
                arguments += [
                    "-c", "model_providers.mlx.name=MLX Core",
                    "-c", "model_providers.mlx.base_url=\(LocalModelStore.mlxBaseURL)",
                    // codex dropped the chat wire API; MLX Core serves
                    // /v1/responses natively, so "responses" is correct.
                    "-c", "model_providers.mlx.wire_api=responses",
                ]
            } else if let providerID = model.provider,
                      let provider = ChatProvider.by(id: providerID) {
                // A cloud provider (Grok, DeepSeek, …) on the same rail
                // as MLX: config overrides + the API key in the env.
                arguments += [
                    "-c", "model_providers.\(provider.id).name=\(provider.name)",
                    "-c", "model_providers.\(provider.id).base_url=\(provider.baseURL)",
                    "-c", "model_providers.\(provider.id).env_key=\(provider.envKey)",
                    "-c", "model_providers.\(provider.id).wire_api=responses",
                ]
                if let key = ProviderAuthStore.shared.key(for: provider.id) {
                    extraEnv[provider.envKey] = key
                } else {
                    fail("No \(provider.name) API key — sign in from the "
                        + "model menu first.")
                    return false
                }
            }
            let transport = AgentTransport()
            wire(transport)
            do {
                try transport.start(
                    binary: binary, arguments: arguments, cwd: projectPath,
                    extraEnvironment: extraEnv
                )
            } catch {
                fail(error.localizedDescription)
                return false
            }
            self.transport = transport
            codexProviderKey = model.provider
            rpcCounter += 1
            transport.write([
                "jsonrpc": "2.0", "id": rpcCounter, "method": "initialize",
                "params": ["clientInfo": [
                    "name": "houston", "title": "Houston", "version": "1.0",
                ]],
            ])
            transport.write(["jsonrpc": "2.0", "method": "initialized"])
            rpcCounter += 1
            startRequestID = rpcCounter
            var params: [String: Any] = ["cwd": projectPath]
            if let provider = model.provider {
                params["modelProvider"] = provider
                if let arg = model.arg { params["model"] = arg }
            }
            if let id = sessionID {
                params["threadId"] = id
                transport.write([
                    "jsonrpc": "2.0", "id": rpcCounter, "method": "thread/resume",
                    "params": params,
                ])
            } else {
                transport.write([
                    "jsonrpc": "2.0", "id": rpcCounter, "method": "thread/start",
                    "params": params,
                ])
            }
        }
        return true
    }

    private func startCodexTurn(text: String, model: ChatModelChoice) {
        guard let sessionID else { return }
        var params: [String: Any] = [
            "threadId": sessionID,
            "input": [["type": "text", "text": text]],
        ]
        if let arg = model.arg { params["model"] = arg }
        if let effort = model.effort { params["effort"] = effort }
        // Approval + sandbox ride every turn (they persist onto later
        // turns, but sending them each time keeps mid-chat switches live).
        switch model.permission {
        case .ask:
            params["approvalPolicy"] = "on-request"
        case .edits, .auto:
            // codex has no auto mode (the menu hides it); a carried
            // pick runs as Allow edits.
            params["approvalPolicy"] = "never"
            params["sandboxPolicy"] = ["type": "workspaceWrite"]
        case .full:
            params["approvalPolicy"] = "never"
            params["sandboxPolicy"] = ["type": "dangerFullAccess"]
        }
        rpcCounter += 1
        transport?.write([
            "jsonrpc": "2.0", "id": rpcCounter, "method": "turn/start",
            "params": params,
        ])
    }

    private func handleCodex(_ o: [String: Any], raw: Data) {
        let method = o["method"] as? String
        let hasID = o["id"] != nil
        if let method, hasID {
            handleCodexServerRequest(method: method, o: o, raw: raw)
        } else if let method {
            handleCodexNotification(method: method, o: o)
        } else if hasID {
            handleCodexResponse(o)
        }
    }

    private func handleCodexResponse(_ o: [String: Any]) {
        guard let id = o["id"] as? Int else { return }
        if let error = o["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "app-server error"
            if id == startRequestID {
                fail(message)
            } else {
                lastError = message
            }
            return
        }
        guard id == startRequestID,
              let result = o["result"] as? [String: Any] else { return }
        if let thread = result["thread"] as? [String: Any],
           let threadID = thread["id"] as? String {
            sessionID = threadID
        }
        threadReady = true
        let queued = queuedTurns
        queuedTurns = []
        for (text, model) in queued { startCodexTurn(text: text, model: model) }
    }

    private func handleCodexNotification(method: String, o: [String: Any]) {
        let params = o["params"] as? [String: Any] ?? [:]
        switch method {
        case "item/agentMessage/delta":
            if let delta = params["delta"] as? String { appendStream(delta) }
        case "item/started":
            // Only the loader label reads this; chips land on completion.
            guard let item = params["item"] as? [String: Any] else { return }
            switch item["type"] as? String {
            case "commandExecution":
                activity = (item["command"] as? String).map {
                    Self.toolActivity("Bash", ["command": $0])
                } ?? "Running a command"
            case "fileChange": activity = "Editing files"
            case "agentMessage": activity = "Writing"
            case "reasoning": activity = "Thinking"
            case "webSearch": activity = "Searching the web"
            case "mcpToolCall": activity = "Using \(item["tool"] as? String ?? "a tool")"
            default: break
            }
        case "item/completed":
            guard let item = params["item"] as? [String: Any] else { return }
            switch item["type"] as? String {
            case "agentMessage":
                streamBuffer = ""
                if let text = item["text"] as? String, !text.isEmpty {
                    liveBlocks.append(.text(text))
                }
                streamText = ""
            case "commandExecution":
                let command = item["command"] as? String ?? ""
                var call = ToolCall(
                    id: item["id"] as? String ?? UUID().uuidString, name: "Shell",
                    kind: .shell, title: "Run " + ChatArchive.condense(command),
                    detail: command, status: .done
                )
                call.command = command
                // Present when the app-server reports it; absent fields
                // leave the card at its chip.
                if let out = item["aggregatedOutput"] as? String, !out.isEmpty {
                    let (kept, cut) = ToolCall.capped(out)
                    call.output = kept
                    call.outputTruncated = cut
                }
                if let code = item["exitCode"] as? Int, code != 0 {
                    call.isError = true
                    call.status = .failed
                }
                liveBlocks.append(.tool(call))
            case "fileChange":
                let changes = item["changes"] as? [[String: Any]] ?? []
                let paths = changes.compactMap { $0["path"] as? String }
                    .map { ($0 as NSString).lastPathComponent }
                var call = ToolCall(
                    id: item["id"] as? String ?? UUID().uuidString, name: "Edit",
                    kind: .edit,
                    title: paths.count == 1 ? "Edit " + paths[0]
                        : (paths.isEmpty ? "Edited files" : "Edited \(paths.count) files"),
                    detail: paths.joined(separator: ", "), status: .done
                )
                // A unified diff string per change, when the server
                // provides one.
                let diffs = changes.compactMap { $0["diff"] as? String }
                if !diffs.isEmpty { call.output = diffs.joined(separator: "\n") }
                liveBlocks.append(.tool(call))
            case "mcpToolCall":
                liveBlocks.append(.tool(.simple(
                    id: item["id"] as? String ?? UUID().uuidString,
                    name: item["tool"] as? String ?? "MCP",
                    detail: item["server"] as? String ?? ""
                )))
            case "webSearch":
                liveBlocks.append(.tool(.simple(
                    id: item["id"] as? String ?? UUID().uuidString,
                    name: "WebSearch", detail: item["query"] as? String ?? "", kind: .search
                )))
            default:
                break
            }
        case "turn/started":
            if let turn = params["turn"] as? [String: Any] {
                currentTurnID = turn["id"] as? String
            }
        case "turn/completed":
            var failure: String?
            if let turn = params["turn"] as? [String: Any],
               let error = turn["error"] as? [String: Any] {
                failure = error["message"] as? String ?? "The turn failed."
            }
            endTurn(error: interrupting ? nil : failure)
        case "error":
            let message = (params["error"] as? [String: Any])?["message"] as? String
                ?? params["message"] as? String
            if running { endTurn(error: message ?? "app-server error") }
        default:
            break
        }
    }

    private func handleCodexServerRequest(
        method: String, o: [String: Any], raw: Data
    ) {
        // The JSON-RPC id must be echoed exactly (number or string) — cut
        // it out of the raw line instead of round-tripping types.
        let idRaw: String = {
            if let n = o["id"] as? Int { return String(n) }
            if let s = o["id"] as? String { return "\"\(s)\"" }
            return "null"
        }()
        let params = o["params"] as? [String: Any] ?? [:]
        switch method {
        case "item/commandExecution/requestApproval":
            approval = ApprovalRequest(
                id: idRaw,
                title: "Run command?",
                detail: params["command"] as? String
                    ?? (params["reason"] as? String ?? ""),
                claudeInputJSON: nil,
                codexIDRaw: idRaw
            )
            autoApproveIfFull()
        case "item/fileChange/requestApproval":
            approval = ApprovalRequest(
                id: idRaw,
                title: "Apply file changes?",
                detail: params["reason"] as? String ?? "",
                claudeInputJSON: nil,
                codexIDRaw: idRaw
            )
            autoApproveIfFull()
        default:
            transport?.writeRaw(
                #"{"jsonrpc":"2.0","id":\#(idRaw),"error":{"code":-32601,"message":"unsupported in Houston"}}"#
            )
        }
    }

    // MARK: Gemini driver (ACP — Zed's Agent Client Protocol)

    private func sendACP(text: String, model: ChatModelChoice) {
        guard ensureACPTransport(model: model) else { return }
        acpTurnUser = text
        acpTurnBlocks = []
        if acpSessionReady {
            startACPTurn(text: text)
        } else {
            acpQueuedPrompts.append(text)
        }
    }

    /// The `gemini --acp` process, spawned + initialized + session opened
    /// (new, or loaded when resuming a known id). Pinned to its launch
    /// model — a model change respawns, same as claude.
    @discardableResult
    private func ensureACPTransport(model: ChatModelChoice) -> Bool {
        let modelKey = model.arg ?? ""
        if transport == nil || transport?.isRunning != true
            || acpModelKey != modelKey {
            transport?.terminate()
            acpSessionReady = false
            acpSetModelID = nil
            // The ACP harnesses spawn a stdio agent; only the command and
            // its flags differ. Gemini: `gemini --acp -m <model>`. Grok
            // Build: `grok --model <model> agent stdio` (global flags lead
            // the subcommand). Pi: `pi-acp`, no model flag — the model is
            // set after session open (see `acpPendingModelArg`).
            let cli: String
            var arguments: [String]
            var extraEnv: [String: String] = [:]
            acpPendingModelArg = nil
            switch harness {
            case .grok:
                cli = "grok"
                arguments = []
                if let arg = model.arg { arguments += ["--model", arg] }
                arguments += ["agent", "stdio"]
            case .pi:
                cli = "pi-acp"
                arguments = []
                acpPendingModelArg = model.arg
                // Only the SELECTED model's provider key rides the spawn
                // (the pi id's prefix names it) — handing a third-party
                // CLI every stored key at once was over-sharing. Pi's own
                // credential store (~/.pi) covers everything else.
                // "oauth" is Houston's marker for CLI-held credentials,
                // not a key — never exported.
                let piPrefix = model.arg?.split(separator: "/").first
                    .map(String.init)
                let providerID: String? = switch piPrefix {
                case "xai": "xai"
                case "google": "gemini"
                case "deepseek": "deepseek"
                default: nil
                }
                if let providerID,
                   let provider = ChatProvider.by(id: providerID),
                   let key = ProviderAuthStore.shared.key(for: provider.id),
                   key != "oauth" {
                    extraEnv[provider.envKey] = key
                }
            default:
                cli = "gemini"
                arguments = ["--acp"]
                if let arg = model.arg { arguments += ["-m", arg] }
            }
            guard let binary = AgentTransport.resolveBinary(cli) else {
                switch harness {
                case .grok:
                    fail("Grok CLI not found — install it with "
                        + "`curl -fsSL https://x.ai/cli/install.sh | bash`.")
                case .pi:
                    fail("Pi not found — install it with `npm install -g "
                        + "@earendil-works/pi-coding-agent pi-acp`.")
                default:
                    fail("gemini CLI not found — install it with "
                        + "`brew install gemini-cli`.")
                }
                return false
            }
            let transport = AgentTransport()
            wire(transport)
            do {
                try transport.start(
                    binary: binary, arguments: arguments, cwd: projectPath,
                    extraEnvironment: extraEnv
                )
            } catch {
                fail(error.localizedDescription)
                return false
            }
            self.transport = transport
            acpModelKey = modelKey
            // ACP handshake: initialize, then open the session. The
            // session/new (or /load) response readies the turn queue.
            rpcCounter += 1
            transport.write([
                "jsonrpc": "2.0", "id": rpcCounter, "method": "initialize",
                "params": [
                    "protocolVersion": 1,
                    "clientCapabilities": [
                        "fs": ["readTextFile": false, "writeTextFile": false],
                    ],
                ],
            ])
            rpcCounter += 1
            acpNewSessionID = rpcCounter
            var params: [String: Any] = ["cwd": projectPath, "mcpServers": []]
            if let id = sessionID {
                params["sessionId"] = id
                transport.write([
                    "jsonrpc": "2.0", "id": rpcCounter, "method": "session/load",
                    "params": params,
                ])
            } else {
                transport.write([
                    "jsonrpc": "2.0", "id": rpcCounter, "method": "session/new",
                    "params": params,
                ])
            }
        }
        return true
    }

    private func markACPSessionReady() {
        acpSessionReady = true
        let queued = acpQueuedPrompts
        acpQueuedPrompts = []
        for text in queued { startACPTurn(text: text) }
    }

    private func startACPTurn(text: String) {
        guard let sessionID else { return }
        rpcCounter += 1
        acpPromptID = rpcCounter
        transport?.write([
            "jsonrpc": "2.0", "id": rpcCounter, "method": "session/prompt",
            "params": [
                "sessionId": sessionID,
                "prompt": [["type": "text", "text": text]],
            ],
        ])
    }

    private func handleACP(_ o: [String: Any]) {
        let method = o["method"] as? String
        let hasID = o["id"] != nil
        if let method, hasID {
            handleACPServerRequest(method: method, o: o)
        } else if let method {
            handleACPNotification(method: method, o: o)
        } else if hasID {
            handleACPResponse(o)
        }
    }

    private func handleACPResponse(_ o: [String: Any]) {
        guard let id = o["id"] as? Int else { return }
        if let error = o["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "Agent error"
            if id == acpNewSessionID || id == acpSetModelID {
                fail(message)
            } else if running {
                endTurn(error: message)
            } else {
                lastError = message
            }
            return
        }
        let result = o["result"] as? [String: Any]
        if id == acpNewSessionID {
            if let newID = result?["sessionId"] as? String { sessionID = newID }
            // Pi: pin the chosen model before any prompt runs. The queue
            // stays held until set_config_option answers — a prompt sent
            // alongside could race onto pi's default model.
            if harness == .pi, let arg = acpPendingModelArg, let sessionID {
                rpcCounter += 1
                acpSetModelID = rpcCounter
                transport?.write([
                    "jsonrpc": "2.0", "id": rpcCounter,
                    "method": "session/set_config_option",
                    "params": [
                        "sessionId": sessionID,
                        "configId": "model",
                        "value": arg,
                    ],
                ])
                return
            }
            markACPSessionReady()
        } else if id == acpSetModelID {
            acpSetModelID = nil
            markACPSessionReady()
        } else if id == acpPromptID {
            // The prompt request resolves once the whole turn is done; its
            // stopReason distinguishes a clean finish from a refusal.
            let stop = result?["stopReason"] as? String
            let failure = (stop == "refusal") ? "The model declined to answer." : nil
            finishACPTurn(error: interrupting ? nil : failure)
        }
    }

    private func handleACPNotification(method: String, o: [String: Any]) {
        guard method == "session/update",
              let params = o["params"] as? [String: Any],
              let update = params["update"] as? [String: Any] else { return }
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            if let text = acpChunkText(update["content"]) {
                appendStream(text)
                // Per chunk — an unguarded set re-rendered the live turn
                // at the token rate, defeating the stream batching.
                setActivity("Writing")
            }
        case "agent_thought_chunk":
            setActivity("Thinking")
        case "tool_call":
            // Flush any streamed text into a block first so tool chips land
            // in order.
            flushACPStream()
            let title = update["title"] as? String
                ?? (update["kind"] as? String ?? "Tool")
            activity = title
            let acpKind: ToolCall.Kind = switch update["kind"] as? String {
            case "read": .read
            case "edit", "delete", "move": .edit
            case "search": .search
            case "execute": .shell
            case "fetch": .fetch
            case "think": .think
            default: .other
            }
            let block = ChatMessage.Block.tool(ToolCall(
                id: update["toolCallId"] as? String ?? UUID().uuidString,
                name: acpToolName(update["kind"] as? String),
                kind: acpKind, title: title, status: .done
            ))
            liveBlocks.append(block)
            acpTurnBlocks.append(block)
        case "usage_update":
            // ACP publishes live context occupancy: `used` tokens of a
            // `size` window — a real meter, unlike codex.
            if let used = update["used"] as? Int, used > 0 {
                contextTokens = used
            }
            if let size = update["size"] as? Int, size > 0 {
                reportedWindow = size
            }
        default:
            // agent_thought_chunk, plan, available_commands_update, … —
            // not surfaced in the transcript.
            break
        }
    }

    private func handleACPServerRequest(method: String, o: [String: Any]) {
        let idRaw: String = {
            if let n = o["id"] as? Int { return String(n) }
            if let s = o["id"] as? String { return "\"\(s)\"" }
            return "null"
        }()
        let params = o["params"] as? [String: Any] ?? [:]
        switch method {
        case "session/request_permission":
            let options = params["options"] as? [[String: Any]] ?? []
            let toolCall = params["toolCall"] as? [String: Any]
            approval = ApprovalRequest(
                id: idRaw,
                title: toolCall?["title"] as? String ?? "Allow this action?",
                detail: acpToolName((toolCall?["kind"]) as? String),
                claudeInputJSON: nil,
                codexIDRaw: nil,
                geminiIDRaw: idRaw,
                geminiAllowOption: acpAllowOption(options),
                geminiDenyOption: acpDenyOption(options)
            )
        default:
            // Houston advertised no fs capability, so read/write requests
            // shouldn't arrive — refuse anything unexpected cleanly.
            transport?.writeRaw(
                #"{"jsonrpc":"2.0","id":\#(idRaw),"error":{"code":-32601,"message":"unsupported in Houston"}}"#
            )
        }
    }

    /// A completed ACP turn: flush the stream, persist the exchange to
    /// Houston's own transcript, then run the shared end-of-turn logic.
    private func finishACPTurn(error: String?) {
        flushACPStream()
        if error == nil, let user = acpTurnUser, let id = sessionID,
           !acpTurnBlocks.isEmpty {
            ChatArchive.appendACPTurn(
                projectPath: projectPath, id: id, harness: harness,
                user: user, assistant: acpTurnBlocks
            )
        }
        acpTurnUser = nil
        acpTurnBlocks = []
        endTurn(error: error)
    }

    private func flushACPStream() {
        flushStream()
        guard !streamText.isEmpty else { return }
        let block = ChatMessage.Block.text(streamText)
        liveBlocks.append(block)
        acpTurnBlocks.append(block)
        resetStream()
    }

    /// An ACP content chunk's text — `content` is a single ContentBlock
    /// (`{type:"text", text}`); non-text parts (images, audio) are skipped.
    private func acpChunkText(_ content: Any?) -> String? {
        guard let block = content as? [String: Any],
              block["type"] as? String == "text" else { return nil }
        return block["text"] as? String
    }

    /// ACP tool `kind` → a friendly chip name.
    private func acpToolName(_ kind: String?) -> String {
        switch kind {
        case "read": "Read"
        case "edit": "Edit"
        case "delete": "Delete"
        case "move": "Move"
        case "search": "Search"
        case "execute": "Shell"
        case "fetch": "Fetch"
        case "think": "Think"
        default: "Tool"
        }
    }

    /// Pick the option id that means "allow": prefer a one-shot approval,
    /// else the first non-reject/non-cancel option.
    private func acpAllowOption(_ options: [[String: Any]]) -> String? {
        let ids = options.compactMap { $0["optionId"] as? String }
        return ids.first { $0 == "proceed_once" }
            ?? ids.first { $0.hasPrefix("proceed") }
            ?? ids.first { !$0.contains("cancel") && !$0.contains("reject") }
    }

    private func acpDenyOption(_ options: [[String: Any]]) -> String? {
        let ids = options.compactMap { $0["optionId"] as? String }
        return ids.first { $0 == "cancel" }
            ?? ids.first { $0.contains("reject") || $0.contains("cancel") }
    }

    // MARK: Shared plumbing

    private func wire(_ transport: AgentTransport) {
        let harness = self.harness
        transport.onLine = { [weak self] line in
            guard let self,
                  let o = (try? JSONSerialization.jsonObject(with: line))
                    as? [String: Any] else { return }
            // Claude: drop what the main actor would only discard, and do
            // the expensive tool-call conversion here. Both happen BEFORE
            // the hop, so lines still cross one Task per line, in order.
            var calls: [String: ToolCall] = [:]
            if harness == .claude {
                guard Self.claudeLineMatters(o) else { return }
                calls = Self.precomputeClaudeCalls(o)
            }
            // Cross to the main actor with the parsed payload boxed; the
            // transport queue owns nothing UI-visible.
            let box = UncheckedBox(value: o, calls: calls)
            Task { @MainActor in
                switch self.harness {
                case .claude: self.handleClaude(box.value, calls: box.calls)
                case .codex: self.handleCodex(box.value, raw: line)
                case .gemini, .grok, .pi: self.handleACP(box.value)
                }
            }
        }
        transport.onExit = { [weak self] status, stderr in
            guard let self else { return }
            Task { @MainActor in
                guard self.transport != nil else { return }
                self.transport = nil
                self.claudeModelKey = nil
                self.codexProviderKey = nil
                self.acpModelKey = nil
                self.acpSessionReady = false
                self.threadReady = false
                self.backgroundTasks = []
                self.backgroundActivity = nil
                self.turnImminent = false
                if self.running {
                    let detail = stderr.isEmpty ? "exit \(status)" : stderr
                    self.endTurn(error: self.interrupting
                        ? nil : "The agent process died (\(detail)).")
                }
            }
        }
    }

    /// Claude starts turns nobody sent: a background shell or subagent
    /// finishing re-invokes the model AFTER the turn's `result` (verified
    /// against the live CLI 2026-10-01: result → task_notification → a
    /// full new stream → a second result). `running` used to come on only
    /// in `begin`, so that work streamed in with no working row, and the
    /// absorb of the first turn (`clearTurn`, gated on `running`) wiped it
    /// mid-flight. Any main-thread stream activity while idle is such a
    /// turn. It continues the live exchange when that hasn't been absorbed
    /// yet — the transcript merges it into the same reply too, since the
    /// notification isn't a user message there.
    private func resumeAutonomousTurn() {
        if turnImminent { turnImminent = false }
        guard !running else { return }
        running = true
        interrupting = false
        activity = nil
        lastUsed = Date()
        ChatSessionHub.shared.noteActivity()
    }

    private func expectTurn() {
        turnImminent = true
        imminentToken += 1
        let token = imminentToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.imminentToken == token else { return }
            self.turnImminent = false
        }
    }

    private func endTurn(error: String?) {
        running = false
        turnImminent = false
        interrupting = false
        approval = nil
        pendingThinkingTokens = nil
        thinkingTokens = nil
        thinkingLabel = nil
        thinkingText = ""
        activity = nil
        flushStream()
        currentTurnID = nil
        lastUsed = Date()
        if let error {
            lastError = error
            // A signed-out failure: re-check the CLI's auth so the composer
            // and status bar offer sign-in too, not just this card.
            if harness == .claude, needsLogin {
                ClaudeAuthStore.shared.noteAuthFailure()
            }
        }
        completedTurns += 1
        ChatSessionHub.shared.noteActivity()
        // The transcript now holds the finished exchange — put it in the
        // sidebar immediately, even when no chat view is mounted.
        reindex(projectPath)
        // A finished OR stopped turn fires the next held message
        // (2026-09-21: Stop with a queue means "skip to what's waiting",
        // not "halt everything" — an empty queue still just halts). Only
        // an errored turn holds, so messages don't launch into the
        // failed state — or wipe the error the user hasn't seen yet.
        if error == nil {
            drainQueue()
        }
        // A pick made mid-turn: apply it now that nothing runs.
        if !running, let pick = pendingPick {
            applyPick(pick)
        }
    }

    /// This chat's file changed: a known file just moves its own row
    /// (`touch`); a draft's (not keyed yet) needs the full re-index that
    /// finds the new file.
    private func reindex(_ project: String) {
        if let file = modelMemoryKey {
            ChatIndexStore.shared.touch(project: project, file: file)
        } else {
            ChatIndexStore.shared.refresh(project, force: true)
        }
    }

    /// The queued bubble's ⬆ — run this held message NOW: it jumps to
    /// the front, and a running turn is interrupted (its end drains the
    /// queue, which now leads with this message).
    public func sendQueuedNow(_ id: UUID) {
        guard let index = queued.firstIndex(where: { $0.id == id }) else { return }
        let item = queued.remove(at: index)
        queued.insert(item, at: 0)
        if running {
            interrupt()
        } else {
            drainQueue()
        }
    }

    private func fail(_ message: String) {
        running = false
        pendingUserText = nil
        lastError = message
    }

    /// `activity` only when it changes — it's read by the live turn's
    /// whole view tree.
    private func setActivity(_ value: String?) {
        if activity != value { activity = value }
    }

    /// The CLI's thinking estimate, published at most every 50ms. A
    /// pending value dies with its block (`content_block_start`) or the
    /// turn (`endTurn`), so a late flush can't resurrect a finished think.
    private var pendingThinkingTokens: Int?
    private var thinkingFlushScheduled = false
    private func noteThinkingTokens(_ n: Int) {
        pendingThinkingTokens = n
        guard !thinkingFlushScheduled else { return }
        thinkingFlushScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self else { return }
            self.thinkingFlushScheduled = false
            if let n = self.pendingThinkingTokens, self.thinkingTokens != n {
                self.thinkingTokens = n
            }
            self.pendingThinkingTokens = nil
        }
    }

    /// Buffer a streamed text delta; `revealStep` paces it onto screen.
    private func appendStream(_ text: String) {
        guard !text.isEmpty else { return }
        streamBuffer += text
        guard revealTask == nil else { return }
        revealTask = Task { @MainActor [weak self] in
            // Runs while there's text to show; anything that empties the
            // buffer (a flush, a reset, a finished block) ends it. Weak
            // across each sleep, so a closed chat isn't kept alive.
            while self?.revealTick() == true {
                try? await Task.sleep(nanoseconds: 16_666_667)
            }
            self?.revealTask = nil
        }
    }

    /// One frame of the reveal; whether text is still waiting.
    private func revealTick() -> Bool {
        revealStep()
        return !streamBuffer.isEmpty
    }

    /// Reveal a frame's worth of the buffer. The amount scales with the
    /// backlog — about a sixth of it, so a burst spreads over ~100ms and
    /// the screen never trails the model by more than that — and always
    /// ends on whitespace: a half word that wraps, then un-wraps when
    /// the rest arrives, was its own small jump. A word still arriving
    /// waits for its end, unless the buffer holds a long run with no
    /// break at all (a URL, a hash), which goes out as it is.
    private func revealStep() {
        let backlog = streamBuffer.count
        guard backlog > 0 else { return }
        let take = min(backlog, max(3, (backlog + 5) / 6))
        let target = streamBuffer.index(streamBuffer.startIndex, offsetBy: take)
        let end: String.Index
        if target == streamBuffer.endIndex {
            guard streamBuffer.last?.isWhitespace == true || backlog > 48 else { return }
            end = target
        } else if let space = streamBuffer[target...].firstIndex(where: \.isWhitespace) {
            end = streamBuffer.index(after: space)
        } else if let space = streamBuffer[..<target].lastIndex(where: \.isWhitespace) {
            end = streamBuffer.index(after: space)
        } else if backlog > 48 {
            end = target
        } else {
            return
        }
        streamText += streamBuffer[..<end]
        streamBuffer.removeSubrange(..<end)
    }

    /// Publish everything buffered now — before anything reads
    /// `streamText` as the block's full text. Ends the reveal.
    private func flushStream() {
        guard !streamBuffer.isEmpty else { return }
        streamText += streamBuffer
        streamBuffer = ""
    }

    /// Reset the stream (a block finished, a turn began or ended).
    private func resetStream() {
        streamText = ""
        streamBuffer = ""
    }

    /// A tool call in plain words for the loader row. `input` is nil when
    /// only the name is known yet (the block just opened).
    public nonisolated static func toolActivity(_ name: String, _ input: [String: Any]?) -> String {
        func str(_ key: String) -> String? {
            (input?[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        let file = str("file_path").map { ($0 as NSString).lastPathComponent }
        func clip(_ s: String) -> String {
            let line = s.split(separator: "\n").first.map(String.init) ?? s
            return line.count > 60 ? String(line.prefix(59)) + "…" : line
        }
        switch name {
        case "Read": return file.map { "Reading \($0)" } ?? "Reading a file"
        case "Edit", "MultiEdit", "NotebookEdit":
            return file.map { "Editing \($0)" } ?? "Editing a file"
        case "Write": return file.map { "Writing \($0)" } ?? "Writing a file"
        case "Bash":
            if let d = str("description") { return clip(d) }
            return str("command").map { "Running \(clip($0))" } ?? "Running a command"
        case "Grep": return str("pattern").map { "Searching for \u{201C}\(clip($0))\u{201D}" } ?? "Searching the code"
        case "Glob": return str("pattern").map { "Finding \(clip($0))" } ?? "Finding files"
        case "WebFetch":
            return str("url").flatMap { URL(string: $0)?.host }.map { "Reading \($0)" } ?? "Fetching a page"
        case "WebSearch": return str("query").map { "Searching the web for \u{201C}\(clip($0))\u{201D}" } ?? "Searching the web"
        case "Task", "Agent":
            return str("description").map { "Agent: \(clip($0))" } ?? "Running an agent"
        case "TodoWrite": return "Updating the plan"
        default:
            let detail = toolDetail(input)
            return detail.isEmpty ? "Using \(name)" : "\(name): \(clip(detail))"
        }
    }

    nonisolated private static func toolDetail(_ input: [String: Any]?) -> String {
        guard let input else { return "" }
        for key in ["description", "file_path", "command", "pattern", "query", "url"] {
            if let value = input[key] as? String, !value.isEmpty {
                return String(value.prefix(120))
            }
        }
        return ""
    }
}

/// Sends a non-Sendable JSON dictionary across the queue→MainActor hop;
/// ownership transfers whole, never shared.
private final class UncheckedBox: @unchecked Sendable {
    public let value: [String: Any]
    /// Claude tool calls converted off-main, keyed by tool_use id (an
    /// assistant line's blocks) or `request:<id>` (a permission request).
    public let calls: [String: ToolCall]
    public init(value: [String: Any], calls: [String: ToolCall] = [:]) {
        self.value = value
        self.calls = calls
    }
}

// MARK: - Hub

/// The set of live chat sessions: one per transcript file, plus at most
/// one "draft" (a new chat whose file isn't known yet) per project.
/// Sessions stay warm while their chat is open; everything dies with the
/// app.
@MainActor
public final class ChatSessionHub: ObservableObject {
    public static let shared = ChatSessionHub()

    @Published public private(set) var sessions: [String: ChatAgentSession] = [:]
    @Published public private(set) var drafts: [String: ChatAgentSession] = [:]

    /// Bumped on every session phase change (turn start/end/absorb) —
    /// the sidebar observes it so chat-row badges track working/idle
    /// without observing every session object individually.
    @Published public private(set) var activityTick = 0
    /// What the badges last saw: each session's phase. A bump only when
    /// it changed — a redundant `background_tasks_changed`, or an absorb
    /// of a turn already idle, re-rendered the root and every mounted
    /// chat for nothing, right during the turn-end swap.
    private var lastPhases: [String: ChatAgentSession.Phase] = [:]
    public func noteActivity() {
        var phases: [String: ChatAgentSession.Phase] = [:]
        for (file, session) in sessions { phases[file] = session.phase }
        for (project, session) in drafts { phases["draft:" + project] = session.phase }
        guard phases != lastPhases else { return }
        lastPhases = phases
        activityTick += 1
    }

    /// How long an untouched warm process survives. Sessions used to die
    /// the moment the chat browser closed, which made every return visit
    /// pay a CLI cold start + `--resume` session load — the whole reason
    /// chat felt slower than a terminal pane. Now warmth follows
    /// attention: recently used lanes stay hot, the sweep reclaims the
    /// rest.
    public static let warmTTL: TimeInterval = 15 * 60
    /// Idle warm processes are ~100–300MB of node each — browsing chat
    /// rows must not accumulate a fleet. Beyond the cap, oldest idle dies.
    private static let maxIdleWarm = 4

    private init() {
        // The first chat open or send must not be the one paying for a
        // `zsh -ilc` probe on the main thread.
        // GCD, not a Task: the probes block their threads for a shell
        // startup each, which the cooperative pool must not absorb.
        DispatchQueue.global(qos: .utility).async { AgentTransport.warmCaches() }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                ChatSessionHub.shared.shutdownAll()
            }
        }
        Task { @MainActor [weak self] in
            while let self {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                self.ttlSweep()
            }
        }
    }

    /// Boot a chat's agent ahead of its first send (chat open, not send,
    /// is the trigger), then enforce the warm cap.
    public func prewarm(_ ref: ChatSessionRef, project: String) {
        let session = session(for: ref, project: project)
        // The model the composer will SEND, effort included: a warm key
        // of `opus||ask` never matched the send's `opus|high|ask`, so the
        // first send killed the warm process and cold-started again.
        session.warmUp(model: .resolvedForSend(
            file: ref.filePath, session: session, harness: ref.harness
        ))
        let idle = sessions
            .filter { $0.value.phase == .idle && $0.key != ref.filePath }
            .sorted { $0.value.lastUsed < $1.value.lastUsed }
        for (file, stale) in idle.dropLast(Self.maxIdleWarm - 1) {
            stale.shutdown()
            sessions.removeValue(forKey: file)
        }
    }

    /// Reclaim warm processes nothing has touched in `warmTTL` — except
    /// the chat on screen, which stays hot as long as it's being looked
    /// at. Mid-turn and unabsorbed sessions are never touched.
    private func ttlSweep() {
        let cutoff = Date().addingTimeInterval(-Self.warmTTL)
        for (file, session) in sessions
        where session.phase == .idle && session.lastUsed < cutoff
            && ChatEngine.onScreenChatFile() != file {
            session.shutdown()
            sessions.removeValue(forKey: file)
        }
        for (project, session) in drafts
        where !session.running && !session.hasLiveContent
            && session.lastUsed < cutoff {
            session.shutdown()
            drafts.removeValue(forKey: project)
        }
    }

    /// `forkOf`: a terminal thread — the ref's file is a fork transcript
    /// that may not exist yet; its session forks from that pane session on
    /// first spawn (see `ChatAgentSession.forkFromID`).
    public func session(
        for ref: ChatSessionRef, project: String, forkOf: String? = nil,
        fresh: Bool = false
    ) -> ChatAgentSession {
        if let existing = sessions[ref.filePath] { return existing }
        let file = (ref.filePath as NSString).lastPathComponent
        let id: String = switch ref.harness {
        case .claude: (file as NSString).deletingPathExtension
        // rollout-<timestamp>-<uuid>.jsonl — the id is the last 36 chars.
        case .codex: String((file as NSString).deletingPathExtension.suffix(36))
        // Houston names the file <acpSessionId>.jsonl.
        case .gemini, .grok, .pi: (file as NSString).deletingPathExtension
        }
        let session = ChatAgentSession(
            harness: ref.harness, projectPath: project, resumeID: id
        )
        session.modelMemoryKey = ref.filePath
        if let forkOf, ref.harness == .claude,
           !FileManager.default.fileExists(atPath: ref.filePath) {
            session.forkFromID = forkOf
            session.forkFile = ref.filePath
        } else if fresh, ref.harness == .claude,
                  !FileManager.default.fileExists(atPath: ref.filePath) {
            session.newSessionFile = ref.filePath
        }
        sessions[ref.filePath] = session
        seedContext(session, transcript: ref.filePath)
        return session
    }

    /// Seed a resumed Claude chat's context meter from its transcript
    /// tail, so the meter reads before the first new turn. Off-main —
    /// `readUsage` hits the filesystem (and can fall back to a full read).
    private func seedContext(_ session: ChatAgentSession, transcript path: String) {
        guard session.harness == .claude else { return }
        Task.detached(priority: .utility) {
            let summary = ClaudeUsage.readUsage(jsonlPath: path)
            guard summary.contextTokens > 0 else { return }
            await MainActor.run {
                session.seedUsage(
                    tokens: summary.contextTokens, model: summary.model
                )
            }
        }
    }

    /// The new-chat session for a project — reused until it's promoted to
    /// a real file, replaced if the user switches harness.
    public func draft(in project: String, harness: ChatHarness) -> ChatAgentSession {
        if let existing = drafts[project], existing.harness == harness {
            return existing
        }
        drafts[project]?.shutdown()
        let session = ChatAgentSession(
            harness: harness, projectPath: project, resumeID: nil
        )
        drafts[project] = session
        return session
    }

    /// Boot the new-chat draft's agent while the user is still typing, so
    /// the first message of a new chat skips the CLI cold start. Pass the
    /// model the composer will send (`ChatModelChoice.resolvedForSend`
    /// shape — effort included) or the send respawns. Claude only: an
    /// idle `claude -p` stream-json process writes no transcript until
    /// its first message, so a warm draft leaves no husk behind; the
    /// drafts TTL sweep reclaims one nobody used.
    public func prewarmDraft(in project: String, model: ChatModelChoice) {
        guard model.harness == .claude else { return }
        // applyPick, not warmUp: a pick changed after the draft warmed
        // must re-pin it (warmUp is a no-op on a running process).
        draft(in: project, harness: model.harness).applyPick(model)
    }

    /// A resumable session created directly on a known id whose file
    /// exists (cross-harness transplants).
    public func adopt(file: String, harness: ChatHarness, project: String, id: String) -> ChatAgentSession {
        if let existing = sessions[file] { return existing }
        let session = ChatAgentSession(
            harness: harness, projectPath: project, resumeID: id
        )
        session.modelMemoryKey = file
        sessions[file] = session
        seedContext(session, transcript: file)
        return session
    }

    /// The draft grew a real transcript file — rekey it.
    public func promoteDraft(in project: String, to file: String) {
        guard let draft = drafts.removeValue(forKey: project) else { return }
        if let displaced = sessions[file], displaced !== draft {
            displaced.shutdown()
        }
        draft.modelMemoryKey = file
        sessions[file] = draft
    }

    public func discardDraft(in project: String) {
        drafts.removeValue(forKey: project)?.shutdown()
    }

    /// The chat's file is going away — kill any live process on it.
    public func forget(file: String) {
        sessions.removeValue(forKey: file)?.shutdown()
    }

    public func shutdownAll() {
        for session in sessions.values { session.shutdown() }
        for session in drafts.values { session.shutdown() }
        sessions = [:]
        drafts = [:]
    }
}


extension ChatModelChoice {
    /// The model a chat's composer sends when the user hasn't picked one:
    /// the remembered pick, else the session's last send, else the
    /// harness default, with the effort resolved the way the composer's
    /// chip resolves it. Prewarming with anything else spawns a process
    /// the first send has to replace.
    @MainActor
    public static func resolvedForSend(
        file: String?, session: ChatAgentSession?, harness: ChatHarness
    ) -> ChatModelChoice {
        let model = file.flatMap { remembered(for: $0) }
            ?? session?.lastModel
            ?? .fallback(for: harness)
        let levels = efforts(for: model.harness)
        let effort = model.effort.flatMap { pick in
            levels.contains { $0.arg == pick } ? pick : nil
        } ?? defaultEffort(for: model.harness)
        return model.applying(effort: effort, permission: model.permission)
    }
}

/// One MCP server as a live Claude session sees it: the init event's
/// `{name, status, source}`, or `mcp_status`'s richer entry (title,
/// tools, transport). Status: connected / pending / needs-auth / failed
/// / disabled.
public struct SessionMCP: Equatable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public var status: String
    public var title: String?
    public var toolCount: Int?
    public var transport: String?

    public init?(_ o: [String: Any]) {
        guard let name = o["name"] as? String else { return nil }
        self.name = name
        status = o["status"] as? String ?? "pending"
        title = (o["serverInfo"] as? [String: Any])?["title"] as? String
            ?? (o["serverInfo"] as? [String: Any])?["name"] as? String
        toolCount = (o["tools"] as? [Any])?.count
        transport = o["transport"] as? String
    }
}
