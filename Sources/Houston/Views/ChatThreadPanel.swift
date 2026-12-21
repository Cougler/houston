import SwiftUI

/// Inline chat threads (2026-09-19): ask about ONE paragraph of a reply
/// without losing your place in it, Slack-style. A thread turn is a normal
/// turn into the SAME session, prefixed with a marker quoting the anchored
/// paragraph — the model sees what's referenced, the transcript keeps the
/// exchange on disk (no sidecar), and the UI routes marker-prefixed
/// exchanges into the thread panel instead of the main flow. Same pattern
/// as the handoff prefix-collapse: sent to the model, filtered from view.
enum ChatThread {
    static let markerPrefix = "[Re: \""
    private static let markerClose = "\"]"

    /// Marker-safe form of any quoted text: one line, double quotes
    /// swapped for singles, so the marker's `"]` terminator parses
    /// unambiguously — also the form containment matching runs in.
    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// The anchor key for a quote (a whole paragraph, or any selected
    /// run of text): normalized and capped at 90 chars.
    static func anchorKey(for text: String) -> String {
        let key = normalize(text)
        return key.count > 90 ? String(key.prefix(90)) : key
    }

    /// Containment-matching form: the captured selection is RENDERED
    /// prose, but block text is markdown SOURCE — bold markers, code
    /// backticks, and link targets must come off both sides or a styled
    /// paragraph never matches its own selection. Singles (*, _) are
    /// left alone: mid-word underscores are real text, and a missed
    /// italic match only costs a pill.
    static func matchable(_ text: String) -> String {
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
    static func rawRange(of anchor: String, in text: String) -> Range<String.Index>? {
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
    static func blockKey(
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
    static func blockThreads(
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
    static func capturedSelection() -> String? {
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

    static func compose(anchor: String, question: String) -> String {
        markerPrefix + anchor + markerClose + " " + question
    }

    /// The anchor a thread turn references — nil for normal messages.
    static func anchor(ofUserText text: String) -> String? {
        guard text.hasPrefix(markerPrefix),
              let close = text.range(of: markerClose) else { return nil }
        let start = text.index(text.startIndex, offsetBy: markerPrefix.count)
        guard start <= close.lowerBound else { return nil }
        return String(text[start..<close.lowerBound])
    }

    /// The question after the marker.
    static func question(ofUserText text: String) -> String? {
        guard anchor(ofUserText: text) != nil,
              let close = text.range(of: markerClose) else { return nil }
        return String(text[close.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func anchor(of message: ChatMessage) -> String? {
        guard message.role == .user else { return nil }
        for block in message.blocks {
            if case let .text(text) = block { return anchor(ofUserText: text) }
        }
        return nil
    }

    /// The main transcript without thread exchanges: each marker-prefixed
    /// user message and the assistant reply that follows it drop out.
    static func strippingExchanges(_ messages: [ChatMessage]) -> [ChatMessage] {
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
    static func exchanges(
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
    static func counts(in messages: [ChatMessage]) -> [String: Int] {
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
struct ChatThreadTarget: Equatable, Hashable {
    let project: String
    let file: String
    let harnessRaw: String
    let anchor: String
    /// Terminal threads (`TerminalThreadStore`): the pane session this
    /// thread forks from — `file` is the fork's transcript, which may not
    /// exist until the first send. nil for a chat thread.
    var forkOf: String? = nil
    /// The pane's model (provider id + display name), so the fork answers
    /// on what the terminal runs rather than the chat default.
    var modelArg: String? = nil
    var modelLabel: String? = nil
    /// History threads: a NEW session in the project (nothing to fork),
    /// started at `file`'s id. The anchor names the history item.
    var fresh = false

    var isTerminalThread: Bool { forkOf != nil }
    /// No main conversation behind it: the panel is the whole chat, so
    /// it shows permission cards and boots its session on open.
    var standalone: Bool { forkOf != nil || fresh }
    var preferredModel: ChatModelChoice? {
        modelArg.map { ChatModelChoice(label: modelLabel ?? $0, harness: .claude, arg: $0) }
    }

    var harness: ChatHarness { ChatHarness(rawValue: harnessRaw) ?? .claude }
    var ref: ChatSessionRef {
        ChatSessionRef(
            harness: harness, filePath: file, title: "", modified: .distantPast
        )
    }
}

extension Notification.Name {
    /// Open the thread panel for one reply paragraph. userInfo: project,
    /// file, harness (raw), anchor.
    static let houstonOpenChatThread = Notification.Name("houstonOpenChatThread")
    /// Edit ▸ Ask About Selection (⇧⌘A): thread the current text
    /// selection. The open transcript's view resolves and validates it.
    static let houstonAskSelection = Notification.Name("houstonAskSelection")
}

/// The right-sheet thread view: the quoted anchor on top, that anchor's
/// exchanges under it, a small composer at the bottom. Sends go into the
/// SAME session the chat runs on, marker-prefixed.
struct ChatThreadPanel: View {
    let target: ChatThreadTarget

    @ObservedObject private var hub = ChatSessionHub.shared
    @State private var exchanges: [ChatMessage] = []
    @State private var question = ""
    @FocusState private var inputFocused: Bool
    /// Follow the streaming reply until the user scrolls up; the "Scroll
    /// to bottom" pill is the way back (same rules as the main chat).
    @State private var stickToBottom = true
    @State private var showJump = false
    @State private var scrollMonitor: Any?
    @State private var panelFrame: CGRect = .zero
    @State private var sendTick = 0

    var body: some View {
        panel.environment(\.chatProjectRoot, target.project)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        anchorQuote
                        if exchanges.isEmpty, !(hub.sessions[target.file]?.hasLiveContent ?? false) {
                            Text(target.fresh
                                ? "Ask about this. Claude answers here, in the "
                                    + "project, and can read its git history."
                                : target.isTerminalThread
                                ? "Ask about this. A fork of the terminal's session "
                                    + "answers here, with everything it knows so far, "
                                    + "and the terminal itself stays put."
                                : "Ask about this part — the answer lands here, "
                                    + "and the main conversation stays put.")
                                .font(Theme.Fonts.secondary)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        ForEach(exchanges) { message in
                            MessageView(
                                message: message, harness: target.harness,
                                showTools: false
                            )
                        }
                        if let session = hub.sessions[target.file] {
                            ThreadLiveSection(
                                session: session,
                                anchor: target.anchor,
                                harness: target.harness,
                                showsApproval: target.standalone,
                                onGrow: {
                                    guard stickToBottom else { return }
                                    proxy.scrollTo("thread-bottom", anchor: .bottom)
                                },
                                onTurnEnd: { reload() }
                            )
                        }
                        Color.clear.frame(height: 1).id("thread-bottom")
                            .background(GeometryReader { sentinel in
                                Color.clear.preference(
                                    key: ChatBottomYKey.self,
                                    value: sentinel.frame(in: .named("threadScroll")).minY
                                )
                            })
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .slimScrollbar()
                }
                .coordinateSpace(name: "threadScroll")
                .onPreferenceChange(ChatBottomYKey.self) { y in
                    // Back ON only when actually at the bottom; OFF only
                    // by scroll-wheel input (the monitor below), never by
                    // distance — a growth blip would read as the user
                    // leaving.
                    let distance = y - geo.size.height
                    let far = distance > 40
                    if far != showJump { showJump = far }
                    if distance <= 8, !stickToBottom { stickToBottom = true }
                }
                .overlay(alignment: .bottom) {
                    if !stickToBottom, showJump {
                        ScrollToBottomButton {
                            stickToBottom = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("thread-bottom", anchor: .bottom)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: stickToBottom && showJump)
                .onChange(of: sendTick) {
                    // Asking again re-follows the new answer.
                    stickToBottom = true
                    proxy.scrollTo("thread-bottom", anchor: .bottom)
                }
            }
            .onAppear {
                panelFrame = geo.frame(in: .global)
                installScrollMonitor()
            }
            .onChange(of: geo.size) { _, _ in panelFrame = geo.frame(in: .global) }
            .onDisappear { removeScrollMonitor() }
            }
            composer
        }
        .task(id: target.file + "|" + target.anchor) {
            stickToBottom = true
            reload()
            // A terminal thread boots its fork on open, like a chat
            // prewarms — the fork load is the slow part, not the reply.
            if target.standalone {
                let session = threadSession()
                session.warmUp(model: model(for: session))
            }
        }
    }

    private func threadSession() -> ChatAgentSession {
        hub.session(
            for: target.ref, project: target.project, forkOf: target.forkOf,
            fresh: target.fresh
        )
    }

    private func model(for session: ChatAgentSession) -> ChatModelChoice {
        session.lastModel ?? target.preferredModel
            ?? ChatModelChoice.fallback(for: target.harness)
    }

    /// The paragraph this thread hangs off — a quote card with the rose bar.
    private var anchorQuote: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.buttonActiveStroke)
                .frame(width: 3)
            Text(target.anchor)
                .font(target.isTerminalThread ? Theme.Fonts.monoSmall : .system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(target.isTerminalThread ? 12 : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                .fill(Theme.buttonFill.opacity(0.4))
        )
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Reply in thread…", text: $question)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($inputFocused)
                .onSubmit(send)
            Button(action: send) {
                LucideIcon("arrow-up", size: 13)
                    .foregroundStyle(Theme.ctaText)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Theme.ctaFill))
            }
            .buttonStyle(.plain)
            .disabled(trimmedQuestion.isEmpty)
            .opacity(trimmedQuestion.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusFloat)
                .fill(Theme.gitPanelFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusFloat)
                .strokeBorder(Theme.borderSidebar, lineWidth: 1)
        )
        .padding(.top, 8)
        .onAppear { inputFocused = true }
    }

    private var trimmedQuestion: String {
        question.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Scrolling UP over the thread ends the follow — user input, not
    /// geometry. Positive scrollingDeltaY is "toward the top" after
    /// AppKit applies natural-scroll inversion.
    private func installScrollMonitor() {
        removeScrollMonitor()
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { event in
            guard stickToBottom, event.scrollingDeltaY > 0,
                  let content = event.window?.contentView else { return event }
            let location = event.locationInWindow
            let global = CGPoint(x: location.x, y: content.bounds.height - location.y)
            if panelFrame.contains(global) { stickToBottom = false }
            return event
        }
    }

    private func removeScrollMonitor() {
        if let monitor = scrollMonitor { NSEvent.removeMonitor(monitor) }
        scrollMonitor = nil
    }

    private func send() {
        let q = trimmedQuestion
        guard !q.isEmpty else { return }
        question = ""
        sendTick += 1
        let session = threadSession()
        session.send(
            text: ChatThread.compose(anchor: target.anchor, question: q),
            model: model(for: session)
        )
    }

    /// Cached parse first for an instant paint, real read after.
    private func reload() {
        let ref = target.ref
        let anchor = target.anchor
        if let cached = ChatArchive.cachedTranscript(ref) {
            exchanges = ChatThread.exchanges(in: cached, anchor: anchor)
        }
        Task.detached(priority: .userInitiated) {
            let parsed = ChatArchive.transcript(ref)
            let fresh = ChatThread.exchanges(in: parsed, anchor: anchor)
            await MainActor.run { exchanges = fresh }
        }
    }
}

/// The thread's live turn: renders the streaming exchange when the
/// session's in-flight turn belongs to THIS anchor, and re-reads the
/// transcript when it lands. The turn-end reload retries once — the
/// transcript flush can lag the running flip.
private struct ThreadLiveSection: View {
    @ObservedObject var session: ChatAgentSession
    let anchor: String
    let harness: ChatHarness
    /// Terminal threads have no main view to answer permission prompts
    /// in — the card renders here. Chat threads leave it to the chat.
    var showsApproval = false
    var onGrow: () -> Void = {}
    let onTurnEnd: () -> Void

    private var isOurs: Bool {
        session.pendingUserText
            .flatMap { ChatThread.anchor(ofUserText: $0) } == anchor
    }

    var body: some View {
        Group {
            if isOurs {
                if let pending = session.pendingUserText,
                   let question = ChatThread.question(ofUserText: pending) {
                    MessageView(
                        message: ChatMessage(
                            role: .user, blocks: [.text(question)]
                        ),
                        harness: harness
                    )
                }
                // ONE message for the whole live reply, in the parser's
                // block shape — same contract as the main transcript's
                // live turn (see `LiveTurnView`): two views each drew
                // their own header and every finished block jumped from
                // the streaming one into the other, and a streamed code
                // sample rendered as fenced prose until the re-read.
                let stable = ChatArchive.streamingStablePrefix(session.streamText)
                let replyBlocks = ChatArchive.parsedShape(
                    stable.isEmpty
                        ? session.liveBlocks
                        : session.liveBlocks + [.text(stable)]
                )
                if !replyBlocks.isEmpty {
                    MessageView(
                        message: ChatMessage(role: .assistant, blocks: replyBlocks),
                        harness: harness,
                        showTools: session.running
                    )
                }
                if showsApproval, let approval = session.approval {
                    ApprovalCard(
                        request: approval,
                        onAllow: { session.respond(to: approval, allow: true) },
                        onAuto: session.canSwitchToAuto && approval.kind == .permission
                            ? { session.allowAndSwitchToAuto(approval) } : nil,
                        onDeny: { session.respond(to: approval, allow: false) },
                        onAnswer: harness == .claude
                            ? { session.answer(approval, answers: $0) } : nil,
                        onReject: harness == .claude
                            ? { session.reject(approval, feedback: $0) } : nil
                    )
                }
                if session.running {
                    // The main live turn's indicator, shared: the orbiting
                    // solar system plus the running step in words.
                    TurnActivityRow(session: session)
                }
            }
        }
        .onChange(of: session.streamText) { _, _ in onGrow() }
        .onChange(of: session.approval != nil) { onGrow() }
        .onChange(of: session.running) { was, running in
            guard was, !running else { return }
            onTurnEnd()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { onTurnEnd() }
        }
    }
}
