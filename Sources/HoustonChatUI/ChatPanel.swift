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
                HStack(spacing: 8) {
                    Text(error)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textDanger)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Dismiss") { session.dismissError() }
                        .buttonStyle(.plain)
                        .font(Theme.Fonts.secondaryMedium)
                }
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
            VStack(alignment: .leading, spacing: 18) {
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
            .padding(.vertical, 18)
            .frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...10)
                .focused($inputFocused)
                .onSubmit(send)
            if session.running {
                Button("Stop") { session.interrupt() }
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                Button("Send", action: send)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.sidebarFill))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.textSecondary.opacity(0.2)))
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
