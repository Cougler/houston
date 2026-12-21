import HoustonChatUI
import HoustonChatEngine
import Combine
import Foundation

/// Which chats are busy, as the sidebar and the workspace chips draw it
/// (2026-12-19). The root window used to observe the whole
/// `ChatSessionHub` for this, so every `activityTick` bump (turn start,
/// turn end, settle, each `background_tasks_changed`) and every
/// `sessions` / `drafts` mutation (prewarm, the sweeps) re-ran the entire
/// root body, right in the transaction that should only show the user's
/// bubble or swap in the finished transcript. This store follows the hub
/// and publishes only when the busy SETS change, which is about twice per
/// turn.
@MainActor
final class ChatActivity: ObservableObject {
    static let shared = ChatActivity()

    /// Session files whose chat is working or settling.
    @Published private(set) var busyFiles: Set<String> = []
    /// Projects with at least one busy chat.
    @Published private(set) var busyProjects: Set<String> = []

    private var subscription: AnyCancellable?
    private var scheduled = false

    private init() {
        recompute()
        // objectWillChange fires BEFORE the hub's value changes, so the
        // read hops one main-queue turn; a burst of hub publishes in one
        // runloop collapses into a single recompute.
        // The hub is main-actor bound, so its publishes arrive on main.
        subscription = ChatSessionHub.shared.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.scheduled else { return }
                self.scheduled = true
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.scheduled = false
                        self.recompute()
                    }
                }
            }
        }
    }

    private func recompute() {
        var files: Set<String> = []
        var projects: Set<String> = []
        for (file, session) in ChatSessionHub.shared.sessions where session.phase != .idle {
            files.insert(file)
            projects.insert(session.projectPath)
        }
        if files != busyFiles { busyFiles = files }
        if projects != busyProjects { busyProjects = projects }
    }
}
