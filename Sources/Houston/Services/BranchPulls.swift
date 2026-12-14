import Combine
import Foundation

/// A pull request as a sidebar branch row shows it: enough for the status
/// glyph and the hover card.
struct BranchPull: Hashable, Identifiable {
    enum Status: String {
        case draft, open, checksPending, checksFailing, approved, changesRequested
        case merged, closed

        var label: String {
            switch self {
            case .draft: "Draft"
            case .open: "Open"
            case .checksPending: "Checks running"
            case .checksFailing: "Checks failing"
            case .approved: "Approved"
            case .changesRequested: "Changes requested"
            case .merged: "Merged"
            case .closed: "Closed"
            }
        }

        /// Lucide name — vendored under `Resources/icons/lucide`.
        var icon: String {
            switch self {
            case .merged: "git-merge"
            case .closed: "git-pull-request-closed"
            case .draft: "git-pull-request-draft"
            default: "git-pull-request"
            }
        }

        /// Still in play (not merged, not closed).
        var isLive: Bool { self != .merged && self != .closed }
    }

    let number: Int
    let title: String
    let url: String
    let branch: String
    let status: Status
    /// The head commit's CI on its own. `status` folds checks in with
    /// draft and review state, which can hide them.
    var checks: Checks = .none
    /// The signed-in user opened it. History lists only these;
    /// notifications also ask GitHub about reviews and comments.
    var mine = false

    enum Checks: String { case none, pending, passing, failing }

    var id: Int { number }

    /// The PR a row's glyph speaks for: a live one when there is one,
    /// else the most recently updated (the list arrives updated-first).
    static func lead(_ pulls: [BranchPull]) -> BranchPull? {
        pulls.first { $0.status.isLive } ?? pulls.first
    }

    /// One node of the GraphQL listing (shape verified live 2026-12-04
    /// on cli/cli: `state` OPEN/MERGED/CLOSED, `reviewDecision` nullable,
    /// `statusCheckRollup` null when the head has no checks).
    static func from(_ node: [String: Any]) -> BranchPull? {
        guard let number = node["number"] as? Int,
              let branch = node["headRefName"] as? String else { return nil }
        let commits = (node["commits"] as? [String: Any])?["nodes"] as? [[String: Any]]
        let rollup = ((commits?.last?["commit"] as? [String: Any])?["statusCheckRollup"]
            as? [String: Any])?["state"] as? String
        let review = node["reviewDecision"] as? String
        let status: Status
        switch node["state"] as? String {
        case "MERGED": status = .merged
        case "CLOSED": status = .closed
        default:
            if node["isDraft"] as? Bool == true { status = .draft }
            else if review == "CHANGES_REQUESTED" { status = .changesRequested }
            else if rollup == "FAILURE" || rollup == "ERROR" { status = .checksFailing }
            else if rollup == "PENDING" || rollup == "EXPECTED" { status = .checksPending }
            else if review == "APPROVED" { status = .approved }
            else { status = .open }
        }
        return BranchPull(
            number: number,
            title: node["title"] as? String ?? "",
            url: node["url"] as? String ?? "",
            branch: branch,
            status: status,
            checks: {
                switch rollup {
                case "SUCCESS": .passing
                case "FAILURE", "ERROR": .failing
                case "PENDING", "EXPECTED": .pending
                default: .none
                }
            }()
        )
    }
}

/// The branches the sidebar nests under each project, and the pull
/// requests behind them (2026-12-04).
///
/// Branches are read spawn-free from `.git` (loose refs + packed-refs)
/// every few seconds. The default branch is left out — a "main" row under
/// every project says nothing. Pull requests come from ONE GraphQL
/// request a minute per repo through the user's own `gh` login, and only
/// for repos that have a branch to show; a failed or signed-out `gh`
/// just leaves the rows without PR glyphs.
@MainActor
final class BranchPullStore: ObservableObject {
    static let shared = BranchPullStore()

    struct Listing: Equatable {
        /// Local branches minus the default one, checked-out first.
        var branches: [String] = []
        /// What the main checkout has out (nil = detached).
        var current: String?
    }

    @Published private(set) var listings: [String: Listing] = [:]
    /// project → head branch → its PRs, most recently updated first.
    @Published private(set) var pulls: [String: [String: [BranchPull]]] = [:]

    private var projects: [String] = []
    private var repos: [String: GitHubRepo] = [:]
    private var scanTimer: Timer?
    private var pullTimer: Timer?
    private var scanInFlight = false
    private var pullsInFlight = false
    private var followUpScheduled = false

    static let scanInterval: TimeInterval = 5
    static let pullInterval: TimeInterval = 60
    /// The follow-up look while any PR's checks are still running.
    static let pendingInterval: TimeInterval = 20

    func pulls(project: String, branch: String) -> [BranchPull] {
        pulls[project]?[branch] ?? []
    }

    /// The sidebar's projects. Idempotent; starts the polls on first use.
    func watch(_ paths: [String]) {
        guard paths != projects || scanTimer == nil else { return }
        projects = paths
        let keep = Set(paths)
        listings = listings.filter { keep.contains($0.key) }
        pulls = pulls.filter { keep.contains($0.key) }
        if scanTimer == nil {
            scanTimer = Timer.scheduledTimer(withTimeInterval: Self.scanInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.scan() }
            }
            pullTimer = Timer.scheduledTimer(withTimeInterval: Self.pullInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshPulls() }
            }
        }
        scan(thenPulls: true)
    }

    private func scan(thenPulls: Bool = false) {
        guard !scanInFlight else { return }
        scanInFlight = true
        let paths = projects
        Task.detached(priority: .utility) {
            var out: [String: Listing] = [:]
            for path in paths {
                if let listing = Self.listing(of: path) { out[path] = listing }
            }
            let result = out
            await MainActor.run {
                self.scanInFlight = false
                let grew = result.keys.contains { self.listings[$0] == nil }
                if result != self.listings { self.listings = result }
                // A repo that just gained its first branch shouldn't wait
                // a minute for its PR glyph.
                if thenPulls || grew { self.refreshPulls() }
            }
        }
    }

    /// A PR whose checks were running at the last look and have now
    /// finished gets a banner and a bell entry, pass or fail (2026-12-09),
    /// when it involves the user; other people's stay quiet.
    /// Only that one transition announces: a PR first seen already
    /// finished (launch, a new branch) says nothing.
    private func announceFinishedChecks(project: String, new: [String: [BranchPull]]) {
        guard let old = pulls[project], let repo = repos[project] else { return }
        var was: [Int: BranchPull.Checks] = [:]
        for pull in old.values.flatMap({ $0 }) { was[pull.number] = pull.checks }
        var seen = Set<Int>()
        for pull in new.values.flatMap({ $0 }) where seen.insert(pull.number).inserted {
            guard was[pull.number] == .pending,
                  pull.checks == .passing || pull.checks == .failing else { continue }
            Task.detached(priority: .utility) {
                guard pull.mine || GitHubAPI.involvesViewer(repo, number: pull.number)
                else { return }
                await MainActor.run { Self.announce(pull, project: project) }
            }
        }
    }

    private static func announce(_ pull: BranchPull, project: String) {
        let passed = pull.checks == .passing
        let name = (project as NSString).lastPathComponent
        let headline = "PR #\(pull.number) checks \(passed ? "passed" : "failed") · \(name)"
        EventFeed.shared.post(
            .inboxNeedsYou, title: headline, detail: pull.title,
            projectPath: project, inboxNumber: pull.number
        )
        NotifyStore.shared.deliverInboxBanner(
            project: project, number: pull.number,
            title: headline, body: pull.title
        )
    }

    func refreshPulls() {
        guard !pullsInFlight else { return }
        let wanted = projects.filter { listings[$0] != nil }
        guard !wanted.isEmpty else { return }
        pullsInFlight = true
        let known = repos
        Task.detached(priority: .utility) {
            var found: [String: GitHubRepo] = [:]
            var lists: [String: [String: [BranchPull]]] = [:]
            for project in wanted {
                guard let repo = known[project] ?? GitHubRepo.detect(in: project) else { continue }
                found[project] = repo
                guard case let .success(list) = GitHubAPI.pulls(repo) else { continue }
                var byBranch: [String: [BranchPull]] = [:]
                for pull in list {
                    byBranch[pull.branch, default: []].append(pull)
                    // "Work on it" checks a PR out as branch `pr-N`.
                    byBranch["pr-\(pull.number)", default: []].append(pull)
                }
                lists[project] = byBranch
            }
            let repos = found, result = lists
            await MainActor.run {
                self.pullsInFlight = false
                self.repos.merge(repos) { _, new in new }
                // A project whose fetch failed keeps what it had.
                var merged = self.pulls
                for (project, list) in result {
                    self.announceFinishedChecks(project: project, new: list)
                    merged[project] = list
                }
                if merged != self.pulls { self.pulls = merged }
                // While CI is running somewhere, look again sooner than
                // the minute poll, so the banner lands close to the end.
                let running = merged.values.contains { branches in
                    branches.values.contains { $0.contains { $0.checks == .pending } }
                }
                // One follow-up at a time: every finished look would
                // otherwise start its own chain.
                if running, !self.followUpScheduled {
                    self.followUpScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pendingInterval) {
                        self.followUpScheduled = false
                        self.refreshPulls()
                    }
                }
            }
        }
    }

    // MARK: - Reading `.git` (spawn-free)

    /// nil when there's nothing to list: not a repo, a linked worktree
    /// (its branches belong to the main checkout's row), or no branch
    /// besides the default one.
    nonisolated static func listing(of path: String) -> Listing? {
        let dir = path + "/.git"
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir),
              isDir.boolValue else { return nil }

        var names = Set<String>()
        let heads = dir + "/refs/heads"
        if let walker = FileManager.default.enumerator(atPath: heads) {
            for case let name as String in walker {
                var sub: ObjCBool = false
                FileManager.default.fileExists(atPath: heads + "/" + name, isDirectory: &sub)
                if !sub.boolValue, !name.hasSuffix(".lock"), !name.hasPrefix(".") {
                    names.insert(name)
                }
            }
        }
        if let packed = try? String(contentsOfFile: dir + "/packed-refs", encoding: .utf8) {
            for line in packed.split(separator: "\n") where !line.hasPrefix("#") && !line.hasPrefix("^") {
                guard let space = line.firstIndex(of: " ") else { continue }
                let ref = line[line.index(after: space)...]
                if ref.hasPrefix("refs/heads/") {
                    names.insert(String(ref.dropFirst("refs/heads/".count)))
                }
            }
        }

        let current = GitWorktrees.branch(of: path)
        names.remove(defaultBranch(gitDir: dir, among: names))
        guard !names.isEmpty else { return nil }
        let sorted = names.sorted {
            if ($0 == current) != ($1 == current) { return $0 == current }
            return $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        return Listing(branches: sorted, current: current)
    }

    /// `origin/HEAD` when the clone recorded it, else main / master.
    nonisolated static func defaultBranch(gitDir: String, among names: Set<String>) -> String {
        let prefix = "ref: refs/remotes/origin/"
        if let head = try? String(contentsOfFile: gitDir + "/refs/remotes/origin/HEAD", encoding: .utf8),
           head.hasPrefix(prefix) {
            return head.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return names.contains("main") ? "main" : "master"
    }
}
