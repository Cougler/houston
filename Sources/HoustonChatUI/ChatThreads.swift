import HoustonChatEngine
import AppKit
import SwiftUI

/// Inline chat threads (2026-09-19): ask about ONE paragraph of a reply
/// without losing your place in it, Slack-style. A thread turn is a normal
/// turn into the SAME session, prefixed with a marker quoting the anchored
/// paragraph — the model sees what's referenced, the transcript keeps the
/// exchange on disk (no sidecar), and the UI routes marker-prefixed
/// exchanges into the thread panel instead of the main flow. Same pattern
/// as the handoff prefix-collapse: sent to the model, filtered from view.
public enum ChatThread {
    public static let markerPrefix = "[Re: \""
    private static let markerClose = "\"]"

    /// Marker-safe form of any quoted text: one line, double quotes
    /// swapped for singles, so the marker's `"]` terminator parses
    /// unambiguously — also the form containment matching runs in.
    public static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// The anchor key for a quote (a whole paragraph, or any selected
    /// run of text): normalized and capped at 90 chars.
    public static func anchorKey(for text: String) -> String {
        let key = normalize(text)
        return key.count > 90 ? String(key.prefix(90)) : key
    }

    /// Containment-matching form: the captured selection is RENDERED
    /// prose, but block text is markdown SOURCE — bold markers, code
    /// backticks, and link targets must come off both sides or a styled
    /// paragraph never matches its own selection. Singles (*, _) are
    /// left alone: mid-word underscores are real text, and a missed
    /// italic match only costs a pill.
    public static func matchable(_ text: String) -> String {
        var out = normalize(text)
        // [label](url) → label. Compiled once; most text has no link.
        while out.contains("]("),
              let match = linkPattern.firstMatch(
                  in: out, range: NSRange(out.startIndex..., in: out)
              ),
              let range = Range(match.range, in: out) {
            let link = String(out[range])
            let label = link
                .drop(while: { $0 == "[" })
                .prefix(while: { $0 != "]" })
            out.replaceSubrange(range, with: label)
        }
        for token in ["**", "__", "`", "~~", "###", "##", "#"] where out.contains(token) {
            out = out.replacingOccurrences(of: token, with: "")
        }
        return out
    }

    private static let linkPattern =
        try! NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]*\)"#)

    /// Where a quote sits in a paragraph's markdown SOURCE, so the
    /// paragraph can be split around it and the reply chip drawn under
    /// the quoted words themselves. The anchor is normalized rendered
    /// text (quotes flattened to singles, whitespace collapsed, styling
    /// stripped), so the match is tolerant: any run of whitespace, either
    /// quote glyph, and markdown tokens (`**`, `__`, backticks, `~~`,
    /// link brackets/targets) allowed between characters. nil when the
    /// quote can't be located (a stale anchor, or one that crossed a
    /// block boundary) — the caller falls back to a paragraph chip.
    public static func rawRange(of anchor: String, in text: String) -> Range<String.Index>? {
        let needle = normalize(anchor)
        guard !needle.isEmpty else { return nil }
        let between = #"(?:\*\*|__|`|~~|\[|\]\([^)]*\))*"#
        var pieces: [String] = []
        var lastWasSpace = false
        for ch in needle {
            if ch.isWhitespace {
                if !lastWasSpace { pieces.append(#"\s+"#) }
                lastWasSpace = true
                continue
            }
            lastWasSpace = false
            if ch == "'" {
                pieces.append(#"["'‘’“”]"#)
            } else {
                pieces.append(NSRegularExpression.escapedPattern(for: String(ch)))
            }
        }
        let pattern = pieces.joined(separator: between)
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: whole) else { return nil }
        return Range(match.range, in: text)
    }

    /// The paragraph a quote lives in — anchors from arbitrary selections
    /// hang their reply chips off whichever assistant paragraph CONTAINS
    /// the quote. nil when no paragraph matches (a stale quote, or a
    /// selection that spanned blocks).
    public static func blockKey(
        containing anchor: String, in messages: [ChatMessage]
    ) -> String? {
        let needle = matchable(anchor)
        guard !needle.isEmpty else { return nil }
        for message in messages where message.role == .assistant {
            for block in message.blocks {
                if case let .text(text) = block,
                   matchable(text).contains(needle) {
                    return anchorKey(for: text)
                }
            }
        }
        return nil
    }

    /// Reply chips per paragraph: each anchor's count attached to the
    /// block key of the paragraph containing it, sorted for stable order.
    public static func blockThreads(
        counts: [String: Int], in messages: [ChatMessage]
    ) -> [String: [(anchor: String, count: Int)]] {
        guard !counts.isEmpty else { return [:] }
        // Each paragraph's matchable form ONCE (it was recomputed per
        // anchor per paragraph: regex + nine string passes each), built
        // lazily so the common case stops at the first containing block.
        var paragraphs: [(text: String, matchable: String?)] = []
        for message in messages where message.role == .assistant {
            for block in message.blocks {
                if case let .text(text) = block { paragraphs.append((text, nil)) }
            }
        }
        var out: [String: [(anchor: String, count: Int)]] = [:]
        for (anchor, count) in counts {
            let needle = matchable(anchor)
            guard !needle.isEmpty else { continue }
            var key: String?
            for index in paragraphs.indices {
                let form = paragraphs[index].matchable ?? matchable(paragraphs[index].text)
                paragraphs[index].matchable = form
                if form.contains(needle) {
                    key = anchorKey(for: paragraphs[index].text)
                    break
                }
            }
            guard let key else { continue }
            out[key, default: []].append((anchor, count))
        }
        for key in out.keys {
            out[key]?.sort { $0.anchor < $1.anchor }
        }
        return out
    }

    /// The window's current text selection. SwiftUI's selectable Text is
    /// backed by an AppKit text layer — when that layer is the first
    /// responder, its selected range is readable DIRECTLY, which is the
    /// reliable path. The pasteboard round-trip below stays as fallback.
    @MainActor
    public static func capturedSelection() -> String? {
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
            let range = textView.selectedRange()
            if range.length > 0,
               range.location + range.length <= (textView.string as NSString).length {
                let text = (textView.string as NSString).substring(with: range)
                if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    return text
                }
            }
        }
        return pasteboardCapturedSelection()
    }

    /// Fallback capture without disturbing the user's clipboard:
    /// deep-copy the pasteboard, drive the focused responder's copy:,
    /// read the result, put the original back.
    @MainActor
    private static func pasteboardCapturedSelection() -> String? {
        let pasteboard = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
        let before = pasteboard.changeCount
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        // changeCount unmoved = nothing had a selection to copy.
        guard pasteboard.changeCount != before else { return nil }
        let text = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        if !saved.isEmpty { pasteboard.writeObjects(saved) }
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return text
    }

    public static func compose(anchor: String, question: String) -> String {
        markerPrefix + anchor + markerClose + " " + question
    }

    /// The anchor a thread turn references — nil for normal messages.
    public static func anchor(ofUserText text: String) -> String? {
        guard text.hasPrefix(markerPrefix),
              let close = text.range(of: markerClose) else { return nil }
        let start = text.index(text.startIndex, offsetBy: markerPrefix.count)
        guard start <= close.lowerBound else { return nil }
        return String(text[start..<close.lowerBound])
    }

    /// The question after the marker.
    public static func question(ofUserText text: String) -> String? {
        guard anchor(ofUserText: text) != nil,
              let close = text.range(of: markerClose) else { return nil }
        return String(text[close.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func anchor(of message: ChatMessage) -> String? {
        guard message.role == .user else { return nil }
        for block in message.blocks {
            if case let .text(text) = block { return anchor(ofUserText: text) }
        }
        return nil
    }

    /// The main transcript without thread exchanges: each marker-prefixed
    /// user message and the assistant reply that follows it drop out.
    public static func strippingExchanges(_ messages: [ChatMessage]) -> [ChatMessage] {
        var out: [ChatMessage] = []
        var skippingReply = false
        for message in messages {
            if anchor(of: message) != nil {
                skippingReply = true
                continue
            }
            if skippingReply {
                if message.role == .assistant { continue }
                skippingReply = false
            }
            out.append(message)
        }
        return out
    }

    /// One anchor's exchanges, marker stripped from the questions.
    public static func exchanges(
        in messages: [ChatMessage], anchor target: String
    ) -> [ChatMessage] {
        var out: [ChatMessage] = []
        var collecting = false
        for message in messages {
            if let found = anchor(of: message) {
                collecting = found == target
                if collecting, let text = firstText(message),
                   let question = question(ofUserText: text) {
                    out.append(ChatMessage(
                        id: message.id, role: .user, blocks: [.text(question)]
                    ))
                }
                continue
            }
            if collecting, message.role == .assistant {
                out.append(message)
                continue
            }
            collecting = false
        }
        return out
    }

    /// Reply counts per anchor — the transcript chips.
    public static func counts(in messages: [ChatMessage]) -> [String: Int] {
        var out: [String: Int] = [:]
        for message in messages {
            if let anchor = anchor(of: message) {
                out[anchor, default: 0] += 1
            }
        }
        return out
    }

    private static func firstText(_ message: ChatMessage) -> String? {
        for block in message.blocks {
            if case let .text(text) = block { return text }
        }
        return nil
    }
}
/// Everything the thread panel needs to stand alone — carried in the
/// RightPanel case so the panel keeps working even if the chat behind it
/// navigates away (the session hub can resume the file regardless).
public struct ChatThreadTarget: Equatable, Hashable {
    public let project: String
    public let file: String
    public let harnessRaw: String
    public let anchor: String
    /// Terminal threads (`TerminalThreadStore`): the pane session this
    /// thread forks from — `file` is the fork's transcript, which may not
    /// exist until the first send. nil for a chat thread.
    public var forkOf: String? = nil
    /// The pane's model (provider id + display name), so the fork answers
    /// on what the terminal runs rather than the chat default.
    public var modelArg: String? = nil
    public var modelLabel: String? = nil
    /// History threads: a NEW session in the project (nothing to fork),
    /// started at `file`'s id. The anchor names the history item.
    public var fresh = false

    public var isTerminalThread: Bool { forkOf != nil }
    /// No main conversation behind it: the panel is the whole chat, so
    /// it shows permission cards and boots its session on open.
    public var standalone: Bool { forkOf != nil || fresh }
    public var preferredModel: ChatModelChoice? {
        modelArg.map { ChatModelChoice(label: modelLabel ?? $0, harness: .claude, arg: $0) }
    }

    public var harness: ChatHarness { ChatHarness(rawValue: harnessRaw) ?? .claude }
    public var ref: ChatSessionRef {
        ChatSessionRef(
            harness: harness, filePath: file, title: "", modified: .distantPast
        )
    }

    public init(project: String, file: String, harnessRaw: String, anchor: String, forkOf: String? = nil, modelArg: String? = nil, modelLabel: String? = nil, fresh: Bool = false) {
        self.project = project
        self.file = file
        self.harnessRaw = harnessRaw
        self.anchor = anchor
        self.forkOf = forkOf
        self.modelArg = modelArg
        self.modelLabel = modelLabel
        self.fresh = fresh
    }
}
