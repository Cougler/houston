import HoustonTerminal
import HoustonChatUI
import HoustonChatEngine
import SwiftUI
import UniformTypeIdentifiers


/// The detail pane's chat browser: every session either harness has written
/// for this project, listed newest-first, opening into a clean rich-text
/// transcript — the same history the terminal shows, in chat form.
/// Sends run through `ChatSessionHub`: a persistent agent process per open
/// chat, streaming into the view — no terminal, no polling.
/// False on a chat kept mounted but not on screen (MainWindowView keeps
/// the last few chats alive so switching back is instant): it must not
/// take focus, drops, pastes or menu commands meant for the visible one.
private struct ChatIsActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var chatIsActive: Bool {
        get { self[ChatIsActiveKey.self] }
        set { self[ChatIsActiveKey.self] = newValue }
    }
}

struct ChatBrowserView: View {
    let projectPath: String
    /// Jump straight into this transcript (a sidebar chat row); nil opens
    /// the new-chat empty state — the sidebar IS the chat list.
    var initialSessionFile: String? = nil
    /// Projects the new-chat composer's project chip offers — a chat
    /// opened without a project (sidebar New Chat, path = home) picks its
    /// home here before the first send.
    var projects: [String] = []

    // ChatTitler is NOT observed: the body never reads a title, and each
    // title it produced (for any chat) re-rendered every mounted transcript.
    @ObservedObject private var hub = ChatSessionHub.shared
    @ObservedObject private var meta = ChatMetaStore.shared
    @Environment(\.chatIsActive) private var isActive
    @State private var selected: ChatSessionRef?
    @State private var messages: [ChatMessage]?
    @State private var loadToken = 0
    /// Entrance for the empty state's greeting and composer.
    @State private var skyRevealed = false
    /// Messages rendered at the transcript's tail; "Show earlier" raises it.
    /// Messages built on open. The page opens at the bottom, so 40 fills
    /// any window; "Show earlier messages" adds more. (150 eagerly built
    /// views, each re-parsing its markdown, was the lag on reopening a
    /// chat.)
    @State private var historyShown = 40
    /// Bumped on every send so the transcript scrolls the new bubble into view.
    @State private var sendScrollTick = 0
    /// The earliest rollover segment currently expanded into the
    /// transcript (nil = only the chain head is shown).
    @State private var chainEarliest: String?
    /// Right-click interceptor for the transcript: a right-click over
    /// SELECTED text gets its own menu ("Ask About …" + Copy), which
    /// the selection's AppKit layer (the system text menu) would never
    /// offer. The monitor steps in front: with a valid selection it
    /// opens Houston's menu and swallows the event, so the paragraph's
    /// own right-click menu can't open for the same click; without one
    /// it passes through untouched (paragraph menu, composer, code
    /// cards).
    @State private var contextMonitor: Any?
    /// Scroll-wheel monitor: a scroll UP over the transcript ends the
    /// tail-follow (see `installContextMonitor`).
    @State private var scrollMonitor: Any?
    /// Live scroll metrics OUTSIDE SwiftUI state: read by growth handlers,
    /// written every scroll frame — an @State here would re-render the
    /// transcript per frame for a number only closures consult.
    final class ScrollMetrics {
        var bottomDistance: CGFloat = 0
        /// The transcript's frame in global coords, gating the event
        /// monitors. Here, not @State: it changes every frame of a window
        /// resize or sidebar/sheet animation, and only closures read it.
        var transcriptFrame: CGRect = .zero
    }
    @State private var scrollMetrics = ScrollMetrics()
    /// Everything derived from `messages` alone (thread stripping, chips,
    /// jump-dot sources), computed when `messages` is assigned
    /// (`setMessages`) instead of on every body pass.
    @State private var derived = TranscriptDerived.empty
    /// Whether the transcript follows the stream. Latching with hysteresis
    /// (not a bare "is the sentinel visible" recompute): a chunky append
    /// briefly shoves the sentinel far below the fold, and the old
    /// recompute latched false there and never recovered — the stream
    /// stopped following mid-answer. Now it only turns OFF when the user
    /// scrolls up past a wide margin, and back ON when they return near
    /// the bottom; growth-driven blips inside the margin don't flip it.
    @State private var stickToBottom = true
    /// The transcript sits far enough above its bottom for the "Scroll to
    /// bottom" pill to mean something (a chat shorter than the viewport
    /// has nowhere to go). Written only on change.
    @State private var showJump = false
    /// The floating composer's measured height — the transcript's content
    /// insets by it (via safeAreaInset) and the "fill the viewport" floor
    /// subtracts it, so a short chat still reads from the top.
    @State private var composerHeight: CGFloat = 120
    /// The "Commit everything now?" card after a turn that edited files
    /// and left the tree dirty (file count, the prompt as the message
    /// hint). Cleared by Not now, by done, or by the next send.
    @State private var changesCard: (files: Int, hint: String?)?

    /// The selection is derived synchronously from the file path — going
    /// through a directory listing first flashed the empty state over
    /// every chat open.
    init(
        projectPath: String, initialSessionFile: String? = nil,
        projects: [String] = []
    ) {
        self.projectPath = projectPath
        self.initialSessionFile = initialSessionFile
        self.projects = projects
        _selected = State(initialValue: initialSessionFile.map(Self.quickRef))
    }

    /// The project the next send runs in — the composer's project chip
    /// can redirect a not-yet-started chat away from the path the view
    /// opened with.
    @State private var chosenProject: String?
    private var activeProject: String { chosenProject ?? projectPath }

    private static func quickRef(_ file: String) -> ChatSessionRef {
        ChatSessionRef(
            harness: file.contains("/.codex/") ? .codex : .claude,
            filePath: file, title: "", modified: .distantPast
        )
    }

    var body: some View {
        Group {
            if let selected {
                transcriptView(selected)
            } else if let draft = hub.drafts[activeProject] {
                draftView(draft)
            } else {
                newChatView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Relative file links in replies resolve against the chat's cwd.
        .environment(\.chatProjectRoot, activeProject)
        // Same surface as the empty state — chat and the no-selection sky
        // are one page, not two shades of it (2026-09-21).
        .background(Theme.emptyStateBackground)
        // No teardown on close: warm processes now outlive the browser
        // (the hub's TTL sweep reclaims them), so returning to a chat
        // doesn't pay a CLI cold start.
        // The file is part of the identity so retargeting (another sidebar
        // row, a run finishing in a fresh file) reloads into it.
        .task(id: projectPath + "|" + (initialSessionFile ?? "")) {
            historyShown = 40
            chainEarliest = nil
            // A fresh chat always opens following its tail — the latch
            // must not carry over from a chat the user had scrolled up in.
            stickToBottom = true
            selected = initialSessionFile.map(Self.quickRef)
            // The cached parse renders immediately (no spinner flash on
            // reopen); the real read still runs and lands only if the
            // file changed. Trimmed the same way as `reload` so a chat
            // reopened mid-turn doesn't double-show the running exchange.
            setMessages(selected.flatMap { ref in
                ChatArchive.cachedTranscript(ref).map { committed($0, ref) }
            })
            guard let selected else { return }
            if let session = hub.sessions[selected.filePath],
               session.phase == .settling {
                // A turn finished while this chat wasn't on screen — the
                // session kept it (the sweep spares live content).
                // Absorb it now, or the transcript and the live section
                // would both render it.
                reloadThenClear(selected, session)
            } else {
                reload(selected)
            }
            // Boot the agent while the user is still reading/typing —
            // the first send then costs a keystroke, not a CLI start +
            // session load. This is what makes chat feel like a warm
            // terminal pane.
            hub.prewarm(selected, project: activeProject)
        }
        // A kept chat coming back on screen: pick up anything written
        // while it was hidden (the parse resumes from where it stopped,
        // so this reads only the new lines).
        .onChange(of: isActive) { _, active in
            if active {
                installContextMonitor()
                guard let selected else { return }
                if let session = hub.sessions[selected.filePath],
                   session.phase == .settling {
                    reloadThenClear(selected, session)
                } else {
                    reload(selected)
                }
                hub.prewarm(selected, project: activeProject)
            } else {
                removeContextMonitor()
            }
        }
    }

    /// The one way `messages` is written: the derived data (thread
    /// stripping, chips, jump-dot sources) is recomputed here, once per
    /// change, never per body pass.
    private func setMessages(_ new: [ChatMessage]?) {
        messages = new
        derived = new.map(TranscriptDerived.init) ?? .empty
    }

    private func open(_ ref: ChatSessionRef) {
        selected = ref
        setMessages(ChatArchive.cachedTranscript(ref))
        historyShown = 40
        chainEarliest = nil
        stickToBottom = true
        reload(ref)
    }

    /// Re-parse the transcript; the current render stays up until the new
    /// one lands, so live refreshes don't flicker.
    private func reload(_ ref: ChatSessionRef) {
        loadToken += 1
        let token = loadToken
        Task {
            let parsed = await Task.detached(priority: .userInitiated) {
                ChatArchive.transcript(ref)
            }.value
            if token == loadToken {
                setMessages(committed(parsed, ref))
                // A plain reload can supersede an in-flight absorb (its
                // token check makes it stand down) — if the session is
                // still holding a finished turn, absorb it now instead of
                // leaving the live section stranded next to a transcript
                // that may already contain the same turn.
                if let session = hub.sessions[ref.filePath],
                   !session.running, session.hasUnabsorbedTurn {
                    reloadThenClear(ref, session)
                }
            }
        }
    }

    /// The transcript minus the turn the live section is already showing.
    /// The CLI persists the user message (and each completed assistant
    /// step) as the turn runs, so a full re-read mid-turn would render the
    /// running exchange twice — once from disk, once live. Everything from
    /// the running turn's user message onward belongs to the live section,
    /// so trim it off. Idle sessions get the whole transcript.
    private func committed(
        _ parsed: [ChatMessage], _ ref: ChatSessionRef
    ) -> [ChatMessage] {
        guard let session = hub.sessions[ref.filePath], session.running
        else { return parsed }
        guard let pending = session.pendingUserText else {
            return trimmingLiveTail(parsed, session)
        }
        // Compare in parsed space: the transcript stores the message as
        // blocks — capsule/fragment markers become chips — so a raw-text
        // needle would miss any send that led with an attachment. Match
        // on the pending message's first text RUN instead.
        let needle = ChatArchive.userBlocks(pending)
            .compactMap { block -> String? in
                if case let .text(text) = block, !text.isEmpty {
                    return String(text.prefix(60))
                }
                return nil
            }
            .first
        // The running turn's user message can only be the transcript's
        // LAST user message (only assistant output follows it) — anything
        // else matching the needle is an older duplicate; trimming there
        // would eat committed history.
        guard let lastUser = parsed.lastIndex(where: { $0.role == .user })
        else { return parsed }
        let candidate = parsed[lastUser]
        let matches: Bool
        if let needle {
            matches = candidate.blocks.contains { block in
                if case let .text(text) = block { return text.contains(needle) }
                return false
            }
        } else {
            // A chips-only send (pure attachment): match a chips-only
            // last user message.
            matches = !candidate.blocks.contains { block in
                if case .text = block { return true }
                return false
            }
        }
        return matches ? Array(parsed.prefix(lastUser)) : parsed
    }

    /// `committed` for an autonomous turn (`resumeAutonomousTurn`): it has
    /// no user message to trim from — on disk its steps EXTEND the last
    /// assistant message. Cut that message back to its last prose block
    /// the live section isn't showing; everything after is the running
    /// turn. Prose only: step chips are hidden in a finished transcript
    /// and their detail strings needn't match the live ones.
    private func trimmingLiveTail(
        _ parsed: [ChatMessage], _ session: ChatAgentSession
    ) -> [ChatMessage] {
        guard let last = parsed.last, last.role == .assistant else { return parsed }
        let live = Set(
            ChatArchive.parsedShape(session.liveBlocks).compactMap { block -> String? in
                if case .tool = block { return nil }
                return block.id
            }
        )
        let keep = last.blocks.lastIndex { block in
            if case .tool = block { return false }
            return !live.contains(block.id)
        }.map { $0 + 1 } ?? 0
        guard keep < last.blocks.count else { return parsed }
        var out = parsed
        if keep == 0 {
            out.removeLast()
        } else {
            out[out.count - 1].blocks = Array(last.blocks.prefix(keep))
        }
        return out
    }

    // MARK: - Transcript

    /// No parse yet, but the chat's session holds a turn on screen — a
    /// promoted draft's first reply, which the window rebuilds this view
    /// for when it rekeys. Render an empty transcript so the live turn
    /// stays up until the re-read absorbs it; the spinner here used to
    /// replace the first reply for up to several seconds (2026-12-20).
    private func liveOnlyMessages(_ ref: ChatSessionRef) -> [ChatMessage]? {
        guard let session = hub.sessions[ref.filePath],
              session.running || session.hasUnabsorbedTurn
        else { return nil }
        return []
    }

    private func transcriptView(_ ref: ChatSessionRef) -> some View {
        // No header — the sidebar row is the chat's name and way out.
        VStack(spacing: 0) {
            if let messages = messages ?? liveOnlyMessages(ref) {
                // A plain VStack, bounded by `historyShown` — LazyVStack
                // plus scroll-to-bottom is what left the viewport blank
                // until a nudge; eager layout can't. The cap keeps giant
                // transcripts from eagerly building thousands of views.
                // Tool-only messages would render as a bare role label
                // with the chips hidden — skip them entirely.
                // Thread exchanges live in the right-sheet panel, not the
                // main flow (same hide-from-view-keep-for-model contract
                // as the handoff prefix-collapse); their reply counts
                // surface as chips on whichever paragraph CONTAINS each
                // quote (anchors can be any selected run of text).
                // All of it precomputed per `messages` change (`derived`).
                let flow = derived.flow
                // Tool-only messages stay: the steps are the content
                // (2026-10-21, desktop parity — tool work shows in the
                // finished transcript too, collapsed).
                let visible = Array(flow.suffix(historyShown))
                let firstVisible = flow.count - visible.count
                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 28) {
                                // A rolled-over chat presents as one
                                // conversation — this walks the chain one
                                // sealed segment back per click, like
                                // "load earlier messages" anywhere else.
                                if meta.continuations[chainEarliest ?? ref.filePath] != nil {
                                    HoustonButton(
                                        title: "Show earlier conversation", variant: .ghost
                                    ) {
                                        expandChain(ref)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                if flow.count > historyShown {
                                    HoustonButton(
                                        title: "Show earlier messages", variant: .ghost
                                    ) {
                                        historyShown += 200
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                // EAGER rows, on purpose (2026-12-21). Lazy
                                // history (12-19) scrolled cheaper on
                                // average, but SwiftUI's estimated heights
                                // put the document at ~2x its real height
                                // (ScrollBench: 72,868 vs 37,586pt), and
                                // every row entering the viewport corrected
                                // the offset mid-scroll — overshoot on a
                                // small scroll up, a pull-back on the way
                                // down, 15–26ms hitches. Eager is ~5ms a
                                // frame. `historyShown` bounds the count.
                                ForEach(Array(visible.enumerated()), id: \.element.id) { index, message in
                                    if index == visible.count - 1,
                                       ChatChoices.prompt(for: message) != nil {
                                        askingRow(ref, visible, index)
                                    } else {
                                        messageRow(ref, visible, index)
                                    }
                                }
                                // The question the last reply ends on, in
                                // a card with its answers (`ChatChoices`);
                                // gone once anything is sent. The reply
                                // above drops the question while the card
                                // shows (`askingRow`).
                                if let last = visible.last,
                                   let prompt = ChatChoices.prompt(for: last) {
                                    let pick: (String) -> Void = { label in
                                        let session = hub.session(for: ref, project: activeProject)
                                        handleSend(ref, text: label, model: .resolvedForSend(
                                            file: ref.filePath, session: session, harness: ref.harness
                                        ))
                                    }
                                    if let session = hub.sessions[ref.filePath] {
                                        SessionChoiceCard(
                                            session: session, question: prompt.question,
                                            labels: prompt.labels, onPick: pick
                                        )
                                    } else {
                                        ChatChoiceCard(
                                            question: prompt.question, labels: prompt.labels,
                                            onPick: pick
                                        )
                                    }
                                }
                                // Only the chat ON SCREEN renders its live
                                // stream: a kept (hidden) chat left running
                                // re-parsed and re-laid out every flush at
                                // opacity 0. Absorption stays level-
                                // triggered: coming back, onChange(isActive)
                                // absorbs a settled turn and this view's
                                // `.task(id:)` runs on mount.
                                if isActive, let session = hub.sessions[ref.filePath] {
                                    LiveTurnView(
                                        session: session, harness: ref.harness,
                                        continuesReply: visible.last?.role == .assistant,
                                        onGrow: {
                                            // Only scroll when actually AWAY
                                            // from the bottom: at the bottom,
                                            // `defaultScrollAnchor(.bottom)`
                                            // already re-pins on growth, and
                                            // issuing a scrollTo on top of it
                                            // made the transcript jump one
                                            // frame up and back on every new
                                            // live block (seen on the Lucide
                                            // migration recording, 2026-09-22).
                                            guard stickToBottom,
                                                  scrollMetrics.bottomDistance > 6
                                            else { return }
                                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                                        }
                                    ) {
                                        reloadThenClear(ref, session)
                                    }
                                }
                                if let card = changesCard {
                                    ChangesCard(
                                        path: activeProject,
                                        harness: ref.harness.rawValue,
                                        fileCount: card.files,
                                        hint: card.hint,
                                        onDismiss: { changesCard = nil }
                                    )
                                }
                                Color.clear.frame(height: 1).id("chat-bottom")
                                    .background(GeometryReader { sentinel in
                                        Color.clear.preference(
                                            key: ChatBottomYKey.self,
                                            value: sentinel.frame(in: .named("chatScroll")).minY
                                        )
                                    })
                            }
                            .padding(.horizontal, 32)
                            .padding(.top, 24)
                            .padding(.bottom, 16)
                            .frame(maxWidth: 800)
                            .frame(maxWidth: .infinity)
                            // Stretched to at least the visible viewport
                            // (the pane minus the floating composer),
                            // content pinned to its top: a short chat
                            // reads from the top instead of dropping to
                            // the bottom, while the bottom anchor still
                            // follows growth once the content overflows.
                            .frame(
                                minHeight: max(0, geo.size.height - composerHeight),
                                alignment: .top
                            )
                            // No scrollbar — the jump-dot rail on the
                            // leading edge is the position indicator.
                            .hiddenScrollbar()
                        }
                        .defaultScrollAnchor(.bottom)
                        .coordinateSpace(name: "chatScroll")
                        // The composer floats over the transcript on
                        // frosted glass: safeAreaInset keeps the resting
                        // content above it while the scroll view itself
                        // runs full height, so text slides behind the
                        // blur mid-scroll.
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            transcriptComposer(ref)
                                .background(GeometryReader { bar in
                                    Color.clear.preference(
                                        key: ComposerHeightKey.self,
                                        value: bar.size.height
                                    )
                                })
                        }
                        .onPreferenceChange(ComposerHeightKey.self) { height in
                            // Guarded: it only feeds the short-chat floor,
                            // and every write re-runs this whole body.
                            if abs(height - composerHeight) > 0.5 {
                                composerHeight = height
                            }
                        }
                        // Codex-style jump rail, in circles: one dot per
                        // user turn, hover grows the cascade, click jumps
                        // that turn to the top. On the LEADING edge
                        // (2026-09-22) — the trailing edge belongs to
                        // nothing now that the scrollbar is gone. After
                        // the safeAreaInset so it centers in the region
                        // above the composer.
                        .overlay(alignment: .leading) {
                            ChatScrollDots(
                                targets: derived.dots(from: firstVisible)
                            ) { id in
                                // Jumping into history is leaving the
                                // stream — don't yank back on growth.
                                stickToBottom = false
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    proxy.scrollTo(id, anchor: .top)
                                }
                            }
                            .padding(.leading, 8)
                        }
                        // Away from a followed stream: one click snaps back
                        // to the bottom and resumes following.
                        .overlay(alignment: .bottom) {
                            if !stickToBottom, showJump {
                                ScrollToBottomButton {
                                    stickToBottom = true
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                                    }
                                }
                                .padding(.bottom, 12)
                            }
                        }
                        .animation(Theme.quick, value: stickToBottom && showJump)
                        .onPreferenceChange(ChatBottomYKey.self) { y in
                            // Distance of the sentinel below the viewport
                            // bottom. Following turns back ON only when
                            // the user is actually AT the bottom (a few
                            // points of slack for rounding); it turns OFF
                            // on scroll-wheel input alone (the monitor in
                            // installContextMonitor), never on distance —
                            // a growth blip pushes the sentinel out for a
                            // frame before the anchor re-pins, and a
                            // distance rule would read that as the user
                            // scrolling away.
                            // Guarded writes: this fires per scroll/growth
                            // frame, so the steady state must cost a
                            // comparison, not a state write.
                            let distance = y - geo.size.height
                            scrollMetrics.bottomDistance = distance
                            let far = distance > 40
                            if far != showJump { showJump = far }
                            if distance <= 8, !stickToBottom {
                                stickToBottom = true
                            }
                        }
                        .onChange(of: messages.count) {
                            // Same rule as onGrow: the bottom anchor owns
                            // the at-bottom case.
                            guard stickToBottom,
                                  scrollMetrics.bottomDistance > 6 else { return }
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                        .onChange(of: sendScrollTick) {
                            // A send always re-follows the stream — but at
                            // the bottom, the anchor already does (same
                            // rule as onGrow). The unconditional scrollTo
                            // here is what threw the view far UP on every
                            // send (2026-12-20): history above the eager
                            // tail is lazy, its rows' heights estimated,
                            // so scrollTo lands where the ESTIMATE puts the
                            // bottom. Scrolled up, it still has to scroll —
                            // and re-aims once real heights have replaced
                            // estimates near the landing.
                            let wasFollowing = stickToBottom
                            stickToBottom = true
                            guard !wasFollowing || scrollMetrics.bottomDistance > 6 else { return }
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                            Task { @MainActor in
                                for delay in [60, 250] {
                                    try? await Task.sleep(for: .milliseconds(delay))
                                    guard stickToBottom,
                                          scrollMetrics.bottomDistance > 6 else { return }
                                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                                }
                            }
                        }
                    }
                    .onAppear {
                        scrollMetrics.transcriptFrame = geo.frame(in: .global)
                        if isActive { installContextMonitor() }
                    }
                    .onChange(of: geo.size) { _, _ in
                        scrollMetrics.transcriptFrame = geo.frame(in: .global)
                    }
                    .onDisappear { removeContextMonitor() }
                }
            } else {
                OrbitIndicator(size: 72)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                transcriptComposer(ref)
            }
        }
        // Edit ▸ Ask About Selection (⇧⌘A): thread whatever text is
        // selected in this reply. The quote must live inside ONE
        // assistant paragraph — the chip needs a home, and the model
        // needs a coherent reference — else beep.
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonAskSelection)
        ) { _ in
            guard isActive else { return }
            // A terminal pane's selection is the window's to thread
            // (`.houstonOpenTerminalThread`), not this transcript's.
            if NSApp.keyWindow?.firstResponder is HoustonTerminalView { return }
            guard let selection = ChatThread.capturedSelection() else {
                NSSound.beep()
                return
            }
            let anchor = ChatThread.anchorKey(for: selection)
            guard let messages,
                  ChatThread.blockKey(containing: anchor, in: messages) != nil
            else {
                NSSound.beep()
                return
            }
            openThread(ref: ref, anchor: anchor)
        }
    }


    /// One transcript row. `.equatable()`: a parent pass that changed
    /// nothing about this message (a hub or meta publish, composer growth,
    /// a scroll-state flip) skips its body entirely, instead of re-running
    /// every paragraph's parse lookups, anchors and layout.
    /// The last reply when it ends on a question with answers: while the
    /// chat waits on the user, the question lives in the card under the
    /// reply, so the reply shows without it (nothing at all when the
    /// question was the whole reply). The moment a turn starts the card
    /// goes and the reply is whole again.
    @ViewBuilder
    private func askingRow(
        _ ref: ChatSessionRef, _ visible: [ChatMessage], _ index: Int
    ) -> some View {
        let trimmed = ChatChoices.withoutQuestion(visible[index])
        if let session = hub.sessions[ref.filePath] {
            WaitingOnUserGate(session: session) {
                if let trimmed { messageRow(ref, visible, index, showing: trimmed) }
            } busy: {
                messageRow(ref, visible, index)
            }
        } else if let trimmed {
            messageRow(ref, visible, index, showing: trimmed)
        }
    }

    private func messageRow(
        _ ref: ChatSessionRef, _ visible: [ChatMessage], _ index: Int,
        showing shown: ChatMessage? = nil
    ) -> some View {
        let message = shown ?? visible[index]
        return MessageView(
            message: message, harness: ref.harness,
            blockThreads: derived.threadsByMessage[message.id] ?? [:],
            onThread: { anchor in
                openThread(ref: ref, anchor: anchor)
            },
            actions: messageActions(
                ref, message: message,
                previous: index > 0 ? visible[index - 1] : nil
            ),
            foldsWork: true,
            actionsKey: ref.filePath + "|" + activeProject
        )
        .equatable()
        .id(message.id)
    }

    /// The transcript's composer — one construction for the loaded
    /// transcript (where it floats via safeAreaInset) and the momentary
    /// loading state (where it sits below the spinner).
    private func transcriptComposer(_ ref: ChatSessionRef) -> some View {
        ChatComposer(
            placeholder: "What's next?",
            // The remembered pick outranks the session's last send: a pick
            // made after that send (and never sent) is the newer intent.
            initialModel: ChatModelChoice.remembered(for: ref.filePath)
                ?? hub.sessions[ref.filePath]?.lastModel
                ?? .fallback(for: ref.harness),
            runningSession: hub.sessions[ref.filePath],
            draftKey: ref.filePath,
            projectPath: activeProject,
            rememberKey: ref.filePath,
            onSend: { text, model in
                handleSend(ref, text: text, model: model)
            }
        )
    }

    // MARK: - New chat empty state

    /// The project "+" landing: the night sky and solar system with a
    /// greeting and the composer floating mid-pane — a chat begins here,
    /// no terminal anywhere.
    private var newChatView: some View {
        ZStack {
            NightSky()
            SolarSystem()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: -70)
            VStack(spacing: 20) {
                Spacer()
                Spacer()
                Text(activeProject == NSHomeDirectory()
                    ? "What's the mission?"
                    : "What's the mission for \(projectName)?")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Theme.skyText)
                    .opacity(skyRevealed ? 1 : 0)
                    .offset(y: skyRevealed ? 0 : 8)
                ChatComposer(
                    placeholder: "Let's do it…",
                    initialModel: ChatModelChoice.projectDefault(for: activeProject)
                        ?? .fallback(for: .claude),
                    projectChoices: projects,
                    selectedProject: activeProject,
                    onSelectProject: { chosenProject = $0 },
                    attached: false,
                    draftKey: "new:\(activeProject)",
                    projectPath: activeProject,
                    // Boot the new chat's process while the user types:
                    // the first message of every new chat used to pay a
                    // full CLI cold start (`prewarmDraft` existed but
                    // nothing called it, found 2026-12-20).
                    onPickChange: { model in
                        hub.prewarmDraft(in: activeProject, model: model)
                    },
                    onSend: { text, model in
                        hub.draft(in: activeProject, harness: model.harness)
                            .send(text: text, model: model)
                    }
                )
                .frame(maxWidth: 640)
                .opacity(skyRevealed ? 1 : 0)
                .offset(y: skyRevealed ? 0 : 8)
                Spacer()
            }
            .padding(.top, 120)
        }
        .background(Theme.emptyStateBackground)
        .clipped()
        .onAppear {
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.5).delay(0.15)) {
                    skyRevealed = true
                }
            }
        }
    }

    private var projectName: String {
        activeProject == NSHomeDirectory()
            ? "~" : (activeProject as NSString).lastPathComponent
    }

    // MARK: - New chat (draft)

    /// A chat that doesn't have a transcript file yet: the live turn is
    /// the whole conversation. Once its first turn lands, the draft is
    /// promoted onto its real file and this becomes a normal transcript.
    private func draftView(_ session: ChatAgentSession) -> some View {
        // Laid out like the transcript (2026-12-20): short content reads
        // from the top, and once the first reply overflows, the bottom
        // anchor follows it — it used to stream off the bottom unseen.
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    LiveTurnView(session: session, harness: session.harness) {
                        promoteDraft(session)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: 800)
                .frame(maxWidth: .infinity)
                .frame(
                    minHeight: max(0, geo.size.height - composerHeight),
                    alignment: .top
                )
                .thinScrollbar()
            }
            .defaultScrollAnchor(.bottom)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                draftComposer(session)
                    .background(GeometryReader { bar in
                        Color.clear.preference(
                            key: ComposerHeightKey.self,
                            value: bar.size.height
                        )
                    })
            }
            .onPreferenceChange(ComposerHeightKey.self) { height in
                if abs(height - composerHeight) > 0.5 {
                    composerHeight = height
                }
            }
        }
    }

    private func draftComposer(_ session: ChatAgentSession) -> some View {
        // Same floating-glass composer as the transcript view.
        ChatComposer(
            placeholder: "What's next?",
            initialModel: session.lastModel ?? .fallback(for: session.harness),
            runningSession: session,
            // Same key as the new-chat composer: a draft chat is that
            // conversation continuing, pre-promotion.
            draftKey: "new:\(activeProject)",
            projectPath: activeProject,
            onSend: { text, model in
                hub.draft(in: activeProject, harness: model.harness)
                    .send(text: text, model: model)
            }
        )
    }

    /// First turn finished: find the transcript file the run created and
    /// rekey the draft session onto it.
    private func promoteDraft(_ session: ChatAgentSession) {
        Task {
            let project = activeProject
            // The transcript file may lag the turn-done event by a beat —
            // giving up on the first miss left the draft stuck on its
            // live turn forever.
            var found: String?
            for attempt in 0..<10 {
                let file: String?
                switch session.harness {
                case .claude:
                    file = session.sessionID.map {
                        ChatArchive.claudeProjectDir(for: project) + "/" + $0 + ".jsonl"
                    }
                case .codex:
                    file = await Task.detached(priority: .userInitiated) {
                        ChatArchive.sessions(for: project)
                            .first { $0.harness == .codex }?.filePath
                    }.value
                case .gemini, .grok, .pi:
                    // Houston names the file itself from the ACP session id.
                    file = session.sessionID.map {
                        ChatArchive.acpSessionFile(
                            for: project, id: $0, harness: session.harness)
                    }
                }
                if let file, FileManager.default.fileExists(atPath: file) {
                    found = file
                    break
                }
                if attempt < 9 { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
            guard let file = found else { return }
            hub.promoteDraft(in: project, to: file)
            let ref = ChatSessionRef(
                harness: session.harness, filePath: file,
                title: session.pendingUserText.map { String($0.prefix(80)) } ?? "New chat",
                modified: Date()
            )
            selected = ref
            reloadThenClear(ref, session)
            // The draft is a REAL chat now: retarget the window's
            // chatTarget so the sidebar lists and highlights it under its
            // project. `fromPath` covers project-less New Chats, whose
            // chatTarget still points at the browser's original (home)
            // path rather than the project the chip chose.
            NotificationCenter.default.post(
                name: .houstonChatRekeyed, object: nil,
                userInfo: [
                    "project": project, "file": file, "fromPath": projectPath,
                ]
            )
            ChatIndexStore.shared.refresh(project, force: true)
        }
    }

    // MARK: - Selection right-click

    private func installContextMonitor() {
        removeContextMonitor()
        // Scrolling UP over the transcript is the one thing that stops
        // the tail-follow — user input, not geometry (see the bottom
        // preference handler). Positive scrollingDeltaY is "toward the
        // top" after AppKit applies natural-scroll inversion.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel]
        ) { event in
            guard stickToBottom, event.scrollingDeltaY > 0,
                  let content = event.window?.contentView else { return event }
            let location = event.locationInWindow
            let global = CGPoint(
                x: location.x, y: content.bounds.height - location.y
            )
            if scrollMetrics.transcriptFrame.contains(global) { stickToBottom = false }
            return event
        }
        contextMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.rightMouseDown]
        ) { event in
            // A right-click inside an open menu belongs to that menu (its
            // window has its own coordinates, which would read as a point
            // in the transcript here).
            guard let window = event.window, window.level != .popUpMenu,
                  let content = window.contentView else { return event }
            // Window coords (bottom-left, y up) → SwiftUI global
            // (top-left, y down).
            let location = event.locationInWindow
            let global = CGPoint(
                x: location.x, y: content.bounds.height - location.y
            )
            guard scrollMetrics.transcriptFrame.contains(global),
                  let selection = ChatThread.capturedSelection(),
                  let messages,
                  ChatThread.blockKey(
                      containing: ChatThread.anchorKey(for: selection),
                      in: messages
                  ) != nil,
                  let ref = selected
            else { return event }
            let anchor = ChatThread.anchorKey(for: selection)
            let excerpt = String(anchor.prefix(28))
            let rows: [MenuEntry] = [
                .item("Ask About \u{201C}\(excerpt)\(anchor.count > 28 ? "…" : "")\u{201D}") {
                    openThread(ref: ref, anchor: anchor)
                },
                .separator,
                .item("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selection, forType: .string)
                },
            ]
            let point = window.convertPoint(toScreen: location)
            // Opened once this click is over: the menu watches clicks
            // itself, and must not take the one that opens it for a click
            // outside.
            DispatchQueue.main.async { MenuPresenter.show(rows, at: point) }
            // Swallowed: neither the selection layer's system text menu
            // nor the paragraph's own right-click menu sees this click, so
            // one click opens one menu.
            return nil
        }
    }

    private func removeContextMonitor() {
        if let contextMonitor { NSEvent.removeMonitor(contextMonitor) }
        contextMonitor = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }

    // MARK: - Sends

    /// "Ask about this" on a reply paragraph — the right-sheet thread
    /// panel opens anchored to it (MainWindowView owns the sheet).
    private func openThread(ref: ChatSessionRef, anchor: String) {
        NotificationCenter.default.post(
            name: .houstonOpenChatThread, object: nil,
            userInfo: [
                "project": activeProject,
                "file": ref.filePath,
                "harness": ref.harness.rawValue,
                "anchor": anchor,
            ]
        )
    }

    /// Same harness resumes in place; the other harness transplants the
    /// transcript into a fresh native session first, then continues there.
    /// The toolbar under a finished message. Retry re-sends the prompt
    /// (the message itself for a user turn, the user turn before it for a
    /// reply) with the chat's current model — a new turn, since a
    /// persistent session can't un-say a reply; Edit puts a user turn's
    /// text back in the composer; Branch forks the chat.
    private func messageActions(
        _ ref: ChatSessionRef, message: ChatMessage, previous: ChatMessage?
    ) -> MessageActions {
        // Built on every body pass for every row, so only CHEAP checks
        // here; the prompt is flattened, and the model and busy state
        // read, at click time.
        let source: ChatMessage? = message.role == .user
            ? message
            : previous.flatMap { $0.role == .user ? $0 : nil }
        var actions = MessageActions()
        if let source, Self.isRetryable(source) {
            actions.onRetry = {
                // Mid-turn, a retry would interleave with the running
                // turn; the toolbar used to hide it then.
                guard hub.sessions[ref.filePath]?.running != true else {
                    NSSound.beep()
                    return
                }
                let model = ChatModelChoice.remembered(for: ref.filePath)
                    ?? hub.sessions[ref.filePath]?.lastModel
                    ?? .fallback(for: ref.harness)
                handleSend(ref, text: ChatArchive.flatten(source), model: model)
            }
            if message.role == .user {
                actions.onEdit = {
                    NotificationCenter.default.post(
                        name: .houstonComposerSetDraft, object: nil,
                        userInfo: ["key": ref.filePath, "text": ChatArchive.flatten(source)]
                    )
                }
            }
        }
        if message.role == .assistant {
            actions.onBranch = {
                ChatRowActions.duplicate(ref, project: activeProject, asBranch: true)
            }
        }
        return actions
    }

    /// `flatten(message)` would be non-empty and not a rollover handoff
    /// brief, without flattening it (flatten leads with the first block).
    private static func isRetryable(_ message: ChatMessage) -> Bool {
        guard let first = message.blocks.first else { return false }
        if case let .text(text) = first, text.hasPrefix(ChatArchive.handoffNote) {
            return false
        }
        return message.blocks.contains { block in
            if case let .text(text) = block { return !text.isEmpty }
            return true
        }
    }

    private func handleSend(_ ref: ChatSessionRef, text: String, model: ChatModelChoice) {
        sendScrollTick += 1
        changesCard = nil
        if model.harness == ref.harness {
            hub.session(for: ref, project: activeProject)
                .send(text: text, model: model)
        } else {
            transplantAndSend(ref, text: text, model: model)
        }
    }

    private func transplantAndSend(
        _ ref: ChatSessionRef, text: String, model: ChatModelChoice
    ) {
        Task {
            let target = model.harness
            let project = activeProject
            let source = await Task.detached(priority: .userInitiated) {
                ChatArchive.transcript(ref)
            }.value
            // Long chats travel as handoff brief + verbatim tail so the
            // target model doesn't ingest (or get billed for) the whole
            // history; short ones copy whole.
            var payload = source
            if ChatArchive.flatSize(source) > ChatArchive.fullTransplantMax {
                let (chunks, tail) = ChatArchive.splitForHandoff(source)
                let brief = await ChatTitler.handoffBrief(chunks)
                    ?? "(The earlier part of this conversation was truncated "
                    + "in transfer. Ask the user for anything you're missing.)"
                payload = [ChatArchive.handoffMessage(brief: brief, from: ref.harness)]
                    + tail
            }
            let toExport = payload
            let exported = await Task.detached(priority: .userInitiated) { () -> (String, String)? in
                switch target {
                case .claude:
                    guard let id = ChatArchive.exportToClaude(toExport, projectPath: project)
                    else { return nil }
                    return (id, ChatArchive.claudeProjectDir(for: project) + "/" + id + ".jsonl")
                case .codex:
                    guard let id = ChatArchive.exportToCodex(toExport, projectPath: project),
                          let file = ChatArchive.codexRolloutPath(id: id) else { return nil }
                    return (id, file)
                case .gemini, .grok, .pi:
                    // exportToACP returns the file path; the id is its
                    // basename (Houston names it <id>.jsonl).
                    guard let file = ChatArchive.exportToACP(
                        toExport, projectPath: project, harness: target)
                    else { return nil }
                    let id = ((file as NSString).lastPathComponent as NSString)
                        .deletingPathExtension
                    return (id, file)
                }
            }.value
            guard let (id, file) = exported else {
                // Transplant failed — fall back to a fresh chat there.
                hub.draft(in: project, harness: target).send(text: text, model: model)
                selected = nil
                return
            }
            let newRef = ChatSessionRef(
                harness: target, filePath: file,
                title: ChatTitler.shared.displayTitle(ref), modified: Date()
            )
            selected = newRef
            reload(newRef)
            hub.adopt(file: file, harness: target, project: project, id: id)
                .send(text: text, model: model)
            NotificationCenter.default.post(
                name: .houstonChatRekeyed, object: nil,
                userInfo: ["project": project, "file": file]
            )
            ChatIndexStore.shared.refresh(project, force: true)
        }
    }

    /// Turn finished: absorb it into the transcript, then clear the live
    /// section (order matters — clearing first would flash the turn away).
    /// The CLI's turn-done event can beat its transcript flush, so the
    /// read retries until the file actually contains the finished turn —
    /// clearing against a stale read is what ate the first response.
    private func reloadThenClear(_ ref: ChatSessionRef, _ session: ChatAgentSession) {
        loadToken += 1
        let token = loadToken
        let userText = session.pendingUserText
        let finalText = Self.finalAssistantText(session)
        // Did this turn edit files? Offer to commit once it's absorbed.
        let edited = session.liveBlocks.contains { block in
            if case let .tool(call) = block { return call.kind == .edit || call.kind == .write }
            return false
        }
        if edited, session.lastError == nil {
            let project = activeProject
            let hint = userText.flatMap { ChatThread.question(ofUserText: $0) ?? $0 }
            Task {
                let count = await Task.detached(priority: .utility) {
                    GitActions.changedFiles(in: project).count
                }.value
                if count > 0, hub.sessions[ref.filePath]?.running != true {
                    withAnimation(Theme.quick) { changesCard = (count, hint) }
                }
            }
        }
        Task {
            var parsed: [ChatMessage] = []
            for attempt in 0..<15 {
                parsed = await Task.detached(priority: .userInitiated) {
                    ChatArchive.transcript(ref)
                }.value
                if Self.containsTurn(parsed, for: userText, finalText: finalText)
                    || attempt == 14 { break }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            // A queued send may already be running by now (the session
            // drains itself at turn end) — trim its exchange the same as
            // any other mid-turn read.
            // The clear is gated on the SAME token as the messages write:
            // clearing after a newer load superseded this one wiped the
            // live section while the on-screen transcript never received
            // the turn — the reply visibly vanished until the next reload.
            // A superseded absorb leaves the live section intact; whoever
            // owns the newer token re-absorbs (reload re-arms it).
            if token == loadToken {
                setMessages(committed(parsed, ref))
                session.dropCarried(absorbedBy: parsed)
                session.clearTurn()
                rolloverIfNeeded(ref, session)
            }
            ChatIndexStore.shared.refresh(activeProject, force: true)
        }
    }

    // MARK: - Context rollover

    /// Walk the rollover chain one segment back: prepend the superseded
    /// transcript above what's shown. The seam is deduped — rollover
    /// seeds the new session with the parent's verbatim tail, so the
    /// parent's trailing copies of those messages are dropped (showing
    /// them twice, adjacent, is exactly the confusion this view exists
    /// to avoid).
    private func expandChain(_ ref: ChatSessionRef) {
        let current = chainEarliest ?? ref.filePath
        guard let parentFile = meta.continuations[current] else { return }
        let parentRef = ChatSessionRef(
            harness: ref.harness, filePath: parentFile,
            title: "", modified: .distantPast
        )
        Task {
            let parsed = await Task.detached(priority: .userInitiated) {
                ChatArchive.transcript(parentRef)
            }.value
            guard let shown = messages, !parsed.isEmpty else { return }
            let headKeys = Set(shown.prefix(20).compactMap(Self.seamKey))
            var parent = parsed
            while let last = parent.last,
                  let key = Self.seamKey(last), headKeys.contains(key) {
                parent.removeLast()
            }
            setMessages(parent + shown)
            historyShown += parent.count + 1
            chainEarliest = parentFile
        }
    }

    /// Identity of a message across the rollover seam: role + the head
    /// of its first text run.
    private static func seamKey(_ message: ChatMessage) -> String? {
        for block in message.blocks {
            if case let .text(text) = block, !text.isEmpty {
                return (message.role == .user ? "u:" : "a:") + String(text.prefix(60))
            }
        }
        return nil
    }

    /// Fraction of the context window at which the chat rolls over.
    private static let rolloverFraction = 0.8

    /// Context-pressure rollover: past the threshold, the chat's history
    /// seals into a capsule and the conversation continues in a fresh
    /// session seeded with a handoff brief + the recent verbatim tail
    /// (plus the sealed transcript's path, so the model can read the
    /// full history on demand). To the user it's still "the one chat" —
    /// same title, same place — it just never fills up. Claude-only:
    /// codex publishes no cumulative usage to trigger on. Runs only
    /// between turns; a queued send postpones it to the next turn end.
    private func rolloverIfNeeded(_ ref: ChatSessionRef, _ session: ChatAgentSession) {
        guard ref.harness == .claude,
              session.phase == .idle,
              session.queued.isEmpty,
              let tokens = session.contextTokens,
              Double(tokens) >= Double(session.contextWindow) * Self.rolloverFraction
        else { return }
        Task {
            let project = activeProject
            let source = await Task.detached(priority: .userInitiated) {
                ChatArchive.transcript(ref)
            }.value
            guard !source.isEmpty else { return }
            let (chunks, tail) = ChatArchive.splitForHandoff(source)
            let brief = await ChatTitler.handoffBrief(chunks)
                ?? "(The earlier part of this conversation lives in the "
                + "attached transcript — read it for anything you're missing.)"
            let payload = [ChatArchive.handoffMessage(
                brief: brief, from: ref.harness, fullTranscript: ref.filePath
            )] + tail
            let exported = await Task.detached(priority: .userInitiated) { () -> (String, String)? in
                guard let id = ChatArchive.exportToClaude(payload, projectPath: project)
                else { return nil }
                return (id, ChatArchive.claudeProjectDir(for: project) + "/" + id + ".jsonl")
            }.value
            // Export failed → keep the old session; nothing changed.
            guard let (id, file) = exported else { return }
            // The chain presents as ONE chat: the new file takes the
            // chat's identity (title, pin ride along in
            // markContinuation), the old segment hides as superseded,
            // reachable via "Show earlier conversation".
            let title = ChatTitler.shared.displayTitle(ref)
            ChatTitler.shared.setCustomTitle(title, for: file)
            ChatMetaStore.shared.markContinuation(file, of: ref.filePath)
            hub.forget(file: ref.filePath)
            let newRef = ChatSessionRef(
                harness: .claude, filePath: file, title: title, modified: Date()
            )
            selected = newRef
            reload(newRef)
            // Warm the fresh session immediately, on the model the user
            // was just driving — the roll must not reintroduce the cold
            // start it exists to hide.
            hub.adopt(file: file, harness: .claude, project: project, id: id)
                .warmUp(model: session.lastModel ?? .fallback(for: .claude))
            NotificationCenter.default.post(
                name: .houstonChatRekeyed, object: nil,
                userInfo: ["project": project, "file": file]
            )
            ChatIndexStore.shared.refresh(project, force: true)
        }
    }

    /// The last chunk of assistant text the live turn holds — the marker
    /// that the transcript flush actually reached the end of the turn.
    private static func finalAssistantText(_ session: ChatAgentSession) -> String? {
        if !session.streamText.isEmpty { return session.streamText }
        for block in session.liveBlocks.reversed() {
            if case let .text(text) = block { return text }
        }
        return nil
    }

    /// Does the parsed transcript already hold the turn that just ended —
    /// the user's message followed by the turn's FINAL assistant text?
    /// Matching any assistant text is not enough: a turn's opening line
    /// flushes to disk before its tool calls run, so an early match let
    /// `clearTurn` wipe the still-unflushed tail of the response.
    private static func containsTurn(
        _ messages: [ChatMessage], for userText: String?, finalText: String?
    ) -> Bool {
        let index: Int
        if let userText, !userText.isEmpty {
            let needle = String(userText.prefix(60))
            guard let found = messages.lastIndex(where: { message in
                message.role == .user && message.blocks.contains { block in
                    if case let .text(text) = block { return text.contains(needle) }
                    return false
                }
            }) else { return false }
            index = found
        } else if let finalText, !finalText.isEmpty, !messages.isEmpty {
            // An autonomous turn: no user message, and its reply extends
            // the transcript's last message. Without this the absorb took
            // the first read as final and wiped a tail still unflushed.
            index = messages.count - 1
        } else {
            return !messages.isEmpty
        }
        // The stream is raw markdown but the parse splits fenced code into
        // `.code` blocks — a reply ENDING in code never matched a
        // text-only search, so every such turn burned the full retry loop
        // and then cleared against whatever the last read held. Compare in
        // a normalized space instead: fence lines dropped, whitespace
        // collapsed, text and code searched together.
        let tail = String(normalizedForMatch(finalText ?? "").suffix(60))
        return messages[index...].contains { message in
            guard message.role == .assistant else { return false }
            let flat = normalizedForMatch(
                message.blocks.compactMap { block -> String? in
                    switch block {
                    case let .text(text): text
                    case let .code(code, _): code
                    default: nil
                    }
                }.joined(separator: " ")
            )
            // A turn with no streamed text (tool-only, or one that
            // errored out) settles for any assistant text.
            return tail.isEmpty ? !flat.isEmpty : flat.contains(tail)
        }
    }

    /// Match space for stream-vs-parse comparison: fence lines gone
    /// (they exist only on the stream side), all whitespace runs a single
    /// space (block boundaries re-join differently than the raw stream).
    private static func normalizedForMatch(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

}

/// What the transcript derives from `messages` alone, built once per
/// change (`ChatBrowserView.setMessages`). It used to run on every body
/// pass of every mounted chat: thread stripping and counting over the
/// whole transcript, paragraph matching per anchor, and a full flatten of
/// every user turn and its reply for the jump dots.
struct TranscriptDerived {
    /// The main flow: thread exchanges stripped (they live in the panel).
    let flow: [ChatMessage]
    /// Per message id: its paragraphs' reply chips (block key → threads).
    /// Messages without threads are absent, so their rows compare cheap.
    let threadsByMessage: [String: [String: [(anchor: String, count: Int)]]]
    /// Jump-dot targets over `flow`: each user turn's flow index and id,
    /// plus the exchange head (question + reply) the hover preview reads.
    let dotTargets: [(index: Int, id: String, source: String)]

    static let empty = TranscriptDerived(flow: [], threadsByMessage: [:], dotTargets: [])

    private init(
        flow: [ChatMessage],
        threadsByMessage: [String: [String: [(anchor: String, count: Int)]]],
        dotTargets: [(index: Int, id: String, source: String)]
    ) {
        self.flow = flow
        self.threadsByMessage = threadsByMessage
        self.dotTargets = dotTargets
    }

    init(_ messages: [ChatMessage]) {
        let flow = ChatThread.strippingExchanges(messages)
        self.flow = flow
        // Reply chips hang off whichever paragraph CONTAINS each quote
        // (anchors can be any selected run of text).
        let blockThreads = ChatThread.blockThreads(
            counts: ChatThread.counts(in: messages), in: flow
        )
        var byMessage: [String: [String: [(anchor: String, count: Int)]]] = [:]
        if !blockThreads.isEmpty {
            for message in flow where message.role == .assistant {
                for block in message.blocks {
                    guard case let .text(text) = block else { continue }
                    let key = ChatThread.anchorKey(for: text)
                    if let threads = blockThreads[key] {
                        byMessage[message.id, default: [:]][key] = threads
                    }
                }
            }
        }
        threadsByMessage = byMessage
        var dots: [(index: Int, id: String, source: String)] = []
        for (index, message) in flow.enumerated() where message.role == .user {
            var source = "User: " + Self.head(message, 300)
            if index + 1 < flow.count, flow[index + 1].role == .assistant {
                source += "\nAssistant: " + Self.head(flow[index + 1], 200)
            }
            dots.append((index, message.id, source))
        }
        dotTargets = dots
    }

    /// The dots for the rows on screen (flow index >= `first`).
    func dots(from first: Int) -> [(id: String, source: String)] {
        dotTargets.filter { $0.index >= first }.map { (id: $0.id, source: $0.source) }
    }

    /// A message's prose head, `limit` characters: text and code blocks
    /// joined like `flatten`, stopping once enough is collected instead
    /// of flattening the whole (often huge) message.
    private static func head(_ message: ChatMessage, _ limit: Int) -> String {
        var out = ""
        for block in message.blocks {
            let piece: String
            switch block {
            case let .text(text): piece = text
            case let .code(code, _): piece = code
            default: continue
            }
            if !out.isEmpty { out += "\n\n" }
            out += piece.prefix(limit - min(out.count, limit))
            if out.count >= limit { break }
        }
        return String(out.prefix(limit))
    }
}

/// The floating composer bar's measured height — drives the transcript's
/// "fill the visible viewport" floor.
private struct ComposerHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 120
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}


// MARK: - Row actions

/// Chat actions shared by the sidebar's context menu and the browser
/// list's — rename, duplicate, copy; pin/archive live in `ChatMetaStore`.
@MainActor
enum ChatRowActions {
    static func promptRename(_ ref: ChatSessionRef) {
        let alert = NSAlert()
        alert.messageText = "Rename Chat"
        let field = NSTextField(string: ChatTitler.shared.displayTitle(ref))
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        // The title overlay is @Published — every list re-renders on it.
        ChatTitler.shared.setCustomTitle(name, for: ref.filePath)
    }

    /// A fork: the transcript re-exported as a fresh native session for
    /// the same harness, named "<title> copy".
    /// `asBranch` marks the copy as a fork of the original — same
    /// mechanics, but it reads as "this conversation diverges here" (the
    /// sidebar gives it the branch glyph) instead of a plain backup.
    static func duplicate(_ ref: ChatSessionRef, project: String, asBranch: Bool = false) {
        let title = ChatTitler.shared.displayTitle(ref)
            + (asBranch ? " branch" : " copy")
        Task.detached(priority: .userInitiated) {
            let messages = ChatArchive.transcript(ref)
            let file: String? = switch ref.harness {
            case .claude:
                ChatArchive.exportToClaude(messages, projectPath: project)
                    .map { ChatArchive.claudeProjectDir(for: project) + "/" + $0 + ".jsonl" }
            case .codex:
                ChatArchive.exportToCodex(
                    messages, projectPath: project, originator: "Houston-Fork"
                ).flatMap { ChatArchive.codexRolloutPath(id: $0) }
            case .gemini, .grok, .pi:
                ChatArchive.exportToACP(
                    messages, projectPath: project, harness: ref.harness)
            }
            await MainActor.run {
                if let file {
                    ChatTitler.shared.setCustomTitle(title, for: file)
                    if asBranch {
                        ChatMetaStore.shared.markBranch(file, of: ref.filePath)
                    }
                }
                ChatIndexStore.shared.refresh(project, force: true)
            }
        }
    }

    /// The whole conversation as markdown on the clipboard.
    static func copyTranscript(_ ref: ChatSessionRef) {
        Task.detached(priority: .userInitiated) {
            let text = markdown(ChatArchive.transcript(ref))
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }

    /// The conversation as a markdown document — what Copy Transcript
    /// puts on the clipboard and Share hands to the share sheet.
    nonisolated static func markdown(_ messages: [ChatMessage]) -> String {
        messages.map { message in
            let heading = message.role == .user ? "## User" : "## Assistant"
            let body = message.blocks.compactMap { block -> String? in
                switch block {
                case let .text(t): t
                case let .code(c, lang): "```" + (lang ?? "") + "\n" + c + "\n```"
                case let .tool(call): "*[\(call.chipText)]*"
                case let .capsule(title, _): "*[Capsule: \(title)]*"
                case let .fragment(title, _): "*[Fragment: \(title)]*"
                case let .image(path): "![image](\(path))"
                case .imageData: "*[attached image]*"
                }
            }.joined(separator: "\n\n")
            return heading + "\n\n" + body
        }.joined(separator: "\n\n")
    }

    /// Share: the transcript written as `<title>.md` in a temp folder,
    /// offered through the system share sheet (Messages, Mail, AirDrop,
    /// Notes…), anchored at the pointer. A file, not a string — a string
    /// item strips the title and lands as an unnamed blob.
    static func share(_ ref: ChatSessionRef) {
        let title = ChatTitler.shared.displayTitle(ref)
        Task.detached(priority: .userInitiated) {
            let text = markdown(ChatArchive.transcript(ref))
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("HoustonShares", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true
            )
            let safe = title.replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let file = dir.appendingPathComponent(
                (safe.isEmpty ? "Chat" : safe) + ".md"
            )
            guard (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil
            else { return }
            await MainActor.run {
                guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
                      let content = window.contentView else { return }
                let point = content.convert(
                    window.mouseLocationOutsideOfEventStream, from: nil
                )
                let anchor = NSRect(x: point.x, y: point.y, width: 1, height: 1)
                NSSharingServicePicker(items: [file])
                    .show(relativeTo: anchor, of: content, preferredEdge: .minY)
            }
        }
    }

    /// Move a chat to another project: re-exported as a native session in
    /// the destination's store (the same export Duplicate uses, pointed at
    /// the other project), title carried, then the original trashed. The
    /// CLIs key sessions by directory, so a move IS an export + remove —
    /// there's no in-place field to flip.
    static func move(
        _ ref: ChatSessionRef, from project: String, to destination: String,
        completion: @escaping @MainActor (String?) -> Void
    ) {
        let title = ChatTitler.shared.displayTitle(ref)
        let pinned = ChatMetaStore.shared.pinned.contains(ref.filePath)
        Task.detached(priority: .userInitiated) {
            let messages = ChatArchive.transcript(ref)
            let file: String? = switch ref.harness {
            case .claude:
                ChatArchive.exportToClaude(messages, projectPath: destination)
                    .map { ChatArchive.claudeProjectDir(for: destination) + "/" + $0 + ".jsonl" }
            case .codex:
                ChatArchive.exportToCodex(
                    messages, projectPath: destination, originator: "Houston-Move"
                ).flatMap { ChatArchive.codexRolloutPath(id: $0) }
            case .gemini, .grok, .pi:
                ChatArchive.exportToACP(
                    messages, projectPath: destination, harness: ref.harness)
            }
            await MainActor.run {
                if let file {
                    ChatTitler.shared.setCustomTitle(title, for: file)
                    if pinned { ChatMetaStore.shared.togglePin(file) }
                    ChatSessionHub.shared.forget(file: ref.filePath)
                    ChatMetaStore.shared.forget(ref.filePath)
                    CapsuleStore.shared.forget(file: ref.filePath)
                    try? FileManager.default.trashItem(
                        at: URL(fileURLWithPath: ref.filePath), resultingItemURL: nil
                    )
                    ChatIndexStore.shared.refresh(destination, force: true)
                }
                ChatIndexStore.shared.refresh(project, force: true)
                completion(file)
            }
        }
    }
}

// MARK: - Live turn




/// A held message: sent while a turn was running, shown dimmed on the
/// trailing edge (where the user's bubbles sit) until it's its turn.
/// The transcript's scroll indicator (2026-09-23 mock): a vertical rail
/// of dots, one per user turn. Rows near the pointer stretch into
/// horizontal pills — widest under the cursor, melting back to resting
/// circles a few rows out — with the hovered row wearing the preview
/// label pill. Click jumps the transcript to that turn. Long chats
/// sample down to `maxDots` rows, first and last turns always kept, so
/// the rail never outgrows the viewport.
private struct ChatScrollDots: View {
    /// Jump targets in transcript order: each user turn's message id
    /// plus the exchange text the hover preview is generated from.
    let targets: [(id: String, source: String)]
    let onJump: (String) -> Void

    /// The pointer's y within the rail — the bloom is a continuous
    /// function of this, so the swell GLIDES with the cursor instead of
    /// stepping row to row (the old integer pyramid).
    @State private var mouseY: CGFloat?
    @ObservedObject private var previewer = ChatDotPreviewer.shared

    private let maxDots = 24
    private let dotSize: CGFloat = 5
    private let rowHeight: CGFloat = 14

    /// Evenly sampled representatives when the chat has more turns than
    /// the rail has rows.
    private var capped: [(id: String, source: String)] {
        guard targets.count > maxDots else { return targets }
        let step = Double(targets.count - 1) / Double(maxDots - 1)
        return (0..<maxDots).map {
            targets[Int((Double($0) * step).rounded())]
        }
    }

    var body: some View {
        let rows = capped
        if rows.count >= 2 {
            // No spacing: each row is a full band, so the rail is one
            // contiguous hover surface tracked continuously.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, target in
                    row(index: index, target: target)
                        // A fixed hit zone wider than the grown row, so
                        // the bloom never flickers under its own dots.
                        .frame(width: 40, height: rowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { onJump(target.id) }
                        .zIndex(nearestIndex == index ? 1 : 0)
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(point):
                    mouseY = point.y
                case .ended:
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        mouseY = nil
                    }
                }
            }
        }
    }

    /// The row the pointer is on — wears the preview pill.
    private var nearestIndex: Int? {
        mouseY.map { min(max(Int($0 / rowHeight), 0), capped.count - 1) }
    }

    /// Gaussian of the pointer's vertical distance to this row's center:
    /// 1 under the cursor, melting smoothly to 0 a few rows away. The
    /// sigma spans ~4 rows so the swell reads as a wave, not a bump.
    private func falloff(_ index: Int) -> CGFloat {
        guard let mouseY else { return 0 }
        let center = (CGFloat(index) + 0.5) * rowHeight
        let d = (center - mouseY) / 56
        return exp(-d * d)
    }

    /// Pill grammar (the mock): each row is a capsule anchored on the
    /// rail's left edge that stretches RIGHTWARD as the pointer nears —
    /// resting rows sit as small circles, the hovered row is the widest
    /// pill, and the swell melts through the neighbors as a wave.
    private func row(index: Int, target: (id: String, source: String)) -> some View {
        let f = falloff(index)
        // Only the row UNDER the cursor lights up in full ink — every
        // other row stays the resting gray, even while it swells.
        let active = nearestIndex == index && mouseY != nil
        return HStack(spacing: 8) {
            // Invisible at rest (2026-12-19): a permanent column of gray
            // dots beside the text was decoration. The fixed hit strip
            // still takes the hover (only the fill fades), and the rail
            // fades in while the pointer is in it.
            Capsule()
                .fill(Theme.text.opacity(active ? 0.92 : (mouseY == nil ? 0 : 0.32)))
                .animation(Theme.quick, value: mouseY == nil)
                .frame(width: dotSize + 15 * f, height: dotSize + 2 * f)
                // The row band is fixed; the pill grows out of its
                // left edge.
                .frame(
                    width: dotSize + 20, height: rowHeight,
                    alignment: .leading
                )
            if nearestIndex == index, mouseY != nil {
                previewPill(target)
            }
        }
    }

    /// What this dot jumps to, as a floating on-device one-liner (raw
    /// text until the model answers). Never hit-testable — it must not
    /// steal the rail's hover.
    private func previewPill(_ target: (id: String, source: String)) -> some View {
        // A floating label: the floating surface as a pill, 12 / 500.
        Text(previewer.text(for: target.id, source: target.source))
            .font(Theme.Fonts.secondaryMedium)
            .foregroundStyle(Theme.foreground)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.popover).elevation(.md))
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            .frame(maxWidth: 320, alignment: .leading)
            .fixedSize()
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}



/// The composer's "+": a 32pt ghost icon button (`hoverBg` under the
/// pointer, `accent` pressed) and an instant "Add" tip above it (the
/// system tooltip waits about a second).
private struct ComposerAddButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon("plus", size: 16)
        }
        .buttonStyle(HoustonButtonStyle(
            variant: .ghost, size: .sm, hovered: hovered, square: true
        ))
        .onHover { hovered = $0 }
        .overlay(alignment: .top) {
            if hovered {
                TipCard(text: "Add")
                    .fixedSize()
                    .offset(y: -32)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Add")
    }
}

/// I-beam over the composer's input well. `pointerStyle` needs macOS 15;
/// on 14 the well keeps the arrow (the field itself still I-beams once
/// focused) rather than fighting AppKit's cursor rects.
private struct IBeamCursor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.horizontalText)
        } else {
            content
        }
    }
}

/// How full the model's context window is, in the composer's corner — so
/// a chat maxing out is visible before compaction hits. Claude only (the
/// session publishes no usage for codex) and hidden until usage lands;
/// same bar + color ramp as the terminal status strip.
private struct ContextMeter: View {
    @ObservedObject var session: ChatAgentSession
    /// Below this the meter stays hidden (the composer shows it from 50%:
    /// rollover at 80% is automatic, so an early meter is only noise).
    var minFraction: Double = 0
    /// The small one under the composer: a shorter, thinner bar and 11pt
    /// digits.
    var compact = false

    var body: some View {
        if let tokens = session.contextTokens, session.contextWindow > 0,
           Double(tokens) / Double(session.contextWindow) >= minFraction {
            let fraction = min(1, Double(tokens) / Double(session.contextWindow))
            HStack(spacing: compact ? 5 : 6) {
                ContextBar(
                    pct: fraction,
                    color: Theme.Context.color(for: fraction),
                    trackWidth: compact ? 32 : 56,
                    trackHeight: compact ? 3 : 4
                )
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(compact ? .system(size: 11) : Theme.Fonts.meta)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
            .help(
                "\(formatTokens(tokens)) of "
                + "\(formatTokens(session.contextWindow)) context used"
            )
        }
    }
}


// MARK: - Composer

/// A quoted fragment staged in the composer: the full marker-wrapped
/// quote for the send, a short label for the chip.
private struct StagedFragment: Identifiable {
    let id = UUID()
    let label: String
    let text: String

    /// The label out of the wire format's `[Fragment "…"]` first line.
    static func label(from text: String) -> String {
        guard let open = text.range(of: "[Fragment \""),
              let close = text.range(of: "\"", range: open.upperBound..<text.endIndex)
        else { return "fragment" }
        let label = String(text[open.upperBound..<close.lowerBound])
        return label.isEmpty ? "fragment" : label
    }
}

/// The chat input bar: image attach, model picker, send.
/// Half-typed composer text, kept per chat while the app runs — navigate
/// away and back and the draft is still there. In-memory by design:
/// drafts die with Houston, like sessions do.
@MainActor
enum ComposerDraftStore {
    static var texts: [String: String] = [:]
}

private struct ChatComposer: View {
    @Environment(\.chatIsActive) private var isActive
    let placeholder: String
    /// Menu selection before the user touches it — the session's harness.
    let initialModel: ChatModelChoice
    /// The chat's live session, when one exists — the send button turns
    /// into Stop while its turn runs.
    var runningSession: ChatAgentSession? = nil
    /// Projects the leading chip offers (nil hides the chip — a
    /// transcript's composer already belongs to a project). Home stands
    /// in for "no project".
    var projectChoices: [String]? = nil
    var selectedProject: String? = nil
    var onSelectProject: ((String) -> Void)? = nil
    /// Attached bars sit flush on the window's bottom edge — square
    /// bottom corners, no gap. The new-chat composer floats mid-sky and
    /// keeps the all-round radius.
    var attached: Bool = true
    /// Identity for draft persistence: half-typed text survives the
    /// composer unmounting (navigate away, come back) under this key,
    /// for as long as the app runs. nil = no persistence.
    var draftKey: String? = nil
    /// The project this composer belongs to — the model menu's "Default
    /// for <project>" writes the per-project default here. nil hides it.
    var projectPath: String? = nil
    /// The chat file whose model this composer remembers: a pick is
    /// written through the moment it's made, so it survives navigating
    /// away unsent. nil (new chat, draft) = picks are view state only.
    var rememberKey: String? = nil
    /// Where a pick goes when there's no session yet (the new-chat
    /// composer warms its draft with it). With a session, the pick goes
    /// straight to `ChatAgentSession.applyPick`.
    var onPickChange: ((ChatModelChoice) -> Void)? = nil
    let onSend: (String, ChatModelChoice) -> Void

    /// The draft, by REFERENCE: `@State` holding an ObservableObject
    /// doesn't subscribe, so typing re-renders only the views that
    /// observe it (the field, send button, completion list), never this
    /// body with its chips and menus. Nothing in `body` may read
    /// `draft.text`; actions read and write it freely. Likewise this view
    /// observes no store: the menus and notices that read stores are
    /// their own small views.
    @State private var draft = ComposerDraftModel()
    @State private var picked: ChatModelChoice?
    /// Explicitly chosen effort level (flag value); nil = no pick yet, in
    /// which case `activeEffort` falls back to the session's last-used
    /// level, then the harness default — the chip never reads "Default".
    @State private var effort: String?
    /// nil = follow the initial model's mode (the session's last send).
    @State private var permission: ChatPermissionMode?
    @State private var dropTargeted = false
    /// Images (or files) staged for the next send — shown as thumbnails,
    /// sent as quoted paths appended to the message text.
    @State private var attachments: [URL] = []
    /// Capsules staged for the next send — shown as chips, sent as their
    /// reference marker lines (which render back as chips).
    @State private var stagedCapsules: [ChatCapsule] = []
    /// Quoted fragments staged for the next send — shown as small chips
    /// (the full quote never touches the draft editor; big pasted text
    /// there made every keystroke re-run layout).
    @State private var stagedFragments: [StagedFragment] = []
    @FocusState private var inputFocused: Bool

    private var model: ChatModelChoice { picked ?? initialModel }
    private var activePermission: ChatPermissionMode {
        permission ?? initialModel.permission
    }

    /// The effort actually in force for the current model's harness —
    /// never nil while the harness has levels: an explicit pick wins, then
    /// the session's last-used level, then the harness default. The chip
    /// always names a real level, and that resolved level is what rides
    /// the send.
    private var activeEffort: (label: String, arg: String)? {
        let levels = ChatModelChoice.efforts(for: model.harness)
        guard !levels.isEmpty else { return nil }
        let chosen = effort ?? initialModel.effort
        return levels.first { $0.arg == chosen }
            ?? levels.first {
                $0.arg == ChatModelChoice.defaultEffort(for: model.harness)
            }
            ?? levels[0]
    }

    /// The model the next send will carry — exactly what `send` passes.
    private var resolvedPick: ChatModelChoice {
        model.applying(effort: activeEffort?.arg, permission: activePermission)
    }

    /// Get the agent process ready for the pick before the send needs it.
    private func pickChanged() {
        if let runningSession {
            runningSession.applyPick(resolvedPick)
        } else {
            onPickChange?(resolvedPick)
        }
    }

    private func rememberPick() {
        pickChanged()
        guard let key = rememberKey else { return }
        ChatModelChoice.remember(
            model.applying(effort: activeEffort?.arg, permission: activePermission),
            for: key
        )
    }

    /// A drop that couldn't become an attachment (unreadable image data)
    /// — shown inline above the input for a few seconds instead of
    /// failing silently.
    @State private var dropError: String?
    /// ⌘V with a picture (or files) on the pasteboard stages it like a
    /// drop; plain text pastes as usual.
    @State private var pasteMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The task list Claude pinned (`HoustonMCP` update_task_list,
            // or TodoWrite) rides above the input like the attachments:
            // in the composer, not the transcript, so it never shifts
            // the conversation as it updates.
            if let runningSession {
                PinnedTaskRow(session: runningSession, attached: attached)
            }
            // Staged capsules/fragments/images float ABOVE the input,
            // outside the composer's surface — the chips carry their own
            // chrome, so they read as riding on top of the bar.
            if !attachments.isEmpty || !stagedCapsules.isEmpty
                || !stagedFragments.isEmpty {
                attachmentRow
                    .modifier(AboveInputRow(attached: attached))
            }
            if let dropError {
                InlineNotice(kind: .error, title: dropError, message: "")
                    .modifier(AboveInputRow(attached: attached))
                    .transition(.opacity)
            }
            // Not connected / signed out: its own view, so the stores it
            // reads don't re-render the composer. The completion list is
            // NOT a row here: it floats over the transcript as an overlay
            // on the input card (`completionOverlay`), so the measured
            // composer height never changes while an @ query is open.
            ComposerNotices(
                model: model, attached: attached,
                project: effectiveProject, projectPath: projectPath
            )
            if attached {
                dockedBar
            } else {
                // The new-chat sky: the taller text-area card with send
                // at the bottom-right, the picker strip in its own bar
                // below. The card is the field box at radius xl (opaque
                // fill, 1pt input edge, xs shadow). NO focus ring: the
                // composer always has the keyboard, so a ring was a
                // permanent coloured glow. A text drag over it darkens
                // the edge a step.
                inputArea
                    .fieldSurface(
                        radius: Theme.Radius.xl,
                        hovered: dropTargeted,
                        fill: Theme.inputFill
                    )
                    .overlay(alignment: .topLeading) { completionOverlay }

                // The bar under the card, CENTERED: the attach "+" as its
                // own raised square, then the picker strip (project +
                // model, effort riding in the model chip) beside it.
                HStack(alignment: .center, spacing: 8) {
                    attachButton
                        .background(pickerFill)
                    HStack(alignment: .center, spacing: 4) { pickers }
                        .frame(height: Theme.Control.sm)
                        .background(pickerFill)
                }
                .frame(maxWidth: .infinity)
            }
        }
        // Text only (capsule/fragment chips, plain text): the ring is
        // the target hint for those. Images and files are the WINDOW's
        // drop (`MainWindowView`'s root onDrop + its "Drop image
        // anywhere" field) — declaring them here too made the window
        // target flicker off whenever the drag crossed the composer.
        // A delegate, not the closure form: a browser image drag carries
        // its URL as text too, and the closure form took those on the
        // text flavor alone — stealing the session from the window's
        // target and dropping the "Drop image anywhere" cue over the
        // composer (2026-09-27). validateDrop declines anything with an
        // image/file flavor so the window's delegate keeps it.
        .onDrop(of: [.image, .fileURL, .plainText], delegate: ComposerTextDropDelegate(
            targeted: $dropTargeted, perform: handleDrop
        ))
        // Draft persistence: restore on mount; the field mirrors every
        // edit into the in-memory store. Send clears the draft, and the
        // mirror removes the entry with it — so only genuinely unsent
        // text survives.
        .onAppear {
            if draft.text.isEmpty, let key = draftKey,
               let saved = ComposerDraftStore.texts[key] {
                draft.text = saved
            }
            if model.harness == .claude { CommandCatalog.prefetch(project: projectPath) }
            pickChanged()
        }
        .onChange(of: picked) { rememberPick() }
        .onChange(of: projectPath) { pickChanged() }
        // The approval card's "Auto" switched this chat's mode — follow it.
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonChatPermissionChanged)
        ) { note in
            guard let session = note.object as? ChatAgentSession,
                  session === runningSession,
                  let raw = note.userInfo?["mode"] as? String,
                  let mode = ChatPermissionMode(rawValue: raw) else { return }
            permission = mode
        }
        .onChange(of: effort) { rememberPick() }
        .onChange(of: permission) { rememberPick() }
        // Type-ready: a fresh composer (a project or chat just opened)
        // takes the keyboard, a click on a project/chat row re-asserts it,
        // and so does coming back to the window.
        .onAppear {
            focusInput()
            // A drop that landed while this chat wasn't on screen.
            drainPendingDrops()
            installPasteMonitor()
        }
        .onDisappear {
            if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
            pasteMonitor = nil
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonFocusComposer)
        ) { _ in focusInput() }
        .onChange(of: isActive) { _, active in
            guard active else { return }
            focusInput()
            drainPendingDrops()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
        ) { note in
            // Houston's main window only (not an alert or popover), and
            // never over another text field the user was typing in — an
            // activation restores that field's focus on its own.
            guard let window = note.object as? NSWindow, window.canBecomeMain,
                  !(window.firstResponder is NSTextView) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard !(window.firstResponder is NSTextView) else { return }
                focusInput()
            }
        }
        // A message's "Edit and resend": the text lands here for editing.
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonComposerSetDraft)
        ) { note in
            guard let key = note.userInfo?["key"] as? String, key == draftKey,
                  let text = note.userInfo?["text"] as? String else { return }
            draft.text = text
            focusInput()
        }
        // Capsule-view insert buttons route here; drags land via onDrop
        // instead.
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonComposerInsert)
        ) { note in
            guard isActive, let text = note.object as? String else { return }
            stageText(text)
        }
        // Drop results resolved off-main come back here (the provider
        // completions can't touch the composer — see ComposerDropLoader).
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonComposerStageDrop)
        ) { note in
            guard isActive else { return }
            if note.userInfo?["path"] != nil {
                drainPendingDrops()
            } else if let text = note.userInfo?["text"] as? String {
                stageText(text)
            } else if let error = note.userInfo?["error"] as? String {
                withAnimation(Theme.quick) { dropError = error }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    withAnimation(Theme.fast) { dropError = nil }
                }
            }
        }
        // Clicking a capsule on the shelf stages it as a chip here.
        .onReceive(
            NotificationCenter.default.publisher(for: .houstonComposerAttachCapsule)
        ) { note in
            guard isActive, let capsule = note.object as? ChatCapsule,
                  !stagedCapsules.contains(where: { $0.id == capsule.id })
            else { return }
            stagedCapsules.append(capsule)
            inputFocused = true
        }
        // A transcript's bar docks: full width, flush on the bottom edge.
        // The new-chat card floats in the transcript's 800 column.
        .padding(.horizontal, attached ? 0 : 20)
        .frame(maxWidth: attached ? .infinity : 800)
        .frame(maxWidth: .infinity)
        .padding(.bottom, attached ? 0 : 16)
        .padding(.top, 8)
        .onAppear { LocalModelStore.shared.refresh() }
    }

    /// A transcript's composer (2026-12-21): the rounded input card
    /// ("+" at its left, the field, send), and UNDER it, at the right, a
    /// quiet row with a small context meter and the model chip (effort
    /// inside it). That row is also what lifts the card off the window's
    /// bottom edge. The card is the field box at radius xl: opaque
    /// `inputFill`, a 1pt input edge and the xs shadow. NO focus ring:
    /// the composer always has the keyboard, so a ring was a permanent
    /// coloured glow; a text drag over it darkens the edge a step.
    private var dockedBar: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                attachButton
                    .padding(.leading, 6)
                inputArea
            }
            .fieldSurface(
                radius: Theme.Radius.xl,
                hovered: dropTargeted,
                fill: Theme.inputFill
            )
            .overlay(alignment: .topLeading) { completionOverlay }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                if let runningSession {
                    ContextMeter(session: runningSession, compact: true)
                }
                pickers
            }
            .padding(.horizontal, 4)
            .frame(height: Theme.Control.sm)
        }
        // The transcript's column width (800), centered under it.
        .frame(maxWidth: 800)
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        // The transcript scrolls BEHIND the composer. The page colour
        // from the card's middle down, so text slides under the card and
        // never shows through the row beneath it.
        .background {
            GeometryReader { geo in
                Theme.emptyStateBackground
                    .frame(height: max(0, geo.size.height - Self.cardMiddle))
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    /// From the composer's top to the middle of the resting card: its 6pt
    /// top padding plus half of 44.
    private static let cardMiddle: CGFloat = 28

    /// The `/` and `@` list, floating ABOVE the input card (its bottom on
    /// the card's top) over the transcript, so it never changes the
    /// composer's measured height.
    private var completionOverlay: some View {
        CompletionOverlay(draft: draft) { item in
            draft.accept(item)
            inputFocused = true
        }
        .alignmentGuide(.top) { $0[.bottom] + 6 }
        .zIndex(1)
    }

    private var attachButton: some View {
        ComposerAddButton(action: attachImage)
    }

    /// Project (new chat only) + the harness chip when it isn't the
    /// model's own CLI + the model chip. Its own equatable view, so a
    /// composer re-render rebuilds the menus only when a pick changed.
    private var pickers: some View {
        ComposerPickers(
            model: model,
            permission: activePermission,
            effort: activeEffort?.arg,
            effortLabel: activeEffort?.label,
            projectChoices: projectChoices,
            effectiveProject: effectiveProject,
            projectPath: projectPath,
            onSelectProject: onSelectProject,
            onPick: { picked = $0 },
            onEffort: { effort = $0 },
            onPermission: { permission = $0 },
            compact: attached
        )
        .equatable()
    }

    /// The text field with the controls riding inside: vertically
    /// centered on a transcript's bar (growing with the draft), send
    /// alone at the bottom-right on the taller new-chat card (its chips
    /// sit in the pill under the card).
    private var inputArea: some View {
        HStack(alignment: attached ? .center : .bottom, spacing: 0) {
            // The textarea: 12 / 16 around the text (8 from the "+" on a
            // transcript's bar), 44 tall at rest docked, 88 on the
            // new-chat card.
            inputField
                .padding(.leading, attached ? 8 : 16)
                .padding(.trailing, 4)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: attached ? 44 : 88)
                // The WHOLE padded area is the input: a click anywhere
                // on the card — the padding around the text, the empty
                // lines under it — focuses the field (only the inner
                // text well used to, so a click near the card's edge
                // did nothing). The send button sits above and keeps
                // its own click.
                .contentShape(Rectangle())
                .onTapGesture { inputFocused = true }
                // The cursor says so. NOT an onHover + NSCursor.set():
                // AppKit's cursor-rect pass resets the cursor on every
                // mouse move until the field is first responder, so
                // set() just flickered. pointerStyle is the
                // system-managed way.
                .modifier(IBeamCursor())
            HStack(spacing: 8) {
                SendSlot(
                    blank: draft.blank,
                    hasStaged: !attachments.isEmpty || !stagedCapsules.isEmpty
                        || !stagedFragments.isEmpty,
                    runningSession: runningSession,
                    onSend: send
                )
            }
            // The actions at the end: 6 in on the 44pt bar (concentric
            // with its radius), 12 from the new-chat card's corner.
            .padding(attached ? 6 : 12)
        }
    }

    /// Send while idle, Stop while the session's turn runs. Observes only
    /// the draft's blank flag, which flips on the first and last
    /// character, not on every keystroke.
    private struct SendSlot: View {
        @ObservedObject var blank: ComposerFlag
        let hasStaged: Bool
        let runningSession: ChatAgentSession?
        let onSend: () -> Void

        var body: some View {
            let disabled = blank.value && !hasStaged
            if let runningSession {
                SendStopButton(
                    session: runningSession, sendDisabled: disabled,
                    onSendTap: onSend
                )
            } else {
                SendGlyphButton(disabled: disabled, action: onSend)
            }
        }
    }

    private var effectiveProject: String {
        selectedProject ?? NSHomeDirectory()
    }

    /// Send while idle, Stop while the session's turn runs — one slot,
    /// observed so the swap tracks the stream live.
    private struct SendStopButton: View {
        @ObservedObject var session: ChatAgentSession
        let sendDisabled: Bool
        let onSendTap: () -> Void
        @State private var hovered = false

        var body: some View {
            if session.running {
                Button(action: { session.interrupt() }) {
                    LucideIcon("square", size: 14)
                }
                .buttonStyle(ComposerRoundButtonStyle(hovered: hovered))
                .onHover { hovered = $0 }
                .help("Stop this turn")
            } else {
                SendGlyphButton(disabled: sendDisabled, action: onSendTap)
            }
        }
    }

    private struct SendGlyphButton: View {
        let disabled: Bool
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            // Nothing to send: disabled, at 50%.
            Button(action: action) {
                LucideIcon("arrow-up", size: 16)
            }
            .buttonStyle(ComposerRoundButtonStyle(hovered: hovered && !disabled))
            .disabled(disabled)
            .opacity(disabled ? 0.5 : 1)
            .onHover { hovered = $0 }
        }
    }

    private var inputField: some View {
        ComposerInputField(
            draft: draft, placeholder: placeholder, focus: $inputFocused,
            harness: model.harness, projectPath: projectPath,
            draftKey: draftKey, runningSession: runningSession,
            onSubmit: send, onStage: stage
        )
        // Transcript bar: a single centered line (the card's 44pt
        // minHeight sets the resting height); more lines grow it, to 10.
        // New-chat card: a text AREA — the line sits at the top of the
        // well with open space under it (64 + the 12pt padding above and
        // below = the composer's 88). The whole well is the click target
        // for focus.
        .frame(minHeight: attached ? nil : 64, alignment: .topLeading)
    }

    /// Focus the field, and keep trying: right after a click on a sidebar
    /// row the table still holds first responder for a beat, and a focus
    /// set into a view that isn't mounted yet (a new chat's composer) is
    /// dropped. `inputFocused` reads the REAL focus, so a retry is a
    /// no-op once it took.
    private func focusInput() {
        guard isActive else { return }
        inputFocused = true
        for delay in [0.1, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if !inputFocused { inputFocused = true }
            }
        }
    }

    private func send() {
        let base = ComposerLists.outgoing(draft.text).trimmingCharacters(in: .whitespacesAndNewlines)
        // Attachments travel as file paths in the message text — both
        // CLIs read images straight off disk, same as the terminal.
        // Capsules lead as their marker lines, fragments as their marker
        // blocks (so the transcript renders both back as chips).
        let paths = attachments.map { url in
            url.path.contains(" ") ? "\"\(url.path)\"" : url.path
        }
        let body = ((base.isEmpty ? [] : [base]) + paths).joined(separator: " ")
        let parts = stagedCapsules.map(\.referenceText)
            + stagedFragments.map(\.text)
            + (body.isEmpty ? [] : [body])
        let text = parts.joined(separator: "\n")
        guard !text.isEmpty else { return }
        // Signed out of the model's service: keep the draft, open the way
        // in. The send would only fail.
        if let service = ConnectionStore.shared.blocked(for: model) {
            ConnectionStore.present(project: effectiveProject, service: service)
            return
        }
        draft.text = ""
        // Clear the persisted copy HERE, not via the onChange mirror: on a
        // new chat, `onSend` swaps this composer out synchronously (sky →
        // draft view), so the mirror never runs and the next composer —
        // same "new:<project>" key — restored the just-sent prompt.
        if let key = draftKey { ComposerDraftStore.texts[key] = nil }
        attachments = []
        stagedCapsules = []
        stagedFragments = []
        // The resolved level, not the raw pick — the send carries exactly
        // what the chip shows, so an explicit flag always reaches the CLI.
        onSend(text, model.applying(
            effort: activeEffort?.arg, permission: activePermission
        ))
    }

    /// The bar's surface: the input card's own (opaque field fill, 1pt
    /// input edge, xs shadow) at a control's radius. Shared by the attach
    /// square and the picker strip so they read as a set with the card.
    private var pickerFill: some View {
        SurfaceShape(
            fill: Theme.inputFill, stroke: Theme.inputBorder,
            radius: Theme.Radius.md, elevation: .xs
        )
    }

    private func attachImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stage(url)
    }

    private func stage(_ url: URL) {
        guard !attachments.contains(url) else { return }
        attachments.append(url)
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif",
        "tiff", "tif", "bmp", "svg",
    ]

    /// A file dropped ON the text field itself bypasses the composer's
    /// onDrop: AppKit's field editor accepts the drag and inserts the raw
    /// path as text. Sweep the draft for lines that are existing image
    /// files and promote them to attachment thumbnails, so a drop reads
    /// the same no matter where on the composer it lands. Only called for
    /// an edit that inserted several characters at once (a drop or a
    /// paste): a typed keystroke can't complete an existing path, so
    /// typing never pays for the sweep. nil = nothing to promote.
    fileprivate static func droppedImagePaths(
        in text: String
    ) -> (images: [URL], kept: String)? {
        guard text.contains("/") else { return nil }
        var kept: [String] = []
        var images: [URL] = []
        for line in text.components(separatedBy: .newlines) {
            var path = line.trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("file://"), let url = URL(string: path) {
                path = url.path
            }
            path = (path as NSString).expandingTildeInPath
            if path.hasPrefix("/"),
               imageExtensions.contains(
                   (path as NSString).pathExtension.lowercased()),
               FileManager.default.fileExists(atPath: path) {
                images.append(URL(fileURLWithPath: path))
            } else {
                kept.append(line)
            }
        }
        guard !images.isEmpty else { return nil }
        return (images, kept.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Staged capsule/fragment chips and file thumbnails, each removable
    /// before the send.
    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(stagedCapsules) { capsule in
                    CapsuleChip(
                        title: capsule.shortTitle, file: capsule.sourceFile,
                        onRemove: {
                            stagedCapsules.removeAll { $0.id == capsule.id }
                        }
                    )
                }
                ForEach(stagedFragments) { fragment in
                    FragmentChip(
                        title: fragment.label,
                        onRemove: {
                            stagedFragments.removeAll { $0.id == fragment.id }
                        }
                    )
                }
                ForEach(attachments, id: \.self) { url in
                    ZStack(alignment: .topTrailing) {
                        AttachmentThumb(url: url)
                        Button {
                            attachments.removeAll { $0 == url }
                        } label: {
                            // The inverse surface, so it reads on any
                            // picture: a `foreground` dot, `background` ✕.
                            LucideIcon("x", size: 12)
                                .foregroundStyle(Theme.background)
                                .frame(width: 16, height: 16)
                                .background(Circle().fill(Theme.foreground))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .help("Remove")
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    /// Reference text (a dragged capsule or fragment, an insert button)
    /// stages as a chip — never into the draft editor, where a 6KB quote
    /// slowed every keystroke (layout over all of
    /// it). Plain dropped text still joins the draft.
    private func stageText(_ text: String) {
        if text.hasPrefix("[Capsule \""),
           let capsule = CapsuleStore.shared.capsules
               .first(where: { $0.referenceText == text }) {
            if !stagedCapsules.contains(where: { $0.id == capsule.id }) {
                stagedCapsules.append(capsule)
            }
            inputFocused = true
        } else if text.hasPrefix("[Fragment \"") {
            stagedFragments.append(StagedFragment(
                label: StagedFragment.label(from: text), text: text
            ))
            inputFocused = true
        } else {
            appendToDraft(text)
        }
    }

    private func appendToDraft(_ text: String) {
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.text = trimmed.isEmpty ? text : trimmed + "\n\n" + text
        inputFocused = true
    }

    /// Dropped files stage as attachments; raw image data (a drag from a
    /// browser or a screenshot thumbnail) is saved to a temp PNG first;
    /// dropped text stages capsules/fragments as chips, else appends to
    /// the draft.
    /// Text-only drops (capsule/fragment chips, plain text) for the
    /// composer; image and file flavors are declined so they fall through
    /// to the window-wide image drop.
    private struct ComposerTextDropDelegate: DropDelegate {
        @Binding var targeted: Bool
        let perform: ([NSItemProvider]) -> Bool

        // Images and files are taken here too (2026-12-15): a nested
        // drop target that declines a drag still owns its area, so
        // declining them left a dead zone over the input. The window's
        // "drop anywhere" cue stays up across it (`ImageDragHold`).
        private func carriesMedia(_ info: DropInfo) -> Bool {
            info.hasItemsConforming(to: [.image, .fileURL])
        }

        func validateDrop(info: DropInfo) -> Bool {
            carriesMedia(info) || info.hasItemsConforming(to: [.plainText])
        }

        func dropEntered(info: DropInfo) {
            // The ring is the text-drop hint; media shows the window cue.
            if !carriesMedia(info) { targeted = true }
        }
        func dropExited(info: DropInfo) { targeted = false }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: .copy)
        }

        func performDrop(info: DropInfo) -> Bool {
            targeted = false
            if carriesMedia(info) {
                return perform(info.itemProviders(for: [.image, .fileURL]))
            }
            return perform(info.itemProviders(for: [.plainText]))
        }
    }

    private func drainPendingDrops() {
        guard isActive else { return }
        let paths = PendingComposerDrops.paths
        guard !paths.isEmpty else { return }
        PendingComposerDrops.paths = []
        for path in paths { stage(URL(fileURLWithPath: path)) }
    }

    private func installPasteMonitor() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard inputFocused,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v",
                  let staged = ComposerPaste.stage(from: .general)
            else { return event }
            for path in staged { stage(URL(fileURLWithPath: path)) }
            return nil
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        // Delegated to a FILE-SCOPE nonisolated type on purpose: closure
        // literals born anywhere inside this MainActor view keep getting
        // MainActor-inferred regardless of annotations or bodies —
        // 1.0.33 shipped them @Sendable, 1.0.34 shipped statics-only
        // bodies, and BOTH still trapped on the provider's queue. See
        // ComposerDropLoader.
        ComposerDropLoader.load(providers)
    }

    /// One staged attachment: the image itself when it decodes, else the
    /// file's Finder icon (non-image drops stage too).
    private struct AttachmentThumb: View {
        let url: URL

        var body: some View {
            Group {
                if let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            ImageLightbox.show(image, openInPreview: {
                                NSWorkspace.shared.open(url)
                            })
                        }
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .help((url.path as NSString).abbreviatingWithTildeInPath)
        }
    }

}

// MARK: - Composer pieces (each reads only what it draws)

/// A Bool other views can observe without observing what drives it.
@MainActor
final class ComposerFlag: ObservableObject {
    @Published var value: Bool
    init(_ value: Bool) { self.value = value }
}

/// The composer's draft and its completion list. Held by reference so
/// typing invalidates only the views observing it: the field, the
/// completion overlay and (through `blank`, which flips on the first and
/// last character only) the send button.
@MainActor
final class ComposerDraftModel: ObservableObject {
    @Published var text = "" {
        didSet {
            // Early exit: one character in for a draft that starts with
            // text, instead of trimming the whole draft per keystroke.
            let isBlank = !text.contains { !$0.isWhitespace }
            if blank.value != isBlank { blank.value = isBlank }
        }
    }
    /// Slash / @ completions for the token being typed (see
    /// `ComposerCompletions`); empty = no list.
    @Published var completions: [ComposerCompletion] = []
    @Published var completionIndex = 0
    let blank = ComposerFlag(true)
    /// The draft's UTF-16 length before the last edit: a jump of more
    /// than one character is a drop or a paste. Not published.
    var lastLength = 0

    /// Re-derive the completion list for the token at the end of the
    /// draft. Slash commands are the harness's; files are the project's.
    func refreshCompletions(harness: ChatHarness, project: String?) {
        guard let context = CompletionContext.detect(in: text) else {
            if !completions.isEmpty { completions = [] }
            return
        }
        let items = ComposerCompletions.items(
            for: context, harness: harness, project: project
        )
        if items != completions {
            completions = items
            completionIndex = 0
        }
    }

    /// Replace the typed token with the pick (+ a space) and close the list.
    func accept(_ item: ComposerCompletion) {
        guard let context = CompletionContext.detect(in: text) else {
            completions = []
            return
        }
        let trigger = item.kind == .command ? "/" : "@"
        text.replaceSubrange(context.range, with: trigger + item.insert + " ")
        completions = []
    }

    var selectedCompletion: ComposerCompletion? {
        completions.isEmpty ? nil : completions[min(completionIndex, completions.count - 1)]
    }
}

/// The composer's text field and its keys. The ONLY view that re-renders
/// per keystroke (with the completion overlay); everything per edit is
/// bounded by the current token, except the drop sweep, which runs only
/// for a multi-character insert.
private struct ComposerInputField: View {
    @ObservedObject var draft: ComposerDraftModel
    let placeholder: String
    var focus: FocusState<Bool>.Binding
    let harness: ChatHarness
    let projectPath: String?
    let draftKey: String?
    let runningSession: ChatAgentSession?
    let onSubmit: () -> Void
    let onStage: (URL) -> Void

    var body: some View {
        TextField(
            placeholder, text: $draft.text,
            prompt: Text(placeholder).foregroundStyle(Theme.mutedForeground),
            axis: .vertical
        )
            .textFieldStyle(.plain)
            .font(Theme.Fonts.body)
            .lineLimit(1...10)
            .focused(focus)
            .onSubmit(onSubmit)
            // Shift+Enter breaks the line; plain Enter still submits
            // via onSubmit.
            .onKeyPress(keys: [.return], phases: .down) { press in
                if press.modifiers.contains(.command),
                   let session = runningSession, let held = session.queued.last {
                    session.sendQueuedNow(held.id)
                    return .handled
                }
                if let item = draft.selectedCompletion, !press.modifiers.contains(.shift) {
                    accept(item)
                    return .handled
                }
                guard press.modifiers.contains(.shift) else { return .ignored }
                if ComposerLists.continueList() { return .handled }
                // At the caret, not the end: text after it moves to
                // the new line.
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    draft.text += "\n"
                }
                return .handled
            }
            .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")], phases: .down) { press in
                let back = press.key == KeyEquivalent("\u{19}") || press.modifiers.contains(.shift)
                if !back, let item = draft.selectedCompletion {
                    accept(item)
                    return .handled
                }
                return ComposerLists.indent(outdent: back) ? .handled : .ignored
            }
            .onKeyPress(.upArrow) {
                let count = draft.completions.count
                guard count > 0 else { return .ignored }
                draft.completionIndex = (draft.completionIndex - 1 + count) % count
                return .handled
            }
            .onKeyPress(.downArrow) {
                let count = draft.completions.count
                guard count > 0 else { return .ignored }
                draft.completionIndex = (draft.completionIndex + 1) % count
                return .handled
            }
            .onKeyPress(.escape) {
                if !draft.completions.isEmpty {
                    draft.completions = []
                    return .handled
                }
                if let session = runningSession, let held = session.queued.last {
                    session.cancelQueued(held.id)
                    return .handled
                }
                return .ignored
            }
            .onChange(of: draft.text) { _, text in edited(text) }
            // A file or command list landed off-main: re-run an open query.
            .onReceive(ComposerCompletions.updated) { key in
                guard key == (projectPath ?? ""),
                      CompletionContext.detect(in: draft.text) != nil else { return }
                draft.refreshCompletions(harness: harness, project: projectPath)
            }
    }

    private func accept(_ item: ComposerCompletion) {
        draft.accept(item)
        focus.wrappedValue = true
    }

    private func edited(_ text: String) {
        let length = text.utf16.count
        let inserted = length - draft.lastLength
        draft.lastLength = length
        if inserted == 1, focus.wrappedValue { ComposerLists.promoteBullet() }
        if inserted > 1, let found = ChatComposer.droppedImagePaths(in: text) {
            for url in found.images { onStage(url) }
            // Re-enters here with a shorter draft (no sweep), which
            // mirrors and refreshes.
            draft.text = found.kept
            return
        }
        if let key = draftKey {
            ComposerDraftStore.texts[key] = text.isEmpty ? nil : text
        }
        draft.refreshCompletions(harness: harness, project: projectPath)
    }
}

/// The `/` / `@` list over the input card.
private struct CompletionOverlay: View {
    @ObservedObject var draft: ComposerDraftModel
    let onPick: (ComposerCompletion) -> Void

    var body: some View {
        if !draft.completions.isEmpty {
            CompletionListView(
                items: draft.completions,
                selected: min(draft.completionIndex, draft.completions.count - 1),
                onPick: onPick
            )
        }
    }
}

/// "OpenAI isn't connected" / "Claude is signed out" above the input.
/// Its own view so the auth stores it reads re-render only this.
private struct ComposerNotices: View {
    let model: ChatModelChoice
    let attached: Bool
    let project: String
    let projectPath: String?
    @ObservedObject private var connections = ConnectionStore.shared
    @ObservedObject private var claudeAuth = ClaudeAuthStore.shared

    var body: some View {
        // The picked model's service (OpenAI, Grok, Gemini…) isn't
        // signed in: say so before the send, with the way in.
        if let service = connections.blocked(for: model),
           service != .claude || connections.isInstalled(service) == false {
            // The alert shape (`InlineNotice`'s) with its action at the
            // end: card fill, 1pt border, radius lg, the 3pt tone bar.
            HStack(spacing: 12) {
                LucideIcon("key", size: 16)
                    .foregroundStyle(Theme.warning)
                Text(connections.isInstalled(service) == false
                    ? "\(service.name) isn\u{2019}t installed."
                    : "\(service.name) isn\u{2019}t connected.")
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.foreground)
                Spacer(minLength: 8)
                HoustonButton(title: "Set up \(service.name)", variant: .outline) {
                    ConnectionStore.present(project: project, service: service)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
            .cardSurface(radius: Theme.Radius.lg, flat: true)
            .accentBar(Theme.warning, radius: Theme.Radius.lg)
            .modifier(AboveInputRow(attached: attached))
            .transition(.opacity)
        }
        // Signed out of Claude (the CLI's own `auth status` says so):
        // say it before the send fails, with the way back in.
        if model.harness == .claude, claudeAuth.loggedIn == false {
            HStack(spacing: 12) {
                LucideIcon("key", size: 16)
                    .foregroundStyle(Theme.warning)
                Text("Claude is signed out.")
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.foreground)
                LinkButton(title: "Sign in again") {
                    claudeAuth.signIn(project: projectPath ?? NSHomeDirectory())
                }
                .help("Opens the project's terminal and runs claude /login")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(radius: Theme.Radius.lg, flat: true)
            .accentBar(Theme.warning, radius: Theme.Radius.lg)
            .modifier(AboveInputRow(attached: attached))
            .transition(.opacity)
        }
    }
}

/// The composer's pickers: the project chip (new chat only), a harness
/// chip ONLY when the model runs on a CLI that isn't its own (Pi), and
/// ONE model chip ("Opus 5.5 · High") whose menu carries the providers,
/// effort, which CLI runs it, permissions and the project default.
/// Equatable on the picks, so a composer re-render skips it. The menus'
/// rows are built when a menu opens (`DropdownMenu`), from the picks and
/// the stores as they are then.
private struct ComposerPickers: View, Equatable {
    let model: ChatModelChoice
    let permission: ChatPermissionMode
    let effort: String?
    let effortLabel: String?
    let projectChoices: [String]?
    let effectiveProject: String
    let projectPath: String?
    let onSelectProject: ((String) -> Void)?
    let onPick: (ChatModelChoice) -> Void
    let onEffort: (String) -> Void
    let onPermission: (ChatPermissionMode) -> Void
    /// Under a transcript's input: quiet 24pt chips in 12pt muted text.
    /// The new-chat strip keeps the 32pt ones.
    var compact = false

    @ObservedObject private var localModels = LocalModelStore.shared
    @ObservedObject private var providerAuth = ProviderAuthStore.shared
    /// Read when the model menu opens (the refreshed list, "Refreshing…").
    @ObservedObject private var modelCatalog = ModelCatalog.shared

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.model == b.model && a.permission == b.permission
            && a.effort == b.effort && a.effortLabel == b.effortLabel
            && a.projectChoices == b.projectChoices
            && a.effectiveProject == b.effectiveProject
            && a.projectPath == b.projectPath && a.compact == b.compact
    }

    var body: some View {
        HStack(spacing: 4) {
            if let projectChoices { projectMenu(projectChoices) }
            if model.harness == .pi { harnessMenu }
            modelMenu
        }
    }

    /// Effort rides the model chip, except for local models (the local
    /// server decides) and ACP harnesses (no effort flag).
    private var effortLevels: [(label: String, arg: String)] {
        model.provider == nil ? ChatModelChoice.efforts(for: model.harness) : []
    }

    /// A menu's trigger as a 32pt ghost control: 14 / 500, a 12pt muted
    /// chevron, `hoverBg` under the pointer (`ChipHoverWash`).
    private func chip(_ text: String, tint: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(compact ? Theme.Fonts.secondaryMedium : Theme.Fonts.bodyMedium)
                .foregroundStyle(tint ?? (compact ? Theme.mutedForeground : Theme.foreground))
                .lineLimit(1)
            LucideIcon("chevrons-up-down", size: compact ? 11 : 12)
                .foregroundStyle(tint ?? Theme.mutedForeground)
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? Theme.Control.xs : Theme.Control.sm)
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }

    /// Where the chat runs — the leading chip on a new chat. Home stands
    /// in for "no project".
    private func projectMenu(_ choices: [String]) -> some View {
        DropdownMenu {
            .radio("No project", selected: effectiveProject == NSHomeDirectory()) {
                onSelectProject?(NSHomeDirectory())
            }
            .separator
            for path in choices {
                .radio((path as NSString).lastPathComponent, selected: effectiveProject == path) {
                    onSelectProject?(path)
                }
            }
        } label: { open in
            chip(effectiveProject == NSHomeDirectory()
                ? "No project"
                : (effectiveProject as NSString).lastPathComponent)
                .background(ChipHoverWash(lit: open))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Project this chat runs in")
    }

    /// The one chip: every model across the harnesses (picking one
    /// selects its harness), with effort, the CLI choice, the permission
    /// modes and the project default riding along. The rows are built
    /// when the menu opens, so they read the stores and settings as they
    /// are then.
    private var modelMenu: some View {
        let levels = effortLevels
        let label = levels.isEmpty || effortLabel == nil
            ? model.label : "\(model.label) \u{00B7} \(effortLabel!)"
        return DropdownMenu {
            // One submenu per provider, each carrying its own sign-in
            // path at the bottom.
            .submenu("Claude") {
                for choice in ChatModelChoice.claude {
                    modelItem(choice)
                }
                // Read as the menu opens. Signing out or switching accounts
                // is the CLI's own business.
                if ClaudeAuthStore.shared.loggedIn != true {
                    .separator
                    .item("Sign in to Claude…") { providerAuth.signInClaude() }
                }
            }
            .submenu("OpenAI") {
                for choice in ChatModelChoice.openAI {
                    modelItem(choice)
                }
                .separator
                if providerAuth.codexSignedIn {
                    .item("Sign out of OpenAI…") { providerAuth.signOutOpenAI() }
                } else {
                    .item("Sign in to OpenAI…") { providerAuth.signInOpenAI() }
                }
            }
            for provider in ChatProvider.cloud {
                cloudProviderMenu(provider)
            }
            // Only with models to pick: a disabled "not installed" row
            // is a dead end.
            if !localModels.mlxModels.isEmpty {
                .submenu("MLX Core") {
                    for name in localModels.mlxModels {
                        modelItem(.mlx(name))
                    }
                }
            }
            // Effort, the CLI and the permission modes each sit one level
            // down: flat, the menu ran to about 700pt against the menu's
            // 360pt cap, and scrolled.
            .separator
            if !levels.isEmpty {
                // No "Default" entry — the chip always names a real level
                // (activeEffort resolves the CLI's default), so an opaque
                // "whatever the CLI decides" option would only hide it.
                .submenu("Effort") {
                    for level in levels {
                        .radio(level.label, selected: effort == level.arg) {
                            onEffort(level.arg)
                        }
                    }
                }
            }
            // Only when the model CAN hop (to Pi, or from Pi back home);
            // a model with one possible CLI has nothing to choose here.
            if harnessOptions.count > 1, model.harness != .pi {
                .submenu("Run with") { harnessItems }
            }
            .submenu("Permissions") {
                if model.harness == .claude {
                    // Spawn-time flag: a change respawns the warm process
                    // on the next pick (it's part of `claudeKey`).
                    .check(
                        "Claude in Chrome",
                        subtitle: "Lets Claude use your Chrome through its extension",
                        isOn: HoustonSettings.read().chatChrome
                    ) {
                        var settings = HoustonSettings.read()
                        settings.chatChrome.toggle()
                        HoustonSettings.write(settings)
                        onPermission(permission)
                    }
                    .separator
                }
                for mode in ChatPermissionMode.offered(for: model.harness) {
                    .radio(mode.label, subtitle: mode.detail, selected: permission == mode) {
                        onPermission(mode)
                    }
                }
            }
            .separator
            .submenu("Manage") {
                if let projectPath {
                    // The picked model becomes what NEW chats in this
                    // project open on. Unchecking clears it (back to the
                    // harness default). (Named in full: a leading dot
                    // here would chain onto the `let` above it.)
                    let isDefault = ChatModelChoice.projectDefault(for: projectPath)
                        .map { $0.matchesDefault(model) } ?? false
                    MenuEntry.check(
                        "Default for \((projectPath as NSString).lastPathComponent)",
                        subtitle: "New chats here start on \(model.label)",
                        isOn: isDefault
                    ) {
                        ChatModelChoice.setProjectDefault(isDefault ? nil : model, for: projectPath)
                    }
                    MenuEntry.separator
                }
                .item("Connections…") {
                    ConnectionStore.present(project: effectiveProject)
                }
                // Pulls models.json from the repo and overlays the Claude /
                // OpenAI lists — how a new model arrives without an app
                // update.
                .item(
                    modelCatalog.refreshing ? "Refreshing model list…" : "Refresh Model List",
                    enabled: !modelCatalog.refreshing
                ) {
                    modelCatalog.refresh()
                }
            }
        } label: { open in
            chip(label, tint: permission == .full ? Theme.textWarning : nil)
                .background(ChipHoverWash(lit: open))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Model, effort, and what it may do without asking")
    }

    /// A cloud provider's submenu: its usable models (the provider's API
    /// speaks the Responses wire codex needs), with sign-in / sign-out at
    /// the bottom. Sign-in opens the provider's console in the browser;
    /// the key pastes back into Houston.
    private func cloudProviderMenu(_ provider: ChatProvider) -> MenuEntry {
        .submenu(provider.name) {
            for m in provider.models {
                // Signed out is NOT a reason to disable: picking it opens
                // the Connections dialog instead of dead-ending.
                modelItem(
                    ChatModelChoice(
                        label: m.label, harness: provider.harness, arg: m.arg,
                        provider: provider.id
                    ),
                    enabled: provider.compatible
                )
            }
            .separator
            if providerAuth.signedIn(provider.id) {
                .item("Sign out of \(provider.name)") {
                    providerAuth.clearKey(for: provider.id)
                }
            } else if provider.harness == .gemini {
                // Gemini: real browser OAuth through its CLI's ACP surface;
                // the key console stays as the fallback.
                .item("Sign in with Google…") { providerAuth.signInGemini() }
                .item("Use an API Key…") { providerAuth.beginSignIn(provider) }
            } else if provider.harness == .grok {
                // Grok Build owns its own browser OAuth (`grok login`).
                .item("Sign in to Grok…") {
                    PromptDelivery.login(.grok, project: effectiveProject)
                }
            } else {
                .item("Sign in to \(provider.name)…") {
                    providerAuth.beginSignIn(provider)
                }
            }
        }
    }

    /// A model's row: the dot sits on the current pick.
    private func modelItem(_ choice: ChatModelChoice, enabled: Bool = true) -> MenuEntry {
        .radio(choice.label, selected: model == choice, enabled: enabled) {
            onPick(choice)
            // A model whose service is signed out opens the way in.
            if let service = ConnectionStore.shared.blocked(for: choice) {
                ConnectionStore.present(project: effectiveProject, service: service)
            }
        }
    }

    /// The chip shown only while the model runs on Pi: back to its own
    /// CLI, or Pi's setup.
    private var harnessMenu: some View {
        DropdownMenu {
            harnessItems
        } label: { open in
            chip(Self.harnessLabel(model.harness))
                .background(ChipHoverWash(lit: open))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Which CLI runs this chat (Pi runs any model it carries)")
    }

    /// The CLIs this model can run on right now: its own, and Pi when Pi
    /// carries it (or its native CLI when it's on Pi).
    private var harnessOptions: [(harness: ChatHarness, model: ChatModelChoice)] {
        ChatHarness.allCasesInMenuOrder.compactMap { harness in
            Self.convert(model, to: harness).map { (harness, $0) }
        }
    }

    @MenuBuilder
    private var harnessItems: [MenuEntry] {
        for option in harnessOptions {
            .radio(Self.harnessLabel(option.harness), selected: model.harness == option.harness) {
                onPick(option.model)
            }
        }
        .separator
        // Pi's auth is its own TUI (API keys or provider OAuth,
        // stored in ~/.pi) — the setup runs in a terminal pane.
        .item("Set up Pi…") {
            PromptDelivery.login(.pi, project: effectiveProject)
        }
    }

    /// The same model on another harness, when it can make the hop: a
    /// mapped model → Pi, and a Pi chat back to the model's native CLI.
    private static func convert(
        _ model: ChatModelChoice, to harness: ChatHarness
    ) -> ChatModelChoice? {
        if model.harness == harness { return model }
        if harness == .pi { return model.piEquivalent }
        if model.harness == .pi, let native = model.nativeEquivalent,
           native.harness == harness {
            return native
        }
        return nil
    }

    private static func harnessLabel(_ harness: ChatHarness) -> String {
        switch harness {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .grok: "Grok Build"
        case .pi: "Pi"
        }
    }
}

/// The hover wash behind a picker chip. Its own view behind the chip's
/// label, with its own state: hovering re-renders only this, never the
/// pickers it backs (`ComposerPickers` is equatable to stay out of the
/// composer's re-renders). `lit` keeps it on while the chip's menu is
/// open: one wash, never two stacked.
private struct ChipHoverWash: View {
    var lit = false
    @State private var hovered = false

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
            .fill(hovered || lit ? Theme.hoverBg : .clear)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// The composer's round 32pt action (send, stop) on the accent fill: it
/// mixes toward the page under the pointer and when pressed, and moves
/// 1pt down pressed, like every solid button.
private struct ComposerRoundButtonStyle: ButtonStyle {
    var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .foregroundStyle(Theme.ctaText)
            .frame(width: Theme.Control.sm, height: Theme.Control.sm)
            .background(
                Circle().fill(Theme.ctaFill)
                    .overlay(Circle().fill(
                        Theme.background.opacity(pressed ? 0.22 : hovered ? 0.12 : 0)
                    ))
            )
            .offset(y: pressed ? 1 : 0)
            .contentShape(Circle())
            .animation(Theme.quick, value: hovered)
    }
}

private extension ChatHarness {
    static let allCasesInMenuOrder: [ChatHarness] = [.claude, .codex, .gemini, .grok, .pi]
}

// MARK: - Drop loading (deliberately OUTSIDE any MainActor type)

/// Resolves composer drops on NSItemProvider's own queue and posts the
/// result back as `.houstonComposerStageDrop`. File-scope and fully
/// nonisolated ON PURPOSE: closure literals created inside the MainActor
/// composer kept getting MainActor-inferred no matter what (explicit
/// @Sendable, statics-only bodies — every variant trapped the runtime
/// isolation assertion when the provider invoked them off-main; six
/// crash logs across 1.0.31–1.0.34). Here there is no enclosing
/// isolation to inherit, so the closures are genuinely nonisolated.
enum ComposerDropLoader {
    @discardableResult
    static func load(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        // A drag carrying an image or a file (Finder, a browser image, a
        // screenshot thumbnail) usually carries a text flavor too — the
        // URL, the filename. Those never become draft text: the image
        // is the drop, and its text sibling is dropped on the floor.
        let carriesMedia = providers.contains {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(
                    forTypeIdentifier: UTType.fileURL.identifier, options: nil
                ) { item, _ in
                    let url: URL? = switch item {
                    case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
                    case let url as URL: url
                    default: nil
                    }
                    guard let url else { return }
                    post(["path": url.path])
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                handled = true
                // loadItem, NEVER loadDataRepresentation: the multi-arch
                // release pipeline (package.sh's `swift build --arch …`,
                // XCBuild) imports loadDataRepresentation's completion as
                // @MainActor @Sendable — the debug build does NOT — so
                // every closure passed to it trapped off-main in RELEASE
                // builds only (mangling `YbScMYc` in the shipped binary,
                // `Ybc` in debug; that's why 1.0.31–1.0.35 all crashed
                // while every dev build worked). loadItem's completion
                // imports clean in both.
                provider.loadItem(
                    forTypeIdentifier: UTType.image.identifier, options: nil
                ) { item, _ in
                    let data: Data? = switch item {
                    case let data as Data: data
                    case let url as URL: try? Data(contentsOf: url)
                    case let image as NSImage: image.tiffRepresentation
                    default: nil
                    }
                    guard let data else {
                        post(["error": "Couldn't read the dropped image."])
                        return
                    }
                    if let saved = save(data) {
                        post(["path": saved])
                    } else {
                        post(["error": "That file isn't a readable image. "
                            + "Try dragging it from Finder, or convert it first."])
                    }
                }
            } else if !carriesMedia, provider.hasItemConformingToTypeIdentifier(
                UTType.plainText.identifier
            ) {
                handled = true
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let text = object as? String, !text.isEmpty else { return }
                    post(["text": text])
                }
            }
        }
        return handled
    }

    private static func post(_ userInfo: [String: String]) {
        DispatchQueue.main.async {
            // Paths queue until a composer takes them: the chat may be
            // mounting (the drop just brought it back on screen).
            if let path = userInfo["path"] {
                MainActor.assumeIsolated { PendingComposerDrops.paths.append(path) }
            }
            NotificationCenter.default.post(
                name: .houstonComposerStageDrop, object: nil, userInfo: userInfo
            )
        }
    }

    /// Dropped image DATA saved to a temp file. Bitmap formats re-encode
    /// to PNG; data NSBitmapImageRep can't read but NSImage can (SVG)
    /// saves raw with a sniffed extension — the thumbnail and the CLIs
    /// both read it off disk. nil = not decodable as an image at all
    /// (a mislabeled or corrupt file), which surfaces as the inline
    /// composer error instead of silence.
    static func save(_ data: Data) -> String? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoustonDrops", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        if let rep = NSBitmapImageRep(data: data),
           let png = rep.representation(using: .png, properties: [:]) {
            let file = dir.appendingPathComponent(
                "drop-\(UUID().uuidString.prefix(8)).png"
            )
            guard (try? png.write(to: file)) != nil else { return nil }
            return file.path
        }
        // Non-bitmap image data (SVG and friends) — NSImage decodes it.
        guard NSImage(data: data)?.isValid == true else { return nil }
        let head = String(decoding: data.prefix(256), as: UTF8.self).lowercased()
        let ext = (head.contains("<svg") || head.contains("<?xml")) ? "svg" : "img"
        let file = dir.appendingPathComponent(
            "drop-\(UUID().uuidString.prefix(8)).\(ext)"
        )
        guard (try? data.write(to: file)) != nil else { return nil }
        return file.path
    }
}

// MARK: - Chat style





// MARK: - Headless self-test (HOUSTON_CHAT_SELFTEST=1)

/// Checks the chat renderer's two parsers — `ChatArchive.splitMarkdown`
/// (fences) and `MarkdownBlockView.parse` (blocks) — against the shapes
/// real replies take. `HOUSTON_CHAT_SELFTEST=1 .build/debug/Houston`
/// prints results and exits non-zero on a failure; run it after touching
/// either parser.
enum ChatRenderSelfTest {
    @MainActor
    static func run() -> Int32 {
        var failures = 0
        func expect<T: Equatable>(_ name: String, _ got: T, _ want: T) {
            if got == want {
                print("ok   \(name)")
            } else {
                failures += 1
                print("FAIL \(name)\n--- want\n\(want)\n--- got\n\(got)")
            }
        }
        func shape(_ blocks: [ChatMessage.Block]) -> [String] {
            blocks.map { block in
                switch block {
                case let .text(t): "text(\(t))"
                case let .code(c, lang): "code[\(lang ?? "")](\(c))"
                default: "other"
                }
            }
        }

        // Streaming hold-back: a half-written construct waits until whole.
        let hold = ChatArchive.streamingStablePrefix
        expect("hold: plain text passes", hold("Hello wor"), "Hello wor")
        expect("hold: open bold", hold("Say **hel"), "Say ")
        expect("hold: closed bold", hold("Say **hi** now"), "Say **hi** now")
        expect("hold: open code span", hold("Run `npm i"), "Run ")
        expect("hold: open link text", hold("See [the do"), "See ")
        expect("hold: open link url", hold("See [docs](https://x"), "See ")
        expect("hold: closed link", hold("See [docs](https://x) ok"), "See [docs](https://x) ok")
        expect("hold: bare heading marker", hold("Intro\n\n## "), "Intro\n\n")
        expect("hold: heading with text", hold("Intro\n\n## Tit"), "Intro\n\n## Tit")
        expect("hold: bare list marker", hold("Steps:\n- "), "Steps:\n")
        expect("hold: bare ordered marker", hold("Steps:\n2."), "Steps:\n")
        expect("hold: fence opener", hold("Code:\n```py"), "Code:\n")
        expect("hold: inside open fence", hold("```py\nx = **2"), "```py\nx = **2")
        expect("hold: closing fence partial", hold("```py\nx\n``"), "```py\nx\n")
        expect("hold: table header waits", hold("T:\n| a | b |\n"), "T:\n")
        expect("hold: table delimiter partial", hold("T:\n| a | b |\n|--"), "T:\n")
        expect("hold: table shows once delimited", hold("T:\n| a | b |\n|---|---|\n| 1"),
               "T:\n| a | b |\n|---|---|\n")
        expect("hold: finished text unchanged", hold("A **b** `c`\n"), "A **b** `c`\n")
        expect("hold: choices comment in progress", hold("Commit?\n<!-- houston-ch"), "Commit?\n")

        // File links: the relative-path form Houston's system prompt asks for.
        func link(_ md: String) -> URL? {
            (try? AttributedString(markdown: md))?.runs.compactMap(\.link).first
        }
        let rel = link("[x](Sources/Views/ChatView.swift:42)")
        expect("link: relative target parses", rel != nil, true)
        let resolved = rel.flatMap { FileLink.resolve($0, root: "/tmp/proj") }
        expect("link: resolves against root", resolved?.path, "/tmp/proj/Sources/Views/ChatView.swift")
        expect("link: line suffix", resolved?.line, 42)
        expect("link: line and column",
               FileLink.resolve(URL(string: "a/b.swift:7:3")!, root: "/r")?.line, 7)
        expect("link: #L anchor",
               FileLink.resolve(URL(string: "a/b.swift#L9")!, root: "/r")?.line, 9)
        expect("link: absolute path",
               FileLink.resolve(URL(string: "/etc/hosts")!, root: "/r")?.path, "/etc/hosts")
        expect("link: no line", FileLink.resolve(URL(string: "README.md")!, root: "/r")?.line, nil)
        expect("link: web url untouched",
               FileLink.resolve(URL(string: "https://x.com/a:1")!, root: "/r") == nil, true)
        expect("link: relative needs a root",
               FileLink.resolve(URL(string: "a.swift")!, root: nil) == nil, true)

        // Answer buttons.
        func reply(_ text: String) -> ChatMessage {
            ChatMessage(id: "r", role: .assistant, blocks: [.text(text)])
        }
        expect("choices: labeled", ChatChoices.choices(for: reply(
            "Done.\n\nShould I commit?\n<!-- houston-choices: Commit both | Keep testing -->"
        )), ["Commit both", "Keep testing"])
        expect("choices: yes/no default",
               ChatChoices.choices(for: reply("Built.\n\nShould I commit these?")), ["Yes", "No"])
        expect("choices: bold question",
               ChatChoices.choices(for: reply("**Want me to push?**")), ["Yes", "No"])
        expect("choices: open question, no buttons",
               ChatChoices.choices(for: reply("Which file should I start with?")) == nil, true)
        expect("choices: either/or without labels, no buttons",
               ChatChoices.choices(for: reply("Should I use A or B?")) == nil, true)
        expect("choices: not a question",
               ChatChoices.choices(for: reply("All done.")) == nil, true)
        let asked = reply("Built it.\n\n- one\n- two\n\n**Should I commit these?**\n<!-- houston-choices: Commit | Not yet -->")
        expect("choices: the card's question", ChatChoices.prompt(for: asked)?.question ?? "", "Should I commit these?")
        if case let .text(rest)? = ChatChoices.withoutQuestion(asked)?.blocks.last {
            expect("choices: reply without its question", rest, "Built it.\n\n- one\n- two")
        } else {
            expect("choices: reply without its question", "missing", "Built it.\n\n- one\n- two")
        }
        expect("choices: a reply that is only the question", ChatChoices.withoutQuestion(reply("Should I commit these?")) == nil, true)
        expect("choices: ends in code, no buttons", ChatChoices.choices(for: ChatMessage(
            id: "r", role: .assistant, blocks: [.text("Run this?"), .code("ls", lang: "bash")]
        )) == nil, true)
        expect("choices: user message ignored", ChatChoices.choices(for: ChatMessage(
            id: "u", role: .user, blocks: [.text("Should I?")]
        )) == nil, true)
        expect("choices: comment stripped from render",
               MarkdownBlockView.parse("Ok?\n<!-- houston-choices: A | B -->").count, 1)

        // Fences.
        expect("plain fence", shape(ChatArchive.splitMarkdown(
            "Before\n```swift\n    let x = 1\n```\nAfter")),
            ["text(Before)", "code[swift](    let x = 1)", "text(After)"])
        expect("fence inside a list item dedents by the fence's indent",
            shape(ChatArchive.splitMarkdown("1. Run:\n   ```bash\n   cd ~/x\n     nested\n   ```\n2. Done")),
            ["text(1. Run:)", "code[bash](cd ~/x\n  nested)", "text(2. Done)"])
        expect("longer fence keeps an inner ``` as code",
            shape(ChatArchive.splitMarkdown("````md\n```js\nx\n```\n````\ntail")),
            ["code[md](```js\nx\n```)", "text(tail)"])
        expect("tilde fence", shape(ChatArchive.splitMarkdown("~~~\na\n~~~")), ["code[](a)"])
        expect("info string first word", shape(ChatArchive.splitMarkdown("```bash title=x\na\n```")),
            ["code[bash](a)"])
        expect("unclosed fence while streaming is code",
            shape(ChatArchive.splitMarkdown("Here:\n```py\nprint(")), ["text(Here:)", "code[py](print()"])
        expect("inline backticks are not a fence",
            shape(ChatArchive.splitMarkdown("use ```x``` here")), ["text(use ```x``` here)"])

        // Blocks.
        typealias P = MarkdownBlockView.Part
        expect("table with header", MarkdownBlockView.parse(
            "Intro\n\n| A | B |\n|---|:-:|\n| 1 | 2 |\n| 3 | 4 |\n\nOutro"),
            [.paragraph("Intro"),
             .table(header: ["A", "B"], aligns: [.leading, .center], rows: [["1", "2"], ["3", "4"]]),
             .paragraph("Outro")])
        expect("table without delimiter row", MarkdownBlockView.parse("| a | b |\n| c | d |"),
            [.table(header: [], aligns: [], rows: [["a", "b"], ["c", "d"]])])
        expect("escaped pipe in a cell", MarkdownBlockView.parse("| a \\| b | c |\n|---|---|\n| 1 | 2 |"),
            [.table(header: ["a | b", "c"], aligns: [.leading, .leading], rows: [["1", "2"]])])
        expect("rule", MarkdownBlockView.parse("a\n\n---\n\nb"),
            [.paragraph("a"), .rule, .paragraph("b")])
        expect("h5", MarkdownBlockView.parse("##### Deep"), [.heading(5, "Deep")])
        expect("indented continuation joins the item",
            MarkdownBlockView.parse("1. **Step**\n   detail here\n2. Next"),
            [.numbered(indent: 0, marker: "1.", text: "**Step**\ndetail here"),
             .numbered(indent: 0, marker: "2.", text: "Next")])
        expect("continuation after a blank line still joins",
            MarkdownBlockView.parse("- item\n\n  more\n\nPara"),
            [.bullet(indent: 0, text: "item\nmore"), .paragraph("Para")])
        expect("nested bullet stays a bullet", MarkdownBlockView.parse("- a\n  - b"),
            [.bullet(indent: 0, text: "a"), .bullet(indent: 1, text: "b")])
        expect("flush-left line after a list is a paragraph",
            MarkdownBlockView.parse("- a\nplain"), [.bullet(indent: 0, text: "a"), .paragraph("plain")])
        expect("bare url line is a paragraph", MarkdownBlockView.parse("https://x.y/z"),
               [.paragraph("https://x.y/z")])

        // Inline URL promotion.
        let promoted = MarkdownBlockView.promotingURLs("see https://a.b/c. and `https://d.e` ok")
        expect("url promotion skips code and trailing period", promoted,
            "see [https://a.b/c](https://a.b/c). and `https://d.e` ok")

        // Transcript: pasted images are base64 `image` blocks on the user
        // line (the TUI's paste and Houston's own sends), beside text or
        // alone. Tiny valid PNG (1×1), as the CLI stores it.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let image = "{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"media_type\":\"image/png\",\"data\":\"\(png)\"}}"
        let lines = [
            "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"look /tmp/shot.png\"},\(image)]}}",
            "{\"type\":\"user\",\"isMeta\":true,\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"[Image: source: /x/1.png]\"}]}}",
            "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"A red square.\"}]}}",
            "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[\(image)]}}",
            "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Same one.\"}]}}",
        ]
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("houston-chat-selftest-\(UUID().uuidString.prefix(6)).jsonl")
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let messages = ChatArchive.transcript(ChatSessionRef(
            harness: .claude, filePath: file.path, title: "t", modified: Date()
        ))
        try? FileManager.default.removeItem(at: file)
        func kinds(_ m: ChatMessage) -> String {
            (m.role == .user ? "U:" : "A:") + m.blocks.map { block in
                switch block {
                case .text: "text"
                case .image: "path"
                case .imageData: "bytes"
                default: "other"
                }
            }.joined(separator: ",")
        }
        expect("pasted images render from the stored bytes, paths not doubled, paste-only turn kept",
            messages.map(kinds), ["U:bytes,text", "A:text", "U:bytes", "A:text"])

        // Attachment encoding: small web formats pass through; anything
        // else is resampled to the API's 1568px maximum.
        let dir = FileManager.default.temporaryDirectory
        let small = dir.appendingPathComponent("houston-small.png")
        try? Data(base64Encoded: png)?.write(to: small)
        expect("small png passes through", ImageAttachment.encode(path: small.path)?.base64, png)
        let big = NSImage(size: NSSize(width: 3200, height: 1800), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }
        let tiff = dir.appendingPathComponent("houston-big.tiff")
        try? big.tiffRepresentation?.write(to: tiff)
        let encoded = ImageAttachment.encode(path: tiff.path)
        let decoded = encoded.flatMap { Data(base64Encoded: $0.base64) }.flatMap { NSBitmapImageRep(data: $0) }
        expect("big tiff resamples to png", encoded?.mediaType, "image/png")
        expect("longest side capped", decoded.map { max($0.pixelsWide, $0.pixelsHigh) } ?? -1, 1568)
        try? FileManager.default.removeItem(at: small)
        try? FileManager.default.removeItem(at: tiff)

        // Tool calls: the Claude adapter on the verified wire shapes
        // (2026-10-21 probe), the diff engine, and transcript pairing of
        // a tool_use with the tool_result + toolUseResult on a later line.
        let edit = ToolCall.fromClaude(id: "t1", name: "Edit", input: [
            "file_path": "/x/a.txt", "old_string": "hello", "new_string": "hello world",
        ])
        expect("edit call typed from input", [edit.kind.rawValue, edit.title, "\(edit.diff?.added ?? -1)/\(edit.diff?.removed ?? -1)"],
            ["edit", "Edit a.txt", "1/1"])
        var bash = ToolCall.fromClaude(id: "t2", name: "Bash", input: ["command": "cat a.txt", "description": "Print contents"])
        bash.applyClaudeResult(
            block: ["type": "tool_result", "tool_use_id": "t2", "content": "hello world", "is_error": false],
            structured: ["stdout": "hello world", "stderr": "warn", "interrupted": false]
        )
        expect("bash result merges stdout and stderr", [bash.title, bash.command ?? "", bash.output ?? "", "\(bash.status == .done)"],
            ["Print contents", "cat a.txt", "hello world\nwarn", "true"])
        var read = ToolCall.fromClaude(id: "t3", name: "Read", input: ["file_path": "/x/a.txt"])
        read.applyClaudeResult(block: ["type": "tool_result", "tool_use_id": "t3", "content": "1\thello world\n2\t"], structured: nil)
        expect("read result strips line-number prefixes", read.output ?? "", "hello world")
        let between = FileDiff.between("a\nb\nc\n", "a\nB\nc\nd\n")
        expect("line diff", between.hunks[0].lines.map { ($0.kind == .added ? "+" : ($0.kind == .removed ? "-" : " ")) + $0.text },
            [" a", "-b", "+B", " c", "+d"])
        let patch = FileDiff.fromStructuredPatch([[
            "oldStart": 3, "oldLines": 1, "newStart": 3, "newLines": 1, "lines": [" x", "-hello", "+hello world"],
        ]])
        expect("structured patch", [patch?.hunks.first?.oldStart ?? 0, patch?.added ?? 0, patch?.removed ?? 0], [3, 1, 1])
        let question = ToolCall.fromClaude(id: "t4", name: "AskUserQuestion", input: ["questions": [[
            "question": "Which?", "header": "Pick", "multiSelect": false,
            "options": [["label": "A", "description": "first"], ["label": "B", "description": ""]],
        ]]])
        expect("question typed", [question.kind.rawValue, question.questions.first?.options.map(\.label).joined() ?? ""], ["question", "AB"])
        let todo = ToolCall.fromClaude(id: "t5", name: "TodoWrite", input: ["todos": [
            ["content": "one", "status": "completed"], ["content": "two", "status": "in_progress"],
        ]])
        expect("todo typed", todo.title, "Plan · 1 of 2 done")

        let toolLines = [
            "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"edit it\"}}",
            "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"On it.\"},{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"Edit\",\"input\":{\"file_path\":\"/x/a.txt\",\"old_string\":\"hello\",\"new_string\":\"hello world\"}}]}}",
            "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"toolu_1\",\"content\":\"The file has been updated.\"}]},\"toolUseResult\":{\"filePath\":\"/x/a.txt\",\"structuredPatch\":[{\"oldStart\":7,\"oldLines\":1,\"newStart\":7,\"newLines\":1,\"lines\":[\"-hello\",\"+hello world\"]}]}}",
            "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_2\",\"name\":\"Bash\",\"input\":{\"command\":\"ls\"}}]}}",
            "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Done.\"}]}}",
        ]
        let toolFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("houston-chat-tools-\(UUID().uuidString.prefix(6)).jsonl")
        try? toolLines.joined(separator: "\n").write(to: toolFile, atomically: true, encoding: .utf8)
        let toolMessages = ChatArchive.transcript(ChatSessionRef(
            harness: .claude, filePath: toolFile.path, title: "t", modified: Date()
        ))
        try? FileManager.default.removeItem(at: toolFile)
        let reply = toolMessages.last
        var pairedPatchStart = -1
        var pairedStatus = ""
        var unansweredStatus = ""
        if let blocks = reply?.blocks {
            for block in blocks {
                if case let .tool(call) = block {
                    if call.id == "toolu_1" {
                        pairedPatchStart = call.diff?.hunks.first?.oldStart ?? -1
                        pairedStatus = "\(call.status)"
                    }
                    if call.id == "toolu_2" { unansweredStatus = "\(call.status)" }
                }
            }
        }
        expect("tool results pair onto their calls, result lines are not messages",
            [toolMessages.count, reply?.blocks.count ?? 0, pairedPatchStart], [2, 4, 7])
        expect("paired call done, unanswered call settles", [pairedStatus, unansweredStatus], ["done", "done"])

        // Completions.
        let slash = CompletionContext.detect(in: "/sta")
        expect("slash context", [slash?.kind == .command ? "command" : "none", slash?.query ?? ""], ["command", "sta"])
        let at = CompletionContext.detect(in: "look at @Sour")
        expect("@ context", [at?.kind == .file ? "file" : "none", at?.query ?? ""], ["file", "Sour"])
        expect("no context after a space or mid-word slash", [
            CompletionContext.detect(in: "/start ") == nil, CompletionContext.detect(in: "a/b") == nil,
        ], [true, true])
        expect("fuzzy prefers basename prefix",
            (ComposerCompletions.fuzzyScore("Sources/Houston/Views/ChatView.swift", query: "chatv") ?? 0)
                > (ComposerCompletions.fuzzyScore("Sources/Chat/Views/Other.swift", query: "chatv") ?? 0), true)

        // Auth status: the CLI's JSON, with a chatty line ahead of it.
        let authJSON = Data("warning: something\n{\"loggedIn\": false, \"authMethod\": \"none\"}\n".utf8)
        expect("auth status parses past a chatty prefix",
            ClaudeAuthStore.parse(authJSON).map { "\($0.loggedIn)/\($0.authMethod)" } ?? "nil", "false/none")
        expect("auth status rejects non-JSON", ClaudeAuthStore.parse(Data("nope".utf8)) == nil, true)
        // Informative: the real probe on this machine (nil = CLI not found).
        print("info auth probe: \(ClaudeAuthStore.probe().map { "loggedIn=\($0.loggedIn) method=\($0.authMethod)" } ?? "nil")")

        // Git actions on a throwaway repo: commit all, default branch,
        // merge a feature branch into it and come back, conflict abort.
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("houston-git-\(UUID().uuidString.prefix(6))").path
        try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        _ = GitActions.run(["init", "-q", "-b", "main"], in: repo)
        _ = GitActions.run(["config", "user.email", "t@example.com"], in: repo)
        _ = GitActions.run(["config", "user.name", "T"], in: repo)
        try? "one\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        expect("changed files before commit", GitActions.changedFiles(in: repo), ["a.txt"])
        expect("commit all", GitActions.commitAll(in: repo, message: "Add a").ok, true)
        expect("clean after commit", GitActions.changedFiles(in: repo).count, 0)
        expect("default branch", GitActions.defaultBranch(in: repo) ?? "nil", "main")
        _ = GitActions.run(["switch", "-c", "feature", "-q"], in: repo)
        try? "two\n".write(toFile: repo + "/b.txt", atomically: true, encoding: .utf8)
        _ = GitActions.commitAll(in: repo, message: "Add b")
        expect("merge into main and come back",
            "\(GitActions.mergeIntoDefault(in: repo))|\(GitActions.currentBranch(in: repo) ?? "")",
            "merged(into: \"main\")|feature")
        expect("main has the merge", GitActions.run(["log", "--oneline", "main"], in: repo).output.contains("Add b"), true)
        // Conflict: both branches change a.txt.
        try? "feature\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        _ = GitActions.commitAll(in: repo, message: "feature a")
        _ = GitActions.run(["switch", "main", "-q"], in: repo)
        try? "main\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        _ = GitActions.commitAll(in: repo, message: "main a")
        _ = GitActions.run(["switch", "feature", "-q"], in: repo)
        expect("conflicting merge aborts and returns",
            "\(GitActions.mergeIntoDefault(in: repo))|\(GitActions.currentBranch(in: repo) ?? "")|\(GitActions.changedFiles(in: repo).count)",
            "conflicts(with: \"main\")|feature|0")
        expect("dirty tree refuses to merge", {
            try? "x\n".write(toFile: repo + "/c.txt", atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(atPath: repo + "/c.txt") }
            if case .failed = GitActions.mergeIntoDefault(in: repo) { return true }
            return false
        }(), true)
        expect("push without a remote fails with a reason", GitActions.push(in: repo).ok, false)
        expect("fallback subject from the prompt",
            GitActions.fallbackSubject(hint: "fix the chat image rendering please.", files: ["a"]),
            "Fix the chat image rendering please")
        expect("fallback subject from files",
            GitActions.fallbackSubject(hint: "hi", files: ["x/a.swift", "b.swift", "c", "d"]),
            "Update a.swift, b.swift, c and 1 more")
        try? FileManager.default.removeItem(atPath: repo)

        // Branch history: events come from real events (reflog times, a
        // real remote copy, the branch's own commits), never inferred
        // from a tip that equals main.
        do {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("houston-branch-\(UUID().uuidString.prefix(6))").path
            let origin = root + "/origin.git", work = root + "/work"
            try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
            let git = { (args: [String]) in _ = GitActions.run(args, in: work) }
            _ = GitActions.run(["init", "-q", "--bare", "-b", "main", origin], in: root)
            _ = GitActions.run(["clone", "-q", origin, work], in: root)
            git(["config", "user.email", "t@example.com"]); git(["config", "user.name", "T"])
            // The base commit is OLD, so an event wrongly timed by it shows.
            let old = "2020-01-01T00:00:00Z"
            setenv("GIT_COMMITTER_DATE", old, 1); setenv("GIT_AUTHOR_DATE", old, 1)
            try? "a\n".write(toFile: work + "/a.txt", atomically: true, encoding: .utf8)
            git(["switch", "-q", "-c", "main"]); git(["add", "-A"]); git(["commit", "-q", "-m", "base"])
            unsetenv("GIT_COMMITTER_DATE"); unsetenv("GIT_AUTHOR_DATE")
            git(["push", "-q", "-u", "origin", "main"])
            git(["fetch", "-q"])
            let start = Date().addingTimeInterval(-5)
            let recent = { (d: Date?) in d.map { $0 >= start } ?? false }
            func commit(_ name: String) {
                try? name.write(toFile: work + "/" + name, atomically: true, encoding: .utf8)
                git(["add", "-A"]); git(["commit", "-q", "-m", name])
            }

            // 1. Fresh branch at origin/main: only Created, timed now.
            git(["switch", "-q", "-c", "fresh", "origin/main"])
            let fresh = WorkHistoryStore.branchState(repo: work, branch: "fresh")
            let freshEvents = fresh.events(mergedPull: nil)
            expect("fresh branch: created now, not merged, not pushed",
                [recent(freshEvents.created), freshEvents.merged == nil, freshEvents.pushed == nil,
                 fresh.hasUpstream, fresh.unmerged == 0, fresh.ownCommits == 0],
                [true, true, true, false, true, true])
            expect("fresh branch lists no commits",
                WorkHistoryStore.branchLog(repo: work, branch: "fresh").commits.count, 0)

            // 2. Local commits, never pushed.
            commit("local.txt")
            let local = WorkHistoryStore.branchState(repo: work, branch: "fresh")
            let localEvents = local.events(mergedPull: nil)
            expect("unpushed branch: not merged, not pushed, 1 own commit",
                [localEvents.merged == nil, localEvents.pushed == nil, local.hasUpstream,
                 local.unmerged == 1],
                [true, true, false, true])

            // 3. Pushed, with an open PR. The branch tracks origin/main,
            //    so a plain push would be refused: push must publish it.
            let pushOK = GitActions.push(in: work).ok
            let pushed = WorkHistoryStore.branchState(repo: work, branch: "fresh")
            let openPR = BranchPull(number: 1, title: "t", url: "u", branch: "fresh", status: .open)
            let pushedEvents = pushed.events(mergedPull: [openPR].first { $0.status == .merged })
            expect("pushed branch with an open PR: pushed now, not merged",
                [pushOK, pushed.hasUpstream, recent(pushedEvents.pushed), pushedEvents.merged == nil,
                 pushed.ahead == 0],
                [true, true, true, true, true])

            // 4a. PR merged on GitHub (a squash: main never gets the commits).
            let mergedDay = Date(timeIntervalSince1970: 1_790_000_000)
            let mergedPR = BranchPull(number: 1, title: "t", url: "u", branch: "fresh",
                                  status: .merged, mergedAt: mergedDay)
            expect("merged PR: Merged at the PR's time",
                pushed.events(mergedPull: mergedPR).merged, mergedDay)
            // 4b. Merged locally into main.
            git(["switch", "-q", "main"]); git(["merge", "-q", "--no-ff", "--no-edit", "fresh"])
            let merged = WorkHistoryStore.branchState(repo: work, branch: "fresh")
            expect("merged locally: Merged now",
                [merged.mergedIntoBase, recent(merged.events(mergedPull: nil).merged)], [true, true])
            try? FileManager.default.removeItem(atPath: root)
        }

        // Incremental transcript reads on real Claude transcripts.
        let projects = NSHomeDirectory() + "/.claude/projects"
        let samples = ((try? FileManager.default.subpathsOfDirectory(atPath: projects)) ?? [])
            .filter { $0.hasSuffix(".jsonl") && !$0.contains("/subagents/") }
            .map { projects + "/" + $0 }
            .sorted {
                ((try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int) ?? 0)
                    > ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int) ?? 0)
            }
            .prefix(4)
        for sample in samples {
            expect("resumed parse matches full: \((sample as NSString).lastPathComponent)",
                ChatArchive.resumeSelfTest(path: sample) ?? "ok", "ok")
        }

        // Houston's in-process MCP server (shapes verified live on 2.1.353).
        do {
            let session = ChatAgentSession(harness: .claude, projectPath: "/tmp", resumeID: nil)
            let context = HoustonMCP.Context(session: session, projectPath: "/tmp")
            let initReply = HoustonMCP.handle(
                ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                 "params": ["protocolVersion": "2025-11-25"]], context: context
            )
            expect("mcp initialize echoes protocol",
                (initReply["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
            expect("mcp initialize keeps id", initReply["id"] as? Int, 0)
            let list = HoustonMCP.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], context: context)
            let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
            expect("mcp lists tools", names, [
                "update_task_list", "open_file", "open_document",
                "run_in_terminal", "read_terminal", "show_terminal",
            ])
            let note = HoustonMCP.handle(
                ["jsonrpc": "2.0", "method": "notifications/initialized"], context: context
            )
            expect("mcp notification has no error", note["error"] == nil, true)
            let call = HoustonMCP.handle([
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "update_task_list", "arguments": ["items": [
                    ["content": "Probe", "status": "completed"],
                    ["content": "Build", "status": "in_progress"],
                    ["content": "Ship", "status": "pending"],
                ]]],
            ], context: context)
            expect("mcp task list pins", session.pinnedTasks.map(\.content), ["Probe", "Build", "Ship"])
            expect("mcp task states", session.pinnedTasks.map(\.state), [.completed, .inProgress, .pending])
            expect("mcp call result text",
                (((call["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String),
                "Task list pinned (1 of 3 done).")
            let missing = HoustonMCP.handle([
                "jsonrpc": "2.0", "id": 3, "method": "tools/call",
                "params": ["name": "open_file", "arguments": ["path": "no/such/file.swift"]],
            ], context: context)
            expect("mcp missing file is a tool error",
                (missing["result"] as? [String: Any])?["isError"] as? Bool, true)
            let unknown = HoustonMCP.handle([
                "jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "nope"],
            ], context: context)
            expect("mcp unknown tool is an rpc error", unknown["error"] != nil, true)
            expect("mcp resolves relative", HoustonMCP.resolve("a/../b.md", in: "/tmp/p"), "/tmp/p/b.md")
            expect("houston tool title",
                ToolCall.fromClaude(id: "t", name: "mcp__houston__run_in_terminal",
                                    input: ["command": "npm run dev"]).title,
                "Run in the Claude terminal")
            expect("auto mode is Claude-only",
                ChatPermissionMode.offered(for: .codex).contains(.auto), false)
        }

        print(failures == 0 ? "all chat render checks passed" : "\(failures) chat render check(s) failed")
        return failures == 0 ? 0 : 1
    }
}


/// Dropped files waiting for a composer to stage them.
@MainActor
enum PendingComposerDrops {
    static var paths: [String] = []
}

/// What ⌘V in the composer stages instead of pasting: copied files
/// (Finder), else picture data (a screenshot, "Copy Image"). nil when the
/// pasteboard is text, so the paste goes through.
enum ComposerPaste {
    @MainActor
    static func stage(from board: NSPasteboard) -> [String]? {
        if let urls = board.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            return urls.map(\.path)
        }
        // Text wins: rich text from some apps carries a picture of
        // itself too.
        if let text = board.string(forType: .string), !text.isEmpty { return nil }
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
        guard let type = board.availableType(from: imageTypes),
              let data = board.data(forType: type),
              let saved = ComposerDropLoader.save(data)
        else { return nil }
        return [saved]
    }
}
