import HoustonChatUI
import HoustonChatEngine
import Foundation

/// Identifies the running top-level `claude` CLI processes and resolves each
/// one's active JSONL transcript to compute live context size + percentage.
enum ProcessDetect {

    private static let defaultContextWindow = 200_000
    private static let sessionMatchToleranceMs: Int64 = 30_000

    private static let homeDir: String = NSHomeDirectory()
    private static var projectsRoot: String { homeDir + "/.claude/projects" }
    private static var sessionsRoot: String { homeDir + "/.claude/sessions" }

    // MARK: - public

    /// All top-level (non-child) claude sessions, sorted hottest first.
    static func snapshot() -> [ActiveSession] {
        let procs = ProcScan.table(withStartTimes: true)
        let claudes = topLevelClaudes(in: procs)

        var sessions: [ActiveSession] = []
        sessions.reserveCapacity(claudes.count)

        for p in claudes {
            let sessionFile = readSessionFile(pid: p.pid)
            guard let cwd = sessionFile?.cwd ?? ProcScan.cwd(ofPid: p.pid) else { continue }
            let startMs = p.lstart.flatMap(ProcScan.startMs(fromLstart:))
            let jsonl = findJsonl(sessionFile: sessionFile, cwd: cwd, startMs: startMs)
            // No usage read here: nothing consumes this pipeline's context
            // size any more (the status bar uses the statusline feed, chats
            // their own stream), and tail-reading up to 256KB of every
            // transcript every 2s was pure waste. Activity = the file's mtime.
            sessions.append(
                ActiveSession(
                    id: p.pid,
                    cwd: cwd,
                    contextSize: 0,
                    contextWindow: defaultContextWindow,
                    lastActivityMs: jsonl.flatMap { fileMtimeMs(path: $0) },
                    isHoustonOwned: ProcScan.isDescendant(
                        p.pid, of: ProcessInfo.processInfo.processIdentifier, in: procs
                    ),
                    sessionId: jsonl.map {
                        (($0 as NSString).lastPathComponent as NSString).deletingPathExtension
                    } ?? sessionFile?.sessionId,
                    transcriptPath: jsonl
                )
            )
        }

        return sessions.sorted { a, b in
            (a.lastActivityMs ?? 0) > (b.lastActivityMs ?? 0)
        }
    }

    // MARK: - claude processes

    private static func isClaudeCmd(_ cmd: String) -> Bool {
        let exe = cmd.split(separator: " ").first.map(String.init) ?? cmd
        return (exe as NSString).lastPathComponent == "claude"
    }

    private static func topLevelClaudes(in procs: [Int32: ProcScan.Proc]) -> [ProcScan.Proc] {
        procs.values.filter { p in
            guard isClaudeCmd(p.command) else { return false }
            guard let parent = procs[p.ppid] else { return true }
            return !isClaudeCmd(parent.command)
        }
    }

    // MARK: - session files

    private struct SessionFile {
        let sessionId: String
        let cwd: String
    }

    private static func readSessionFile(pid: Int32) -> SessionFile? {
        let path = "\(sessionsRoot)/\(pid).json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionId = obj["sessionId"] as? String,
              let cwd = obj["cwd"] as? String else {
            return nil
        }
        return SessionFile(sessionId: sessionId, cwd: cwd)
    }

    // MARK: - JSONL matching

    private struct JsonlCandidate {
        let path: String
        let sessionId: String
        let mtimeMs: Int64
        let birthMs: Int64?
    }

    private static func findJsonl(
        sessionFile: SessionFile?,
        cwd: String,
        startMs: Int64?
    ) -> String? {
        let dirName = cwd.replacingOccurrences(of: "/", with: "-")
        let dirPath = "\(projectsRoot)/\(dirName)"
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dirPath) else { return nil }

        var candidates: [JsonlCandidate] = []
        for entry in entries where entry.hasSuffix(".jsonl") {
            let full = (dirPath as NSString).appendingPathComponent(entry)
            guard let mtime = fileMtimeMs(path: full) else { continue }
            candidates.append(
                JsonlCandidate(
                    path: full,
                    sessionId: (entry as NSString).deletingPathExtension,
                    mtimeMs: mtime,
                    birthMs: fileBirthMs(path: full)
                )
            )
        }
        guard let latest = candidates.max(by: { $0.mtimeMs < $1.mtimeMs }) else { return nil }

        // Preferred: latest-mtime JSONL that's been touched during this PID's lifetime.
        if let startMs, latest.mtimeMs >= startMs { return latest.path }

        // Fallback: session-file's sessionId points at a known JSONL.
        if let sessionFile,
           let match = candidates.first(where: { $0.sessionId == sessionFile.sessionId }) {
            return match.path
        }

        // Last resort: birth-time correlation with the PID's start.
        guard let startMs else { return nil }
        var bestPath: String?
        var bestDelta: Int64 = .max
        for c in candidates {
            guard let birth = c.birthMs else { continue }
            let delta = abs(birth - startMs)
            if delta < bestDelta {
                bestDelta = delta
                bestPath = c.path
            }
        }
        return bestDelta <= sessionMatchToleranceMs ? bestPath : nil
    }


    // MARK: - file attributes

    private static func fileMtimeMs(path: String) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let m = attrs[FileAttributeKey.modificationDate] as? Date else { return nil }
        return Int64(m.timeIntervalSince1970 * 1000)
    }

    private static func fileBirthMs(path: String) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let b = attrs[FileAttributeKey.creationDate] as? Date else { return nil }
        return Int64(b.timeIntervalSince1970 * 1000)
    }
}
