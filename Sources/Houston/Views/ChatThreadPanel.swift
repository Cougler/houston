import HoustonChatUI
import HoustonChatEngine
import SwiftUI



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
