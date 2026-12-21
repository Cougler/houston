import HoustonChatUI
import HoustonChatEngine
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Git actions Houston runs ITSELF (2026-10-23): commit, push, pull and
/// merge into the default branch — the four things a user who doesn't
/// speak git needs, phrased in words (`GitQuickActions.swift`) and run
/// directly so the result lands in the card, not a terminal. Everything
/// else stays in the branch menu's command catalog (typed into the
/// terminal). Blocks — call off the main thread.
enum GitActions {
    struct Outcome: Equatable {
        let ok: Bool
        let output: String
    }

    static func run(_ args: [String], in path: String) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path] + args
        // Never block on an editor or a credential prompt: a push that
        // needs a password fails fast with the reason instead of hanging.
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_EDITOR"] = "true"
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch {
            return Outcome(ok: false, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Outcome(ok: process.terminationStatus == 0, output: output)
    }

    /// Paths with uncommitted changes (staged, unstaged, untracked).
    static func changedFiles(in path: String) -> [String] {
        let status = run(["status", "--porcelain", "-uall"], in: path)
        guard status.ok else { return [] }
        return status.output.split(separator: "\n").compactMap { line in
            guard line.count > 3 else { return nil }
            var file = String(line.dropFirst(3))
            if let arrow = file.range(of: " -> ") { file = String(file[arrow.upperBound...]) }
            return file
        }
    }

    static func currentBranch(in path: String) -> String? {
        let out = run(["branch", "--show-current"], in: path)
        return out.ok && !out.output.isEmpty ? out.output : nil
    }

    static func hasRemote(in path: String) -> Bool {
        let out = run(["remote"], in: path)
        return out.ok && !out.output.isEmpty
    }

    /// The branch work merges into: origin's HEAD when known, else main
    /// or master if either exists locally.
    static func defaultBranch(in path: String) -> String? {
        let head = run(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: path)
        if head.ok, let name = head.output.split(separator: "/").last { return String(name) }
        for candidate in ["main", "master"]
        where run(["rev-parse", "-q", "--verify", "refs/heads/" + candidate], in: path).ok {
            return candidate
        }
        return nil
    }

    /// Stage everything and commit.
    static func commitAll(in path: String, message: String) -> Outcome {
        let add = run(["add", "-A"], in: path)
        guard add.ok else { return add }
        return run(["commit", "-m", message], in: path)
    }

    /// Push the current branch; a branch with no upstream yet gets one.
    static func push(in path: String) -> Outcome {
        guard let branch = currentBranch(in: path) else {
            return Outcome(ok: false, output: "Not on a branch.")
        }
        // A plain push only when the upstream IS this branch's remote
        // copy. A branch made from origin/main tracks origin/main, and a
        // plain push there is refused (or would push to main).
        let upstream = run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], in: path)
        if upstream.ok, upstream.output.hasSuffix("/" + branch) { return run(["push"], in: path) }
        return run(["push", "-u", "origin", branch], in: path)
    }

    /// Fast-forward only: a pull that would need a merge fails with the
    /// reason instead of leaving the checkout mid-merge.
    static func pull(in path: String) -> Outcome {
        run(["pull", "--ff-only"], in: path)
    }

    enum MergeResult: Equatable {
        case merged(into: String)
        /// Conflicts: the merge was aborted and the checkout is back on
        /// its branch, untouched.
        case conflicts(with: String)
        case failed(String)
    }

    /// Bring the current branch's commits into the default branch, then
    /// come back — the user stays where they were. Needs a clean tree.
    static func mergeIntoDefault(in path: String) -> MergeResult {
        guard let branch = currentBranch(in: path) else { return .failed("Not on a branch.") }
        guard let target = defaultBranch(in: path) else {
            return .failed("No main branch to merge into.")
        }
        guard branch != target else { return .failed("Already on \(target).") }
        guard changedFiles(in: path).isEmpty else {
            return .failed("Commit or stash the uncommitted changes first.")
        }
        let out = run(["switch", target], in: path)
        guard out.ok else { return .failed(out.output) }
        let merge = run(["merge", "--no-edit", branch], in: path)
        if !merge.ok {
            if run(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: path).ok {
                _ = run(["merge", "--abort"], in: path)
                _ = run(["switch", branch], in: path)
                return .conflicts(with: target)
            }
            _ = run(["switch", branch], in: path)
            return .failed(merge.output)
        }
        _ = run(["switch", branch], in: path)
        return .merged(into: target)
    }

    // MARK: - Branch page actions (2026-12-15)

    /// Commit ONE file's changes (new, edited or deleted), leaving every
    /// other change in the working tree alone.
    static func commitFile(_ file: String, in path: String, message: String) -> Outcome {
        let add = run(["add", "-A", "--", file], in: path)
        guard add.ok else { return add }
        return run(["commit", "-m", message, "--", file], in: path)
    }

    /// Throw away one file's uncommitted changes: back to the last
    /// commit, or gone when git never knew it.
    static func discard(_ file: String, in path: String) -> Outcome {
        let tracked = run(["ls-files", "--error-unmatch", "--", file], in: path).ok
            || run(["cat-file", "-e", "HEAD:" + file], in: path).ok
        if tracked {
            return run(["restore", "--staged", "--worktree", "--source=HEAD", "--", file], in: path)
        }
        return run(["clean", "-f", "--", file], in: path)
    }

    /// Put every uncommitted change (new files too) aside.
    static func stash(in path: String) -> Outcome {
        run(["stash", "push", "--include-untracked", "-m", "Stashed from Houston"], in: path)
    }

    /// Bring the most recent stash back.
    static func restoreStash(in path: String) -> Outcome {
        run(["stash", "pop"], in: path)
    }

    static func stashCount(in path: String) -> Int {
        let out = run(["stash", "list"], in: path)
        guard out.ok, !out.output.isEmpty else { return 0 }
        return out.output.split(separator: "\n").count
    }

    /// Check a branch out in the repo's main folder.
    static func switchTo(_ branch: String, in path: String) -> Outcome {
        run(["switch", branch], in: path)
    }

    /// Delete a branch. `force` deletes even when its work isn't merged.
    static func deleteBranch(_ branch: String, in path: String, force: Bool) -> Outcome {
        run(["branch", force ? "-D" : "-d", branch], in: path)
    }

    /// Merge `branch` into whatever `path` has checked out (the default
    /// branch, on the branch page). Conflicts abort, leaving it as it was.
    static func mergeBranch(_ branch: String, in path: String) -> MergeResult {
        guard let target = currentBranch(in: path) else { return .failed("Not on a branch.") }
        let merge = run(["merge", "--no-edit", branch], in: path)
        if merge.ok { return .merged(into: target) }
        if run(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: path).ok {
            _ = run(["merge", "--abort"], in: path)
            return .conflicts(with: target)
        }
        return .failed(merge.output)
    }

    /// The release after the newest `vX.Y.Z` tag, patch bumped.
    static func nextReleaseVersion(in path: String) -> String {
        // GitHub's tags first: a release tags on GitHub, so the local
        // list lags until the next fetch.
        var names = run(["ls-remote", "--tags", "--refs", "origin", "v*"], in: path).output
            .split(separator: "\n").compactMap { $0.split(separator: "/").last }
        names += run(["tag", "--list", "v*"], in: path).output.split(separator: "\n")
        let versions = names.compactMap { name -> [Int]? in
            let parts = name.dropFirst().split(separator: ".").compactMap { Int($0) }
            return name.hasPrefix("v") && parts.count == 3 ? parts : nil
        }
        guard var latest = versions.max(by: { $0.lexicographicallyPrecedes($1) }) else {
            return "1.0.0"
        }
        latest[2] += 1
        return latest.map(String.init).joined(separator: ".")
    }

    /// Undo the last commit; its changes come back as uncommitted work.
    static func undoLastCommit(in path: String) -> Outcome {
        run(["reset", "--soft", "HEAD~1"], in: path)
    }

    /// A commit subject for ONE file's change, from its diff.
    static func suggestFileMessage(_ file: String, status: String, in path: String) async -> String {
        let name = (file as NSString).lastPathComponent
        let fallback: String = switch status {
        case "new": "Add " + name
        case "deleted": "Remove " + name
        default: "Update " + name
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.availability == .available {
            var diff = run(["diff", "HEAD", "--", file], in: path).output
            if diff.isEmpty, status == "new",
               let text = try? String(contentsOfFile: path + "/" + file, encoding: .utf8) {
                diff = "New file:\n" + text
            }
            guard !diff.isEmpty else { return fallback }
            let session = LanguageModelSession(instructions: """
            Write ONE git commit subject line describing what this change \
            does. Imperative mood, at most 65 characters, no trailing \
            period, no quotes, no file names unless needed, no preamble.
            """)
            let prompt = "File: \(file)\n\n" + String(diff.prefix(3000))
            if let response = try? await session.respond(to: prompt) {
                let line = response.content
                    .split(separator: "\n").first.map(String.init)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"'`.`")) ?? ""
                if line.count >= 6, line.count <= 90 { return line }
            }
        }
        #endif
        return fallback
    }

    /// A one-line commit subject for the working tree's changes: the
    /// on-device model from the diff stat and what the chat was asked
    /// (macOS 26); otherwise the prompt itself, trimmed to a subject, or
    /// the file names.
    static func suggestCommitMessage(in path: String, hint: String?) async -> String {
        let files = changedFiles(in: path)
        let stat = run(["diff", "HEAD", "--stat", "--stat-width=80"], in: path).output
        let fallback = fallbackSubject(hint: hint, files: files)
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.availability == .available {
            let session = LanguageModelSession(instructions: """
            Write ONE git commit subject line for the changes described. \
            Imperative mood, at most 65 characters, no trailing period, no \
            quotes, no preamble — only the line itself.
            """)
            var prompt = "Files changed:\n" + files.prefix(30).joined(separator: "\n")
            if !stat.isEmpty { prompt += "\n\nDiff stat:\n" + String(stat.prefix(1500)) }
            if let hint, !hint.isEmpty {
                prompt += "\n\nThe change was asked for as: " + String(hint.prefix(400))
            }
            if let response = try? await session.respond(to: prompt) {
                let line = response.content
                    .split(separator: "\n").first.map(String.init)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"'`.`")) ?? ""
                if line.count >= 6, line.count <= 90 { return line }
            }
        }
        #endif
        return fallback
    }

    static func fallbackSubject(hint: String?, files: [String]) -> String {
        if let hint {
            let line = ChatArchive.condense(hint)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
            if line.count >= 6 {
                let clipped = line.count > 65 ? String(line.prefix(64)).trimmingCharacters(in: .whitespaces) + "…" : line
                return clipped.prefix(1).uppercased() + clipped.dropFirst()
            }
        }
        let names = files.prefix(3).map { ($0 as NSString).lastPathComponent }
        if names.isEmpty { return "Update project" }
        let rest = files.count - names.count
        return "Update " + names.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }
}
