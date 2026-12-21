import HoustonChatEngine
import SwiftUI

/// Answer buttons for the question a reply ends on (2026-12-20). Houston's
/// system prompt (`HoustonSystemPrompt`) asks Claude to end a reply that
/// needs the user's decision with that one question alone on its last
/// line, followed by `<!-- houston-choices: A | B -->` when it has a few
/// distinct answers. The comment is hidden from every render
/// (`stripping`), and the question and its answers become a card under
/// the chat's last reply (`ChatChoiceCard`); a click sends the label as
/// the user's message. A yes/no question with no comment gets Yes / No.
public enum ChatChoices {
    public static let marker = "houston-choices:"

    /// `<!-- houston-choices: … -->`, alone on its line.
    public nonisolated static func isMarkerLine(_ line: Substring) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("<!--") && t.hasSuffix("-->") && t.contains(marker)
    }

    /// The text with every choices comment line removed.
    public nonisolated static func stripping(_ text: String) -> String {
        guard text.contains(marker) else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !isMarkerLine($0) }
            .joined(separator: "\n")
    }

    /// The question a reply ends on, and its answers.
    public struct Prompt: Sendable, Equatable {
        public let question: String
        public let labels: [String]
    }

    /// The question and buttons for a reply: its last text block must end
    /// on a question (optionally followed by the comment), with answers to
    /// offer. Nil when it doesn't.
    public nonisolated static func prompt(for message: ChatMessage) -> Prompt? {
        guard message.role == .assistant,
              case let .text(text)? = message.blocks.last else { return nil }
        var lines = text.split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        var labels: [String]?
        if let last = lines.last, isMarkerLine(Substring(last)) {
            labels = parseLabels(last)
            lines.removeLast()
        }
        guard let question = lines.last.map(plainQuestion), question.hasSuffix("?")
        else { return nil }
        if let labels, !labels.isEmpty { return Prompt(question: question, labels: labels) }
        return isYesNo(question) ? Prompt(question: question, labels: ["Yes", "No"]) : nil
    }

    /// The buttons alone.
    public nonisolated static func choices(for message: ChatMessage) -> [String]? {
        prompt(for: message)?.labels
    }

    /// The reply without the question it ends on (and without the
    /// comment): what the transcript shows while the question sits in its
    /// card under the reply, so it isn't on screen twice. Same id, so the
    /// row keeps its identity. Nil when the question was the whole reply.
    public nonisolated static func withoutQuestion(_ message: ChatMessage) -> ChatMessage? {
        guard case let .text(text)? = message.blocks.last else { return message }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func dropBlank() {
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            }
        }
        dropBlank()
        if let last = lines.last, isMarkerLine(last) {
            lines.removeLast()
            dropBlank()
        }
        if !lines.isEmpty { lines.removeLast() }
        dropBlank()
        var blocks = message.blocks
        blocks.removeLast()
        if !lines.isEmpty { blocks.append(.text(lines.joined(separator: "\n"))) }
        return blocks.isEmpty ? nil : ChatMessage(id: message.id, role: message.role, blocks: blocks)
    }

    private nonisolated static func parseLabels(_ line: String) -> [String] {
        guard let start = line.range(of: marker)?.upperBound,
              let end = line.range(of: "-->", options: .backwards)?.lowerBound,
              start <= end else { return [] }
        return line[start..<end]
            .split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 60 }
            .prefix(4)
            .map { $0 }
    }

    /// The question line without emphasis, list, quote or heading markers
    /// around it.
    private nonisolated static func plainQuestion(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "> "] where text.hasPrefix(marker) {
            text.removeFirst(marker.count)
        }
        if text.hasPrefix("#") {
            text = String(text.drop { $0 == "#" })
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "*_ "))
    }

    private nonisolated static let yesNoStarts: Set<String> = [
        "should", "shall", "can", "could", "do", "does", "want", "would",
        "will", "is", "are", "ok", "okay", "ready", "may",
    ]

    private nonisolated static func isYesNo(_ question: String) -> Bool {
        // "X or Y?" is a choice, not yes/no — without labels, no buttons.
        guard !question.lowercased().contains(" or ") else { return false }
        let first = question.lowercased()
            .split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
        return yesNoStarts.contains(first)
    }
}

/// The question a reply ends on, in a card with its answers: the
/// paradigm's SMALL CARD (16 padding, 16 between its parts, radius lg,
/// `card` fill, 1pt border, sm shadow), the question as its 14 / 20 title
/// and the answers as its footer, 8 apart. The first answer is the solid
/// one. While this shows, the transcript drops the question from the
/// reply above it (`ChatChoices.withoutQuestion`).
public struct ChatChoiceCard: View {
    public let question: String
    public let labels: [String]
    public let onPick: (String) -> Void

    private var title: AttributedString {
        (try? AttributedString(
            markdown: question,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(question)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(Theme.Fonts.bodySemibold)
                .lineSpacing(3)
                .foregroundStyle(Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                    ChoiceButton(label: label, primary: index == 0) { onPick(label) }
                        .help("Send “\(label)”")
                }
            }
        }
        .padding(16)
        .frame(minWidth: 280, alignment: .leading)
        .cardSurface(radius: Theme.Radius.lg)
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    public init(question: String, labels: [String], onPick: @escaping (String) -> Void) {
        self.question = question
        self.labels = labels
        self.onPick = onPick
    }
}

/// One answer: THE button's recipe over a label that still truncates
/// (`HoustonButton` never does, and four long answers have to share the
/// card).
private struct ChoiceButton: View {
    let label: String
    var primary = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(Theme.Fonts.bodyMedium)
                .lineLimit(1)
        }
        .buttonStyle(HoustonButtonStyle(
            variant: primary ? .primary : .outline, size: .sm, hovered: hovered
        ))
        .onHover { hovered = $0 }
    }
}

/// The card while the chat has a session: hidden the moment a turn
/// starts or a message is waiting, which the chat view itself doesn't
/// observe.
public struct SessionChoiceCard: View {
    @ObservedObject public var session: ChatAgentSession
    public let question: String
    public let labels: [String]
    public let onPick: (String) -> Void

    public var body: some View {
        if !session.running, !session.hasLiveContent {
            ChatChoiceCard(question: question, labels: labels, onPick: onPick)
        }
    }

    public init(session: ChatAgentSession, question: String, labels: [String], onPick: @escaping (String) -> Void) {
        self._session = ObservedObject(wrappedValue: session)
        self.question = question
        self.labels = labels
        self.onPick = onPick
    }
}

/// Shows one of two views by whether the chat is waiting on the user (no
/// turn running, nothing live): the same test `SessionChoiceCard` uses,
/// so the reply drops its question exactly while the card carries it.
/// Both views are built by the parent, so a publish from the session
/// costs one branch, not a rebuild.
public struct WaitingOnUserGate<Waiting: View, Busy: View>: View {
    @ObservedObject public var session: ChatAgentSession
    public let waiting: Waiting
    public let busy: Busy

    public var body: some View {
        if !session.running, !session.hasLiveContent { waiting } else { busy }
    }

    public init(session: ChatAgentSession, @ViewBuilder waiting: () -> Waiting, @ViewBuilder busy: () -> Busy) {
        self._session = ObservedObject(wrappedValue: session)
        self.waiting = waiting()
        self.busy = busy()
    }
}
