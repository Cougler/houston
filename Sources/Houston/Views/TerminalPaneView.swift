import HoustonChatUI
import HoustonChatEngine
import AppKit
import GhosttyKit
import GhosttyTerminal
import SwiftUI





/// Hosts a project's pane tree inside SwiftUI without owning its lifetime.
///
/// `makeNSView` returns the manager's shared container. `updateNSView` asks
/// the manager to mount whichever project's tree should currently be visible.
/// Because terminal views are retained by their panes and arranged by the
/// manager's split trees, SwiftUI re-renders and selection changes just
/// re-parent existing surfaces instead of tearing down PTYs.
struct TerminalHostView: NSViewRepresentable {
    let path: String?
    /// Which of the project's tabs to show; nil is its first.
    var tabID: UUID?

    func makeNSView(context: Context) -> NSView {
        // Shared, manager-owned — see TerminalSessionManager.paneContainer for
        // why this must not be created per-render.
        TerminalSessionManager.shared.paneContainer
    }

    func updateNSView(_ container: NSView, context: Context) {
        TerminalSessionManager.shared.mountRoot(for: path, tab: tabID, in: container)
    }
}
