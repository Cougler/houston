import SwiftUI
import UniformTypeIdentifiers

/// One entry in the composer's model menu — the harness decides which CLI
/// the send runs, the arg rides its --model flag (nil = that CLI's default).
/// `effort` is the reasoning-effort level riding alongside (nil = the
/// model's default): `--effort` for Claude, `model_reasoning_effort` for
/// Codex.
/// How much a chat's agent may do without asking, mapped onto each CLI's
/// own controls: claude's `--permission-mode` (a spawn flag — changing it
/// respawns, like a model change), codex's per-turn approvalPolicy +
/// sandboxPolicy.
enum ChatPermissionMode: String, CaseIterable, Hashable {
    case ask, edits, auto, full

    var label: String {
        switch self {
        case .ask: "Ask first"
        case .edits: "Allow edits"
        case .auto: "Auto mode"
        case .full: "Full access"
        }
    }

    var detail: String {
        switch self {
        case .ask: "Approve edits and commands as they come"
        case .edits: "Edits run free; risky commands still ask"
        case .auto: "Claude judges each step; only risky ones ask"
        case .full: "No sandbox, no questions"
        }
    }

    /// The modes a harness offers. Auto is Claude Code's own mode
    /// (`--permission-mode auto`, its classifier deciding per step);
    /// the other CLIs have no equivalent.
    static func offered(for harness: ChatHarness) -> [ChatPermissionMode] {
        harness == .claude ? allCases : allCases.filter { $0 != .auto }
    }
}

struct ChatModelChoice: Hashable {
    let label: String
    let harness: ChatHarness
    let arg: String?
    var effort: String? = nil
    var permission: ChatPermissionMode = .ask
    /// Local-engine provider id (`LocalModelStore.mlxProviderID`) — makes
    /// the codex spawn carry the provider's config override and the thread
    /// start with `modelProvider`. nil = the harness's cloud default.
    var provider: String? = nil

    /// The shipped defaults. `claude`/`openAI` start as these and are
    /// overlaid by `ModelCatalog` (menu ▸ Refresh Model List): the repo's
    /// curated models.json plus anything newer models.dev lists — a new
    /// model needs no app update, and usually no JSON edit either.
    static let claudeDefaults: [ChatModelChoice] = [
        .init(label: "Fable 5", harness: .claude, arg: "fable"),
        .init(label: "Opus 5", harness: .claude, arg: "opus"),
        .init(label: "Sonnet 5", harness: .claude, arg: "sonnet"),
        .init(label: "Haiku 4.5", harness: .claude, arg: "haiku"),
    ]
    static let openAIDefaults: [ChatModelChoice] = [
        .init(label: "GPT-6 Astra", harness: .codex, arg: "gpt-6-astra"),
        .init(label: "GPT-5.6 Sol", harness: .codex, arg: "gpt-5.6-sol"),
        .init(label: "GPT-5.6 Terra", harness: .codex, arg: "gpt-5.6-terra"),
        .init(label: "GPT-5.6 Luna", harness: .codex, arg: "gpt-5.6-luna"),
        .init(label: "GPT-5.5", harness: .codex, arg: "gpt-5.5"),
    ]
    @MainActor static var claude: [ChatModelChoice] = claudeDefaults
    @MainActor static var openAI: [ChatModelChoice] = openAIDefaults

    /// A local MLX Core model — runs through codex against the local
    /// server, so everything downstream (streaming, approvals, resume)
    /// is the codex path.
    static func mlx(_ model: String) -> ChatModelChoice {
        .init(label: LocalModelStore.displayName(model), harness: .codex,
              arg: model, provider: LocalModelStore.mlxProviderID)
    }

    /// Effort levels each CLI accepts, as (menu label, flag value).
    static func efforts(for harness: ChatHarness) -> [(label: String, arg: String)] {
        switch harness {
        case .claude: [
            ("Low", "low"), ("Medium", "medium"), ("High", "high"),
            ("XHigh", "xhigh"), ("Max", "max"),
        ]
        case .codex: [
            ("Minimal", "minimal"), ("Low", "low"), ("Medium", "medium"),
            ("High", "high"), ("XHigh", "xhigh"),
        ]
        // ACP harnesses choose model/effort by the model id itself (Pro
        // vs Flash, Grok 4 vs Fast); no separate effort flag. (Pi has
        // thinking levels as ACP session modes — not wired yet.)
        case .gemini, .grok, .pi: []
        }
    }

    /// The level in force when the user hasn't picked one — each CLI's own
    /// default, named explicitly so the chip always shows a real level
    /// (there is no "Default" entry; what's displayed is what's sent).
    static func defaultEffort(for harness: ChatHarness) -> String? {
        switch harness {
        case .claude: "high"
        case .codex: "medium"
        case .gemini, .grok, .pi: nil
        }
    }

    /// Same model, one harness's effort levels only carry to that harness.
    /// Local models take no effort level — the local server decides.
    func applying(effort chosen: String?, permission mode: ChatPermissionMode) -> ChatModelChoice {
        var out = self
        out.effort = provider == nil ? chosen.flatMap { pick in
            Self.efforts(for: harness).contains { $0.arg == pick } ? pick : nil
        } : nil
        out.permission = mode
        return out
    }

    @MainActor
    static func fallback(for harness: ChatHarness) -> ChatModelChoice {
        switch harness {
        case .codex: openAI[0]
        case .gemini: providerFallback(.gemini)
        case .grok: providerFallback(.grok)
        case .claude: claude[0]
        case .pi: claude[0].piEquivalent ?? claude[0]
        }
    }

    /// Pi model ids (`provider/model-id`) for the models Houston already
    /// lists, keyed by (native harness/provider, native arg). VERIFIED
    /// against pi's live catalog (session/new options dump, 2026-09-16) —
    /// only ids actually present are mapped, which is why Grok and
    /// DeepSeek entries are absent (pi carries grok-4.3+ / deepseek-v4,
    /// not Houston's grok-4 / deepseek-chat generation).
    private static let piModelIDs: [String: String] = [
        "claude:fable": "anthropic/claude-fable-5",
        "claude:opus": "anthropic/claude-opus-5",
        "claude:sonnet": "anthropic/claude-sonnet-5",
        "claude:haiku": "anthropic/claude-haiku-4-5",
        "codex:gpt-6-astra": "openai/gpt-6-astra",
        "codex:gpt-5.6-sol": "openai/gpt-5.6-sol",
        "codex:gpt-5.6-terra": "openai/gpt-5.6-terra",
        "codex:gpt-5.6-luna": "openai/gpt-5.6-luna",
        "codex:gpt-5.5": "openai/gpt-5.5",
        "gemini:gemini-2.5-pro": "google/gemini-2.5-pro",
        "gemini:gemini-2.5-flash": "google/gemini-2.5-flash",
    ]

    private var piMapKey: String? {
        // Local-engine models never route through pi; cloud codex only.
        guard provider == nil || harness.isACP else { return nil }
        guard let arg else { return nil }
        switch harness {
        case .claude: return "claude:" + arg
        case .codex: return provider == nil ? "codex:" + arg : nil
        case .gemini: return "gemini:" + arg
        case .grok: return "grok:" + arg
        case .pi: return nil
        }
    }

    /// This model, run through Pi instead of its native CLI — nil when
    /// pi's catalog doesn't carry it (see `piModelIDs`).
    var piEquivalent: ChatModelChoice? {
        guard harness != .pi else { return self }
        guard let key = piMapKey, let id = Self.piModelIDs[key] else { return nil }
        return ChatModelChoice(
            label: label, harness: .pi, arg: id,
            effort: nil, permission: permission
        )
    }

    /// A Pi-harness model, back on its native CLI — the reverse of
    /// `piEquivalent`, matched through the same table.
    @MainActor var nativeEquivalent: ChatModelChoice? {
        guard harness == .pi, let arg else { return nil }
        let candidates = Self.claude + Self.openAI
            + ChatProvider.cloud.flatMap { provider in
                provider.models.map {
                    ChatModelChoice(
                        label: $0.label, harness: provider.harness,
                        arg: $0.arg, provider: provider.id
                    )
                }
            }
        guard var native = candidates.first(where: {
            $0.piMapKey.flatMap { Self.piModelIDs[$0] } == arg
        }) else { return nil }
        native.permission = permission
        return native
    }

    private static func providerFallback(_ provider: ChatProvider) -> ChatModelChoice {
        ChatModelChoice(
            label: provider.models[0].label, harness: provider.harness,
            arg: provider.models[0].arg, provider: provider.id
        )
    }

    // MARK: Per-project default

    /// The project's default model (composer menu ▸ "Default for
    /// <project>"), resolved against the CURRENT catalogs so a refreshed
    /// list or a signed-out provider can't hand back a dead choice. nil
    /// when none is set or it no longer resolves.
    @MainActor
    static func projectDefault(for path: String) -> ChatModelChoice? {
        guard let stored = HoustonSettings.read().projectDefaultModels[path],
              let harnessRaw = stored["harness"],
              let harness = ChatHarness(rawValue: harnessRaw),
              let arg = stored["arg"] else { return nil }
        return resolve(harness: harness, arg: arg, provider: stored["provider"])
    }

    @MainActor
    static func setProjectDefault(_ choice: ChatModelChoice?, for path: String) {
        var s = HoustonSettings.read()
        if let choice, let arg = choice.arg {
            var stored = ["harness": choice.harness.rawValue, "arg": arg]
            if let provider = choice.provider { stored["provider"] = provider }
            s.projectDefaultModels[path] = stored
        } else {
            s.projectDefaultModels.removeValue(forKey: path)
        }
        HoustonSettings.write(s)
    }

    // MARK: Per-chat memory

    /// The model this chat was last sent on or picked in, resolved
    /// against the current catalogs (same rule as the project default),
    /// with its effort and permission restored.
    @MainActor
    static func remembered(for file: String) -> ChatModelChoice? {
        guard let stored = ChatMetaStore.shared.models[file],
              let harnessRaw = stored["harness"],
              let harness = ChatHarness(rawValue: harnessRaw),
              let arg = stored["arg"],
              let base = resolve(harness: harness, arg: arg, provider: stored["provider"])
        else { return nil }
        return base.applying(
            effort: stored["effort"],
            permission: stored["permission"].flatMap(ChatPermissionMode.init) ?? .ask
        )
    }

    @MainActor
    static func remember(_ choice: ChatModelChoice, for file: String) {
        guard let arg = choice.arg else { return }
        var stored = [
            "harness": choice.harness.rawValue, "arg": arg,
            "permission": choice.permission.rawValue,
        ]
        if let provider = choice.provider { stored["provider"] = provider }
        if let effort = choice.effort { stored["effort"] = effort }
        ChatMetaStore.shared.setModel(stored, for: file)
    }

    /// Whether `choice` IS the project's default — arg + harness +
    /// provider identity, not the whole value (effort and permission are
    /// per-message and never part of the default).
    func matchesDefault(_ other: ChatModelChoice) -> Bool {
        harness == other.harness && arg == other.arg && provider == other.provider
    }

    /// The live catalog entry for a stored (harness, arg, provider).
    @MainActor
    private static func resolve(
        harness: ChatHarness, arg: String, provider: String?
    ) -> ChatModelChoice? {
        if let provider {
            if provider == LocalModelStore.mlxProviderID {
                return LocalModelStore.shared.mlxModels.contains(arg) ? .mlx(arg) : nil
            }
            guard let cloud = ChatProvider.cloud.first(where: { $0.id == provider }),
                  let m = cloud.models.first(where: { $0.arg == arg }) else { return nil }
            return ChatModelChoice(
                label: m.label, harness: cloud.harness, arg: m.arg, provider: cloud.id
            )
        }
        let list: [ChatModelChoice] = switch harness {
        case .claude: claude
        case .codex: openAI
        case .pi: claude.compactMap(\.piEquivalent) + openAI.compactMap(\.piEquivalent)
        case .gemini, .grok: []
        }
        return list.first { $0.arg == arg && $0.harness == harness }
    }

    /// The flags this choice adds to its CLI invocation. Codex takes
    /// effort as a config override; the unquoted value reaches it intact
    /// (a non-TOML value is used as a literal string).
    var cliFlags: String {
        var out = ""
        if let arg { out += " --model \(arg)" }
        if let effort {
            out += harness == .claude
                ? " --effort \(effort)"
                : " -c model_reasoning_effort=\(effort)"
        }
        return out
    }
}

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
    /// Right-click interceptor for the transcript: right-clicks over
    /// SELECTED text are handled by the selection's own AppKit layer,
    /// which shows the system text menu — SwiftUI's .contextMenu never
    /// fires there. The monitor steps in front: with a valid selection
    /// it pops Houston's menu and swallows the event; without one it
    /// passes through untouched (paragraph menu, composer, code cards).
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
                                    Button("Show earlier conversation") {
                                        expandChain(ref)
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.Fonts.body)
                                    .foregroundStyle(Theme.link)
                                    .frame(maxWidth: .infinity)
                                }
                                if flow.count > historyShown {
                                    Button("Show earlier messages") {
                                        historyShown += 200
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.Fonts.body)
                                    .foregroundStyle(Theme.link)
                                    .frame(maxWidth: .infinity)
                                }
                                // Older history is LAZY, the newest
                                // messages eager (2026-12-19). Every scroll
                                // frame re-validates SwiftUI's whole view
                                // graph, so an eager transcript scrolled at
                                // ~6ms a frame (measured, ScrollBench) and
                                // felt clunky; lazy rows cost ~0.4ms. The
                                // eager tail keeps what the old all-lazy
                                // version broke: the bottom (and the
                                // scroll-to-bottom target) always has real
                                // heights.
                                let tailStart = max(0, visible.count - Self.eagerTail)
                                let rows = Array(visible.enumerated())
                                if tailStart > 0 {
                                    LazyVStack(alignment: .leading, spacing: 28) {
                                        ForEach(rows[..<tailStart], id: \.element.id) { index, _ in
                                            messageRow(ref, visible, index)
                                        }
                                    }
                                }
                                ForEach(rows[tailStart...], id: \.element.id) { index, _ in
                                    messageRow(ref, visible, index)
                                }
                                // Answer buttons for the question the last
                                // reply ends on (`ChatChoices`); gone once
                                // anything is sent.
                                if let last = visible.last,
                                   let labels = ChatChoices.choices(for: last) {
                                    let pick: (String) -> Void = { label in
                                        let session = hub.session(for: ref, project: activeProject)
                                        handleSend(ref, text: label, model: .resolvedForSend(
                                            file: ref.filePath, session: session, harness: ref.harness
                                        ))
                                    }
                                    if let session = hub.sessions[ref.filePath] {
                                        SessionChoiceButtons(session: session, labels: labels, onPick: pick)
                                    } else {
                                        ChatChoiceButtons(labels: labels, onPick: pick)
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
                            .padding(.top, 22)
                            .padding(.bottom, 18)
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
                        .animation(.easeOut(duration: 0.15), value: stickToBottom && showJump)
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

    /// How many of the newest messages render eagerly under the lazy
    /// history.
    private static let eagerTail = 8

    /// One transcript row. `.equatable()`: a parent pass that changed
    /// nothing about this message (a hub or meta publish, composer growth,
    /// a scroll-state flip) skips its body entirely, instead of re-running
    /// every paragraph's parse lookups, anchors and layout.
    private func messageRow(
        _ ref: ChatSessionRef, _ visible: [ChatMessage], _ index: Int
    ) -> some View {
        let message = visible[index]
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
                    .font(.system(size: 22, weight: .semibold))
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
                .padding(.top, 22)
                .padding(.bottom, 18)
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
            guard let content = event.window?.contentView else { return event }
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
            let menu = NSMenu()
            let excerpt = String(anchor.prefix(28))
            menu.addItem(ClosureMenuItem(
                "Ask About \u{201C}\(excerpt)\(anchor.count > 28 ? "…" : "")\u{201D}"
            ) {
                openThread(ref: ref, anchor: anchor)
            })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(selection, forType: .string)
            })
            NSMenu.popUpContextMenu(menu, with: event, for: content)
            // Swallowed: the selection layer would have shown the system
            // text menu over ours.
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
                    withAnimation(.easeOut(duration: 0.2)) { changesCard = (count, hint) }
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

/// The floating "Scroll to bottom" pill, shown over a transcript (or a
/// thread) once the user has scrolled away from a followed stream.
/// Clicking it is the one way back into following.
struct ScrollToBottomButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LucideIcon("chevron-down", size: 13)
                Text("Scroll to bottom")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(hovered ? Theme.rowHovered : Theme.menuFill))
            .overlay(Capsule().strokeBorder(Theme.buttonStroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .transition(.opacity.combined(with: .offset(y: 6)))
    }
}

/// The bottom sentinel's offset within the transcript's viewport — how
/// far down the user is scrolled, measured against the viewport height.
struct ChatBottomYKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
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

/// The streaming tail of a conversation: the just-sent user message, the
/// turn's finished blocks, the text still streaming in, an approval
/// prompt when the agent asks, and the working/stop row. Renders nothing
/// when the session is idle and empty.
private struct LiveTurnView: View {
    @ObservedObject var session: ChatAgentSession
    let harness: ChatHarness
    /// The transcript above ends on an assistant reply.
    var continuesReply = false
    /// Fired as the live turn grows — the transcript follows the stream.
    var onGrow: () -> Void = {}
    /// Fired when a turn completes — the owner re-reads the transcript.
    let onTurnEnd: () -> Void

    /// The in-flight turn belongs to a thread — its stream renders in the
    /// thread panel, not the main flow (the Working… row stays as the
    /// only main-view hint).
    private var threadTurn: Bool {
        session.pendingUserText
            .map { ChatThread.anchor(ofUserText: $0) != nil } ?? false
    }

    /// Per-view memo of the parser-shape work, so a stream flush re-splits
    /// only the growing tail, not every finished block of the turn.
    @State private var shapes = LiveShapeCache()

    /// The live reply in the transcript parser's block shape, so the
    /// turn-end swap to the parsed copy changes nothing on screen.
    /// Identical to `ChatArchive.parsedShape(liveBlocks + [.text(stream)])`
    /// (parsedShape is per block), with finished blocks memoized.
    private var liveReplyBlocks: [ChatMessage.Block] {
        // The streaming tail minus any markdown still half-written
        // (`streamingStablePrefix`), so it never renders raw and snaps.
        let stable = ChatArchive.streamingStablePrefix(session.streamText)
        return shapes.shape(session.liveBlocks)
            + (stable.isEmpty ? [] : ChatArchive.splitMarkdown(stable))
    }

    /// The activity row is up: a turn running, a subagent working on, or
    /// a turn about to start.
    private var activityShowing: Bool {
        session.running || session.hasBackgroundAgent || session.turnImminent
    }

    /// While the agent works, the tool calls at the TAIL of the reply
    /// ride the activity row (2026-12-17): one line with the indicator,
    /// what it's doing, and an "N steps" dropdown, instead of a separate
    /// "N steps" row stacked above it. Once text follows them (or the
    /// turn ends) they're no longer the tail and fold into the reply
    /// where they were, the same place the row drew them.
    private var splitReply: (blocks: [ChatMessage.Block], steps: [ToolCall]) {
        let blocks = liveReplyBlocks
        guard activityShowing else { return (blocks, []) }
        var steps: [ToolCall] = []
        var end = blocks.count
        while end > 0, case let .tool(call) = blocks[end - 1] {
            steps.insert(call, at: 0)
            end -= 1
        }
        return (Array(blocks[..<end]), steps)
    }

    /// Carried exchanges are FINISHED turns waiting on the re-read, so
    /// they render the way it will show them: parsed block shape.
    private var carried: [ChatMessage] {
        guard !session.carriedTurns.isEmpty else { return [] }
        return ChatThread.strippingExchanges(session.carriedTurns).map { message in
            guard message.role == .assistant else { return message }
            return ChatMessage(
                id: message.id, role: .assistant,
                blocks: shapes.carriedShape(message.blocks)
            )
        }
    }

    /// The live reply picks up a reply the transcript already shows: an
    /// autonomous turn (background work finished) after the first one was
    /// absorbed. On disk the two are one message, so the live part draws
    /// without a header and at block spacing — no seam now, no jump when
    /// the re-read merges them.
    private var extendsReply: Bool {
        continuesReply && session.pendingUserText == nil
            && session.carriedTurns.isEmpty
    }

    var body: some View {
        Group {
            // Exchanges a newer send superseded before the transcript
            // caught up — without these, the earlier message vanished.
            // Thread exchanges stay out of the main flow here too.
            ForEach(carried) { message in
                MessageView(
                    message: message, harness: harness,
                    reservesToolbar: true, foldsWork: true
                )
                .equatable()
            }
            if let pending = session.pendingUserText, !threadTurn {
                // Through userBlocks so an attached capsule shows as its
                // chip while the turn streams, same as it will on disk.
                // Memoized: a pasted 20KB log went through the image-path
                // regex and the fence split on every stream flush.
                MessageView(
                    message: ChatMessage(
                        id: "live-user", role: .user,
                        blocks: shapes.userBlocks(pending)
                    ),
                    harness: harness,
                    reservesToolbar: true
                )
                .equatable()
            }
            // ONE message for the whole live reply: finished blocks plus
            // the text still streaming as its tail. Two views (blocks, then
            // stream) each drew their own header, and every finished text
            // block jumped from one to the other — the flicker.
            // Steps stay after the turn ends (2026-10-21): the finished
            // transcript shows them too, so the turn-end swap moves
            // nothing.
            let split = splitReply
            let replyBlocks = split.blocks
            if !threadTurn, !replyBlocks.isEmpty {
                // Equatable over the blocks (stable id): a flush that
                // changed the text re-renders it, an activity-only
                // publish (thinking tokens, the running step's words)
                // doesn't. The work folds exactly when the activity row
                // goes away — the transcript's rule, so the swap is still.
                MessageView(
                    message: ChatMessage(id: "live-reply", role: .assistant, blocks: replyBlocks),
                    harness: harness,
                    showsHeader: !extendsReply,
                    reservesToolbar: true,
                    foldsWork: !activityShowing,
                    streamingTail: !session.streamText.isEmpty
                )
                .equatable()
                // Message spacing (28) down to block spacing (12).
                .padding(.top, extendsReply ? -16 : 0)
            }
            if let approval = session.approval {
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
            if activityShowing {
                // Stop lives in the composer (the send button's slot).
                // The orbiting solar system is THE activity indicator — no
                // spinner anywhere in a turn. Thinking adds the CLI's live
                // token estimate (the terminal's "Thinking… 7.8k tokens");
                // a long think used to read as a hang here.
                // A background subagent keeps the row up between turns:
                // Claude ends the turn while the agent works on, and a
                // bare transcript there read as "done" (2026-10-01).
                TurnActivityRow(session: session, steps: threadTurn ? [] : split.steps)
                    .transition(.opacity)
            } else if !session.backgroundTasks.isEmpty {
                // A background shell (a build, a dev server) outliving the
                // turn: a quiet line, not the indicator — it can run for hours,
                // and Claude picks the chat back up itself when it ends.
                let count = session.backgroundTasks.count
                Text(count == 1
                    ? "1 background task running"
                    : "\(count) background tasks running")
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
            // Held messages: sent while the turn was running, waiting their
            // turn (like the terminal's queued line). Dimmed, with a clock
            // and a ✕ to drop one before it runs.
            ForEach(session.queued) { held in
                QueuedMessageRow(
                    text: held.text,
                    showsShortcuts: held.id == session.queued.last?.id,
                    onSendNow: { session.sendQueuedNow(held.id) },
                    onCancel: { session.cancelQueued(held.id) }
                )
            }
            if let error = session.lastError {
                if session.needsLogin {
                    LoginFailureNotice(session: session, error: error)
                } else {
                    HStack(spacing: 10) {
                        Text(error)
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.textDanger)
                            .lineLimit(3)
                        Button("Dismiss") { session.dismissError() }
                            .buttonStyle(.plain)
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.link)
                    }
                }
            }
        }
        // Level-triggered, not edge-triggered: `.task(id:)` runs on MOUNT
        // as well as on every bump, so a turn that ended while this view
        // wasn't on screen (first open still parsing, a navigation flash)
        // is absorbed the moment it appears — the old `.onChange` fired
        // into the void then, and the reply didn't show until the user
        // navigated away and back. The guard keeps a mount of an
        // already-absorbed session from re-reading for nothing.
        // The turn ending is the biggest height change a turn makes: the
        // activity row leaves, the narration folds into "Worked · N
        // steps", trailing steps rejoin the reply — all in one update.
        // Eased instead of snapped (2026-12-20); only that change
        // animates, never a streaming flush.
        // Only when the turn ENDS: animating the start too eased the
        // fresh bubble and activity row in while the send's scroll ran,
        // and the view moved under the user's eyes.
        .animation(activityShowing ? nil : .easeInOut(duration: 0.22), value: activityShowing)
        .task(id: session.completedTurns) {
            guard session.completedTurns > 0, session.hasUnabsorbedTurn
            else { return }
            onTurnEnd()
        }
        .onChange(of: session.streamText) { onGrow() }
        .onChange(of: session.liveBlocks.count) { onGrow() }
        .onChange(of: session.pendingUserText) { onGrow() }
        .onChange(of: session.approval != nil) { onGrow() }
        .onChange(of: session.queued.count) { onGrow() }
    }
}

/// Memo for `LiveTurnView`'s parser-shape work. `parsedShape` maps each
/// text block through `splitMarkdown` independently, so a finished
/// block's split is reused while its text is unchanged (same storage, a
/// pointer-fast compare); only the streaming tail is split per flush.
@MainActor
final class LiveShapeCache {
    private var live: [Int: (text: String, blocks: [ChatMessage.Block])] = [:]
    private var carried: [String: [ChatMessage.Block]] = [:]
    private var user: (text: String, blocks: [ChatMessage.Block])?

    func shape(_ blocks: [ChatMessage.Block]) -> [ChatMessage.Block] {
        var out: [ChatMessage.Block] = []
        out.reserveCapacity(blocks.count)
        for (index, block) in blocks.enumerated() {
            guard case let .text(text) = block else {
                out.append(block)
                continue
            }
            if let hit = live[index], hit.text == text {
                out += hit.blocks
            } else {
                let split = ChatArchive.splitMarkdown(text)
                live[index] = (text, split)
                out += split
            }
        }
        if live.count > blocks.count {
            live = live.filter { $0.key < blocks.count }
        }
        return out
    }

    func carriedShape(_ blocks: [ChatMessage.Block]) -> [ChatMessage.Block] {
        if carried.count > 64 { carried.removeAll() }
        return blocks.flatMap { block -> [ChatMessage.Block] in
            guard case let .text(text) = block else { return [block] }
            if let hit = carried[text] { return hit }
            let split = ChatArchive.splitMarkdown(text)
            carried[text] = split
            return split
        }
    }

    func userBlocks(_ text: String) -> [ChatMessage.Block] {
        if let user, user.text == text { return user.blocks }
        let blocks = ChatArchive.userBlocks(text)
        user = (text, blocks)
        return blocks
    }
}

/// A turn that failed because the CLI is signed out. For Claude, when the
/// composer's own signed-out row is already up, that row owns sign-in and
/// this shows only Retry / Dismiss: two stacked warnings with two "Sign
/// in again" buttons read as a broken chat. Other harnesses keep the full
/// notice, their only way back in.
private struct LoginFailureNotice: View {
    @ObservedObject var session: ChatAgentSession
    let error: String
    @ObservedObject private var claudeAuth = ClaudeAuthStore.shared

    private var composerOwnsSignIn: Bool {
        session.harness == .claude && claudeAuth.loggedIn == false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if !composerOwnsSignIn {
                // A signed-out CLI, not a failed turn: offer the login
                // flow instead of a dead end. The button opens the
                // project's terminal and starts the provider's own
                // sign-in (claude /login or codex login).
                InlineNotice(
                    kind: .error,
                    title: "\(session.harness.rawValue) isn't signed in",
                    message: error
                )
            }
            HStack(spacing: Theme.Space.s) {
                if !composerOwnsSignIn {
                    Button {
                        if session.harness == .claude {
                            ClaudeAuthStore.shared.signIn(project: session.projectPath)
                        } else {
                            PromptDelivery.login(
                                session.harness,
                                project: session.projectPath
                            )
                        }
                    } label: {
                        Text("Sign in again")
                            .font(Theme.Fonts.secondaryMedium)
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, Theme.Space.s)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.radiusControl)
                                    .fill(Theme.buttonFill)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Opens the project's terminal and runs the "
                        + "provider's sign-in; retry once you're in")
                }
                Button("Retry") { session.retryLast() }
                    .buttonStyle(.plain)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.link)
                    .help("Send the last message again")
                Button("Dismiss") { session.dismissError() }
                    .buttonStyle(.plain)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.link)
            }
        }
    }
}

/// The live turn's activity row: the orbiting solar system (THE activity
/// indicator — no spinner anywhere in a turn) plus what the agent is
/// doing in plain words. ONE implementation for the main transcript and
/// the thread panel: the panel had its own copy that still said a bare
/// "Working…" for every non-thinking step (2026-10-20) — exactly the
/// regression the 2026-09-28 note warns about. Thinking adds the CLI's
/// live token estimate (the terminal's "Thinking… 7.8k tokens"); a long
/// think used to read as a hang. A background subagent keeps the row up
/// between turns: Claude ends the turn while the agent works on, and a
/// bare transcript there read as "done" (2026-10-01).
struct TurnActivityRow: View {
    @ObservedObject var session: ChatAgentSession
    /// Sized to the line it labels (30 was twice the text's height and
    /// the heaviest moving thing on screen mid-reply).
    var indicatorSize: CGFloat = 18
    /// The reply's trailing tool calls: an "N steps" dropdown at the end
    /// of the line, opening the steps below it.
    var steps: [ToolCall] = []
    @State private var stepsOpen = false
    @State private var stepsHovered = false

    /// The step's name without its sentence-ending mark, so the ellipsis
    /// the row adds doesn't follow a period.
    private var thinkingName: String {
        let label = session.thinkingLabel ?? "Thinking"
        return label.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                OrbitIndicator(size: indicatorSize)
                activityText
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if !steps.isEmpty {
                    stepsToggle
                        .fixedSize()
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
            }
            if stepsOpen, !steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(steps) { call in
                        ToolCallView(call: call)
                    }
                }
                // Under the words, not the indicator.
                .padding(.leading, indicatorSize + 10)
            }
        }
    }

    @ViewBuilder
    private var activityText: some View {
        if !session.running {
            // Between turns: the subagent's own progress line, or
            // the turn Claude is about to start.
            Text((session.backgroundActivity
                ?? (session.turnImminent ? "Thinking" : "Subagent working")) + "…")
        } else if let tokens = session.thinkingTokens {
            // The summary's first sentence names the step
            // ("Planning the wave physics"); the token count
            // rides beside it as progress.
            Text(thinkingName + "…")
                + Text(tokens > 0 ? "  \(formatTokens(tokens)) tokens" : "")
                    .foregroundColor(Theme.textSecondary.opacity(0.7))
        } else {
            // What it's doing now: the running tool in plain
            // words, "Writing" while the reply streams. Before
            // the first event of a turn the model is reading the
            // prompt — thinking.
            Text(session.activity.map { $0 + "…" } ?? "Thinking…")
        }
    }

    private var stepsToggle: some View {
        let failed = steps.filter { $0.status == .failed }.count
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { stepsOpen.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                if failed > 0 {
                    Text("· \(failed) failed").foregroundStyle(Theme.textDanger)
                }
                LucideIcon("chevron-down", size: 11)
                    .rotationEffect(.degrees(stepsOpen ? 180 : 0))
            }
            .font(Theme.Fonts.secondary)
            .foregroundStyle(stepsHovered ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Theme.text.opacity(stepsHovered ? 0.09 : 0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { stepsHovered = $0 }
        .help(stepsOpen ? "Hide the steps" : "Show the steps")
    }
}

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
                .animation(.easeOut(duration: 0.15), value: mouseY == nil)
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
        Text(previewer.text(for: target.id, source: target.source))
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(Theme.menuFill)
                    .shadow(
                        color: Theme.floatShadowColor,
                        radius: 8, x: 0, y: 2
                    )
            )
            .overlay(Capsule().strokeBorder(Theme.borderSidebar, lineWidth: 1))
            .frame(maxWidth: 320, alignment: .leading)
            .fixedSize()
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

private struct QueuedMessageRow: View {
    let text: String
    /// The newest held message answers the composer's ⌘↩ / Esc, so only
    /// its actions wear the key hints.
    var showsShortcuts = false
    /// Interrupt the running turn and send this held message now.
    let onSendNow: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                LucideIcon("clock", size: 12)
                    .foregroundStyle(Theme.textSecondary)
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    // No clamp — a clipped queued message read as the
                    // input being truncated (it never was on the wire).
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSurface)
                    .fill(Theme.attachedWellFill)
            )
            .opacity(0.65)
            .help("Queued. Sends when the current turn finishes.")
            HStack(spacing: 2) {
                QueuedAction(
                    title: "Send Now", keys: showsShortcuts ? "⌘↩" : nil,
                    help: "Stop the current turn and send this now",
                    action: onSendNow
                )
                QueuedAction(
                    title: "Cancel", keys: showsShortcuts ? "Esc" : nil,
                    help: "Remove this message",
                    action: onCancel
                )
            }
        }
        .padding(.leading, 40)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// One of a held message's actions: a quiet text button with its key.
private struct QueuedAction: View {
    let title: String
    let keys: String?
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
                if let keys {
                    Text(keys)
                        .foregroundStyle(Theme.textSecondary.opacity(0.7))
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(hovered ? Theme.rowHovered : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// The composer's "+": a rounded-square wash on hover and an instant
/// "Add" tip above it (the system tooltip waits about a second).
private struct ComposerAddButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon("plus", size: 17)
                .foregroundStyle(Theme.text)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .overlay(alignment: .top) {
            if hovered {
                TipCard(text: "Add")
                    .fixedSize()
                    .offset(y: -30)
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

    var body: some View {
        if let tokens = session.contextTokens, session.contextWindow > 0,
           Double(tokens) / Double(session.contextWindow) >= minFraction {
            let fraction = min(1, Double(tokens) / Double(session.contextWindow))
            HStack(spacing: 6) {
                ContextBar(
                    pct: fraction,
                    color: Theme.Context.color(for: fraction),
                    trackWidth: 56,
                    trackHeight: 4
                )
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(Theme.Fonts.meta)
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

/// The agent asked for something — the same decision the terminal would
/// prompt for, rendered in the chat. Deliberately light (2026-09-28): no
/// border, just the composer's own wash behind it. Three shapes
/// (2026-10-21): a permission (the typed call — diff, command — with
/// Allow / Auto / Deny; "Auto" allows this one and moves the chat to
/// Full access), a question (options as buttons, multi-select, an Other
/// field; the picks go back as the tool's answer), and a plan (the
/// markdown with Approve / Reject + feedback).
struct ApprovalCard: View {
    let request: ChatAgentSession.ApprovalRequest
    let onAllow: () -> Void
    /// nil when the harness's permission mode isn't Houston's to set.
    let onAuto: (() -> Void)?
    let onDeny: () -> Void
    /// Question answers (nil = the harness can't take them; the card
    /// falls back to Allow/Deny).
    var onAnswer: (([String: String]) -> Void)? = nil
    /// Plan rejection with feedback.
    var onReject: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch request.kind {
            case .question where onAnswer != nil && !(request.call?.questions.isEmpty ?? true):
                QuestionCard(
                    questions: request.call?.questions ?? [],
                    onAnswer: onAnswer ?? { _ in },
                    onDismiss: onDeny
                )
            case .plan where onReject != nil:
                PlanCard(
                    plan: request.call?.content ?? "",
                    onApprove: onAllow,
                    onReject: onReject ?? { _ in }
                )
            default:
                permissionBody
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The composer's wash, no stroke — it reads as part of the turn,
        // not a dialog dropped into it.
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                .fill(Theme.sidebarFill.opacity(0.6))
        )
    }

    private var permissionBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
            if let call = request.call {
                // The typed call: an edit's diff, a command, a path —
                // what the terminal's prompt would print.
                switch call.kind {
                case .edit, .write:
                    if let diff = call.diff {
                        DiffView(diff: diff, path: call.filePath)
                    }
                case .shell:
                    if let command = call.command {
                        CodeCardLite(text: command, label: "command")
                    }
                default:
                    if !call.detail.isEmpty {
                        Text(call.detail)
                            .font(Theme.Fonts.monoSmall)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(6)
                            .textSelection(.enabled)
                    } else if let path = call.filePath {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(Theme.Fonts.monoSmall)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            } else if !request.detail.isEmpty {
                Text(request.detail)
                    .font(Theme.Fonts.monoSmall)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
            HStack(spacing: 6) {
                ApprovalButton(label: "Allow", primary: true, action: onAllow)
                if let onAuto {
                    Button(action: onAuto) {
                        HStack(spacing: 4) {
                            LucideIcon("zap", size: 11)
                            Text("Allow all")
                        }
                        .font(Theme.Fonts.secondaryMedium)
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusControl)
                                .fill(Theme.rowHovered)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Allow, and switch this chat to \(ChatPermissionMode.full.label): "
                        + "nothing asks again")
                }
                Button(action: onDeny) {
                    Text("Deny")
                        .font(Theme.Fonts.secondaryMedium)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
    }
}

/// A filled or quiet action button for the approval cards.
struct ApprovalButton: View {
    let label: String
    var primary = false
    var enabled = true
    /// Stretch across the container (a row's CTA under its text).
    var fullWidth = false
    let action: () -> Void

    var body: some View {
        HoustonButton(
            title: label, variant: primary ? .primary : .secondary,
            enabled: enabled, fullWidth: fullWidth, action: action
        )
    }
}

/// AskUserQuestion, answered in the chat: each question's options as
/// pick buttons (several for a multi-select), an "Other" field, Submit
/// once every question has an answer.
struct QuestionCard: View {
    let questions: [ToolCall.Question]
    let onAnswer: ([String: String]) -> Void
    let onDismiss: () -> Void

    /// question text → picked labels.
    @State private var picks: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]

    private func answer(for question: ToolCall.Question) -> String? {
        let typed = (other[question.text] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = question.options.map(\.label).filter { picks[question.text]?.contains($0) == true }
        let parts = chosen + (typed.isEmpty ? [] : [typed])
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var complete: Bool {
        questions.allSatisfy { answer(for: $0) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: 6) {
                    if !question.header.isEmpty {
                        Text(question.header.uppercased())
                            .font(Theme.Fonts.label)
                            .kerning(0.5)
                            .foregroundStyle(Theme.heading)
                    }
                    Text(question.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(question.options) { option in
                        let on = picks[question.text]?.contains(option.label) == true
                        Button {
                            var set = picks[question.text] ?? []
                            if question.multiSelect {
                                if on { set.remove(option.label) } else { set.insert(option.label) }
                            } else {
                                set = on ? [] : [option.label]
                            }
                            picks[question.text] = set
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                LucideIcon(
                                    on ? "circle-check" : "circle", size: 13
                                )
                                .foregroundStyle(on ? Theme.link : Theme.textSecondary.opacity(0.6))
                                .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label)
                                        .font(Theme.Fonts.bodyMedium)
                                        .foregroundStyle(Theme.text)
                                    if !option.description.isEmpty {
                                        Text(option.description)
                                            .font(Theme.Fonts.secondary)
                                            .foregroundStyle(Theme.textSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.radiusControl)
                                    .fill(on ? Theme.link.opacity(0.1) : Theme.rowHovered.opacity(0.6))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    TextField(
                        "Other…",
                        text: Binding(
                            get: { other[question.text] ?? "" },
                            set: { other[question.text] = $0 }
                        ),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .lineLimit(1...4)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusControl)
                            .fill(Theme.attachedWellFill)
                    )
                }
            }
            HStack(spacing: 6) {
                ApprovalButton(label: "Submit", primary: true, enabled: complete) {
                    var answers: [String: String] = [:]
                    for question in questions {
                        answers[question.text] = answer(for: question) ?? ""
                    }
                    onAnswer(answers)
                }
                Button(action: onDismiss) {
                    Text("Skip")
                        .font(Theme.Fonts.secondaryMedium)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .help("Decline to answer; the agent continues without it")
            }
        }
    }
}

/// ExitPlanMode: the plan as markdown, Approve to let the agent start,
/// Reject with a note on what to change.
struct PlanCard: View {
    let plan: String
    let onApprove: () -> Void
    let onReject: (String) -> Void

    @State private var feedback = ""
    @State private var rejecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                LucideIcon("list-ordered", size: 13)
                Text("Plan")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            if plan.isEmpty {
                Text("The agent is ready to start work.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                MarkdownBlockView(text: plan, color: Theme.chatProse)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusSurface)
                            .fill(Theme.attachedWellFill)
                    )
            }
            if rejecting {
                TextField("What should change?", text: $feedback, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .lineLimit(1...5)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusControl)
                            .fill(Theme.attachedWellFill)
                    )
            }
            HStack(spacing: 6) {
                if rejecting {
                    ApprovalButton(label: "Send feedback", primary: true) { onReject(feedback) }
                    Button("Back") { rejecting = false }
                        .buttonStyle(.plain)
                        .font(Theme.Fonts.secondaryMedium)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    ApprovalButton(label: "Approve", primary: true, action: onApprove)
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { rejecting = true }
                    } label: {
                        Text("Reject…")
                            .font(Theme.Fonts.secondaryMedium)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                }
            }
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
        VStack(alignment: .leading, spacing: 4) {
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
                HStack(spacing: 5) {
                    LucideIcon("triangle-alert", size: 12)
                    Text(dropError)
                        .font(Theme.Fonts.secondary)
                        .lineLimit(2)
                }
                .foregroundStyle(Theme.textDanger)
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
                // below.
                inputArea
                    // Frosted glass: the sky reads through the blur. The
                    // sidebarFill wash on top keeps the text at full
                    // contrast.
                    .background(
                        barFill(RoundedRectangle(cornerRadius: cardRadius))
                            .shadow(color: .black.opacity(0.1), radius: 10, x: 0, y: 3)
                    )
                    // Borderless (2026-09-23 mock); only a drag-target ring.
                    .overlay {
                        if dropTargeted {
                            RoundedRectangle(cornerRadius: cardRadius)
                                .strokeBorder(Theme.link, lineWidth: 1.5)
                        }
                    }
                    .overlay(alignment: .topLeading) { completionOverlay }

                // The bar under the card, CENTERED: the attach "+" as its
                // own frosted square, then the picker pill (project +
                // model, effort riding in the model chip) beside it.
                HStack(alignment: .center, spacing: 6) {
                    attachButton
                        .background(pickerFill)
                    HStack(alignment: .center, spacing: 6) { pickers }
                        .padding(.horizontal, 9)
                        .frame(height: 30)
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
                withAnimation(.easeOut(duration: 0.15)) { dropError = error }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    withAnimation(.easeOut(duration: 0.3)) { dropError = nil }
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

    /// A transcript's composer (2026-12-19): ONE rounded input card
    /// floating over the page, "+" at its left, then the field, then the
    /// model chip (effort inside it), the context meter once it matters,
    /// and send. No second row under the card, like Claude desktop and
    /// ChatGPT.
    private var dockedBar: some View {
        let card = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return HStack(spacing: 0) {
            attachButton
                .padding(.leading, 10)
            inputArea
        }
        .background(card.fill(Theme.inputFill))
        .overlay(card.strokeBorder(Theme.inputBorder, lineWidth: 1))
        .overlay {
            if dropTargeted {
                card.strokeBorder(Theme.link, lineWidth: 1.5)
            }
        }
        .overlay(alignment: .topLeading) { completionOverlay }
        // The transcript's column width (800), centered under it.
        .frame(maxWidth: 800)
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }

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
            onPermission: { permission = $0 }
        )
        .equatable()
    }

    /// Frosted glass + the sidebarFill wash that keeps text at full
    /// contrast over whatever scrolls behind.
    private func barFill<S: Shape>(_ shape: S) -> some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Theme.sidebarFill.opacity(0.6))
        }
    }

    /// The text field with the controls riding inside: vertically
    /// centered on a transcript's bar (growing with the draft), send
    /// alone at the bottom-right on the taller new-chat card (its chips
    /// sit in the pill under the card).
    private var inputArea: some View {
        HStack(alignment: attached ? .center : .bottom, spacing: 0) {
            inputField
                .padding(.leading, 16)
                .padding(.trailing, attached ? 4 : 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: attached ? 42 : 64)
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
            HStack(spacing: 10) {
                if attached {
                    pickers
                    // Only once it matters: rollover at 80% is automatic.
                    if let runningSession {
                        ContextMeter(session: runningSession, minFraction: 0.5)
                    }
                }
                SendSlot(
                    blank: draft.blank,
                    hasStaged: !attachments.isEmpty || !stagedCapsules.isEmpty
                        || !stagedFragments.isEmpty,
                    runningSession: runningSession,
                    onSend: send
                )
            }
            .padding(attached ? 9 : 10)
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

    /// The card's corner radius: 12 on a transcript's compact bar
    /// (Figma 778:1713), 16 on the taller new-chat card.
    private var cardRadius: CGFloat { attached ? 12 : 16 }

    private var effectiveProject: String {
        selectedProject ?? NSHomeDirectory()
    }

    /// Send while idle, Stop while the session's turn runs — one slot,
    /// observed so the swap tracks the stream live.
    private struct SendStopButton: View {
        @ObservedObject var session: ChatAgentSession
        let sendDisabled: Bool
        let onSendTap: () -> Void

        var body: some View {
            if session.running {
                Button(action: { session.interrupt() }) {
                    LucideIcon("square", size: 13)
                        .foregroundStyle(Theme.ctaText)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(Theme.ctaFill))
                        .contentShape(RoundedRectangle(cornerRadius: Theme.radiusSurface))
                }
                .buttonStyle(.plain)
                .help("Stop this turn")
            } else {
                SendGlyphButton(disabled: sendDisabled, action: onSendTap)
            }
        }
    }

    private struct SendGlyphButton: View {
        let disabled: Bool
        let action: () -> Void
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            // Nothing to send: a quiet ink wash (black on light, white
            // on dark) at 5%, the arrow at 20%. Not the accent dimmed.
            let ink: Color = scheme == .dark ? .white : .black
            Button(action: action) {
                LucideIcon("arrow-up", size: 14)
                    .foregroundStyle(disabled ? ink.opacity(0.2) : Theme.ctaText)
                    .frame(width: 32, height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusSurface)
                            .fill(disabled ? ink.opacity(0.05) : Theme.ctaFill)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Theme.radiusSurface))
            }
            .buttonStyle(.plain)
            .disabled(disabled)
        }
    }

    private var inputField: some View {
        ComposerInputField(
            draft: draft, placeholder: placeholder, focus: $inputFocused,
            harness: model.harness, projectPath: projectPath,
            draftKey: draftKey, runningSession: runningSession,
            onSubmit: send, onStage: stage
        )
        // Transcript bar: a single centered line (the card's 42px
        // minHeight sets the resting height); more lines grow it, to 10.
        // New-chat card: a text AREA — the line sits at the top of the
        // well with open space under it. The whole well is the click
        // target for focus. No horizontal inset — the text's left edge
        // lines up with the + circle below it.
        .padding(.top, attached ? 0 : 10)
        .padding(.bottom, attached ? 0 : 8)
        .padding(.horizontal, 2)
        .frame(minHeight: attached ? nil : 58, alignment: .topLeading)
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

    /// The bar's frosted fill — 8px radius, not a capsule; the same
    /// glass as the input card above, not the recessed tile gray. Shared
    /// by the attach square and the picker pill so they read as a set.
    private var pickerFill: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.sidebarFill.opacity(0.6))
        }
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
                            LucideIcon("circle-x", size: 14)
                                .foregroundStyle(.white, .black.opacity(0.6))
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
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSurface))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSurface)
                    .stroke(Theme.buttonStroke, lineWidth: 1)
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
        TextField(placeholder, text: $draft.text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 16))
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
            HStack(spacing: 10) {
                LucideIcon("key", size: 13)
                    .foregroundStyle(Theme.textWarning)
                Text(connections.isInstalled(service) == false
                    ? "\(service.name) isn\u{2019}t installed."
                    : "\(service.name) isn\u{2019}t connected.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                HoustonButton(title: "Set up \(service.name)") {
                    ConnectionStore.present(project: project, service: service)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.inputFill.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.inputBorder, lineWidth: 1))
            .modifier(AboveInputRow(attached: attached))
            .transition(.opacity)
        }
        // Signed out of Claude (the CLI's own `auth status` says so):
        // say it before the send fails, with the way back in.
        if model.harness == .claude, claudeAuth.loggedIn == false {
            HStack(spacing: 8) {
                LucideIcon("key", size: 12)
                Text("Claude is signed out.")
                    .font(Theme.Fonts.secondary)
                Button {
                    claudeAuth.signIn(project: projectPath ?? NSHomeDirectory())
                } label: {
                    Text("Sign in again")
                        .font(Theme.Fonts.secondaryMedium)
                        .foregroundStyle(Theme.link)
                }
                .buttonStyle(.plain)
                .help("Opens the project's terminal and runs claude /login")
            }
            .foregroundStyle(Theme.textWarning)
            .modifier(AboveInputRow(attached: attached))
            .transition(.opacity)
        }
    }
}

/// The composer's pickers: the project chip (new chat only), a harness
/// chip ONLY when the model runs on a CLI that isn't its own (Pi), and
/// ONE model chip ("Opus 5.5 · High") whose menu carries the providers,
/// effort, which CLI runs it, permissions and the project default.
/// Equatable on the picks, so a composer re-render skips it; only a
/// changed pick or a store it reads rebuilds the menus.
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

    @ObservedObject private var localModels = LocalModelStore.shared
    @ObservedObject private var providerAuth = ProviderAuthStore.shared
    /// Observed so a refreshed model list rebuilds the menu in place.
    @ObservedObject private var modelCatalog = ModelCatalog.shared

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.model == b.model && a.permission == b.permission
            && a.effort == b.effort && a.effortLabel == b.effortLabel
            && a.projectChoices == b.projectChoices
            && a.effectiveProject == b.effectiveProject
            && a.projectPath == b.projectPath
    }

    var body: some View {
        HStack(spacing: 8) {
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

    private static func chip(_ text: String, tint: Color? = nil) -> some View {
        HStack(spacing: 3) {
            Text(text)
                .font(.system(size: 13))
                .lineLimit(1)
            LucideIcon("chevrons-up-down", size: 10)
        }
        .foregroundStyle(tint ?? Theme.text)
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .contentShape(RoundedRectangle(cornerRadius: Theme.radiusControl))
    }

    /// Where the chat runs — the leading chip on a new chat. Home stands
    /// in for "no project".
    private func projectMenu(_ choices: [String]) -> some View {
        Menu {
            Toggle("No project", isOn: Binding(
                get: { effectiveProject == NSHomeDirectory() },
                set: { _ in onSelectProject?(NSHomeDirectory()) }
            ))
            Divider()
            ForEach(choices, id: \.self) { path in
                Toggle((path as NSString).lastPathComponent, isOn: Binding(
                    get: { effectiveProject == path },
                    set: { _ in onSelectProject?(path) }
                ))
            }
        } label: {
            Self.chip(effectiveProject == NSHomeDirectory()
                ? "No project"
                : (effectiveProject as NSString).lastPathComponent)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Project this chat runs in")
    }

    /// The one chip: every model across the harnesses (picking one
    /// selects its harness), with effort, the CLI choice, the permission
    /// modes and the project default riding along.
    private var modelMenu: some View {
        let levels = effortLevels
        let label = levels.isEmpty || effortLabel == nil
            ? model.label : "\(model.label) \u{00B7} \(effortLabel!)"
        return Menu {
            // One submenu per provider, each carrying its own sign-in
            // path at the bottom.
            Menu("Claude") {
                ForEach(ChatModelChoice.claude, id: \.self) { choice in
                    modelItem(choice)
                }
                Divider()
                Button("Sign in to Claude…") { providerAuth.signInClaude() }
            }
            Menu("OpenAI") {
                ForEach(ChatModelChoice.openAI, id: \.self) { choice in
                    modelItem(choice)
                }
                Divider()
                if providerAuth.codexSignedIn {
                    Button("Sign out of OpenAI…") { providerAuth.signOutOpenAI() }
                } else {
                    Button("Sign in to OpenAI…") { providerAuth.signInOpenAI() }
                }
            }
            ForEach(ChatProvider.cloud) { provider in
                cloudProviderMenu(provider)
            }
            // Only with models to pick: a disabled "not installed" row
            // is a dead end.
            if !localModels.mlxModels.isEmpty {
                Menu("MLX Core") {
                    ForEach(localModels.mlxModels, id: \.self) { name in
                        modelItem(.mlx(name))
                    }
                }
            }
            if !levels.isEmpty {
                // No "Default" entry — the chip always names a real level
                // (activeEffort resolves the CLI's default), so an opaque
                // "whatever the CLI decides" option would only hide it.
                Section("Effort") {
                    ForEach(levels, id: \.arg) { level in
                        Toggle(level.label, isOn: Binding(
                            get: { effort == level.arg },
                            set: { _ in onEffort(level.arg) }
                        ))
                    }
                }
            }
            // Only when the model CAN hop (to Pi, or from Pi back home);
            // a model with one possible CLI has nothing to choose here.
            if harnessOptions.count > 1, model.harness != .pi {
                Section("Run with") { harnessItems }
            }
            Section("Permissions") {
                if model.harness == .claude {
                    // Spawn-time flag: a change respawns the warm process
                    // on the next pick (it's part of `claudeKey`).
                    Toggle(isOn: Binding(
                        get: { HoustonSettings.read().chatChrome },
                        set: { on in
                            var settings = HoustonSettings.read()
                            settings.chatChrome = on
                            HoustonSettings.write(settings)
                            onPermission(permission)
                        }
                    )) {
                        Text("Claude in Chrome")
                        Text("Lets Claude use your Chrome through its extension")
                    }
                }
                ForEach(ChatPermissionMode.offered(for: model.harness), id: \.self) { mode in
                    Toggle(isOn: Binding(
                        get: { permission == mode },
                        set: { _ in onPermission(mode) }
                    )) {
                        Text(mode.label)
                        Text(mode.detail)
                    }
                }
            }
            if let projectPath {
                Divider()
                // The picked model becomes what NEW chats in this project
                // open on. Unchecking clears it (back to the harness
                // default). Reads settings on each menu build, which is
                // only when a pick changes (this view is equatable).
                Toggle(isOn: Binding(
                    get: {
                        ChatModelChoice.projectDefault(for: projectPath)
                            .map { $0.matchesDefault(model) } ?? false
                    },
                    set: { on in
                        ChatModelChoice.setProjectDefault(on ? model : nil, for: projectPath)
                    }
                )) {
                    Text("Default for \((projectPath as NSString).lastPathComponent)")
                    Text("New chats here start on \(model.label)")
                }
            }
            Divider()
            Menu("Manage") {
                Button("Connections…") {
                    ConnectionStore.present(project: effectiveProject)
                }
                // Pulls models.json from the repo and overlays the Claude /
                // OpenAI lists — how a new model arrives without an app
                // update.
                Button(modelCatalog.refreshing
                    ? "Refreshing model list…" : "Refresh Model List") {
                    modelCatalog.refresh()
                }
                .disabled(modelCatalog.refreshing)
            }
        } label: {
            Self.chip(label, tint: permission == .full ? Theme.textWarning : nil)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Model, effort, and what it may do without asking")
    }

    /// A cloud provider's submenu: its usable models (the provider's API
    /// speaks the Responses wire codex needs), with sign-in / sign-out at
    /// the bottom. Sign-in opens the provider's console in the browser;
    /// the key pastes back into Houston.
    private func cloudProviderMenu(_ provider: ChatProvider) -> some View {
        Menu(provider.name) {
            ForEach(provider.models, id: \.arg) { m in
                modelItem(ChatModelChoice(
                    label: m.label, harness: provider.harness, arg: m.arg,
                    provider: provider.id
                ))
                // Signed out is NOT a reason to disable: picking it opens
                // the Connections dialog instead of dead-ending.
                .disabled(!provider.compatible)
            }
            Divider()
            if providerAuth.signedIn(provider.id) {
                Button("Sign out of \(provider.name)") {
                    providerAuth.clearKey(for: provider.id)
                }
            } else if provider.harness == .gemini {
                // Gemini: real browser OAuth through its CLI's ACP surface;
                // the key console stays as the fallback.
                Button("Sign in with Google…") { providerAuth.signInGemini() }
                Button("Use an API Key…") { providerAuth.beginSignIn(provider) }
            } else if provider.harness == .grok {
                // Grok Build owns its own browser OAuth (`grok login`).
                Button("Sign in to Grok…") {
                    PromptDelivery.login(.grok, project: effectiveProject)
                }
            } else {
                Button("Sign in to \(provider.name)…") {
                    providerAuth.beginSignIn(provider)
                }
            }
        }
    }

    /// A menu row that carries the native checkmark on the current pick.
    private func modelItem(_ choice: ChatModelChoice) -> some View {
        Toggle(choice.label, isOn: Binding(
            get: { model == choice },
            set: { _ in
                onPick(choice)
                // A model whose service is signed out opens the way in.
                if let service = ConnectionStore.shared.blocked(for: choice) {
                    ConnectionStore.present(project: effectiveProject, service: service)
                }
            }
        ))
    }

    /// The chip shown only while the model runs on Pi: back to its own
    /// CLI, or Pi's setup.
    private var harnessMenu: some View {
        Menu {
            harnessItems
        } label: {
            Self.chip(Self.harnessLabel(model.harness))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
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

    @ViewBuilder
    private var harnessItems: some View {
        ForEach(harnessOptions, id: \.harness) { option in
            Toggle(Self.harnessLabel(option.harness), isOn: Binding(
                get: { model.harness == option.harness },
                set: { _ in onPick(option.model) }
            ))
        }
        Divider()
        // Pi's auth is its own TUI (API keys or provider OAuth,
        // stored in ~/.pi) — the setup runs in a terminal pane.
        Button("Set up Pi…") {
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

/// The app's accent: the user's chat bubble and every primary button
/// (mirrored into `AccentBox` for the Theme tokens), persisted in
/// settings.json. Empty hex = the defaults.
@MainActor
final class ChatStyleStore: ObservableObject {
    static let shared = ChatStyleStore()

    @Published private(set) var bubbleHex: String
    @Published private(set) var textHex: String

    private init() {
        let settings = HoustonSettings.read()
        bubbleHex = settings.chatBubbleColor
        textHex = settings.chatTextColor
    }

    var bubble: Color { Self.color(bubbleHex) ?? Theme.chatUserFill }
    var text: Color { Self.color(textHex) ?? .white }
    var isDefault: Bool { bubbleHex.isEmpty && textHex.isEmpty }

    func setBubble(_ color: Color) {
        bubbleHex = Self.hex(color)
        persist()
    }

    func setText(_ color: Color) {
        textHex = Self.hex(color)
        persist()
    }

    func reset() {
        bubbleHex = ""
        textHex = ""
        persist()
    }

    private func persist() {
        var settings = HoustonSettings.read()
        settings.chatBubbleColor = bubbleHex
        settings.chatTextColor = textHex
        HoustonSettings.write(settings)
        AccentBox.shared.set(fillHex: bubbleHex, textHex: textHex)
    }

    private static func color(_ hex: String) -> Color? {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return Color(hex: value)
    }

    private static func hex(_ color: Color) -> String {
        guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return "" }
        return String(
            format: "%02X%02X%02X",
            Int(round(ns.redComponent * 255)),
            Int(round(ns.greenComponent * 255)),
            Int(round(ns.blueComponent * 255))
        )
    }
}

// MARK: - Messages

/// One rendered message — user bubble or agent prose. Internal (not
/// private) so the capsule dialog renders its transcript identically.
struct MessageView: View {
    let message: ChatMessage
    let harness: ChatHarness
    /// Tool chips show during a live turn (the "it's working" feedback)
    /// and drop out of finished transcripts — prose only, like the
    /// desktop apps.
    var showTools = true
    /// Off when this message visually extends the one above it (a live
    /// autonomous turn under the reply it will merge into on disk).
    var showsHeader = true
    /// Threads per paragraph, keyed by the paragraph's block key — each
    /// entry is one anchor (whole paragraph or a selected run inside it)
    /// with its reply count.
    var blockThreads: [String: [(anchor: String, count: Int)]] = [:]
    /// Present = reply paragraphs are threadable: hover shows "ask about
    /// this", and existing threads wear their reply-count chips.
    var onThread: ((String) -> Void)? = nil
    /// Present = a finished message with the toolbar (copy / retry / edit
    /// / branch) under it on hover. nil for live and carried turns.
    var actions: MessageActions? = nil
    /// Hold the toolbar's room without the toolbar: the live turn has no
    /// actions yet, but its committed copy will — and an invisible
    /// toolbar still takes space, so without this every turn grew ~50pt
    /// at the swap (2026-12-20).
    var reservesToolbar = false
    /// A FINISHED reply: everything up to its last tool call (narration
    /// and steps alike) folds into one "Worked · N steps" disclosure and
    /// only the answer after it shows at full size. The transcript and
    /// carried turns pass true; the live reply passes true the moment its
    /// activity row goes away, so the turn-end swap moves nothing.
    var foldsWork = false
    /// The last block is the live stream's growing tail: rendered, but
    /// kept out of the app-lifetime render cache.
    var streamingTail = false
    /// Identity of what the (uncompared) closures act on: the chat file
    /// and project. Part of `==`, so a row is never reused across chats.
    var actionsKey = ""

    /// Hover lives in a reference the body never reads, so the pointer
    /// crossing a message (which scrolling does constantly) re-renders
    /// only the toolbar, never the message's text.
    @State private var hover = HoverFlag()

    var body: some View {
        if message.role == .user {
            // The user's turn: a quiet neutral card pushed right
            // (2026-12-17; it wore the accent color before), body text.
            VStack(alignment: .trailing, spacing: 4) {
                HStack {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 8) {
                        blocksView
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusFloat).fill(Theme.chatUserBubble))
                    .frame(maxWidth: 500, alignment: .trailing)
                }
                if let actions {
                    HoverToolbar(hover: hover, message: message, actions: actions)
                } else if reservesToolbar {
                    Color.clear.frame(height: MessageToolbar.height)
                }
            }
            .onHover { hover.set($0) }
        } else {
            // The agent's turn: plain rich text on the page. 12pt between
            // blocks — thoughts, tool folds, and prose need air to read
            // as separate beats (8 packed them into one column of lines).
            VStack(alignment: .leading, spacing: 12) {
                // No harness label over replies (2026-12-17): the user
                // bubble on the right is the only speaker marker needed.
                blocksView
                if let actions {
                    HoverToolbar(hover: hover, message: message, actions: actions)
                        .padding(.top, -6)
                } else if reservesToolbar {
                    Color.clear.frame(height: MessageToolbar.height)
                        .padding(.top, -6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hover.set($0) }
        }
    }

    /// Index of the message's last tool block. In an agent turn, prose
    /// at or before it is working narration ("let me look at…", notes
    /// between tool runs); prose after it is the turn's actual statement.
    /// Narration renders secondary so the final answer is the only text
    /// at full contrast — the two were indistinguishable (2026-09-16).
    /// Live turns get this for free: streamed text flushes into the
    /// block list ahead of each arriving tool chip, so it dims the
    /// moment the agent goes back to work.
    private var lastToolIndex: Int? {
        message.blocks.lastIndex {
            if case .tool = $0 { return true }
            return false
        }
    }

    /// Where narration ends: blocks before this index are working prose.
    /// Computed ONCE per body pass (it used to be re-derived per block,
    /// O(blocks²) on every render of a long agent turn).
    private var narrationEnd: Int? {
        message.role == .assistant ? lastToolIndex : nil
    }

    /// Blocks with consecutive tool chips folded into a single run — a
    /// long stretch of Bash/Read/Edit rows buried the prose between them
    /// (2026-09-17), so a run of 2+ renders as a collapsed "N steps"
    /// disclosure the user can expand; a lone tool stays a plain chip.
    /// `.work` is a finished reply's whole working prefix (`foldsWork`).
    private enum Piece: Identifiable {
        case block(Int, ChatMessage.Block)
        case toolRun(Int, [ToolCall])
        /// Blocks 0...end (narration and steps), folded behind one header.
        case work(end: Int, calls: [ToolCall])

        var id: String {
            switch self {
            // Positional, not the block's content hash: a streaming tail
            // changes content every flush, and a content id made SwiftUI
            // tear the paragraph down and rebuild it each time (flicker).
            // A message's block order is stable, so the index is too.
            case let .block(index, _): "b:\(index)"
            // Keyed by start index alone, like the expansion state. The
            // count used to ride in the id, which tore the run's view
            // down and rebuilt it on every new step of a live turn; the
            // body re-renders with the new count without it.
            case let .toolRun(start, _): "run:\(start)"
            // One per message, at the head; positional like the rest.
            case .work: "work:0"
            }
        }
    }

    /// Block and tool-run pieces over `range` of the message's blocks.
    private func plainPieces(_ range: Range<Int>) -> [Piece] {
        var out: [Piece] = []
        var run: [ToolCall] = []
        var runStart = 0
        func flush() {
            guard !run.isEmpty else { return }
            out.append(.toolRun(runStart, run))
            run = []
        }
        for index in range {
            let block = message.blocks[index]
            if case let .tool(call) = block {
                guard showTools else { continue }
                if run.isEmpty { runStart = index }
                run.append(call)
            } else {
                flush()
                out.append(.block(index, block))
            }
        }
        flush()
        return out
    }

    private func pieces(narrationEnd end: Int?) -> [Piece] {
        let all = 0..<message.blocks.count
        // Same rule for the live reply and the transcript (both see the
        // parser's block shape), so the fold never moves at the swap.
        guard foldsWork, showTools, let end else { return plainPieces(all) }
        let calls = message.blocks[...end].compactMap { block -> ToolCall? in
            if case let .tool(call) = block { return call }
            return nil
        }
        return [.work(end: end, calls: calls)] + plainPieces((end + 1)..<all.upperBound)
    }

    @State private var expandedRuns: Set<Int> = []
    @State private var workOpen = false

    @ViewBuilder
    private var blocksView: some View {
        let end = narrationEnd
        ForEach(pieces(narrationEnd: end)) { piece in
            switch piece {
            case let .work(workEnd, calls):
                WorkFoldView(calls: calls, expanded: $workOpen) {
                    ForEach(plainPieces(0..<(workEnd + 1))) { inner in
                        plainPieceView(inner, narrationEnd: end)
                    }
                }
            default:
                plainPieceView(piece, narrationEnd: end)
            }
        }
    }

    @ViewBuilder
    private func plainPieceView(_ piece: Piece, narrationEnd end: Int?) -> some View {
        switch piece {
        case let .block(index, block):
            blockView(index: index, block: block, narration: end.map { index < $0 } ?? false)
        case let .toolRun(start, run):
            toolRunView(start: start, run: run, narration: end.map { start < $0 } ?? false)
        case .work:
            EmptyView()
        }
    }

    @ViewBuilder
    private func toolRunView(start: Int, run: [ToolCall], narration: Bool) -> some View {
        ToolRunView(
            calls: run,
            expanded: Binding(
                get: { expandedRuns.contains(start) },
                set: { if $0 { expandedRuns.insert(start) } else { expandedRuns.remove(start) } }
            ),
            dimmed: narration
        )
    }

    /// "Ask About Selected Text": thread the highlighted run when it can
    /// be captured and belongs to this paragraph; fall back to the whole
    /// paragraph so the menu item never dead-ends.
    private func askAboutSelection(
        blockText: String, blockAnchor: String, onThread: (String) -> Void
    ) {
        if let selection = ChatThread.capturedSelection() {
            let anchor = ChatThread.anchorKey(for: selection)
            if !anchor.isEmpty,
               ChatThread.matchable(blockText)
                   .contains(ChatThread.matchable(anchor)) {
                onThread(anchor)
                return
            }
        }
        onThread(blockAnchor)
    }

    @ViewBuilder
    private func blockView(index: Int, block: ChatMessage.Block, narration: Bool) -> some View {
        switch block {
        case let .text(text):
            let proseColor = narration ? Theme.textSecondary : Theme.chatProse
            let prose = MarkdownBlockView(
                text: text,
                color: message.role == .user ? Theme.text : proseColor,
                accent: message.role == .user,
                cacheable: !(streamingTail && index == message.blocks.count - 1)
            )
            if message.role == .assistant, let onThread {
                Group {
                    if blockThreads.isEmpty {
                        // No threads in this chat: no anchor work per
                        // paragraph per render — the menu computes it on
                        // click.
                        prose
                    } else {
                        // Selection threads split the paragraph around
                        // their quote so the chip sits under the quoted
                        // words; whole-paragraph threads (and quotes that
                        // can't be located) keep the chip under it.
                        let anchor = ChatThread.anchorKey(for: text)
                        let split = ThreadSplit.segments(
                            text: text, blockAnchor: anchor,
                            threads: blockThreads[anchor] ?? []
                        )
                        ThreadableBlock(threads: split.trailing, onOpen: onThread) {
                            if split.segments.isEmpty {
                                prose
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(split.segments) { segment in
                                        switch segment {
                                        case let .prose(_, body):
                                            MarkdownBlockView(text: body, color: proseColor)
                                        case let .quoted(_, body, anchor, count):
                                            QuotedThreadSegment(
                                                text: body, anchor: anchor, count: count,
                                                color: proseColor, onOpen: onThread
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                // Right-click is the route to threads (the per-paragraph
                // hover button is gone): the selection survives into the
                // menu action, where the responder-chain capture reads it.
                // (A custom menu does replace the system text menu, so
                // Copy rides along.)
                .contextMenu {
                    Button("Ask About Selected Text") {
                        askAboutSelection(
                            blockText: text,
                            blockAnchor: ChatThread.anchorKey(for: text),
                            onThread: onThread
                        )
                    }
                    Button("Ask About This Paragraph") {
                        onThread(ChatThread.anchorKey(for: text))
                    }
                    Divider()
                    Button("Copy") {
                        let copied = ChatThread.capturedSelection() ?? text
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copied, forType: .string)
                    }
                }
            } else {
                prose
            }
        case let .code(code, lang):
            CodeCard(code: code, lang: lang)
                .opacity(narration ? 0.7 : 1)
        case .tool:
            // Folded into a run above; never reaches here.
            EmptyView()
        case let .capsule(title, file):
            CapsuleChip(
                title: title, file: file,
                accent: message.role == .user
            )
        case let .fragment(title, _):
            FragmentChip(title: title, accent: message.role == .user)
        case let .image(path):
            ChatImageBlock(source: .file(path))
        case let .imageData(data, _):
            ChatImageBlock(source: .data(data, id: block.id))
        }
    }

}

/// Equal = same rendered output, so `.equatable()` rows skip their body
/// on a parent pass that changed nothing about them (hub / meta publishes,
/// composer growth, scroll-state flips). Closures are left out: they act
/// on `actionsKey` (chat file + project), which IS compared, and read
/// everything else at click time. The blocks themselves are compared, not
/// just the id: a reload extends the last reply in place.
extension MessageView: @MainActor Equatable {
    static func == (a: MessageView, b: MessageView) -> Bool {
        a.harness == b.harness
            && a.showTools == b.showTools
            && a.showsHeader == b.showsHeader
            && a.foldsWork == b.foldsWork
            && a.reservesToolbar == b.reservesToolbar
            && a.streamingTail == b.streamingTail
            && a.actionsKey == b.actionsKey
            && (a.onThread == nil) == (b.onThread == nil)
            && a.actions?.shape == b.actions?.shape
            && ChatRenderEquality.same(a.message, b.message)
            && ChatRenderEquality.same(a.blockThreads, b.blockThreads)
    }
}

/// View-layer equality for the chat model (ChatMessage itself is not
/// Equatable). String compares of unchanged storage are pointer-fast.
enum ChatRenderEquality {
    nonisolated static func same(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        a.id == b.id && a.role == b.role && same(a.blocks, b.blocks)
    }

    nonisolated static func same(_ a: [ChatMessage.Block], _ b: [ChatMessage.Block]) -> Bool {
        guard a.count == b.count else { return false }
        for index in a.indices where !same(a[index], b[index]) { return false }
        return true
    }

    nonisolated static func same(_ a: ChatMessage.Block, _ b: ChatMessage.Block) -> Bool {
        switch (a, b) {
        case let (.text(x), .text(y)): x == y
        case let (.code(x, xl), .code(y, yl)): x == y && xl == yl
        case let (.tool(x), .tool(y)): x == y
        case let (.capsule(xt, xf), .capsule(yt, yf)): xt == yt && xf == yf
        case let (.fragment(xt, xs), .fragment(yt, ys)): xt == yt && xs == ys
        case let (.image(x), .image(y)): x == y
        case let (.imageData(x, xm), .imageData(y, ym)): xm == ym && x == y
        default: false
        }
    }

    nonisolated static func same(
        _ a: [String: [(anchor: String, count: Int)]],
        _ b: [String: [(anchor: String, count: Int)]]
    ) -> Bool {
        guard a.count == b.count else { return false }
        for (key, x) in a {
            guard let y = b[key], x.count == y.count else { return false }
            for index in x.indices
            where x[index].anchor != y[index].anchor || x[index].count != y[index].count {
                return false
            }
        }
        return true
    }
}

/// A paragraph split around its selection-thread quotes (2026-09-25):
/// each located quote becomes its own highlighted block with the reply
/// chip directly under the quoted words, the prose between them stays
/// prose. Whole-paragraph threads and quotes that can't be found in the
/// source stay as chips under the paragraph (`trailing`).
private enum ThreadSplit {
    enum Segment: Identifiable {
        case prose(Int, String)
        case quoted(Int, String, anchor: String, count: Int)

        var id: Int {
            switch self {
            case let .prose(i, _), let .quoted(i, _, _, _): i
            }
        }
    }

    struct Result {
        var segments: [Segment]
        var trailing: [(anchor: String, count: Int)]
    }

    static func segments(
        text: String, blockAnchor: String,
        threads: [(anchor: String, count: Int)]
    ) -> Result {
        var located: [(range: Range<String.Index>, anchor: String, count: Int)] = []
        var trailing: [(anchor: String, count: Int)] = []
        for thread in threads {
            if thread.anchor != blockAnchor,
               let range = ChatThread.rawRange(of: thread.anchor, in: text),
               !located.contains(where: { $0.range.overlaps(range) }) {
                located.append((range, thread.anchor, thread.count))
            } else {
                trailing.append(thread)
            }
        }
        guard !located.isEmpty else { return Result(segments: [], trailing: trailing) }
        located.sort { $0.range.lowerBound < $1.range.lowerBound }
        var out: [Segment] = []
        var cursor = text.startIndex
        for hit in located {
            let before = text[cursor..<hit.range.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !before.isEmpty { out.append(.prose(out.count, before)) }
            out.append(.quoted(
                out.count, String(text[hit.range]),
                anchor: hit.anchor, count: hit.count
            ))
            cursor = hit.range.upperBound
        }
        let after = text[cursor...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !after.isEmpty { out.append(.prose(out.count, after)) }
        return Result(segments: out, trailing: trailing)
    }
}

/// The quoted run a thread hangs off: the words on a faint accent wash
/// with an accent rule at the left, the reply chip right beneath them.
private struct QuotedThreadSegment: View {
    let text: String
    let anchor: String
    let count: Int
    let color: Color
    let onOpen: (String) -> Void

    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            MarkdownBlockView(text: text, color: color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(Theme.link.opacity(hovered ? 0.15 : 0.09))
                )
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.link.opacity(0.7))
                        .frame(width: 2)
                        .padding(.vertical, 5)
                        .padding(.leading, 3)
                }
                // The whole quoted block opens its thread. A clear layer
                // on top takes the click (selectable text underneath
                // would otherwise swallow it for selection) — the quote
                // is a link to the thread, not prose to select; the full
                // paragraph is still selectable around it.
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { onOpen(anchor) }
                        .onHover { inside in
                            hovered = inside
                            if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                        }
                }
                .help("Open this thread")
            ThreadReplyChip(anchor: anchor, count: count, onOpen: onOpen)
                .padding(.leading, 10)
        }
    }
}

/// One thread's reply-count chip (shared by paragraph chips and the
/// quoted segments). `sliver` leads with a bit of the quote, for the
/// case where several threads share one paragraph.
private struct ThreadReplyChip: View {
    let anchor: String
    let count: Int
    var sliver: Bool = false
    let onOpen: (String) -> Void

    var body: some View {
        Button {
            onOpen(anchor)
        } label: {
            HStack(spacing: 4) {
                LucideIcon("message-square-text", size: 11)
                if sliver {
                    Text("\u{201C}\(String(anchor.prefix(22)))…\u{201D}")
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                Text("\(count) \(count == 1 ? "reply" : "replies")")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Theme.link)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open this thread")
    }
}

/// A reply paragraph that has threads: its reply-count chips under it
/// (click opens the panel). Threads are STARTED from the paragraph's
/// right-click menu or Edit ▸ Ask About Selection; the per-paragraph
/// hover button was removed (2026-12-19) as clutter.
private struct ThreadableBlock<Content: View>: View {
    let threads: [(anchor: String, count: Int)]
    let onOpen: (String) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            content()
            if !threads.isEmpty {
                HStack(spacing: 8) {
                    ForEach(threads, id: \.anchor) { thread in
                        chip(thread)
                    }
                }
            }
        }
    }

    /// One thread's chip. A lone thread reads as its reply count; when
    /// several hang off the same paragraph, each leads with a sliver of
    /// its quote so they're tellable apart.
    private func chip(_ thread: (anchor: String, count: Int)) -> some View {
        ThreadReplyChip(
            anchor: thread.anchor, count: thread.count,
            sliver: threads.count > 1, onOpen: onOpen
        )
    }
}

/// An attached image in a transcript bubble: a real thumbnail (the path
/// still travels in the message text for the CLI). Click shows it large
/// (`ImageLightbox`); a deleted temp file degrades to a filename chip.
private struct ChatImageBlock: View {
    /// A file the composer attached (rendered live from disk), or the
    /// bytes a transcript line carries (a paste — Claude stores it
    /// base64 in the message, there is no file).
    enum Source {
        case file(String)
        case data(Data, id: String)
    }
    let source: Source

    /// Small thumbnails (`ChatImageThumbnails`, <=640px), keyed by path
    /// or block id — never the full-size bitmap, which is decoded only
    /// for the lightbox. Bounded.
    @MainActor private static var thumbs: [String: NSImage] = [:]
    /// Display size from the image header (nil = ImageIO can't read it),
    /// so the row is laid out at its final height before the thumbnail
    /// lands and nothing shifts under the scroll anchor.
    @MainActor private static var sizes: [String: CGSize?] = [:]

    @State private var thumb: NSImage?

    private var key: String {
        switch source {
        case let .file(path): path
        case let .data(_, id): id
        }
    }

    private var filePath: String? {
        if case let .file(path) = source { return path }
        return nil
    }

    private var bytes: Data? {
        if case let .data(data, _) = source { return data }
        return nil
    }

    /// Header-only read, once per image.
    private var headerSize: CGSize? {
        if let hit = Self.sizes[key] { return hit }
        let size = ChatImageThumbnails.headerSize(file: filePath, data: bytes)
        if Self.sizes.count > 512 { Self.sizes.removeAll() }
        Self.sizes[key] = size
        return size
    }

    /// The full picture, decoded on demand (the lightbox, and formats
    /// ImageIO can't read, like SVG, which NSImage draws itself).
    private func fullImage() -> NSImage? {
        switch source {
        case let .file(path): NSImage(contentsOfFile: path)
        case let .data(data, _): NSImage(data: data)
        }
    }

    private static func remember(_ image: NSImage, for key: String) {
        if thumbs.count > 96 { thumbs.removeAll() }
        thumbs[key] = image
    }

    private var path: String {
        if case let .file(path) = source { return path }
        return ""
    }

    /// Click opens the picture in Preview: the file itself, or the
    /// pasted bytes written out once under the temp dir.
    private func open() {
        switch source {
        case let .file(path):
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case let .data(data, id):
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("HoustonImages", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true
            )
            let name = id.replacingOccurrences(of: ":", with: "-")
                .replacingOccurrences(of: "-", with: "_")
            let file = dir.appendingPathComponent("\(name).png")
            if !FileManager.default.fileExists(atPath: file.path) {
                let png = NSBitmapImageRep(data: data)?
                    .representation(using: .png, properties: [:]) ?? data
                guard (try? png.write(to: file)) != nil else { return }
            }
            NSWorkspace.shared.open(file)
        }
    }

    /// The picture at its own size, scaled down (never up) to fit
    /// 320 x 240, aspect kept.
    private static func fit(_ size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: 80, height: 80) }
        let scale = min(1, 320 / size.width, 240 / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// The thumbnail made off main; the row already has its final size.
    private func loadThumbnail() async {
        guard thumb == nil else { return }
        if let cached = Self.thumbs[key] {
            thumb = cached
            return
        }
        let path = filePath, data = bytes, key = key
        let made = await Task.detached(priority: .userInitiated) {
            ChatImageThumbnails.thumbnail(file: path, data: data)
        }.value
        guard let made else { return }
        let image = NSImage(cgImage: made, size: .zero)
        Self.remember(image, for: key)
        thumb = image
    }

    private func picture(size: CGSize, image: NSImage?) -> some View {
        // The frame is the picture's own fitted size (never a box the
        // picture sits inside), so the border hugs it.
        let fitted = Self.fit(size)
        return Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Theme.attachedWellFill
            }
        }
        .frame(width: fitted.width, height: fitted.height)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSurface))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                .strokeBorder(Color.black.opacity(0.15), lineWidth: 1)
        )
        .onTapGesture {
            guard let full = fullImage() ?? image else { return }
            ImageLightbox.show(full, openInPreview: { open() })
        }
        .help(path.isEmpty
            ? "Pasted image" : (path as NSString).abbreviatingWithTildeInPath)
    }

    var body: some View {
        if let size = headerSize {
            picture(size: size, image: thumb ?? Self.thumbs[key])
                .task(id: key) { await loadThumbnail() }
        } else if let image = Self.thumbs[key] ?? fullImage() {
            // Not an ImageIO format (SVG): NSImage draws it, as before.
            let _ = Self.remember(image, for: key)
            picture(size: image.size, image: image)
        } else {
            HStack(spacing: 5) {
                LucideIcon("image", size: 12)
                Text((path as NSString).lastPathComponent)
                    .font(Theme.Fonts.bodyMedium)
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .fill(Theme.onUserBubbleFill)
            )
            .help("The image file is no longer on disk")
        }
    }
}

/// A capsule attachment in a chat: icon + short title. Click (or the
/// context menu) opens the capsule view in the right sheet, which shows
/// the sealed chat's full transcript.
struct CapsuleChip: View {
    let title: String
    let file: String
    /// On the user bubble — chip chrome adapts to the bubble color.
    var accent = false
    /// Staged in the composer: shows the remove ✕.
    var onRemove: (() -> Void)? = nil

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 5) {
            LucideIcon("pill", size: 12)
            Text(title)
                .font(Theme.Fonts.bodyMedium)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    LucideIcon("x", size: 10)
                        .opacity(0.7)
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(accent
                    ? (hovered ? Theme.rowHovered : Theme.onUserBubbleFill)
                    : (hovered ? Theme.rowHovered : Theme.panelFill))
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.radiusControl))
        .onHover { hovered = $0 }
        .onTapGesture { openCapsuleView() }
        .contextMenu {
            Button("Open Capsule View") { openCapsuleView() }
        }
        .help("Open the capsule view — the sealed chat's full transcript")
    }

    private func openCapsuleView() {
        NotificationCenter.default.post(name: .houstonOpenCapsule, object: file)
    }
}

/// A quoted fragment in a chat or the composer: quote icon + a short
/// label. Just a marker — the quote itself is for the model, not the
/// reader (rendering 6KB of it froze the transcript).
struct FragmentChip: View {
    let title: String
    /// On the user bubble — chip chrome adapts to the bubble color.
    var accent = false
    /// Staged in the composer: shows the remove ✕.
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 5) {
            LucideIcon("text-quote", size: 12)
            Text(title)
                .font(Theme.Fonts.bodyMedium)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    LucideIcon("x", size: 10)
                        .opacity(0.7)
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(accent ? Theme.onUserBubbleFill : Theme.panelFill)
        )
        .help("A quoted piece of an earlier chat, attached as context")
    }
}

/// The stylized snippet every piece of code rides in: a header strip with
/// the language and a copy button, monospace body scrolling sideways
/// instead of wrapping into soup.
private struct CodeCard: View {
    let code: String
    var lang: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text((lang ?? "code").lowercased())
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(0.6)
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 8)
                CopyIconButton(text: code, help: "Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 5)
            .padding(.vertical, 3)
            Rectangle().fill(Theme.buttonStroke).frame(height: 1)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(Theme.attachedWellFill))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Markdown blocks

/// Block-level markdown for a chat text run: headings, bullet and
/// numbered lists (with nesting), quotes, and standalone links as
/// clickable cards. Inline styling (bold, code, links) rides
/// AttributedString on each piece.
struct MarkdownBlockView: View {
    let text: String
    let color: Color
    /// On the user bubble — links and inline code adapt to the custom
    /// bubble color instead of assuming the page background.
    var accent: Bool = false
    /// False for the live reply's streaming tail: its text changes every
    /// flush, so its parse and its LAST part's styling are computed but
    /// not stored (the finished parts before it are stable and cache).
    var cacheable: Bool = true

    enum Part: Identifiable, Equatable {
        case paragraph(String)
        case heading(Int, String)
        case bullet(indent: Int, text: String)
        case numbered(indent: Int, marker: String, text: String)
        case quote(String)
        /// A run of `$ command` lines — a shell snippet, not prose.
        case shell(String)
        /// A pipe table: header cells (empty when the table had no
        /// delimiter row), per-column alignment, body rows.
        case table(header: [String], aligns: [TextAlignment], rows: [[String]])
        /// A thematic break (`---`).
        case rule

        var id: String {
            switch self {
            case let .paragraph(t): "p:\(t.hashValue)"
            case let .heading(l, t): "h\(l):\(t.hashValue)"
            case let .bullet(i, t): "b\(i):\(t.hashValue)"
            case let .numbered(i, m, t): "n\(i)\(m):\(t.hashValue)"
            case let .quote(t): "q:\(t.hashValue)"
            case let .shell(t): "s:\(t.hashValue)"
            case let .table(h, _, r): "t:\(h.hashValue):\(r.count)"
            case .rule: "hr"
            }
        }
    }

    var body: some View {
        let parts = ChatRenderCache.parts(text, store: cacheable)
        VStack(alignment: .leading, spacing: 4) {
            // Keyed by POSITION, same as the message's block pieces: a
            // content id rebuilt the streaming tail paragraph on every
            // flush, and two identical parts (repeated lines) collided.
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                partView(part, store: cacheable || index < parts.count - 1)
                    // The paragraph gap is BETWEEN parts — a trailing one
                    // padded every one-line user bubble to two lines tall.
                    .padding(.bottom, index == parts.count - 1 ? 0 : gap(after: part))
            }
        }
        // User bubbles hug their text (the 500 cap still applies from the
        // bubble); assistant prose fills the column.
        .frame(maxWidth: accent ? nil : .infinity, alignment: .leading)
    }

    /// The blank-line feel after each paragraph-grade part; list items
    /// get their own smaller air so a list breathes without falling apart.
    /// The user bubble skips it entirely — a return in the input reads as
    /// a line break, not a paragraph; only agent prose gets paragraph air.
    private func gap(after part: Part) -> CGFloat {
        if accent { return 2 }
        switch part {
        case .bullet, .numbered: return 8
        case .heading: return 6
        case .rule: return 4
        default: return 16
        }
    }

    /// Extra points between lines. The user bubble (`accent`) sits at a
    /// tight ~1.2 line height — 16pt SF's natural leading is already
    /// ~1.2×, so barely any extra; assistant prose keeps its airier 1.4×.
    private var proseGap: CGFloat { accent ? 1 : 8 }

    @ViewBuilder
    private func partView(_ part: Part, store: Bool) -> some View {
        switch part {
        case let .paragraph(body):
            styled(body, size: 16, spacing: proseGap, store: store)
        case let .heading(level, body):
            styled(body, size: level <= 1 ? 20 : (level == 2 ? 18 : 16), weight: .semibold, store: store)
                .padding(.top, 4)
        case let .bullet(indent, body):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("•")
                    .font(.system(size: 16))
                    .foregroundStyle(color.opacity(0.65))
                styled(body, size: 16, spacing: proseGap, store: store)
            }
            .padding(.leading, 12 + CGFloat(indent) * 18)
        case let .numbered(indent, marker, body):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(marker)
                    .font(.system(size: 15))
                    .monospacedDigit()
                    .foregroundStyle(color.opacity(0.65))
                styled(body, size: 16, spacing: proseGap, store: store)
            }
            .padding(.leading, 12 + CGFloat(indent) * 18)
        case let .quote(body):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color.opacity(0.3))
                    .frame(width: 3)
                styled(body, size: 15, spacing: accent ? 1 : 6, store: store)
                    .opacity(0.85)
            }
        case let .shell(commands):
            CodeCard(code: commands, lang: "shell")
        case let .table(header, aligns, rows):
            tableView(header: header, aligns: aligns, rows: rows, store: store)
        case .rule:
            Rectangle()
                .fill(color.opacity(0.18))
                .frame(height: 1)
                .padding(.vertical, 6)
        }
    }

    /// A pipe table as a grid: header strip, hairline between rows,
    /// cells wrapping within the column (no sideways scroll — a wide
    /// table gets narrow columns, like the desktop apps). Rendered
    /// plain-text with its pipes before 2026-10-20.
    private func tableView(
        header: [String], aligns: [TextAlignment], rows: [[String]], store: Bool
    ) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        func cell(_ text: String, _ column: Int, header: Bool) -> some View {
            let align = column < aligns.count ? aligns[column] : .leading
            // Memoized like paragraphs; spacing -1 is a sentinel no prose
            // key uses (cells are plain inline, no selection paragraph style).
            let attr = ChatRenderCache.styled(
                text, size: 14, weight: header ? .semibold : .regular,
                spacing: -1, accent: accent, store: store
            ) { Self.inline(text, onAccent: accent) }
            return Text(attr)
                .font(.system(size: 14, weight: header ? .semibold : .regular))
                .foregroundStyle(color)
                .tint(accent ? color : Theme.link)
                .textSelection(.enabled)
                .multilineTextAlignment(align)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(
                    maxWidth: .infinity,
                    alignment: align == .center ? .center
                        : (align == .trailing ? .trailing : .leading)
                )
        }
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            if !header.isEmpty {
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < header.count ? header[column] : "", column, header: true)
                            .background(color.opacity(accent ? 0.1 : 0.05))
                    }
                }
                Rectangle().fill(color.opacity(0.18)).frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)
            }
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < rows[row].count ? rows[row][column] : "", column, header: false)
                    }
                }
                if row < rows.count - 1 {
                    Rectangle().fill(color.opacity(0.1)).frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSurface))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                .strokeBorder(color.opacity(0.18), lineWidth: 1)
        )
        .frame(maxWidth: accent ? nil : .infinity, alignment: .leading)
    }

    /// One run of prose. `spacing` is the extra leading between lines,
    /// set TWICE on purpose: `.lineSpacing` for SwiftUI's render, and an
    /// AppKit paragraph style for the selection layer. Clicking selectable
    /// text swaps in an AppKit text view that ignores `.lineSpacing` and
    /// lays lines at its own tighter default (18pt vs SwiftUI's ~18.8 at
    /// 16pt, measured) — the paragraph visibly collapsed on click. SwiftUI
    /// ignores the paragraph style (also measured), so neither doubles.
    private func styled(
        _ body: String, size: CGFloat, weight: Font.Weight = .regular, spacing: CGFloat = 0,
        store: Bool = true
    ) -> some View {
        let attr = ChatRenderCache.styled(
            body, size: size, weight: weight, spacing: spacing, accent: accent, store: store
        ) {
            Self.selectionStable(
                Self.inline(body, onAccent: accent), size: size, weight: weight, spacing: spacing
            )
        }
        return Text(attr)
            .font(.system(size: size, weight: weight))
            .lineSpacing(spacing)
            .foregroundStyle(color)
            .tint(accent ? color : Theme.link)
            .textSelection(.enabled)
            // Chat prose NEVER truncates: nil overrides any lineLimit
            // inherited through the environment, and the vertical
            // fixedSize claims full height even under a tight proposal.
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            // User bubbles (accent) hug their text; assistant prose fills
            // the column.
            .frame(maxWidth: accent ? nil : .infinity, alignment: .leading)
            .modifier(LinkInteraction(text: attr, size: size, weight: weight, spacing: spacing))
    }

    /// Pins the AppKit line height to SwiftUI's own line metrics (ascender
    /// − descender + leading) plus the same extra spacing, so the click-
    /// to-select layer lays the paragraph out exactly as it was drawn.
    private static func selectionStable(
        _ text: AttributedString, size: CGFloat, weight: Font.Weight, spacing: CGFloat
    ) -> AttributedString {
        let font = NSFont.systemFont(ofSize: size, weight: weight == .semibold ? .semibold : .regular)
        let lineHeight = font.ascender - font.descender + font.leading
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineSpacing = spacing
        var out = text
        out.appKit.paragraphStyle = style
        return out
    }

    /// Inline markdown, with bare URLs promoted to tappable links and
    /// `code` spans tinted monospace so they read as code inline.
    private static func inline(_ text: String, onAccent: Bool) -> AttributedString {
        let linked = promotingURLs(text)
        guard var attr = try? AttributedString(
            markdown: linked,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return AttributedString(text) }
        for run in attr.runs
        where run.inlinePresentationIntent?.contains(.code) == true {
            attr[run.range].font = .system(size: 13.5, design: .monospaced)
            attr[run.range].backgroundColor = onAccent
                ? Theme.onUserBubbleFill
                : Theme.attachedWellFill
        }
        return attr
    }

    /// Bare URLs become links — outside inline code spans only (a URL
    /// in backticks used to render as literal `[url](url)`), and
    /// without the sentence's trailing punctuation.
    static func promotingURLs(_ text: String) -> String {
        func promote(_ prose: Substring) -> String {
            String(prose).replacingOccurrences(
                of: #"(?<![("\[<])(https?://[^\s)\]>"']*[^\s)\]>"'.,;:!?])"#,
                with: "[$1]($1)",
                options: .regularExpression
            )
        }
        guard text.contains("http") else { return text }
        var out = ""
        var rest = Substring(text)
        while let tick = rest.firstIndex(of: "`") {
            out += promote(rest[..<tick])
            let afterTick = rest.index(after: tick)
            guard let close = rest[afterTick...].firstIndex(of: "`") else {
                return out + rest[tick...]
            }
            out += rest[tick...close]
            rest = rest[rest.index(after: close)...]
        }
        return out + promote(rest)
    }

    /// One pipe-table row's cells: the outer pipes dropped, `\|` kept
    /// as a literal pipe.
    private static func tableCells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for char in line {
            if escaped {
                current.append(char == "|" ? "|" : "\\\(char)")
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        cells.append(current)
        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// A delimiter row (`|---|:--:|`) → per-column alignment; nil when
    /// the row isn't one.
    private static func tableAlignments(_ cells: [String]) -> [TextAlignment]? {
        guard !cells.isEmpty else { return nil }
        var out: [TextAlignment] = []
        for cell in cells {
            guard cell.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil
            else { return nil }
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            out.append(left && right ? .center : (right ? .trailing : .leading))
        }
        return out
    }

    private static func tablePart(_ lines: [String]) -> Part {
        let rows = lines.map(tableCells)
        if rows.count >= 2, let aligns = tableAlignments(rows[1]) {
            return .table(header: rows[0], aligns: aligns, rows: Array(rows.dropFirst(2)))
        }
        return .table(header: [], aligns: [], rows: rows)
    }

    static func parse(_ raw: String) -> [Part] {
        // The answer-buttons comment (`ChatChoices`) is for Houston, not
        // the page.
        let text = ChatChoices.stripping(raw)
        var parts: [Part] = []
        var paragraph: [String] = []
        var shell: [String] = []
        var table: [String] = []
        /// The part index of the list item an indented line continues.
        var openItem: Int?
        func flush() {
            let joined = paragraph.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { parts.append(.paragraph(joined)) }
            paragraph = []
        }
        func flushShell() {
            if !shell.isEmpty { parts.append(.shell(shell.joined(separator: "\n"))) }
            shell = []
        }
        func flushTable() {
            if !table.isEmpty { parts.append(tablePart(table)) }
            table = []
        }
        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            // Consecutive "$ command" lines gather into one shell snippet.
            if trimmed.hasPrefix("$ ") {
                flush(); flushTable()
                openItem = nil
                shell.append(String(trimmed.dropFirst(2)))
                continue
            }
            flushShell()
            // Consecutive pipe rows gather into one table.
            if trimmed.hasPrefix("|"), trimmed.dropFirst().contains("|") {
                flush()
                openItem = nil
                table.append(trimmed)
                continue
            }
            flushTable()
            if trimmed.isEmpty { flush(); continue }
            let leading = rawLine.prefix { $0 == " " }.count
            let indent = min(leading / 2, 4)
            // A bare-URL line stays prose: URL promotion makes it an
            // inline link (a 44pt preview card per link was clutter).
            if trimmed.range(
                of: #"^([-*_])( ?\1){2,}$"#, options: .regularExpression
            ) != nil {
                // `---` is a rule, not a paragraph of dashes.
                flush()
                openItem = nil
                parts.append(.rule)
            } else if let match = trimmed.range(
                of: #"^#{1,6} "#, options: .regularExpression
            ) {
                flush()
                openItem = nil
                let level = trimmed.distance(from: trimmed.startIndex, to: match.upperBound) - 1
                parts.append(.heading(level, String(trimmed[match.upperBound...])))
            } else if let match = trimmed.range(
                of: #"^[-*•] "#, options: .regularExpression
            ) {
                flush()
                parts.append(.bullet(
                    indent: indent, text: String(trimmed[match.upperBound...])
                ))
                openItem = parts.count - 1
            } else if let match = trimmed.range(
                of: #"^\d{1,3}[.)] "#, options: .regularExpression
            ) {
                flush()
                parts.append(.numbered(
                    indent: indent,
                    marker: String(trimmed[match.lowerBound..<match.upperBound])
                        .trimmingCharacters(in: .whitespaces),
                    text: String(trimmed[match.upperBound...])
                ))
                openItem = parts.count - 1
            } else if trimmed.hasPrefix("> ") {
                flush()
                openItem = nil
                parts.append(.quote(String(trimmed.dropFirst(2))))
            } else if leading >= 2, let item = openItem, paragraph.isEmpty {
                // An indented line under a list item continues the item
                // (the explanation under "1. **Step**"); it used to fall
                // out as its own flush-left paragraph.
                switch parts[item] {
                case let .bullet(indent, body):
                    parts[item] = .bullet(indent: indent, text: body + "\n" + trimmed)
                case let .numbered(indent, marker, body):
                    parts[item] = .numbered(indent: indent, marker: marker, text: body + "\n" + trimmed)
                default:
                    paragraph.append(rawLine)
                }
            } else {
                openItem = nil
                paragraph.append(rawLine)
            }
        }
        flush()
        flushShell()
        flushTable()
        return parts
    }
}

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

/// A row riding above the composer. Docked, the composer card is the
/// transcript's 800 column centered in the pane, so these rows take the
/// same column and 14pt gutter instead of the pane's left edge.
struct AboveInputRow: ViewModifier {
    let attached: Bool

    func body(content: Content) -> some View {
        if attached {
            content
                .padding(.horizontal, 14)
                .frame(maxWidth: 800, alignment: .leading)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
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

/// Memoized chat rendering: markdown parts and finished attributed text
/// by content. A message's markdown used to be re-parsed (regex URL
/// promotion + AttributedString markdown) on every body pass and on
/// every reopen; now a reopened chat reuses what it built last time.
/// Bounded by two generations: past the cap the current one becomes the
/// previous and a hit there is promoted back, so an overflow evicts only
/// what went unused for a whole generation (the old wholesale clear
/// dropped the finished transcript's parse along with the junk).
/// Streaming text that is still growing is never stored (`store: false`):
/// it differs every flush, so storing it only polluted the cache.
@MainActor
enum ChatRenderCache {
    private struct StyleKey: Hashable {
        let text: String
        let size: CGFloat
        let semibold: Bool
        let spacing: CGFloat
        let accent: Bool
    }

    private struct Generations<Key: Hashable, Value> {
        var current: [Key: Value] = [:]
        var previous: [Key: Value] = [:]
        let cap: Int

        mutating func get(_ key: Key) -> Value? {
            if let hit = current[key] { return hit }
            guard let hit = previous[key] else { return nil }
            set(key, hit)
            return hit
        }

        mutating func set(_ key: Key, _ value: Value) {
            if current.count >= cap {
                previous = current
                current = [:]
            }
            current[key] = value
        }
    }

    private static var partsByText = Generations<String, [MarkdownBlockView.Part]>(cap: 2000)
    private static var styledByKey = Generations<StyleKey, AttributedString>(cap: 2000)

    static func parts(_ text: String, store: Bool = true) -> [MarkdownBlockView.Part] {
        if let hit = partsByText.get(text) { return hit }
        let parsed = MarkdownBlockView.parse(text)
        if store { partsByText.set(text, parsed) }
        return parsed
    }

    static func styled(
        _ text: String, size: CGFloat, weight: Font.Weight, spacing: CGFloat, accent: Bool,
        store: Bool = true, make: () -> AttributedString
    ) -> AttributedString {
        let key = StyleKey(
            text: text, size: size, semibold: weight == .semibold,
            spacing: spacing, accent: accent
        )
        if let hit = styledByKey.get(key) { return hit }
        let made = make()
        if store { styledByKey.set(key, made) }
        return made
    }
}


/// A hover bit held by reference: the view that owns it doesn't observe
/// it, only the small `HoverGate` / `HoverToolbar` children do.
final class HoverFlag: ObservableObject {
    @Published private(set) var on = false
    func set(_ value: Bool) { if on != value { on = value } }
}

/// Shows its content only while the flag is on.
struct HoverGate<Content: View>: View {
    @ObservedObject var hover: HoverFlag
    @ViewBuilder let content: () -> Content

    var body: some View {
        if hover.on { content() }
    }
}

/// The message toolbar, revealed by the message's hover flag.
struct HoverToolbar: View {
    @ObservedObject var hover: HoverFlag
    let message: ChatMessage
    let actions: MessageActions

    var body: some View {
        MessageToolbar(message: message, actions: actions, visible: hover.on)
    }
}

/// The pinned task list above the composer (2026-12-20). Shown while the
/// turn runs or anything is left to do; a finished list goes away with
/// its turn. Collapses to its header line.
struct PinnedTaskRow: View {
    @ObservedObject var session: ChatAgentSession
    let attached: Bool
    @State private var expanded = true

    var body: some View {
        let items = session.pinnedTasks
        if !items.isEmpty,
           session.running || items.contains(where: { $0.state != .completed }) {
            let done = items.filter { $0.state == .completed }.count
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        LucideIcon("list-checks", size: 13)
                        Text("Tasks · \(done) of \(items.count) done")
                            .font(Theme.Fonts.secondaryMedium)
                        if !expanded, let current = items.first(where: { $0.state == .inProgress }) {
                            Text(current.content)
                                .font(Theme.Fonts.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                        LucideIcon(expanded ? "chevron-down" : "chevron-up", size: 12)
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    TodoListView(items: items)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSurface)
                    .fill(Theme.sidebarFill.opacity(0.6))
            )
            .modifier(AboveInputRow(attached: attached))
        }
    }
}
