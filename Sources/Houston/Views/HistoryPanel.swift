import AppKit
import SwiftUI

/// The History page (main area): "what was I doing?" It opens as one
/// TIMELINE across every project, newest first and sectioned by day:
/// commits, merges, uncommitted edits, chats. The switch regroups the
/// same facts BY PROJECT, each with where it stands. Things with no
/// date of their own (an unfinished merge, a failing pull request,
/// commits not pushed) lead either view under WAITING ON YOU.
struct HistoryPage: View {
    @ObservedObject var store: WorkHistoryStore
    @ObservedObject private var summaries = UncommittedSummaryStore.shared
    let projects: [String]
    let displayName: (String) -> String
    /// The project's chats (title, file, last touched), any order.
    let chats: (String) -> [(title: String, file: String, date: Date)]
    /// Pull requests on the project's branches.
    let pulls: (String) -> [BranchPull]
    let onOpenProject: (String) -> Void
    let onOpenChat: (String, String) -> Void

    @State private var grouped = false

    private struct Entry: Identifiable {
        let history: ProjectHistory
        let chats: [(title: String, file: String, date: Date)]
        let failing: [BranchPull]
        let merged: [BranchPull]
        var id: String { history.path }

        var lastActivity: Date? {
            [history.lastActivity, chats.first?.date].compactMap { $0 }.max()
        }
        var waiting: Bool { history.hasOpenWork || !failing.isEmpty }
    }

    /// One row: a dated event, or a standing fact with no date.
    private struct Item: Identifiable {
        let id: String
        var date: Date? = nil
        let project: String
        /// What it literally is: "Commit", "Merge", "Chat"…
        let kind: String
        let icon: String
        let tint: Color
        let text: String
        var detail: String? = nil
        var chatFile: String? = nil
        var url: String? = nil
    }

    private var entries: [Entry] {
        projects.compactMap { path -> Entry? in
            guard let history = store.projects[path] else { return nil }
            // Only pull requests the user is part of.
            let all = pulls(path).filter(\.mine)
            let entry = Entry(
                history: history,
                chats: chats(path).sorted { $0.date > $1.date },
                failing: all.filter {
                    $0.status == .checksFailing || $0.status == .changesRequested
                },
                merged: all.filter { $0.status == .merged }
            )
            // A project nothing ever happened in has no history to show.
            return entry.lastActivity == nil && !entry.waiting ? nil : entry
        }
        .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }

    private func commitItem(_ commit: ProjectHistory.Commit, in history: ProjectHistory) -> Item {
        Item(
            id: history.path + "|" + commit.hash, date: commit.date, project: history.path,
            kind: commit.isMerge ? "Merge" : "Commit",
            icon: commit.isMerge ? "git-merge" : "git-commit-horizontal",
            tint: commit.isMerge ? Theme.link : Theme.textSecondary,
            text: commit.subject, detail: commit.branch
        )
    }

    private func chatItem(
        _ chat: (title: String, file: String, date: Date), in path: String
    ) -> Item {
        Item(
            id: path + "|chat|" + chat.file, date: chat.date, project: path,
            kind: "Chat", icon: "message-square-text", tint: Theme.textSecondary,
            text: chat.title, chatFile: chat.file
        )
    }

    private func uncommittedItem(_ history: ProjectHistory, dated: Bool) -> Item {
        let count = history.changedFiles.count
        return Item(
            id: history.path + "|dirty" + (dated ? "|t" : ""),
            date: dated ? history.lastEdit : nil, project: history.path,
            kind: "Uncommitted", icon: "file-pen-line", tint: Theme.textWarning,
            // What changed, in words, once it has been written.
            text: summaries.text[history.path] ?? Self.fileSummary(history.changedFiles),
            detail: "\(count) file\(count == 1 ? "" : "s")"
        )
    }

    /// Every dated event of the last 30 days, newest first.
    private func events(_ entries: [Entry]) -> [Item] {
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        var out: [Item] = []
        // A repo pinned twice (a worktree beside its main checkout)
        // reports the same commits from each: list one, under the main
        // checkout. Uncommitted files are not repeated here: they lead
        // the page under Waiting on you.
        var seen = Set<String>()
        let mainFirst = entries.sorted { Self.isMainCheckout($0.id) && !Self.isMainCheckout($1.id) }
        for entry in mainFirst {
            let history = entry.history
            for commit in history.commits
            where seen.insert("\(commit.hash)|\(commit.date.timeIntervalSince1970)").inserted {
                out.append(commitItem(commit, in: history))
            }
            out += entry.chats.prefix(20).map { chatItem($0, in: history.path) }
        }
        return Array(
            out.filter { ($0.date ?? .distantPast) >= cutoff }
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                .prefix(300)
        )
    }

    /// Where a project stands right now: the facts that carry no date.
    private func standing(_ entry: Entry) -> [Item] {
        let history = entry.history
        let path = history.path
        var out: [Item] = []
        if let unfinished = history.unfinished {
            out.append(Item(
                id: path + "|unfinished", project: path,
                kind: "Unfinished " + unfinished, icon: "triangle-alert",
                tint: Theme.textDanger,
                text: "Stopped partway", detail: history.branch
            ))
        }
        for pull in entry.failing {
            out.append(Item(
                id: path + "|pr|\(pull.number)", project: path,
                kind: pull.status.label, icon: "circle-alert", tint: Theme.textDanger,
                text: pull.title, detail: "#\(pull.number)", url: pull.url
            ))
        }
        if !history.changedFiles.isEmpty {
            out.append(uncommittedItem(history, dated: false))
        }
        if let ahead = history.ahead, ahead > 0 {
            out.append(Item(
                id: path + "|ahead", project: path,
                kind: "Not pushed", icon: "arrow-up", tint: Theme.textWarning,
                text: "\(ahead) commit\(ahead == 1 ? "" : "s")", detail: history.branch
            ))
        }
        return out
    }

    private func open(_ item: Item) {
        if let url = item.url {
            Actions.openExternal(url)
        } else if let file = item.chatFile {
            onOpenChat(item.project, file)
        } else {
            onOpenProject(item.project)
        }
    }

    private func row(_ item: Item, when: String?, showProject: Bool) -> some View {
        HistoryRow(
            when: when, kind: item.kind, icon: item.icon, tint: item.tint,
            text: item.text, detail: item.detail,
            project: showProject ? displayName(item.project) : nil,
            help: item.url != nil ? "Open on GitHub"
                : item.chatFile != nil ? "Open this chat" : "Open the project"
        ) { open(item) }
    }

    var body: some View {
        let all = entries
        ZStack {
            if store.loadedAt == nil { LoadingSplash() }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if all.isEmpty {
                    Text(store.loading ? "Reading your projects…" : "No activity yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 24)
                } else if grouped {
                    ForEach(all) { projectBlock($0) }
                } else {
                    timeline(all)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .slimScrollbar()
        // Nothing but the splash until the first read lands: rows
        // arriving one project at a time would shift the page.
        .opacity(store.loadedAt == nil ? 0 : 1)
        }
        .onChange(of: store.loadedAt) { _, _ in
            for history in store.projects.values {
                summaries.want(path: history.path, files: history.changedFiles)
            }
        }
        // Fresh on open, then every 30s while the page is up.
        .task {
            while !Task.isCancelled {
                store.refresh(projects)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("History")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            HStack(spacing: 2) {
                modeSegment("Timeline", active: !grouped) { grouped = false }
                modeSegment("By project", active: grouped) { grouped = true }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.text.opacity(0.05)))
        }
        .padding(.horizontal, 12)
        // Clear of the titlebar strip.
        .padding(.top, 56)
        .padding(.bottom, 4)
    }

    private func modeSegment(
        _ title: String, active: Bool, action: @escaping () -> Void
    ) -> some View {
        Text(title)
            .font(.system(size: 12, weight: active ? .medium : .regular))
            .foregroundStyle(active ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(active ? Theme.menuFill : .clear)
                    .shadow(color: .black.opacity(active ? 0.12 : 0), radius: 1, x: 0, y: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
    }

    /// A section's heading: the title in full ink, a quieter note beside
    /// it (the date, a count), and a rule under both.
    private func sectionHeading(_ title: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            Rectangle().fill(Theme.borderSidebar).frame(height: 1)
        }
        .padding(.top, 30)
        .padding(.bottom, 4)
    }

    // MARK: - Timeline

    @ViewBuilder
    private func timeline(_ all: [Entry]) -> some View {
        // One row per pull request, however many checkouts carry it.
        var listed = Set<String>()
        let waiting = all.flatMap(standing).filter { listed.insert($0.url ?? $0.id).inserted }
        if !waiting.isEmpty {
            sectionHeading("Waiting on you", note: "\(waiting.count)")
            ForEach(waiting) { row($0, when: nil, showProject: true) }
        }
        let days = Dictionary(grouping: events(all)) {
            Calendar.current.startOfDay(for: $0.date ?? .distantPast)
        }
        ForEach(days.keys.sorted(by: >), id: \.self) { day in
            let title = Self.dayTitle(day)
            sectionHeading(title.name, note: title.date)
            ForEach(days[day] ?? []) { item in
                row(item, when: item.date.map(Self.clock), showProject: true)
            }
        }
    }

    // MARK: - By project

    private func projectBlock(_ entry: Entry) -> some View {
        let history = entry.history
        var items = standing(entry)
        if let behind = history.behind, behind > 0 {
            items.append(Item(
                id: history.path + "|behind", project: history.path,
                kind: "To pull", icon: "arrow-down", tint: Theme.textSecondary,
                text: "\(behind) commit\(behind == 1 ? "" : "s")", detail: history.branch
            ))
        }
        for pull in entry.merged.prefix(2) {
            items.append(Item(
                id: history.path + "|merged|\(pull.number)", project: history.path,
                kind: "PR merged", icon: "git-merge", tint: Theme.link,
                text: pull.title, detail: "#\(pull.number)", url: pull.url
            ))
        }
        var dated = history.commits.prefix(6).map { commitItem($0, in: history) }
        dated += entry.chats.prefix(3).map { chatItem($0, in: history.path) }
        dated.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let note = [
            history.branch,
            entry.lastActivity.map { "last touched " + Self.ago($0) },
        ].compactMap { $0 }.joined(separator: "  ·  ")
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeading(displayName(history.path), note: note)
                .contentShape(Rectangle())
                .onTapGesture { onOpenProject(history.path) }
                .help("Open \(displayName(history.path))")
            ForEach(items) { row($0, when: nil, showProject: false) }
            ForEach(dated) { item in
                row(item, when: item.date.map(Self.ago), showProject: false)
            }
        }
    }

    private static func isMainCheckout(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &isDir)
            && isDir.boolValue
    }

    /// "a.swift, b.swift, c.swift +3"
    private static func fileSummary(_ files: [String]) -> String {
        let names = files.prefix(3).map { ($0 as NSString).lastPathComponent }
        let more = files.count - names.count
        return names.joined(separator: ", ") + (more > 0 ? " +\(more)" : "")
    }

    /// "Today · Dec 9", "Yesterday · Dec 8", then "Monday · Dec 7".
    static func dayTitle(_ day: Date) -> (name: String, date: String) {
        let calendar = Calendar.current
        let short = DateFormatter()
        short.dateFormat = "MMM d"
        let date = short.string(from: day)
        if calendar.isDateInToday(day) { return ("Today", date) }
        if calendar.isDateInYesterday(day) { return ("Yesterday", date) }
        let weekday = DateFormatter()
        weekday.dateFormat = "EEEE"
        return (weekday.string(from: day), date)
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// "now", "12m ago", "3h ago", "2d ago", then a date.
    static func ago(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        switch seconds {
        case ..<90: return "now"
        case ..<3600: return "\(Int(seconds / 60))m ago"
        case ..<86_400: return "\(Int(seconds / 3600))h ago"
        case ..<(86_400 * 14): return "\(Int(seconds / 86_400))d ago"
        default:
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            return formatter.string(from: date)
        }
    }
}

/// One branch's history (main area), opened from its sidebar row: its
/// pull requests, then its commits by day. The commits are the ones the
/// default branch doesn't have; a branch with none of its own shows its
/// latest instead.
struct BranchHistoryPage: View {
    let repo: String
    let branch: String
    let projectName: String
    let pulls: [BranchPull]
    let onOpenProject: () -> Void

    @State private var commits: [ProjectHistory.Commit] = []
    @State private var base: String?
    @State private var state = WorkHistoryStore.BranchState()
    @ObservedObject private var summaries = UncommittedSummaryStore.shared
    @State private var loaded = false

    var body: some View {
        ZStack {
            if !loaded { LoadingSplash() }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(branch)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 12)
                // Clear of the titlebar strip.
                .padding(.top, 56)
                .padding(.bottom, 4)

                if loaded {
                    heading("Where it stands", note: nil)
                    ForEach(standing, id: \.kind) { fact in
                        HistoryRow(
                            when: nil, kind: fact.kind, icon: fact.icon, tint: fact.tint,
                            text: fact.text, detail: fact.detail, project: nil,
                            help: "Open the project", action: onOpenProject
                        )
                    }
                }
                if !pulls.isEmpty {
                    heading("Pull requests", note: nil)
                    ForEach(pulls, id: \.number) { pull in
                        HistoryRow(
                            when: nil, kind: pull.status.label, icon: pull.status.icon,
                            // Anything merged reads purple, like a merge commit.
                            tint: pull.status == .merged ? Theme.link : Theme.textSecondary,
                            text: pull.title,
                            detail: "#\(pull.number)", project: nil,
                            help: "Open on GitHub"
                        ) { Actions.openExternal(pull.url) }
                    }
                }
                if commits.isEmpty {
                    Text("No commits on this branch.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 24)
                }
                let days = Dictionary(grouping: commits) {
                    Calendar.current.startOfDay(for: $0.date)
                }
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    let title = HistoryPage.dayTitle(day)
                    heading(title.name, note: title.date)
                    ForEach(days[day] ?? []) { commit in
                        HistoryRow(
                            when: HistoryPage.clock(commit.date),
                            kind: commit.isMerge ? "Merge" : "Commit",
                            icon: commit.isMerge ? "git-merge" : "git-commit-horizontal",
                            tint: commit.isMerge ? Theme.link : Theme.textSecondary,
                            text: commit.subject, detail: commit.hash,
                            project: commit.author, help: "Open the project",
                            action: onOpenProject
                        )
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .slimScrollbar()
        .opacity(loaded ? 1 : 0)
        }
        // Fresh on open, then every 30s while the page is up.
        .task(id: repo + "\u{1f}" + branch) {
            commits = []
            loaded = false
            while !Task.isCancelled {
                let (repo, branch) = (repo, branch)
                let log = await Task.detached(priority: .utility) {
                    (WorkHistoryStore.branchLog(repo: repo, branch: branch),
                     WorkHistoryStore.branchState(repo: repo, branch: branch))
                }.value
                if Task.isCancelled { return }
                commits = log.0.commits
                base = log.0.base
                state = log.1
                if let checkout = log.1.checkout {
                    summaries.want(path: checkout, files: log.1.changedFiles)
                }
                loaded = true
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private struct Fact {
        let kind: String
        let icon: String
        let tint: Color
        let text: String
        var detail: String? = nil
    }

    /// Three answers, always in this order: is the work committed, is
    /// it pushed, is it merged.
    private var standing: [Fact] {
        var out: [Fact] = []
        let files = state.changedFiles
        if !files.isEmpty {
            let names = files.prefix(3).map { ($0 as NSString).lastPathComponent }
            let more = files.count - names.count
            out.append(Fact(
                kind: "Uncommitted", icon: "file-pen-line", tint: Theme.textWarning,
                // What changed, in words, once it has been written.
                text: state.checkout.flatMap { summaries.text[$0] }
                    ?? names.joined(separator: ", ") + (more > 0 ? " +\(more)" : ""),
                detail: "\(files.count) file\(files.count == 1 ? "" : "s")"
            ))
        } else {
            out.append(Fact(
                kind: "Committed", icon: "git-commit-horizontal", tint: Theme.textPositive,
                text: state.checkedOut
                    ? "Nothing uncommitted" : "Not checked out, so nothing uncommitted"
            ))
        }

        if !state.hasUpstream {
            out.append(Fact(
                kind: "Not pushed", icon: "arrow-up", tint: Theme.textWarning,
                text: "Only on this Mac"
            ))
        } else if state.ahead > 0 {
            out.append(Fact(
                kind: "Not pushed", icon: "arrow-up", tint: Theme.textWarning,
                text: "\(state.ahead) commit\(state.ahead == 1 ? "" : "s") to push"
            ))
        } else {
            out.append(Fact(
                kind: "Pushed", icon: "arrow-up", tint: Theme.textPositive,
                text: "GitHub has every commit"
            ))
        }
        if state.behind > 0 {
            out.append(Fact(
                kind: "To pull", icon: "arrow-down", tint: Theme.textSecondary,
                text: "\(state.behind) commit\(state.behind == 1 ? "" : "s") on GitHub not here"
            ))
        }

        if let base = state.base {
            // A squash merge leaves the commits out of the default
            // branch; the pull request is what says it landed.
            let mergedPull = pulls.first { $0.status == .merged }
            if state.mergedIntoBase || mergedPull != nil {
                out.append(Fact(
                    kind: "Merged", icon: "git-merge", tint: Theme.link,
                    text: "In " + base, detail: mergedPull.map { "#\($0.number)" }
                ))
            } else {
                out.append(Fact(
                    kind: "Not merged", icon: "git-merge", tint: Theme.textWarning,
                    text: "\(state.unmerged) commit\(state.unmerged == 1 ? "" : "s") not in " + base
                ))
            }
        }
        return out
    }

    private var subtitle: String {
        guard loaded, !commits.isEmpty else { return projectName }
        let count = "\(commits.count) commit\(commits.count == 1 ? "" : "s")"
        return projectName + "  ·  "
            + (base.map { count + " not on " + $0 } ?? "latest " + count)
    }

    private func heading(_ title: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            Rectangle().fill(Theme.borderSidebar).frame(height: 1)
        }
        .padding(.top, 30)
        .padding(.bottom, 4)
    }
}

/// One History row, laid out in fixed columns across the page so every
/// row reads the same way: when, WHAT IT IS in a word (Commit, Merge,
/// Chat, Uncommitted…), the thing itself, its branch or count, and the
/// project at the far right.
private struct HistoryRow: View {
    let when: String?
    let kind: String
    let icon: String
    let tint: Color
    let text: String
    let detail: String?
    let project: String?
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 14) {
            Text(when ?? "")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 72, alignment: .leading)
            HStack(spacing: 7) {
                LucideIcon(icon, size: 14)
                Text(kind)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(width: 150, alignment: .leading)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .layoutPriority(1)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.text.opacity(0.05)))
            }
            Spacer(minLength: 8)
            if let project {
                Text(project)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .frame(width: 150, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(hovered ? Theme.rowHovered : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
        .help(help)
    }
}
