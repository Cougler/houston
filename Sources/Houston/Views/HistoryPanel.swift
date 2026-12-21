import HoustonChatUI
import HoustonChatEngine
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
            tint: commit.isMerge ? Theme.brand : Theme.mutedForeground,
            text: commit.subject, detail: commit.branch
        )
    }

    private func chatItem(
        _ chat: (title: String, file: String, date: Date), in path: String
    ) -> Item {
        Item(
            id: path + "|chat|" + chat.file, date: chat.date, project: path,
            kind: "Chat", icon: "message-square-text", tint: Theme.mutedForeground,
            text: chat.title, chatFile: chat.file
        )
    }

    private func uncommittedItem(_ history: ProjectHistory, dated: Bool) -> Item {
        let count = history.changedFiles.count
        return Item(
            id: history.path + "|dirty" + (dated ? "|t" : ""),
            date: history.lastEdit, project: history.path,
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
                id: path + "|unfinished", date: history.unfinishedAt, project: path,
                kind: "Unfinished " + unfinished, icon: "triangle-alert",
                tint: Theme.textDanger,
                text: "Stopped partway", detail: history.branch
            ))
        }
        for pull in entry.failing {
            out.append(Item(
                id: path + "|pr|\(pull.number)", date: pull.updatedAt, project: path,
                kind: pull.status.label, icon: "circle-alert", tint: Theme.textDanger,
                text: pull.title, detail: "#\(pull.number)", url: pull.url
            ))
        }
        if !history.changedFiles.isEmpty {
            out.append(uncommittedItem(history, dated: false))
        }
        if let ahead = history.ahead, ahead > 0 {
            out.append(Item(
                id: path + "|ahead", date: history.aheadSince, project: path,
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
                : item.chatFile != nil ? "Open this chat" : "Open the project",
            askProject: item.project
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
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.mutedForeground)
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
                .font(Theme.Fonts.pageTitle)
                .foregroundStyle(Theme.foreground)
            Spacer(minLength: 12)
            // A track: 36pt, 3pt padding, radius lg, `muted`.
            HStack(spacing: 2) {
                modeSegment("Timeline", active: !grouped) { grouped = false }
                modeSegment("By project", active: grouped) { grouped = true }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(Theme.muted)
            )
        }
        .padding(.horizontal, 12)
        // Clear of the titlebar strip.
        .padding(.top, 56)
        .padding(.bottom, 4)
    }

    private func modeSegment(
        _ title: String, active: Bool, action: @escaping () -> Void
    ) -> some View {
        // The selected segment is the raised surface, not a fill.
        Text(title)
            .font(Theme.Fonts.bodyMedium)
            .foregroundStyle(active ? Theme.foreground : Theme.subtleForeground)
            .padding(.horizontal, 12)
            .frame(height: Theme.Control.md - 6)
            .background {
                if active {
                    SurfaceShape(
                        fill: Theme.raisedBg, stroke: Theme.raisedBorder,
                        radius: Theme.Radius.md, elevation: .xs
                    )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
    }

    /// A section's heading: the title in full ink, a quieter note beside
    /// it (the date, a count), and a rule under both.
    private func sectionHeading(_ title: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(Theme.Fonts.title)
                    .foregroundStyle(Theme.foreground)
                if let note {
                    Text(note)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            .padding(.horizontal, 12)
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .padding(.top, 32)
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
            ForEach(waiting) { row($0, when: $0.date.map(Self.ago), showProject: true) }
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
                id: history.path + "|behind", date: history.behindLatest, project: history.path,
                kind: "To pull", icon: "arrow-down", tint: Theme.mutedForeground,
                text: "\(behind) commit\(behind == 1 ? "" : "s")", detail: history.branch
            ))
        }
        for pull in entry.merged.prefix(2) {
            items.append(Item(
                id: history.path + "|merged|\(pull.number)", date: pull.mergedAt ?? pull.updatedAt,
                project: history.path,
                kind: "PR merged", icon: "git-merge", tint: Theme.brand,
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
            ForEach(items) { row($0, when: $0.date.map(Self.ago), showProject: false) }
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
    /// Run a command in the project's terminal (the release script).
    var onRunInTerminal: (String) -> Void = { _ in }

    @State private var commits: [ProjectHistory.Commit] = []
    @State private var base: String?
    @State private var state = WorkHistoryStore.BranchState()
    @ObservedObject private var summaries = FileChangeSummaryStore.shared
    @State private var loaded = false
    /// Bumped after an action so the page re-reads at once.
    @State private var reload = 0
    @State private var busy: String?
    @State private var notice: (text: String, isError: Bool)?
    @State private var committingAll = false
    @State private var committingFile: String?
    @State private var fileMessage = ""
    /// Drives the per-file commit field's focus ring only.
    @FocusState private var fileFieldFocused: Bool

    var body: some View {
        ZStack {
            if !loaded { LoadingSplash() }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if loaded {
                    if let notice {
                        // The alert shape, hand-written (not `InlineNotice`)
                        // so the text stays selectable: git's own words.
                        let tone = notice.isError ? Theme.destructive : Theme.success
                        HStack(alignment: .top, spacing: 12) {
                            LucideIcon(notice.isError ? "circle-x" : "circle-check", size: 16)
                                .foregroundStyle(tone)
                                .padding(.top, 2)
                            Text(notice.text)
                                .font(Theme.Fonts.body)
                                .foregroundStyle(Theme.foreground)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardSurface(radius: Theme.Radius.lg, flat: true)
                        .accentBar(tone, radius: Theme.Radius.lg)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                    }
                    if committingAll, let work = state.checkout {
                        CommitFlowView(
                            path: work,
                            onCommitted: { pushed in
                                committingAll = false
                                show(pushed ? "Committed and pushed." : "Committed.", error: false)
                                reload += 1
                            },
                            onCancel: { committingAll = false }
                        )
                        .frame(maxWidth: 560)
                        .padding(16)
                        .mutedSurface(radius: Theme.Radius.lg)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                    }
                    if !state.changes.isEmpty, let work = state.checkout {
                        heading(
                            "Uncommitted changes",
                            note: "\(state.changes.count) file\(state.changes.count == 1 ? "" : "s"), commit them one at a time or all together"
                        )
                        ForEach(state.changes) { change in
                            fileRow(change, in: work)
                        }
                    }
                    // Open questions with no date: what's waiting now.
                    if !standing.isEmpty {
                        heading("Now", note: nil)
                        ForEach(standing, id: \.kind) { fact in
                            HistoryRow(
                                when: fact.date.map(HistoryPage.ago),
                                kind: fact.kind, icon: fact.icon, tint: fact.tint,
                                text: fact.text, detail: fact.detail, project: nil,
                                help: "Open the project",
                                askProject: repo, askContext: "branch " + branch,
                                action: onOpenProject
                            )
                        }
                    }
                }
                if !pulls.isEmpty {
                    heading("Pull requests", note: nil)
                    ForEach(pulls, id: \.number) { pull in
                        HistoryRow(
                            when: (pull.mergedAt ?? pull.updatedAt).map(HistoryPage.ago),
                            kind: pull.status.label, icon: pull.status.icon,
                            // Anything merged reads purple, like a merge commit.
                            tint: pull.status == .merged ? Theme.brand : Theme.mutedForeground,
                            text: pull.title,
                            detail: "#\(pull.number)", project: nil,
                            help: "Open on GitHub",
                            askProject: repo, askContext: "branch " + branch
                        ) { Actions.openExternal(pull.url) }
                    }
                }
                if loaded, timeline.isEmpty {
                    Text("No commits on this branch.")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.mutedForeground)
                        .padding(.horizontal, 12)
                        .padding(.top, 24)
                }
                // Commits, merges, pushes, stashes and the branch's
                // creation, newest first, by day.
                let days = Dictionary(grouping: timeline) {
                    Calendar.current.startOfDay(for: $0.date)
                }
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    let title = HistoryPage.dayTitle(day)
                    heading(title.name, note: title.date)
                    // Newest first; events in the same minute fall in the
                    // order they happen (made, committed, pushed, merged).
                    ForEach((days[day] ?? []).sorted {
                        Int($0.date.timeIntervalSince1970 / 60) != Int($1.date.timeIntervalSince1970 / 60)
                            ? $0.date > $1.date : $0.rank > $1.rank
                    }) { event in
                        HistoryRow(
                            when: HistoryPage.clock(event.date),
                            kind: event.kind, icon: event.icon, tint: event.tint,
                            text: event.text, detail: event.detail,
                            project: event.who, help: event.help,
                            askProject: repo,
                            askContext: "branch " + branch + " · " + title.date,
                            action: event.action ?? onOpenProject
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
        // Fresh on open and after every action, then every 30s.
        .task(id: repo + "\u{1f}" + branch + "\u{1f}\(reload)") {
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
                    summaries.want(path: checkout, changes: log.1.changes)
                }
                loaded = true
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: branch) {
            loaded = false
            commits = []
            notice = nil
            committingAll = false
            committingFile = nil
        }
    }

    // MARK: Header + actions

    /// The main folder has this branch out.
    private var isCurrent: Bool {
        guard let checkout = state.checkout else { return false }
        return Self.same(checkout, repo)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).resolvingSymlinksInPath().standardizedFileURL.path
            == URL(fileURLWithPath: b).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private var header: some View {
        // Title and description on the left, the branch's controls on the
        // right, centred on the pair.
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Text(branch)
                        .font(Theme.Fonts.pageTitle)
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if loaded { checkoutBadge.fixedSize() }
                }
                Text(subtitle)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            if loaded { actionBar.layoutPriority(1) }
        }
        .padding(.horizontal, 12)
        // Clear of the titlebar strip.
        .padding(.top, 56)
    }

    /// Whether this is the branch you're working on.
    private var checkoutBadge: some View {
        let (label, color): (String, Color) = if isCurrent {
            ("Current branch", Theme.success)
        } else if let checkout = state.checkout {
            ("Open in " + (checkout as NSString).lastPathComponent, Theme.success)
        } else {
            ("Not checked out", Theme.dotIdle)
        }
        // The chip recipe: 24pt pill, 12pt medium, raised with an edge.
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(Theme.Fonts.secondaryMedium)
                .foregroundStyle(Theme.foreground)
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.Control.xs)
        .background(Capsule().fill(Theme.raisedBg))
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
    }

    /// Everything you can do with the branch from here, the likely next
    /// step first.
    @ViewBuilder
    private var actionBar: some View {
        HStack(spacing: 8) {
            if let work = state.checkout {
                if !state.changes.isEmpty {
                    HoustonButton(
                        title: "Commit all", variant: .primary, enabled: busy == nil
                    ) { committingAll = true; committingFile = nil }
                    .help("Save every change on this branch as one commit.")
                    button("Stash", key: "stash", help: "Put the changes aside without committing; restore them later.") {
                        GitActions.stash(in: work)
                    } success: { "Changes stashed." }
                }
                if state.stashes > 0 {
                    button("Restore stash", key: "unstash", help: "Bring back the most recently stashed changes.") {
                        GitActions.restoreStash(in: work)
                    } success: { "Stash restored." }
                }
                if state.ahead > 0 || (!state.hasUpstream && !commits.isEmpty) {
                    HoustonButton(title: busy == "push" ? "…" : (state.hasUpstream ? "Push" : "Publish"),
                                  enabled: busy == nil) { pushThenOffer(in: work) }
                        .help("Send this branch's commits to GitHub.")
                }
                if state.behind > 0 {
                    button("Pull", key: "pull", help: "Bring in what was pushed to GitHub.") {
                        GitActions.pull(in: work)
                    } success: { "Pulled." }
                }
                if let base = state.base, !state.mergedIntoBase, state.unmerged > 0,
                   state.changes.isEmpty {
                    HoustonButton(
                        title: busy == "merge" ? "…" : "Merge into " + base,
                        enabled: busy == nil
                    ) { merge(in: work) }
                    .help("Add this branch's commits to \(base). Nothing is pushed.")
                }
                if state.base == nil, isCurrent {
                    // Always on the default branch, so it can be found.
                    // An app RELEASES a version; a website LAUNCHES.
                    let ship = ShipKind.detect(repo)
                    // A website deploys the files on disk, so committed is
                    // enough; a release ships what's on GitHub.
                    let ready = ship.isWebsite
                        ? state.changes.isEmpty
                        : state.changes.isEmpty && state.hasUpstream
                            && state.ahead == 0 && state.behind == 0
                    shipButton(ship, ready: ready)
                }
            } else {
                if let base = state.base, !merged, state.mainCheckoutBranch == base {
                    HoustonButton(
                        title: busy == "merge" ? "…" : "Merge into " + base,
                        variant: .primary, enabled: busy == nil
                    ) { mergeIntoMain() }
                    .help("Add this branch's commits to \(base) in the project folder. Nothing is pushed.")
                }
                HoustonButton(
                    title: busy == "switch" ? "…" : "Switch to this branch",
                    variant: merged || state.base == nil
                        || state.mainCheckoutBranch != state.base ? .primary : .secondary,
                    enabled: busy == nil
                ) {
                    let (repo, branch) = (repo, branch)
                    run("switch", success: "Switched to \(branch).") {
                        GitActions.switchTo(branch, in: repo)
                    }
                }
                .help("Check this branch out in the project folder.")
            }
            moreMenu
        }
    }

    private func button(
        _ title: String, key: String, help: String,
        _ work: @escaping @Sendable () -> GitActions.Outcome,
        success: @escaping () -> String
    ) -> some View {
        HoustonButton(title: busy == key ? "…" : title, enabled: busy == nil) {
            run(key, success: success(), work)
        }
        .help(help)
    }

    private var moreMenu: some View {
        DropdownMenu {
            if let work = state.checkout, !commits.isEmpty {
                MenuEntry.item("Undo Last Commit") {
                    run("undo", success: "Last commit undone. Its changes are back as uncommitted work.") {
                        GitActions.undoLastCommit(in: work)
                    }
                }
            }
            MenuEntry.item("Copy Branch Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(branch, forType: .string)
            }
            MenuEntry.item("Open Project") { onOpenProject() }
            if let work = state.checkout {
                MenuEntry.item("Show in Finder") { Actions.revealInFinder(path: work) }
            }
            if state.base != nil, state.checkout == nil {
                MenuEntry.separator
                MenuEntry.item("Delete Branch…", destructive: true) { deleteBranch() }
            }
        } label: {
            // A square sm icon button on the secondary fill, like the
            // text buttons beside it.
            LucideIcon("ellipsis", size: 16)
                .foregroundStyle(Theme.foreground)
                .frame(width: Theme.Control.sm, height: Theme.Control.sm)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(Theme.secondary)
                )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("More")
    }

    // MARK: Uncommitted files

    @ViewBuilder
    private func fileRow(_ change: WorkHistoryStore.FileChange, in work: String) -> some View {
        let summary = summaries.text[FileChangeSummaryStore.key(work, change)]
        VStack(alignment: .leading, spacing: 0) {
            UncommittedFileRow(
                change: change, summary: summary,
                busy: busy != nil,
                onCommit: {
                    committingAll = false
                    committingFile = change.path
                    fileMessage = summary ?? ""
                },
                onDiscard: { discard(change, in: work) },
                onAsk: {
                    HistoryAsk.post(
                        project: work,
                        anchor: "branch \(branch) · Uncommitted change: \(change.path) (\(change.status), +\(change.added) −\(change.removed))"
                    )
                }
            )
            if committingFile == change.path {
                HStack(spacing: 8) {
                    TextField("What changed, in one line", text: $fileMessage)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.body)
                        .focused($fileFieldFocused)
                        .padding(.horizontal, 10)
                        .frame(height: Theme.Control.sm)
                        .fieldSurface(focused: fileFieldFocused)
                        .onSubmit { commitFile(change, in: work) }
                    HoustonButton(
                        title: busy == "file" ? "…" : "Commit", variant: .primary,
                        enabled: busy == nil
                            && !fileMessage.trimmingCharacters(in: .whitespaces).isEmpty
                    ) { commitFile(change, in: work) }
                    HoustonButton(title: "Cancel", variant: .ghost) { committingFile = nil }
                }
                .padding(.leading, 98)
                .padding(.trailing, 12)
                .padding(.vertical, 6)
            }
        }
    }

    private func commitFile(_ change: WorkHistoryStore.FileChange, in work: String) {
        let message = fileMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        let file = change.path
        run("file", success: "Committed " + (file as NSString).lastPathComponent + ".") {
            GitActions.commitFile(file, in: work, message: message)
        }
        committingFile = nil
    }

    private func discard(_ change: WorkHistoryStore.FileChange, in work: String) {
        let alert = NSAlert()
        alert.messageText = "Discard changes to \((change.path as NSString).lastPathComponent)?"
        alert.informativeText = change.status == "new"
            ? "The file is deleted. This can't be undone."
            : "The file goes back to its last commit. This can't be undone."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let file = change.path
        run("discard", success: "Changes discarded.") { GitActions.discard(file, in: work) }
    }

    private func deleteBranch() {
        let alert = NSAlert()
        alert.messageText = "Delete \(branch)?"
        alert.informativeText = "The branch is removed from this Mac. GitHub's copy, if any, stays."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let (repo, branch) = (repo, branch)
        busy = "delete"
        Task {
            var result = await Task.detached { GitActions.deleteBranch(branch, in: repo, force: false) }.value
            if !result.ok, result.output.contains("not fully merged") {
                let force = NSAlert()
                force.messageText = "\(branch) has work that isn't merged"
                force.informativeText = "Deleting it loses those commits unless GitHub has them."
                force.addButton(withTitle: "Delete Anyway")
                force.addButton(withTitle: "Cancel")
                force.buttons.first?.hasDestructiveAction = true
                if force.runModal() == .alertFirstButtonReturn {
                    result = await Task.detached { GitActions.deleteBranch(branch, in: repo, force: true) }.value
                }
            }
            busy = nil
            if result.ok {
                onOpenProject()
            } else if !result.output.contains("not fully merged") {
                show(result.output, error: true)
            }
        }
    }

    @ViewBuilder
    private func shipButton(_ ship: ShipKind, ready: Bool) -> some View {
        switch ship {
        case .release, .none:
            HoustonButton(
                title: "Release…",
                enabled: busy == nil && ready && ship == .release
            ) { release() }
            .help(ship == .none
                ? "This project has no release script yet. Add an executable scripts/release.sh that takes a version (1.2.3) and Release runs it."
                : ready
                ? "Package, publish and deploy a new version (runs scripts/release.sh in a terminal)."
                : "Commit, push and pull first: a release ships what's on GitHub.")
        case let .linked(platform):
            HoustonButton(
                title: "Publish on " + platform.name,
                enabled: busy == nil && ready
            ) { publish(on: platform, setUp: false) }
            .help(ready
                ? "Put this site live on \(platform.name) (runs in a terminal)."
                : "Commit your changes first: publishing sends what's committed.")
        case .unpublished:
            // Nothing set up yet: Vercel by default, the others one
            // click away. Either starts the platform's own setup.
            HStack(spacing: 2) {
                HoustonButton(
                    title: "Publish on " + PublishPlatform.vercel.name,
                    enabled: busy == nil && ready
                ) { publish(on: .vercel, setUp: true) }
                HoustonButton(title: "▾", enabled: busy == nil && ready) {
                    var rows: [MenuEntry] = [.label("Publish on…")]
                    for platform in PublishPlatform.allCases {
                        rows.append(.item(platform.name) {
                            publish(on: platform, setUp: true)
                        })
                    }
                    MenuPresenter.show(rows)
                }
                .help("Publish somewhere else")
            }
            .help(ready
                ? "Set this site up on a host and put it live. You sign in and pick a name in a terminal."
                : "Commit your changes first: publishing sends what's committed.")
        }
    }

    /// Put the website live: confirm, then run the platform's CLI in a
    /// terminal. A first publish runs its interactive setup (sign in,
    /// create the project, link this folder) on the way.
    private func publish(on platform: PublishPlatform, setUp: Bool) {
        let alert = NSAlert()
        alert.messageText = setUp
            ? "Publish \(projectName) on \(platform.name)?"
            : "Publish \(projectName)?"
        alert.informativeText = setUp
            ? "This sets the site up on \(platform.name) and puts it live. A terminal opens where you sign in (or make a free account) and answer a few questions; the defaults are fine."
            : "Puts what's committed on \(branch) live on \(platform.name), where everyone sees it. It runs in a terminal so you can watch it."
        alert.addButton(withTitle: "Publish")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onRunInTerminal(setUp ? platform.setupCommand : platform.publishCommand)
    }

    /// Ask for the version (next patch prefilled), then run the
    /// project's release script where its output can be watched.
    private func release(afterPush: Bool = false) {
        let repo = repo
        Task {
            if let problem = await ReleasePrompt.ask(in: repo, afterPush: afterPush, run: onRunInTerminal) {
                show(problem, error: true)
            }
        }
    }

    private func mergeIntoMain() {
        let (repo, branch) = (repo, branch)
        busy = "merge"
        notice = nil
        Task {
            let result = await Task.detached { GitActions.mergeBranch(branch, in: repo) }.value
            busy = nil
            switch result {
            case let .merged(into):
                show("Merged into \(into). Nothing was pushed.", error: false)
            case let .conflicts(with):
                show("\(branch) conflicts with \(with). Nothing was changed; resolve it in a terminal or ask an agent.", error: true)
            case let .failed(message):
                show(message, error: true)
            }
            reload += 1
        }
    }

    private func merge(in work: String) {
        busy = "merge"
        notice = nil
        Task {
            let result = await Task.detached { GitActions.mergeIntoDefault(in: work) }.value
            busy = nil
            switch result {
            case let .merged(into):
                show("Merged into \(into). Nothing was pushed.", error: false)
            case let .conflicts(with):
                show("\(branch) conflicts with \(with). Nothing was changed; resolve it in a terminal or ask an agent.", error: true)
            case let .failed(message):
                show(message, error: true)
            }
            reload += 1
        }
    }

    private func run(
        _ key: String, success: String,
        _ work: @escaping @Sendable () -> GitActions.Outcome
    ) {
        busy = key
        notice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated, operation: work).value
            busy = nil
            show(result.ok ? success : (result.output.isEmpty ? "git failed." : result.output),
                 error: !result.ok)
            reload += 1
        }
    }

    /// Push; on the default branch of a project that releases, offer
    /// the release right away.
    private func pushThenOffer(in work: String) {
        busy = "push"
        notice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { GitActions.push(in: work) }.value
            busy = nil
            reload += 1
            guard result.ok else {
                show(result.output.isEmpty ? "git failed." : result.output, error: true)
                return
            }
            show("Pushed.", error: false)
            if await Task.detached(operation: { ReleasePrompt.applies(to: work) }).value {
                release(afterPush: true)
            }
        }
    }

    private func show(_ text: String, error: Bool) {
        notice = (text, error)
        guard !error else { return }
        Task {
            try? await Task.sleep(for: .seconds(5))
            if notice?.text == text { notice = nil }
        }
    }

    private struct Fact {
        let kind: String
        let icon: String
        let tint: Color
        let text: String
        var detail: String? = nil
        var date: Date? = nil
    }

    /// What's waiting, with no date to place it on the timeline: work
    /// not pushed, not pulled, not merged. Done things are events below.
    private var standing: [Fact] {
        var out: [Fact] = []
        if !state.hasUpstream, !commits.isEmpty {
            out.append(Fact(
                kind: "Not pushed", icon: "arrow-up", tint: Theme.textWarning,
                text: "Only on this Mac",
                date: state.createdAt ?? commits.last?.date
            ))
        } else if state.ahead > 0 {
            out.append(Fact(
                kind: "Not pushed", icon: "arrow-up", tint: Theme.textWarning,
                text: "\(state.ahead) commit\(state.ahead == 1 ? "" : "s") to push",
                date: state.aheadSince
            ))
        }
        if state.behind > 0 {
            out.append(Fact(
                kind: "To pull", icon: "arrow-down", tint: Theme.mutedForeground,
                text: "\(state.behind) commit\(state.behind == 1 ? "" : "s") on GitHub not here",
                date: state.behindLatest
            ))
        }
        if let base = state.base, !merged, state.unmerged > 0 {
            out.append(Fact(
                kind: "Not merged", icon: "git-merge", tint: Theme.textWarning,
                text: "\(state.unmerged) commit\(state.unmerged == 1 ? "" : "s") not in " + base,
                date: commits.first?.date
            ))
        }
        return out
    }

    private var mergedPull: BranchPull? { pulls.first { $0.status == .merged } }

    /// A squash merge leaves the commits out of the default branch; the
    /// pull request is what says it landed.
    private var merged: Bool { state.mergedIntoBase || mergedPull != nil }

    private struct Event: Identifiable {
        let id: String
        let date: Date
        let kind: String
        let icon: String
        let tint: Color
        let text: String
        var detail: String? = nil
        var who: String? = nil
        var help = "Open the project"
        var action: (() -> Void)? = nil
        /// Order within one minute: created 0, stashed 1, committed 2,
        /// pushed 3, merged 4.
        var rank = 2
    }

    /// Everything that happened to the branch, each at its time.
    private var timeline: [Event] {
        var out = commits.map { commit in
            Event(
                id: "c" + commit.hash, date: commit.date,
                kind: commit.isMerge ? "Merge" : "Commit",
                icon: commit.isMerge ? "git-merge" : "git-commit-horizontal",
                tint: commit.isMerge ? Theme.brand : Theme.mutedForeground,
                text: commit.subject, detail: commit.hash, who: commit.author
            )
        }
        let facts = state.events(mergedPull: mergedPull)
        if let base = state.base, let when = facts.merged {
            let pull = mergedPull
            out.append(Event(
                id: "merged", date: when, kind: "Merged", icon: "git-merge",
                tint: Theme.brand, text: "Merged into " + base,
                detail: pull.map { "#\($0.number)" },
                help: pull == nil ? "Open the project" : "Open on GitHub",
                action: pull.map { p in { Actions.openExternal(p.url) } },
                rank: 4
            ))
        }
        if let when = facts.pushed {
            out.append(Event(
                id: "pushed", date: when, kind: "Pushed", icon: "arrow-up",
                tint: Theme.textPositive,
                text: state.ahead == 0 ? "Pushed to GitHub, nothing left to push" : "Pushed to GitHub",
                rank: 3
            ))
        }
        for (index, when) in state.stashedAt.enumerated() {
            out.append(Event(
                id: "stash\(index)", date: when, kind: "Stashed", icon: "archive",
                tint: Theme.mutedForeground, text: "Changes put aside", rank: 1
            ))
        }
        if let when = facts.created {
            out.append(Event(
                id: "created", date: when, kind: "Created", icon: "git-branch",
                tint: Theme.mutedForeground,
                text: state.createdFrom.map { "Branched from " + $0 } ?? "Branch created",
                rank: 0
            ))
        }
        return out
    }

    private var subtitle: String {
        guard loaded, !commits.isEmpty else { return projectName }
        let count = "\(commits.count) commit\(commits.count == 1 ? "" : "s")"
        if let base { return projectName + "  ·  " + count + " not on " + base }
        if merged, let target = state.base {
            return projectName + "  ·  " + count + ", all in " + target
        }
        return projectName + "  ·  latest " + count
    }

    private func heading(_ title: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(Theme.Fonts.title)
                    .foregroundStyle(Theme.foreground)
                if let note {
                    Text(note)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                }
            }
            .padding(.horizontal, 12)
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .padding(.top, 32)
        .padding(.bottom, 4)
    }
}

/// One uncommitted file on the branch page: what happened to it, what
/// changed in words (written on-device from its diff), the file, its
/// line counts, and its own Commit button.
private struct UncommittedFileRow: View {
    let change: WorkHistoryStore.FileChange
    let summary: String?
    let busy: Bool
    let onCommit: () -> Void
    let onDiscard: () -> Void
    let onAsk: () -> Void
    @State private var hovered = false

    private var kind: (label: String, icon: String, tint: Color) {
        switch change.status {
        case "new": ("New", "file-plus", Theme.textPositive)
        case "deleted": ("Deleted", "file-minus", Theme.textDanger)
        case "renamed": ("Renamed", "file-pen-line", Theme.textWarning)
        default: ("Edited", "file-pen-line", Theme.textWarning)
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Text(change.modified.map(HistoryPage.ago) ?? "")
                .font(Theme.Fonts.secondary)
                .monospacedDigit()
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 72, alignment: .leading)
            HStack(spacing: 8) {
                LucideIcon(kind.icon, size: 16)
                Text(kind.label)
                    .font(Theme.Fonts.secondaryMedium)
            }
            .foregroundStyle(kind.tint)
            .frame(width: 150, alignment: .leading)
            Text(summary ?? (change.path as NSString).lastPathComponent)
                .font(Theme.Fonts.body)
                .foregroundStyle(summary == nil ? Theme.mutedForeground : Theme.foreground)
                .lineLimit(1)
                .layoutPriority(1)
            // Inline code: mono on `muted`, radius sm.
            Text(change.path)
                .font(Theme.Fonts.monoSmall)
                .foregroundStyle(Theme.subtleForeground)
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(Theme.muted)
                )
                .help(change.path)
            if let added = change.added, let removed = change.removed {
                HStack(spacing: 4) {
                    Text("+\(added)").foregroundStyle(Theme.textPositive)
                    Text("−\(removed)").foregroundStyle(Theme.textDanger)
                }
                .font(Theme.Fonts.secondaryMedium)
                .monospacedDigit()
            }
            Spacer(minLength: 8)
            HoustonButton(
                title: "Commit", size: .xs, enabled: !busy, hoverPrimary: true,
                action: onCommit
            )
                .help("Commit just this file")
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Control.lg)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(hovered ? Theme.hoverBg : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .dropdownContextMenu {
            MenuEntry.item("Ask About This") { onAsk() }
            MenuEntry.separator
            MenuEntry.item("Commit This File") { onCommit() }
            MenuEntry.item("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(change.path, forType: .string)
            }
            MenuEntry.separator
            MenuEntry.item("Discard Changes…", destructive: true) { onDiscard() }
        }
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
    /// Right-click ▸ Ask About This: the project the question runs in,
    /// and where the row sits (a branch) for the model's benefit.
    var askProject: String? = nil
    var askContext: String? = nil
    let action: () -> Void
    @State private var hovered = false

    /// The row in words, for the model: "branch x · Commit: Fix y · 3aa18ba".
    private var askAnchor: String {
        ([askContext, kind + ": " + text, detail] as [String?])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 14) {
            Text(when ?? "")
                .font(Theme.Fonts.secondary)
                .monospacedDigit()
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 72, alignment: .leading)
            HStack(spacing: 8) {
                LucideIcon(icon, size: 16)
                Text(kind)
                    .font(Theme.Fonts.secondaryMedium)
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(width: 150, alignment: .leading)
            Text(text)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.foreground)
                .lineLimit(1)
                .layoutPriority(1)
            if let detail, !detail.isEmpty {
                // Inline code: mono on `muted`, radius sm.
                Text(detail)
                    .font(Theme.Fonts.monoSmall)
                    .foregroundStyle(Theme.subtleForeground)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .fill(Theme.muted)
                    )
            }
            Spacer(minLength: 8)
            if let project {
                Text(project)
                    .font(Theme.Fonts.secondaryMedium)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                    .frame(width: 150, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Control.md)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(hovered ? Theme.hoverBg : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
        .help(help)
        .dropdownContextMenu {
            if let askProject {
                MenuEntry.item("Ask About This") {
                    HistoryAsk.post(project: askProject, anchor: askAnchor)
                }
            }
        }
    }
}

enum HistoryAsk {
    static func post(project: String, anchor: String) {
        NotificationCenter.default.post(
            name: .houstonOpenHistoryThread, object: nil,
            userInfo: ["project": project, "anchor": anchor]
        )
    }
}


/// How a project ships from its default branch: an app with a release
/// script releases a version; a website publishes to a host. Checked on
/// the files, no spawn.
enum ShipKind: Equatable {
    case release
    /// A website already set up on a host.
    case linked(PublishPlatform)
    /// A website with no host yet.
    case unpublished
    /// An app (or anything else) without a release script.
    case none

    static func detect(_ repo: String) -> ShipKind {
        let fm = FileManager.default
        let has = { (name: String) in fm.fileExists(atPath: repo + "/" + name) }
        if fm.isExecutableFile(atPath: repo + "/scripts/release.sh") { return .release }
        if let platform = PublishPlatform.allCases.first(where: { $0.markers.contains(where: has) }) {
            return .linked(platform)
        }
        let app = has("Package.swift") || has("Cargo.toml") || has("go.mod")
            || ((try? fm.contentsOfDirectory(atPath: repo)) ?? [])
                .contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
        if !app, has("package.json") || has("index.html") { return .unpublished }
        return .none
    }

    var isWebsite: Bool {
        switch self {
        case .linked, .unpublished: true
        case .release, .none: false
        }
    }
}

/// A host a website can publish on, driven by its own CLI through npx
/// (nothing to install first). Setup is the CLI's interactive first
/// deploy: sign in, create or pick the project, link the folder.
enum PublishPlatform: CaseIterable, Equatable {
    case vercel, netlify

    var name: String {
        switch self {
        case .vercel: "Vercel"
        case .netlify: "Netlify"
        }
    }

    /// Files the CLI leaves once the folder is linked.
    var markers: [String] {
        switch self {
        case .vercel: [".vercel/project.json", "vercel.json"]
        case .netlify: [".netlify/state.json", "netlify.toml"]
        }
    }

    var publishCommand: String {
        switch self {
        case .vercel: "npx vercel deploy --prod --yes"
        case .netlify: "npx netlify-cli deploy --build --prod"
        }
    }

    var setupCommand: String {
        switch self {
        // No --yes: the questions ARE the setup.
        case .vercel: "npx vercel deploy --prod"
        case .netlify: "npx netlify-cli deploy --build --prod"
        }
    }
}
