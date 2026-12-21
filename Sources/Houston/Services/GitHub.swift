import HoustonChatUI
import HoustonChatEngine
import Combine
import Foundation

/// A project's GitHub repository, read from `origin`.
struct GitHubRepo: Hashable {
    let owner: String
    let name: String

    var slug: String { owner + "/" + name }
    var url: String { "https://github.com/" + slug }

    /// `git@github.com:o/r.git`, `https://github.com/o/r`, `ssh://git@github.com/o/r.git`.
    static func parse(remote: String) -> GitHubRepo? {
        var s = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = s.range(of: "github.com") else { return nil }
        s = String(s[host.upperBound...])
        guard let first = s.first, first == ":" || first == "/" else { return nil }
        s.removeFirst()
        if s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let parts = s.split(separator: "/").map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return GitHubRepo(owner: parts[0], name: parts[1])
    }

    /// Blocks (runs git) — call off the main thread.
    nonisolated static func detect(in path: String) -> GitHubRepo? {
        let out = GitActions.run(["config", "--get", "remote.origin.url"], in: path)
        guard out.ok else { return nil }
        return parse(remote: out.output)
    }
}

/// The `gh` calls behind the sidebar's branch rows. Every call blocks on
/// the CLI, off-main only. `gh` uses the user's keyring login and the same
/// scrubbed environment + shell PATH as the chat spawns.
enum GitHubAPI {
    struct Failure: Error, Equatable {
        let message: String
        let isGHMissing: Bool
    }


    // MARK: process

    /// Every pull request of the repo by head branch — open, merged and
    /// closed, the 100 most recently updated — with review decision and
    /// the head's check rollup, in one GraphQL request (the REST listing
    /// carries neither). Feeds the sidebar's branch rows.
    static func pulls(_ repo: GitHubRepo) -> Result<[BranchPull], Failure> {
        // `viewer` + each PR's author say which are the user's own
        // (`BranchPull.mine`). The `viewerDidAuthor` family of fields is
        // NOT usable here: across 100 PRs it times out on a busy repo
        // (ghostty-org/ghostty, measured), and the listing fails whole.
        let query = "query($owner:String!,$name:String!){viewer{login} repository(owner:$owner,name:$name){"
            + "pullRequests(first:100,orderBy:{field:UPDATED_AT,direction:DESC}){nodes{"
            + "number title url state isDraft headRefName reviewDecision mergedAt updatedAt "
            + "author{login} "
            + "commits(last:1){nodes{commit{statusCheckRollup{state}}}}}}}}"
        return gh([
            "api", "graphql", "-f", "query=" + query,
            "-f", "owner=" + repo.owner, "-f", "name=" + repo.name,
        ]).flatMap { data in
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = root["data"] as? [String: Any],
                  let repository = payload["repository"] as? [String: Any],
                  let nodes = (repository["pullRequests"] as? [String: Any])?["nodes"] as? [[String: Any]]
            else {
                return .failure(Failure(message: "Unexpected reply from GitHub.", isGHMissing: false))
            }
            let viewer = (payload["viewer"] as? [String: Any])?["login"] as? String
            return .success(nodes.compactMap { node in
                guard var pull = BranchPull.from(node) else { return nil }
                let author = (node["author"] as? [String: Any])?["login"] as? String
                pull.mine = viewer != nil && author == viewer
                return pull
            })
        }
    }

    /// Whether the signed-in user opened the pull request, is assigned
    /// to it, was asked to review it, reviewed it or joined the
    /// conversation. Asked one PR at a time: the same fields across the
    /// 100-PR listing exceed GitHub's query limits on a busy repo.
    /// False when GitHub can't be asked.
    static func involvesViewer(_ repo: GitHubRepo, number: Int) -> Bool {
        let query = "query($owner:String!,$name:String!,$number:Int!){"
            + "repository(owner:$owner,name:$name){pullRequest(number:$number){"
            + "viewerDidAuthor viewerLatestReview{id} viewerLatestReviewRequest{id} "
            + "assignees(first:20){nodes{isViewer}} participants(first:100){nodes{isViewer}}}}}"
        let reply = gh([
            "api", "graphql", "-f", "query=" + query,
            "-f", "owner=" + repo.owner, "-f", "name=" + repo.name,
            "-F", "number=" + String(number),
        ])
        guard case let .success(data) = reply,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let repository = (root["data"] as? [String: Any])?["repository"] as? [String: Any],
              let pull = repository["pullRequest"] as? [String: Any]
        else { return false }
        if pull["viewerDidAuthor"] as? Bool == true { return true }
        // Both are null unless the viewer has one.
        if pull["viewerLatestReview"] is [String: Any]
            || pull["viewerLatestReviewRequest"] is [String: Any] { return true }
        return ["assignees", "participants"].contains { key in
            let users = (pull[key] as? [String: Any])?["nodes"] as? [[String: Any]]
            return users?.contains { $0["isViewer"] as? Bool == true } == true
        }
    }

    private static func gh(_ arguments: [String]) -> Result<Data, Failure> {
        guard let gh = AgentTransport.resolveBinary("gh") else {
            return .failure(Failure(message: "The GitHub CLI (gh) isn't installed.", isGHMissing: true))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = arguments
        var env = AgentTransport.spawnEnvironment()
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch {
            return .failure(Failure(message: error.localizedDescription, isGHMissing: true))
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            // gh exits 4 when there's no login.
            let notLoggedIn = process.terminationStatus == 4
                || errText.localizedCaseInsensitiveContains("not logged")
                || errText.localizedCaseInsensitiveContains("gh auth login")
            let message = errText.isEmpty ? "gh exited with status \(process.terminationStatus)." : errText
            return .failure(Failure(message: message, isGHMissing: notLoggedIn))
        }
        return .success(data)
    }

}
