import HoustonChatEngine
import SwiftUI

/// A whole chat in one view, for any app: the transcript, the live turn
/// (streaming text, tool cards, thinking), approval / question / plan
/// cards, errors, and a composer with Send and Stop. Model-agnostic: the
/// session's harness decides the CLI, `model` the model on it.
///
///     let session = ChatAgentSession(harness: .claude, projectPath: dir, resumeID: nil)
///     ChatPanel(session: session, model: ChatModelChoice.claude[0])
///
/// Pass `history` (e.g. `ChatArchive.transcript(ref)`) to open an
/// existing chat with `resumeID` set to its session id. Houston's own
/// chat page is richer (model menu, attachments, threads); this is the
/// smallest complete surface built from the same pieces.
public struct ChatPanel: View {
    @ObservedObject private var session: ChatAgentSession
    private let model: ChatModelChoice
    @State private var history: [ChatMessage]
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    public init(session: ChatAgentSession, model: ChatModelChoice, history: [ChatMessage] = []) {
        self.session = session
        self.model = model
        _history = State(initialValue: history)
    }

    public var body: some View {
        VStack(spacing: 0) {
            transcript
            if let request = session.approval {
                ApprovalCard(
                    request: request,
                    onAllow: { session.respond(to: request, allow: true) },
                    onAuto: session.canSwitchToAuto
                        ? { session.allowAndSwitchToAuto(request) } : nil,
                    onDeny: { session.respond(to: request, allow: false) },
                    onAnswer: { session.answer(request, answers: $0) },
                    onReject: { session.reject(request, feedback: $0) }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            if let error = session.lastError {
                // The alert shape: `card`, 1pt border, radius lg, the
                // destructive bar and a tone icon; the words stay in the
                // text colour.
                HStack(alignment: .top, spacing: 12) {
                    LucideIcon("triangle-alert", size: 16)
                        .foregroundStyle(Theme.destructive)
                        .padding(.top, 4)
                    Text(error)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.foreground)
                        .textSelection(.enabled)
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
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            composer
        }
        .onAppear {
            session.warmUp(model: model)
            inputFocused = true
        }
    }

    private var transcript: some View {
        ScrollView {
            // 28 between messages, as on Houston's chat page: the live
            // turn's merge into the reply above it is measured from it
            // (`LiveTurnView`, extendsReply).
            VStack(alignment: .leading, spacing: 28) {
                ForEach(history) { message in
                    MessageView(message: message, harness: session.harness)
                }
                LiveTurnView(
                    session: session, harness: session.harness,
                    continuesReply: history.last?.role == .assistant
                ) {
                    absorbTurn()
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
    }

    /// The paradigm's composer: the field box at radius xl (the opaque
    /// `inputFill`, the transcript scrolls under it), 14pt text at
    /// padding 12 / 16, the action at the end 12pt from the edges.
    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.body)
                .lineLimit(1...10)
                .focused($inputFocused)
                .onSubmit(send)
                // Centres a single line on the 32pt button beside it.
                .padding(.vertical, 8)
            if session.running {
                HoustonButton(title: "Stop", variant: .outline, size: .sm) { session.interrupt() }
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                HoustonButton(
                    title: "Send", variant: .primary, size: .sm,
                    enabled: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    action: send
                )
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .fieldSurface(radius: Theme.Radius.xl, fill: Theme.inputFill)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        // A send mid-turn is held and goes out when the turn ends.
        session.send(text: text, model: model)
    }

    /// The finished turn joins the history; the live section empties.
    private func absorbTurn() {
        history += session.snapshotTurn()
        session.clearTurn()
    }
}
