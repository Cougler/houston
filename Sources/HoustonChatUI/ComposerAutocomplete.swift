import HoustonChatEngine
import AppKit
import Combine
import SwiftUI

/// Composer completions (2026-10-21): `/` at the start of the draft lists
/// the slash commands the harness runs (skills + custom commands for
/// Claude), `@` anywhere lists the project's files — both expanded by
/// the CLI itself (`@path` attaches the file's content in print mode,
/// verified live 2026-10-21; a `/name` runs the skill). The list is a
/// row above the input; ↑/↓ move, Tab or Return accept, Esc closes. The
/// item sources are per harness so another CLI's command surface plugs
/// in beside Claude's.
public struct ComposerCompletion: Identifiable, Equatable {
    public enum Kind { case command, file }
    public let kind: Kind
    /// What accepting inserts, without the trigger character.
    public let insert: String
    public let title: String
    public let detail: String
    public var id: String { (kind == .command ? "/" : "@") + insert }

    public init(kind: Kind, insert: String, title: String, detail: String) {
        self.kind = kind
        self.insert = insert
        self.title = title
        self.detail = detail
    }
}

/// The token under completion: its trigger, the query typed so far, and
/// the range of the draft to replace on accept.
public struct CompletionContext: Equatable {
    public let kind: ComposerCompletion.Kind
    public let query: String
    public let range: Range<String.Index>

    /// The trailing token of the draft, when it's a completion trigger.
    /// Slash only as the FIRST token (a path mid-sentence isn't a
    /// command); `@` anywhere, as long as it starts a token.
    public static func detect(in draft: String) -> CompletionContext? {
        guard !draft.isEmpty, !draft.hasSuffix(" "), !draft.hasSuffix("\n") else { return nil }
        let tokenStart = draft.lastIndex(where: { $0 == " " || $0 == "\n" })
            .map { draft.index(after: $0) } ?? draft.startIndex
        let token = draft[tokenStart...]
        guard let trigger = token.first else { return nil }
        let query = String(token.dropFirst())
        if trigger == "/", tokenStart == draft.startIndex {
            return CompletionContext(kind: .command, query: query, range: tokenStart..<draft.endIndex)
        }
        if trigger == "@" {
            return CompletionContext(kind: .file, query: query, range: tokenStart..<draft.endIndex)
        }
        return nil
    }

    public init(kind: ComposerCompletion.Kind, query: String, range: Range<String.Index>) {
        self.kind = kind
        self.query = query
        self.range = range
    }
}

public enum ComposerCompletions {
    /// A project's file list or command list landed (off-main): composers
    /// with an open list for that project re-run their query. A plain
    /// subject, not a published store, so nothing re-renders for it.
    @MainActor public static let updated = PassthroughSubject<String, Never>()

    /// The last @ query's matches, so a query that only EXTENDS it (the
    /// next keystroke) filters those instead of the whole index. Every
    /// match condition in `fuzzyScore` implies an in-order subsequence
    /// match, so an extended query's matches are a subset: same ranking.
    @MainActor private static var lastFileQuery: (
        project: String, generation: Int, query: String, matches: [Int]
    )?

    /// Items for a context, ranked. Files come from the project index
    /// (async-refreshed; an empty index yields nothing until it loads).
    @MainActor
    public static func items(
        for context: CompletionContext, harness: ChatHarness, project: String?
    ) -> [ComposerCompletion] {
        switch context.kind {
        case .command:
            let commands = CommandCatalog.commands(for: harness, project: project)
            return rank(commands, query: context.query) { $0.insert }
        case .file:
            guard let project else { return [] }
            let index = ProjectFileIndex.shared
            let entries = index.files(for: project)
            let generation = index.generation(for: project)
            let q = context.query.lowercased()
            let candidates: [Int]
            if let last = lastFileQuery, last.project == project,
               last.generation == generation, q.hasPrefix(last.query) {
                candidates = last.matches
            } else {
                candidates = Array(entries.indices)
            }
            var matches: [Int] = []
            var top = TopK(limit: 8)
            for i in candidates {
                let entry = entries[i]
                guard let score = score(entry, q) else { continue }
                matches.append(i)
                top.insert(i, score: score)
            }
            lastFileQuery = (project, generation, q, matches)
            return top.indices.map { i in
                let entry = entries[i]
                return ComposerCompletion(
                    kind: .file, insert: entry.path,
                    title: entry.base, detail: entry.dir
                )
            }
        }
    }

    /// A stable top-k: ties keep their input order, exactly like the
    /// stable full sort it replaces, without sorting every match.
    private struct TopK {
        public let limit: Int
        public private(set) var indices: [Int] = []
        private var scores: [Int] = []
        public init(limit: Int) { self.limit = limit }

        public mutating func insert(_ index: Int, score: Int) {
            if scores.count == limit, let worst = scores.last, score <= worst { return }
            var at = scores.count
            while at > 0, scores[at - 1] < score { at -= 1 }
            scores.insert(score, at: at)
            indices.insert(index, at: at)
            if scores.count > limit {
                scores.removeLast()
                indices.removeLast()
            }
        }
    }

    private static func rank(
        _ items: [ComposerCompletion], query: String, key: (ComposerCompletion) -> String
    ) -> [ComposerCompletion] {
        guard !query.isEmpty else { return Array(items.prefix(8)) }
        return items.compactMap { item -> (ComposerCompletion, Int)? in
            fuzzyScore(key(item), query: query).map { (item, $0) }
        }.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }

    /// Subsequence match with a bias toward the basename and toward
    /// contiguous runs; nil when the query's letters don't all appear
    /// in order.
    public static func fuzzyScore(_ candidate: String, query: String) -> Int? {
        score(ProjectFileIndex.Entry(candidate), query.lowercased())
    }

    /// `fuzzyScore` over a precomputed entry and an already-lowercased
    /// query: the per-keystroke path allocates nothing per candidate.
    public static func score(_ entry: ProjectFileIndex.Entry, _ q: String) -> Int? {
        guard !q.isEmpty else { return 0 }
        let lower = entry.lower
        if entry.lowerBase.hasPrefix(q) { return 1000 - entry.count }
        if entry.lowerBase.contains(q) { return 800 - entry.count }
        if lower.contains(q) { return 600 - entry.count }
        var score = 0
        var last: String.Index? = nil
        var cursor = lower.startIndex
        for ch in q {
            guard let hit = lower[cursor...].firstIndex(of: ch) else { return nil }
            if let last, lower.index(after: last) == hit { score += 15 } else { score += 1 }
            last = hit
            cursor = lower.index(after: hit)
        }
        return score - entry.count / 4
    }
}

/// Slash commands per harness. Claude: skills (`SkillsCatalog`) plus the
/// `.claude/commands/*.md` custom commands, user then project. Other
/// harnesses: none yet — add a case when its command surface is wired.
/// Read off the main thread: a stale or missing entry answers with what
/// it has and reloads in the background (`ComposerCompletions.updated`
/// re-runs the open list when it lands).
public enum CommandCatalog {
    @MainActor private static var cache: [String: (at: Date, items: [ComposerCompletion])] = [:]
    @MainActor private static var loading: Set<String> = []

    @MainActor
    public static func commands(for harness: ChatHarness, project: String?) -> [ComposerCompletion] {
        guard harness == .claude else { return [] }
        let key = project ?? ""
        let hit = cache[key]
        if hit.map({ Date().timeIntervalSince($0.at) >= 20 }) ?? true {
            prefetch(project: project)
        }
        return hit?.items ?? []
    }

    /// Warm the list (the composer calls this on mount) so the first `/`
    /// already has it.
    @MainActor
    public static func prefetch(project: String?) {
        let key = project ?? ""
        if let hit = cache[key], Date().timeIntervalSince(hit.at) < 20 { return }
        guard !loading.contains(key) else { return }
        loading.insert(key)
        Task.detached(priority: .utility) {
            let items = load(project: project)
            await MainActor.run {
                loading.remove(key)
                cache[key] = (Date(), items)
                ComposerCompletions.updated.send(key)
            }
        }
    }

    nonisolated private static func load(project: String?) -> [ComposerCompletion] {
        var byName: [String: ComposerCompletion] = [:]
        for skill in SkillsCatalog.load(projectPath: project) {
            byName[skill.name] = ComposerCompletion(
                kind: .command, insert: skill.name, title: "/" + skill.name,
                detail: skill.description
            )
        }
        var roots = [NSHomeDirectory() + "/.claude/commands"]
        if let project { roots.append(project + "/.claude/commands") }
        let fm = FileManager.default
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for name in names where name.hasSuffix(".md") {
                let command = String(name.dropLast(3))
                let description = (try? String(contentsOfFile: root + "/" + name, encoding: .utf8))
                    .map(firstDescription) ?? ""
                byName[command] = ComposerCompletion(
                    kind: .command, insert: command, title: "/" + command, detail: description
                )
            }
        }
        return byName.values.sorted {
            $0.insert.localizedCaseInsensitiveCompare($1.insert) == .orderedAscending
        }
    }

    /// A command file's `description:` frontmatter, else its first prose
    /// line, clipped.
    nonisolated private static func firstDescription(_ raw: String) -> String {
        let lines = raw.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            for line in lines.dropFirst() {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t == "---" { break }
                if t.hasPrefix("description:") {
                    return ChatArchive.condense(String(t.dropFirst("description:".count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \"'")))
                }
            }
        }
        let body = lines.drop { $0.trimmingCharacters(in: .whitespaces) == "---" }
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
        return body.map(ChatArchive.condense) ?? ""
    }
}

/// The project's file list for `@` completion: `git ls-files` (tracked +
/// untracked, gitignore respected) off the main thread, refreshed every
/// 30s while asked for; a non-git folder falls back to a bounded walk
/// that skips the usual build and dependency dirs. Asked for ONLY by an
/// open `@` query, never from a view body (a body-level read spawned git
/// every 30s of plain typing). Not observable: a landed list is
/// announced on `ComposerCompletions.updated`.
@MainActor
public final class ProjectFileIndex {
    public static let shared = ProjectFileIndex()

    /// One indexed path with what scoring needs, computed once per index
    /// instead of per candidate per keystroke.
    public struct Entry: Sendable {
        public let path: String
        public let lower: String
        public let lowerBase: String
        public let base: String
        public let dir: String
        public let count: Int

        public nonisolated init(_ path: String) {
            self.path = path
            lower = path.lowercased()
            lowerBase = (lower as NSString).lastPathComponent
            base = (path as NSString).lastPathComponent
            dir = (path as NSString).deletingLastPathComponent
            count = path.count
        }
    }

    private var lists: [String: [Entry]] = [:]
    /// Bumped when a project's list actually changes (invalidates the
    /// incremental query cache).
    private var generations: [String: Int] = [:]
    private var refreshedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []

    public func files(for project: String) -> [Entry] {
        let stale = refreshedAt[project].map { Date().timeIntervalSince($0) > 30 } ?? true
        if stale, !inFlight.contains(project) {
            inFlight.insert(project)
            Task.detached(priority: .utility) {
                let paths = Self.list(project)
                let entries = paths.map(Entry.init)
                await MainActor.run { Self.shared.store(paths, entries, for: project) }
            }
        }
        return lists[project] ?? []
    }

    public func generation(for project: String) -> Int { generations[project] ?? 0 }

    private func store(_ paths: [String], _ entries: [Entry], for project: String) {
        refreshedAt[project] = Date()
        inFlight.remove(project)
        let old = lists[project]
        guard old == nil || old!.count != entries.count
                || !zip(old!, paths).allSatisfy({ $0.path == $1 }) else { return }
        lists[project] = entries
        generations[project, default: 0] += 1
        ComposerCompletions.updated.send(project)
    }

    nonisolated private static func list(_ project: String) -> [String] {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", project, "ls-files", "--cached", "--others", "--exclude-standard", "-z"]
        let pipe = Pipe()
        git.standardOutput = pipe
        git.standardError = FileHandle.nullDevice
        if (try? git.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            git.waitUntilExit()
            if git.terminationStatus == 0 {
                let paths = data.split(separator: 0).compactMap { String(data: $0, encoding: .utf8) }
                if !paths.isEmpty { return Array(paths.prefix(20_000)) }
            }
        }
        // Not a repo: a shallow walk.
        let skip: Set<String> = ["node_modules", ".build", ".git", "dist", "build", "DerivedData", ".next", "target", "Pods"]
        var out: [String] = []
        let fm = FileManager.default
        guard let walker = fm.enumerator(atPath: project) else { return [] }
        while let entry = walker.nextObject() as? String {
            let components = entry.split(separator: "/")
            if components.contains(where: { skip.contains(String($0)) }) || entry.hasPrefix(".") {
                walker.skipDescendants()
                continue
            }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: project + "/" + entry, isDirectory: &isDir), !isDir.boolValue {
                out.append(entry)
            }
            if out.count >= 5000 { break }
        }
        return out
    }
}

/// The completion list rendered above the composer's input: a floating
/// list (`popover` fill, 1pt border, radius lg, `md` shadow, padding 4)
/// of rows at padding 6 / 8 on the concentric 6pt radius, the selected
/// one on `accent`.
public struct CompletionListView: View {
    public let items: [ComposerCompletion]
    public let selected: Int
    public let onPick: (ComposerCompletion) -> Void

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { onPick(item) } label: {
                    HStack(spacing: 8) {
                        LucideIcon(item.kind == .command ? "zap" : "file", size: 16)
                            .foregroundStyle(Theme.mutedForeground)
                        Text(item.title)
                            .font(item.kind == .command ? Theme.Fonts.mono : Theme.Fonts.body)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(1)
                        if !item.detail.isEmpty {
                            Text(item.detail)
                                .font(Theme.Fonts.secondary)
                                .foregroundStyle(Theme.mutedForeground)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 0)
                        if index == selected {
                            LucideIcon("corner-down-left", size: 12)
                                .foregroundStyle(Theme.mutedForeground)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(minHeight: Theme.Control.sm)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.item, style: .continuous)
                            .fill(index == selected ? Theme.accent : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .floatingSurface()
        .frame(maxWidth: 520, alignment: .leading)
    }

    public init(items: [ComposerCompletion], selected: Int, onPick: @escaping (ComposerCompletion) -> Void) {
        self.items = items
        self.selected = selected
        self.onPick = onPick
    }
}

/// Lists in the composer's plain text field: `- ` / `* ` at a line's
/// start becomes a `•` bullet, Shift+Return continues the list (numbers
/// count up), Shift+Return on an empty item ends it, Tab / Shift+Tab
/// nest. Bullets go out as markdown `- `, so the transcript renders a
/// real list.
@MainActor
public enum ComposerLists {
    private static let marker = try! NSRegularExpression(pattern: #"^([ \t]*)(•|[-*]|(\d+)([.)]))[ ]"#)

    private struct Item {
        public let lineStart: Int
        public let indent: String
        public let token: String
        public let number: Int?
        public let delimiter: String
        public let markerLength: Int
        public let isEmpty: Bool
    }

    private static func editor() -> NSTextView? {
        NSApp.keyWindow?.firstResponder as? NSTextView
    }

    private static func item(in editor: NSTextView) -> Item? {
        let text = editor.string as NSString
        let caret = editor.selectedRange().location
        guard caret <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        var lineText = text.substring(with: line)
        if lineText.hasSuffix("\n") { lineText.removeLast() }
        let ns = lineText as NSString
        guard let match = marker.firstMatch(in: lineText, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        let number = match.range(at: 3).location == NSNotFound ? nil : Int(ns.substring(with: match.range(at: 3)))
        let delimiter = match.range(at: 4).location == NSNotFound ? "" : ns.substring(with: match.range(at: 4))
        return Item(
            lineStart: line.location,
            indent: ns.substring(with: match.range(at: 1)),
            token: ns.substring(with: match.range(at: 2)),
            number: number,
            delimiter: delimiter,
            markerLength: match.range.length,
            isEmpty: match.range.length == ns.length
        )
    }

    /// Shift+Return. True when the list took the keystroke.
    public static func continueList() -> Bool {
        guard let editor = editor(), let item = item(in: editor) else { return false }
        if item.isEmpty {
            // Empty item: the list ends, the marker goes.
            editor.insertText("", replacementRange: NSRange(location: item.lineStart, length: item.markerLength))
            return true
        }
        let next: String
        if let number = item.number {
            next = item.indent + "\(number + 1)\(item.delimiter) "
        } else {
            next = item.indent + "• "
        }
        editor.insertNewlineIgnoringFieldEditor(nil)
        editor.insertText(next, replacementRange: editor.selectedRange())
        return true
    }

    /// Tab / Shift+Tab on a list line. True when it nested the item.
    public static func indent(outdent: Bool) -> Bool {
        guard let editor = editor(), let item = item(in: editor) else { return false }
        if outdent {
            guard !item.indent.isEmpty else { return true }
            let drop = item.indent.hasSuffix("\t") ? 1 : min(2, item.indent.count)
            editor.insertText("", replacementRange: NSRange(
                location: item.lineStart + (item.indent as NSString).length - drop, length: drop))
        } else {
            editor.insertText("  ", replacementRange: NSRange(location: item.lineStart, length: 0))
        }
        return true
    }

    /// After an edit: `- ` or `* ` just typed at a line's start turns
    /// into a bullet.
    public static func promoteBullet() {
        guard let editor = editor() else { return }
        let range = editor.selectedRange()
        guard range.length == 0, range.location >= 2 else { return }
        let text = editor.string as NSString
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: range.location - line.location))
        guard before.range(of: #"^[ \t]*[-*] $"#, options: .regularExpression) != nil else { return }
        editor.insertText("•", replacementRange: NSRange(location: range.location - 2, length: 1))
    }

    /// What the model receives: bullets back to markdown dashes.
    public nonisolated static func outgoing(_ text: String) -> String {
        guard text.contains("•") else { return text }
        return text.replacingOccurrences(
            of: #"(?m)^([ \t]*)• "#, with: "$1- ", options: .regularExpression
        )
    }
}
