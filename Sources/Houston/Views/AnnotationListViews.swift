import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// One saved-change row, shared by the web preview's annotations panel and
/// the main window's Saved Changes sheet. Actions arrive as closures so
/// each host wires its own delivery.
struct AnnotationRowView: View {
    let item: Annotation
    /// Project root for resolving a web capture's file for the detail line.
    let projectPath: String?
    /// Card styling for the tasks sheet. The web preview's list keeps the
    /// quiet hover-pill rows — it draws on `panelFill`, where cards vanish.
    var carded = false
    /// The composed task prompt, set by the tasks sheet: the row's action
    /// becomes COPY (paste it into any chat — Claude, Codex, Gemini,
    /// Grok) instead of the web preview's send-to-session paperplane.
    var copyText: String? = nil
    /// Non-nil swaps the trash button for a hover ⋯ menu (the tasks
    /// menu): assign the task to one of these projects, or delete.
    var moveChoices: [Project]? = nil
    var onMoveTo: ((String) -> Void)? = nil
    let onSend: () -> Void
    let onToggleDone: () -> Void
    let onDelete: () -> Void
    /// Commit an edited comment. Clicking the text starts editing.
    let onEdit: (String) -> Void

    @State private var hovered = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var editFocused: Bool

    var body: some View {
        // Center-aligned with the action strip ALWAYS mounted (opacity
        // toggles): hovering must not change the row's height, or the text
        // sits high in the hover pill. The strip's 21pt (odd) LAYOUT
        // height keeps odd-height text centering on whole pixels; its
        // 24pt controls overhang it into the row's padding.
        HStack(alignment: .center, spacing: carded ? 12 : 10) {
            // Carded (tasks sheet): the checkbox centers in the same
            // fixed 24pt leading slot as the sheet lists' icons.
            checkbox
                .frame(width: carded ? 24 : 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if editing {
                        // Vertical axis so a long task wraps while editing
                        // instead of scrolling inside a one-line field.
                        TextField("", text: $draft, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(1...8)
                            .focused($editFocused)
                            .onSubmit { commitEdit() }
                            .onExitCommand { editing = false }
                    } else {
                        ExpandableTaskText(text: item.comment, done: item.done)
                    }
                    if item.sent && !item.done && !editing {
                        Text("SENT")
                            .font(Theme.Fonts.label)
                            .kerning(Theme.Fonts.labelKerning)
                            .foregroundStyle(Theme.textPositive)
                    }
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            // Click the text to edit it in place; Enter commits, Escape
            // (or focus leaving) backs out.
            .contentShape(Rectangle())
            .onTapGesture { beginEdit() }
            .onChange(of: editFocused) { _, focused in
                if !focused && editing { commitEdit() }
            }
            .help(editing ? "" : "Click to edit")
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                if !item.done {
                    if let copyText {
                        CopyIconButton(
                            text: copyText,
                            help: "Copy task — paste it into any chat"
                        )
                    } else {
                        AnnotationIconButton(icon: "send", help: "Send to Claude now", action: onSend)
                    }
                }
                if let moveChoices, let onMoveTo {
                    DropdownMenu {
                        .submenu("Add to Project") {
                            for project in moveChoices {
                                .item(project.name) { onMoveTo(project.path) }
                            }
                        }
                        .separator
                        .item("Delete", destructive: true) { onDelete() }
                    } label: {
                        LucideIcon("ellipsis", size: 12)
                            .foregroundStyle(Theme.mutedForeground)
                            .frame(width: Theme.Control.xs, height: Theme.Control.xs)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("More")
                } else {
                    AnnotationIconButton(icon: "trash-2", help: "Delete", action: onDelete)
                }
            }
            .frame(height: 21)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, carded ? 8 : 6)
        // Carded rows share the sheet lists' anatomy: 48pt floor (a long
        // task still grows), hover pill, full-width hairline underneath
        // that hides beneath the pill.
        .frame(minHeight: carded ? 48 : 0)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(hovered ? Theme.rowHovered : .clear)
                .padding(.horizontal, carded ? 0 : 6)
        )
        .overlay(alignment: .bottom) {
            if carded {
                // Faded like the sheet lists' rows — the full-strength
                // hairline read as a heavy rule between tasks.
                Rectangle()
                    .fill(Theme.borderSidebar.opacity(0.45))
                    .frame(height: 1)
                    .opacity(hovered ? 0 : 1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    /// Always-visible toggle, the checkbox recipe: 16pt, radius 4; done
    /// rows are a solid `primary` fill with the tick, open rows a
    /// `controlBorder` edge. Replaces both the old bullet and the
    /// hover-only checkmark.
    private var checkbox: some View {
        Button(action: onToggleDone) {
            ZStack {
                let box = RoundedRectangle(cornerRadius: Theme.Radius.checkbox, style: .continuous)
                if item.done {
                    box.fill(Theme.primary)
                    LucideIcon("check", size: 12)
                        .foregroundStyle(Theme.primaryForeground)
                } else {
                    box.fill(Theme.fieldBg)
                    box.strokeBorder(Theme.controlBorder, lineWidth: 1)
                }
            }
            .frame(width: 16, height: 16)
            // 24pt pointer target around the 16pt visual.
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .help(item.done ? "Reopen" : "Mark done")
    }

    private func beginEdit() {
        guard !editing else { return }
        draft = item.comment
        editing = true
        DispatchQueue.main.async { editFocused = true }
    }

    private func commitEdit() {
        guard editing else { return }
        editing = false
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != item.comment { onEdit(trimmed) }
    }

    private var detail: String {
        var parts = [item.summaryText]
        if let element = item.element {
            if let projectPath,
               let resolved = ElementSourceResolver.resolve(
                   element.structure?.file, projectRoot: projectPath
               ) {
                parts.append(resolved.relativePath)
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Task text clamped to 3 lines, with a "more"/"less" toggle that only
/// appears when the text is actually clipped — a long task stays readable
/// without every short row paying for the affordance.
private struct ExpandableTaskText: View {
    let text: String
    let done: Bool

    @State private var expanded = false
    @State private var truncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.foreground)
                .strikethrough(done)
                .lineLimit(expanded ? nil : 3)
                .background(expanded ? nil : truncationProbe)
            if truncated || expanded {
                // A Button so the click doesn't bubble into the row's
                // tap-to-edit gesture.
                Button(expanded ? "less" : "more") {
                    withAnimation(Theme.slow) { expanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(Theme.Fonts.secondaryMedium)
                .foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    /// A hidden unclamped copy at the same width, measured against the
    /// clamped render — taller means the visible text is truncated.
    private var truncationProbe: some View {
        GeometryReader { clamped in
            Text(text)
                .font(Theme.Fonts.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: clamped.size.width, alignment: .leading)
                .hidden()
                .background(
                    GeometryReader { full in
                        Color.clear
                            .onAppear {
                                truncated = full.size.height > clamped.size.height + 1
                            }
                            .onChange(of: full.size.height) { _, height in
                                truncated = height > clamped.size.height + 1
                            }
                    }
                )
        }
    }
}

/// The Saved Changes list rendered in the main window's right sheet —
/// element comments queued from the web preview,
/// sendable to this project's terminal one at a time or batched.
struct AnnotationsSheetPanel: View {
    @ObservedObject var store: AnnotationStore
    let projectPath: String

    @State private var newChange = ""
    @State private var sendHovered = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                // Flush rows (no spacing) so the hairlines read as one
                // linear list, like the SERVERS page.
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.items.isEmpty {
                        Text("Inspect an element in a web preview, then “Save for Later” — or type a change below.")
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.mutedForeground)
                            .padding(.horizontal, 12)
                            .padding(.top, 4)
                    }
                    ForEach(store.open) { item in
                        row(item)
                    }
                    if !store.doneItems.isEmpty {
                        sheetSectionLabel("DONE")
                        ForEach(store.doneItems) { item in
                            row(item).opacity(0.55)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: .infinity)
            chatInput
        }
    }

    /// Manual capture, chat-style: the field box (40pt) pinned to the
    /// bottom with a solid send button inset 4pt inside it. Enter
    /// submits too.
    private var chatInput: some View {
        HStack(spacing: 8) {
            TextField("Add a task…", text: $newChange)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.body)
                .focused($inputFocused)
                .onSubmit { addManual() }
            Button(action: addManual) {
                LucideIcon("arrow-up", size: 16)
            }
            .buttonStyle(HoustonButtonStyle(
                variant: .primary, size: .sm, hovered: sendHovered, square: true
            ))
            .onHover { sendHovered = $0 && !newChangeEmpty }
            .disabled(newChangeEmpty)
            .opacity(newChangeEmpty ? 0.5 : 1)
            .help("Add to the change list")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: Theme.Control.lg)
        // The field's own radius is lg here so the 32pt button's md
        // corners sit concentric 4pt inside it.
        .fieldSurface(radius: Theme.Radius.lg, focused: inputFocused)
        .padding(.top, 8)
    }

    private var newChangeEmpty: Bool {
        newChange.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func addManual() {
        let trimmed = newChange.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.add(comment: trimmed)
        newChange = ""
    }

    private func row(_ item: Annotation) -> some View {
        AnnotationRowView(
            item: item,
            projectPath: projectPath,
            carded: true,
            // Copy, not send-to-Claude: the prompt pastes into ANY chat
            // (Claude, Codex, Gemini, Grok) or terminal.
            copyText: AnnotationPrompts.compose(item, projectRoot: projectPath),
            onSend: {},
            onToggleDone: {
                item.done ? store.markUndone(item.id) : store.markDone(item.id)
            },
            onDelete: { store.remove(item.id) },
            onEdit: { store.updateComment(item.id, comment: $0) }
        )
    }

}

private struct AnnotationIconButton: View {
    let icon: String
    let help: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: 12)
                .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
                .frame(width: Theme.Control.xs, height: Theme.Control.xs)
                .background(
                    // Stepped past the row's own hover wash.
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(hovered ? Theme.controlHovered : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}
