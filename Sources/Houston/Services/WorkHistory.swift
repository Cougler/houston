import HoustonChatUI
import HoustonChatEngine
import Foundation

/// What a project has been up to, for the History page: where it
/// stands (branch, uncommitted files, commits to push or pull, a merge
/// left half-done) and its latest commits and merges. Read with plain
/// `git` off the main thread; nothing here writes.
struct ProjectHistory: Identifiable, Equatable, Sendable {
    struct Commit: Identifiable, Equatable, Sendable {
        let hash: String
        let subject: String
        let date: Date
        /// More than one parent.
        let isMerge: Bool
        /// The branch the commit sits at the tip of, when it is one.
        let branch: String?
        /// Written by this machine's git identity.
        var mine = true
        var author = ""
        var id: String { hash }
    }

    let path: String
    let isRepo: Bool
    var branch: String?
    /// Changed files not yet committed (paths relative to the project).
    var changedFiles: [String] = []
    /// Newest edit among the changed files.
    var lastEdit: Date?
    /// nil = no upstream to compare with.
    var ahead: Int?
    var behind: Int?
    /// "merge" / "rebase" / "cherry-pick" left unfinished in the tree.
    var unfinished: String?
    /// When the unfinished operation started (its marker file's mtime).
    var unfinishedAt: Date?
    /// Oldest commit not pushed yet; newest commit waiting to be pulled.
    var aheadSince: Date?
    var behindLatest: Date?
    var commits: [Commit] = []

    var id: String { path }

    /// The latest thing that happened in the working tree or its history.
    var lastActivity: Date? {
        [lastEdit, commits.first?.date].compactMap { $0 }.max()
    }

    /// Something is waiting on the user here.
    var hasOpenWork: Bool {
        !changedFiles.isEmpty || (ahead ?? 0) > 0 || unfinished != nil
    }
}

/// Uncommitted work in words. A commit has its message; files not yet
/// committed have none, so one is written for them: the same on-device
/// line the Commit button suggests (file names where there is no model).
/// Rewritten when the set of changed files moves, and at most every ten
/// minutes while it doesn't.
@MainActor
final class UncommittedSummaryStore: ObservableObject {
    static let shared = UncommittedSummaryStore()

    @Published private(set) var text: [String: String] = [:]
    private var signature: [String: String] = [:]
    private var busy = Set<String>()

    func want(path: String, files: [String]) {
        guard !files.isEmpty else { return }
        let stamp = Int(Date().timeIntervalSince1970 / 600)
        let wanted = files.joined(separator: "\n") + "|\(stamp)"
        guard signature[path] != wanted, !busy.contains(path) else { return }
        busy.insert(path)
        Task {
            let line = await Task.detached(priority: .utility) {
                await GitActions.suggestCommitMessage(in: path, hint: nil)
            }.value
            text[path] = line
            signature[path] = wanted
            busy.remove(path)
        }
    }
}

/// One commit subject per uncommitted FILE (the branch page's rows),
/// written on-device from that file's diff. Keyed by checkout, file and
/// line counts, so an edit asks again. One at a time.
@MainActor
final class FileChangeSummaryStore: ObservableObject {
    static let shared = FileChangeSummaryStore()

    @Published private(set) var text: [String: String] = [:]
    private var queue: [(key: String, file: String, status: String, path: String)] = []
    private var running = false

    static func key(_ path: String, _ change: WorkHistoryStore.FileChange) -> String {
        "\(path)\u{1f}\(change.path)\u{1f}\(change.added ?? -1),\(change.removed ?? -1)"
    }

    func want(path: String, changes: [WorkHistoryStore.FileChange]) {
        for change in changes.prefix(40) {
            let key = Self.key(path, change)
            guard text[key] == nil, !queue.contains(where: { $0.key == key }) else { continue }
            queue.append((key, change.path, change.status, path))
        }
        pump()
    }

    private func pump() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let job = queue.removeFirst()
        Task {
            let line = await Task.detached(priority: .utility) {
                await GitActions.suggestFileMessage(job.file, status: job.status, in: job.path)
            }.value
            text[job.key] = line
            running = false
            pump()
        }
    }
}

@MainActor
final class WorkHistoryStore: ObservableObject {
    @Published private(set) var projects: [String: ProjectHistory] = [:]
    @Published private(set) var loading = false
    @Published private(set) var loadedAt: Date?

    private var inFlight = false

    /// Rescan every project. Single-flight: a slow pass never stacks.
    func refresh(_ paths: [String]) {
        guard !inFlight else { return }
        inFlight = true
        loading = projects.isEmpty
        Task {
            let scanned = await Task.detached(priority: .utility) {
                paths.map(Self.scan)
            }.value
            projects = Dictionary(scanned.map { ($0.path, $0) }) { first, _ in first }
            loadedAt = Date()
            loading = false
            inFlight = false
        }
    }

    // MARK: - Scan (off-main)

    nonisolated private static func scan(_ path: String) -> ProjectHistory {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path + "/.git") else {
            return ProjectHistory(path: path, isRepo: false)
        }
        var history = ProjectHistory(path: path, isRepo: true)
        let gitDir = GitWorktrees.gitDir(of: path)

        if let head = git(["rev-parse", "--abbrev-ref", "HEAD"], in: path)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !head.isEmpty {
            history.branch = head == "HEAD" ? "detached" : head
        }

        // -z: NUL-separated, paths never quoted. A rename's old path is
        // its own field and is skipped.
        if let status = git(["status", "--porcelain", "-z"], in: path) {
            var skip = false
            for field in status.split(separator: "\0") {
                if skip { skip = false; continue }
                guard field.count > 3 else { continue }
                let code = field.prefix(2)
                if code.contains("R") || code.contains("C") { skip = true }
                history.changedFiles.append(String(field.dropFirst(3)))
            }
            history.lastEdit = history.changedFiles.prefix(60).compactMap {
                (try? fm.attributesOfItem(atPath: path + "/" + $0))?[.modificationDate] as? Date
            }.max()
        }

        if let counts = git(
            ["rev-list", "--left-right", "--count", "@{upstream}...HEAD"], in: path
        ) {
            let parts = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if parts.count == 2 {
                history.behind = parts[0]
                history.ahead = parts[1]
                if parts[1] > 0 {
                    history.aheadSince = Self.commitTime(
                        git(["log", "--format=%ct", "@{upstream}..HEAD"], in: path), last: true)
                }
                if parts[0] > 0 {
                    history.behindLatest = Self.commitTime(
                        git(["log", "-1", "--format=%ct", "HEAD..@{upstream}"], in: path), last: false)
                }
            }
        }

        if let gitDir {
            for (marker, kind) in [
                ("MERGE_HEAD", "merge"), ("rebase-merge", "rebase"),
                ("rebase-apply", "rebase"), ("CHERRY_PICK_HEAD", "cherry-pick"),
            ] {
                let file = gitDir + "/" + marker
                guard fm.fileExists(atPath: file) else { continue }
                history.unfinished = kind
                history.unfinishedAt = (try? fm.attributesOfItem(atPath: file))?[.modificationDate] as? Date
                break
            }
        }

        // Every local branch, newest first: the work may not be on the
        // branch that is checked out.
        // The user's own commits only: a bot's or a teammate's, pulled
        // in, are not what they were working on.
        history.commits = log(["--branches", "-n", "200", "--date-order"], in: path)
            .filter(\.mine).prefix(40).map { $0 }
        return history
    }

    /// Where one branch stands right now.
    struct BranchState: Equatable, Sendable {
        /// The default branch it is measured against; nil when it IS
        /// the default branch (or there is none).
        var base: String?
        /// The branch had commits of its own and every one is now in
        /// `base`. Never true for a branch that only points at base.
        var mergedIntoBase = false
        /// The branch's own commits `base` doesn't have.
        var unmerged = 0
        /// Commits made on the branch since it was created (first-parent).
        /// nil = no reflog to tell.
        var ownCommits: Int?
        /// A copy of THIS branch exists on the remote
        /// (`refs/remotes/<remote>/<branch>`). Tracking origin/main, as a
        /// branch made from it does, is not that.
        var hasUpstream = false
        var ahead = 0
        var behind = 0
        /// Oldest commit not pushed yet; newest commit waiting to be pulled.
        var aheadSince: Date?
        var behindLatest: Date?
        /// The branch is out in a checkout (main or a worktree).
        var checkedOut = false
        /// That checkout's folder.
        var checkout: String?
        var changedFiles: [String] = []
        /// The same files with what happened to each and line counts.
        var changes: [FileChange] = []
        /// Stashed change sets in the repo.
        var stashes = 0
        /// When the branch landed in `base` (its merge commit there).
        var mergedAt: Date?
        /// When the remote copy last moved (a push from here), from that
        /// ref's reflog. nil when there is no remote copy.
        var pushedAt: Date?
        /// When the branch was made (its reflog's creation entry, NOT the
        /// base commit's time), and from what. nil when unknown.
        var createdAt: Date?
        var createdFrom: String?
        /// This branch's stashes, newest first.
        var stashedAt: [Date] = []
        /// What the project's main folder has out.
        var mainCheckoutBranch: String?
    }

    /// The branch page's dated events, decided from real events only.
    struct Events: Equatable {
        var merged: Date?
        var pushed: Date?
        var created: Date?
    }

    struct FileChange: Equatable, Sendable, Identifiable {
        let path: String
        /// "new", "deleted", "renamed" or "edited".
        let status: String
        var added: Int?
        var removed: Int?
        /// When the file was last touched (a deleted file: its folder).
        var modified: Date?
        var id: String { path }
    }

    nonisolated static func branchState(repo: String, branch: String) -> BranchState {
        var state = BranchState()
        let names = Set(
            (git(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repo) ?? "")
                .split(separator: "\n").map(String.init)
        )
        let base = BranchPullStore.defaultBranch(gitDir: repo + "/.git", among: names)
        func count(_ args: [String]) -> Int? {
            git(["rev-list", "--count"] + args, in: repo)
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        // Creation: the reflog's first entry, timed by the REFLOG (when it
        // happened), never by the commit it points at.
        let branchLog = reflog("refs/heads/" + branch, in: repo)
        var createdHash: String?
        if let first = branchLog.last, first.subject.hasPrefix("branch: Created from ") {
            state.createdAt = first.time
            createdHash = first.hash
            let from = first.subject.dropFirst("branch: Created from ".count)
            state.createdFrom = from == "HEAD" ? nil : String(from)
        }
        if let createdHash {
            state.ownCommits = count(["--first-parent", createdHash + ".." + branch])
        }
        if base != branch, names.contains(base) {
            state.base = base
            // Own commits base lacks: excluding the creation point keeps a
            // local base that's behind origin from counting origin's
            // commits as the branch's.
            state.unmerged = count(
                [branch, "^" + base] + (createdHash.map { ["^" + $0] } ?? [])
            ) ?? 0
            let reachable = git(["merge-base", "--is-ancestor", branch, base], in: repo) != nil
            // Merged needs commits of its own: a branch that only points
            // at base is trivially "reachable" and was never merged. With
            // no reflog to count them, nothing is claimed (a GitHub PR's
            // merged state still says it, in the view).
            state.mergedIntoBase = reachable && (state.ownCommits ?? 0) > 0
        }
        // The remote copy of THIS branch. The upstream setting can't say:
        // `git switch -c x origin/main` tracks origin/main.
        let remote = git(["config", "branch." + branch + ".remote"], in: repo)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteRef = "refs/remotes/" + ((remote?.isEmpty == false && remote != ".") ? remote! : "origin")
            + "/" + branch
        if git(["rev-parse", "--verify", "--quiet", remoteRef], in: repo) != nil,
           let counts = git(["rev-list", "--left-right", "--count", remoteRef + "..." + branch], in: repo) {
            let parts = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if parts.count == 2 {
                state.hasUpstream = true
                state.behind = parts[0]
                state.ahead = parts[1]
                if parts[1] > 0 {
                    state.aheadSince = Self.commitTime(git(
                        ["log", "--format=%ct", remoteRef + ".." + branch], in: repo
                    ), last: true)
                }
                if parts[0] > 0 {
                    state.behindLatest = Self.commitTime(git(
                        ["log", "-1", "--format=%ct", branch + ".." + remoteRef], in: repo
                    ), last: false)
                }
                // The last push from here, else when the copy last moved.
                let moves = reflog(remoteRef, in: repo)
                state.pushedAt = (moves.first { $0.subject.hasPrefix("update by push") } ?? moves.first)?.time
            }
        }
        // The checkout that has the branch out, if any: its working
        // tree is where uncommitted changes to the branch live.
        var tree: String?
        var checkout: String?
        for line in (git(["worktree", "list", "--porcelain"], in: repo) ?? "").split(separator: "\n") {
            if line.hasPrefix("worktree ") {
                tree = String(line.dropFirst("worktree ".count))
            } else if line == "branch refs/heads/" + branch {
                checkout = tree
            }
        }
        if let checkout, let status = git(["status", "--porcelain", "-z"], in: checkout) {
            state.checkedOut = true
            state.checkout = checkout
            var skip = false
            for field in status.split(separator: "\0") {
                if skip { skip = false; continue }
                guard field.count > 3 else { continue }
                let code = field.prefix(2)
                if code.contains("R") || code.contains("C") { skip = true }
                let file = String(field.dropFirst(3))
                state.changedFiles.append(file)
                let status = code == "??" || code.contains("A") ? "new"
                    : code.contains("D") ? "deleted"
                    : code.contains("R") ? "renamed" : "edited"
                let touched = (try? FileManager.default.attributesOfItem(
                    atPath: checkout + "/" + (status == "deleted"
                        ? (file as NSString).deletingLastPathComponent : file)
                ))?[.modificationDate] as? Date
                state.changes.append(FileChange(path: file, status: status, modified: touched))
            }
            // Line counts against the last commit (new files have none
            // until added).
            for line in (git(["diff", "HEAD", "--numstat"], in: checkout) ?? "").split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
                guard parts.count == 3,
                      let index = state.changes.firstIndex(where: { $0.path == parts[2] })
                else { continue }
                state.changes[index].added = Int(parts[0])
                state.changes[index].removed = Int(parts[1])
            }
        }
        state.mainCheckoutBranch = git(["branch", "--show-current"], in: repo)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        state.stashes = (git(["stash", "list"], in: repo) ?? "")
            .split(separator: "\n").count
        // Dates for the page's timeline.
        func date(_ text: Substring?) -> Date? {
            text.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                .map { Date(timeIntervalSince1970: $0) }
        }
        if let base = state.base, state.mergedIntoBase {
            let merges = git(
                ["log", "--ancestry-path", "--merges", "--reverse", "--format=%ct",
                 branch + ".." + base], in: repo
            ) ?? ""
            state.mergedAt = date(merges.split(separator: "\n").first)
            // A fast-forward leaves no merge commit: the moment base's
            // reflog first holds the branch tip is when it landed.
            // Binary search: containment only grows along the reflog.
            if state.mergedAt == nil {
                let entries = Array(reflog("refs/heads/" + base, in: repo).prefix(400).reversed())
                var low = 0, high = entries.count - 1, found: Int?
                while low <= high {
                    let mid = (low + high) / 2
                    if git(["merge-base", "--is-ancestor", branch, entries[mid].hash], in: repo) != nil {
                        found = mid
                        high = mid - 1
                    } else {
                        low = mid + 1
                    }
                }
                if let found { state.mergedAt = entries[found].time }
            }
        }
        for line in (git(["stash", "list", "--format=%ct\u{1f}%gs"], in: repo) ?? "").split(separator: "\n") {
            let parts = line.split(separator: "\u{1f}", maxSplits: 1)
            guard parts.count == 2,
                  parts[1].hasPrefix("On " + branch + ":") || parts[1].hasPrefix("WIP on " + branch + ":"),
                  let when = date(parts[0]) else { continue }
            state.stashedAt.append(when)
        }
        return state
    }

    /// One branch's commits, newest first: the ones the default branch
    /// doesn't have (`base` names it), or, when there are none (the
    /// default branch itself, a branch already merged), its latest.
    nonisolated static func branchLog(
        repo: String, branch: String
    ) -> (commits: [ProjectHistory.Commit], base: String?) {
        let names = Set(
            (git(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repo) ?? "")
                .split(separator: "\n").map(String.init)
        )
        let base = BranchPullStore.defaultBranch(gitDir: repo + "/.git", among: names)
        if base != branch, names.contains(base) {
            // Where the branch was made: commits before it are never the
            // branch's own (a local base behind origin would otherwise
            // lend the branch origin's commits).
            let created = reflog("refs/heads/" + branch, in: repo).last
                .flatMap { $0.subject.hasPrefix("branch: Created from ") ? $0.hash : nil }
            let own = log(
                ["-n", "200", branch, "^" + base] + (created.map { ["^" + $0] } ?? []), in: repo
            )
            if !own.isEmpty { return (own, base) }
            // Already merged (or nothing of its own yet), so base has every
            // commit: the branch's own are the ones since it was made.
            // Without that, main's older history would read as the
            // branch's.
            if let created {
                return (log(["-n", "200", created + ".." + branch], in: repo), nil)
            }
        }
        return (log(["-n", "60", branch], in: repo), nil)
    }

    nonisolated private static func log(_ args: [String], in path: String) -> [ProjectHistory.Commit] {
        let email = (git(["config", "user.email"], in: path) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = (git(["config", "user.name"], in: path) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sep = "\u{1f}"
        guard let out = git(
            ["log"] + args
                + ["--pretty=format:%h\(sep)%p\(sep)%ct\(sep)%D\(sep)%ae\(sep)%an\(sep)%s"],
            in: path
        ) else { return [] }
        var commits: [ProjectHistory.Commit] = []
        for line in out.split(separator: "\n") {
            let fields = line.components(separatedBy: sep)
            guard fields.count >= 7, let stamp = TimeInterval(fields[2]) else { continue }
            let refs = fields[3].components(separatedBy: ", ")
                .map { $0.replacingOccurrences(of: "HEAD -> ", with: "") }
                .filter { !$0.isEmpty && $0 != "HEAD" && !$0.hasPrefix("tag: ")
                    && !$0.hasPrefix("origin/") }
            // No identity configured: nothing to tell them apart by.
            let mine = (email.isEmpty && name.isEmpty)
                || (!email.isEmpty && fields[4].lowercased() == email)
                || (!name.isEmpty && fields[5] == name)
            commits.append(ProjectHistory.Commit(
                hash: fields[0],
                subject: fields[6...].joined(separator: sep),
                date: Date(timeIntervalSince1970: stamp),
                // Two parents, or a squashed / rebased merge that kept
                // its "Merge …" subject on a single parent.
                isMerge: fields[1].split(separator: " ").count > 1
                    || fields[6].hasPrefix("Merge "),
                branch: refs.first,
                mine: mine,
                author: fields[5]
            ))
        }
        return commits
    }

    /// A ref's reflog, newest first, each entry timed by WHEN IT HAPPENED
    /// (`--date=unix` puts it in `%gd` as `ref@{<seconds>}`), not by the
    /// commit it points at.
    nonisolated static func reflog(
        _ ref: String, in repo: String
    ) -> [(time: Date, hash: String, subject: String)] {
        let out = git(
            ["reflog", "show", "--date=unix", "--format=%gd\u{1f}%H\u{1f}%gs", ref, "--"], in: repo
        ) ?? ""
        return out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3,
                  let open = parts[0].lastIndex(of: "{"),
                  let seconds = Double(parts[0][parts[0].index(after: open)...].dropLast())
            else { return nil }
            return (Date(timeIntervalSince1970: seconds), String(parts[1]), String(parts[2]))
        }
    }

    /// A `--format=%ct` listing's first (newest) or last (oldest) time.
    nonisolated static func commitTime(_ output: String?, last: Bool) -> Date? {
        let lines = (output ?? "").split(separator: "\n")
        guard let line = last ? lines.last : lines.first,
              let seconds = Double(line.trimmingCharacters(in: .whitespaces)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    nonisolated static func git(_ args: [String], in path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}


extension WorkHistoryStore.BranchState {
    /// Merged: GitHub's merged PR when there is one, else a local merge
    /// of the branch's own commits. Pushed: only with a remote copy of
    /// the branch. Created: the reflog time, or nothing.
    func events(mergedPull: BranchPull?) -> WorkHistoryStore.Events {
        WorkHistoryStore.Events(
            merged: base == nil ? nil
                : mergedPull.map { $0.mergedAt } ?? (mergedIntoBase ? mergedAt : nil),
            pushed: hasUpstream ? pushedAt : nil,
            created: createdAt
        )
    }
}
