import HoustonChatEngine
import SwiftUI

/// Answer buttons for the question a reply ends on (2026-12-20). Houston's
/// system prompt (`HoustonSystemPrompt`) asks Claude to end a reply that
/// needs the user's decision with that one question alone on its last
/// line, followed by `<!-- houston-choices: A | B -->` when it has a few
/// distinct answers. The comment is hidden from every render
/// (`stripping`), and the labels become buttons under the chat's last
/// reply; a click sends the label as the user's message. A yes/no
/// question with no comment gets Yes / No.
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

    /// The buttons for a reply: its last text block must end on a question
    /// (optionally followed by the comment). Nil when it doesn't.
    public nonisolated static func choices(for message: ChatMessage) -> [String]? {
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
        if let labels, !labels.isEmpty { return labels }
        return isYesNo(question) ? ["Yes", "No"] : nil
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

    /// The question line without emphasis markers around it.
    private nonisolated static func plainQuestion(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "*_ "))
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

/// The row of answer buttons under the chat's last reply.
public struct ChatChoiceButtons: View {
    public let labels: [String]
    public let onPick: (String) -> Void

    public var body: some View {
        HStack(spacing: 8) {
            ForEach(labels, id: \.self) { label in
                Button {
                    onPick(label)
                } label: {
                    Text(label)
                        .font(Theme.Fonts.secondaryMedium)
                        .foregroundStyle(Theme.link)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusControl)
                                .fill(Theme.buttonFill)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Send “\(label)”")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    public init(labels: [String], onPick: @escaping (String) -> Void) {
        self.labels = labels
        self.onPick = onPick
    }
}

/// The buttons while the chat has a session: hidden the moment a turn
/// starts or a message is waiting, which the chat view itself doesn't
/// observe.
public struct SessionChoiceButtons: View {
    @ObservedObject public var session: ChatAgentSession
    public let labels: [String]
    public let onPick: (String) -> Void

    public var body: some View {
        if !session.running, !session.hasLiveContent {
            ChatChoiceButtons(labels: labels, onPick: onPick)
        }
    }

    public init(session: ChatAgentSession, labels: [String], onPick: @escaping (String) -> Void) {
        self._session = ObservedObject(wrappedValue: session)
        self.labels = labels
        self.onPick = onPick
    }
}
