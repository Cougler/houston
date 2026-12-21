import AppKit
import CryptoKit
import Foundation

/// Which CLI harness wrote a session transcript.
public enum ChatHarness: String, Sendable {
    case claude = "Claude"
    case codex = "Codex"
    /// Gemini CLI, driven over ACP (Zed's Agent Client Protocol). Its
    /// transcript is Houston-owned — written from the live ACP stream in
    /// a native one-message-per-line format (Gemini's own on-disk store
    /// is an op-log Houston doesn't read).
    case gemini = "Gemini"
    /// Grok Build (`grok agent stdio`) — xAI's official coding agent,
    /// also ACP, so it rides the exact same driver + Houston-owned
    /// transcript store as Gemini.
    case grok = "Grok"
    /// Pi (`@earendil-works/pi-coding-agent`), a provider-agnostic coding
    /// agent, driven through the `pi-acp` adapter (npm `pi-acp`) — ACP
    /// over stdio, so it rides the shared driver + transcript store. One
    /// harness, many providers: the model is NOT pinned on the spawn but
    /// set after session open via `session/set_config_option`
    /// (configId "model", value "provider/model-id" — set_model itself is
    /// unregistered; both verified live 2026-09-16). Auth is pi's own
    /// credential store (~/.pi) plus any provider keys Houston holds,
    /// delivered as env vars on the spawn.
    case pi = "Pi"

    /// Harnesses driven over ACP (shared driver + transcript store).
    public var isACP: Bool { self == .gemini || self == .grok || self == .pi }

    /// The executable each chat driver spawns.
    public var cliBinary: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        case .grok: "grok"
        case .pi: "pi-acp"
        }
    }
}

/// One session file on disk, indexed for the chat browser's list.
public struct ChatSessionRef: Identifiable, Equatable, Sendable {
    public let harness: ChatHarness
    public let filePath: String
    public let title: String
    public let modified: Date
    public var id: String { filePath }

    public init(harness: ChatHarness, filePath: String, title: String, modified: Date) {
        self.harness = harness
        self.filePath = filePath
        self.title = title
        self.modified = modified
    }
}

/// One rendered message: a run of same-role content.
public struct ChatMessage: Identifiable, Sendable {
    public enum Role: Sendable { case user, assistant }
    public enum Block: Identifiable, Sendable {
        case text(String)
        /// Fenced code with the fence's language hint, when it had one.
        case code(String, lang: String?)
        /// A tool invocation — the harness-neutral `ToolCall` (name,
        /// kind, diff, command, output…), rendered as an expandable step.
        case tool(ToolCall)
        /// A capsule attachment marker — rendered as a capsule chip
        /// (short title; click opens the capsule view on `file`).
        case capsule(title: String, file: String)
        /// A quoted fragment from a sealed chat — the full quote rides
        /// along for the model (and transplants), but only the short
        /// title renders, as a chip.
        case fragment(title: String, text: String)
        /// An image the user attached. The path travels in the message
        /// text (both CLIs read images straight off disk), but the chat
        /// renders a thumbnail, not the path.
        case image(path: String)
        /// An image pasted into the message itself. Claude's transcript
        /// stores pasted images as base64 `image` content blocks (the
        /// TUI's paste, and Houston's own sends since 2026-10-20), so
        /// the bytes are the only copy — there is no file to point at.
        case imageData(Data, mediaType: String)

        public var id: String {
            switch self {
            case let .text(s): "t:\(s.hashValue)"
            case let .code(s, _): "c:\(s.hashValue)"
            case let .tool(call): "x:\(call.id)"
            case let .capsule(_, file): "cap:\(file.hashValue)"
            case let .fragment(title, _): "frag:\(title.hashValue)"
            case let .image(path): "img:\(path.hashValue)"
            case let .imageData(data, _): "imgd:\(data.count):\(data.prefix(256).hashValue)"
            }
        }
    }
    /// Stable across re-parses: the parser numbers messages in order, so
    /// a transcript reload updates rows in place instead of tearing down
    /// and rebuilding every message view (visible as a flicker).
    public let id: String
    public let role: Role
    public var blocks: [Block]

    public init(id: String = UUID().uuidString, role: Role, blocks: [Block]) {
        self.id = id
        self.role = role
        self.blocks = blocks
    }
}

// Persisted by the transcript disk cache.
extension ChatMessage: Codable {}
extension ChatMessage.Role: Codable {}
extension ChatMessage.Block: Codable {}

/// Reads the session archives both harnesses keep on disk —
/// `~/.claude/projects/<munged-cwd>/*.jsonl` and
/// `~/.codex/sessions/**/rollout-*.jsonl` — and turns them into clean chat
/// transcripts. Pure file reading; call off the main thread.
public enum ChatArchive {

    // MARK: - Session index

    public static func sessions(for projectPath: String) -> [ChatSessionRef] {
        var out = claudeSessions(for: projectPath)
            + codexSessions(for: projectPath)
            + acpSessions(for: projectPath, harness: .gemini)
            + acpSessions(for: projectPath, harness: .grok)
            + acpSessions(for: projectPath, harness: .pi)
        out.sort { $0.modified > $1.modified }
        return out
    }

    private static var home: String { NSHomeDirectory() }

    // MARK: - ACP harnesses (Houston-owned native transcript)

    /// Houston writes ACP chats itself (Gemini, Grok — see
    /// `ChatHarness.isACP`): one JSON message per line under Application
    /// Support, keyed by the ACP session id. Per-harness subdir; parallels
    /// `claudeProjectDir`'s cwd-munging so the list finds a project's
    /// chats the same way.
    public static func acpChatsDir(for projectPath: String, harness: ChatHarness) -> String {
        let munged = String(projectPath.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let base = ChatEngine.supportPath + "/"
            + harness.rawValue.lowercased() + "-chats"
        return base + "/" + munged
    }

    public static func acpSessionFile(
        for projectPath: String, id: String, harness: ChatHarness
    ) -> String {
        acpChatsDir(for: projectPath, harness: harness) + "/" + id + ".jsonl"
    }

    private static func acpSessions(
        for projectPath: String, harness: ChatHarness
    ) -> [ChatSessionRef] {
        let dir = acpChatsDir(for: projectPath, harness: harness)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var refs: [ChatSessionRef] = []
        for name in names where name.hasSuffix(".jsonl") {
            let path = dir + "/" + name
            let attributes = (try? fm.attributesOfItem(atPath: path)) ?? [:]
            let mtime = attributes[.modificationDate] as? Date ?? .distantPast
            let messages = acpTranscript(path: path)
            guard let first = messages.first(where: { $0.role == .user }),
                  let title = firstText(first) else { continue }
            refs.append(ChatSessionRef(
                harness: harness, filePath: path,
                title: condense(title), modified: mtime
            ))
        }
        return refs
    }

    private static func firstText(_ message: ChatMessage) -> String? {
        for block in message.blocks {
            if case let .text(text) = block, !text.isEmpty { return text }
        }
        return nil
    }

    /// Append one finished exchange to an ACP chat's native transcript,
    /// creating the file (with its directory) on the first turn. Called
    /// from the ACP driver at turn end — the same "the transcript file IS
    /// the chat" contract the other harnesses honor, just Houston-written.
    public static func appendACPTurn(
        projectPath: String, id: String, harness: ChatHarness,
        user: String, assistant: [ChatMessage.Block]
    ) {
        let path = acpSessionFile(for: projectPath, id: id, harness: harness)
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        var lines = ""
        if let line = encodeGemini(role: "user", blocks: userBlocks(user)) {
            lines += line + "\n"
        }
        if let line = encodeGemini(role: "assistant", blocks: assistant) {
            lines += line + "\n"
        }
        guard !lines.isEmpty, let data = lines.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private static func encodeGemini(
        role: String, blocks: [ChatMessage.Block]
    ) -> String? {
        var encoded: [[String: Any]] = []
        for block in blocks {
            switch block {
            case let .text(text):
                encoded.append(["t": "text", "v": text])
            case let .code(code, lang):
                encoded.append(["t": "code", "v": code, "lang": lang ?? ""])
            case let .tool(call):
                var entry: [String: Any] = [
                    "t": "tool", "name": call.name, "detail": call.detail,
                    "kind": call.kind.rawValue, "title": call.title,
                ]
                if let command = call.command { entry["command"] = command }
                if let output = call.output { entry["output"] = output }
                encoded.append(entry)
            default:
                break
            }
        }
        guard !encoded.isEmpty else { return nil }
        let obj: [String: Any] = ["role": role, "blocks": encoded]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let line = String(data: data, encoding: .utf8) else { return nil }
        return line
    }

    /// Write a whole transcript as a new ACP chat (a fork/branch) —
    /// returns the file path, or nil if nothing renderable. A fresh id is
    /// minted; the ACP session it never had is fine (a fork is read-only
    /// history until continued, which starts a new ACP session anyway).
    public static func exportToACP(
        _ messages: [ChatMessage], projectPath: String, harness: ChatHarness
    ) -> String? {
        let id = UUID().uuidString
        let path = acpSessionFile(for: projectPath, id: id, harness: harness)
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        var out = ""
        for message in messages {
            let role = message.role == .user ? "user" : "assistant"
            if let line = encodeGemini(role: role, blocks: message.blocks) {
                out += line + "\n"
            }
        }
        guard !out.isEmpty else { return nil }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private static func acpTranscript(path: String) -> [ChatMessage] {
        var messages: [ChatMessage] = []
        scanLines(path: path, maxBytes: .max) { obj in
            acpFeed(obj, into: &messages)
            return true
        }
        return messages
    }

    /// One line of a Houston-owned ACP transcript.
    private static func acpFeed(_ obj: [String: Any], into messages: inout [ChatMessage]) {
            guard let role = obj["role"] as? String,
                  let rawBlocks = obj["blocks"] as? [[String: Any]] else { return }
            var blocks: [ChatMessage.Block] = []
            for raw in rawBlocks {
                switch raw["t"] as? String {
                case "text":
                    if let v = raw["v"] as? String { blocks.append(.text(v)) }
                case "code":
                    let lang = (raw["lang"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    blocks.append(.code(raw["v"] as? String ?? "", lang: lang))
                case "tool":
                    let name = raw["name"] as? String ?? "Tool"
                    let detail = raw["detail"] as? String ?? ""
                    var call = ToolCall(
                        id: "acp-\(messages.count)-\(blocks.count)", name: name,
                        kind: ToolCall.Kind(rawValue: raw["kind"] as? String ?? "") ?? .other,
                        title: raw["title"] as? String ?? (detail.isEmpty ? name : name + " · " + detail),
                        detail: detail, status: .done
                    )
                    call.command = raw["command"] as? String
                    call.output = raw["output"] as? String
                    blocks.append(.tool(call))
                default:
                    break
                }
            }
            guard !blocks.isEmpty else { return }
            append(role == "user" ? .user : .assistant, blocks: blocks, into: &messages)
    }

    /// Claude's per-project directory name: every non-alphanumeric character
    /// of the cwd becomes "-".
    public static func claudeProjectDir(for projectPath: String) -> String {
        let munged = String(projectPath.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return home + "/.claude/projects/" + munged
    }

    private static func claudeSessions(for projectPath: String) -> [ChatSessionRef] {
        let dir = claudeProjectDir(for: projectPath)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var refs: [ChatSessionRef] = []
        for name in names where name.hasSuffix(".jsonl") {
            let path = dir + "/" + name
            // Terminal-thread forks are side questions on a pane session,
            // not conversations — they never list.
            if ChatEngine.hidesSession(path) { continue }
            let attributes = (try? fm.attributesOfItem(atPath: path)) ?? [:]
            let mtime = attributes[.modificationDate] as? Date ?? .distantPast
            let size = (attributes[.size] as? Int) ?? 0
            let title: String?
            if let cached = claudeTitleCache.get(
                path, mtime: mtime.timeIntervalSince1970, size: size
            ) {
                title = cached
            } else {
                title = claudeTitle(path: path)
                claudeTitleCache.set(
                    path, mtime: mtime.timeIntervalSince1970, size: size, title: title
                )
            }
            guard let title else { continue }
            refs.append(ChatSessionRef(
                harness: .claude, filePath: path, title: title, modified: mtime
            ))
        }
        return refs
    }

    /// The list title: the session's summary line when Claude wrote one,
    /// else the first *substantive* user message — slash commands and
    /// bash-mode inputs only ever title a chat when nothing better exists
    /// in it. nil = no user turn at all (warmup files).
    private static func claudeTitle(path: String) -> String? {
        var substantive: String?
        var commandOnly: String?
        var summary: String?
        // The budget must survive pasted screenshots: images ride base64
        // inside the early message lines and a small cap dies inside them
        // before the first real sentence (a session titled "/clear" was
        // this). Summary lines sit at the head when present, so the scan
        // stops at the first substantive message instead of reading on.
        scanLines(path: path, maxBytes: 8_000_000) { obj in
            if summary == nil, obj["type"] as? String == "summary",
               let s = obj["summary"] as? String, !s.isEmpty {
                summary = s
            }
            if substantive == nil, let text = claudeUserText(obj) {
                if isCommandLike(text) {
                    if commandOnly == nil { commandOnly = text }
                } else {
                    substantive = text
                }
            }
            return substantive == nil
        }
        guard substantive != nil || commandOnly != nil else { return nil }
        return summary ?? (substantive ?? commandOnly).map { condense($0) }
    }

    /// A throwaway session: the assistant never produced anything — a
    /// skill run canceled at the prompt, a /command tested and abandoned.
    /// These must not become capsules; a shelf of skill-invocation husks
    /// buries the real history. Any assistant output at all (text, code,
    /// or a tool call — work happened, even if it said little) makes the
    /// chat worth keeping.
    public static func isTrivial(_ messages: [ChatMessage]) -> Bool {
        !messages.contains { message in
            message.role == .assistant && message.blocks.contains { block in
                switch block {
                case let .text(text):
                    return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case let .code(code, _):
                    return !code.isEmpty
                case .tool:
                    return true
                default:
                    return false
                }
            }
        }
    }

    /// A session too slight to keep in the chat list: a husk (see
    /// `isTrivial`) or a single tiny exchange — the "what port is this
    /// on" one-liners every terminal `claude` run leaves behind. A single
    /// exchange with a substantial answer stays; those are worth finding
    /// again.
    public static func isNegligible(_ messages: [ChatMessage]) -> Bool {
        if isTrivial(messages) { return true }
        let userCount = messages.count { $0.role == .user }
        let assistantCount = messages.count { $0.role == .assistant }
        return userCount <= 1 && assistantCount <= 1 && flatSize(messages) < 1_000
    }

    /// A message that is a command invocation, not conversation — useless
    /// as a chat name ("/clear", "$ npm run dev").
    private static func isCommandLike(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("/") && !t.contains("\n") { return true }
        if t.hasPrefix("$ ") { return true }
        return false
    }

    /// Codex writes every session into one global tree with the cwd only
    /// inside the first line — index it once and keep the answers.
    private struct CodexHead: Codable {
        public let cwd: String?
        /// Houston's own cross-harness transplants — never listed, the
        /// original chat already is.
        public let houstonExport: Bool
        public var mtime: Double = 0
        public var size: Int = 0
    }
    /// Persisted to disk keyed by (mtime, size): without it every launch
    /// re-read the head of every rollout file — tens of thousands — and
    /// chats took seconds to appear.
    private final class CwdCache: @unchecked Sendable {
        private var values: [String: CodexHead] = [:]
        private var dirty = false
        private let lock = NSLock()

        private static var fileURL: URL {
            ChatEngine.supportFile("codex-heads.json")
        }

        public init() {
            if let data = try? Data(contentsOf: Self.fileURL),
               let stored = try? JSONDecoder().decode([String: CodexHead].self, from: data) {
                values = stored
            }
        }

        public func get(_ key: String, mtime: Double, size: Int) -> CodexHead? {
            lock.lock(); defer { lock.unlock() }
            guard let hit = values[key], hit.mtime == mtime, hit.size == size else {
                return nil
            }
            return hit
        }

        public func set(_ key: String, _ value: CodexHead) {
            lock.lock(); defer { lock.unlock() }
            values[key] = value
            dirty = true
        }

        /// Forget files the walk no longer saw — the cache had grown to
        /// tens of thousands of dead entries, all re-encoded on every save.
        public func prune(keeping live: Set<String>) {
            lock.lock(); defer { lock.unlock() }
            let before = values.count
            values = values.filter { live.contains($0.key) }
            if values.count != before { dirty = true }
        }

        public func saveIfDirty() {
            lock.lock()
            guard dirty else { lock.unlock(); return }
            dirty = false
            let snapshot = values
            lock.unlock()
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(
                at: Self.fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }
    private static let codexCwdCache = CwdCache()

    /// Heuristic titles (both harnesses) re-derived only when the file
    /// changes — the scan can read megabytes past pasted images, too
    /// heavy to repeat per refresh.
    private final class TitleCache: @unchecked Sendable {
        private var values: [String: (mtime: Double, size: Int, title: String?)] = [:]
        private let lock = NSLock()
        public func get(_ key: String, mtime: Double, size: Int) -> String?? {
            lock.lock(); defer { lock.unlock() }
            guard let hit = values[key], hit.mtime == mtime, hit.size == size else {
                return nil
            }
            return .some(hit.title)
        }
        public func set(_ key: String, mtime: Double, size: Int, title: String?) {
            lock.lock(); defer { lock.unlock() }
            values[key] = (mtime, size, title)
        }
    }
    private static let claudeTitleCache = TitleCache()

    /// Every rollout file under `~/.codex/sessions` with its mtime and
    /// size — one walk shared by a batch of project indexes (`refreshAll`
    /// used to walk the whole tree once per project).
    private struct CodexRollout {
        public let path: String
        public let mtime: Date
        public let size: Int
    }
    nonisolated(unsafe) private static var codexListingCache: (at: Date, files: [CodexRollout])?
    private static let codexListingLock = NSLock()

    private static func codexListing() -> [CodexRollout] {
        codexListingLock.lock(); defer { codexListingLock.unlock() }
        // Short enough that a forced refresh a beat later (a new chat's
        // first file) walks again; long enough to cover one batch.
        if let cached = codexListingCache, Date().timeIntervalSince(cached.at) < 1.5 {
            return cached.files
        }
        let root = home + "/.codex/sessions"
        var files: [CodexRollout] = []
        if let walker = FileManager.default.enumerator(atPath: root) {
            for case let rel as String in walker {
                guard rel.hasSuffix(".jsonl"),
                      (rel as NSString).lastPathComponent.hasPrefix("rollout-") else { continue }
                // The walker's own stat — no second attributesOfItem per file.
                let attributes = walker.fileAttributes ?? [:]
                files.append(CodexRollout(
                    path: root + "/" + rel,
                    mtime: attributes[.modificationDate] as? Date ?? .distantPast,
                    size: (attributes[.size] as? Int) ?? 0
                ))
            }
        }
        codexListingCache = (Date(), files)
        codexCwdCache.prune(keeping: Set(files.map(\.path)))
        return files
    }

    private static func codexSessions(for projectPath: String) -> [ChatSessionRef] {
        var refs: [ChatSessionRef] = []
        for file in codexListing() {
            let path = file.path, mtime = file.mtime, size = file.size
            let head = codexHead(
                path: path, mtime: mtime.timeIntervalSince1970, size: size
            )
            guard head.cwd == projectPath, !head.houstonExport else { continue }
            let title: String?
            if let cached = claudeTitleCache.get(
                path, mtime: mtime.timeIntervalSince1970, size: size
            ) {
                title = cached
            } else {
                title = codexTitle(path: path)
                claudeTitleCache.set(
                    path, mtime: mtime.timeIntervalSince1970, size: size, title: title
                )
            }
            guard let title else { continue }
            refs.append(ChatSessionRef(
                harness: .codex, filePath: path, title: title, modified: mtime
            ))
        }
        codexCwdCache.saveIfDirty()
        return refs
    }

    /// The cwd (and Houston's export marker) sit in the first few hundred
    /// bytes of the meta line, before the (huge) base instructions — a
    /// bounded regex read keeps indexing tens of thousands of rollout
    /// files tolerable.
    private static func codexHead(path: String, mtime: Double, size: Int) -> CodexHead {
        if let cached = codexCwdCache.get(path, mtime: mtime, size: size) {
            return cached
        }
        var cwd: String?
        var houston = false
        if let handle = FileHandle(forReadingAtPath: path) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 4096),
               let head = String(data: data, encoding: .utf8) ?? String(
                   data: data, encoding: .isoLatin1
               ) {
                if let range = head.range(
                    of: #""cwd":"([^"\\]|\\.)*""#, options: .regularExpression
                ) {
                    let raw = head[range].dropFirst(7).dropLast()
                    cwd = raw.replacingOccurrences(of: "\\/", with: "/")
                }
                houston = head.contains(#""originator":"Houston""#)
            }
        }
        let result = CodexHead(
            cwd: cwd, houstonExport: houston, mtime: mtime, size: size
        )
        codexCwdCache.set(path, result)
        return result
    }

    /// Joined text of a Codex message payload's content blocks
    /// (`input_text` / `output_text`).
    private static func codexContentText(_ payload: [String: Any]) -> String? {
        guard let content = payload["content"] as? [[String: Any]] else { return nil }
        let parts = content.compactMap { $0["text"] as? String }
        let joined = parts.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    /// nil for ChatGPT Desktop's *imports* of other agents' sessions (it
    /// converts foreign transcripts into rollouts, re-encoding their tool
    /// calls as `[external_agent_tool_call: …]` text) — the original
    /// already appears in the Claude listing, so the copy would be a dupe.
    private static func codexTitle(path: String) -> String? {
        var substantive: String?
        var commandOnly: String?
        var imported = false
        var assistantChecked = 0
        scanLines(path: path, maxBytes: 512_000) { obj in
            guard let payload = obj["payload"] as? [String: Any] else { return true }
            var userText: String?
            if obj["type"] as? String == "event_msg",
               payload["type"] as? String == "user_message",
               let message = payload["message"] as? String {
                userText = cleanUserText(message)
            } else if obj["type"] as? String == "response_item",
                      payload["type"] as? String == "message",
                      let text = codexContentText(payload) {
                switch payload["role"] as? String {
                case "user":
                    userText = cleanUserText(text)
                case "assistant":
                    if text.contains("[external_agent_tool_call")
                        || text.hasPrefix("[external_agent_tool_result") {
                        imported = true
                        return false
                    }
                    assistantChecked += 1
                default:
                    break
                }
            }
            if let userText {
                if isCommandLike(userText) {
                    if commandOnly == nil { commandOnly = userText }
                } else if substantive == nil {
                    substantive = userText
                }
            }
            // Keep scanning past the title until enough assistant turns
            // have been cleared of import markers.
            return substantive == nil || assistantChecked < 6
        }
        if imported { return nil }
        return (substantive ?? commandOnly).map { condense($0) }
    }

    // MARK: - Title snippet

    /// The opening exchange, compact — fuel for the on-device title model.
    public static func titleSnippet(_ ref: ChatSessionRef) -> String? {
        var user: String?
        var assistant: String?
        // Same budget rationale as `claudeTitle`: pasted images are base64
        // in the early lines and must not eat the whole scan.
        scanLines(path: ref.filePath, maxBytes: 8_000_000) { obj in
            switch ref.harness {
            case .claude:
                if user == nil, let t = claudeUserText(obj), !isCommandLike(t) {
                    user = t
                }
                if assistant == nil, obj["type"] as? String == "assistant",
                   let message = obj["message"] as? [String: Any] {
                    for block in contentBlocks(message)
                    where block["type"] as? String == "text" {
                        if let t = block["text"] as? String, !t.isEmpty {
                            assistant = t
                            break
                        }
                    }
                }
            case .codex:
                guard let payload = obj["payload"] as? [String: Any],
                      obj["type"] as? String == "response_item",
                      payload["type"] as? String == "message",
                      let text = codexContentText(payload) else { break }
                switch payload["role"] as? String {
                case "user":
                    if user == nil, let clean = cleanUserText(text),
                       !isCommandLike(clean) {
                        user = clean
                    }
                case "assistant":
                    if assistant == nil, !text.hasPrefix("[external_agent_tool") {
                        assistant = text
                    }
                default:
                    break
                }
            case .gemini, .grok, .pi:
                for message in acpTranscript(path: ref.filePath) {
                    let text = firstText(message)
                    if message.role == .user, user == nil { user = text }
                    if message.role == .assistant, assistant == nil { assistant = text }
                }
                return false
            }
            return user == nil || assistant == nil
        }
        guard user != nil || assistant != nil else { return nil }
        var parts: [String] = []
        if let user { parts.append("User: " + String(user.prefix(1500))) }
        if let assistant { parts.append("Assistant: " + String(assistant.prefix(600))) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Transcripts

    /// Parsed transcripts keyed by (mtime, size), small LRU — reopening a
    /// chat renders instantly instead of flashing a spinner, and the
    /// once-per-turn re-read only pays for parsing when the file actually
    /// changed.
    private final class TranscriptCache: @unchecked Sendable {
        private var values: [String: (mtime: Double, size: Int, messages: [ChatMessage], parser: ClaudeTranscriptParser?)] = [:]
        private var order: [String] = []
        private let lock = NSLock()

        public func get(_ key: String, mtime: Double, size: Int) -> [ChatMessage]? {
            lock.lock(); defer { lock.unlock() }
            guard let hit = values[key], hit.mtime == mtime, hit.size == size else {
                return nil
            }
            return hit.messages
        }

        public func contains(_ key: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return values[key] != nil
        }

        /// The saved Claude parse and the size it covered, for resuming.
        public func parser(_ key: String) -> (size: Int, parser: ClaudeTranscriptParser)? {
            lock.lock(); defer { lock.unlock() }
            guard let hit = values[key], let parser = hit.parser else { return nil }
            return (hit.size, parser)
        }

        public func set(
            _ key: String, mtime: Double, size: Int, messages: [ChatMessage],
            parser: ClaudeTranscriptParser? = nil
        ) {
            lock.lock(); defer { lock.unlock() }
            values[key] = (mtime, size, messages, parser)
            order.removeAll { $0 == key }
            order.append(key)
            // Room for the chats you move between across projects; the
            // sidebar's previews no longer pass through here (they used
            // to evict them, so a project switch re-parsed from disk).
            while order.count > 24 {
                values.removeValue(forKey: order.removeFirst())
            }
        }
    }
    private static let transcriptCache = TranscriptCache()

    private static func fileStat(_ path: String) -> (mtime: Double, size: Int) {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
        return (
            (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
            (attributes[.size] as? Int) ?? 0
        )
    }

    /// `cache: false` reads without keeping the result (one-off peeks
    /// like the sidebar's previews), so they can't push out the chats
    /// actually being opened.
    public static func transcript(_ ref: ChatSessionRef, cache: Bool = true) -> [ChatMessage] {
        let path = ref.filePath
        let stat = fileStat(path)
        // 1. This launch already parsed it, unchanged.
        if let hit = transcriptCache.get(path, mtime: stat.mtime, size: stat.size) {
            return hit
        }
        // 2. A previous launch did (the on-disk copy). Only consulted
        //    when memory holds nothing for the file: the disk copy is
        //    written alongside memory, so a stale memory entry is always
        //    at least as new — decoding a 10MB plist per turn only to
        //    throw it away was most of the turn-end settle.
        let saved = transcriptCache.contains(path) ? nil : TranscriptDiskCache.load(path)
        if let saved, saved.mtime == stat.mtime, saved.size == stat.size {
            let messages = saved.parser?.result ?? saved.messages ?? []
            if cache {
                transcriptCache.set(
                    path, mtime: stat.mtime, size: stat.size, messages: messages,
                    parser: saved.parser
                )
            }
            return messages
        }
        // 3. Claude transcripts only grow at the tail: resume the saved
        //    parse and read just the new lines. Anything else (a shrunk
        //    or rewritten file, another harness) parses from the top.
        var parser: ClaudeTranscriptParser?
        let parsed: [ChatMessage]
        switch ref.harness {
        case .claude:
            var resumed = ClaudeTranscriptParser()
            if let base = transcriptCache.parser(path)
                ?? saved.flatMap({ s in s.parser.map { (s.size, $0) } }),
               base.size <= stat.size, base.parser.offset <= stat.size {
                resumed = base.parser
            }
            var unterminated: [String: Any]?
            resumed.offset = scanLines(
                path: path, from: resumed.offset, handle: { resumed.feed($0) },
                tail: { unterminated = $0 }
            )
            parser = resumed
            if let unterminated {
                var shown = resumed
                shown.feed(unterminated)
                parsed = shown.result
            } else {
                parsed = resumed.result
            }
        case .codex:
            parsed = codexTranscript(path: path)
        case .gemini, .grok, .pi:
            parsed = acpTranscript(path: path)
        }
        if cache {
            transcriptCache.set(
                path, mtime: stat.mtime, size: stat.size, messages: parsed, parser: parser
            )
            TranscriptDiskCache.save(
                path, entry: .init(
                    mtime: stat.mtime, size: stat.size,
                    messages: parser == nil ? parsed : nil, parser: parser
                )
            )
        }
        return parsed
    }

    /// Parsed transcripts kept across launches in `Application Support/
    /// Houston/transcript-cache/`, one binary plist per chat file, keyed
    /// by a hash of its path and stamped with the mtime + size it
    /// describes. Claude's entry is the resumable parser itself, so a
    /// chat that grew since is read from where the last launch stopped.
    /// The newest 120 entries are kept.
    public enum TranscriptDiskCache {
        public struct Entry: Codable, Sendable {
            public let mtime: Double
            public let size: Int
            public var messages: [ChatMessage]?
            public var parser: ClaudeTranscriptParser?

            public init(mtime: Double, size: Int, messages: [ChatMessage]? = nil, parser: ClaudeTranscriptParser? = nil) {
                self.mtime = mtime
                self.size = size
                self.messages = messages
                self.parser = parser
            }
        }

        private static let queue = DispatchQueue(label: "houston.transcript-cache", qos: .utility)
        nonisolated(unsafe) private static var writes = 0
        /// Queue-confined. A chat's entry is rewritten at most every
        /// `minInterval`: the parse of a big chat is a 10MB plist, and it
        /// used to be re-encoded every turn. The newest entry waits in
        /// `pending` and is flushed at quit; a crash just leaves an
        /// older parse, which the resume path re-reads forward from.
        nonisolated(unsafe) private static var lastWrite: [String: Date] = [:]
        nonisolated(unsafe) private static var pending: [String: Entry] = [:]
        private static let minInterval: TimeInterval = 30
        private static let flushAtQuit: Void = {
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil, queue: nil
            ) { _ in
                queue.sync {
                    for (path, entry) in pending { write(path, entry) }
                    pending = [:]
                }
            }
        }()

        private static let dir: URL = {
            let url = ChatEngine.supportFile("transcript-cache")
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }()

        private static func file(for path: String) -> URL {
            let digest = SHA256.hash(data: Data(path.utf8))
                .prefix(16).map { String(format: "%02x", $0) }.joined()
            return dir.appendingPathComponent(digest + ".plist")
        }

        public static func load(_ path: String) -> Entry? {
            guard let data = try? Data(contentsOf: file(for: path)) else { return nil }
            return try? PropertyListDecoder().decode(Entry.self, from: data)
        }

        public static func save(_ path: String, entry: Entry) {
            _ = flushAtQuit
            queue.async {
                if let last = lastWrite[path] {
                    let wait = minInterval - Date().timeIntervalSince(last)
                    if wait > 0 {
                        let scheduled = pending[path] != nil
                        pending[path] = entry
                        if !scheduled {
                            queue.asyncAfter(deadline: .now() + wait) {
                                if let entry = pending.removeValue(forKey: path) {
                                    write(path, entry)
                                }
                            }
                        }
                        return
                    }
                }
                pending.removeValue(forKey: path)
                write(path, entry)
            }
        }

        /// On `queue` only.
        private static func write(_ path: String, _ entry: Entry) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            lastWrite[path] = Date()
            guard let data = try? encoder.encode(entry) else { return }
            try? data.write(to: file(for: path), options: .atomic)
            writes += 1
            if writes % 25 == 1 { prune() }
        }

        private static func prune() {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
            ), files.count > 120 else { return }
            let dated = files.map { url in
                (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast)
            }
            for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(120) {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// The cached parse if the file hasn't changed since — one stat plus a
    /// dictionary hit, cheap enough for the main thread. nil means the
    /// caller must do a real (off-main) `transcript` read.
    public static func cachedTranscript(_ ref: ChatSessionRef) -> [ChatMessage]? {
        let stat = fileStat(ref.filePath)
        return transcriptCache.get(ref.filePath, mtime: stat.mtime, size: stat.size)
    }

    // MARK: - Prefetch

    nonisolated(unsafe) private static var prefetchWanted: ChatSessionRef?
    nonisolated(unsafe) private static var prefetchRunning = false
    private static let prefetchLock = NSLock()

    /// Parse a chat the user is about to open (pointer over its row) into
    /// the cache, so the click lands on a warm transcript instead of the
    /// spinner. Single-flight and latest-wins: sweeping the pointer down
    /// a list queues one parse, not one per row. Main-thread safe.
    public static func prefetch(_ ref: ChatSessionRef) {
        if cachedTranscript(ref) != nil { return }
        prefetchLock.lock()
        prefetchWanted = ref
        let start = !prefetchRunning
        prefetchRunning = true
        prefetchLock.unlock()
        guard start else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                prefetchLock.lock()
                guard let next = prefetchWanted else {
                    prefetchRunning = false
                    prefetchLock.unlock()
                    return
                }
                prefetchWanted = nil
                prefetchLock.unlock()
                _ = transcript(next)
            }
        }
    }

    // MARK: - Tail peek

    /// The last few messages, parsed from the file's last `bytes` only —
    /// a one-line preview needs the end of a chat, not a full parse (or a
    /// 10MB cache decode) of all of it. Approximate at the cut (a tool
    /// result whose call sits above it pairs with nothing), so callers use
    /// text, and fall back to `transcript` when the tail has none.
    public static func tailMessages(_ ref: ChatSessionRef, bytes: Int = 262_144) -> [ChatMessage] {
        guard let file = FileHandle(forReadingAtPath: ref.filePath) else { return [] }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()).map(Int.init) ?? 0
        let start = max(0, size - bytes)
        guard (try? file.seek(toOffset: UInt64(start))) != nil,
              let data = try? file.readToEnd(), !data.isEmpty else { return [] }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        // Mid-file, the first line is a fragment.
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        let objects = lines.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any]
        }
        switch ref.harness {
        case .claude:
            var parser = ClaudeTranscriptParser()
            for obj in objects { parser.feed(obj) }
            return parser.result
        case .codex:
            var messages: [ChatMessage] = []
            for obj in objects { codexFeed(obj, into: &messages) }
            return messages
        case .gemini, .grok, .pi:
            var messages: [ChatMessage] = []
            for obj in objects { acpFeed(obj, into: &messages) }
            return messages
        }
    }

    /// Self-test: a parse stopped mid-file and resumed (through a disk
    /// round trip) must equal one straight parse. nil = passed.
    public static func resumeSelfTest(path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path), data.count > 1000 else { return nil }
        var full = ClaudeTranscriptParser()
        full.offset = scanLines(path: path, from: 0) { full.feed($0) }
        let tmp = NSTemporaryDirectory() + "houston-resume-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        // Cut mid-line so the partial-line rule is exercised too.
        let cut = data.count / 2
        FileManager.default.createFile(atPath: tmp, contents: data.prefix(cut))
        var part = ClaudeTranscriptParser()
        part.offset = scanLines(path: tmp, from: 0) { part.feed($0) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let saved = try? encoder.encode(part),
              var resumed = try? PropertyListDecoder().decode(ClaudeTranscriptParser.self, from: saved)
        else { return "parser state didn't round-trip" }
        FileManager.default.createFile(atPath: tmp, contents: data)
        resumed.offset = scanLines(path: tmp, from: resumed.offset) { resumed.feed($0) }
        let json = JSONEncoder()
        json.outputFormatting = .sortedKeys
        let a = try? json.encode(full.result), b = try? json.encode(resumed.result)
        if a == nil || a != b {
            let i = Array(zip(full.result, resumed.result)).firstIndex { x, y in
                (try? json.encode(x)) != (try? json.encode(y))
            } ?? -1
            let fa = i >= 0 ? (try? json.encode(full.result[i])) ?? Data() : Data()
            let fb = i >= 0 ? (try? json.encode(resumed.result[i])) ?? Data() : Data()
            let at = zip(fa, fb).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(fa.count, fb.count)
            let show: (ChatMessage?) -> String = { m in
                m.flatMap { try? json.encode($0) }
                    .map { String(decoding: $0.dropFirst(max(0, at - 200)).prefix(400), as: UTF8.self) } ?? "-"
            }
            return "resumed parse differs at \(i)/\(full.result.count)\nFULL \(show(i >= 0 ? full.result[i] : nil))\nRES  \(show(i >= 0 ? resumed.result[i] : nil))"
        }
        return resumed.offset == full.offset ? nil : "offsets differ"
    }

    private static func claudeTranscript(path: String) -> [ChatMessage] {
        var parser = ClaudeTranscriptParser()
        parser.offset = scanLines(
            path: path, from: 0, handle: { parser.feed($0) }, tail: { parser.feed($0) }
        )
        return parser.result
    }

    /// Claude's transcript parser as a value that can stop and resume:
    /// the conversation so far, the calls still waiting on their
    /// results, and how many bytes of the file it has read. A transcript
    /// only grows at the tail, so a re-read after a turn feeds just the
    /// new lines (`transcript`'s incremental path), and the whole state
    /// persists to disk so a relaunch doesn't re-parse either.
    public struct ClaudeTranscriptParser: Codable, Sendable {
        public var messages: [ChatMessage] = []
        /// tool_use id → [message, block] where its call sits, so the
        /// tool_result on a later line (a `user` line with no words of
        /// the user's) lands on it.
        public var pendingCalls: [String: [Int]] = [:]
        /// Bytes consumed: the end of the last complete line.
        public var offset = 0

        public mutating func feed(_ obj: [String: Any]) {
            // Sidechains are subagent traffic; meta lines are harness
            // bookkeeping — neither is part of the conversation.
            if obj["isSidechain"] as? Bool == true { return }
            if obj["isMeta"] as? Bool == true { return }
            // A compaction's summary is written as a `user` line, but the
            // turns it summarizes are still above it in the file.
            if obj["isCompactSummary"] as? Bool == true { return }
            guard let type = obj["type"] as? String,
                  let message = obj["message"] as? [String: Any] else { return }
            switch type {
            case "user":
                // Tool results: `tool_result` blocks keyed by the call's
                // id, with the structured `toolUseResult` beside the
                // message (Edit's structuredPatch, Bash's stdout…).
                var sawResult = false
                for block in contentBlocks(message)
                where block["type"] as? String == "tool_result" {
                    sawResult = true
                    guard let id = block["tool_use_id"] as? String,
                          let at = pendingCalls.removeValue(forKey: id), at.count == 2,
                          at[0] < messages.count,
                          at[1] < messages[at[0]].blocks.count,
                          case var .tool(call) = messages[at[0]].blocks[at[1]]
                    else { continue }
                    call.applyClaudeResult(block: block, structured: obj["toolUseResult"])
                    messages[at[0]].blocks[at[1]] = .tool(call)
                }
                if sawResult { return }
                // Pasted images ride the line as base64 `image` blocks
                // beside (or instead of) the text. A paste-only message
                // has no text at all — it used to vanish from the chat.
                let images = claudeUserImages(message)
                if let text = claudeUserText(obj) {
                    if text.hasPrefix(handoffPrefix) {
                        append(.user, blocks: [.text(handoffNote)], into: &messages)
                    } else {
                        var blocks = userBlocks(text)
                        if !images.isEmpty {
                            // The pasted bytes ARE the picture; a path
                            // left in the text would draw it twice.
                            blocks.removeAll {
                                if case .image = $0 { return true }
                                return false
                            }
                        }
                        append(.user, blocks: images + blocks, into: &messages)
                    }
                } else if !images.isEmpty {
                    append(.user, blocks: images, into: &messages)
                }
            case "assistant":
                var blocks: [ChatMessage.Block] = []
                for block in contentBlocks(message) {
                    switch block["type"] as? String {
                    case "text":
                        if let text = block["text"] as? String,
                           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            blocks += splitMarkdown(text)
                        }
                    case "tool_use":
                        blocks.append(.tool(ToolCall.fromClaude(
                            id: block["id"] as? String ?? UUID().uuidString,
                            name: block["name"] as? String ?? "tool",
                            input: block["input"] as? [String: Any] ?? [:]
                        )))
                    case "thinking":
                        // A thinking block is a STEP like a tool call
                        // (2026-09-27): its summary's first line becomes
                        // the chip, so the run reads "Thinking · Planning
                        // the wave physics" instead of hiding the work.
                        if let text = block["thinking"] as? String,
                           !thinkingBrief(text).isEmpty {
                            // Keyed by the line + position, not a fresh
                            // UUID: a re-read must name it the same, or
                            // its view rebuilds on every reload.
                            let line = obj["uuid"] as? String ?? "m\(messages.count)"
                            blocks.append(.tool(.thinking(id: "think:\(line):\(blocks.count)", text: text)))
                        }
                    default:
                        break
                    }
                }
                if !blocks.isEmpty {
                    append(.assistant, blocks: blocks, into: &messages)
                    // Register the calls at their final positions (append
                    // may have merged them into the previous message).
                    let index = messages.count - 1
                    for (offset, block) in messages[index].blocks.enumerated() {
                        if case let .tool(call) = block, call.status == .running,
                           call.kind != .think {
                            pendingCalls[call.id] = [index, offset]
                        }
                    }
                }
            default:
                break
            }
        }

        /// The conversation as it stands. A call whose result never came
        /// (an interrupted turn) isn't running any more.
        public var result: [ChatMessage] {
            var out = messages
            for at in pendingCalls.values
            where at.count == 2 && at[0] < out.count && at[1] < out[at[0]].blocks.count {
                if case var .tool(call) = out[at[0]].blocks[at[1]] {
                    call.status = .done
                    out[at[0]].blocks[at[1]] = .tool(call)
                }
            }
            return out
        }
    }

    /// A thinking summary reduced to one line for a chip or the working
    /// row: the first sentence (or line), whitespace collapsed, capped at
    /// 110 characters. The API streams thinking as SUMMARIES (verified
    /// 2026-09-24: a two-minute think delivered ~130 chars), so the first
    /// sentence is a real description of the step, not a fragment.
    public static func thinkingBrief(_ text: String) -> String {
        let collapsed = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        var first = collapsed
        if let end = collapsed.firstIndex(where: { ".!?".contains($0) }) {
            let candidate = collapsed[...end]
            // Skip abbreviation-length "sentences" ("e.g." / "1.").
            if candidate.count > 12 { first = String(candidate) }
        }
        let trimmed = first.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "#", with: "")
        if trimmed.count > 110 {
            return String(trimmed.prefix(107)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return trimmed
    }

    private static func codexTranscript(path: String) -> [ChatMessage] {
        var messages: [ChatMessage] = []
        scanLines(path: path, maxBytes: .max) { obj in
            codexFeed(obj, into: &messages)
            return true
        }
        return messages
    }

    /// One line of a codex rollout.
    private static func codexFeed(_ obj: [String: Any], into messages: inout [ChatMessage]) {
            guard obj["type"] as? String == "response_item",
                  let payload = obj["payload"] as? [String: Any],
                  payload["type"] as? String == "message",
                  let text = codexContentText(payload) else { return }
            switch payload["role"] as? String {
            case "user":
                if let clean = cleanUserText(text) {
                    if clean.hasPrefix(handoffPrefix) {
                        append(.user, blocks: [.text(handoffNote)], into: &messages)
                    } else {
                        append(.user, blocks: userBlocks(clean), into: &messages)
                    }
                }
                // Codex's injected project-context blob (`<INSTRUCTIONS>`)
                // is skipped entirely — it isn't something the user said,
                // and a stand-in line just cluttered the first bubble.
            case "assistant":
                // Codex Desktop encodes tool traffic as marked-up text.
                if let chip = codexToolChip(text) {
                    append(.assistant, blocks: [chip], into: &messages)
                } else if !text.hasPrefix("[external_agent_tool_result]") {
                    append(.assistant, blocks: splitMarkdown(text), into: &messages)
                }
            default:
                break
            }
    }

    /// `[external_agent_tool_call: Bash]\ndescription: …` → a tool chip.
    private static func codexToolChip(_ text: String) -> ChatMessage.Block? {
        guard text.hasPrefix("[external_agent_tool_call:") else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        let name = lines.first.map {
            $0.dropFirst("[external_agent_tool_call:".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ]"))
        } ?? "tool"
        var detail = ""
        if lines.count > 1, !lines[1].hasPrefix("[/") {
            detail = String(lines[1])
            for prefix in ["description: ", "file: ", "command: "]
            where detail.hasPrefix(prefix) {
                detail = String(detail.dropFirst(prefix.count))
            }
        }
        let kind: ToolCall.Kind = switch String(name) {
        case "Bash", "Shell": .shell
        case "Edit", "Write", "MultiEdit": .edit
        case "Read": .read
        case "Grep", "Glob", "WebSearch": .search
        case "WebFetch": .fetch
        default: .other
        }
        return .tool(.simple(name: String(name), detail: condense(detail), kind: kind))
    }

    // MARK: - Cross-harness transplants

    /// Neither CLI can read the other's store, but both provably resume
    /// session files written by someone else (verified for `claude
    /// --resume` with a synthetic file; ChatGPT Desktop's import proves
    /// the codex side). So "continue this chat with the other model"
    /// transpiles the transcript into a fresh native session for the
    /// target CLI and returns its id for a real resume — full history,
    /// original file untouched.
    public static func exportToClaude(_ messages: [ChatMessage], projectPath: String) -> String? {
        guard !messages.isEmpty else { return nil }
        let sid = UUID().uuidString.lowercased()
        let dir = claudeProjectDir(for: projectPath)
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true
        )
        let stamp = isoNow()
        var lines: [String] = []
        var parent: Any = NSNull()
        for message in messages {
            let text = flatten(message)
            guard !text.isEmpty else { continue }
            let user = message.role == .user
            let uuid = UUID().uuidString.lowercased()
            let obj: [String: Any] = [
                "type": user ? "user" : "assistant",
                "message": [
                    "role": user ? "user" : "assistant",
                    // Claude writes user turns as bare strings and
                    // assistant turns as content blocks; mirror that.
                    "content": user ? text : [["type": "text", "text": text]],
                ] as [String: Any],
                "uuid": uuid, "parentUuid": parent, "sessionId": sid,
                "timestamp": stamp, "cwd": projectPath, "version": "2.1.0",
                "isSidechain": false, "userType": "external", "gitBranch": "",
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  let line = String(data: data, encoding: .utf8) else { continue }
            lines.append(line)
            parent = uuid
        }
        guard !lines.isEmpty else { return nil }
        let body = lines.joined(separator: "\n") + "\n"
        guard (try? body.write(
            toFile: dir + "/" + sid + ".jsonl", atomically: true, encoding: .utf8
        )) != nil else { return nil }
        return sid
    }

    /// `originator: "Houston"` hides the file from the chat index (used
    /// for cross-harness transplants, whose original stays listed); pass
    /// anything else to create a file that IS listed (duplicates).
    public static func exportToCodex(
        _ messages: [ChatMessage], projectPath: String, originator: String = "Houston"
    ) -> String? {
        guard !messages.isEmpty else { return nil }
        let sid = UUID().uuidString.lowercased()
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let dir = String(
            format: "%@/.codex/sessions/%04d/%02d/%02d",
            home, parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1
        )
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true
        )
        let stamp = isoNow()
        let meta: [String: Any] = [
            "timestamp": stamp,
            "type": "session_meta",
            "payload": [
                "session_id": sid, "id": sid, "timestamp": stamp,
                "cwd": projectPath, "originator": originator,
                "cli_version": "", "source": "houston",
                "model_provider": "openai",
            ] as [String: Any],
        ]
        var lines: [Any] = [meta]
        for message in messages {
            let text = flatten(message)
            guard !text.isEmpty else { continue }
            let user = message.role == .user
            lines.append([
                "timestamp": stamp,
                "type": "response_item",
                "payload": [
                    "type": "message",
                    "role": user ? "user" : "assistant",
                    "content": [[
                        "type": user ? "input_text" : "output_text",
                        "text": text,
                    ]],
                ] as [String: Any],
            ] as [String: Any])
        }
        let encoded = lines.compactMap { obj -> String? in
            guard let data = try? JSONSerialization.data(withJSONObject: obj)
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
        guard encoded.count == lines.count else { return nil }
        let file = "rollout-" + fileStamp(now) + "-" + sid + ".jsonl"
        let body = encoded.joined(separator: "\n") + "\n"
        guard (try? body.write(
            toFile: dir + "/" + file, atomically: true, encoding: .utf8
        )) != nil else { return nil }
        return sid
    }

    /// The rollout file a codex export just wrote, found by its id.
    public static func codexRolloutPath(id: String) -> String? {
        let root = home + "/.codex/sessions"
        guard let walker = FileManager.default.enumerator(atPath: root) else { return nil }
        for case let rel as String in walker where rel.hasSuffix("-\(id).jsonl") {
            return root + "/" + rel
        }
        return nil
    }

    /// Character budget under which a transplant copies the chat whole —
    /// roughly 10k tokens; beyond it the head is compressed into a
    /// mission-log-style handoff so the target model doesn't pay for (or
    /// overflow on) the full history.
    public static let fullTransplantMax = 40_000
    /// The verbatim tail kept alongside a handoff brief — the in-flight
    /// exchange the next message actually engages with.
    private static let transplantTailBudget = 12_000

    public static func flatSize(_ messages: [ChatMessage]) -> Int {
        messages.reduce(0) { $0 + flatten($1).count }
    }

    /// Splits a long transcript for transplanting: the recent tail stays
    /// verbatim, the head comes back as chunk strings sized for the
    /// on-device summarizer (only the most recent ~35k chars of head —
    /// mission-log philosophy: distant history lives in the repo).
    public static func splitForHandoff(
        _ messages: [ChatMessage]
    ) -> (headChunks: [String], tail: [ChatMessage]) {
        var tail: [ChatMessage] = []
        var budget = transplantTailBudget
        var index = messages.count - 1
        while index >= 0, budget > 0 {
            let size = flatten(messages[index]).count
            tail.insert(messages[index], at: 0)
            budget -= size
            index -= 1
        }
        var chunks: [String] = []
        var current = ""
        for message in messages[0..<max(index + 1, 0)] {
            let role = message.role == .user ? "User" : "Assistant"
            current += role + ": " + flatten(message) + "\n\n"
            if current.count > 2_800 {
                chunks.append(current)
                current = ""
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return (Array(chunks.suffix(12)), tail)
    }

    /// The transplant's opening message: the brief, framed so the target
    /// model treats it as authoritative context. The prefix is the render
    /// marker — transcripts collapse the whole brief to `handoffNote`, so
    /// the chat view shows a one-liner while the model keeps the detail.
    public static let handoffPrefix = "[Handoff] This conversation continues"
    public static let handoffNote = "Brought the model up to speed on the earlier conversation."
    /// `fullTranscript` (context-rollover only) rides INSIDE the brief
    /// message, so the prefix-collapse hides it from the chat view while
    /// the model keeps the path to the complete sealed history.
    public static func handoffMessage(
        brief: String, from harness: ChatHarness, fullTranscript: String? = nil
    ) -> ChatMessage {
        var text = handoffPrefix + " from a session run under "
            + harness.rawValue + ". Brief of the earlier work:\n\n" + brief
        if let fullTranscript {
            text += "\n\nThe complete earlier transcript is on disk at "
                + fullTranscript
                + " — read or grep it when the brief isn't enough."
        }
        text += "\n\nPick up from this handoff and the recent messages that follow."
        return ChatMessage(role: .user, blocks: [.text(text)])
    }

    /// A message's blocks as one plain-text body for the target harness.
    /// Capsule chips round-trip as their marker line, so a transplanted
    /// chat re-renders (and re-references) them intact.
    public static func flatten(_ message: ChatMessage) -> String {
        message.blocks.compactMap { block -> String? in
            switch block {
            case let .text(text): text
            case let .code(code, lang): "```" + (lang ?? "") + "\n" + code + "\n```"
            case let .tool(call): "[\(call.chipText)]"
            case let .capsule(title, file):
                "[Capsule \"\(title)\" @ \(file)] An earlier chat from this "
                    + "project, attached as context — read or grep its "
                    + "transcript for specifics when needed."
            case let .fragment(title, text):
                "[Fragment \"\(title)\"]\n" + text + "\n[/Fragment]"
            // The path IS the wire format — re-sends and transplants
            // keep the image readable by the CLI.
            case let .image(path): path
            // Bytes don't transplant; the target model gets a marker.
            case .imageData: "[attached image]"
            }
        }.joined(separator: "\n\n")
    }

    private static func isoNow() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    private static func fileStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    // MARK: - Shared parsing helpers

    /// Runs `handle` per parsed JSONL line until it returns false or the
    /// byte budget runs out.
    private static func scanLines(
        path: String, maxBytes: Int, handle: ([String: Any]) -> Bool
    ) {
        guard let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        var carry = Data()
        var consumed = 0
        while consumed < maxBytes {
            guard let chunk = try? file.read(upToCount: 262_144), !chunk.isEmpty else { break }
            consumed += chunk.count
            let data = carry.isEmpty ? chunk : carry + chunk
            // Walk the lines by index: removing each line from the front
            // of the buffer re-copied the rest of it every time.
            var start = data.startIndex
            while let newline = data[start...].firstIndex(of: 0x0A) {
                let line = data[start..<newline]
                start = newline + 1
                guard !line.isEmpty,
                      let obj = (try? JSONSerialization.jsonObject(with: line))
                        as? [String: Any] else { continue }
                if !handle(obj) { return }
            }
            carry = Data(data[start...])
        }
        if !carry.isEmpty,
           let obj = (try? JSONSerialization.jsonObject(with: carry)) as? [String: Any] {
            _ = handle(obj)
        }
    }

    /// Complete lines from byte `offset` on; returns the offset after the
    /// last complete line. A trailing partial line (a write in progress)
    /// waits for the next read.
    private static func scanLines(
        path: String, from offset: Int, handle: ([String: Any]) -> Void,
        tail: (([String: Any]) -> Void)? = nil
    ) -> Int {
        guard let file = FileHandle(forReadingAtPath: path) else { return offset }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: UInt64(offset))) != nil else { return offset }
        var consumed = offset
        var carry = Data()
        while true {
            guard let chunk = try? file.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            let data = carry.isEmpty ? chunk : carry + chunk
            var start = data.startIndex
            while let newline = data[start...].firstIndex(of: 0x0A) {
                let line = data[start..<newline]
                consumed += newline - start + 1
                start = newline + 1
                if !line.isEmpty,
                   let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                    handle(obj)
                }
            }
            carry = Data(data[start...])
        }
        // A last line with no newline yet: shown, but not consumed, so a
        // later read sees it again whole.
        if let tail, !carry.isEmpty,
           let obj = (try? JSONSerialization.jsonObject(with: carry)) as? [String: Any] {
            tail(obj)
        }
        return consumed
    }

    private static func contentBlocks(_ message: [String: Any]) -> [[String: Any]] {
        if let blocks = message["content"] as? [[String: Any]] { return blocks }
        if let text = message["content"] as? String { return [["type": "text", "text": text]] }
        return []
    }

    /// The user's actual words from a Claude transcript line — nil for tool
    /// results, hook noise, and command bookkeeping.
    private static func claudeUserText(_ obj: [String: Any]) -> String? {
        guard obj["type"] as? String == "user",
              obj["isSidechain"] as? Bool != true,
              obj["isMeta"] as? Bool != true,
              let message = obj["message"] as? [String: Any] else { return nil }
        var parts: [String] = []
        for block in contentBlocks(message) where block["type"] as? String == "text" {
            if let text = block["text"] as? String { parts.append(text) }
        }
        guard !parts.isEmpty else { return nil }
        return cleanUserText(parts.joined(separator: "\n"))
    }

    /// Base64 `image` blocks on a Claude user line, decoded for the
    /// thumbnail. Only top-level blocks: an image inside a tool_result
    /// (a screenshot a tool took) is the tool's output, not the user's.
    private static func claudeUserImages(_ message: [String: Any]) -> [ChatMessage.Block] {
        contentBlocks(message).compactMap { block in
            guard block["type"] as? String == "image",
                  let source = block["source"] as? [String: Any],
                  source["type"] as? String == "base64",
                  let encoded = source["data"] as? String,
                  let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  !data.isEmpty else { return nil }
            return .imageData(data, mediaType: source["media_type"] as? String ?? "image/png")
        }
    }

    /// Strips harness wrappers out of user text: system reminders and
    /// command bookkeeping become either nothing or the bare "/command".
    private static func cleanUserText(_ raw: String) -> String? {
        var text = raw
        for tag in ["system-reminder", "environment_context", "user_instructions",
                    "local-command-stdout", "command-message", "command-args",
                    "local-command-caveat", "bash-stdout", "bash-stderr",
                    // Background-task completions are injected as
                    // user-role messages — harness plumbing, not the user.
                    "task-notification",
                    // Codex injects its project context (AGENTS.md, plugin
                    // roster) into the first recorded user turn.
                    "INSTRUCTIONS", "recommended_plugins"] {
            text = stripTag(tag, from: text)
        }
        // Interrupt bookkeeping ("[Request interrupted by user]" and
        // variants) is likewise injected, never typed.
        text = text.replacingOccurrences(
            of: #"(?m)^\[Request interrupted[^\]]*\]$"#,
            with: "",
            options: .regularExpression
        )
        // Codex titles its injected AGENTS.md blob with a heading OUTSIDE
        // the <INSTRUCTIONS> tags — stripping the tags orphans it.
        text = text.replacingOccurrences(
            of: #"(?m)^#{0,6}\s*AGENTS\.md instructions for [^\n]*$"#,
            with: "",
            options: .regularExpression
        )
        // Bash-mode input renders as a shell line — and reads as one to
        // `isCommandLike`, so it never names a chat.
        text = text.replacingOccurrences(
            of: #"<bash-input>([\s\S]*?)</bash-input>"#,
            with: "\\$ $1",
            options: .regularExpression
        )
        if let range = text.range(
            of: #"<command-name>([^<]*)</command-name>"#, options: .regularExpression
        ) {
            let name = text[range]
                .replacingOccurrences(of: "<command-name>", with: "")
                .replacingOccurrences(of: "</command-name>", with: "")
            text = text.replacingCharacters(in: range, with: name)
        }
        if text.hasPrefix("Caveat: The messages below were generated") { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stripTag(_ tag: String, from text: String) -> String {
        text.replacingOccurrences(
            of: "<\(tag)>[\\s\\S]*?</\(tag)>",
            with: "",
            options: .regularExpression
        )
    }

    /// A one-line summary of a tool call's input for the chip.
    private static func toolDetail(input: [String: Any]?) -> String {
        guard let input else { return "" }
        for key in ["description", "file_path", "command", "pattern", "query",
                    "prompt", "url", "path"] {
            if let value = input[key] as? String, !value.isEmpty {
                return condense(value)
            }
        }
        return ""
    }

    /// First line, whitespace-collapsed, capped for list rows and chips.
    public static func condense(_ text: String) -> String {
        let line = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first.map(String.init) ?? text
        let flat = line.trimmingCharacters(in: .whitespaces)
        return flat.count > 160 ? String(flat.prefix(160)) + "…" : flat
    }

    /// Matches a capsule attachment's marker line — see
    /// `ChatCapsule.referenceText` for the writer.
    private static let capsuleMarker = try? NSRegularExpression(
        pattern: #"^\[Capsule "([^"]*)" @ ([^\]]+)\]"#
    )

    /// Matches a quoted fragment's opening marker — see
    /// `CapsuleMessageRow.referenceText` for the writer. The body runs
    /// until the `[/Fragment]` line; only the label renders.
    private static let fragmentMarker = try? NSRegularExpression(
        pattern: #"^\[Fragment "([^"]*)""#
    )

    /// A user message's blocks, with capsule attachment markers pulled
    /// out as chips and quoted fragments collapsed to chips (the chip
    /// leads; the marker's body is for the model, not the reader).
    public static func userBlocks(_ text: String) -> [ChatMessage.Block] {
        let hasCapsule = text.contains("[Capsule \"")
        let hasFragment = text.contains("[Fragment \"")
        guard hasCapsule || hasFragment else {
            let (images, prose) = extractImages(text)
            return images + splitMarkdown(prose)
        }
        var chips: [ChatMessage.Block] = []
        var rest: [String] = []
        var fragmentTitle: String?
        var fragmentBody: [String] = []
        for line in text.components(separatedBy: "\n") {
            if let title = fragmentTitle {
                if line.trimmingCharacters(in: .whitespaces) == "[/Fragment]" {
                    chips.append(.fragment(
                        title: title,
                        text: fragmentBody.joined(separator: "\n")
                    ))
                    fragmentTitle = nil
                    fragmentBody = []
                } else {
                    fragmentBody.append(line)
                }
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            if let capsuleMarker,
               let match = capsuleMarker.firstMatch(in: line, range: range),
               let titleRange = Range(match.range(at: 1), in: line),
               let fileRange = Range(match.range(at: 2), in: line) {
                chips.append(.capsule(
                    title: String(line[titleRange]),
                    file: String(line[fileRange])
                ))
            } else if let fragmentMarker,
                      let match = fragmentMarker.firstMatch(in: line, range: range),
                      let titleRange = Range(match.range(at: 1), in: line) {
                fragmentTitle = String(line[titleRange])
            } else {
                rest.append(line)
            }
        }
        // An unterminated fragment (shouldn't happen) still chips.
        if let title = fragmentTitle {
            chips.append(.fragment(
                title: title, text: fragmentBody.joined(separator: "\n")
            ))
        }
        // Images extracted from the non-fragment text only — a quoted
        // fragment's body may legitimately mention image paths.
        let (images, prose) = extractImages(rest.joined(separator: "\n"))
        return chips + images + splitMarkdown(prose)
    }

    /// Matches an attached image's path in user text — absolute or
    /// tilde'd, quoted (the composer quotes paths with spaces) or bare.
    private static let imagePathRegex = try? NSRegularExpression(
        pattern: #""[~/][^"\n]+\.(?:png|jpe?g|gif|webp|heic|tiff?|bmp)""#
            + #"|(?<![\S"])[~/][^\s"]+\.(?:png|jpe?g|gif|webp|heic|tiff?|bmp)\b"#,
        options: [.caseInsensitive]
    )

    /// Pulls attached image paths out of a user message so they render as
    /// thumbnails instead of URLs; returns the remaining prose.
    private static func extractImages(
        _ text: String
    ) -> (images: [ChatMessage.Block], prose: String) {
        let split = imagePaths(in: text)
        return (split.paths.map { .image(path: $0) }, split.prose)
    }

    /// The attached image paths in a composed message (absolute, tilde
    /// expanded) and the prose without them. The send path uses this to
    /// turn the paths into real image blocks for Claude.
    public static func imagePaths(in text: String) -> (paths: [String], prose: String) {
        guard let imagePathRegex, text.contains("/") else { return ([], text) }
        let ns = text as NSString
        let matches = imagePathRegex.matches(
            in: text, range: NSRange(location: 0, length: ns.length)
        )
        guard !matches.isEmpty else { return ([], text) }
        var paths: [String] = []
        var prose = text
        for match in matches {
            let raw = ns.substring(with: match.range)
            var path = raw
            if path.hasPrefix("\"") { path = String(path.dropFirst().dropLast()) }
            paths.append((path as NSString).expandingTildeInPath)
            prose = prose.replacingOccurrences(of: raw, with: "")
        }
        return (paths, prose.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The part of a still-streaming text block that is safe to render
    /// (2026-12-20). Half-written markdown rendered raw and then snapped
    /// into shape when it completed: literal `**` until the bold closed,
    /// a table's first row drawn as a headerless table until its
    /// delimiter row landed, a fence's backticks shown as text until the
    /// third. This holds such a construct back until it is whole. The
    /// result is always a PREFIX of `text` — nothing is dropped, the next
    /// flush or the finished block carries the rest — and finished text
    /// renders exactly as before.
    public static func streamingStablePrefix(_ text: String) -> String {
        // The line still being written starts after the last newline.
        let partialStart = text.lastIndex(of: "\n").map { text.index(after: $0) }
            ?? text.startIndex
        let partial = text[partialStart...]
        let finished = text[..<partialStart]
        // Fence state over the finished lines (CommonMark-ish: a run of 3+
        // ` or ~ opens; a bare run of the same character, at least as
        // long, closes).
        var fence: (char: Character, count: Int)?
        var lastLine: Substring?
        var lastLineStart = text.startIndex
        var previousLine: Substring?
        var lineStart = finished.startIndex
        for line in finished.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            let t = line.drop { $0 == " " }
            if let open = fence {
                let run = t.prefix { $0 == open.char }.count
                if run >= open.count, t.dropFirst(run).allSatisfy(\.isWhitespace) { fence = nil }
            } else if let c = t.first, c == "`" || c == "~" {
                let run = t.prefix { $0 == c }.count
                if run >= 3 { fence = (c, run) }
            }
            previousLine = lastLine
            lastLine = line
            lastLineStart = lineStart
            lineStart = text.index(line.endIndex, offsetBy: 1)
        }
        let p = partial.drop { $0 == " " }
        if let open = fence {
            // Inside code: only a closing fence in progress would flicker.
            if let c = p.first, c == open.char, p.allSatisfy({ $0 == c }) {
                return String(finished)
            }
            return text
        }
        // A table's first row waits for its delimiter row (and the
        // delimiter row itself is a partial `|` line, held below).
        func isRow(_ line: Substring?) -> Bool {
            line?.drop { $0 == " " }.hasPrefix("|") ?? false
        }
        if isRow(lastLine), !isRow(previousLine) {
            return String(text[..<lastLineStart])
        }
        // Whole-line holds: a fence opener (with its info string) being
        // typed, a table row, a line opening with `<` (the answer-buttons
        // comment, hidden once whole), or a block marker with nothing
        // after it yet (`#`, `- `, `1.`, `>`, `---`) — each changes the
        // line's shape the moment it completes.
        if p.hasPrefix("```") || p.hasPrefix("~~~")
            || (!p.isEmpty && p.allSatisfy { $0 == "`" || $0 == "~" })
            || p.hasPrefix("|")
            || p.hasPrefix("<")
            || isBareMarker(p) {
            return String(finished)
        }
        return String(finished) + holdingBackInline(partial)
    }

    /// A line that is only a block marker so far.
    private static func isBareMarker(_ line: Substring) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        if t.count <= 6, t.allSatisfy({ $0 == "#" }) { return true }
        if t == "-" || t == "*" || t == "+" || t == ">" { return true }
        if t.count >= 2, let c = t.first, "-*_".contains(c), t.allSatisfy({ $0 == c }) { return true }
        if let last = t.last, last == "." || last == ")",
           t.count >= 2, t.count <= 10, t.dropLast().allSatisfy(\.isNumber) { return true }
        return false
    }

    /// The streaming line cut before an inline construct that hasn't
    /// closed: `**bold`, `` `code ``, `[link` / `[link](url`.
    private static func holdingBackInline(_ line: Substring) -> Substring {
        var line = line
        if let cut = unclosedRun(of: "**", in: line) { line = line[..<cut] }
        if let cut = unclosedRun(of: "`", in: line) { line = line[..<cut] }
        if let open = line.lastIndex(of: "[") {
            let rest = line[line.index(after: open)...]
            if let close = rest.firstIndex(of: "]") {
                let after = rest[rest.index(after: close)...]
                if after.hasPrefix("("), !after.contains(")") { line = line[..<open] }
            } else {
                line = line[..<open]
            }
        }
        return line
    }

    /// Where the last `marker` starts when the line holds an odd number
    /// of them (the last one is still open).
    private static func unclosedRun(of marker: String, in line: Substring) -> String.Index? {
        var count = 0
        var last: String.Index?
        var search = line.startIndex
        while let found = line[search...].range(of: marker) {
            count += 1
            last = found.lowerBound
            search = found.upperBound
        }
        return count % 2 == 1 ? last : nil
    }

    /// Splits fenced code out of markdown so the view can render it as a
    /// monospace card instead of mangled inline text. Fences follow
    /// CommonMark (2026-10-20): ``` or ~~~, three or more, and only a
    /// bare fence of the same character at least as long closes one — so
    /// a ``` inside a ```` block (markdown samples, the README-in-a-reply
    /// case) stays code instead of ending the card early and spilling
    /// the rest as prose. Code keeps its indentation: the old whole-block
    /// trim ate the first line's leading spaces, so an indented snippet
    /// started flush-left while the lines under it kept theirs.
    public static func splitMarkdown(_ text: String) -> [ChatMessage.Block] {
        var blocks: [ChatMessage.Block] = []
        var current: [String] = []
        var fence: (char: Character, length: Int, indent: Int, lang: String?)?
        func flushText() {
            let joined = current.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.text(joined)) }
            current = []
        }
        func flushCode(_ open: (char: Character, length: Int, indent: Int, lang: String?)) {
            // Only the fence's own indent comes off each line (a fence
            // inside a list item), and only blank edge lines go.
            var lines = current.map { line -> String in
                let lead = line.prefix { $0 == " " }.count
                return String(line.dropFirst(min(lead, open.indent)))
            }
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                lines.removeFirst()
            }
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                lines.removeLast()
            }
            if !lines.isEmpty {
                blocks.append(.code(lines.joined(separator: "\n"), lang: open.lang))
            }
            current = []
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fenceMarker(trimmed) {
                if let open = fence {
                    if marker.char == open.char, marker.length >= open.length,
                       marker.rest.trimmingCharacters(in: .whitespaces).isEmpty {
                        flushCode(open)
                        fence = nil
                    } else {
                        current.append(line)
                    }
                } else {
                    flushText()
                    // The info string's first word is the language
                    // ("bash title=x" → bash).
                    let hint = marker.rest.trimmingCharacters(in: .whitespaces)
                        .split(separator: " ").first.map(String.init) ?? ""
                    fence = (
                        marker.char, marker.length,
                        line.prefix { $0 == " " }.count,
                        hint.isEmpty ? nil : hint
                    )
                }
                continue
            }
            current.append(line)
        }
        // An unclosed fence (a reply still streaming) is still code.
        if let open = fence { flushCode(open) } else { flushText() }
        return blocks
    }

    /// A fence line's marker: its character, run length and whatever
    /// follows (the info string). A backtick fence can't carry backticks
    /// after it — that's an inline code span, not a fence.
    private static func fenceMarker(
        _ trimmed: String
    ) -> (char: Character, length: Int, rest: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let length = trimmed.prefix { $0 == first }.count
        guard length >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(length))
        if first == "`", rest.contains("`") { return nil }
        return (first, length, rest)
    }

    /// Live-turn blocks in the shape the parser gives the same reply once
    /// it's on disk: text runs split around their code fences. The stream
    /// delivers raw markdown, so a streamed code sample used to render as
    /// fenced prose and snap into a code card when the turn-end re-read
    /// replaced it. With the two shapes equal that swap moves nothing.
    public static func parsedShape(_ blocks: [ChatMessage.Block]) -> [ChatMessage.Block] {
        blocks.flatMap { block -> [ChatMessage.Block] in
            if case let .text(text) = block { return splitMarkdown(text) }
            return [block]
        }
    }

    /// Consecutive same-role lines merge into one message so a multi-part
    /// assistant turn reads as a single reply.
    private static func append(
        _ role: ChatMessage.Role,
        blocks: [ChatMessage.Block],
        into messages: inout [ChatMessage]
    ) {
        guard !blocks.isEmpty else { return }
        if let last = messages.indices.last, messages[last].role == role {
            messages[last].blocks += blocks
        } else {
            // Ordinal ids: transcripts only ever grow at the tail, so an
            // existing message keeps its id across reloads.
            messages.append(ChatMessage(
                id: "m\(messages.count)", role: role, blocks: blocks
            ))
        }
    }
}

/// Pinned/archived flags per chat file, persisted to
/// `Application Support/Houston/chat-meta.json`. Renames live in
/// `ChatTitler`'s title overlay, not here.
@MainActor
public final class ChatMetaStore: ObservableObject {
    public static let shared = ChatMetaStore()

    @Published public private(set) var pinned: Set<String> = []
    @Published public private(set) var archived: Set<String> = []
    /// Chats forked off another chat: file → the file it branched from.
    /// Drives the branch glyph in the sidebar.
    @Published public private(set) var branches: [String: String] = [:]
    /// Context-rollover chains: new session file → the file it continued
    /// from. The chain presents as ONE chat — the sidebar lists only the
    /// head (superseded segments are hidden), and the transcript view
    /// offers "Show earlier conversation" up the chain.
    @Published public private(set) var continuations: [String: String] = [:]
    /// Files hidden because a continuation superseded them.
    public private(set) var supersededFiles: Set<String> = []
    /// Each chat's model as last sent or picked in its composer (harness,
    /// arg, provider, effort, permission) — so leaving a chat and coming
    /// back (or relaunching) doesn't snap it to the harness default. Not
    /// published: composers read it on mount, nothing re-renders on it.
    public private(set) var models: [String: [String: String]] = [:]

    private struct Blob: Codable {
        public var pinned: [String] = []
        public var archived: [String] = []
        public var branches: [String: String]?
        public var continuations: [String: String]?
        public var models: [String: [String: String]]?
    }

    private static var fileURL: URL {
        ChatEngine.supportFile("chat-meta.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let blob = try? JSONDecoder().decode(Blob.self, from: data) {
            pinned = Set(blob.pinned)
            archived = Set(blob.archived)
            branches = blob.branches ?? [:]
            continuations = blob.continuations ?? [:]
            supersededFiles = Set(continuations.values)
            models = blob.models ?? [:]
        }
    }

    private func save() {
        let blob = Blob(
            pinned: Array(pinned), archived: Array(archived),
            branches: branches, continuations: continuations,
            models: models
        )
        guard let data = try? JSONEncoder().encode(blob) else { return }
        try? FileManager.default.createDirectory(
            at: Self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    public func togglePin(_ file: String) {
        if pinned.contains(file) { pinned.remove(file) } else { pinned.insert(file) }
        save()
    }

    public func toggleArchive(_ file: String) {
        if archived.contains(file) {
            archived.remove(file)
        } else {
            archived.insert(file)
            pinned.remove(file)
        }
        save()
    }

    public func markBranch(_ file: String, of parent: String) {
        branches[file] = parent
        save()
    }

    /// Record a context rollover: `file` continues `parent`. The parent
    /// leaves the sidebar (hidden as superseded), and the chat identity —
    /// pin included — moves to the head.
    public func markContinuation(_ file: String, of parent: String) {
        continuations[file] = parent
        supersededFiles.insert(parent)
        if pinned.remove(parent) != nil { pinned.insert(file) }
        if models[file] == nil, let model = models[parent] { models[file] = model }
        save()
    }

    public func setModel(_ fields: [String: String], for file: String) {
        guard models[file] != fields else { return }
        models[file] = fields
        save()
    }

    /// A deleted chat's flags go with it. Deleting a chain head also
    /// un-supersedes its parent, so the earlier conversation resurfaces
    /// instead of orphaning invisibly.
    public func forget(_ file: String) {
        guard pinned.contains(file) || archived.contains(file)
            || branches[file] != nil || continuations[file] != nil
            || supersededFiles.contains(file) || models[file] != nil else { return }
        pinned.remove(file)
        archived.remove(file)
        branches.removeValue(forKey: file)
        models.removeValue(forKey: file)
        if let parent = continuations.removeValue(forKey: file),
           !continuations.values.contains(parent) {
            supersededFiles.remove(parent)
        }
        save()
    }

    /// Sidebar order: pinned first, archived gone.
    public func arrangeSidebar(_ refs: [ChatSessionRef]) -> [ChatSessionRef] {
        let visible = refs.filter { !archived.contains($0.filePath) }
        return visible.filter { pinned.contains($0.filePath) }
            + visible.filter { !pinned.contains($0.filePath) }
    }

    /// Browser order: pinned first, archived last (dimmed there, and the
    /// only place they can be unarchived from).
    public func arrangeBrowser(_ refs: [ChatSessionRef]) -> [ChatSessionRef] {
        refs.filter { pinned.contains($0.filePath) }
            + refs.filter { !pinned.contains($0.filePath) && !archived.contains($0.filePath) }
            + refs.filter { archived.contains($0.filePath) && !pinned.contains($0.filePath) }
    }
}

/// Per-project chat index for the sidebar: sessions load off-main and are
/// cached, so the entries builder can read them synchronously.
@MainActor
public final class ChatIndexStore: ObservableObject {
    public static let shared = ChatIndexStore()

    @Published public private(set) var chats: [String: [ChatSessionRef]] = [:]
    private var inFlight: Set<String> = []
    private var loadedAt: [String: Date] = [:]
    /// A forced refresh that arrived while one was running — run once
    /// more when it lands, instead of dropping it (a new chat's file
    /// could appear between the two and go unlisted for 30s).
    private var rerun: Set<String> = []

    /// One chat's file changed (a turn started or ended): re-stat just
    /// that file and move its row, instead of re-indexing the whole
    /// project — a full pass walks every session store and re-parses
    /// every ACP chat, and its publish re-rendered the root mid-swap. A
    /// file the list doesn't hold yet (a brand-new chat) takes the full
    /// refresh. Titles catch up on the next full refresh.
    public func touch(project: String, file: String) {
        guard chats[project]?.contains(where: { $0.filePath == file }) == true else {
            refresh(project, force: true)
            return
        }
        Task.detached(priority: .utility) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: file)
            guard let mtime = attributes?[.modificationDate] as? Date else { return }
            await MainActor.run {
                let store = ChatIndexStore.shared
                guard var refs = store.chats[project],
                      let index = refs.firstIndex(where: { $0.filePath == file }),
                      refs[index].modified != mtime else { return }
                let old = refs[index]
                refs[index] = ChatSessionRef(
                    harness: old.harness, filePath: old.filePath,
                    title: old.title, modified: mtime
                )
                refs.sort { $0.modified > $1.modified }
                store.chats[project] = refs
            }
        }
    }

    /// One serial pass over every project — the sidebar shows chats under
    /// all headers, and a sequential walk avoids a thundering herd on the
    /// first (uncached) Codex index.
    public func refreshAll(_ paths: [String]) {
        Task.detached(priority: .utility) {
            for path in paths {
                let skip = await MainActor.run { () -> Bool in
                    let store = ChatIndexStore.shared
                    if store.inFlight.contains(path) { return true }
                    if let at = store.loadedAt[path],
                       Date().timeIntervalSince(at) < 30 { return true }
                    store.inFlight.insert(path)
                    return false
                }
                if skip { continue }
                let onScreen = await MainActor.run { ChatEngine.onScreenChatFile() }
                let refs = ChatArchive.sessions(for: path)
                ChatIndexStore.warmLatest(refs, skipping: onScreen)
                await MainActor.run {
                    let store = ChatIndexStore.shared
                    store.inFlight.remove(path)
                    store.loadedAt[path] = Date()
                    if store.chats[path] != refs { store.chats[path] = refs }
                    // The sidebar shows the first few — name the weak ones.
                    ChatEngine.sessionsListed(Array(refs.prefix(8)))
                    if store.rerun.remove(path) != nil {
                        store.refresh(path, force: true)
                    }
                }
            }
        }
    }

    /// One-line previews for the chats panel: the latest message's text,
    /// parsed off-main and cached by file mtime, so a row renders its
    /// snippet synchronously once loaded.
    @MainActor
    public final class Snippets: ObservableObject {
        public static let shared = Snippets()

        @Published public private(set) var snippets: [String: String] = [:]
        private var loadedMtime: [String: Date] = [:]
        private var inFlight: Set<String> = []

        public func snippet(for file: String) -> String? { snippets[file] }

        /// One extract at a time, at utility QoS: opening the panel used
        /// to start a parse per visible row at once, right when the user
        /// was about to click one.
        nonisolated private static let queue = DispatchQueue(
            label: "houston.chat-snippets", qos: .utility
        )

        public func ensure(_ ref: ChatSessionRef) {
            let file = ref.filePath
            // The index already stamped the ref's mtime — re-statting
            // here ran on the main thread from every row's onAppear,
            // including scroll recycling.
            let mtime = ref.modified
            if loadedMtime[file] == mtime, snippets[file] != nil { return }
            guard !inFlight.contains(file) else { return }
            inFlight.insert(file)
            Self.queue.async {
                let text = Self.extract(ref)
                Task { @MainActor in
                    let store = Snippets.shared
                    store.inFlight.remove(file)
                    store.loadedMtime[file] = mtime
                    if store.snippets[file] != text {
                        store.snippets[file] = text
                    }
                }
            }
        }

        /// The last message's first run of real text, flattened to one
        /// line — what the conversation most recently said.
        nonisolated private static func extract(_ ref: ChatSessionRef) -> String {
            // An exact parse already in memory wins; then the file's tail;
            // a full read only when the tail carries no text at all (one
            // giant tool result, say).
            if let cached = ChatArchive.cachedTranscript(ref) {
                return lastText(cached) ?? ""
            }
            if let text = lastText(ChatArchive.tailMessages(ref)) { return text }
            return lastText(ChatArchive.transcript(ref, cache: false)) ?? ""
        }

        nonisolated private static func lastText(_ messages: [ChatMessage]) -> String? {
            for message in messages.reversed() {
                for block in message.blocks {
                    guard case let .text(text) = block else { continue }
                    let flat = text
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !flat.isEmpty { return String(flat.prefix(140)) }
                }
            }
            return nil
        }
    }

    /// Parse a project's most recent chat ahead of time (it's the one a
    /// project click opens), so switching projects renders from cache.
    /// Off-main; a no-op when the cache already holds it unchanged.
    /// The chat on screen is skipped: its view re-reads it itself, and
    /// warming it too parsed the same just-changed file twice at once.
    public nonisolated static func warmLatest(_ refs: [ChatSessionRef], skipping onScreen: String? = nil) {
        guard let latest = refs.max(by: { $0.modified < $1.modified }),
              latest.filePath != onScreen else { return }
        _ = ChatArchive.transcript(latest)
    }

    /// Indexing reads thousands of rollout heads on first run — refreshes
    /// are throttled per project unless forced.
    public func refresh(_ projectPath: String, force: Bool = false) {
        guard !inFlight.contains(projectPath) else {
            if force { rerun.insert(projectPath) }
            return
        }
        if !force, let at = loadedAt[projectPath],
           Date().timeIntervalSince(at) < 30 { return }
        inFlight.insert(projectPath)
        let onScreen = ChatEngine.onScreenChatFile()
        Task.detached(priority: .utility) {
            let refs = ChatArchive.sessions(for: projectPath)
            ChatIndexStore.warmLatest(refs, skipping: onScreen)
            await MainActor.run {
                let store = ChatIndexStore.shared
                store.inFlight.remove(projectPath)
                store.loadedAt[projectPath] = Date()
                if store.chats[projectPath] != refs {
                    store.chats[projectPath] = refs
                }
                ChatEngine.sessionsListed(Array(refs.prefix(8)))
                if store.rerun.remove(projectPath) != nil {
                    store.refresh(projectPath, force: true)
                }
            }
        }
    }
}
