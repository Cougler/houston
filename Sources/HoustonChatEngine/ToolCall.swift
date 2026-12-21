import Foundation

/// One tool invocation by the agent, in a shape every harness fills the
/// same way (2026-10-21). The chat renders THIS, never a harness's raw
/// event: a Claude `tool_use` + `tool_result`, a codex `item/completed`,
/// an ACP `tool_call` all become a `ToolCall`, so the diff card, the
/// shell-output block and the task list work for any model that
/// provides the fields — and a harness that only knows a name and a
/// line still gets a chip (`simple`).
///
/// Claude's fields are VERIFIED against the live CLI and its transcript
/// (probe 2026-10-21): the stream delivers results as `user` events with
/// `tool_use_result` (structured: Edit's `structuredPatch`, Bash's
/// `stdout`/`stderr`, Read's `file.content`), the transcript line keeps
/// the same object under `toolUseResult`.
public struct ToolCall: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case read, edit, write, shell, search, fetch, agent, todo, question, plan, skill, think, other
    }
    public enum Status: Equatable, Sendable { case running, done, failed }

    public let id: String
    /// The harness's own tool name ("Edit", "mcp__github__create_issue").
    public let name: String
    public var kind: Kind
    /// One line, in words: "Edit ChatView.swift", "Run npm test".
    public var title: String
    /// A second line when the title isn't the whole story: the command,
    /// the pattern, the URL.
    public var detail: String = ""
    public var filePath: String?
    public var command: String?
    /// An edit's change, or a written file as all-added lines.
    public var diff: FileDiff?
    /// Prose the call carries: a thinking summary, an agent's prompt, a
    /// plan's markdown.
    public var content: String?
    /// What came back, capped (`outputTruncated`): stdout, search hits,
    /// a read excerpt, an agent's report.
    public var output: String?
    public var outputTruncated = false
    public var isError = false
    public var todos: [TodoItem] = []
    public var questions: [Question] = []
    public var status: Status = .running
    /// The raw input, for the card's "raw" view and for approval
    /// echoes.
    public var inputJSON: String?

    public struct TodoItem: Equatable, Identifiable, Sendable {
        public enum State: String, Sendable { case pending, inProgress = "in_progress", completed }
        public let content: String
        public let state: State
        public var id: String { content }

        public init(content: String, state: State) {
            self.content = content
            self.state = state
        }
    }

    /// An AskUserQuestion question: the prompt, its chip header, the
    /// options offered, whether several may be picked.
    public struct Question: Equatable, Identifiable, Sendable {
        public struct Option: Equatable, Identifiable, Sendable {
            public let label: String
            public let description: String
            public var id: String { label }

            public init(label: String, description: String) {
                self.label = label
                self.description = description
            }
        }
        public let text: String
        public let header: String
        public let options: [Option]
        public let multiSelect: Bool
        public var id: String { text }

        public init(text: String, header: String, options: [Option], multiSelect: Bool) {
            self.text = text
            self.header = header
            self.options = options
            self.multiSelect = multiSelect
        }
    }

    /// A chip-only call for harnesses that give a name and a line.
    public static func simple(id: String = UUID().uuidString, name: String, detail: String, kind: Kind = .other) -> ToolCall {
        ToolCall(id: id, name: name, kind: kind, title: detail.isEmpty ? name : name + " · " + detail, status: .done)
    }

    /// A finished thinking block as a step.
    public static func thinking(id: String = UUID().uuidString, text: String) -> ToolCall {
        ToolCall(
            id: id, name: "Thinking", kind: .think,
            title: ChatArchive.thinkingBrief(text), content: text, status: .done
        )
    }

    /// The chip line the old `.tool(name:detail:)` block drew, kept for
    /// transplants and markdown export.
    public var chipText: String {
        switch kind {
        case .think: "Thinking · " + title
        default: detail.isEmpty ? title : title + " · " + detail
        }
    }

    /// "+12 −3" for an edit; nil otherwise.
    public var changeCounts: (added: Int, removed: Int)? {
        guard let diff else { return nil }
        return (diff.added, diff.removed)
    }
}

/// A unified diff for one file, in hunks of typed lines.
public struct FileDiff: Equatable, Sendable {
    public struct Line: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable { case context, added, removed }
        public let kind: Kind
        public let text: String
        public let id: Int

        public init(kind: Kind, text: String, id: Int) {
            self.kind = kind
            self.text = text
            self.id = id
        }
    }
    public struct Hunk: Equatable, Identifiable, Sendable {
        public let oldStart: Int
        public let newStart: Int
        public var lines: [Line]
        public var id: Int { oldStart * 100_000 + newStart }

        public init(oldStart: Int, newStart: Int, lines: [Line]) {
            self.oldStart = oldStart
            self.newStart = newStart
            self.lines = lines
        }
    }
    public var hunks: [Hunk]

    public var added: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    public var removed: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }

    /// A whole file as one added hunk (a created file).
    public static func created(_ content: String) -> FileDiff {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var body = lines
        if body.last == "" { body.removeLast() }
        return FileDiff(hunks: [Hunk(
            oldStart: 0, newStart: 1,
            lines: body.enumerated().map { Line(kind: .added, text: $1, id: $0) }
        )])
    }

    /// Claude's `structuredPatch` (jsdiff hunks: `lines` prefixed with
    /// ' ', '+' or '-').
    public static func fromStructuredPatch(_ raw: Any?) -> FileDiff? {
        guard let hunks = raw as? [[String: Any]], !hunks.isEmpty else { return nil }
        var out: [Hunk] = []
        var counter = 0
        for hunk in hunks {
            guard let lines = hunk["lines"] as? [String] else { continue }
            let typed = lines.map { line -> Line in
                counter += 1
                let text = String(line.dropFirst())
                switch line.first {
                case "+": return Line(kind: .added, text: text, id: counter)
                case "-": return Line(kind: .removed, text: text, id: counter)
                default: return Line(kind: .context, text: text, id: counter)
                }
            }
            out.append(Hunk(
                oldStart: hunk["oldStart"] as? Int ?? 1,
                newStart: hunk["newStart"] as? Int ?? 1,
                lines: typed
            ))
        }
        return out.isEmpty ? nil : FileDiff(hunks: out)
    }

    /// A line diff of two strings (an Edit's old/new text before its
    /// result lands, or any harness that gives before/after). LCS over
    /// lines; past `maxLines` on either side it degrades to "all removed,
    /// all added" rather than an O(n·m) table.
    public static func between(_ old: String, _ new: String, maxLines: Int = 600) -> FileDiff {
        func split(_ s: String) -> [String] {
            var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            return lines
        }
        let a = split(old), b = split(new)
        var lines: [Line] = []
        var counter = 0
        func add(_ kind: Line.Kind, _ text: String) {
            counter += 1
            lines.append(Line(kind: kind, text: text, id: counter))
        }
        if a.count > maxLines || b.count > maxLines {
            a.forEach { add(.removed, $0) }
            b.forEach { add(.added, $0) }
            return FileDiff(hunks: [Hunk(oldStart: 1, newStart: 1, lines: lines)])
        }
        // LCS table.
        let n = a.count, m = b.count
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = a[i] == b[j]
                        ? table[i + 1][j + 1] + 1
                        : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] {
                add(.context, a[i]); i += 1; j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                add(.removed, a[i]); i += 1
            } else {
                add(.added, b[j]); j += 1
            }
        }
        while i < n { add(.removed, a[i]); i += 1 }
        while j < m { add(.added, b[j]); j += 1 }
        return FileDiff(hunks: [Hunk(oldStart: 1, newStart: 1, lines: lines)])
    }

    public init(hunks: [Hunk]) {
        self.hunks = hunks
    }
}

// MARK: - Claude adapter

extension ToolCall {
    /// Output kept per call: enough to read, never a 2MB build log in a
    /// SwiftUI Text.
    public static let outputCap = 12_000

    public static func capped(_ text: String) -> (String, Bool) {
        guard text.count > outputCap else { return (text, false) }
        return (String(text.prefix(outputCap)), true)
    }

    private static func base(_ path: String?) -> String {
        (path.map { ($0 as NSString).lastPathComponent } ?? "")
    }

    private static func firstLine(_ s: String, max: Int = 80) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        let flat = line.trimmingCharacters(in: .whitespaces)
        return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
    }

    /// A Claude `tool_use` block → the call, result still pending. The
    /// Edit/Write diff is computed from the INPUT right away so the card
    /// (and the approval prompt) shows the change before the tool runs;
    /// the result's `structuredPatch` replaces it with exact line numbers
    /// and context when it lands.
    public static func fromClaude(id: String, name: String, input: [String: Any]) -> ToolCall {
        func str(_ key: String) -> String? {
            (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        let json = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) }
        let file = str("file_path") ?? str("notebook_path")
        var call = ToolCall(id: id, name: name, kind: .other, title: name, inputJSON: json)
        call.filePath = file
        switch name {
        case "Read":
            call.kind = .read
            call.title = "Read " + base(file)
        case "Edit", "MultiEdit":
            call.kind = .edit
            call.title = "Edit " + base(file)
            if let edits = input["edits"] as? [[String: Any]] {
                // MultiEdit: one hunk per edit.
                var hunks: [FileDiff.Hunk] = []
                for edit in edits {
                    let d = FileDiff.between(
                        edit["old_string"] as? String ?? "", edit["new_string"] as? String ?? ""
                    )
                    hunks += d.hunks
                }
                call.diff = FileDiff(hunks: hunks)
            } else {
                call.diff = FileDiff.between(str("old_string") ?? "", str("new_string") ?? "")
            }
        case "Write":
            call.kind = .write
            call.title = "Write " + base(file)
            call.content = str("content")
            call.diff = FileDiff.created(str("content") ?? "")
        case "NotebookEdit":
            call.kind = .edit
            call.title = "Edit " + base(file)
            call.diff = FileDiff.created(str("new_source") ?? "")
        case "Bash", "PowerShell":
            call.kind = .shell
            call.command = str("command")
            call.title = str("description").map { firstLine($0) } ?? "Run " + firstLine(str("command") ?? "command")
            call.detail = str("command") ?? ""
        case "Grep":
            call.kind = .search
            call.title = "Search for \u{201C}\(firstLine(str("pattern") ?? "", max: 50))\u{201D}"
            call.detail = str("path").map { "in " + $0 } ?? ""
        case "Glob":
            call.kind = .search
            call.title = "Find " + firstLine(str("pattern") ?? "files", max: 60)
            call.detail = str("path").map { "in " + $0 } ?? ""
        case "WebFetch":
            call.kind = .fetch
            call.title = "Fetch " + (str("url").flatMap { URL(string: $0)?.host } ?? "a page")
            call.detail = str("url") ?? ""
        case "WebSearch":
            call.kind = .search
            call.title = "Search the web for \u{201C}\(firstLine(str("query") ?? "", max: 50))\u{201D}"
        case "Task", "Agent":
            call.kind = .agent
            call.title = "Agent: " + firstLine(str("description") ?? "subtask", max: 60)
            call.content = str("prompt")
        case "TodoWrite":
            call.kind = .todo
            call.todos = (input["todos"] as? [[String: Any]] ?? []).compactMap { todo in
                guard let content = todo["content"] as? String else { return nil }
                return TodoItem(
                    content: content,
                    state: TodoItem.State(rawValue: todo["status"] as? String ?? "pending") ?? .pending
                )
            }
            let done = call.todos.filter { $0.state == .completed }.count
            call.title = call.todos.isEmpty ? "Updated the plan"
                : "Plan · \(done) of \(call.todos.count) done"
        case "TaskCreate":
            call.kind = .todo
            call.title = "Task: " + firstLine(str("subject") ?? "", max: 60)
        case "TaskUpdate":
            call.kind = .todo
            call.title = "Task " + (str("status") ?? "updated")
        case "AskUserQuestion":
            call.kind = .question
            call.questions = (input["questions"] as? [[String: Any]] ?? []).compactMap { q in
                guard let text = q["question"] as? String else { return nil }
                return Question(
                    text: text,
                    header: q["header"] as? String ?? "",
                    options: (q["options"] as? [[String: Any]] ?? []).compactMap { o in
                        (o["label"] as? String).map {
                            Question.Option(label: $0, description: o["description"] as? String ?? "")
                        }
                    },
                    multiSelect: q["multiSelect"] as? Bool ?? false
                )
            }
            call.title = call.questions.count == 1 ? "Asked a question" : "Asked \(call.questions.count) questions"
        case "ExitPlanMode":
            call.kind = .plan
            call.title = "Proposed a plan"
            call.content = str("plan")
        case "EnterPlanMode":
            call.kind = .plan
            call.title = "Entered plan mode"
        case "Skill":
            call.kind = .skill
            call.title = "Skill /" + (str("skill") ?? "")
            call.detail = str("args") ?? ""
        // Houston's own MCP tools (`HoustonMCP`), in words.
        case "mcp__houston__update_task_list":
            call.kind = .todo
            call.title = "Update the task list"
        case "mcp__houston__open_file":
            call.kind = .read
            call.title = "Open " + base(str("path")) + " in the editor"
        case "mcp__houston__open_document":
            call.kind = .read
            call.title = "Open " + base(str("path"))
        case "mcp__houston__run_in_terminal":
            call.kind = .shell
            call.title = "Run in the Claude terminal"
            call.command = str("command")
        case "mcp__houston__read_terminal":
            call.kind = .read
            call.title = input["tab"] as? String == "main"
                ? "Read the project's terminal" : "Read the Claude terminal"
        case "mcp__houston__show_terminal":
            call.kind = .other
            call.title = "Show the terminal"
        default:
            if name.hasPrefix("mcp__") {
                // mcp__<server>__<tool> → "server: tool"
                let parts = name.split(separator: "_", omittingEmptySubsequences: true)
                if parts.count >= 3 {
                    call.title = parts[1] + ": " + parts[2...].joined(separator: "_")
                }
            }
            call.detail = ChatArchive.condense(
                ["description", "file_path", "command", "pattern", "query", "prompt", "url", "path"]
                    .compactMap(str).first ?? ""
            )
        }
        return call
    }

    /// A Claude `tool_result` block (+ the structured `toolUseResult`
    /// riding the line) applied to its call.
    public mutating func applyClaudeResult(block: [String: Any], structured: Any?) {
        isError = block["is_error"] as? Bool ?? false
        status = isError ? .failed : .done
        var text = ""
        if let s = block["content"] as? String {
            text = s
        } else if let parts = block["content"] as? [[String: Any]] {
            text = parts.compactMap { part -> String? in
                switch part["type"] as? String {
                case "text": return part["text"] as? String
                case "image": return "[image]"
                default: return nil
                }
            }.joined(separator: "\n")
        }
        let result = structured as? [String: Any]
        var clipped = false
        switch kind {
        case .edit, .write:
            if let patch = FileDiff.fromStructuredPatch(result?["structuredPatch"]) {
                diff = patch
            }
            // The success line is noise next to the diff; keep errors.
            if !isError { text = "" }
        case .read:
            if let file = result?["file"] as? [String: Any],
               let content = file["content"] as? String {
                text = content
            } else {
                // The raw result has "N\tline" prefixes; strip them —
                // from the part the cap can keep, not a whole file.
                let (kept, cut) = Self.head(text)
                clipped = cut
                text = kept.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { line -> String in
                        if let tab = line.firstIndex(of: "\t"),
                           line[..<tab].allSatisfy(\.isNumber) {
                            return String(line[line.index(after: tab)...])
                        }
                        return String(line)
                    }.joined(separator: "\n")
            }
        case .shell:
            if let stdout = result?["stdout"] as? String {
                let stderr = result?["stderr"] as? String ?? ""
                text = stdout + (stderr.isEmpty ? "" : (stdout.isEmpty ? "" : "\n") + stderr)
            }
        default:
            break
        }
        // Only the head can survive the cap: trim and count THAT. A Read
        // of a big file used to be trimmed and counted whole, on main.
        let (head, headCut) = Self.head(text)
        let (kept, cut) = Self.capped(head.trimmingCharacters(in: .whitespacesAndNewlines))
        output = kept.isEmpty ? nil : kept
        outputTruncated = cut || headCut || clipped
    }

    /// The first `outputCap` characters plus slack for trimming — O(cap),
    /// whatever the text's size — and whether anything was cut.
    private static func head(_ text: String) -> (String, Bool) {
        guard let end = text.index(
            text.startIndex, offsetBy: outputCap + 2048, limitedBy: text.endIndex
        ), end < text.endIndex else { return (text, false) }
        return (String(text[..<end]), true)
    }
}

// Persisted with parsed transcripts (`ChatArchive`'s disk cache).
extension ToolCall: Codable {}
extension ToolCall.Kind: Codable {}
extension ToolCall.Status: Codable {}
extension ToolCall.TodoItem: Codable {}
extension ToolCall.TodoItem.State: Codable {}
extension ToolCall.Question: Codable {}
extension ToolCall.Question.Option: Codable {}
extension FileDiff: Codable {}
extension FileDiff.Line: Codable {}
extension FileDiff.Line.Kind: Codable {}
extension FileDiff.Hunk: Codable {}
