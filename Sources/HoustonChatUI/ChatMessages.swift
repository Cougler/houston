import HoustonChatEngine
import AppKit
import SwiftUI

/// The floating "Scroll to bottom" button, shown over a transcript (or a
/// thread) once the user has scrolled away from a followed stream.
/// Clicking it is the one way back into following. A round 32pt outline
/// icon button on the floating layer: opaque (`popover`, the transcript
/// scrolls under it), 1pt edge, `md` shadow.
public struct ScrollToBottomButton: View {
    public let action: () -> Void
    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            LucideIcon("chevron-down", size: 16)
                .foregroundStyle(Theme.foreground)
                .frame(width: Theme.Control.sm, height: Theme.Control.sm)
                .background(
                    Circle()
                        .fill(Theme.popover)
                        .elevation(.md)
                        .overlay(Circle().fill(hovered ? Theme.hoverBg : .clear))
                )
                .overlay(Circle().strokeBorder(Theme.raisedBorder, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Scroll to bottom")
        .accessibilityLabel("Scroll to bottom")
        .transition(.opacity.combined(with: .offset(y: 6)))
    }

    public init(action: @escaping () -> Void) {
        self.action = action
    }
}

/// The bottom sentinel's offset within the transcript's viewport — how
/// far down the user is scrolled, measured against the viewport height.
public struct ChatBottomYKey: PreferenceKey {
    public static let defaultValue: CGFloat = 0
    public static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }

    public init() {
    }
}
/// The streaming tail of a conversation: the just-sent user message, the
/// turn's finished blocks, the text still streaming in, an approval
/// prompt when the agent asks, and the working/stop row. Renders nothing
/// when the session is idle and empty.
public struct LiveTurnView: View {
    @ObservedObject public var session: ChatAgentSession
    public let harness: ChatHarness
    /// The transcript above ends on an assistant reply.
    public var continuesReply = false
    /// Fired as the live turn grows — the transcript follows the stream.
    public var onGrow: () -> Void = {}
    /// Fired when a turn completes — the owner re-reads the transcript.
    public let onTurnEnd: () -> Void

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

    public var body: some View {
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
                    // The alert shape (the same surface as `InlineNotice`),
                    // hand-laid so the error keeps its three-line clamp
                    // and Dismiss sits on the row.
                    HStack(alignment: .top, spacing: 12) {
                        LucideIcon("triangle-alert", size: 16)
                            .foregroundStyle(Theme.destructive)
                            .padding(.top, 4)
                        Text(error)
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(3)
                            .padding(.top, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HoustonButton(title: "Dismiss", variant: .ghost, size: .xs) {
                            session.dismissError()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .cardSurface(radius: Theme.Radius.lg, flat: true)
                    .accentBar(Theme.destructive, radius: Theme.Radius.lg)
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
        .animation(activityShowing ? nil : Theme.slow, value: activityShowing)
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

    public init(session: ChatAgentSession, harness: ChatHarness, continuesReply: Bool = false, onGrow: @escaping () -> Void = {}, onTurnEnd: @escaping () -> Void) {
        self._session = ObservedObject(wrappedValue: session)
        self.harness = harness
        self.continuesReply = continuesReply
        self.onGrow = onGrow
        self.onTurnEnd = onTurnEnd
    }
}

/// Memo for `LiveTurnView`'s parser-shape work. `parsedShape` maps each
/// text block through `splitMarkdown` independently, so a finished
/// block's split is reused while its text is unchanged (same storage, a
/// pointer-fast compare); only the streaming tail is split per flush.
@MainActor
public final class LiveShapeCache {
    private var live: [Int: (text: String, blocks: [ChatMessage.Block])] = [:]
    private var carried: [String: [ChatMessage.Block]] = [:]
    private var user: (text: String, blocks: [ChatMessage.Block])?

    public func shape(_ blocks: [ChatMessage.Block]) -> [ChatMessage.Block] {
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

    public func carriedShape(_ blocks: [ChatMessage.Block]) -> [ChatMessage.Block] {
        if carried.count > 64 { carried.removeAll() }
        return blocks.flatMap { block -> [ChatMessage.Block] in
            guard case let .text(text) = block else { return [block] }
            if let hit = carried[text] { return hit }
            let split = ChatArchive.splitMarkdown(text)
            carried[text] = split
            return split
        }
    }

    public func userBlocks(_ text: String) -> [ChatMessage.Block] {
        if let user, user.text == text { return user.blocks }
        let blocks = ChatArchive.userBlocks(text)
        user = (text, blocks)
        return blocks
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
public struct TurnActivityRow: View {
    @ObservedObject public var session: ChatAgentSession
    /// Sized to the line it labels (30 was twice the text's height and
    /// the heaviest moving thing on screen mid-reply).
    public var indicatorSize: CGFloat = 18
    /// The reply's trailing tool calls: an "N steps" dropdown at the end
    /// of the line, opening the steps below it.
    public var steps: [ToolCall] = []
    @State private var stepsOpen = false
    @State private var stepsHovered = false

    /// The step's name without its sentence-ending mark, so the ellipsis
    /// the row adds doesn't follow a period.
    private var thinkingName: String {
        let label = session.thinkingLabel ?? "Thinking"
        return label.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                OrbitIndicator(size: indicatorSize)
                activityText
                    .font(Theme.Fonts.ai)
                    .foregroundStyle(Theme.mutedForeground)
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
            // The steps toggle is a 24pt control: hold its height so the
            // row doesn't step when the first trailing step arrives.
            .frame(minHeight: Theme.Control.xs)
            if stepsOpen, !steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(steps) { call in
                        ToolCallView(call: call)
                    }
                }
                // Under the words, not the indicator: the disclosure's
                // 2pt rule (brand, the turn is still running) sits in the
                // 12pt indent, the steps where they always were.
                .disclosureContent(rule: Theme.brand)
                .padding(.leading, max(0, indicatorSize + 10 - 12))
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
                    .foregroundColor(Theme.mutedForeground.opacity(0.7))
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
            withAnimation(Theme.slow) { stepsOpen.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                if failed > 0 {
                    Text("· \(failed) failed").foregroundStyle(Theme.textDanger)
                }
                LucideIcon("chevron-down", size: 12)
                    .rotationEffect(.degrees(stepsOpen ? 180 : 0))
            }
            .font(Theme.Fonts.ai)
            .foregroundStyle(stepsHovered || stepsOpen ? Theme.foreground : Theme.mutedForeground)
        }
        .buttonStyle(DisclosureButtonStyle(hovered: stepsHovered, open: stepsOpen))
        .onHover { stepsHovered = $0 }
        .help(stepsOpen ? "Hide the steps" : "Show the steps")
    }

    public init(session: ChatAgentSession, indicatorSize: CGFloat = 18, steps: [ToolCall] = []) {
        self._session = ObservedObject(wrappedValue: session)
        self.indicatorSize = indicatorSize
        self.steps = steps
    }
}
/// The agent asked for something — the same decision the terminal would
/// prompt for, rendered in the chat. A tool call that needs approval: the
/// tool-call surface (`card`, 1pt border, radius lg) with the brand accent
/// bar on its leading edge; a plan draws its own card. Three shapes
/// (2026-10-21): a permission (the typed call — diff, command — with
/// Allow / Auto / Deny; "Auto" allows this one and moves the chat to
/// Full access), a question (options as buttons, multi-select, an Other
/// field; the picks go back as the tool's answer), and a plan (the
/// markdown with Approve / Reject + feedback).
public struct ApprovalCard: View {
    public let request: ChatAgentSession.ApprovalRequest
    public let onAllow: () -> Void
    /// nil when the harness's permission mode isn't Houston's to set.
    public let onAuto: (() -> Void)?
    public let onDeny: () -> Void
    /// Question answers (nil = the harness can't take them; the card
    /// falls back to Allow/Deny).
    public var onAnswer: (([String: String]) -> Void)? = nil
    /// Plan rejection with feedback.
    public var onReject: ((String) -> Void)? = nil

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch request.kind {
            case .question where onAnswer != nil && !(request.call?.questions.isEmpty ?? true):
                QuestionCard(
                    questions: request.call?.questions ?? [],
                    onAnswer: onAnswer ?? { _ in },
                    onDismiss: onDeny
                )
                .modifier(ApprovalSurface())
            case .plan where onReject != nil:
                // The plan is a full card of its own (radius xl, 24pt).
                PlanCard(
                    plan: request.call?.content ?? "",
                    onApprove: onAllow,
                    onReject: onReject ?? { _ in }
                )
            default:
                permissionBody
                    .modifier(ApprovalSurface())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var permissionBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title)
                .font(Theme.Fonts.bodyMedium)
                .foregroundStyle(Theme.foreground)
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
                            .font(Theme.Fonts.mono)
                            .foregroundStyle(Theme.mutedForeground)
                            .lineSpacing(4)
                            .lineLimit(6)
                            .textSelection(.enabled)
                    } else if let path = call.filePath {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(Theme.Fonts.mono)
                            .foregroundStyle(Theme.mutedForeground)
                            .lineSpacing(4)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            } else if !request.detail.isEmpty {
                Text(request.detail)
                    .font(Theme.Fonts.mono)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineSpacing(4)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                HoustonButton(title: "Allow", variant: .primary, size: .sm, action: onAllow)
                if let onAuto {
                    HoustonButton(
                        title: "Allow all", variant: .outline, size: .sm,
                        icon: "zap", action: onAuto
                    )
                    .help("Allow, and switch this chat to \(ChatPermissionMode.full.label): "
                        + "nothing asks again")
                }
                HoustonButton(title: "Deny", variant: .ghost, size: .sm, action: onDeny)
            }
            .padding(.top, 4)
        }
    }

    public init(request: ChatAgentSession.ApprovalRequest, onAllow: @escaping () -> Void, onAuto: (() -> Void)?, onDeny: @escaping () -> Void, onAnswer: (([String: String]) -> Void)? = nil, onReject: ((String) -> Void)? = nil) {
        self.request = request
        self.onAllow = onAllow
        self.onAuto = onAuto
        self.onDeny = onDeny
        self.onAnswer = onAnswer
        self.onReject = onReject
    }
}

/// The surface under a permission prompt or a question: a tool call that
/// needs the user (paradigm §4.3): `card` fill, 1pt border, radius lg,
/// no shadow, and the 3pt brand bar on the leading edge.
struct ApprovalSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(radius: Theme.Radius.lg, flat: true)
            .accentBar(Theme.brand, radius: Theme.Radius.lg)
    }
}

/// A filled or quiet action button for the approval cards: `HoustonButton`
/// at the small size, primary or secondary.
public struct ApprovalButton: View {
    public let label: String
    public var primary = false
    public var enabled = true
    /// Stretch across the container (a row's CTA under its text).
    public var fullWidth = false
    public let action: () -> Void

    public var body: some View {
        HoustonButton(
            title: label, variant: primary ? .primary : .secondary, size: .sm,
            enabled: enabled, fullWidth: fullWidth, action: action
        )
    }

    public init(label: String, primary: Bool = false, enabled: Bool = true, fullWidth: Bool = false, action: @escaping () -> Void) {
        self.label = label
        self.primary = primary
        self.enabled = enabled
        self.fullWidth = fullWidth
        self.action = action
    }
}

/// AskUserQuestion, answered in the chat: each question's options as
/// pick buttons (several for a multi-select), an "Other" field, Submit
/// once every question has an answer.
public struct QuestionCard: View {
    public let questions: [ToolCall.Question]
    public let onAnswer: ([String: String]) -> Void
    public let onDismiss: () -> Void

    /// question text → picked labels.
    @State private var picks: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]
    /// The question whose "Other" field has the keyboard (the field box's
    /// focus ring).
    @FocusState private var otherFocus: String?

    private func answer(for question: ToolCall.Question) -> String? {
        let typed = (other[question.text] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = question.options.map(\.label).filter { picks[question.text]?.contains($0) == true }
        let parts = chosen + (typed.isEmpty ? [] : [typed])
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var complete: Bool {
        questions.allSatisfy { answer(for: $0) != nil }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: 8) {
                    if !question.header.isEmpty {
                        Text(question.header.uppercased())
                            .sectionLabelStyle()
                    }
                    Text(question.text)
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.foreground)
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
                            // A choice card: padding 12, radius lg, 1pt
                            // border; picked = `primary` border + a 5%
                            // primary wash. A multi-select wears the 16pt
                            // checkbox; a single pick is the card itself.
                            HStack(alignment: .top, spacing: 8) {
                                if question.multiSelect {
                                    Checkbox(checked: on)
                                        .padding(.top, 1)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label)
                                        .font(Theme.Fonts.bodyMedium)
                                        .foregroundStyle(Theme.foreground)
                                    if !option.description.isEmpty {
                                        Text(option.description)
                                            .font(Theme.Fonts.body)
                                            .foregroundStyle(Theme.mutedForeground)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                                    .fill(on ? Theme.primary.opacity(0.05) : .clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                                    .strokeBorder(on ? Theme.primary : Theme.border, lineWidth: 1)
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
                    .focused($otherFocus, equals: question.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: Theme.Control.md)
                    .fieldSurface(focused: otherFocus == question.text)
                }
            }
            HStack(spacing: 8) {
                HoustonButton(
                    title: "Submit", variant: .primary, size: .sm, enabled: complete
                ) {
                    var answers: [String: String] = [:]
                    for question in questions {
                        answers[question.text] = answer(for: question) ?? ""
                    }
                    onAnswer(answers)
                }
                HoustonButton(title: "Skip", variant: .ghost, size: .sm, action: onDismiss)
                    .help("Decline to answer; the agent continues without it")
            }
        }
    }

    public init(questions: [ToolCall.Question], onAnswer: @escaping ([String: String]) -> Void, onDismiss: @escaping () -> Void) {
        self.questions = questions
        self.onAnswer = onAnswer
        self.onDismiss = onDismiss
    }
}

/// ExitPlanMode: the plan as markdown, Approve to let the agent start,
/// Reject with a note on what to change. A full card: radius xl, 24pt
/// padding, the card surface.
public struct PlanCard: View {
    public let plan: String
    public let onApprove: () -> Void
    public let onReject: (String) -> Void

    @State private var feedback = ""
    @State private var rejecting = false
    @FocusState private var feedbackFocused: Bool

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                LucideIcon("list-ordered", size: 16)
                    .foregroundStyle(Theme.mutedForeground)
                Text("Plan")
                    .font(Theme.Fonts.title)
                    .foregroundStyle(Theme.foreground)
            }
            if plan.isEmpty {
                Text("The agent is ready to start work.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
            } else {
                // Straight on the card: a muted well here would swallow
                // the plan's own code blocks and inline code.
                MarkdownBlockView(text: plan, color: Theme.chatProse)
            }
            if rejecting {
                TextField("What should change?", text: $feedback, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .lineLimit(1...5)
                    .focused($feedbackFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: Theme.Control.md)
                    .fieldSurface(focused: feedbackFocused)
            }
            HStack(spacing: 8) {
                if rejecting {
                    HoustonButton(title: "Send feedback", variant: .primary, size: .sm) {
                        onReject(feedback)
                    }
                    HoustonButton(title: "Back", variant: .ghost, size: .sm) { rejecting = false }
                } else {
                    HoustonButton(title: "Approve", variant: .primary, size: .sm, action: onApprove)
                    HoustonButton(title: "Reject…", variant: .outline, size: .sm) {
                        withAnimation(Theme.slow) { rejecting = true }
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(radius: Theme.Radius.xl)
    }

    public init(plan: String, onApprove: @escaping () -> Void, onReject: @escaping (String) -> Void) {
        self.plan = plan
        self.onApprove = onApprove
        self.onReject = onReject
    }
}
/// The app's accent: the user's chat bubble and every primary button
/// (mirrored into `AccentBox` for the Theme tokens), persisted in
/// settings.json. Empty hex = the defaults.
@MainActor
public final class ChatStyleStore: ObservableObject {
    public static let shared = ChatStyleStore()

    @Published public private(set) var bubbleHex: String
    @Published public private(set) var textHex: String

    private init() {
        let stored = ChatUI.loadStyle()
        bubbleHex = stored.bubble
        textHex = stored.text
        AccentBox.shared.set(fillHex: stored.bubble, textHex: stored.text)
    }

    public var bubble: Color { Self.color(bubbleHex) ?? Theme.chatUserFill }
    /// On a picked bubble with no picked text, white (as before); with
    /// nothing picked, the neutral primary's own text color.
    public var text: Color {
        Self.color(textHex) ?? (bubbleHex.isEmpty ? Theme.primaryForeground : .white)
    }
    public var isDefault: Bool { bubbleHex.isEmpty && textHex.isEmpty }

    public func setBubble(_ color: Color) {
        bubbleHex = Self.hex(color)
        persist()
    }

    public func setText(_ color: Color) {
        textHex = Self.hex(color)
        persist()
    }

    public func reset() {
        bubbleHex = ""
        textHex = ""
        persist()
    }

    private func persist() {
        ChatUI.saveStyle((bubbleHex, textHex))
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
public struct MessageView: View {
    public let message: ChatMessage
    public let harness: ChatHarness
    /// Tool chips show during a live turn (the "it's working" feedback)
    /// and drop out of finished transcripts — prose only, like the
    /// desktop apps.
    public var showTools = true
    /// Off when this message visually extends the one above it (a live
    /// autonomous turn under the reply it will merge into on disk).
    public var showsHeader = true
    /// Threads per paragraph, keyed by the paragraph's block key — each
    /// entry is one anchor (whole paragraph or a selected run inside it)
    /// with its reply count.
    public var blockThreads: [String: [(anchor: String, count: Int)]] = [:]
    /// Present = reply paragraphs are threadable: hover shows "ask about
    /// this", and existing threads wear their reply-count chips.
    public var onThread: ((String) -> Void)? = nil
    /// Present = a finished message with the toolbar (copy / retry / edit
    /// / branch) under it on hover. nil for live and carried turns.
    public var actions: MessageActions? = nil
    /// Hold the toolbar's room without the toolbar: the live turn has no
    /// actions yet, but its committed copy will — and an invisible
    /// toolbar still takes space, so without this every turn grew ~50pt
    /// at the swap (2026-12-20).
    public var reservesToolbar = false
    /// A FINISHED reply: everything up to its last tool call (narration
    /// and steps alike) folds into one "Worked · N steps" disclosure and
    /// only the answer after it shows at full size. The transcript and
    /// carried turns pass true; the live reply passes true the moment its
    /// activity row goes away, so the turn-end swap moves nothing.
    public var foldsWork = false
    /// The last block is the live stream's growing tail: rendered, but
    /// kept out of the app-lifetime render cache.
    public var streamingTail = false
    /// Identity of what the (uncompared) closures act on: the chat file
    /// and project. Part of `==`, so a row is never reused across chats.
    public var actionsKey = ""

    /// Hover lives in a reference the body never reads, so the pointer
    /// crossing a message (which scrolling does constantly) re-renders
    /// only the toolbar, never the message's text.
    @State private var hover = HoverFlag()
    /// Whether this message's prose is selectable right now (see
    /// `SelectableMessages`): on once the pointer rests on it.
    @State private var selectable = false
    @State private var arm = SelectionArm()

    public var body: some View {
        content.environment(\.chatTextSelectable, selectable)
    }

    private func hoverChanged(_ inside: Bool) {
        hover.set(inside)
        arm.task?.cancel()
        guard inside else { return }
        if selectable {
            SelectableMessages.shared.touch(arm.id)
            return
        }
        // After a short rest, not on entry: while the transcript scrolls
        // under a still pointer every message passes through hover, and
        // switching each one would rebuild its text mid-scroll.
        let binding = $selectable
        let id = arm.id
        arm.task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            binding.wrappedValue = true
            SelectableMessages.shared.claim(id) { binding.wrappedValue = false }
        }
    }

    @ViewBuilder
    private var content: some View {
        if message.role == .user {
            // The user's turn: a quiet `muted` bubble pushed right
            // (2026-12-17; it wore the accent color before), body text.
            // Radius xl with a small bottom-trailing corner as the tail.
            // Padding 8 / 12: SwiftUI adds no half-leading around a line,
            // so 8 gives a one-line bubble the paradigm's 34pt (22 + 6 + 6).
            VStack(alignment: .trailing, spacing: 4) {
                HStack {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 8) {
                        blocksView
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        UnevenRoundedRectangle(
                            cornerRadii: RectangleCornerRadii(
                                topLeading: Theme.Radius.xl,
                                bottomLeading: Theme.Radius.xl,
                                bottomTrailing: Theme.Radius.sm,
                                topTrailing: Theme.Radius.xl
                            ),
                            style: .continuous
                        )
                        .fill(Theme.chatUserBubble)
                    )
                    .frame(maxWidth: 500, alignment: .trailing)
                }
                if let actions {
                    HoverToolbar(hover: hover, message: message, actions: actions)
                } else if reservesToolbar {
                    Color.clear.frame(height: MessageToolbar.height)
                }
            }
            .onHover { hoverChanged($0) }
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
            .onHover { hoverChanged($0) }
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

        public var id: String {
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
            let proseColor = narration ? Theme.mutedForeground : Theme.chatProse
            let prose = MarkdownBlockView(
                text: text,
                color: message.role == .user ? Theme.foreground : proseColor,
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
                // Copy rides along.) Houston's menu never takes the
                // keyboard, so the selection is still there when the pick
                // runs.
                .dropdownContextMenu {
                    MenuEntry.item("Ask About Selected Text") {
                        askAboutSelection(
                            blockText: text,
                            blockAnchor: ChatThread.anchorKey(for: text),
                            onThread: onThread
                        )
                    }
                    MenuEntry.item("Ask About This Paragraph") {
                        onThread(ChatThread.anchorKey(for: text))
                    }
                    MenuEntry.separator
                    MenuEntry.item("Copy") {
                        let copied = ChatThread.capturedSelection() ?? text
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copied, forType: .string)
                    }
                }
            } else {
                prose
            }
        case let .code(code, lang):
            CodeCard(code: code, lang: lang, onBubble: message.role == .user)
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

    public init(message: ChatMessage, harness: ChatHarness, showTools: Bool = true, showsHeader: Bool = true, blockThreads: [String: [(anchor: String, count: Int)]] = [:], onThread: ((String) -> Void)? = nil, actions: MessageActions? = nil, reservesToolbar: Bool = false, foldsWork: Bool = false, streamingTail: Bool = false, actionsKey: String = "") {
        self.message = message
        self.harness = harness
        self.showTools = showTools
        self.showsHeader = showsHeader
        self.blockThreads = blockThreads
        self.onThread = onThread
        self.actions = actions
        self.reservesToolbar = reservesToolbar
        self.foldsWork = foldsWork
        self.streamingTail = streamingTail
        self.actionsKey = actionsKey
    }
}

/// Equal = same rendered output, so `.equatable()` rows skip their body
/// on a parent pass that changed nothing about them (hub / meta publishes,
/// composer growth, scroll-state flips). Closures are left out: they act
/// on `actionsKey` (chat file + project), which IS compared, and read
/// everything else at click time. The blocks themselves are compared, not
/// just the id: a reload extends the last reply in place.
extension MessageView: @MainActor Equatable {
    public static func == (a: MessageView, b: MessageView) -> Bool {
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
public enum ChatRenderEquality {
    public nonisolated static func same(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        a.id == b.id && a.role == b.role && same(a.blocks, b.blocks)
    }

    public nonisolated static func same(_ a: [ChatMessage.Block], _ b: [ChatMessage.Block]) -> Bool {
        guard a.count == b.count else { return false }
        for index in a.indices where !same(a[index], b[index]) { return false }
        return true
    }

    public nonisolated static func same(_ a: ChatMessage.Block, _ b: ChatMessage.Block) -> Bool {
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

    public nonisolated static func same(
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
public enum ThreadSplit {
    public enum Segment: Identifiable {
        case prose(Int, String)
        case quoted(Int, String, anchor: String, count: Int)

        public var id: Int {
            switch self {
            case let .prose(i, _), let .quoted(i, _, _, _): i
            }
        }
    }

    public struct Result {
        public var segments: [Segment]
        public var trailing: [(anchor: String, count: Int)]

        public init(segments: [Segment], trailing: [(anchor: String, count: Int)]) {
            self.segments = segments
            self.trailing = trailing
        }
    }

    public static func segments(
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
public struct QuotedThreadSegment: View {
    public let text: String
    public let anchor: String
    public let count: Int
    public let color: Color
    public let onOpen: (String) -> Void

    @State private var hovered = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownBlockView(text: text, color: color)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                // A brand tint (10%, 14% under the pointer) with the 2pt
                // brand rule: the thread is the info mark here.
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(Theme.brand.opacity(hovered ? 0.14 : 0.10))
                )
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Theme.brand)
                        .frame(width: 2)
                        .padding(.vertical, 6)
                        .padding(.leading, 4)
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
        }
    }

    public init(text: String, anchor: String, count: Int, color: Color, onOpen: @escaping (String) -> Void) {
        self.text = text
        self.anchor = anchor
        self.count = count
        self.color = color
        self.onOpen = onOpen
    }
}

/// One thread's reply-count chip (shared by paragraph chips and the
/// quoted segments). `sliver` leads with a bit of the quote, for the
/// case where several threads share one paragraph.
public struct ThreadReplyChip: View {
    public let anchor: String
    public let count: Int
    public var sliver: Bool = false
    public let onOpen: (String) -> Void

    public var body: some View {
        Button {
            onOpen(anchor)
        } label: {
            // The chip recipe: 24pt pill, 12pt medium, the raised fill
            // with a 1pt border. The glyph keeps the brand as the
            // thread's mark; the words are plain text.
            HStack(spacing: 4) {
                LucideIcon("message-square-text", size: 14)
                    .foregroundStyle(Theme.brand)
                if sliver {
                    Text("\u{201C}\(String(anchor.prefix(22)))…\u{201D}")
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
                Text("\(count) \(count == 1 ? "reply" : "replies")")
                    .font(Theme.Fonts.secondaryMedium)
            }
            .foregroundStyle(Theme.foreground)
            .padding(.horizontal, 10)
            .frame(height: Theme.Control.xs)
            .background(Capsule().fill(Theme.raisedBg))
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Open this thread")
    }

    public init(anchor: String, count: Int, sliver: Bool = false, onOpen: @escaping (String) -> Void) {
        self.anchor = anchor
        self.count = count
        self.sliver = sliver
        self.onOpen = onOpen
    }
}

/// A reply paragraph that has threads: its reply-count chips under it
/// (click opens the panel). Threads are STARTED from the paragraph's
/// right-click menu or Edit ▸ Ask About Selection; the per-paragraph
/// hover button was removed (2026-12-19) as clutter.
public struct ThreadableBlock<Content: View>: View {
    public let threads: [(anchor: String, count: Int)]
    public let onOpen: (String) -> Void
    @ViewBuilder public let content: () -> Content

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
            if !threads.isEmpty {
                HStack(spacing: 6) {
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

    public init(threads: [(anchor: String, count: Int)], onOpen: @escaping (String) -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.threads = threads
        self.onOpen = onOpen
        self.content = content
    }
}

/// An attached image in a transcript bubble: a real thumbnail (the path
/// still travels in the message text for the CLI). Click shows it large
/// (`ImageLightbox`); a deleted temp file degrades to a filename chip.
public struct ChatImageBlock: View {
    /// A file the composer attached (rendered live from disk), or the
    /// bytes a transcript line carries (a paste — Claude stores it
    /// base64 in the message, there is no file).
    public enum Source {
        case file(String)
        case data(Data, id: String)
    }
    public let source: Source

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
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .onTapGesture {
            guard let full = fullImage() ?? image else { return }
            ImageLightbox.show(full, openInPreview: { open() })
        }
        .help(path.isEmpty
            ? "Pasted image" : (path as NSString).abbreviatingWithTildeInPath)
    }

    public var body: some View {
        if let size = headerSize {
            picture(size: size, image: thumb ?? Self.thumbs[key])
                .task(id: key) { await loadThumbnail() }
        } else if let image = Self.thumbs[key] ?? fullImage() {
            // Not an ImageIO format (SVG): NSImage draws it, as before.
            let _ = Self.remember(image, for: key)
            picture(size: image.size, image: image)
        } else {
            // The chip recipe (24pt pill, 12pt medium, raised + border).
            HStack(spacing: 4) {
                LucideIcon("image", size: 14)
                Text((path as NSString).lastPathComponent)
                    .font(Theme.Fonts.secondaryMedium)
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.subtleForeground)
            .padding(.horizontal, 10)
            .frame(height: Theme.Control.xs)
            .background(Capsule().fill(Theme.raisedBg))
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            .help("The image file is no longer on disk")
        }
    }

    public init(source: Source) {
        self.source = source
    }
}
/// The stylized snippet every piece of code rides in: a header strip with
/// the language and a copy button, monospace body scrolling sideways
/// instead of wrapping into soup.
///
/// The paradigm's code block: `muted` fill, radius lg, no border and no
/// shadow; a 36pt header (the label in `subtleForeground`, the secondary
/// text colour that holds on `muted`), body padding 12 / 14, mono 13 on a
/// 20pt line.
public struct CodeCard: View {
    public let code: String
    public var lang: String? = nil
    /// Inside the user's bubble, which is `muted` itself: the block steps
    /// one wash past it instead of vanishing.
    public var onBubble = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text((lang ?? "code").lowercased())
                    .font(Theme.Fonts.secondaryMedium)
                    .foregroundStyle(Theme.subtleForeground)
                Spacer(minLength: 8)
                CopyIconButton(text: code, help: "Copy code")
            }
            .padding(.leading, 14)
            // The 24pt copy button sits 6pt from the top, the bottom and
            // the edge.
            .padding(.trailing, 6)
            .frame(minHeight: Theme.Control.md)
            Rectangle().fill(Theme.border).frame(height: 1)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(Theme.Fonts.mono)
                    .foregroundStyle(Theme.foreground)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(onBubble ? Theme.onUserBubbleFill : Theme.muted)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    public init(code: String, lang: String? = nil, onBubble: Bool = false) {
        self.code = code
        self.lang = lang
        self.onBubble = onBubble
    }
}

// MARK: - Markdown blocks

/// Block-level markdown for a chat text run: headings, bullet and
/// numbered lists (with nesting), quotes, and standalone links as
/// clickable cards. Inline styling (bold, code, links) rides
/// AttributedString on each piece.
public struct MarkdownBlockView: View {
    public let text: String
    public let color: Color
    /// On the user bubble — links and inline code adapt to the custom
    /// bubble color instead of assuming the page background.
    public var accent: Bool = false
    /// False for the live reply's streaming tail: its text changes every
    /// flush, so its parse and its LAST part's styling are computed but
    /// not stored (the finished parts before it are stable and cache).
    public var cacheable: Bool = true

    public enum Part: Identifiable, Equatable {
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

        public var id: String {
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

    /// Chat prose is 15pt on a 21pt line: the Claude desktop app's reply
    /// text (`--cds-font-size-prose` .9375rem on `--cds-leading-prose`
    /// 1.3125rem, read from its stylesheet 2026-12-21), one step above
    /// the 14pt UI so a long answer reads as a page, not as chrome. SF's
    /// own line at 15pt is 18pt, so 3pt of extra leading reaches 21.
    /// Change the reading size here: paragraphs, list items, quotes and
    /// table cells all follow it.
    public static let proseSize: CGFloat = 15
    public static let proseLineGap: CGFloat = 3

    /// Headings step 20 / 18 / 16 / 14, all semibold.
    private static func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case ...1: 20
        case 2: 18
        case 3: 16
        default: 14
        }
    }

    /// List markers and quote rules: the muted text colour, or its
    /// stand-in on the user's `muted` bubble.
    private var markerColor: Color {
        accent ? Theme.subtleForeground : Theme.mutedForeground
    }

    /// Hairlines inside prose (rules, table edges). `border` disappears
    /// on the bubble's own fill, so there it steps up.
    private var hairline: Color {
        accent ? Theme.fieldBorderHover : Theme.border
    }

    public var body: some View {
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
    /// (The stack's own 4pt rides on top of each: paragraphs land 16
    /// apart, which with SwiftUI adding no half-leading around a line is
    /// the paradigm's 12pt block gap on a 22pt line; list items 12.)
    private func gap(after part: Part) -> CGFloat {
        if accent { return 2 }
        switch part {
        case .bullet, .numbered: return 8
        case .heading: return 6
        case .rule: return 4
        default: return 12
        }
    }

    /// Extra points between lines: 14pt on a 22pt line, in the reply and
    /// in the user's bubble alike.
    private var proseGap: CGFloat { Self.proseLineGap }

    @ViewBuilder
    private func partView(_ part: Part, store: Bool) -> some View {
        switch part {
        case let .paragraph(body):
            styled(body, size: Self.proseSize, spacing: proseGap, store: store)
        case let .heading(level, body):
            styled(body, size: Self.headingSize(level), weight: .semibold, store: store)
                .padding(.top, 4)
        case let .bullet(indent, body):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("•")
                    .font(.system(size: Self.proseSize))
                    .foregroundStyle(markerColor)
                styled(body, size: Self.proseSize, spacing: proseGap, store: store)
            }
            .padding(.leading, 8 + CGFloat(indent) * 20)
        case let .numbered(indent, marker, body):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(marker)
                    .font(.system(size: Self.proseSize))
                    .monospacedDigit()
                    .foregroundStyle(markerColor)
                styled(body, size: Self.proseSize, spacing: proseGap, store: store)
            }
            .padding(.leading, 8 + CGFloat(indent) * 20)
        case let .quote(body):
            HStack(alignment: .top, spacing: 12) {
                Rectangle()
                    .fill(hairline)
                    .frame(width: 2)
                styled(body, size: Self.proseSize, spacing: proseGap, store: store)
                    .opacity(0.85)
            }
        case let .shell(commands):
            CodeCard(code: commands, lang: "shell", onBubble: accent)
        case let .table(header, aligns, rows):
            tableView(header: header, aligns: aligns, rows: rows, store: store)
        case .rule:
            Rectangle()
                .fill(hairline)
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
                text, size: Self.proseSize, weight: header ? .semibold : .regular,
                spacing: -1, accent: accent, store: store
            ) { Self.inline(text, onAccent: accent, size: Self.proseSize) }
            // Header cells are medium (the paradigm's table header); the
            // cache key above only tells header from body.
            return Text(attr)
                .font(.system(size: Self.proseSize, weight: header ? .medium : .regular))
                .foregroundStyle(color)
                // Links are underlined in the text colour, never tinted.
                .tint(color)
                .modifier(GatedSelection())
                .multilineTextAlignment(align)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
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
                            .background(accent ? Theme.onUserBubbleFill : Theme.muted)
                    }
                }
                Rectangle().fill(hairline).frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)
            }
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < rows[row].count ? rows[row][column] : "", column, header: false)
                    }
                }
                if row < rows.count - 1 {
                    Rectangle().fill(hairline).frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(hairline, lineWidth: 1)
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
                Self.inline(body, onAccent: accent, size: size),
                size: size, weight: weight, spacing: spacing
            )
        }
        return Text(attr)
            .font(.system(size: size, weight: weight))
            .lineSpacing(spacing)
            .foregroundStyle(color)
            // Links are underlined in the text colour (`inline`), never
            // tinted.
            .tint(color)
            .modifier(GatedSelection())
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
    /// `code` spans tinted monospace so they read as code inline: mono at
    /// 0.875em, medium, on `muted`. Links are underlined in the text
    /// colour (the underline at 40%, the paradigm's resting link; hover
    /// here is tracked by reference and re-renders nothing, so it has no
    /// lit state). An inline run can carry a fill but no padding or
    /// corner radius.
    private static func inline(_ text: String, onAccent: Bool, size: CGFloat) -> AttributedString {
        let linked = promotingURLs(text)
        guard var attr = try? AttributedString(
            markdown: linked,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return AttributedString(text) }
        let codeSize = (size * 0.875).rounded()
        for run in attr.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                attr[run.range].font = .system(size: codeSize, weight: .medium, design: .monospaced)
                attr[run.range].backgroundColor = onAccent
                    ? Theme.onUserBubbleFill
                    : Theme.muted
            } else if let intent = run.inlinePresentationIntent,
                      intent.contains(.stronglyEmphasized) {
                // Bold in a reply is SEMIBOLD, as in the Claude app
                // (weight 601): full bold shouts in a paragraph of
                // regular. `LinkLayout` mirrors this weight.
                let font = Font.system(size: size, weight: .semibold)
                attr[run.range].font = intent.contains(.emphasized) ? font.italic() : font
            }
            if run.link != nil {
                attr[run.range].swiftUI.underlineStyle = Text.LineStyle(
                    pattern: .solid, color: Theme.foreground.opacity(0.4)
                )
            }
        }
        return attr
    }

    /// Bare URLs become links — outside inline code spans only (a URL
    /// in backticks used to render as literal `[url](url)`), and
    /// without the sentence's trailing punctuation.
    public static func promotingURLs(_ text: String) -> String {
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

    public static func parse(_ raw: String) -> [Part] {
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

    public init(text: String, color: Color, accent: Bool = false, cacheable: Bool = true) {
        self.text = text
        self.color = color
        self.accent = accent
        self.cacheable = cacheable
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
public enum ChatRenderCache {
    private struct StyleKey: Hashable {
        public let text: String
        public let size: CGFloat
        public let semibold: Bool
        public let spacing: CGFloat
        public let accent: Bool
    }

    private struct Generations<Key: Hashable, Value> {
        public var current: [Key: Value] = [:]
        public var previous: [Key: Value] = [:]
        public let cap: Int

        public mutating func get(_ key: Key) -> Value? {
            if let hit = current[key] { return hit }
            guard let hit = previous[key] else { return nil }
            set(key, hit)
            return hit
        }

        public mutating func set(_ key: Key, _ value: Value) {
            if current.count >= cap {
                previous = current
                current = [:]
            }
            current[key] = value
        }
    }

    private static var partsByText = Generations<String, [MarkdownBlockView.Part]>(cap: 2000)
    private static var styledByKey = Generations<StyleKey, AttributedString>(cap: 2000)

    public static func parts(_ text: String, store: Bool = true) -> [MarkdownBlockView.Part] {
        if let hit = partsByText.get(text) { return hit }
        let parsed = MarkdownBlockView.parse(text)
        if store { partsByText.set(text, parsed) }
        return parsed
    }

    public static func styled(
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
public final class HoverFlag: ObservableObject {
    @Published public private(set) var on = false
    public func set(_ value: Bool) { if on != value { on = value } }
}

/// Shows its content only while the flag is on.
public struct HoverGate<Content: View>: View {
    @ObservedObject public var hover: HoverFlag
    @ViewBuilder public let content: () -> Content

    public var body: some View {
        if hover.on { content() }
    }

    public init(hover: HoverFlag, @ViewBuilder content: @escaping () -> Content) {
        self._hover = ObservedObject(wrappedValue: hover)
        self.content = content
    }
}

/// The message toolbar, revealed by the message's hover flag.
public struct HoverToolbar: View {
    @ObservedObject public var hover: HoverFlag
    public let message: ChatMessage
    public let actions: MessageActions

    public var body: some View {
        MessageToolbar(message: message, actions: actions, visible: hover.on)
    }

    public init(hover: HoverFlag, message: ChatMessage, actions: MessageActions) {
        self._hover = ObservedObject(wrappedValue: hover)
        self.message = message
        self.actions = actions
    }
}

/// The pinned task list above the composer (2026-12-20). Shown while the
/// turn runs or anything is left to do; a finished list goes away with
/// its turn. Collapses to its header line.
public struct PinnedTaskRow: View {
    @ObservedObject public var session: ChatAgentSession
    public let attached: Bool
    @State private var expanded = true

    public var body: some View {
        let items = session.pinnedTasks
        if !items.isEmpty,
           session.running || items.contains(where: { $0.state != .completed }) {
            let done = items.filter { $0.state == .completed }.count
            // The tool-call surface, pinned: a 36pt summary row (padding
            // 6 / 12) over the checklist (padding 12), `card` fill, 1pt
            // border, radius lg, no shadow.
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(Theme.slow) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        LucideIcon("list-checks", size: 16)
                            .foregroundStyle(Theme.mutedForeground)
                        Text("Tasks · \(done) of \(items.count) done")
                            .font(Theme.Fonts.aiMedium)
                            .foregroundStyle(Theme.foreground)
                        if !expanded, let current = items.first(where: { $0.state == .inProgress }) {
                            Text(current.content)
                                .font(Theme.Fonts.ai)
                                .foregroundStyle(Theme.mutedForeground)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                        LucideIcon(expanded ? "chevron-down" : "chevron-up", size: 14)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: Theme.Control.md)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    TodoListView(items: items)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(radius: Theme.Radius.lg, flat: true)
            .modifier(AboveInputRow(attached: attached))
        }
    }

    public init(session: ChatAgentSession, attached: Bool) {
        self._session = ObservedObject(wrappedValue: session)
        self.attached = attached
    }
}

/// Which messages have SELECTABLE prose (2026-12-21). A selectable
/// SwiftUI `Text` carries an AppKit selection view, and the system
/// repositions every one of them on each scroll frame, on screen or
/// not: with all paragraphs selectable a long chat scrolled at ~6.5ms a
/// frame, without at ~1.7ms (ScrollBench, `HOUSTON_BENCH_OFF=gate` to
/// compare). So only the messages the pointer last rested on are
/// selectable — the newest `limit`, so a selection survives the pointer
/// crossing a few other messages on its way to a menu or the composer.
/// Layout is identical either way (`selectionStable`), so the switch
/// moves nothing.
@MainActor
public final class SelectableMessages {
    public static let shared = SelectableMessages()
    private static let limit = 6
    private var held: [(id: UUID, off: () -> Void)] = []

    public func claim(_ id: UUID, off: @escaping () -> Void) {
        held.removeAll { $0.id == id }
        held.append((id, off))
        while held.count > Self.limit { held.removeFirst().off() }
    }

    /// Re-hovering a selectable message keeps it newest.
    public func touch(_ id: UUID) {
        guard let index = held.firstIndex(where: { $0.id == id }),
              index != held.count - 1 else { return }
        held.append(held.remove(at: index))
    }
}

/// A message's pending switch to selectable, held by reference so the
/// hover handler writes no view state.
public final class SelectionArm {
    public let id = UUID()
    public var task: Task<Void, Never>?
}

public struct ChatTextSelectableKey: EnvironmentKey {
    public static let defaultValue = true

    public init() {
    }
}

extension EnvironmentValues {
    /// False inside a `MessageView` the pointer hasn't rested on; true
    /// everywhere else (prose outside a message is always selectable).
    public var chatTextSelectable: Bool {
        get { self[ChatTextSelectableKey.self] }
        set { self[ChatTextSelectableKey.self] = newValue }
    }
}

/// `.textSelection(.enabled)` only where the environment allows it.
public struct GatedSelection: ViewModifier {
    @Environment(\.chatTextSelectable) private var selectable

    @ViewBuilder
    public func body(content: Content) -> some View {
        if selectable || BenchFlags.off.contains("gate") {
            content.textSelection(.enabled)
        } else {
            content
        }
    }

    public init() {
    }
}

