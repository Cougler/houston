import HoustonChatEngine
import SwiftUI

/// What a finished message's toolbar can do (2026-10-21, the row of
/// small actions under each message in Claude Code's desktop chat).
/// Every closure is optional: the toolbar shows the buttons it was
/// given, so a harness or a context that can't retry (a live turn, a
/// capsule view) just passes fewer.
public struct MessageActions {
    /// Send the prompt again (an assistant reply: the prompt that
    /// produced it; a user message: itself).
    public var onRetry: (() -> Void)?
    /// Put a user message's text back in the composer to change it.
    public var onEdit: (() -> Void)?
    /// Fork the chat so an alternative continues apart from this one.
    public var onBranch: (() -> Void)?

    /// Which buttons exist — what `MessageView ==` compares (closures
    /// themselves can't be).
    public nonisolated var shape: Int {
        (onRetry == nil ? 0 : 1) | (onEdit == nil ? 0 : 2) | (onBranch == nil ? 0 : 4)
    }

    public init(onRetry: (() -> Void)? = nil, onEdit: (() -> Void)? = nil, onBranch: (() -> Void)? = nil) {
        self.onRetry = onRetry
        self.onEdit = onEdit
        self.onBranch = onBranch
    }
}

/// The toolbar: copy, retry, edit, branch — icon buttons that fade in
/// when the pointer is over the message, under the reply (assistant) or
/// under the bubble, right-aligned (user).
public struct MessageToolbar: View {
    public let message: ChatMessage
    public let actions: MessageActions
    public var visible: Bool

    /// The row's height (one `ToolbarIcon`, the 24pt control). Copy is
    /// always present, so every toolbar is exactly this tall — what a
    /// live message reserves.
    public static let height: CGFloat = Theme.Control.xs

    @State private var copied = false

    /// The message as plain markdown — prose and code, no step chips.
    public static func copyText(_ message: ChatMessage) -> String {
        message.blocks.compactMap { block -> String? in
            switch block {
            case let .text(t): ChatChoices.stripping(t)
            case let .code(c, lang): "```" + (lang ?? "") + "\n" + c + "\n```"
            default: nil
            }
        }.joined(separator: "\n\n")
    }

    public var body: some View {
        HStack(spacing: 4) {
            ToolbarIcon(icon: copied ? "check" : "copy", help: "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.copyText(message), forType: .string)
                withAnimation(Theme.quick) { copied = true }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.2))
                    withAnimation(Theme.slow) { copied = false }
                }
            }
            if let onEdit = actions.onEdit {
                ToolbarIcon(icon: "square-pen", help: "Edit and resend", action: onEdit)
            }
            if let onRetry = actions.onRetry {
                ToolbarIcon(
                    icon: "refresh-cw",
                    help: message.role == .user ? "Send again" : "Retry this reply",
                    action: onRetry
                )
            }
            if let onBranch = actions.onBranch {
                ToolbarIcon(icon: "git-branch", help: "Branch the chat from here", action: onBranch)
            }
        }
        .opacity(visible || copied ? 1 : 0)
        .animation(Theme.quick, value: visible)
        .accessibilityHidden(!visible)
    }

    public init(message: ChatMessage, actions: MessageActions, visible: Bool) {
        self.message = message
        self.actions = actions
        self.visible = visible
    }
}

/// One toolbar glyph: a 24pt ghost icon button (radius sm, 14pt glyph),
/// `hoverBg` under the pointer.
public struct ToolbarIcon: View {
    public let icon: String
    public let help: String
    public let action: () -> Void

    @State private var hovered = false

    public var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: 14)
                .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
                .frame(width: MessageToolbar.height, height: MessageToolbar.height)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(hovered ? Theme.hoverBg : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }

    public init(icon: String, help: String, action: @escaping () -> Void) {
        self.icon = icon
        self.help = help
        self.action = action
    }
}
