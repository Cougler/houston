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
            }
        }

        if let gitDir {
            if fm.fileExists(atPath: gitDir + "/MERGE_HEAD") {
                history.unfinished = "merge"
            } else if fm.fileExists(atPath: gitDir + "/rebase-merge")
                        || fm.fileExists(atPath: gitDir + "/rebase-apply") {
                history.unfinished = "rebase"
            } else if fm.fileExists(atPath: gitDir + "/CHERRY_PICK_HEAD") {
                history.unfinished = "cherry-pick"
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
        /// Every commit of the branch is already in `base`.
        var mergedIntoBase = false
        /// Commits `base` doesn't have.
        var unmerged = 0
        /// Has a remote counterpart.
        var hasUpstream = false
        var ahead = 0
        var behind = 0
        /// The branch is out in a checkout (main or a worktree).
        var checkedOut = false
        /// That checkout's folder.
        var checkout: String?
        var changedFiles: [String] = []
    }

    nonisolated static func branchState(repo: String, branch: String) -> BranchState {
        var state = BranchState()
        let names = Set(
            (git(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repo) ?? "")
                .split(separator: "\n").map(String.init)
        )
        let base = BranchPullStore.defaultBranch(gitDir: repo + "/.git", among: names)
        if base != branch, names.contains(base) {
            state.base = base
            if let count = git(["rev-list", "--count", base + ".." + branch], in: repo)
                .flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                state.unmerged = count
                state.mergedIntoBase = count == 0
            }
        }
        if let counts = git(
            ["rev-list", "--left-right", "--count", branch + "@{upstream}..." + branch], in: repo
        ) {
            let parts = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if parts.count == 2 {
                state.hasUpstream = true
                state.behind = parts[0]
                state.ahead = parts[1]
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
                state.changedFiles.append(String(field.dropFirst(3)))
            }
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
            let own = log(["-n", "200", base + ".." + branch], in: repo)
            if !own.isEmpty { return (own, base) }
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
