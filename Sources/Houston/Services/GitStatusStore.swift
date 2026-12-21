import HoustonChatUI
import HoustonChatEngine
import Combine
import Foundation

/// Live git state — the selected project's full `GitInfo` for the panel, and
/// a cheap per-row status for every open terminal's sidebar dot. Polled so
/// both track what agents are doing to working trees in real time.
@MainActor
final class GitStatusStore: ObservableObject {
    @Published private(set) var info: GitInfo?
    /// Dot state per terminal path.
    @Published private(set) var rowStatuses: [String: GitRowStatus] = [:]
    /// Linked worktrees per main checkout, for every watched repo.
    @Published private(set) var worktrees: [String: [GitWorktree]] = [:]

    /// The project `info` describes.
    private(set) var path: String?
    private var rowPaths: Set<String> = []
    private var timer: Timer?
    /// The project whose scan is running (nil = none). Per path, so a
    /// slow scan of the project just left can't block the new one's.
    private var scanInFlight: String?
    /// Each project's last snapshot: a project switch shows it at once
    /// (then the fresh scan replaces it) instead of an empty panel.
    private var lastInfo: [String: GitInfo] = [:]
    private var rowScanInFlight = false
    /// When each row was last scanned. Only the open project's row runs at
    /// the 3s tick; every other watched row (pinned projects, terminals in
    /// other projects) at `coldRowInterval`. With ten pinned projects the
    /// flat 3s cadence was ~26 `git` spawns every tick.
    private var rowScannedAt: [String: Date] = [:]
    private let coldRowInterval: TimeInterval = 15
    /// The full snapshot (5+ spawns) is skipped when nothing it reads can
    /// have moved: same repo-file mtimes, same row status as last time,
    /// and younger than `fullScanFallback` (which catches what the gate
    /// can't see, e.g. a new untracked file or a push moving ahead/behind).
    private var lastFingerprint: [String: GitDetect.Fingerprint] = [:]
    private var lastFullScan: [String: Date] = [:]
    private let fullScanFallback: TimeInterval = 15

    /// Begin the poll loop (idempotent).
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
                self?.refreshRows()
            }
        }
    }

    /// Point the panel at a project (or nil). Resets stale info so a previous
    /// project's state never flashes on the new one.
    func watch(_ newPath: String?) {
        guard newPath != path else { return }
        path = newPath
        info = newPath.flatMap { lastInfo[$0] }
        refresh()
        refreshWorktrees()
    }

    /// The set of terminal paths whose rows need status dots.
    func watchRows(_ paths: Set<String>) {
        guard paths != rowPaths else { return }
        rowPaths = paths
        let kept = rowStatuses.filter { paths.contains($0.key) }
        if kept != rowStatuses { rowStatuses = kept }
        rowScannedAt = rowScannedAt.filter { paths.contains($0.key) }
        refreshRows()
    }

    func refresh() {
        guard let path, scanInFlight != path else { return }
        scanInFlight = path
        let row = rowStatuses[path]
        let previous = lastFingerprint[path]
        let fresh = lastFullScan[path].map {
            Date().timeIntervalSince($0) < fullScanFallback
        } ?? false
        // The gate leans on the row scan for working-tree edits, so a path
        // with no row (not pinned, no terminal) always takes the full scan.
        let gated = lastInfo[path] != nil && rowPaths.contains(path)
        Task.detached(priority: .utility) {
            let mark = GitDetect.fingerprint(projectPath: path, row: row)
            if gated, fresh, let previous, previous == mark {
                await MainActor.run {
                    if self.scanInFlight == path { self.scanInFlight = nil }
                }
                return
            }
            let snapshot = GitDetect.snapshot(projectPath: path)
            await MainActor.run {
                if self.scanInFlight == path { self.scanInFlight = nil }
                self.lastInfo[path] = snapshot
                self.lastFingerprint[path] = mark
                self.lastFullScan[path] = Date()
                // The selection may have moved while the scan ran.
                guard self.path == path else { return }
                if snapshot != self.info { self.info = snapshot }
            }
        }
    }

    /// The main checkout a worktree path belongs to (nil for anything
    /// that isn't a known linked worktree).
    func mainRepo(of path: String) -> String? {
        worktrees.first { $0.value.contains { $0.path == path } }?.key
    }

    /// Re-read worktrees now (after a create/remove), not on the next tick.
    func refreshWorktrees() {
        let repos = worktreeRepos()
        Task.detached(priority: .userInitiated) {
            let lists = Self.scanWorktrees(repos)
            await MainActor.run {
                if lists != self.worktrees { self.worktrees = lists }
            }
        }
    }

    /// Every main checkout behind the watched paths — a worktree path
    /// contributes its main repo, so a worktree's siblings list too.
    private func worktreeRepos() -> Set<String> {
        var paths = rowPaths
        if let path { paths.insert(path) }
        return Set(paths.map { GitWorktrees.mainRepo(ofWorktree: $0) ?? $0 })
    }

    /// Spawn-free (file reads only); repos without worktrees drop out.
    nonisolated private static func scanWorktrees(
        _ repos: Set<String>
    ) -> [String: [GitWorktree]] {
        var lists: [String: [GitWorktree]] = [:]
        for repo in repos {
            let linked = GitWorktrees.linked(of: repo)
            if !linked.isEmpty { lists[repo] = linked }
        }
        return lists
    }

    private func refreshRows() {
        guard !rowPaths.isEmpty, !rowScanInFlight else { return }
        let now = Date()
        let due = rowPaths.filter { p in
            p == path || rowStatuses[p] == nil
                || rowScannedAt[p].map { now.timeIntervalSince($0) >= coldRowInterval } ?? true
        }
        rowScanInFlight = true
        let repos = worktreeRepos()
        Task.detached(priority: .utility) {
            var statuses: [String: GitRowStatus] = [:]
            for p in due {
                statuses[p] = GitDetect.rowStatus(projectPath: p)
            }
            let scanned = statuses
            let lists = Self.scanWorktrees(repos)
            await MainActor.run {
                self.rowScanInFlight = false
                let at = Date()
                var result = self.rowStatuses
                for (p, status) in scanned where self.rowPaths.contains(p) {
                    result[p] = status
                    self.rowScannedAt[p] = at
                }
                if result != self.rowStatuses { self.rowStatuses = result }
                if lists != self.worktrees { self.worktrees = lists }
            }
        }
    }
}
