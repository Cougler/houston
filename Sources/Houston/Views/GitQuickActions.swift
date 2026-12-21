import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// Git in words (2026-10-23). The same four actions in two homes: the
/// chat's "Commit everything now?" card after a turn that edited files
/// (`ChangesCard`), and the Branches module's rows (`GitPlainRows`).
/// Each row says what the action does and what it does NOT do ("nothing
/// leaves your Mac") so a user who doesn't speak git can act without
/// learning it. Runs through `GitActions`; results land inline.

/// The commit step: a suggested subject line to edit, Commit, and
/// Commit & Push when there's somewhere to push to.
struct CommitFlowView: View {
    let path: String
    /// What the change was asked for (the chat prompt) — seeds the
    /// suggested message.
    var hint: String? = nil
    var compact = false
    /// Called with whether a push followed.
    let onCommitted: (_ pushed: Bool) -> Void
    let onCancel: () -> Void

    @State private var message = ""
    @State private var suggesting = true
    @State private var busy = false
    @State private var error: String?
    @State private var hasRemote = false
    /// Read only, for the field's focus ring; nothing sets it.
    @FocusState private var messageFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A field: label 14 / 500, 8, the field box (a textarea:
            // padding 8 / 12, grows with its lines).
            Text("Commit message")
                .font(Theme.Fonts.bodyMedium)
                .foregroundStyle(Theme.foreground)
            TextField(suggesting ? "Suggesting…" : "What changed, in one line", text: $message, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.body)
                .lineLimit(1...3)
                .focused($messageFocused)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: Theme.Control.md)
                .fieldSurface(focused: messageFocused)
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)
            if let error {
                Text(error)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.textDanger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ButtonRow { stacked in
                HoustonButton(
                    title: busy ? "Committing…" : "Commit", variant: .primary,
                    enabled: canCommit, fullWidth: stacked
                ) { commit(push: false) }
                if hasRemote {
                    HoustonButton(
                        title: "Commit & Push", enabled: canCommit, fullWidth: stacked
                    ) { commit(push: true) }
                    .help("Commit, then send the commits to the remote (GitHub).")
                }
                HoustonButton(
                    title: "Cancel", variant: .ghost, enabled: !busy,
                    fullWidth: stacked, action: onCancel
                )
            }
            .padding(.top, 2)
            if !compact {
                Text("A commit saves a snapshot of the changed files in the project's history on this Mac. Push sends it to the remote.")
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: path) {
            let (suggestion, remote) = await Task.detached(priority: .userInitiated) {
                (await GitActions.suggestCommitMessage(in: path, hint: hint),
                 GitActions.hasRemote(in: path))
            }.value
            if message.isEmpty { message = suggestion }
            hasRemote = remote
            suggesting = false
        }
    }

    private var canCommit: Bool {
        !busy && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func commit(push: Bool) {
        let subject = message.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let committed = GitActions.commitAll(in: path, message: subject)
                guard committed.ok, push else { return committed }
                return GitActions.push(in: path)
            }.value
            busy = false
            if result.ok {
                onCommitted(push)
            } else {
                error = result.output.isEmpty ? "git failed without a message." : result.output
            }
        }
    }
}

/// Remembers a dismissed commit offer per project until its tree goes
/// clean, so the offer comes once per dirty streak, not after every
/// editing turn. A dismissal checks back every 20s (one `git status`,
/// off-main) and ends when the tree is clean.
@MainActor
enum ChangesCardGate {
    private(set) static var dismissed: Set<String> = []

    static func dismiss(_ path: String) {
        guard dismissed.insert(path).inserted else { return }
        Task {
            while dismissed.contains(path) {
                try? await Task.sleep(for: .seconds(20))
                let clean = await Task.detached(priority: .utility) {
                    GitActions.changedFiles(in: path).isEmpty
                }.value
                if clean { dismissed.remove(path) }
            }
        }
    }
}

/// The chat's offer after a turn that edited files: one quiet line, "3
/// files changed · Commit…" with a dismiss, then the commit step → "Push
/// to the remote?" → done. Dismisses itself on ✕ (for the rest of the
/// dirty streak, `ChangesCardGate`), on done, or on the next send.
struct ChangesCard: View {
    let path: String
    let harness: String
    let fileCount: Int
    var hint: String? = nil
    let onDismiss: () -> Void

    private enum Phase: Equatable { case ask, commit, pushOffer, pushing, releaseOffer, done(String) }
    @State private var phase: Phase = .ask
    @State private var error: String?

    var body: some View {
        if phase == .ask {
            // Offered once per dirty streak: dismissed, it stays away
            // until the tree goes clean (`ChangesCardGate`).
            if !ChangesCardGate.dismissed.contains(path) { askLine }
        } else {
            // A small card: 16 padding, radius lg.
            flow
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(radius: Theme.Radius.lg)
        }
    }

    /// The offer itself: one quiet line under the reply, not a card.
    private var askLine: some View {
        HStack(spacing: 6) {
            LucideIcon("git-branch", size: 12)
            Text("\(fileCount) file\(fileCount == 1 ? "" : "s") changed")
            Text("\u{00B7}")
            LinkButton(title: "Commit…", size: 12) {
                withAnimation(Theme.quick) { phase = .commit }
            }
            .help("Saves the changed files as one snapshot in the project's history. Nothing leaves your Mac until you push.")
            ControlIconButton(icon: "x", help: "Not now", bare: true) {
                ChangesCardGate.dismiss(path)
                onDismiss()
            }
            Spacer(minLength: 0)
        }
        .font(Theme.Fonts.secondary)
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var flow: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch phase {
            case .ask:
                EmptyView()
            case .commit:
                CommitFlowView(
                    path: path, hint: hint, compact: true,
                    onCommitted: { pushed in
                        if pushed {
                            afterPush("Committed and pushed.")
                        } else {
                            withAnimation(Theme.quick) { phase = .pushOffer }
                        }
                    },
                    onCancel: { withAnimation(Theme.quick) { phase = .ask } }
                )
            case .pushOffer:
                HStack(spacing: 8) {
                    LucideIcon("circle-check", size: 16).foregroundStyle(Theme.success)
                    Text("Committed. Push to the remote now?")
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.foreground)
                }
                Text("Push sends your commits to GitHub (or wherever the project's remote is) so other machines and people can get them.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(error)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textDanger)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    ApprovalButton(label: "Push", primary: true) { push() }
                    HoustonButton(title: "Later", variant: .ghost, action: onDismiss)
                }
            case .pushing:
                HStack(spacing: 8) {
                    ToolPulse()
                    Text("Pushing…").font(Theme.Fonts.body).foregroundStyle(Theme.mutedForeground)
                }
            case .releaseOffer:
                HStack(spacing: 8) {
                    LucideIcon("circle-check", size: 16).foregroundStyle(Theme.success)
                    Text("Pushed. Release a new version now?")
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.foreground)
                }
                Text("Builds, signs and publishes the app from what's on GitHub. It runs in a terminal so you can watch it.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(error)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textDanger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    ApprovalButton(label: "Release…", primary: true) { release() }
                    HoustonButton(title: "Not now", variant: .ghost, action: onDismiss)
                }
            case let .done(text):
                HStack(spacing: 8) {
                    LucideIcon("circle-check", size: 16).foregroundStyle(Theme.success)
                    Text(text).font(Theme.Fonts.bodyMedium).foregroundStyle(Theme.foreground)
                }
                .task {
                    try? await Task.sleep(for: .seconds(3))
                    onDismiss()
                }
            }
        }
    }

    private func push() {
        phase = .pushing
        error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { GitActions.push(in: path) }.value
            withAnimation(Theme.quick) {
                if result.ok {
                    afterPush("Pushed.")
                } else {
                    error = result.output
                    phase = .pushOffer
                }
            }
        }
    }
}

extension ChangesCard {
    /// Pushed: a project that releases from this branch gets the offer,
    /// anything else is done.
    fileprivate func afterPush(_ done: String) {
        let path = path
        Task {
            let offer = await Task.detached { ReleasePrompt.applies(to: path) }.value
            withAnimation(Theme.quick) {
                phase = offer ? .releaseOffer : .done(done)
            }
        }
    }

    fileprivate func release() {
        let path = path
        Task {
            let problem = await ReleasePrompt.ask(in: path, afterPush: false) { command in
                NotificationCenter.default.post(
                    name: .houstonRunInProjectTerminal, object: nil,
                    userInfo: ["path": path, "command": command]
                )
            }
            if let problem { error = problem } else { onDismiss() }
        }
    }
}

/// "Release a new version?" — the version alert, then the project's
/// `scripts/release.sh` in a terminal. Offered after a push lands on the
/// default branch of a project that has the script.
@MainActor
enum ReleasePrompt {
    /// Spawns git: call off the main thread.
    nonisolated static func applies(to path: String) -> Bool {
        guard ShipKind.detect(path) == .release,
              let branch = GitActions.currentBranch(in: path) else { return false }
        return branch == (GitActions.defaultBranch(in: path) ?? "main")
    }

    /// nil when it ran or the user cancelled; else what was wrong.
    static func ask(
        in repo: String, afterPush: Bool, run: @escaping (String) -> Void
    ) async -> String? {
        let next = await Task.detached { GitActions.nextReleaseVersion(in: repo) }.value
        let alert = NSAlert()
        alert.messageText = afterPush ? "Pushed. Release a new version?" : "Release a new version"
        alert.informativeText = "Builds, signs and notarizes the app, publishes the GitHub release and updates the site. It runs in a terminal so you can watch it."
        let field = NSTextField(string: next)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Release")
        alert.addButton(withTitle: afterPush ? "Not now" : "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let version = field.stringValue.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "v"))
        guard version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else {
            return "A version looks like 1.2.3."
        }
        run("scripts/release.sh " + version)
        return nil
    }
}

/// The Branches module's plain-language rows: what needs doing (changes
/// to commit, commits to push or pull, a branch to merge) and one button
/// each, with a line on what the action does.
struct GitPlainRows: View {
    let path: String
    let info: GitInfo
    /// The checked-out branch this row stands for.
    let item: BranchListItem
    let onChanged: () -> Void
    /// The row's body: the branch's history.
    var onOpen: () -> Void = {}

    @State private var committing = false
    @State private var busy: String?
    @State private var notice: (text: String, isError: Bool)?
    @State private var defaultBranch: String?
    @State private var hovered = false

    private var onDefault: Bool {
        defaultBranch == nil || info.branchLabel == defaultBranch
    }

    /// The one next step, if any: commit, then push, then pull, then
    /// merge back into the default branch.
    private var next: (title: String, key: String, run: () -> Void)? {
        if !info.changes.isEmpty {
            return ("Commit", "commit", { committing = true })
        }
        if info.ahead > 0 || (!info.hasUpstream && !info.commits.isEmpty) {
            return ("Push", "push", { run("push", { GitActions.push(in: path) }, success: "Pushed.") })
        }
        if info.behind > 0 {
            return ("Pull", "pull", { run("pull", { GitActions.pull(in: path) }, success: "Pulled.") })
        }
        if let target = defaultBranch, !onDefault {
            return ("Merge", "merge", { merge(into: target) })
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The branch, as a settings row: glyph, name (14 / 500) over
            // its state (14 muted), the next step's button at the end.
            // Padding 12 / 16, at least 56 tall.
            HStack(alignment: .center, spacing: 12) {
                BranchGlyph(item: item)
                    .frame(width: 16, height: 16)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(item.name)
                            .font(Theme.Fonts.bodyMedium)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        CheckedOutDot()
                    }
                    Text(info.moduleStatus)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
                Spacer(minLength: 16)
                if let next, !committing {
                    HoustonButton(
                        title: busy == next.key ? "…" : next.title,
                        variant: next.key == "commit" ? .primary : .secondary,
                        size: .sm,
                        enabled: busy == nil, action: next.run
                    )
                    .help(help(for: next.key))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 56)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(hovered ? Theme.rowHovered : .clear)
            )
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onTapGesture(perform: onOpen)
            if committing {
                CommitFlowView(
                    path: path,
                    onCommitted: { pushed in
                        committing = false
                        show(pushed ? "Committed and pushed." : "Committed.", error: false)
                        onChanged()
                    },
                    onCancel: { committing = false }
                )
                .padding(12)
                .mutedSurface()
            }
            if let notice {
                // The alert shape (`InlineNotice`'s), written out because
                // this text stays selectable: a git error is copied.
                let tone = notice.isError ? Theme.destructive : Theme.success
                HStack(alignment: .top, spacing: 12) {
                    LucideIcon(notice.isError ? "circle-x" : "circle-check", size: 16)
                        .foregroundStyle(tone)
                        .padding(.top, 2)
                    Text(notice.text)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.foreground)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(radius: Theme.Radius.lg, flat: true)
                .accentBar(tone, radius: Theme.Radius.lg)
            }
        }
        .task(id: path) {
            defaultBranch = await Task.detached(priority: .utility) {
                GitActions.defaultBranch(in: path)
            }.value
        }
    }

    private func help(for key: String) -> String {
        switch key {
        case "commit": "Save these changes to the project's history. Nothing leaves your Mac."
        case "push": "Send your commits to the remote."
        case "pull": "Bring in what others pushed."
        default: "Add this branch's commits to \(defaultBranch ?? "the default branch"). Nothing is pushed."
        }
    }

    private func show(_ text: String, error: Bool) {
        notice = (text, error)
        guard !error else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice?.text == text { notice = nil }
        }
    }

    private func run(_ key: String, _ work: @escaping @Sendable () -> GitActions.Outcome, success: String) {
        busy = key
        notice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated, operation: work).value
            busy = nil
            show(result.ok ? success : (result.output.isEmpty ? "git failed." : result.output), error: !result.ok)
            onChanged()
        }
    }

    private func merge(into target: String) {
        busy = "merge"
        notice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                GitActions.mergeIntoDefault(in: path)
            }.value
            busy = nil
            switch result {
            case let .merged(into):
                show("Merged into \(into). Push \(into) from its checkout when you want it on the remote.", error: false)
            case let .conflicts(with):
                show("\(info.branchLabel) conflicts with \(with). Nothing was changed; resolve it in a terminal or ask an agent.", error: true)
            case let .failed(message):
                show(message, error: true)
            }
            onChanged()
        }
    }
}
