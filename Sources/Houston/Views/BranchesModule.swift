import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

/// The Branches workspace module's rows (2026-09-29, replaces the right
/// sheet's Git panel): the current branch — click for the git menu — a
/// status line, then the repo's worktrees. Rendered the same in both of
/// the item's homes, the top bar dropdown and the side panel card.
struct BranchesModuleRows: View {
    let branch: String?
    let dirty: Bool
    /// "3 changes · 2 to push"; empty hides the line.
    let status: String
    /// Every other checkout of this repo: the main one (when this is a
    /// worktree) and the linked ones.
    let worktrees: [WorktreeRowModel]
    /// The repo's branches, listed in order. Fewer than two and the module
    /// falls back to the single current-branch row.
    var branches: [BranchListItem] = []
    var onNewBranch: () -> Void = {}
    var onOpenBranch: (String) -> Void = { _ in }
    /// The project path + its live git info, for the plain-language
    /// action rows (commit / push / pull / merge). nil hides them.
    var path: String? = nil
    var info: GitInfo? = nil
    var onChanged: () -> Void = {}
    let onBranchMenu: () -> Void
    let onInitialize: () -> Void
    let onOpen: (WorktreeRowModel) -> Void
    let onMerge: (WorktreeRowModel) -> Void
    let onRemove: (WorktreeRowModel) -> Void

    var body: some View {
        if let branch {
            // The branches as a plain list (the git menu lives on the
            // module's options button): each opens its history.
            let items = branches.isEmpty
                ? [BranchListItem(name: branch, isCurrent: true,
                                  isDefault: branch == "main" || branch == "master",
                                  merged: false, pulls: [])]
                : branches
            // One line per branch, its state at the right; a click opens
            // the branch's git menu.
            ForEach(items) { item in
                BranchListRow(
                    item: item,
                    detail: detail(for: item),
                    onTap: { onOpenBranch(item.name) }
                )
            }
            CreateRow(title: "New branch", action: onNewBranch)
            if !worktrees.isEmpty {
                Text("WORKTREES")
                    .sectionLabelStyle()
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                ForEach(worktrees) { tree in
                    WorktreeRow(
                        tree: tree,
                        onOpen: { onOpen(tree) },
                        onMerge: { onMerge(tree) },
                        onRemove: { onRemove(tree) }
                    )
                }
            }
        } else {
            BranchMenuRow(
                title: "Initialize repository", dirty: nil, action: onInitialize
            )
            .help("Run git init in this project")
        }
    }
}

extension BranchesModuleRows {
    /// The right-hand note: the checked-out branch's working state, a
    /// pull request's number, or "Merged".
    fileprivate func detail(for item: BranchListItem) -> String {
        if item.dirty {
            return item.changes > 0
                ? "\(item.changes) change\(item.changes == 1 ? "" : "s")" : "Changes"
        }
        if let pull = BranchPull.lead(item.pulls) { return "#\(pull.number)" }
        return item.merged ? "Merged" : ""
    }
}

struct BranchListItem: Identifiable, Equatable {
    let name: String
    let isCurrent: Bool
    let isDefault: Bool
    let merged: Bool
    let pulls: [BranchPull]
    /// Checked out somewhere with uncommitted work.
    var dirty = false
    /// Files changed, when known (the open project's checkout).
    var changes = 0
    var id: String { name }
}

/// One branch in the module's list: status glyph, name, and on the right
/// its PR number. The checked-out branch reads brighter and wears a
/// check. Every row opens the branch's history.
private struct BranchListRow: View {
    let item: BranchListItem
    let detail: String
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            BranchGlyph(item: item)
                .frame(width: 18, height: 18)
            Text(item.name)
                // A row title; the checked-out branch reads a step heavier.
                .font(item.isCurrent ? Theme.Fonts.bodySemibold : Theme.Fonts.bodyMedium)
                .foregroundStyle(Theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.isCurrent ? "Checked out" : "")
            if item.isCurrent { CheckedOutDot() }
            Spacer(minLength: 8)
            if !detail.isEmpty {
                Text(detail)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.Control.sm)
        .background(
            ListRowWash(hovered: hovered)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: onTap)
    }
}

/// A branch's leading mark: a house for the default branch, else the
/// branch glyph (its pull request's when it has one). Orange when it has
/// uncommitted work, green when clean, purple once merged.
struct BranchGlyph: View {
    let item: BranchListItem

    private var tint: Color {
        if item.dirty { return Theme.branchDirty }
        if !item.isDefault, item.merged || BranchPull.lead(item.pulls)?.status == .merged {
            return Theme.brand
        }
        return Theme.branchClean
    }

    var body: some View {
        Group {
            if item.isDefault {
                LucideIcon("house", size: 16)
            } else if let pull = BranchPull.lead(item.pulls) {
                LucideIcon(pull.status.icon, size: 16)
            } else {
                LucideIcon(item.merged ? "git-merge" : "git-branch", size: 16)
            }
        }
        .foregroundStyle(tint)
    }
}

/// The create affordance under a module's list ("New branch", "New
/// chat"): a plus and the words, quieter than the rows above it.
struct CreateRow: View {
    let title: String
    var fontSize: CGFloat = 14
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            LucideIcon("plus", size: 16)
                .frame(width: 18, height: 18)
            Text(title)
                .font(.system(size: fontSize, weight: .medium))
            Spacer(minLength: 0)
        }
        .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
        .padding(.horizontal, 8)
        .frame(height: Theme.Control.sm)
        .background(
            ListRowWash(hovered: hovered)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
    }
}

struct WorktreeRowModel: Identifiable, Hashable {
    let path: String
    let label: String
    /// The repo's main checkout — opens, but never merges or removes.
    let isMain: Bool
    let dirty: Bool
    var id: String { path }
}

/// The current branch: dot, name, and an up-down chevron saying "this
/// opens a menu" — the row a workspace module leads with.
private struct BranchMenuRow: View {
    let title: String
    /// nil: no dot (the not-a-repo row).
    let dirty: Bool?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            if let dirty {
                Circle()
                    .fill(dirty ? Theme.warning : Theme.success)
                    .frame(width: 8, height: 8)
                    .help(dirty ? "Uncommitted changes" : "Clean")
            }
            Text(title)
                .font(Theme.Fonts.body)
                .foregroundStyle(dirty == nil ? Theme.mutedForeground : Theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if dirty != nil {
                LucideIcon("chevrons-up-down", size: 14)
                    .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.Control.sm)
        .background(
            ListRowWash(hovered: hovered)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
    }
}

/// One worktree: branch glyph + name; hover reveals merge-back and
/// remove for linked worktrees.
private struct WorktreeRow: View {
    let tree: WorktreeRowModel
    let onOpen: () -> Void
    let onMerge: () -> Void
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            LucideIcon(tree.isMain ? "folder" : "git-branch", size: 16)
                .foregroundStyle(Theme.mutedForeground)
            Text(tree.label)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
            if tree.dirty {
                Circle().fill(Theme.warning).frame(width: 8, height: 8)
                    .help("Uncommitted changes")
            }
            Spacer(minLength: 0)
            if hovered, !tree.isMain {
                HStack(spacing: 2) {
                    RowActionIcon(
                        symbol: "git-merge", help: "Merge back and remove", size: 12,
                        action: onMerge
                    )
                    RowActionIcon(
                        symbol: "trash-2", help: "Remove worktree", size: 12,
                        action: onRemove
                    )
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.Control.sm)
        .background(
            ListRowWash(hovered: hovered)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: onOpen)
        .help(tree.path)
    }
}

// MARK: - Git command catalog

/// One git command in the branch menu: a plain-language name over the
/// literal command. `%@` marks where prompted input lands.
struct GitCommandSpec {
    let title: String
    let command: String
    /// Prompt (title, message, placeholder) shown before running.
    var input: (title: String, message: String, placeholder: String)? = nil
    /// Destructive: typed into the terminal but NOT executed — the user's
    /// Return keypress is the confirmation.
    var typeOnly = false

    /// The command with `text` spliced in, escaped for shell double quotes.
    func filled(_ text: String) -> String {
        let escaped = text.strippingTerminalControls
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
        return command.replacingOccurrences(of: "%@", with: escaped)
    }
}

private let commitPrompt: (String, String, String) = (
    "Commit Message", "One line describing what this commit changes.", "what changed"
)

let gitCommandSections: [(title: String, commands: [GitCommandSpec])] = [
    ("Sync", [
        GitCommandSpec(title: "Pull", command: "git pull"),
        GitCommandSpec(title: "Push", command: "git push"),
        GitCommandSpec(title: "Fetch", command: "git fetch --all --prune"),
    ]),
    ("Commit", [
        GitCommandSpec(title: "Stage Everything", command: "git add -A"),
        GitCommandSpec(
            title: "Commit Staged Changes…",
            command: "git commit -m \"%@\"", input: commitPrompt
        ),
        GitCommandSpec(
            title: "Stage + Commit Everything…",
            command: "git add -A && git commit -m \"%@\"", input: commitPrompt
        ),
        GitCommandSpec(title: "Amend Last Commit", command: "git commit --amend --no-edit"),
    ]),
    ("Stash", [
        GitCommandSpec(title: "Stash Changes", command: "git stash push -u"),
        GitCommandSpec(title: "Restore Latest Stash", command: "git stash pop"),
        GitCommandSpec(title: "List Stashes", command: "git stash list"),
    ]),
    ("Undo", [
        GitCommandSpec(title: "Unstage Everything", command: "git reset"),
        GitCommandSpec(
            title: "Undo Last Commit, Keep Changes", command: "git reset --soft HEAD~1"
        ),
        GitCommandSpec(
            title: "Discard All Changes (typed, Return confirms)",
            command: "git restore .", typeOnly: true
        ),
        GitCommandSpec(
            title: "Delete Untracked Files (typed, Return confirms)",
            command: "git clean -fd", typeOnly: true
        ),
    ]),
    ("Inspect", [
        GitCommandSpec(title: "Status", command: "git status"),
        GitCommandSpec(title: "Recent Commits", command: "git log --oneline -15"),
        GitCommandSpec(title: "Unstaged Diff", command: "git diff"),
    ]),
]

extension GitInfo {
    /// The module's one-line status: changes, then the remote's side.
    var moduleStatus: String {
        guard isRepo else { return "" }
        var parts: [String] = []
        if !changes.isEmpty {
            parts.append("\(changes.count) change\(changes.count == 1 ? "" : "s")")
        }
        if ahead > 0 { parts.append("\(ahead) to push") }
        if behind > 0 { parts.append("\(behind) to pull") }
        if parts.isEmpty {
            parts.append(hasUpstream ? "Up to date" : "No remote yet")
        }
        return parts.joined(separator: " · ")
    }
}

/// A list row's hover fill: the chrome wash on a side panel's card, and
/// the menu's `accent` at the item radius inside a floating list (the bar
/// dropdown), where the rows are a menu's.
struct ListRowWash: View {
    let hovered: Bool
    @Environment(\.floatingList) private var floatingList

    var body: some View {
        RoundedRectangle(
            cornerRadius: floatingList ? Theme.Radius.item : Theme.Radius.md,
            style: .continuous
        )
        .fill(hovered ? (floatingList ? Theme.accent : Theme.rowHovered) : .clear)
    }
}
