import Foundation

/// Claude Code transcript usage: the context footprint of a session read
/// from its JSONL tail, and the context window a model id implies.
public enum ClaudeUsage {
    private static let defaultContextWindow = 200_000
    private static let opus1mContextWindow = 1_000_000
    /// Transcripts grow to tens of MB, but usage lives in the last
    /// assistant message — so read only this much of the tail, falling
    /// back to the whole file in the rare miss.
    private static let usageTailBytes = 262_144

    // MARK: - usage parsing

    public struct UsageSummary: Sendable {
        public var input: Int = 0
        public var cacheRead: Int = 0
        public var cacheCreate: Int = 0
        public var output: Int = 0
        public var model: String? = nil
        public var timestampMs: Int64? = nil

        public var contextTokens: Int { input + cacheRead + cacheCreate + output }

        public init(input: Int = 0, cacheRead: Int = 0, cacheCreate: Int = 0, output: Int = 0, model: String? = nil, timestampMs: Int64? = nil) {
            self.input = input
            self.cacheRead = cacheRead
            self.cacheCreate = cacheCreate
            self.output = output
            self.model = model
            self.timestampMs = timestampMs
        }
    }

    public static func readUsage(jsonlPath: String) -> UsageSummary {
        guard let tail = tail(ofFile: jsonlPath, maxBytes: usageTailBytes) else {
            return UsageSummary()
        }
        var lines = tail.data.split(separator: UInt8(ascii: "\n"))
        // A mid-file start lands inside a line; the fragment can't parse.
        if !tail.isWholeFile, !lines.isEmpty { lines.removeFirst() }
        if let found = latestUsage(in: lines) { return found }

        // Tail carried no usage (giant trailing tool result, etc.) — pay for
        // the full read rather than report 0 context.
        if !tail.isWholeFile,
           let all = try? Data(contentsOf: URL(fileURLWithPath: jsonlPath)) {
            return latestUsage(in: all.split(separator: UInt8(ascii: "\n"))) ?? UsageSummary()
        }
        return UsageSummary()
    }

    /// Scans bottom-up — usage almost always lives in the last assistant
    /// message, so this usually parses one line and stops.
    private static func latestUsage(in lines: [Data]) -> UsageSummary? {
        for line in lines.reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let message = obj["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else {
                continue
            }
            var s = UsageSummary()
            s.input = (usage["input_tokens"] as? Int) ?? 0
            s.cacheRead = (usage["cache_read_input_tokens"] as? Int) ?? 0
            s.cacheCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
            s.output = (usage["output_tokens"] as? Int) ?? 0
            s.model = message["model"] as? String
            if let ts = obj["timestamp"] as? String {
                s.timestampMs = parseISO8601(ts)
            }
            return s
        }
        return nil
    }

    private static func tail(
        ofFile path: String,
        maxBytes: Int
    ) -> (data: Data, isWholeFile: Bool)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let isWholeFile = size <= UInt64(maxBytes)
        do {
            try handle.seek(toOffset: isWholeFile ? 0 : size - UInt64(maxBytes))
            guard let data = try handle.readToEnd() else { return nil }
            return (data, isWholeFile)
        } catch {
            return nil
        }
    }

    // ISO8601DateFormatter is documented thread-safe but (unlike DateFormatter)
    // not marked Sendable in the SDK; `unsafe` only silences that check.
    private nonisolated(unsafe) static let isoFractional: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt
    }()
    private nonisolated(unsafe) static let isoPlain: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt
    }()

    private static func parseISO8601(_ s: String) -> Int64? {
        guard let d = isoFractional.date(from: s) ?? isoPlain.date(from: s) else { return nil }
        return Int64(d.timeIntervalSince1970 * 1000)
    }

    // MARK: - context window

    /// The current model families all ship a 1M context window; the 200k models
    /// are the older generations plus Haiku. The transcript only records the
    /// bare model id (e.g. "claude-opus-5") — the harness's "[1m]" suffix is NOT
    /// persisted in the JSONL or the session file, so we can't key off it.
    ///
    /// This is deliberately an allowlist of the *small*-window models with 1M as
    /// the default, so a newly released model reads correctly without a code
    /// change. The 200k set is effectively closed: everything current except
    /// Haiku is 1M.
    private static let smallWindowPatterns = [
        "haiku",                    // Haiku 4.5 and earlier — 200k
        "opus-4-[0-5]", "opus-3",   // Opus 4.5 and earlier
        "sonnet-4-[0-5]", "sonnet-3",
        "claude-2",
    ]

    public static func contextWindow(for model: String?) -> Int {
        guard let model else { return defaultContextWindow }
        for p in smallWindowPatterns {
            if model.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil {
                return defaultContextWindow
            }
        }
        return opus1mContextWindow
    }
}
