import AppKit
import GhosttyTheme
import SwiftUI

/// What the sidebar can have selected.
///
/// A plain `String?` selection was ambiguous: a server row's id is also a
/// `String`, so selecting a server once set the selection to `"<pid>:<port>"`
/// and Houston tried to open a shell in a directory of that name. Modelling the
/// two kinds of row as distinct cases makes that unrepresentable.
enum SidebarSelection: Hashable {
    /// A project directory — hosts a terminal (the project's first tab).
    case project(String)
    /// An extra terminal tab of a project, shown nested under its row.
    case shell(path: String, tab: UUID)

    var projectPath: String? {
        switch self {
        case let .project(path): path
        case let .shell(path, _): path
        }
    }

    /// The specific tab to display; nil means the project's first.
    var tabID: UUID? {
        if case let .shell(_, tab) = self { return tab }
        return nil
    }
}

/// What the right sheet can show — Skills, the notification feed, or a
/// dev server (by `DevServer.id`). One sheet, so the panels are exclusive
/// by construction. (Reminders open in the titlebar flyout.)
enum RightPanel: Equatable {
    // No git (2026-09-29): git lives in the Branches workspace module.
    case skills
    /// The server list — clicking a row pushes to that server's page.
    case servers
    case server(String)
    /// A project's capsule shelf — its sealed chats. `focus` (a capsule
    /// id) lands straight in that capsule's transcript view.
    case capsules(project: String)
    /// A project's chat list — the layout's chat navigator (2026-09-20):
    /// clicking a project in the sidebar opens its chats HERE, not nested
    /// under the project row. The sidebar carries projects; this carries
    /// their conversations.
    case chats(project: String)
    /// An inline chat thread hanging off one reply paragraph — the
    /// target is self-contained (project, file, harness, anchor), so the
    /// panel works even if the chat behind it navigates away.
    case chatThread(ChatThreadTarget)
    /// A project's Inbox automation policy (phase 3, 2026-11-04).
    case inboxPolicy(project: String)
}

/// The project panel's segmented pages — Chat / Terminal / Server
/// (2026-09-20 design: one panel per project, three views of it).
/// Which terminal row the rename card is editing.
struct RenameTarget: Equatable {
    let path: String
    let tabID: UUID
}

/// Houston's desktop window, laid out to the Figma design: a white sidebar
/// (Active / Servers / Shells / Projects, "Open Folder…" footer) beside a
/// white detail pane with a title header and the terminal.
///
/// Deliberately **not** `NavigationSplitView`: that owns the title bar, forces
/// `.toolbar` for actions, and dictates row metrics through `List`. Here the
/// window is `fullSizeContentView` with a hidden title, the split is hand
/// drawn, and the sidebar is `NSTableView`-backed — so every control is placed
/// by us, while keyboard navigation and accessibility stay native.
struct MainWindowView: View {
    @StateObject private var store = ActiveSessionStore()
    // Shared, not @StateObject-owned: the menubar popover renders the same
    // servers / share / relay state, and the proxy and relay tunnels must
    // exist exactly once.
    @ObservedObject private var servers = DevServerStore.shared
    @ObservedObject private var share = ShareProxyStore.shared
    @ObservedObject private var relay = RelayTunnelStore.shared
    @StateObject private var git = GitStatusStore()
    @ObservedObject private var branchPulls = BranchPullStore.shared
    @StateObject private var workHistory = WorkHistoryStore()
    /// The History page has the main area (sidebar ▸ History). Any
    /// navigation elsewhere puts it away.
    @State private var showHistory = false
    /// The branch whose history page is up (a sidebar branch row).
    @State private var branchHistory: BranchRef?
    /// Projects whose "N merged" fold is open.
    @State private var expandedMerged: Set<String> = []

    private var historyShowing: Bool { showHistory || branchHistory != nil }

    /// The embedded iOS Simulator column, right of the modules.
    @State private var simulatorOpen = UserDefaults.standard.bool(forKey: "simulatorOpen")
    /// The simulator panel's width, dragged from its left edge.
    @State private var simulatorWidth: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: "simulatorWidth")
        return saved > 0 ? saved : 320
    }()
    @State private var simulatorDragStart: CGFloat?
    private var simulatorShowing: Bool { simulatorOpen && !historyShowing }

    private func setSimulator(_ open: Bool) {
        withAnimation(sheetSpring) { simulatorOpen = open }
        UserDefaults.standard.set(open, forKey: "simulatorOpen")
    }

    private func closeHistory() {
        showHistory = false
        branchHistory = nil
    }

    private func toggleHistory() {
        if branchHistory != nil {
            branchHistory = nil
            showHistory = true
        } else {
            showHistory.toggle()
        }
    }
    @StateObject private var statusFeed = StatusLineStore()
    @ObservedObject private var mcp = MCPStatusStore.shared
    /// The project whose MCP servers dialog is open.
    @State private var mcpDialogPath: String?
    /// The Connections dialog: the project for its terminal sign-ins, and
    /// the service that prompted it.
    @State private var connectionsRequest: ConnectionsRequest?
    @ObservedObject private var terminals = TerminalSessionManager.shared
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var installer = UpdateInstaller.shared
    @ObservedObject private var notify = NotifyStore.shared
    // Re-renders chat-row badges on session phase changes (activityTick).
    @ObservedObject private var chatHub = ChatSessionHub.shared
    @ObservedObject private var providerAuth = ProviderAuthStore.shared
    @StateObject private var tracked = TrackedStore()
    @ObservedObject private var feed = EventFeed.shared
    @State private var selection: SidebarSelection?
    /// What the right sheet shows. One sheet, four contents — Git, Skills,
    /// Tracked, and the notification feed are mutually exclusive by type.
    @State private var rightPanel: RightPanel?
    /// Docked: the sheet joins the layout and pushes the detail column.
    /// Floating: it overlays the content. Seeded from the last pin choice
    /// (settings.json) so a sheet opens the way the user last left one.
    @State private var rightPanelDocked = HoustonSettings.read().rightPanelDocked
    /// The thread sheet's width — nil until the user drags its edge, in
    /// which case it opens at half the window (2026-09-25: a thread is a
    /// second conversation, not a side note, so it gets real room).
    @State private var threadSheetWidth: CGFloat?
    @State private var threadDragStart: CGFloat?
    /// Window content width, recorded by the sheet layer's GeometryReader
    /// — the thread sheet's default width and drag clamp derive from it.
    @State private var windowContentWidth: CGFloat = 0
    /// Side-panel modules parked in the top bar while a thread is open
    /// (the thread takes the panel's room); restored when it closes.
    @State private var stashedWorkspaceItems: Set<WorkspaceItem>?
    /// The project (chats) panel doesn't pin/unpin — it docks always and
    /// COLLAPSES instead (2026-09-22): tucked off the right edge with a
    /// small handle to bring it back.
    @State private var chatsPanelCollapsed = HoustonSettings.read().chatsPanelCollapsed
    /// A server card floated beside the workspace sub-sidebar's row.
    @State private var subServerFlyoutID: String? = nil
    /// The top-bar chip whose dropdown is open (nil = none).
    @State private var barDropdown: WorkspaceItem? = nil
    /// The top bar's switch shows one segment per terminal (pointer on it).
    @State private var terminalsExpanded = false
    @State private var terminalsHoverTask: Task<Void, Never>?
    /// Sidebar popovers (2026-09-22): Reminders and Servers open beside
    /// their openers instead of in the right sheet.
    @State private var remindersPopoverShown = false
    @State private var serversPopoverShown = false
    /// The server page pushed inside the servers popover (nil = list).
    @State private var popoverServerID: String? = nil
    /// The centered capsule dialog (transcript + fragment selection).
    /// Clicking a capsule anywhere opens this; the right sheet only ever
    /// shows the shelf.
    @State private var capsuleDialog: ChatCapsule?
    /// Whether the dialog fronts the "Introducing Capsules" explainer —
    /// the persisted flag is read ONCE per open here, never in the
    /// dialog's init (which re-runs on every body evaluation).
    @State private var capsuleDialogIntro = false
    /// Projects whose archived chats are expanded in the sidebar — the
    /// only surface archived chats appear on (the transcript view has no
    /// list anymore).
    @State private var archivedShown: Set<String> = []
    /// The detail pane shows a project's chat archive instead of the
    /// terminal — independent of the selection, so opening a chat never
    /// disturbs which terminal is live. Clears on any selection change.
    struct ChatTarget: Hashable {
        var path: String
        var sessionFile: String?
    }
    @State private var chatTarget: ChatTarget?
    /// Chats recently on screen, newest first, kept mounted (hidden)
    /// beside the current one. Only chats with a file: a new-chat page
    /// is cheap to build and holds no transcript.
    @State private var keptChats: [ChatTarget] = []
    private static let keptChatLimit = 3

    private func mountedChats(_ current: ChatTarget) -> [ChatTarget] {
        keptChats.filter { $0 != current } + [current]
    }
    /// The document open as the workspace's surface (2026-10-20) — a
    /// `.md` path from the project's `docs/` or the global folder. A
    /// third surface beside chat and terminal; opening a chat or leaving
    /// the project clears it.
    @State private var docTarget: String?
    @StateObject private var documents = DocumentStore.shared
    @StateObject private var inbox = GitHubInboxStore.shared
    @ObservedObject private var triageStore = InboxTriageStore.shared
    /// The GitHub issue / pull request open as the workspace surface
    /// (2026-11-04) — the Inbox module's page, beside chat, terminal
    /// and documents. Exclusive with `docTarget`.
    struct InboxTarget: Hashable {
        var path: String
        var number: Int
    }
    @State private var inboxTarget: InboxTarget?
    /// Within a project's workspace (chatTarget set): whether the detail
    /// surface shows the selected TERMINAL instead of the chat. The top
    /// bar and side panel stay either way — chat and terminal are two
    /// surfaces of one workspace.
    @State private var detailShowsTerminal = false
    /// The project panel's active page — reset to Chat on every project
    /// click (that's the click's intent); Terminal/Server are one tap away.
    /// The project panel's pushed page: a server id when its page is
    /// drilled into (the mock's chevron row), nil for the chat list.
    /// Everything project-scoped lives INSIDE the panel as a push
    /// (2026-09-21) — the old Chat/Terminal/Server segment bar is gone.
    @State private var projectPanelServer: String?
    /// Extra pages of chats the side panel's CHATS section has revealed —
    /// each "Show more" adds one page of ten. Resets whenever the
    /// workspace leaves the project, so coming back starts at ten again.
    @State private var chatsPagesRevealed = 0
    /// An image/file drag is over the window while a chat surface shows
    /// — the chat area wears the "Drop image anywhere" field.
    @State private var imageDropTargeted = false
    @StateObject private var chatIndex = ChatIndexStore.shared
    @StateObject private var chatTitler = ChatTitler.shared
    @StateObject private var chatMeta = ChatMetaStore.shared
    @StateObject private var capsuleStore = CapsuleStore.shared
    /// Last panel shown — what the sheet renders while sliding closed.
    @State private var lastRightPanel: RightPanel?
    /// Agent the header's split button launches; the chevron menu changes it.
    @State private var launchAgent: CodingAgent = .claude
    @State private var skills: [Skill] = []
    /// Uninstalled harness the user picked — drives the install prompt.
    @State private var pendingInstall: CodingAgent?
    /// The harness selector's popped menu, for its active chrome.
    @State private var agentMenuOpen = false
    @State private var agentMenuBox = MenuAnchorBox()
    /// Mirror of the settings file, for the footer gear's checkmarks.
    @State private var settings = HoustonSettings.read()
    /// Whether Houston's feed script is Claude's configured statusline.
    @State private var statusFeedInstalled = StatusLineFeed.state == .houston
    /// Consent dialog for taking over the Claude statusline.
    @State private var showStatusPrompt = false
    /// The searchable terminal-theme popover, opened from the footer gear.
    @State private var showThemePicker = false
    @State private var showChatColors = false
    @StateObject private var chatStyle = ChatStyleStore.shared
    /// The terminal row being renamed inline in the sidebar; nil = none.
    @State private var renameTarget: RenameTarget?
    /// Whether Houston's hooks feed notifications (mirrors settings.json).
    @State private var notifyInstalled = NotifyFeed.isInstalled
    /// Consent dialog for installing the notification hooks.
    @State private var showNotifyPrompt = false
    /// Hooks are on but macOS has Houston's notifications switched off —
    /// the only fix is System Settings, so this alert offers the pane.
    @State private var showNotifyDenied = false
    /// The automatic offers fire at most once per launch each.
    @State private var statusPromptOffered = false
    @State private var notifyPromptOffered = false
    /// The notify offer was due while the status-bar alert was up; SwiftUI
    /// shows one alert at a time, so it waits for that one to close.
    @State private var notifyPromptQueued = false
    /// First-launch onboarding: a full-window takeover on the empty-state
    /// sky (sidebar hidden underneath), until dismissed once.
    @State private var showOnboarding = !HoustonSettings.read().onboardingSeen
    /// While the onboarding takeover is up, the sidebar isn't laid out at
    /// all: the detail column spans the window, putting the empty state's
    /// solar system at the same window center the onboarding's occupies.
    /// Dismissal fades the overlay onto that aligned system, then slides
    /// the sidebar in, gliding the system to the detail center with no jump.
    @State private var sidebarRevealed = HoustonSettings.read().onboardingSeen
    /// Sidebar collapsed to the three-icon rail, persisted in settings.
    @State private var sidebarCollapsed = HoustonSettings.read().sidebarCollapsed
    /// The rail section whose popover is open, while collapsed.
    @State private var railPopover: RailSection?
    /// The "Other projects" menu is out: beside the rail's Projects
    /// flyout when collapsed, beside the sidebar row when expanded.
    @State private var railOtherProjectsShown = false
    /// The sidebar's "Other projects" row, for placing that menu.
    @State private var otherProjectsAnchor = PullHoverAnchor()
    /// Where the expanded sidebar's menu sits (top edge, window space).
    @State private var otherProjectsFlyoutY: CGFloat = 0
    /// The project drag's floating label; observed only by the ghost,
    /// so pointer moves never re-render this view.
    @State private var projectDrag = ProjectDragModel()
    /// The zone a project drag is over: true = pinned, false = other.
    @State private var pinDropTarget: Bool?
    /// Where a dragged project would land among the pinned ones (an index
    /// into `starredOrder`); the list opens a dotted slot there.
    @State private var pinSlot: Int?
    /// The pinned project being dragged. It leaves the flow: its own row
    /// becomes the dotted slot and travels with the pointer's position.
    @State private var draggedPin: String?
    @State private var projectsHeaderAnchor = PullHoverAnchor()
    /// The rail row under the pointer — drives the INSTANT tooltip beside
    /// the rail (`railTipLayer`; the system `.help` delay made icon-only
    /// buttons feel unlabeled). Rendered in the root overlay because the
    /// rail column itself is clipped to its 52pt width.
    @State private var railTip: RailTipItem?

    /// Clearance for the traffic lights, which float over the sidebar now that
    /// the title bar is transparent and full-size.
    private let trafficLightInset: CGFloat = 48
    /// The titlebar strip cover: an opaque plate in the app-background color
    /// under the traffic lights + collapse/gear/bell cluster, drawn over the
    /// full-height sidebar. Its rounded bottom-trailing corner is what cuts
    /// the "wraps around the traffic lights" notch into the panel.
    private var stripCoverHeight: CGFloat { trafficLightInset - 16 }
    /// Past the button cluster (ends at x≈152) with breathing room before
    /// the corner; the 180pt sidebar minimum keeps the panel poking out.
    private let stripCoverWidth: CGFloat = 166
    /// The inset that keeps both columns' content clear of the titlebar
    /// plate. The panels themselves run full height behind it.
    private var sidebarTuckTop: CGFloat { stripCoverHeight - 1 }

    @Environment(\.colorScheme) private var systemScheme

    /// The window's one full-bleed surface (2026-09-14): the content area
    /// has no frame or border — the root background IS whatever the detail
    /// shows (chat's panel fill, the terminal theme's background, the empty
    /// state's sky) and the sidebar floats over it as a rounded panel.
    /// A terminal (not chat, not the empty state) fills the detail pane.
    /// In this mode the sidebar and the page around the terminal card are
    /// one seamless surface — flat `sidebarFill`, no glass, no border.
    private var inTerminalView: Bool {
        guard chatTarget == nil, let path = selection?.projectPath else { return false }
        return terminals.hasPane(for: path)
    }

    /// Everything right of the sidebar: the detail column, the workspace
    /// panel, and the right sheet's width reservation.
    private var contentArea: some View {
        HStack(spacing: 0) {
            detailColumn
                // minWidth 0 + clip: the column yields before it can
                // push the sidebar and sheet off the window's edges.
                .frame(minWidth: 0, maxWidth: .infinity)
                // Clipped to the column, except the top bar's band,
                // which may run on over the module cards' column (the
                // cards start below it).
                .clipShape(BarOverhangClip(
                    overhang: barOverhang, band: Self.topBarSlot + 6
                ))
            // The project workspace panel (2026-09-23): a floating
            // rounded canvas on the right holding whichever workspace
            // items were placed in it. No items — no panel. ALWAYS
            // mounted, width animated to zero when closed (whole pixels
            // per frame): an animated `if` insertion interpolates the
            // HStack through fractional layouts, and the card's rows
            // re-render mid-slide (chatIndex refresh, snippets, titler)
            // — the same baked-subpixel blur the right sheet had.
            workspacePanelColumn(historyShowing ? nil : chatTarget?.path)
            // The simulator, after the modules (2026-12-16). Same
            // always-mounted, whole-pixel width animation; the panel's
            // content mounts only while open, so a closed panel holds
            // no screen connection's view.
            simulatorColumn
            // Reserve the sheet's width in the layout. The sheet itself
            // always draws in the overlay flush with the right edge, so
            // pin/unpin animates nothing but this width (and the scrim) —
            // no re-parenting, no jump. The project sidebar reserves even
            // unpinned: chat content centers between the two sidebars.
            // Whole pixels per frame, same rule as the sheet's slide: a
            // fractional reservation makes the centered chat column
            // fractional mid-slide, and text streaming in right then
            // bakes the subpixel phase (soft on a 1x display).
            Color.clear
                .modifier(WholePixelWidth(width: rightPanelReservedWidth))
        }
    }

    private var chromeBackground: Color {
        // A terminal on screen paints the WHOLE content area in its
        // theme's background (2026-09-27): no card, no window — the
        // terminal is the surface, and the top bar, panels and status bar
        // float on it.
        if terminalSurfaceShowing {
            return TerminalSessionManager.themeBackgroundColor(named: settings.terminalTheme)
        }
        // Chat mode's chrome matches the chat page, which matches the
        // empty state (2026-09-21) — one content surface everywhere.
        return Theme.emptyStateBackground
    }

    /// A terminal is the visible surface: a plain terminal selection
    /// (no workspace), or the workspace showing its project's terminal.
    private var terminalSurfaceShowing: Bool {
        guard !historyShowing else { return false }
        guard let path = selection?.projectPath, terminals.hasPane(for: path) else {
            return false
        }
        if let chatTarget {
            return detailShowsTerminal && chatTarget.path == path
        }
        return true
    }

    /// Whether that surface is dark — the fixed collapse toggle sits on it
    /// (not on the sidebar panel), so its glyph flips appearance with it.
    /// Chrome surfaces track the appearance; a terminal surface reads its
    /// theme's actual background instead.
    private var chromeIsDark: Bool {
        if terminalSurfaceShowing {
            return TerminalSessionManager.themeBackgroundIsDark(
                named: settings.terminalTheme, darkAppearance: systemScheme == .dark
            )
        }
        return systemScheme == .dark
    }

    /// Sidebar width, dragged by the divider below.
    // Restored from settings; the literal bounds mirror `sidebarRange`,
    // which isn't available in a property initializer.
    // Rounded for the same reason as `rightSheetWidth`: fractional
    // widths land text on half pixels and it renders soft.
    @State private var sidebarWidth: CGFloat =
        min(max(CGFloat(HoustonSettings.read().sidebarWidth), 180), 420)
            .rounded()
    private let sidebarRange: ClosedRange<CGFloat> = 180...420
    /// Width when the divider drag began — translation is cumulative from the
    /// gesture's start, so it must be applied to the start width, not the
    /// live one.
    @State private var sidebarDragStart: CGFloat?
    /// The terminal region's frame in root coordinates — where the floating
    /// panels live. The outside-click scrim covers everything around it.
    /// Pointer over the divider's grip — lights the faint stroke that tells
    /// the user there's something to grab.
    @State private var dividerHovered = false
    /// Right sheet width, dragged by its leading edge; bounds mirror
    /// `rightSheetRange` (unavailable in a property initializer).
    /// Fixed width (2026-09-21): the sheet is not resizable — one less
    /// source of geometry drift, and the panel's layout is designed for
    /// exactly this width.
    private let rightSheetWidth: CGFloat = 292

    var body: some View {
        // Plain HStack, not `HSplitView`: NSSplitView-backed `HSplitView`
        // computed a *fitting* height instead of filling its parent, so the
        // whole UI collapsed into a band floating in dead space. A hand-drawn
        // divider is also the point — we own the layout.
        HStack(spacing: 0) {
            // ONE slot whose width animates, clipping whichever column is
            // in it (2026-12-04). The columns keep their full width and
            // cross-fade inside. Framing each branch on its own left the
            // outgoing sidebar fading at FULL width under the content
            // sliding over it — wherever the detail doesn't paint (the
            // chat's header zone) it showed through as a bar at the top.
            // Fixed-width columns also mean the table isn't re-laid out
            // on every frame of the slide.
            ZStack(alignment: .topLeading) {
                if sidebarCollapsed {
                    railColumn.frame(width: railWidth)
                } else {
                    sidebarColumn.frame(width: sidebarWidth)
                }
            }
            .frame(
                width: sidebarRevealed
                    ? (sidebarCollapsed ? railWidth : sidebarWidth) : 0,
                alignment: .leading
            )
            .clipped()
            // One divider for both states, outside the branch so its view —
            // and any drag mid-flight through a collapse/expand — survives
            // the swap.
            splitDivider
                .opacity(sidebarRevealed ? 1 : 0)
            contentArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chromeBackground)
        // The collapse toggle shares the rail-flyout slot — one more root
        // modifier tips the type-checker (see shortcutListeners).
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                collapseToggleLayer
                railFlyoutLayer
                railTipLayer
            }
        }
        .overlay(alignment: .bottomLeading) { themePickerLayer }
        .overlay(alignment: .topLeading) { chatColorsLayer }
        .overlay(alignment: .topTrailing) { rightSheetLayer }
        // One overlay link, contents extracted — inline closures here push
        // the root body past the type-checker's limit.
        .overlay { modalLayer }
        // Window-wide image drop: an image or file dragged ANYWHERE over
        // the window (sidebar, panel, sky, the composer's own text) lands
        // in the visible chat's composer. A delegate, not a closure — the
        // root body is at the type-checker's limit, and the delegate also
        // gates on the drag's flavor so text drags never light the field.
        .onDrop(of: [.image, .fileURL], delegate: WindowImageDropDelegate(
            targeted: $imageDropTargeted, accepts: { chatTarget != nil },
            reveal: revealChatForDrop
        ))
        .overlayPreferenceValue(SidebarFlyoutAnchorKey.self, sidebarFlyoutsResolved)
        // The titlebar region is a safe area, so without this the whole
        // layout starts ~30pt down: the split divider stopped short of the
        // top and every sidebar section sat lower than designed. Ignoring it
        // runs the sidebar (and divider) to y=0 with the traffic lights
        // floating over the sidebar, as in the design.
        .ignoresSafeArea()
        .onAppear {
            store.start()
            // Which AI tools are on this Mac, so a pick can say "install" first.
            ConnectionStore.shared.probeInstalled()
            servers.start()
            share.start()
            git.start()
            git.watchRows(gitWatchSet)
            branchPulls.watch(store.pinnedProjects)
            statusFeed.start()
            notify.start()
            tracked.start()
            triageStore.start()
            terminals.startAgentPolling()
            terminals.detectInstalledAgents()
            chatIndex.refreshAll(store.pinnedProjects)
            // Ship the mission skills: copy any that are missing into
            // ~/.claude/skills so Start Mission / Handoff / End Mission work
            // on a machine that never had them.
            Task.detached(priority: .utility) { HoustonSkills.installMissing() }
            if let path = ProcessInfo.processInfo.environment["HOUSTON_TEST_PANE"] {
                Task { @MainActor in select(.project(path)) }
            }
        }
        .onChange(of: ownedSessions.map(\.cwd)) { _, _ in pruneSelectionIfStale() }
        // Every dev-server tick re-feeds the share proxy's Host-header routes
        // and the set of `<project>.local` names advertised over Bonjour.
        .onChange(of: servers.devServers) { _, list in
            share.update(servers: list)
            relay.update(servers: list)
        }
        .onChange(of: gitWatchSet) { _, set in git.watchRows(set) }
        // Commit watch for the bell's feed: HEAD moving on the watched
        // project's branch becomes a "Committed"/"New commits" event.
        .onChange(of: git.info) { _, info in
            feed.noteGit(path: git.path, info: info)
        }
        // A project's last terminal closing (✕, ⇧⌘W, ctrl-D) lands on the
        // solar-system empty state, not a dead detail page — unless the
        // workspace was showing that terminal as its surface, in which
        // case the chat underneath comes back (the selection still goes
        // nil; the nil rule below keeps the workspace).
        .onChange(of: terminalPaths) { _, paths in
            if case let .project(path) = selection, !paths.contains(path),
               !terminals.hasPane(for: path) {
                if chatTarget?.path == path { detailShowsTerminal = false }
                selection = nil
            }
        }
        .onChange(of: selection) { _, newValue in
            // Picking a sidebar row means "show me that terminal" — chat
            // mode never follows the selection. EXCEPT a terminal in the
            // workspace's own project: that swaps the surface under the
            // top bar + side panel (`select` set detailShowsTerminal),
            // so the workspace must survive here or the rule in `select`
            // is dead on arrival. A NIL selection never leaves the
            // workspace either: it only ever means "the terminal closed"
            // (the two close paths are its sole writers), and closing the
            // terminal you opened from a chat returns you to that chat.
            if let path = newValue?.projectPath, path != chatTarget?.path {
                chatTarget = nil
                docTarget = nil
                inboxTarget = nil
            }
            if let path = newValue?.projectPath { chatIndex.refresh(path) }
            // Navigation does NOT dismiss the sheet (docked or floating) —
            // its content follows the selection instead (git already
            // watches it; skills reload here). Dismissal is dead-chrome
            // clicks and the ✕ only.
            if rightPanel == .skills, let path = newValue?.projectPath {
                skills = SkillsCatalog.load(projectPath: path)
            }
            terminals.activeProjectPath = newValue?.projectPath
            terminals.activeTabID = newValue?.tabID
            git.watch(chatTarget?.path ?? newValue?.projectPath)
            notify.markSeen(projectPath: newValue?.projectPath)
        }
        // Coming back to Houston with a flagged project on screen spends its
        // attention; a banner click routes to the project it came from.
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            notify.markSeen(projectPath: selection?.projectPath)
            // Coming back from another app lands you typing in the selected
            // terminal, no click needed. A text field mid-edit (rename, task
            // input) keeps focus — only "nowhere useful" is redirected;
            // focusTerminal itself already stays put when a pane has it.
            if let path = selection?.projectPath,
               terminals.hasPane(for: path),
               !(NSApp.keyWindow?.firstResponder is NSTextView) {
                terminals.focusTerminal(path: path, tab: selection?.tabID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .houstonWorkOnPull)) { note in
            if let path = note.userInfo?["path"] as? String,
               let number = note.userInfo?["number"] as? Int {
                workOnPull(number: number, in: path)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .houstonOpenProject)) { note in
            if let path = note.userInfo?["path"] as? String {
                // An optional "tab" targets a specific nested shell (the
                // chat login flow opens a fresh tab when the main pane is
                // busy); without it the project's main terminal is fine.
                // An "inbox" number lands on that PR's page instead (the
                // policy's needs-you banner).
                if let number = note.userInfo?["inbox"] as? Int {
                    select(.project(path))
                    openInboxItem(project: path, number: number)
                } else if let raw = note.userInfo?["tab"] as? String,
                   let tab = UUID(uuidString: raw) {
                    select(.shell(path: path, tab: tab))
                } else {
                    select(.project(path))
                }
            }
        }
        // Keyboard shortcuts, routed from MainMenu — the menu owns no state,
        // so anything needing the selection lands here. Hung off a background
        // view: seven more onReceive links on the root chain pushed the
        // type-checker past its time limit.
        .background(shortcutListeners)
        .background(consentDialogs)
        .overlay { consentCards }
    }

    /// A Claude session appearing is the moment both offers become
    /// relevant: the status-bar takeover and needs-you notifications. Each
    /// fires at most once per launch and never after "Not Now". The
    /// notifications offer is packaged-builds only (a debug build has no
    /// notification center to ask) and waits its turn behind the status
    /// alert — SwiftUI shows one alert at a time.
    private func offerConsentPrompts(_ agents: [String: CodingAgent]) {
        guard agents.values.contains(.claude) else { return }
        if !statusFeedInstalled,
           !settings.statusLinePromptDeclined,
           !statusPromptOffered {
            statusPromptOffered = true
            showStatusPrompt = true
        }
        if NotifyStore.canBanner,
           !notifyInstalled,
           !settings.notifyPromptDeclined,
           !notifyPromptOffered {
            notifyPromptOffered = true
            if showStatusPrompt {
                notifyPromptQueued = true
            } else {
                showNotifyPrompt = true
            }
        }
    }

    /// Root observers (and the consent offers' triggers — the cards
    /// themselves draw in `consentCards`) hang off a background anchor rather than the
    /// body's modifier chain — the root is at the type-checker's limit
    /// (see shortcutListeners), and an alert presents from the window
    /// wherever it's attached. The anchor is always mounted, so its
    /// onReceive/onChange links fire exactly as they did on the root.
    /// Listeners split off `consentDialogs`, which sits at the
    /// type-checker's limit.
    private var moreListeners: some View {
        Color.clear
            .onReceive(NotificationCenter.default.publisher(for: .houstonToggleSimulator)) { _ in
                setSimulator(!simulatorShowing)
                if simulatorShowing { closeHistory() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .houstonRunInProjectTerminal)) { note in
                guard let path = note.userInfo?["path"] as? String,
                      let command = note.userInfo?["command"] as? String else { return }
                branchHistory = nil
                runGit(command, in: path, execute: true)
            }
    }

    private var consentDialogs: some View {
        moreListeners
            // Going anywhere puts the History page away.
            .onReceive(NotificationCenter.default.publisher(for: .houstonOpenConnections)) { note in
                guard let path = note.userInfo?["path"] as? String else { return }
                connectionsRequest = ConnectionsRequest(
                    path: path,
                    service: (note.userInfo?["service"] as? String).flatMap(ServiceID.init(rawValue:))
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: .houstonOpenMCPDialog)) { note in
                if let path = note.object as? String { mcpDialogPath = path }
            }
            .onChange(of: chatTarget) { _, _ in closeHistory() }
            .onChange(of: detailShowsTerminal) { _, _ in closeHistory() }
            // Clicking into a terminal pane dismisses a floating sheet — ghostty
            // eats the click, so it arrives as a notification instead.
            .onReceive(NotificationCenter.default.publisher(for: .houstonTerminalClicked)) { _ in
                closeFloatingSheet()
            }
            // A nested shell closing (⇧⌘W, context menu) must not strand the
            // selection on a dead tab — fall back to the project's main
            // terminal. Same fallback when the selected tab still lives but got
            // promoted to the main row (the first tab closed): its `.shell` row
            // no longer exists in the sidebar, `.project` now names it.
            .onChange(of: allTabIDs) { _, ids in
                guard case let .shell(path, tab) = selection else { return }
                if !ids.contains(tab) {
                    // The workspace's terminal surface closed: back to the
                    // chat, not to whichever sibling terminal survived.
                    if chatTarget?.path == path { detailShowsTerminal = false }
                    selection = terminals.hasPane(for: path) ? .project(path) : nil
                } else if terminals.tabs[path]?.first?.id == tab {
                    selection = .project(path)
                }
            }
            // Keep the launch selection pointing at something that exists.
            .onChange(of: terminals.installedAgents) { _, installed in
                if !installed.contains(launchAgent), let first = installed.first {
                    launchAgent = first
                }
            }
            // The menu-bar Settings menu writes the settings file directly —
            // re-read and apply whatever changed.
            .onReceive(NotificationCenter.default.publisher(for: .houstonSettingsChanged)) { _ in
                let new = HoustonSettings.read()
                if new.terminalTheme != settings.terminalTheme {
                    terminals.applyTerminalTheme(named: new.terminalTheme)
                }
                settings = new
                statusFeedInstalled = StatusLineFeed.state == .houston
                store.settingsChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: .houstonShowStatusFeedPrompt)) { _ in
                showStatusPrompt = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .houstonShowThemePicker)) { _ in
                setThemePicker(true)
            }
            // A claude session appearing is the moment the status bar becomes
            // relevant — offer the takeover once, unless previously declined.
            .onChange(of: terminals.agents) { _, agents in offerConsentPrompts(agents) }
            .onChange(of: showStatusPrompt) { _, showing in
                guard !showing, notifyPromptQueued else { return }
                notifyPromptQueued = false
                showNotifyPrompt = true
            }
    }

    /// The three consent offers as Houston's own card (`ConsentCard`),
    /// one at a time — the status offer first, notifications queued
    /// behind it (see `offerConsentPrompts`), denied last.
    @ViewBuilder
    private var consentCards: some View {
        ConsentLayer(isPresented: showStatusPrompt || showNotifyPrompt || showNotifyDenied) {
            if showStatusPrompt {
                ConsentCard(
                    icon: "gauge",
                    title: "Show Claude's status in Houston",
                    message: "See each session's model, context, and cost in a bar "
                        + "under the terminal.",
                    footnote: "Sets statusLine in ~/.claude/settings.json. Your current "
                        + "setting is backed up and can be restored from the gear menu.",
                    primary: "Enable",
                    secondary: "Not Now",
                    onPrimary: {
                        statusFeedInstalled = StatusLineFeed.install()
                        showStatusPrompt = false
                    },
                    onSecondary: {
                        updateSettings { $0.statusLinePromptDeclined = true }
                        showStatusPrompt = false
                    }
                )
            } else if showNotifyPrompt {
                ConsentCard(
                    icon: "bell",
                    title: "Get notified when Claude needs you",
                    message: "A banner, a menu bar dot, and a badge on the project when "
                        + "a session asks for permission, waits for input, or finishes.",
                    footnote: "Adds one hook to ~/.claude/settings.json and leaves yours "
                        + "untouched. macOS asks for notification permission next.",
                    primary: "Enable",
                    secondary: "Not Now",
                    onPrimary: {
                        showNotifyPrompt = false
                        notifyInstalled = NotifyFeed.install()
                        // Houston's consent first, then macOS's: the system
                        // permission dialog follows straight after this one.
                        notify.requestAuthorization { granted in
                            if !granted && NotifyStore.canBanner { showNotifyDenied = true }
                        }
                    },
                    onSecondary: {
                        updateSettings { $0.notifyPromptDeclined = true }
                        showNotifyPrompt = false
                    }
                )
            } else if showNotifyDenied {
                ConsentCard(
                    icon: "bell-off",
                    title: "Notifications are off for Houston",
                    message: "macOS is blocking Houston's banners. The menu bar dot "
                        + "and project badges still work.",
                    primary: "Open Settings",
                    secondary: "Later",
                    onPrimary: {
                        showNotifyDenied = false
                        NotifyStore.openSystemNotificationSettings()
                    },
                    onSecondary: { showNotifyDenied = false }
                )
            }
        }
    }

    /// Draggable split handle — invisible now (no line between sidebar and
    /// detail), but still the 6pt-wide resize grip. One control for both
    /// states: dragging past the minimum collapses to the rail, dragging the
    /// rail's edge back out springs it open — and either way the *same*
    /// gesture keeps resizing, because the crossing rebases the drag origin
    /// instead of ending it.
    private var splitDivider: some View {
        // Fully invisible — no stroke on hover or drag; the resize grip
        // below is the whole control, the cursor is the only hint.
        Rectangle()
            .fill(Color.clear)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.12), value: dividerHovered)
            .overlay(
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: 6)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        dividerHovered = inside
                        if inside {
                            (sidebarCollapsed ? NSCursor.resizeRight : NSCursor.resizeLeftRight)
                                .set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
                    .gesture(
                        // Global space, not the default `.local`: the divider
                        // itself moves as the width changes, so a local-space
                        // translation feeds back into the value that produced
                        // it — the sidebar oscillated with the pointer held
                        // still. The window's space stays put.
                        DragGesture(coordinateSpace: .global)
                            .onChanged { value in
                                let start = sidebarDragStart
                                    ?? (sidebarCollapsed ? railWidth : sidebarWidth)
                                sidebarDragStart = start
                                let proposed = start + value.translation.width
                                if sidebarCollapsed {
                                    // Crossing halfway to the minimum springs
                                    // the sidebar open; rebasing the origin
                                    // lets this drag continue as a plain
                                    // resize from the minimum, no jump.
                                    if proposed > (railWidth + sidebarRange.lowerBound) / 2 {
                                        sidebarWidth = sidebarRange.lowerBound
                                        sidebarDragStart =
                                            sidebarRange.lowerBound - value.translation.width
                                        setSidebarCollapsed(false, staged: false)
                                    }
                                    return
                                }
                                // Well past the minimum snaps to the rail,
                                // Finder-style — rebased so reversing the
                                // same drag pulls it straight back out.
                                if proposed < sidebarRange.lowerBound - 50 {
                                    sidebarWidth = sidebarRange.lowerBound
                                    sidebarDragStart = railWidth - value.translation.width
                                    setSidebarCollapsed(true, staged: false)
                                    return
                                }
                                // Whole pixels only — drag translations are
                                // fractional, and text laid out at a subpixel
                                // x-offset renders soft (the "blur" during
                                // resize). And only touch the state when the
                                // rounded value actually moved: every write
                                // re-lays-out the window, terminal included.
                                let clamped = min(
                                    max(proposed, sidebarRange.lowerBound),
                                    sidebarRange.upperBound
                                ).rounded()
                                guard clamped != sidebarWidth else { return }
                                // No implicit animation may ride along: a
                                // tween chasing a live drag is exactly the
                                // jumpy trail-behind look.
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { sidebarWidth = clamped }
                            }
                            .onEnded { _ in
                                sidebarDragStart = nil
                                updateSettings {
                                    $0.sidebarWidth = Double(sidebarWidth)
                                }
                            }
                    )
            )
    }

    // MARK: - Sidebar column

    /// The panel silhouette both sidebar states share: flush left, full
    /// height, with a rounded top-trailing corner. The rail's corner sits
    /// behind the titlebar plate, which is wider than the rail.
    private var sidebarPanelShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0, bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 24
        )
    }

    private var sidebarColumn: some View {
        VStack(spacing: 0) {
            // No titlebar strip inside the panel — expanded, the panel runs
            // full height and slides under the strip's opaque cover (see
            // `collapseToggleLayer`). The collapse control lives in the fixed
            // `collapseToggleLayer`, up in the strip, and holds its spot
            // when the column collapses.
            // The Houston wordmark crowns the panel — template-tinted so
            // it follows the appearance like an SF Symbol.
            if let logo = SVGIcon.template(named: "houstonlogo") {
                Image(nsImage: logo)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 20)
                    .foregroundStyle(Theme.text.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18)
                    .padding(.top, 22)
            }
            sidebarTopCluster
                .padding(.top, 20)
                // Off the root body — one more root modifier tips the
                // type-checker over its expression limit.
                .onChange(of: store.pinnedProjects) { _, paths in
                    chatIndex.refreshAll(paths)
                    branchPulls.watch(paths)
                }
            SidebarTable(
                entries: entries,
                selection: selectionBinding,
                heightForEntry: height(for:),
                content: { entry, hovered in row(for: entry, hovered: hovered) },
                contentKey: contentKey(for:hovered:),
                // Rows part quickly under a dragged project.
                updateDuration: pinSlot != nil || draggedPin != nil ? 0.1 : nil,
                menuForEntry: menu(for:),
                // Re-clicking the selected row fires no selection change,
                // but still means "put me in that terminal".
                onRowClick: { entry in
                    if let target = entry.selection { select(target) }
                },
                // Sidebar dead space is "outside" too.
                onEmptyClick: { closeFloatingSheet() },
                // Double-clicking a terminal row renames it inline. Deferred
                // past the click cycle: the second click's select() has just
                // focused the terminal, and starting the edit mid-event let
                // that focus land AFTER the field's claim and kill the edit.
                onRowDoubleClick: { entry in
                    guard case let .row(id, _) = entry, renameTarget == nil
                    else { return }
                    let target: RenameTarget? = switch id {
                    case let .project(path):
                        (terminals.tabs[path]?.first?.id)
                            .map { RenameTarget(path: path, tabID: $0) }
                    case let .shell(path, tabID):
                        RenameTarget(path: path, tabID: tabID)
                    }
                    guard let target else { return }
                    DispatchQueue.main.async {
                        renameTerminal(path: target.path, tabID: target.tabID)
                    }
                }
            )
            // NSViewRepresentable has no intrinsic content size, so without
            // this SwiftUI hands it ~zero height and the whole column collapses
            // to fit — the window looked like a small band floating in dead
            // space. `List` was greedy on its own; an NSView is not.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            sidebarFooter
        }
        // Content starts below the titlebar plate; the panel behind it
        // runs to the window's top.
        .padding(.top, sidebarTuckTop)
        .modifier(SidebarSurface(shape: sidebarPanelShape, seamless: inTerminalView))
    }

    // MARK: - Collapsed rail

    /// Rail width — enough for a 34pt icon button centered with breathing
    /// room. The traffic lights (ending at x=69) overhang the divider onto
    /// the detail column's top-left, brushing the sky container's rounded
    /// corner on the empty state — accepted for the thin rail.
    private let railWidth: CGFloat = 52

    /// The collapsed sidebar, mirroring the expanded layout (2026-09-16):
    /// the top list (New Chat, New Terminal, Servers — the same actions
    /// and glyphs; Servers opens the same flyout card) above the rule,
    /// then the table's sections (Terminals, Projects) as flyout buttons
    /// below it.
    private var railColumn: some View {
        VStack(spacing: 6) {
            // Expand lives in the fixed `collapseToggleLayer` beside the
            // traffic lights — the same spot as when the sidebar is out;
            // gear and bell ride the titlebar strip beside it.
            // The trio's labels come from the INSTANT tip layer (help: ""
            // so the delayed system tooltip doesn't double up beside it).
            RailButton(
                help: "",
                active: chatTarget == ChatTarget(
                    path: NSHomeDirectory(), sessionFile: nil),
                action: {
                    closeHistory()
                    chatTarget = ChatTarget(
                        path: NSHomeDirectory(), sessionFile: nil)
                }
            ) {
                LucideIcon("square-pen", size: 15)
                    .foregroundStyle(Theme.textSecondary)
            }
            .modifier(railTipHover(.newChat))
            .padding(.top, 14)
            RailButton(
                help: "",
                active: false,
                action: { runAction("new-terminal") }
            ) {
                LucideIcon("square-terminal", size: 15)
                    .foregroundStyle(Theme.textSecondary)
            }
            .modifier(railTipHover(.newTerminal))
            // Reminders live in the titlebar strip in both states (no rail
            // button — the expanded list has none either). Servers opens
            // the SAME flyout card the expanded row does, anchored to this
            // button through the shared "servers" anchor (2026-10-18).
            RailButton(
                help: "",
                active: serversPopoverShown,
                action: {
                    popoverServerID = nil
                    serversPopoverShown.toggle()
                }
            ) {
                // Same quiet language as the expanded row: neutral glyph,
                // the count riding its corner in plain gray.
                ServerGlyph(color: Theme.textSecondary, size: 15)
                    .overlay(alignment: .topTrailing) {
                        if !servers.devServers.isEmpty {
                            Text(String(servers.devServers.count))
                                .font(.system(size: 8, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.textSecondary)
                                .offset(x: 7, y: -4)
                        }
                    }
            }
            .modifier(railTipHover(.servers))
            .anchorPreference(key: SidebarFlyoutAnchorKey.self, value: .bounds) {
                ["servers": $0]
            }
            RailButton(
                help: "",
                active: showHistory,
                action: { toggleHistory() }
            ) {
                LucideIcon("history", size: 15)
                    .foregroundStyle(Theme.textSecondary)
            }
            .modifier(railTipHover(.history))
            // Same short rule as the expanded footer, centered on the rail.
            Rectangle()
                .fill(Theme.borderSidebar)
                .frame(width: 24, height: 1)
                .padding(.vertical, 2)
            railButton(.terminals)
            railButton(.projects)
            Spacer(minLength: 0)
            if let update = updates.available {
                RailButton(
                    help: installer.isBusy
                        ? "Updating Houston…"
                        : "Update available — install Houston \(update.version)",
                    active: false,
                    action: { installer.requestInstall(update) }
                ) {
                    LucideIcon(installer.isBusy
                        ? "refresh-ccw"
                        : "circle-arrow-down", size: 15)
                        .foregroundStyle(Theme.buttonActiveStroke)
                }
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Full height like the expanded panel (2026-12-04): the rail's
        // top runs BEHIND the titlebar plate, which is wider than the
        // rail, so its rounded corner never shows below the notch. The
        // inset keeps the buttons where they were.
        .padding(.top, sidebarTuckTop)
        .modifier(SidebarSurface(shape: sidebarPanelShape, seamless: inTerminalView))
    }

    private func railButton(_ section: RailSection) -> some View {
        let tip: RailTipItem = switch section {
        case .terminals: .terminals
        case .servers: .servers
        case .projects: .projects
        }
        return RailButton(
            help: "",
            active: railPopover == section,
            action: { setRailPopover(railPopover == section ? nil : section) }
        ) {
            railIcon(section)
        }
        .modifier(railTipHover(tip))
    }

    /// The sidebar collapse/expand toggle, pinned to the titlebar strip
    /// just right of the traffic lights (which end at x≈69) — the SAME
    /// spot in both states, so the control never jumps as the column
    /// swaps between sidebar and rail.
    private var collapseToggleLayer: some View {
        HStack(spacing: 4) {
            FooterIconButton(
                icon: "panel-left",
                help: sidebarCollapsed ? "Expand sidebar" : "Collapse sidebar",
                action: toggleSidebarCollapse
            )
            // Settings and tasks ride the strip beside the toggle —
            // bare glyphs, out of the sidebar's row stack. The bell was
            // removed 2026-09-23; EventFeed still drives the menubar dot.
            settingsMenu()
            remindersStripButton
        }
        .padding(.leading, 78)
        // Centered on the traffic lights (12pt buttons, center y≈18),
        // NOT in the 48pt strip — centering there sat the button ~6pt
        // below the lights' line.
        .padding(.top, 5)
        .frame(height: trafficLightInset, alignment: .top)
        // The strip cover: an opaque app-background plate under the lights
        // and buttons. The expanded sidebar runs full height beneath it, so
        // the panel pokes out to its right and the cover's rounded corner
        // cuts the wrap-around notch. Hit-testing off so clicks land where
        // they always did (the cover is chrome, not a control).
        .background(alignment: .topLeading) {
            UnevenRoundedRectangle(bottomTrailingRadius: 14)
                .fill(Theme.notchFill)
                // Subtle edge on the plate's exposed run (bottom + the
                // rounded corner + right); the mask trims the top and
                // left, which sit flush to the window edges.
                .overlay(
                    UnevenRoundedRectangle(bottomTrailingRadius: 14)
                        .inset(by: 0.5)
                        .stroke(Theme.borderSidebar, lineWidth: 1)
                        .mask(Rectangle().padding(.leading, 2).padding(.top, 2))
                )
                .frame(width: stripCoverWidth, height: stripCoverHeight)
                .allowsHitTesting(false)
        }
        // The plate is sidebar chrome (2026-12-09; it used to wear the
        // content surface's color), so it and its glyphs follow the
        // app's appearance, never the terminal theme.
    }

    /// Reminders in the titlebar strip (Tasks until 2026-12-15): same
    /// hover chrome as the collapse toggle, opening the reminders flyout
    /// straight below the glyph.
    private var remindersStripButton: some View {
        FooterIconButton(
            icon: "calendar-clock",
            help: "Reminders",
            action: { remindersPopoverShown.toggle() }
        )
        .overlay(alignment: .topTrailing) {
            if tracked.attentionCount > 0 {
                Circle()
                    .fill(Theme.dotDegraded)
                    .frame(width: 5, height: 5)
                    .offset(x: -1, y: 2)
            }
        }
        .anchorPreference(key: SidebarFlyoutAnchorKey.self, value: .bounds) {
            ["reminders": $0]
        }
    }

    /// Flyout open/close rides one animation so the card slides, not pops.
    private func setRailPopover(_ section: RailSection?) {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            railPopover = section
            railOtherProjectsShown = false
        }
    }

    private func flyoutCard(_ content: some View) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusFloat)
                    .fill(Theme.menuFill)
                    .shadow(color: Theme.floatShadowColor, radius: Theme.floatShadowRadius, x: 0, y: Theme.floatShadowY)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusFloat)
                    .strokeBorder(Theme.borderSidebar, lineWidth: 1)
            )
    }

    /// The rail flyout: a second-layer card floating beside the rail,
    /// top-aligned with its button. Replaces `.popover` — NSPopover's
    /// arrow-and-frame chrome read heavy at this size.
    @ViewBuilder
    private var railFlyoutLayer: some View {
        if !sidebarCollapsed, railOtherProjectsShown, projectGroups.grouped {
            // Expanded sidebar: the same "Other projects" card, beside
            // its row. The sidebar stays uncovered — its rows are the
            // drop targets for dragging a project out to pin it.
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: sidebarWidth)
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { setRailPopover(nil) }
                }
                flyoutCard(otherProjectsFlyout)
                    .offset(x: sidebarWidth + 6, y: otherProjectsFlyoutY)
                    .transition(.opacity.combined(with: .offset(x: -8)))
            }
        } else if sidebarCollapsed, let section = railPopover {
            ZStack(alignment: .topLeading) {
                // Scrim: any click outside dismisses (and is consumed). The
                // rail itself stays uncovered so switching sections is one
                // click, not dismiss-then-click.
                HStack(spacing: 0) {
                    Color.clear.frame(width: railWidth)
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { setRailPopover(nil) }
                }
                flyoutCard(railPopoverContent(section))
                    .offset(x: railWidth + 6, y: flyoutTop(for: section))
                    .transition(.opacity.combined(with: .offset(x: -8)))
                // "Other projects" as a submenu: a second card beside
                // the first, tops aligned.
                if section == .projects, railOtherProjectsShown {
                    flyoutCard(otherProjectsFlyout)
                        .offset(x: railWidth + 6 + 260 + 6, y: flyoutTop(for: section))
                        .transition(.opacity.combined(with: .offset(x: -8)))
                }
            }
        }
    }

    /// The theme picker in the rail flyout's chrome: a second-layer card
    /// beside the sidebar (or rail), bottom-aligned with the footer gear
    /// that opens it. Same scrim, card, and slide as `railFlyoutLayer`.
    @ViewBuilder
    private var themePickerLayer: some View {
        if showThemePicker {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { setThemePicker(false) }
                TerminalThemePicker(
                    current: settings.terminalTheme,
                    recents: settings.recentTerminalThemes,
                    select: { name in
                        terminalThemeBinding.wrappedValue = name
                        if !name.isEmpty {
                            updateSettings { s in
                                var r = s.recentTerminalThemes.filter { $0 != name }
                                r.insert(name, at: 0)
                                s.recentTerminalThemes = Array(r.prefix(10))
                            }
                        }
                        setThemePicker(false)
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusFloat))
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .fill(Theme.menuFill)
                        .shadow(color: Theme.floatShadowColor, radius: Theme.floatShadowRadius, x: 0, y: Theme.floatShadowY)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                )
                .onExitCommand { setThemePicker(false) }
                .offset(
                    x: (sidebarCollapsed ? railWidth : sidebarWidth) + 6,
                    y: -12
                )
                .transition(.opacity.combined(with: .offset(x: -8)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Open/close rides the rail flyout's animation so the card slides.
    private func setThemePicker(_ open: Bool) {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            showThemePicker = open
        }
    }

    /// The gear's "Accent Color…" card: bubble + text pickers with a live
    /// preview bubble, at the content area's top left corner.
    @ViewBuilder
    private var chatColorsLayer: some View {
        if showChatColors {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { showChatColors = false }
                // Top left corner of the content area.
                ChatColorPanel(style: chatStyle) { showChatColors = false }
                .onExitCommand { showChatColors = false }
                .offset(
                    x: (sidebarCollapsed ? railWidth : sidebarWidth) + 12,
                    y: 12
                )
                .transition(.opacity.combined(with: .offset(x: -8)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Right sheet

    /// The sheet's one animation — springy enough to feel alive, damped
    /// enough not to bounce off the edge.
    private var sheetSpring: Animation {
        .spring(response: 0.35, dampingFraction: 0.86)
    }

    /// Layout width the right sheet takes. The chats panel is a floating
    /// CARD that still owns its layout slot (per the mock — content sits
    /// beside it, never under it), so it reserves card + insets unless
    /// collapsed; other panels reserve only when pinned.
    private var rightPanelReservedWidth: CGFloat {
        guard let rightPanel else { return 0 }
        if case .chats = rightPanel {
            return chatsPanelCollapsed ? 0 : rightSheetWidth + 24
        }
        // A thread ALWAYS takes layout room — half the window by default.
        if case .chatThread = rightPanel { return activeSheetWidth }
        return rightPanelDocked ? rightSheetWidth : 0
    }

    /// Whether the sheet (or the one sliding out) is a chat thread.
    private var isThreadSheet: Bool {
        if case .chatThread = effectiveRightPanel { return true }
        return false
    }

    /// The sheet's width: the fixed strip for every panel except a
    /// thread, which opens at half the window and resizes by its edge.
    private var activeSheetWidth: CGFloat {
        guard isThreadSheet else { return rightSheetWidth }
        let half = (windowContentWidth / 2).rounded()
        return clampThreadWidth(threadSheetWidth ?? half, window: windowContentWidth)
    }

    /// The narrowest the chat column is allowed to get beside a thread.
    private static let minThreadSiblingWidth: CGFloat = 420

    /// Never narrower than a readable column, never so wide the chat
    /// underneath loses its own. The room the thread can take is what is
    /// left AFTER the sidebar (and its divider) — measuring against the
    /// whole window let sidebar + thread + chat sum past the window, which
    /// pushed everything off both edges.
    private func clampThreadWidth(_ width: CGFloat, window: CGFloat) -> CGFloat {
        let sidebar: CGFloat = sidebarRevealed
            ? (sidebarCollapsed ? railWidth : sidebarWidth) : 0
        let upper = max(360, window - sidebar - 1 - Self.minThreadSiblingWidth)
        return min(max(360, width), upper).rounded()
    }

    /// Docked chrome/geometry for the sheet: the chats panel always
    /// renders as the floating card (the mock); a thread is always
    /// docked (it owns half the window); everything else follows the
    /// user's pin choice.
    private var sheetDocked: Bool {
        if case .chats = effectiveRightPanel { return false }
        if isThreadSheet { return true }
        return rightPanelDocked
    }

    private func setChatsPanelCollapsed(_ collapsed: Bool) {
        withAnimation(sheetSpring) { chatsPanelCollapsed = collapsed }
        updateSettings { $0.chatsPanelCollapsed = collapsed }
    }

    private func toggleRightPanel(_ panel: RightPanel) {
        let opening = rightPanel != panel
        // The render fallback: the close animation slides out still showing
        // this panel instead of a blanked strip.
        if opening { lastRightPanel = panel }
        withAnimation(sheetSpring) {
            rightPanel = opening ? panel : nil
        }
        guard opening else { return }
        switch panel {
        case .skills:
            if let path = selection?.projectPath {
                skills = SkillsCatalog.load(projectPath: path)
            }
        case let .chats(project):
            chatIndex.refresh(project, force: true)
        case .servers, .server, .capsules, .chatThread, .inboxPolicy:
            break
        }
    }

    private func closeRightPanel() {
        withAnimation(sheetSpring) { rightPanel = nil }
    }

    /// Open (never toggle closed) the thread for a terminal selection.
    /// The pane's session comes from the statusline feed (exact, per
    /// pane) or the active-session scan (by cwd); without one there's
    /// nothing to fork, so say so instead of opening an empty sheet.
    /// Ask about a History item: a NEW Claude session in the project,
    /// its id chosen up front so the panel keys by its transcript.
    /// Registered like a terminal fork (source "history") so asking about
    /// the same item reopens its thread and the chat list hides it.
    private func openHistoryThread(project: String, anchor raw: String) {
        let anchor = TerminalThreadStore.anchor(forSelection: raw)
        guard !anchor.isEmpty else { return }
        let registry = TerminalThreadStore.shared
        let source = "history:" + project
        let id = registry.forkID(source: source, anchor: anchor)
            ?? UUID().uuidString.lowercased()
        registry.register(forkID: id, project: project, source: source, anchor: anchor)
        let target = ChatThreadTarget(
            project: project,
            file: ChatArchive.claudeProjectDir(for: project) + "/" + id + ".jsonl",
            harnessRaw: ChatHarness.claude.rawValue, anchor: anchor,
            fresh: true
        )
        if rightPanel != .chatThread(target) {
            toggleRightPanel(.chatThread(target))
        }
    }

    private func openTerminalThread(paneID: String, project: String, selection: String) {
        guard let source = TerminalThreadStore.source(
            paneID: paneID, project: project,
            statusLines: statusFeed.snapshots, active: store.sessions
        ) else {
            let alert = NSAlert()
            alert.messageText = "No Claude session in this terminal"
            alert.informativeText = "A thread forks the pane's running Claude "
                + "session. Start claude in this terminal first, then select "
                + "text and ask about it."
            alert.runModal()
            return
        }
        let anchor = TerminalThreadStore.anchor(forSelection: selection)
        guard !anchor.isEmpty else { NSSound.beep(); return }
        let registry = TerminalThreadStore.shared
        let forkID = registry.forkID(source: source.sessionID, anchor: anchor)
            ?? UUID().uuidString.lowercased()
        registry.register(
            forkID: forkID, project: project, source: source.sessionID, anchor: anchor
        )
        let file = ChatArchive.claudeProjectDir(for: project) + "/" + forkID + ".jsonl"
        let target = ChatThreadTarget(
            project: project, file: file,
            harnessRaw: ChatHarness.claude.rawValue, anchor: anchor,
            forkOf: source.sessionID,
            modelArg: source.modelID, modelLabel: source.modelName
        )
        if rightPanel != .chatThread(target) {
            toggleRightPanel(.chatThread(target))
        }
    }

    /// Every pin toggle goes through here so the choice persists — the
    /// next sheet (this launch or the next) opens pinned or floating
    /// based on how the user last left one.
    private func toggleRightPanelPinned() {
        withAnimation(sheetSpring) { rightPanelDocked.toggle() }
        updateSettings { $0.rightPanelDocked = rightPanelDocked }
    }

    /// The sheet always lives here, flush with the right edge, sliding in
    /// and out by offset — one continuously-mounted view for both modes, so
    /// pin/unpin can't jump. Docking just reserves width in the root HStack.
    ///
    /// Deliberately NO click-away scrim: a floating sheet must not eat the
    /// rest of the window. Clicking another opener (a server row, the Git
    /// button) swaps the sheet's content in place; clicking projects or the
    /// terminal works normally and leaves the sheet up; only dead chrome
    /// (header gaps, the empty-state sky) closes it — those taps are wired
    /// where that chrome lives (`closeFloatingSheet`).
    @ViewBuilder
    private var rightSheetLayer: some View {
        // A tucked chats panel slides out like a closed sheet but stays
        // "open" in state — the handle brings it back instantly.
        let open = rightPanel != nil
        ZStack(alignment: .topTrailing) {
        // The window's content width, for the thread sheet's sizing and
        // the workspace panel breakpoint. Its own reader, on a view that
        // is ALWAYS present — hung off the sheet's content it went quiet
        // whenever the sheet was closed and rendering nothing.
        GeometryReader { geo in
            Color.clear
                .onChange(of: geo.size.width, initial: true) { _, width in
                    windowContentWidth = width
                }
        }
        .allowsHitTesting(false)
        // Floating: a detached card hugging the window's top-right
        // corner (12px insets, 2026-09-22 — was 32px and 80% height).
        // Docked: the full-height strip, part of the page. The
        // GeometryReader spans the window but only the sheet itself is
        // hit-testable.
        GeometryReader { geo in
            rightSheet
                // `.rounded()`: a fractional card frame invites
                // half-pixel layout inside it.
                .frame(height: sheetDocked
                    ? geo.size.height : (geo.size.height * 0.86).rounded())
                .padding(.top, sheetDocked ? 0 : 12)
                .frame(
                    maxWidth: .infinity, maxHeight: .infinity,
                    alignment: .topTrailing
                )
        }
        // Slide on WHOLE PIXELS only (the real root of the blur, found
        // 2026-09-21 after three partial fixes): opening fires async work
        // that publishes mid-slide — chatIndex.refresh, every row's
        // snippet parse, titler results — and any row that re-renders in
        // that window rasterizes its glyphs at the sheet's then-FRACTIONAL
        // x. Nothing re-invalidates those rasters once the spring settles
        // on an integral position, so the baked subpixel phase stays: a
        // full smeared pixel on a 1x display (the external monitor), near
        // invisible at 2x — which is why it was intermittent and display-
        // dependent. The left sidebar never blurred because its content is
        // leading-anchored (x stays integral while width animates); this
        // sheet is trailing-anchored, fractional the whole way in. The
        // animatable modifier rounds the inset EVERY FRAME, so there is no
        // instant at which a re-render can bake a fractional phase.
        .modifier(WholePixelTrailingInset(
            inset: open ? 0 : -(activeSheetWidth + 40)))
        .allowsHitTesting(open)
        // The project sidebar tracks the project view: entering one (any
        // chatTarget — home or a chat) summons it, wherever the target
        // was set from (row click, rekey, banner route); leaving closes
        // it. Attached here, not the root body — the sheet layer is
        // always mounted, and one more root modifier tips the
        // type-checker's expression limit.
        .onChange(of: chatTarget) { old, new in
            // The workspace sub-sidebar tracks chatTarget directly now
            // (2026-09-22); a legacy chats sheet just closes.
            if case .chats = rightPanel { closeRightPanel() }
            // Leaving the project (or the workspace) folds the CHATS
            // section back to its first page.
            if old?.path != new?.path { chatsPagesRevealed = 0 }
            documents.watch(new?.path)
            inbox.watch(new?.path)
        }
        // Once the close animation lands, drop the sheet's render
        // fallback — a closed sheet keeps building `lastRightPanel`'s
        // content on every body evaluation otherwise.
        .onChange(of: rightPanel) { _, panel in
            guard panel != nil else {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    if rightPanel == nil { lastRightPanel = nil }
                }
                return
            }
        }
        // A thread takes the side panel's room: its modules park in the
        // top bar for the thread's lifetime and come back when it
        // closes. Transient — never persisted, so the user's layout
        // choice survives. Modules moved INTO the panel while a thread
        // is up (via a bar dropdown) are kept on restore.
        .onChange(of: rightPanel) { old, new in
            let wasThread: Bool = { if case .chatThread = old { true } else { false } }()
            let isThread: Bool = { if case .chatThread = new { true } else { false } }()
            if isThread, !wasThread {
                stashedWorkspaceItems = workspaceItems
                withAnimation(sheetSpring) { workspaceItems = [] }
            } else if wasThread, !isThread, let stash = stashedWorkspaceItems {
                stashedWorkspaceItems = nil
                withAnimation(sheetSpring) { workspaceItems.formUnion(stash) }
            }
        }
        }
    }

    /// Click on dead chrome: dismiss a floating sheet, never a docked one.
    /// The project sidebar is exempt while a project view is up — it's
    /// part of that view (no ✕ either); leaving the project closes it.
    /// A thread is always docked, so it's exempt too.
    private func closeFloatingSheet() {
        guard rightPanel != nil, !rightPanelDocked else { return }
        if case .chats = rightPanel, chatTarget != nil { return }
        if case .chatThread = rightPanel { return }
        closeRightPanel()
    }

    /// The thread sheet's leading-edge grip: an 8pt strip with the
    /// resize cursor. Dragging LEFT widens (the edge moves with the
    /// pointer); global coordinates, same reason as the sidebar divider —
    /// the grip itself moves as the width changes.
    private var threadResizeHandle: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let start = threadDragStart ?? activeSheetWidth
                        threadDragStart = start
                        threadSheetWidth = clampThreadWidth(
                            start - value.translation.width, window: windowContentWidth
                        )
                    }
                    .onEnded { _ in threadDragStart = nil }
            )
    }

    /// The sheet itself: a full-height strip off the right edge — a controls
    /// bar (title, dock toggle, close) over the active panel's card. Same
    /// view in both modes; only who owns its geometry changes.
    private var rightSheet: some View {
        VStack(spacing: 0) {
            // The server panel embeds pin/close in its own header (per the
            // Figma design), so the shared controls bar stands down there.
            if !serverChromeHidden {
                HStack(spacing: 4) {
                    rightSheetTitleView
                    Spacer(minLength: 8)
                    // A thread is always docked at half the window — no
                    // float/dock choice to offer.
                    if !isThreadSheet {
                        ControlIconButton(
                            icon: rightPanelDocked
                                ? "pin-off" : "pin",
                            help: rightPanelDocked
                                ? "Float over the content"
                                : "Dock beside the content",
                            bare: true,
                            circleSize: 32,
                            action: { toggleRightPanelPinned() }
                        )
                    }
                    ControlIconButton(
                        icon: "x",
                        help: "Close",
                        circleSize: 32,
                        action: closeRightPanel
                    )
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            }
            // ZStack: while a push runs, the outgoing and incoming pages
            // must overlap in the same slot — bare ConditionalContent in
            // the VStack let them stack instead of sliding over each other.
            ZStack(alignment: .top) { rightSheetContent }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.leading, 10)
                // Docked, the right edge gets breathing room to mirror the
                // left-side gap against the terminal; floating keeps the
                // tight edge.
                .padding(.trailing, sheetDocked ? 16 : 10)
                .padding(.top, serverChromeHidden ? 10 : 0)
                .padding(.bottom, 10)
        }
        .frame(width: activeSheetWidth)
        .frame(maxHeight: .infinity)
        // The thread sheet resizes by its leading edge.
        .overlay(alignment: .leading) {
            if isThreadSheet { threadResizeHandle }
        }
        // Glass, same recipe as the left sidebar: the content behind the
        // floating card reads through the blur, the fill wash keeps the
        // panel's rows legible.
        .background(ChromeGlass(shape: Rectangle(), flat: inTerminalView))
        // Floating: a rounded card with a hairline all the way around,
        // detached from the window edge. Docked: square and flush, part
        // of the page — a border there would read as a seam.
        .clipShape(RoundedRectangle(
            cornerRadius: sheetDocked ? 0 : 16))
        .overlay(
            RoundedRectangle(cornerRadius: sheetDocked ? 0 : 16)
                .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                .opacity(sheetDocked ? 0 : 1)
        )
        .padding(.trailing, sheetDocked ? 0 : 12)
    }

    /// What the sheet renders: the open panel, or the last one while the
    /// close animation runs.
    private var effectiveRightPanel: RightPanel? { rightPanel ?? lastRightPanel }

    /// The running server a sheet id addresses — directly, through the
    /// recent entry's project path, or through the store's revived-id map
    /// once the server restarts (the restart deletes the recent, so a sheet
    /// opened under an off id or the old pid:port would otherwise resolve
    /// to nothing and fall to the "no longer listening" placeholder).
    private func liveServer(for sid: String) -> DevServer? {
        if let live = servers.devServers.first(where: { $0.id == sid }) { return live }
        let path = servers.recent(matching: sid)?.projectPath
            ?? servers.revivedPath(matching: sid)
        guard let path else { return nil }
        return servers.devServers.first { $0.cwd == path }
    }

    /// Panels that draw their own header (per the Figma/mock designs), so
    /// the shared controls bar stands down: the server page and the
    /// project panel.
    private var serverChromeHidden: Bool {
        switch effectiveRightPanel {
        case .server, .chats: return true
        default: return false
        }
    }

    private var rightSheetTitle: String {
        switch effectiveRightPanel {
        case .skills: "SKILLS"
        case .servers: "SERVERS"
        case .server: "SERVER"
        case .capsules: "CAPSULES"
        case let .chats(project): name(of: project).uppercased()
        case .chatThread: "THREAD"
        case .inboxPolicy: "AUTOMATION"
        case nil: ""
        }
    }

    @ViewBuilder
    private var rightSheetTitleView: some View {
        capsSheetTitle(rightSheetTitle)
    }

    private func capsSheetTitle(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.meta)
            .kerning(0.5)
            .foregroundStyle(Theme.heading)
    }

    /// Push/pop between the sheet's parent and child pages, with no
    /// direction state: a parent page always enters and leaves at the
    /// LEADING edge, a child at the TRAILING edge. Pushing slides the
    /// child in from the right as it shoves the parent out the left;
    /// popping reverses both. Pure moves — an opacity fade here turns
    /// the push into a crossfade.
    ///
    /// Whole-pixel slides, not `.move` (2026-09-21): `.move` interpolates
    /// through fractional offsets, so a row re-rendering mid-push (store
    /// tick, snippet landing) bakes a subpixel glyph phase that survives
    /// the settle — the same blur family as the sheet's own slide — and
    /// an interrupted `.move` froze content AT a fractional offset. The
    /// rounded slide keeps every frame on the pixel grid; a freeze lands
    /// sharp. 352 clears the 320pt sheet fully; the card's clip hides the
    /// overshoot.
    static let pageParent = AnyTransition.modifier(
        active: WholePixelSlide(x: -352), identity: WholePixelSlide(x: 0))
    static let pageChild = AnyTransition.modifier(
        active: WholePixelSlide(x: 352), identity: WholePixelSlide(x: 0))

    @ViewBuilder
    private var rightSheetContent: some View {
        switch effectiveRightPanel {
        case .skills:
            if let path = selection?.projectPath, terminals.agents[path] != nil {
                SkillsPanel(
                    skills: skills,
                    onRun: { skill in
                        terminals.send(
                            "/\(skill.name.strippingTerminalControls)\n",
                            to: path
                        )
                        if !rightPanelDocked { closeRightPanel() }
                    },
                    onInsert: { skill in
                        terminals.send(
                            "/\(skill.name.strippingTerminalControls) ",
                            to: path
                        )
                        if !rightPanelDocked { closeRightPanel() }
                    }
                )
            } else {
                rightSheetPlaceholder(
                    "Skills apply to a running agent session — select a "
                    + "project with one."
                )
            }
        case .servers:
            ScrollView {
                serversListPanel { sid in
                    withAnimation(sheetSpring) { rightPanel = .server(sid) }
                }
            }
            .transition(Self.pageParent)
        case let .chatThread(target):
            ChatThreadPanel(target: target)
                .transition(Self.pageChild)
        case let .inboxPolicy(project):
            InboxPolicyPanel(project: project)
                .transition(Self.pageChild)
        case let .server(sid):
            // Resolve by live id first, then through the recent entry the id
            // maps to — so the sheet morphs live↔off in place as the server
            // stops or comes back, whichever id it was opened under.
            Group {
            if let server = liveServer(for: sid) {
                ServerPanel(
                    server: server,
                    share: share,
                    relay: relay,
                    health: servers.health[server.id],
                    onOpenTerminal: {
                        guard let cwd = server.cwd else { return }
                        select(.project(cwd))
                        if !rightPanelDocked { closeRightPanel() }
                    },
                    docked: rightPanelDocked,
                    onTogglePin: { toggleRightPanelPinned() },
                    onClose: closeRightPanel,
                    onBack: {
                        withAnimation(sheetSpring) { rightPanel = .servers }
                    }
                )
            } else if let recent = servers.recent(matching: sid) {
                OffServerPanel(
                    recent: recent,
                    busyPorts: Dictionary(
                        servers.devServers.map { ($0.port, $0.project ?? $0.command) },
                        uniquingKeysWith: { a, _ in a }
                    ),
                    docked: rightPanelDocked,
                    onTogglePin: { toggleRightPanelPinned() },
                    onClose: closeRightPanel,
                    onBack: {
                        withAnimation(sheetSpring) { rightPanel = .servers }
                    },
                    onStart: { command in
                        terminals.pane(for: recent.projectPath)
                        select(.project(recent.projectPath))
                        terminals.send(command + "\n", to: recent.projectPath)
                    }
                )
            } else {
                rightSheetPlaceholder("This server is no longer listening.")
            }
            }
            .transition(Self.pageChild)
        case let .chats(project):
            // No .move transition here, deliberately: the panel isn't a
            // push/pop pair member, and an interrupted move (a tab reset
            // or store tick mid-slide) left the content frozen at a
            // FRACTIONAL offset — the whole panel rendered soft/blurry
            // until the next real layout pass (e.g. a divider drag).
            chatListPanel(for: project)
        case let .capsules(path):
            CapsulePanel(
                projectPath: path,
                onAttach: { capsule in
                    attachCapsuleToNewChat(project: path, capsule: capsule)
                },
                onOpenChat: { file in
                    chatTarget = ChatTarget(path: path, sessionFile: file)
                    chatIndex.refresh(path, force: true)
                    if !rightPanelDocked { closeRightPanel() }
                },
                onView: { openCapsuleDialog($0) }
            )
        case nil:
            EmptyView()
        }
    }

    private func openCapsuleDialog(_ capsule: ChatCapsule) {
        capsuleDialogIntro = !HoustonSettings.read().capsuleHintDismissed
        withAnimation(Theme.quick) { capsuleDialog = capsule }
    }

    private func openCapsuleDialog(id: String) {
        if let capsule = capsuleStore.capsules.first(where: { $0.id == id }) {
            openCapsuleDialog(capsule)
        }
    }

    private func closeCapsuleDialog() {
        withAnimation(Theme.quick) { capsuleDialog = nil }
    }

    /// The centered capsule dialog: traditional modal — dimmed scrim,
    /// click-away or ✕ closes, actions in the dialog's footer.
    @ViewBuilder
    private var capsuleDialogLayer: some View {
        if let capsule = capsuleDialog {
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.25)
                        .contentShape(Rectangle())
                        .onTapGesture { closeCapsuleDialog() }
                    CapsuleDialog(
                        capsule: capsule,
                        showIntroInitially: capsuleDialogIntro,
                        onClose: closeCapsuleDialog,
                        onAttach: {
                            closeCapsuleDialog()
                            attachCapsuleToNewChat(
                                project: capsule.project, capsule: capsule
                            )
                        },
                        onInsert: { references in
                            closeCapsuleDialog()
                            insertIntoComposer(
                                project: capsule.project, texts: references
                            )
                        }
                    )
                    // 80vw × 90vh as a CEILING — the transcript fills it;
                    // the intro dialog stays its own fitting size.
                    .frame(
                        maxWidth: geo.size.width * 0.8,
                        maxHeight: geo.size.height * 0.9
                    )
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .transition(.opacity)
        }
    }

    /// A capsule-view section insert: make sure a chat surface for the
    /// project is up (a new chat if none is), then hand the composer the
    /// text — after a beat, so a freshly mounted composer is listening.
    private func insertIntoComposer(project: String, text: String) {
        insertIntoComposer(project: project, texts: [text])
    }

    /// Multi-fragment adds ride ONE delayed hop — N separate asyncAfter
    /// blocks landing together made the composer rebuild N times in a
    /// single runloop burst.
    private func insertIntoComposer(project: String, texts: [String]) {
        guard !texts.isEmpty else { return }
        if chatTarget?.path != project {
            chatTarget = ChatTarget(path: project, sessionFile: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            for text in texts {
                NotificationCenter.default.post(
                    name: .houstonComposerInsert, object: text
                )
            }
        }
    }

    /// Clicking a capsule: a fresh chat with the capsule staged as a chip
    /// in the composer. Always a new chat — that's the whole model: fresh
    /// context, the capsule carrying the history.
    private func attachCapsuleToNewChat(project: String, capsule: ChatCapsule) {
        if let draft = ChatSessionHub.shared.drafts[project], !draft.running {
            ChatSessionHub.shared.discardDraft(in: project)
        }
        chatTarget = ChatTarget(path: project, sessionFile: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NotificationCenter.default.post(
                name: .houstonComposerAttachCapsule, object: capsule
            )
        }
        if !rightPanelDocked { closeRightPanel() }
    }

    private func rightSheetPlaceholder(_ message: String) -> some View {
        Text(message)
            .font(Theme.Fonts.secondary)
            .foregroundStyle(Theme.textSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The instant tooltip beside the hovered rail icon — same second-layer
    /// card language as the flyouts, suppressed while a flyout is open
    /// (they share the slot beside the rail).
    @ViewBuilder
    private var railTipLayer: some View {
        if sidebarCollapsed, railPopover == nil, !serversPopoverShown,
           let tip = railTip {
            TipCard(text: tip.label)
                .offset(x: railWidth + 8, y: railTipTop(tip))
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// Vertical center of a rail row's tooltip: the rows stack from the
    /// panel top in 36pt steps (30pt button + 6 spacing), with the rule
    /// block (5pt + 6 spacing) between the top trio and the sections;
    /// the ~23pt tip card centers on the 30pt button.
    private func railTipTop(_ tip: RailTipItem) -> CGFloat {
        let rowTop = sidebarTuckTop + 14 + tip.row * 36
            + (tip.row >= 3 ? 11 : 0)
        return rowTop + 3
    }

    /// Hover wiring for one rail row — entering sets the tip, leaving
    /// clears it only if it's still ours (rows share one tip slot).
    private func railTipHover(_ item: RailTipItem) -> some ViewModifier {
        HoverAction { inside in
            if inside {
                railTip = item
            } else if railTip == item {
                railTip = nil
            }
        }
    }

    /// Aligns the flyout's top edge with the rail button that opened it.
    private func flyoutTop(for section: RailSection) -> CGFloat {
        let index: CGFloat = switch section {
        case .terminals: 0
        // Servers opens the shared servers flyout (`serversFlyoutLayer`),
        // not a rail popover — the case exists only for exhaustiveness.
        case .servers: 0
        case .projects: 1
        }
        // Panel top + inner padding (14), then the top four (30pt
        // buttons + 6pt spacings) and the rule block (5pt + 6 spacing)
        // sit above the first flyout button; each further row is 36pt.
        return sidebarTuckTop + 14 + 4 * 36 + 11 + index * 36
    }

    @ViewBuilder
    private func railIcon(_ section: RailSection) -> some View {
        switch section {
        case .terminals:
            LucideIcon("square-terminal", size: 15)
                .foregroundStyle(Theme.textSecondary)
        case .servers:
            ServerGlyph(color: Theme.textSecondary, size: 15)
        case .projects:
            LucideIcon("folder", size: 15)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    /// Collapse to the rail or expand back, as one eased slide.
    /// `staged: false` (the divider drag) is the quicker variant that
    /// sets both flags at once — a delayed flag mid-drag would fight the
    /// gesture's origin rebasing.
    private func setSidebarCollapsed(_ collapsed: Bool, staged: Bool = true) {
        guard collapsed != sidebarCollapsed else { return }
        railPopover = nil
        railOtherProjectsShown = false
        serversPopoverShown = false
        popoverServerID = nil
        updateSettings { $0.sidebarCollapsed = collapsed }
        guard staged else {
            withAnimation(.easeOut(duration: 0.15)) {
                sidebarCollapsed = collapsed
            }
            return
        }
        // One ease, no tuck-first step (2026-12-04; the down-then-left
        // choreography is gone at Aaron's request). Both the panel and
        // the rail run full height behind the titlebar plate.
        withAnimation(.easeInOut(duration: 0.28)) {
            sidebarCollapsed = collapsed
        }
    }

    private func toggleSidebarCollapse() {
        setSidebarCollapsed(!sidebarCollapsed)
    }

    /// Select from a rail popover: dismiss first, then route through the
    /// same `select(_:)` every other selection path uses.
    private func railSelect(_ target: SidebarSelection) {
        setRailPopover(nil)
        select(target)
    }

    @ViewBuilder
    private func railPopoverContent(_ section: RailSection) -> some View {
        switch section {
        case .terminals: terminalsPopover
        case .servers: serversPopover
        case .projects: projectsPopover
        }
    }

    /// Chrome shared by the rail popovers: a header with the section title
    /// and a count badge (no glyph — the rail button that opened it already
    /// is one), the rows (capped at 400pt, scrolling past that), and an
    /// optional pinned action footer.
    private func railPopoverPanel(
        title: String,
        count: Int,
        rowsHeight: CGFloat,
        width: CGFloat = 260,
        @ViewBuilder rows: () -> some View,
        @ViewBuilder footer: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // Same quiet treatment as the expanded sidebar's section
                // headers — the popover is the same section, restyled.
                Text(title.uppercased())
                    .font(Theme.Fonts.meta)
                    .kerning(0.5)
                    .foregroundStyle(Theme.heading)
                Spacer(minLength: 8)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.rowSelected))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 0) { rows() }
            }
            .scrollIndicators(.hidden)
            .frame(height: min(rowsHeight, 400))
            footer()
        }
        .frame(width: width)
        .padding(.bottom, 8)
    }

    /// A pinned popover footer: hairline, then an action row.
    private func railPopoverFooter(
        _ title: String, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 4) {
            Rectangle()
                .fill(Theme.borderSidebar)
                .frame(height: 1)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            PopoverRow(height: 30, action: action) { hovered in
                actionRowLabel(title: title, hovered: hovered)
            }
        }
    }

    /// A friendly empty state for a rail popover. Sized to
    /// `railEmptyStateHeight` — keep the two in step.
    private func railEmptyState(
        _ headline: String, _ subtext: String? = nil,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        VStack(spacing: 8) {
            icon()
            Text(headline)
                .font(Theme.Fonts.bodyMedium)
                .foregroundStyle(Theme.text)
            if let subtext {
                Text(subtext)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .frame(height: railEmptyStateHeight)
    }

    private var railEmptyStateHeight: CGFloat { 112 }

    /// The Terminals section as a popover — same rows, plus "New Terminal".
    private var terminalsPopover: some View {
        let tabCount = terminals.tabs.values.map(\.count).reduce(0, +)
        return railPopoverPanel(
            title: "Terminals",
            count: tabCount,
            rowsHeight: tabCount == 0 ? railEmptyStateHeight : CGFloat(tabCount) * 32
        ) {
            if terminalPaths.isEmpty {
                railEmptyState("No terminals open") {
                    LucideIcon("square-terminal", size: 22)
                        .foregroundStyle(Theme.heading)
                }
            }
            ForEach(terminalPaths, id: \.self) { path in
                let list = terminals.tabs[path] ?? []
                PopoverRow(height: 32, action: { railSelect(.project(path)) }) { hovered in
                    SidebarRow(
                        name: list.first.map { terminals.title(of: $0, base: name(of: path)) } ?? name(of: path),
                        hasTerminal: true,
                        hovered: hovered,
                        selected: highlightedSelection == .project(path),
                        onClose: { closeTerminal(path) }
                    )
                }
                .contextMenu {
                    if let main = list.first {
                        Button("Rename…") { promptRenameTerminal(path: path, tabID: main.id) }
                        Divider()
                    }
                    Button("Close Terminal", role: .destructive) { closeTerminal(path) }
                }
                ForEach(list.dropFirst()) { tab in
                    PopoverRow(
                        height: 32,
                        action: { railSelect(.shell(path: path, tab: tab.id)) }
                    ) { hovered in
                        SidebarRow(
                            name: terminals.title(of: tab, base: name(of: path)),
                            hasTerminal: true,
                            hovered: hovered,
                            selected: highlightedSelection == .shell(path: path, tab: tab.id),
                            onClose: { terminals.closeTab(path: path, tabID: tab.id) }
                        )
                    }
                    .contextMenu {
                        Button("Rename…") { promptRenameTerminal(path: path, tabID: tab.id) }
                        Divider()
                        Button("Close Terminal", role: .destructive) {
                            terminals.closeTab(path: path, tabID: tab.id)
                        }
                    }
                }
            }
        } footer: {
            // Deliberately leaves the flyout open — the new row appearing in
            // place is the action's feedback.
            railPopoverFooter("New") {
                runAction("new-terminal")
            }
        }
    }

    /// The Servers section as a popover. Clicking a row jumps to the
    /// server's project terminal (its popover detail doesn't fit inside
    /// another popover); the hover arrow still opens the browser.
    private var serversPopover: some View {
        let list = servers.devServers
        return railPopoverPanel(
            title: "Servers",
            count: list.count,
            rowsHeight: list.isEmpty ? railEmptyStateHeight : CGFloat(list.count) * 42
        ) {
            if list.isEmpty {
                railEmptyState(
                    "No dev servers running",
                    "Start one — npm run dev, vite — and it appears here with a health light."
                ) {
                    ServerGlyph(color: Theme.heading, size: 22)
                }
            } else {
                ForEach(list) { server in
                    PopoverRow(height: 42, action: {
                        setRailPopover(nil)
                        if let cwd = server.cwd {
                            select(.project(cwd))
                        } else {
                            Actions.openExternal(server.url)
                        }
                    }) { hovered in
                        ServerRow(
                            server: server,
                            health: servers.health[server.id],
                            hovered: hovered,
                            selected: false
                        )
                    }
                }
            }
        } footer: {
            EmptyView()
        }
    }

    /// The Projects section as a popover: the SAME rows as the expanded
    /// sidebar (`projectGroups` through `row(for:hovered:)`) — pinned
    /// projects, the line, worktrees and branches; no chats nest here,
    /// as in the sidebar. "Other projects" doesn't unfold in place: it
    /// opens a second card beside this one (`otherProjectsFlyout`),
    /// like a submenu (2026-12-07).
    private var projectsPopover: some View {
        let groups = projectGroups
        let list = groups.grouped
            ? groups.pinned + Self.otherProjectsFold
            : groups.pinned + groups.other
        let empty = store.pinnedProjects.isEmpty
        return railPopoverPanel(
            title: "Projects",
            count: store.pinnedProjects.count,
            rowsHeight: empty
                ? railEmptyStateHeight
                : list.reduce(0) { $0 + height(for: $1) }
        ) {
            if empty {
                railEmptyState(
                    "No projects yet",
                    "Add a repo or a folder of projects to build your library."
                ) {
                    LucideIcon("folder", size: 22)
                        .foregroundStyle(Theme.heading)
                }
            }
            projectPopoverRows(list)
        } footer: {
            railPopoverFooter("Add Project…") {
                setRailPopover(nil)
                addFolder()
            }
        }
    }

    /// Opens (or closes) the menu beside the expanded sidebar's row,
    /// top-aligned with it and pulled up when it would run off the
    /// window's bottom.
    private func toggleOtherProjectsFlyout() {
        if !railOtherProjectsShown,
           let view = otherProjectsAnchor.view,
           let content = view.window?.contentView {
            let rect = view.convert(view.bounds, to: nil)
            let rows = projectGroups.other.reduce(0) { $0 + height(for: $1) }
            // Header (~38) + rows (capped like every flyout) + bottom pad.
            let card = 38 + min(rows, 400) + 8
            let top = content.bounds.height - rect.maxY - 6
            otherProjectsFlyoutY = max(sidebarTuckTop, min(top, content.bounds.height - card - 12))
        }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            railOtherProjectsShown.toggle()
        }
    }

    /// The submenu card: every project that isn't pinned.
    private var otherProjectsFlyout: some View {
        let list = projectGroups.other
        return railPopoverPanel(
            title: "Other projects",
            count: list.filter {
                if case let .folder(path, _) = $0 { store.pinnedProjects.contains(path) } else { false }
            }.count,
            rowsHeight: list.reduce(0) { $0 + height(for: $1) }
        ) {
            projectPopoverRows(list)
        } footer: {
            EmptyView()
        }
    }

    private func projectPopoverRows(_ list: [SidebarEntry]) -> some View {
        ForEach(list) { entry in
            if case .action(key: Self.otherProjectsKey, let title) = entry {
                PopoverRow(height: height(for: entry), action: {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        railOtherProjectsShown.toggle()
                    }
                }) { hovered in
                    otherProjectsRow(
                        title: title,
                        hovered: hovered || railOtherProjectsShown || pinDropTarget == false
                    )
                    // Same anchor as the sidebar's row (only one of the
                    // two is ever mounted): the drag zones hang off it.
                    .background(PullHoverAnchorView(anchor: otherProjectsAnchor).allowsHitTesting(false))
                }
            } else {
                ProjectPopoverRow(
                    height: height(for: entry),
                    // Opening a project (or its hover actions) closes the
                    // flyout; branch rows act in place.
                    dismisses: { if case .folder = entry { true } else { false } }(),
                    onDismiss: { setRailPopover(nil) }
                ) { hovered in
                    row(for: entry, hovered: hovered)
                }
            }
        }
    }

    /// Opens the directory picker and registers the choice. A folder that is
    /// itself a project (has `.git`, `package.json`, an `.xcodeproj`, …) is
    /// pinned as a single row; anything else becomes a parent group whose
    /// subdirectories are listed. One button, both intents — and a project
    /// can never be exploded into its `src`/`node_modules` innards.
    private func addFolder() {
        // Any picked directory is a project — one row, never expanded.
        // Folders-of-projects get added one project at a time.
        guard let picked = Actions.pickDirectory(
            title: "Add a project",
            defaultPath: store.pinnedProjects.first
                .map { ($0 as NSString).deletingLastPathComponent }
        ) else { return }
        updateSettings {
            if !$0.pinnedProjects.contains(picked) {
                $0.pinnedProjects.append(picked)
            }
        }
        store.settingsChanged()
    }

    /// Begins renaming a terminal row inline in the sidebar — the row's
    /// name becomes an editable field prefilled with the current name.
    private func renameTerminal(path: String, tabID: UUID) {
        renameTarget = RenameTarget(path: path, tabID: tabID)
    }

    /// The row's field finished: commit (result) or cancel (nil), then hand
    /// the keyboard back to the selected terminal — the field stole it.
    private func finishInlineRename(path: String, tabID: UUID, result: String?) {
        guard renameTarget == RenameTarget(path: path, tabID: tabID) else { return }
        renameTarget = nil
        if let result {
            terminals.renameTab(
                path: path,
                tabID: tabID,
                to: result.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        if let selPath = selection?.projectPath {
            terminals.focusTerminal(path: selPath, tab: selection?.tabID)
        }
    }

    /// The name a row's rename field starts from: custom name if set, else
    /// the default it displays.
    private func currentRowName(path: String, tabID: UUID) -> String {
        terminals.tabs[path]?.first { $0.id == tabID }
            .map { terminals.title(of: $0, base: name(of: path)) } ?? name(of: path)
    }

    /// The topmost overlay tier: the capsule dialog (a true modal — it
    /// must dim the right sheet too, so it can't ride the flyout slots),
    /// with the first-launch onboarding takeover above everything.
    private var modalLayer: some View {
        ZStack {
            documentDialogLayer
            capsuleDialogLayer
            connectionsDialogLayer
            providerKeyDialogLayer
            mcpDialogLayer
            onboardingLayer
        }
    }

    /// A document opens as a dialog over the whole app: a dimmed scrim
    /// (click-away or Esc closes — edits autosave), and a rounded page
    /// 95% of the window tall, 95% wide up to 960pt.
    @ViewBuilder
    private var documentDialogLayer: some View {
        if let docTarget {
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.5)
                        .contentShape(Rectangle())
                        .onTapGesture { closeDocument() }
                    DocumentEditorView(
                        path: docTarget,
                        subtitle: documentSubtitle(docTarget),
                        onRename: { renameDocument(docTarget, to: $0) },
                        onClose: { closeDocument() }
                    )
                    .id(docTarget)
                    .frame(
                        width: min(geo.size.width * 0.95, 960),
                        height: geo.size.height * 0.95
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
                    .onExitCommand { closeDocument() }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .transition(.opacity)
        }
    }

    /// The Connections dialog: dimmed scrim, click-away or Esc closes.
    @ViewBuilder
    private var connectionsDialogLayer: some View {
        if let request = connectionsRequest {
            ZStack {
                Color.black.opacity(0.4)
                    .contentShape(Rectangle())
                    .onTapGesture { connectionsRequest = nil }
                ConnectionsDialog(
                    store: ConnectionStore.shared, project: request.path,
                    focus: request.service, onClose: { connectionsRequest = nil }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    /// The MCP servers dialog: dimmed scrim, click-away or Esc closes.
    @ViewBuilder
    private var mcpDialogLayer: some View {
        if let path = mcpDialogPath {
            ZStack {
                Color.black.opacity(0.4)
                    .contentShape(Rectangle())
                    .onTapGesture { mcpDialogPath = nil }
                MCPServersDialog(store: mcp, path: path, onClose: { mcpDialogPath = nil })
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    /// The provider API-key dialog: same traditional modal chrome as the
    /// capsule dialog — dimmed scrim, click-away or Esc cancels.
    @ViewBuilder
    private var providerKeyDialogLayer: some View {
        if let provider = providerAuth.keyPrompt {
            ZStack {
                Color.black.opacity(0.25)
                    .contentShape(Rectangle())
                    .onTapGesture { providerAuth.keyPrompt = nil }
                ProviderKeyDialog(
                    provider: provider,
                    onSave: { key in
                        providerAuth.setKey(key, for: provider.id)
                        providerAuth.keyPrompt = nil
                    },
                    onCancel: { providerAuth.keyPrompt = nil }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var onboardingLayer: some View {
        if showOnboarding {
            OnboardingView {
                withAnimation(.easeOut(duration: 0.25)) { showOnboarding = false }
                updateSettings { $0.onboardingSeen = true }
                // Once the overlay has faded onto the aligned empty-state
                // system, slide the sidebar in around it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(.spring(duration: 0.6, bounce: 0.12)) {
                        sidebarRevealed = true
                    }
                }
            }
            .transition(.opacity)
        }
    }


    /// Clones a repo into the projects folder — visibly, in the home shell,
    /// so credential prompts and progress land where the user can see them —
    /// then pins the result when the clone finishes.
    private func cloneRepository() {
        guard let url = promptForText(
            title: "Clone Repository",
            message: "HTTPS or SSH URL. Houston clones it into "
                + "\(cloneParent) and adds it to Projects.",
            placeholder: "git@github.com:user/repo.git"
        ), !url.isEmpty else { return }
        let name = Self.repoName(from: url)
        guard !name.isEmpty else { return }
        let parent = cloneParent
        try? FileManager.default.createDirectory(
            atPath: parent, withIntermediateDirectories: true
        )
        let dest = parent + "/" + name
        select(.project(NSHomeDirectory()))
        // Single-quoted, not double — a pasted URL with `$(…)` must not
        // execute when the line lands in the shell.
        let safeURL = url.strippingTerminalControls.shellQuoted
        let safeDest = dest.strippingTerminalControls.shellQuoted
        terminals.send("git clone \(safeURL) \(safeDest)\n", to: NSHomeDirectory())
        Task {
            for _ in 0..<90 {
                try? await Task.sleep(for: .seconds(2))
                if FileManager.default.fileExists(atPath: dest + "/.git") {
                    pinProject(dest)
                    return
                }
            }
        }
    }

    /// Where clones land: the first configured folder, else ~/Apps.
    private var cloneParent: String {
        store.projectsDirs.first ?? "~/Apps".expandingTildePath
    }

    /// "git@github.com:user/repo.git" / "https://…/repo.git" → "repo".
    private static func repoName(from url: String) -> String {
        var tail = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while tail.hasSuffix("/") { tail.removeLast() }
        let afterColon = tail.split(separator: ":").last.map(String.init) ?? tail
        let last = afterColon.split(separator: "/").last.map(String.init) ?? afterColon
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    /// Pin a single project into the Projects section.
    private func pinProject(_ path: String) {
        updateSettings {
            if !$0.pinnedProjects.contains(path) { $0.pinnedProjects.append(path) }
        }
        store.settingsChanged()
    }

    /// One-line modal text prompt (branch names, clone URLs).
    private func promptForText(
        title: String, message: String, placeholder: String
    ) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The sidebar's one action row — "New" (a home-folder shell) while
    /// no terminal is open. Every click opens another shell: the first
    /// becomes the home terminal, the rest nest under it as "~ · N" tabs.
    private func runAction(_ key: String) {
        guard key == "new-terminal" else { return }
        let home = NSHomeDirectory()
        if terminals.hasPane(for: home), let tab = terminals.newTab(in: home) {
            select(.shell(path: home, tab: tab.id))
        } else {
            select(.project(home))
        }
    }

    /// Shared chrome for the "+ New" / "+ Add" rows.
    /// The "Other projects" row: the sidebar's fold, and the rail
    /// flyout's submenu opener.
    private func otherProjectsRow(title: String, hovered: Bool) -> some View {
        HStack(spacing: 9) {
            LucideIcon("folder", size: 14)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18, height: 18)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(Theme.text.opacity(0.85))
                .lineLimit(1)
            Spacer(minLength: 0)
            LucideIcon("chevron-right", size: 13)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18, height: 18)
        }
        .padding(.vertical, 2)
        .modifier(RowChrome(hovered: hovered, selected: false))
        .contentShape(Rectangle())
    }

    private func actionRowLabel(
        title: String, hovered: Bool, icon: String = "plus"
    ) -> some View {
        HStack(spacing: 8) {
            LucideIcon(icon, size: 13)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 16, height: 16)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .modifier(RowChrome(hovered: hovered, selected: false))
        .contentShape(Rectangle())
    }


    /// New Chat, New Terminal, Servers — a plain list at the TOP
    /// of the sidebar (2026-09-21 — the tile grid is gone; these read
    /// like the table's own rows). Servers opens the right
    /// sheet; New Chat opens a project-less chat (home stands in for its
    /// path until the composer's chip sets one); New Terminal opens the
    /// home shell — the standing affordance now that an empty Terminals
    /// section no longer renders.
    /// Horizontal inset NSTableView's `.fullWidth` style puts on each cell.
    private static let tableCellInset: CGFloat = 6

    private var sidebarTopCluster: some View {
        VStack(spacing: 2) {
            TopListRow(
                icon: "square-pen",
                label: "New Chat",
                // The home terminal shares the home-path workspace; only
                // the CHAT surface on it is "New Chat" (2026-09-27).
                active: chatTarget == ChatTarget(
                    path: NSHomeDirectory(), sessionFile: nil)
                    && !detailShowsTerminal,
                help: "Start a new chat",
                action: {
                    closeHistory()
                    chatTarget = ChatTarget(
                        path: NSHomeDirectory(), sessionFile: nil)
                }
            )
            TopListRow(
                icon: "square-terminal",
                label: "New Terminal",
                help: "Open a terminal",
                action: { runAction("new-terminal") }
            )
            // Reminders live in the titlebar strip beside the bell —
            // see `remindersStripButton`.
            TopListRow(
                icon: "server",
                label: "Servers",
                active: serversPopoverShown,
                serverIcon: true,
                count: servers.devServers.count,
                help: "Dev servers",
                action: {
                    popoverServerID = nil
                    serversPopoverShown.toggle()
                }
            )
            // The servers flyout is a CUSTOM card (no NSPopover — its
            // edge arrow is unwanted), anchored to this row: the anchor
            // resolves in the ROOT's coordinate space at the overlay, so
            // the card lands beside the row regardless of clipping,
            // padding, or safe-area shifts along the way.
            .anchorPreference(key: SidebarFlyoutAnchorKey.self, value: .bounds) {
                ["servers": $0]
            }
            TopListRow(
                icon: "history",
                label: "History",
                active: showHistory,
                help: "What you were last working on, project by project",
                action: { toggleHistory() }
            )
        }
        // The table's `.fullWidth` style insets every cell 6pt from the
        // scroll view's edges before RowChrome's own `rowInset` applies
        // (measured: the PROJECTS header, padded 10, lands at x=16). A
        // free-standing row gets no such inset, so match it here — icons
        // and labels line up with the project rows below (2026-09-25).
        .padding(.horizontal, Self.tableCellInset)
        // One section gap's worth before the table — the same 20pt a
        // header box puts between the table's own sections.
        .padding(.bottom, 20)
    }

    /// The server list: running then stopped, each row handed to
    /// `onOpen` — the right sheet pushes its server page, the sidebar
    /// popover pushes in place.
    private func serversListPanel(onOpen: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !servers.devServers.isEmpty {
                sheetSectionLabel("RUNNING")
                ForEach(servers.devServers, id: \.id) { server in
                    SheetListRow(
                        title: server.project ?? server.command,
                        subtitle: "localhost:" + String(server.port),
                        onTap: { onOpen(server.id) },
                        icon: { ServerGlyph(color: Theme.dotActive, size: 15) }
                    )
                    .contextMenu {
                        Button("Open in Browser") {
                            Actions.openExternal(server.url)
                        }
                        if let cwd = server.cwd {
                            Button("Open Terminal Here") {
                                _ = terminals.pane(for: cwd)
                                selection = .project(cwd)
                            }
                            Button("Reveal in Finder") {
                                Actions.revealInFinder(path: cwd)
                            }
                        }
                        Divider()
                        Button("Stop Server") { Actions.killPid(server.pid) }
                    }
                }
            }
            sheetSectionLabel("STOPPED")
            if servers.recents.isEmpty {
                Text("No stopped servers")
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            } else {
                ForEach(servers.recents, id: \.id) { recent in
                    SheetListRow(
                        title: recent.name,
                        subtitle: "was localhost:" + String(recent.port),
                        titleTint: Theme.textSecondary,
                        onTap: { onOpen(recent.id) },
                        icon: { ServerGlyph(color: Theme.textSecondary, size: 15) }
                    )
                    .contextMenu {
                        Button("Open Terminal Here") {
                            _ = terminals.pane(for: recent.projectPath)
                            selection = .project(recent.projectPath)
                        }
                        Button("Reveal in Finder") {
                            Actions.revealInFinder(path: recent.projectPath)
                        }
                        Divider()
                        // Temporary by design: the row returns the next
                        // time a server runs (and stops) in this project.
                        Button("Remove") {
                            if rightPanel == .server(recent.id) {
                                closeRightPanel()
                            }
                            servers.removeRecent(recent.id)
                        }
                    }
                }
                Color.clear.frame(height: 6)
            }
        }
    }

    // MARK: - Sidebar popovers (Reminders / Servers)

    /// The servers flyout (2026-09-22 mock): a CUSTOM card beside the
    /// sidebar's Servers row — no NSPopover, so no edge arrow. Page one
    /// lists ACTIVE servers only; a click pushes the server's compact
    /// card (back circle + name header, Browser/Inspector rows, sharing
    /// toggles, Stop). No scrolling, no pinning, no remove — the flyout
    /// is unassociated with the right sheet.
    /// Root overlay: resolves the sidebar rows' anchors into the root's
    /// coordinate space and floats the open card beside its row.
    @ViewBuilder
    func sidebarFlyoutsResolved(_ anchors: [String: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if serversPopoverShown, let anchor = anchors["servers"] {
                    serversFlyoutLayer(proxy[anchor])
                }
                if remindersPopoverShown, let anchor = anchors["reminders"] {
                    remindersFlyoutLayer(proxy[anchor], in: proxy.size)
                }
                if let sid = subServerFlyoutID,
                   let anchor = anchors["subserver:" + sid]
                       ?? anchors["barchip:servers"] {
                    subServerFlyoutLayer(
                        proxy[anchor], sid, in: proxy.size,
                        // No row anchor means the bar chip opened it.
                        fromBar: anchors["subserver:" + sid] == nil
                    )
                }
                if let item = barDropdown, let path = chatTarget?.path,
                   let anchor = anchors["barchip:" + item.rawValue] {
                    barDropdownLayer(
                        proxy[anchor], item, path: path, in: proxy.size
                    )
                }
            }
        }
    }

    /// A bar chip's dropdown: shadcn popover chrome (tight padding,
    /// card fill, hairline, soft shadow) holding the item's rows, headed
    /// by its label and the EXPAND control that moves the item into the
    /// side panel.
    private func barDropdownLayer(
        _ chipFrame: CGRect, _ item: WorkspaceItem, path: String,
        in bounds: CGSize
    ) -> some View {
        let width: CGFloat = 260
        // Straight down from the chip: centered on it, only nudged
        // sideways when the window edge would clip it.
        let x = min(max(12, chipFrame.midX - width / 2), bounds.width - width - 12)
        return ZStack(alignment: .topLeading) {
            // The click-away catcher starts BELOW the top bar: over the
            // bar it swallowed hover and clicks, so with a menu open the
            // other chips went dead. They stay live now (another chip
            // swaps the menu, the same one closes it).
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(Theme.quick) { barDropdown = nil }
                }
                .padding(.top, chipFrame.maxY)
            VStack(alignment: .leading, spacing: 2) {
                // Same header grammar and control size as the side
                // panel's module cards: caps title, then the square
                // add + move controls in the corner.
                HStack(spacing: 6) {
                    Text(item.rawValue.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .kerning(0.8)
                        .foregroundStyle(Theme.heading)
                        .padding(.leading, 8)
                    Spacer(minLength: 8)
                    // Branches has no "+": New Worktree lives in the
                    // branch row's menu.
                    if item == .branches {
                        PanelControlButton(
                            icon: "ellipsis", help: "Options",
                            action: { popBranchOptions(path) }
                        )
                    } else {
                        PanelControlButton(
                            icon: "plus", help: addHelp(item),
                            action: {
                                withAnimation(Theme.quick) { barDropdown = nil }
                                addAction(item, path: path)
                            }
                        )
                    }
                    // No panel to move into while the window is too
                    // narrow for one.
                    if !workspacePanelSuppressed {
                        PanelControlButton(
                            icon: "pin", help: "Pin to the side panel",
                            action: {
                                withAnimation(sheetSpring) {
                                    barDropdown = nil
                                    moveToPanel(item)
                                }
                            }
                        )
                    }
                }
                .frame(height: 28)
                // Its controls' tips hang below, over the rows.
                .zIndex(1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        dropdownRows(item, path: path)
                    }
                }
                .hiddenScrollbar()
                .frame(maxHeight: 340)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
            .frame(width: width)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusFloat)
                    .fill(Theme.menuFill)
                    .shadow(
                        color: Theme.floatShadowColor,
                        radius: Theme.floatShadowRadius,
                        x: 0, y: Theme.floatShadowY
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusFloat)
                    .strokeBorder(Theme.borderSidebar, lineWidth: 1)
            )
            .offset(x: x, y: chipFrame.maxY + 8)
            .transition(.opacity.combined(with: .offset(y: -6)))
        }
    }

    /// The dropdown's rows — same row grammar as the side panel, with
    /// every action also dismissing the dropdown (except a server row,
    /// which hands off to the server card anchored at the chip).
    @ViewBuilder
    private func dropdownRows(_ item: WorkspaceItem, path: String) -> some View {
        switch item {
        case .branches:
            branchesModule(path)
        case .servers:
            let live = servers.devServers.filter { $0.cwd == path }
            if live.isEmpty {
                SubSidebarRow(
                    title: "Start server", dot: Theme.dotIdle,
                    muted: true, selected: false
                ) {
                    withAnimation(Theme.quick) { barDropdown = nil }
                    startProjectDevServer(path)
                }
            }
            ForEach(live, id: \.id) { server in
                SubSidebarRow(
                    title: "Localhost:" + String(server.port),
                    dot: Theme.dotActive,
                    selected: subServerFlyoutID == server.id
                ) {
                    // Hand off to the server card; it anchors at the
                    // chip once the dropdown goes.
                    withAnimation(Theme.quick) {
                        barDropdown = nil
                        subServerFlyoutID = server.id
                    }
                }
            }
        case .terminals:
            if (terminals.tabs[path] ?? []).isEmpty {
                dropdownEmpty("No terminals open")
            }
            ForEach(terminals.tabs[path] ?? [], id: \.id) { tab in
                let isMain = terminals.tabs[path]?.first?.id == tab.id
                SubSidebarRow(
                    title: terminals.title(of: tab, base: name(of: path)),
                    selected: false
                ) {
                    withAnimation(Theme.quick) { barDropdown = nil }
                    select(isMain
                        ? .project(path) : .shell(path: path, tab: tab.id))
                }
            }
        case .chats:
            if listedChats(for: path).isEmpty {
                dropdownEmpty("No chats yet")
            }
            ForEach(listedChats(for: path)) { ref in
                SubSidebarRow(
                    title: chatTitler.displayTitle(ref),
                    busy: {
                        guard let phase = ChatSessionHub.shared
                            .sessions[ref.filePath]?.phase else { return false }
                        return phase != .idle
                    }(),
                    selected: docTarget == nil && inboxTarget == nil && !terminalSurfaceShowing
                        && chatTarget?.sessionFile == ref.filePath
                ) {
                    withAnimation(Theme.quick) { barDropdown = nil }
                    openChat(project: path, file: ref.filePath)
                }
            }
            CreateRow(title: "New chat") {
                withAnimation(Theme.quick) { barDropdown = nil }
                newChat(in: path)
            }
        case .inbox:
            inboxRows(path, dismiss: true)
        case .docs:
            docRows(path, dismiss: true)
        case .mcps:
            mcpRows(path, dismiss: true)
        }
    }

    private func dropdownEmpty(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
    }

    /// A running server's card, floated beside its anchor. Anchors near
    /// the right edge (the workspace panel's rows, the bar chips) open
    /// to the LEFT of the anchor; only when neither side fits does it
    /// drop below, right-aligned.
    private func subServerFlyoutLayer(
        _ rowFrame: CGRect, _ sid: String, in bounds: CGSize,
        fromBar: Bool = false
    ) -> some View {
        let cardWidth: CGFloat = 300
        let rightX = rowFrame.maxX + 10
        let leftX = rowFrame.minX - cardWidth - 10
        let x: CGFloat
        let y: CGFloat
        if fromBar {
            // Opened from the top bar chip: straight down, centered on
            // it, like every other bar menu.
            x = min(max(12, rowFrame.midX - cardWidth / 2), bounds.width - cardWidth - 12)
            y = rowFrame.maxY + 8
        } else if rightX + cardWidth + 12 <= bounds.width {
            x = rightX
            y = max(8, rowFrame.minY - 8)
        } else if leftX >= 12 {
            x = leftX
            y = max(8, rowFrame.minY - 8)
        } else {
            x = min(rowFrame.maxX, bounds.width - 12) - cardWidth
            y = rowFrame.maxY + 8
        }
        return ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { subServerFlyoutID = nil }
                // Opened from the bar: leave the bar live above it.
                .padding(.top, fromBar ? rowFrame.maxY : 0)
            Group {
                if let server = liveServer(for: sid) {
                    ServerFlyoutCard(
                        server: server, share: share, relay: relay,
                        onMoveToPanel: fromBar ? {
                            withAnimation(sheetSpring) {
                                subServerFlyoutID = nil
                                moveToPanel(.servers)
                            }
                        } : nil
                    )
                } else {
                    rightSheetPlaceholder("This server is no longer listening.")
                }
            }
            .padding(18)
            .frame(width: 300)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusFloat)
                    .fill(Theme.menuFill)
                    .shadow(
                        color: Theme.floatShadowColor,
                        radius: Theme.floatShadowRadius,
                        x: 0, y: Theme.floatShadowY
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusFloat)
                    .strokeBorder(Theme.borderSidebar, lineWidth: 1)
            )
            .offset(x: x, y: y)
            .transition(.opacity.combined(with: .offset(x: -8)))
        }
    }

    /// The reminders flyout: same card chrome and placement grammar as
    /// the servers flyout. The card may run to ~80% of the window's
    /// height before its list scrolls.
    private func remindersFlyoutLayer(
        _ rowFrame: CGRect, in bounds: CGSize
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { remindersPopoverShown = false }
            remindersPopoverContent(maxHeight: bounds.height * 0.8)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .fill(Theme.menuFill)
                        .shadow(
                            color: Theme.floatShadowColor,
                            radius: Theme.floatShadowRadius,
                            x: 0, y: Theme.floatShadowY
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                )
                // Straight below the strip glyph, left edges aligned.
                .offset(
                    x: max(8, rowFrame.minX - 4),
                    y: rowFrame.maxY + 8
                )
                .transition(.opacity.combined(with: .offset(y: -8)))
        }
    }

    @ViewBuilder
    private func serversFlyoutLayer(_ rowFrame: CGRect) -> some View {
        if serversPopoverShown {
            ZStack(alignment: .topLeading) {
                // Scrim: any click outside dismisses (and is consumed).
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        serversPopoverShown = false
                        popoverServerID = nil
                    }
                Group {
                    if let sid = popoverServerID,
                       let server = liveServer(for: sid) {
                        ServerFlyoutCard(
                            server: server, share: share, relay: relay,
                            onBack: {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    popoverServerID = nil
                                }
                            }
                        )
                    } else {
                        serversFlyoutList
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .frame(width: 300)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .fill(Theme.menuFill)
                        .shadow(
                            color: Theme.floatShadowColor,
                            radius: Theme.floatShadowRadius,
                            x: 0, y: Theme.floatShadowY
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                )
                .offset(
                    x: rowFrame.maxX + 10,
                    y: max(8, rowFrame.minY - 8)
                )
                .transition(.opacity.combined(with: .offset(x: -8)))
            }
        }
    }

    /// Page one: active servers only — name over its green localhost
    /// address, chevron trailing.
    private var serversFlyoutList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Servers")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.bottom, 8)
            if servers.devServers.isEmpty {
                // Empty state: glyph in a soft tile, a title, one line on
                // how a server gets here. Centered in the card.
                VStack(spacing: 10) {
                    ServerGlyph(color: Theme.textSecondary, size: 18)
                        .frame(width: 40, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                                .fill(Theme.buttonFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                                .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                        )
                    VStack(spacing: 4) {
                        Text("No servers running")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Start a dev server in any terminal and it shows up here.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            ForEach(servers.devServers, id: \.id) { server in
                ServerFlyoutListRow(server: server) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        popoverServerID = server.id
                    }
                }
            }
        }
    }

    /// The reminders popover: the tracked obligations, compact.
    private func remindersPopoverContent(maxHeight: CGFloat) -> some View {
        RemindersMenuList(tracked: tracked, maxHeight: maxHeight)
            .frame(width: 300)
    }

    /// All that's left at the bottom: the update pill, when there is one.
    @ViewBuilder
    private var sidebarFooter: some View {
        if let update = updates.available {
            HStack {
                UpdatePill(version: update.version, busy: installer.isBusy) {
                    installer.requestInstall(update)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Settings

    /// Footer gear: appearance (System/Light/Dark) and the terminal's theme,
    /// straight from ghostty's catalog. A bare glyph on the rail; an
    /// icon+label row in the expanded footer's stack.
    private func settingsMenu(labeled: Bool = false) -> some View {
        Menu {
            Picker("Appearance", selection: appearanceBinding) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            .pickerStyle(.inline)

            // The catalog is ~485 themes — a submenu ran past the screen and
            // couldn't be searched. A Button here dismisses the menu, then
            // the popover below opens on the gear.
            Button("Terminal Theme…") {
                setThemePicker(true)
            }

            Button("Accent Color…") {
                showChatColors = true
            }

            Divider()

            Section("Status Bar") {
                Toggle("Hide", isOn: statusBarCollapsedBinding)
                Toggle("Disable", isOn: statusBarDisabledBinding)
                Menu("Items") {
                    Toggle("Model", isOn: statusBarItemBinding("model"))
                    Toggle("Context", isOn: statusBarItemBinding("context"))
                    Toggle("Cost", isOn: statusBarItemBinding("cost"))
                    Toggle("MCP", isOn: statusBarItemBinding("mcp"))
                    Toggle("Peak Hours", isOn: statusBarItemBinding("peak"))
                    Toggle("Rate Limits", isOn: statusBarItemBinding("limits"))
                }
            }

            Divider()

            if statusFeedInstalled {
                Button("Disable Claude Status Bar") {
                    StatusLineFeed.restore()
                    statusFeedInstalled = false
                }
            } else {
                Button("Enable Claude Status Bar…") {
                    showStatusPrompt = true
                }
            }

            if notifyInstalled {
                Button("Disable Needs-You Notifications") {
                    NotifyFeed.restore()
                    notifyInstalled = false
                }
                // Hooks are feeding events but macOS is holding the banners.
                if notify.bannersBlocked {
                    Button("Allow Notifications in System Settings…") {
                        NotifyStore.openSystemNotificationSettings()
                    }
                } else if notify.authorization == .notDetermined {
                    Button("Allow Notifications…") {
                        notify.requestAuthorization { granted in
                            if !granted { showNotifyDenied = true }
                        }
                    }
                }
            } else {
                Button("Notify When Claude Needs You…") {
                    showNotifyPrompt = true
                }
            }

            Divider()

            Button("Show Onboarding") {
                withAnimation(.easeOut(duration: 0.3)) {
                    showOnboarding = true
                    sidebarRevealed = false
                }
            }
            Button("Check for Updates…") {
                UpdateChecker.shared.checkInteractively()
            }
        } label: {
            GearLabel(labeled: labeled)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Appearance and terminal theme")
    }

    private var statusBarDisabledBinding: Binding<Bool> {
        Binding(
            get: { settings.statusBarDisabled },
            set: { disabled in updateSettings { $0.statusBarDisabled = disabled } }
        )
    }

    private var statusBarCollapsedBinding: Binding<Bool> {
        Binding(
            get: { settings.statusBarCollapsed },
            set: { collapsed in updateSettings { $0.statusBarCollapsed = collapsed } }
        )
    }

    /// On/off for one status-bar item — stored inverted (hidden list), so an
    /// absent key means visible.
    private func statusBarItemBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { !settings.statusBarHiddenItems.contains(key) },
            set: { visible in
                updateSettings {
                    $0.statusBarHiddenItems.removeAll { $0 == key }
                    if !visible { $0.statusBarHiddenItems.append(key) }
                }
            }
        )
    }

    private var appearanceBinding: Binding<String> {
        Binding(
            get: { settings.appearance },
            set: { mode in
                updateSettings { $0.appearance = mode }
                NSApp.appearance = settings.nsAppearance
            }
        )
    }

    private var terminalThemeBinding: Binding<String> {
        Binding(
            get: { settings.terminalTheme },
            set: { name in
                updateSettings { $0.terminalTheme = name }
                terminals.applyTerminalTheme(named: name)
            }
        )
    }

    /// Read-modify-write so a stale in-memory copy never clobbers fields
    /// another path (or session) wrote meanwhile.
    private func updateSettings(_ mutate: (inout HoustonSettings) -> Void) {
        var s = HoustonSettings.read()
        mutate(&s)
        HoustonSettings.write(s)
        settings = s
    }

    // MARK: - Detail column

    private var detailColumn: some View {
        VStack(spacing: 0) {
            // The empty state stands alone — no title bar over it. Chat
            // mode drops the terminal chrome too: the action bar and
            // status bar are the terminal's, not the chat's.
            if selection != nil, chatTarget == nil {
                topPanel
                    // Gaps between the header's controls are dead chrome —
                    // clicking them dismisses a floating sheet. The buttons
                    // themselves win their own clicks first.
                    .contentShape(Rectangle())
                    .onTapGesture { closeFloatingSheet() }
            }
            detailContent
            // The bar keeps its place under every open pane — including
            // the workspace's terminal surface; its components only
            // appear while a session runs. Only the chat surface goes
            // without it.
            if chatTarget == nil || detailShowsTerminal,
               let path = selection?.projectPath, terminals.hasPane(for: path),
               chatTarget == nil || chatTarget?.path == path,
               !settings.statusBarDisabled {
                let snapshot = activeSnapshot
                StatusBarView(
                    snapshot: snapshot,
                    collapsed: statusBarCollapsedBinding,
                    mcp: mcp.statuses[path],
                    mcpAuthInFlight: mcp.authInFlight,
                    onSelectModel: { modelArg in
                        // Claude sessions target the exact pane the feed
                        // payload came from; other harnesses get the command
                        // typed into the project's focused pane.
                        if let snapshot {
                            switchModel(to: modelArg, snapshot: snapshot)
                        } else {
                            terminals.send("/model \(modelArg)\n", to: path)
                        }
                    },
                    onSelectEffort: { level in
                        if let snapshot {
                            sendToSnapshotPane("/effort \(level)\n", snapshot: snapshot)
                        } else {
                            terminals.send("/effort \(level)\n", to: path)
                        }
                    },
                    onManageMCP: {
                        if let snapshot { sendToSnapshotPane("/mcp\n", snapshot: snapshot) }
                    },
                    onOpenMCPDialog: { mcpDialogPath = path },
                    onRefreshMCP: { mcp.refresh(path: path) },
                    onAuthenticateMCP: { mcp.login(server: $0, path: path) },
                    onLogoutMCP: { mcp.logout(server: $0, path: path) },
                    hiddenItems: Set(settings.statusBarHiddenItems),
                    sessionRunning: terminals.agents[path] != nil,
                    agent: terminals.agents[path],
                    projectPath: path
                )
                .onAppear { mcp.refreshIfStale(path: path) }
            }
        }
        // No band, no card (2026-09-14): the root background already IS
        // the content's surface (chromeBackground), so the header and
        // status bar float directly over it.
    }

    /// The feed snapshot the status bar shows: the freshest one among the
    /// displayed tab's panes, gated on an agent actually running so a
    /// leftover dump can't outlive its session. Nil hides the bar.
    private var activeSnapshot: StatusLineSnapshot? {
        guard let path = selection?.projectPath,
              terminals.agents[path] != nil,
              let list = terminals.tabs[path] else { return nil }
        let tab = selection?.tabID.flatMap { id in list.first { $0.id == id } } ?? list.first
        return (tab?.panes ?? [])
            .compactMap { statusFeed.snapshots[$0.id.uuidString] }
            .max { $0.updatedAt < $1.updatedAt }
    }

    /// Title + path on the left, actions on the right. Replaces
    /// `navigationTitle` + `.toolbar` entirely, so controls sit where we put
    /// them rather than where the system decides.
    private var topPanel: some View {
        HStack(alignment: .center, spacing: 10) {
            // Title and path share one row (not stacked): this keeps the
            // lockup a single line low enough that it never collides with
            // the fixed collapse/gear/bell controls, collapsed or not.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(headerTitle)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let subtitle = headerSubtitle {
                    Text(subtitle)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textPath)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
            }

            Spacer(minLength: 8)

            if let path = selection?.projectPath, terminals.hasPane(for: path) {
                headerActions(for: path)
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 16)
        // Sits clear of the fixed collapse/gear/bell strip (~48pt tall) so
        // the one-row title never crowds it, collapsed or expanded.
        .padding(.top, 28)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func headerActions(for path: String) -> some View {
        // Skills only exist inside an agent session, so the button appears
        // with the agent and leaves with it.
        if terminals.agents[path] != nil {
            Button {
                toggleRightPanel(.skills)
            } label: {
                Text("Skills")
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(HeaderButtonChrome(active: rightPanel == .skills))
            .help("Apply a skill to this session")
        }

        // Split launch button: the menu picks the agent, play starts it.
        // Uninstalled harnesses are listed too — picking one offers to run
        // its install command instead of silently failing.
        launchButton(for: path)
        // No header ✕ — terminals close from their sidebar rows (hover ✕,
        // context menu) or by the shell exiting.
    }

    private func launchButton(for path: String) -> some View {
        HStack(spacing: 6) {
            Button {
                guard !agentMenuOpen, let anchor = agentMenuBox.view else { return }
                agentMenuOpen = true
                DispatchQueue.main.async {
                    agentMenu().popUp(
                        positioning: nil,
                        at: NSPoint(x: -12, y: -6),
                        in: anchor
                    )
                    agentMenuOpen = false
                }
            } label: {
                HStack(spacing: 6) {
                    Text(launchAgent.shortLabel)
                        .font(Theme.Fonts.bodyMedium)
                        .foregroundStyle(Theme.text)
                    LucideIcon("chevron-down", size: 10)
                        .foregroundStyle(Theme.text.opacity(0.75))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(MenuAnchorReader(box: agentMenuBox))

            Rectangle()
                .fill(Theme.buttonStroke)
                .frame(width: 1, height: 30)

            Button {
                if terminals.installedAgents.contains(launchAgent) {
                    terminals.start(launchAgent, in: path)
                } else {
                    pendingInstall = launchAgent
                }
            } label: {
                LucideIcon("play", size: 13)
                    .foregroundStyle(Theme.text)
                    .frame(width: 24, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Run \(launchAgent.label) in this project's shell")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .modifier(HeaderButtonChrome(active: agentMenuOpen))
        .alert(
            "Install \(pendingInstall?.label ?? "")?",
            isPresented: Binding(
                get: { pendingInstall != nil },
                set: { if !$0 { pendingInstall = nil } }
            ),
            presenting: pendingInstall
        ) { agent in
            Button("Install") {
                launchAgent = agent
                terminals.install(agent, in: path)
            }
            Button("Cancel", role: .cancel) {}
        } message: { agent in
            Text(
                "\(agent.label) isn't installed. Houston will run:\n\n"
                + (terminals.installCommand(for: agent) ?? "")
                + "\n\nin this project's shell."
            )
        }
    }

    /// The harness picker's menu: installed agents plain, uninstalled ones
    /// marked and routed to the install prompt.
    private func agentMenu() -> NSMenu {
        let menu = NSMenu()
        for agent in CodingAgent.launchable {
            if terminals.installedAgents.contains(agent) {
                menu.addItem(ClosureMenuItem(agent.label) { launchAgent = agent })
            } else {
                let item = ClosureMenuItem(agent.label) { pendingInstall = agent }
                item.image = SVGIcon.template(named: "lucide/circle-arrow-down")
                menu.addItem(item)
            }
        }
        return menu
    }

    private var headerTitle: String {
        switch selection {
        case let .project(path):
            terminals.tabs[path]?.first
                .map { terminals.title(of: $0, base: name(of: path)) } ?? name(of: path)
        case let .shell(path, tab):
            terminals.tabs[path]?.first { $0.id == tab }
                .map { terminals.title(of: $0, base: name(of: path)) } ?? name(of: path)
        case .none: "Houston"
        }
    }

    private var headerSubtitle: String? {
        switch selection {
        case let .project(path), let .shell(path, _): path
        case .none: nil
        }
    }

    /// True while the detail surface is a chat (sky, draft, or
    /// transcript) — i.e. a composer is mounted to receive a drop. The
    /// same test `detailContent` makes when it picks the terminal card.
    /// A drop for the active chat landed while something else filled
    /// the detail (a terminal, a history page, an inbox item): bring the
    /// chat back so its composer mounts and takes the staged file.
    private func revealChatForDrop() {
        guard let chatTarget else { return }
        if historyShowing { closeHistory() }
        if !chatSurfaceShowing() || inboxTarget != nil {
            showChatSurface(chatTarget.path)
        }
    }

    private func chatSurfaceShowing() -> Bool {
        guard let chatTarget else { return false }
        if detailShowsTerminal, let path = selection?.projectPath,
           path == chatTarget.path, terminals.hasPane(for: path) {
            return false
        }
        return true
    }

    @ViewBuilder
    private var detailContent: some View {
        if let ref = branchHistory {
            BranchHistoryPage(
                repo: ref.repo, branch: ref.name,
                projectName: displayProjectName(ref.repo),
                pulls: branchPulls.pulls(project: ref.repo, branch: ref.name),
                onOpenProject: { openProjectChats(ref.repo) },
                onRunInTerminal: { command in
                    branchHistory = nil
                    runGit(command, in: ref.repo, execute: true)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if showHistory {
            historyPage
        } else {
            workspaceContent
        }
    }

    /// What every project was last up to: one timeline by day, or
    /// grouped by project (2026-12-09).
    private var historyPage: some View {
        HistoryPage(
            store: workHistory,
            projects: store.pinnedProjects,
            displayName: { displayProjectName($0) },
            chats: { path in
                listedChats(for: path).map {
                    (chatTitler.displayTitle($0), $0.filePath, $0.modified)
                }
            },
            pulls: { path in
                (branchPulls.pulls[path] ?? [:]).values.flatMap { $0 }
                    .sorted { $0.number > $1.number }
            },
            onOpenProject: { openProjectChats($0) },
            onOpenChat: { openChat(project: $0, file: $1) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var workspaceContent: some View {
        // Chat mode swaps the surface, not the session: panes stay mounted
        // in TerminalSessionManager, so shells and agents keep running
        // underneath — and the chat can belong to a different project than
        // the selected terminal.
        if let chatTarget {
            // The project workspace: top bar + (via the root HStack) the
            // side panel, with EITHER the chat or the selected terminal
            // as the surface underneath — two surfaces, one window.
            if detailShowsTerminal,
               let path = selection?.projectPath,
               path == chatTarget.path,
               terminals.hasPane(for: path) {
                // The top bar FLOATS over the terminal; the terminal's
                // top gutter clears it.
                ZStack(alignment: .top) {
                    terminalCard(path)
                    chatHeaderBar(chatTarget.path)
                }
            } else if let inboxTarget {
                VStack(spacing: 0) {
                    chatHeaderBar(chatTarget.path)
                    InboxItemView(
                        project: inboxTarget.path,
                        number: inboxTarget.number,
                        store: inbox,
                        onClose: { closeInboxItem() }
                    )
                    .id(inboxTarget)
                }
            } else {
                VStack(spacing: 0) {
                    chatHeaderBar(chatTarget.path)
                    // The last few chats stay built underneath, so going
                    // back to one shows it instead of rebuilding it.
                    ZStack {
                        ForEach(mountedChats(chatTarget), id: \.self) { target in
                            let active = target == chatTarget
                            ChatBrowserView(
                                projectPath: target.path,
                                initialSessionFile: target.sessionFile,
                                projects: store.pinnedProjects
                            )
                            .environment(\.chatIsActive, active)
                            .opacity(active ? 1 : 0)
                            .allowsHitTesting(active)
                            .accessibilityHidden(!active)
                            .zIndex(active ? 1 : 0)
                        }
                    }
                    // The window-wide drop's target hint, drawn over the
                    // chat area wherever the drag actually is. Not a drop
                    // target itself — the root's onDrop does the catching.
                    .overlay {
                        if imageDropTargeted {
                            ImageDropField()
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: imageDropTargeted)
                }
            }
        } else {
            selectionContent
        }
    }

    /// The terminal as a rounded card on the page chrome (2026-09-14):
    /// the terminal theme's background fills only the card.
    private func terminalCard(_ path: String) -> some View {
        // No card (2026-09-27): the chrome behind is already the theme's
        // background (`chromeBackground`), so the terminal reads as the
        // whole content area. The insets below are text gutters on that
        // one surface, not a window edge — and the top one clears the
        // floating top bar (24 + 40 + a little air) so the first prompt
        // line starts under it, not behind it.
        TerminalHostView(path: path, tabID: selection?.tabID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, sidebarCollapsed ? 0 : terminalCardGap)
            .padding(.trailing, terminalCardGap)
            .padding(.top, chatTarget == nil ? 2 : Self.topBarSlot + 6)
            .padding(.bottom, 10)
    }

    private var terminalCardGap: CGFloat { chatTarget == nil ? 12 : 14 }

    /// The workspace's side panel is actually showing beside the surface.
    private var workspacePanelOpen: Bool {
        chatTarget != nil && !shownPanelItems.isEmpty
    }

    @ViewBuilder
    private var selectionContent: some View {
        switch selection {
        case let .project(path), let .shell(path, _):
            if terminals.hasPane(for: path) {
                terminalCard(path)
            } else {
                // Selection normally clears when the last pane closes (see
                // the terminalPaths onChange) — this is the transient frame
                // before it does, and any odd path into a pane-less
                // selection. Same sky either way.
                emptyState
            }
        case .none:
            emptyState
        }
    }

    /// The empty-state sky, edge to edge like every other detail state.
    private var emptyState: some View {
        // While the sidebar is hidden for onboarding, the sky holds the
        // welcome screen's 56pt lift so the dismissal crossfade lands on an
        // already-aligned solar system; the reveal spring then glides it
        // down to center as the sidebar slides in.
        // No skyShift (2026-09-14): the solar system centers in the DETAIL
        // column, treating the sidebar as inline — the old half-sidebar
        // shift centered it in the window and read as off-center.
        EmptyStateView(skyLift: sidebarRevealed ? 0 : -56)
            // Dead chrome — a click on the sky dismisses a floating sheet.
            .contentShape(Rectangle())
            .onTapGesture { closeFloatingSheet() }
    }

    // MARK: - Sidebar data

    /// Only sessions Houston hosts. A session running in Ghostty, VS Code, or a
    /// script is observable (its transcript is on disk) but not displayable —
    /// Houston doesn't hold its pty.
    private var ownedSessions: [ActiveSession] {
        store.sessions.filter(\.isHoustonOwned)
    }

    /// Every open terminal's project, alphabetical — one Terminals section.
    /// Whether a row is a bare shell or an agent session is told by its icon,
    /// so starting an agent swaps the icon in place instead of moving the row.
    private var terminalPaths: [String] {
        terminals.tabs.keys.sorted(by: byName)
    }

    /// Every live tab id, for pruning a selection whose tab closed.
    private var allTabIDs: Set<UUID> {
        Set(terminals.tabs.values.flatMap { $0.map(\.id) })
    }

    /// Uncommitted line counts for a library row; nil when clean, not a
    /// repo, or the first scan is still out.
    private func libraryDiff(_ path: String) -> (added: Int, removed: Int)? {
        if case let .dirty(added, removed) = git.rowStatuses[path] {
            return (added, removed)
        }
        return nil
    }

    /// Everything the sidebar shows a git dot or subtext for: open terminals
    /// plus the whole Projects library.
    private var gitWatchSet: Set<String> {
        Set(terminalPaths).union(store.pinnedProjects)
    }


    private func byName(_ a: String, _ b: String) -> Bool {
        (a as NSString).lastPathComponent
            .localizedCaseInsensitiveCompare((b as NSString).lastPathComponent) == .orderedAscending
    }

    /// The flattened row list the table renders: Terminals, Servers, Projects.
    private var entries: [SidebarEntry] {
        var out: [SidebarEntry] = []
        // Terminals on top: every open shell is an *instance* row here
        // (status dot, nested tabs, ✕). Projects below are chat-centric
        // headers — the terminal button on a header adds an instance up
        // in this section (2026-09-09, replaces the hoist-to-top design).
        // Hidden entirely while no terminal is open (2026-09-23) — the
        // top cluster's New Terminal is the standing affordance, so an
        // empty section was just a dangling header.
        if !terminalPaths.isEmpty {
            out.append(.header("Terminals"))
            for path in terminalPaths {
                let list = terminals.tabs[path] ?? []
                out.append(.row(
                    id: .project(path),
                    title: list.first.map { terminals.title(of: $0, base: name(of: path)) } ?? name(of: path)
                ))
                // Extra terminals in the same directory: full peer rows,
                // same name — rename is there for anyone who wants to
                // tell them apart.
                for tab in list.dropFirst() {
                    out.append(.row(
                        id: .shell(path: path, tab: tab.id),
                        title: terminals.title(of: tab, base: name(of: path))
                    ))
                }
            }
        }
        // Servers moved out of the table (2026-09-12): they live in the
        // top cluster now, beside Settings/Reminders/Notifications — live ones
        // always nested under the item, stopped ones on disclosure.
        // Projects are plain rows (2026-09-20): chats no longer nest
        // beneath them — clicking a project opens its chat list in the
        // right sheet (`openProjectChats`), so the sidebar stays a short
        // project index however many conversations pile up.
        // Normal order (2026-09-27 — recency ordering tried and dropped:
        // rows that reshuffle under the pointer cost more than they
        // save). Pinned projects (right-click ▸ Pin) sit above a hairline
        // in the same section, everything else in its stored order below.
        out.append(.header("Projects"))
        out.append(contentsOf: projectEntries)
        return out
    }

    /// The Projects section's rows, shared by the sidebar table and the
    /// collapsed rail's Projects flyout so the two can't drift apart.
    private var projectEntries: [SidebarEntry] {
        let groups = projectGroups
        // The rest never unfolds in the list: the "Other projects" row
        // opens them as a menu beside the sidebar (`otherProjectsFlyout`).
        guard groups.grouped else { return groups.pinned + groups.other }
        return groups.pinned + Self.otherProjectsFold
    }

    /// The line under the pinned projects and the "Other projects" row.
    private static let otherProjectsFold: [SidebarEntry] = [
        .divider("projects-pinned"),
        .action(key: otherProjectsKey, title: "Other projects"),
    ]

    /// Pinned projects (above the line) and the rest, each with its
    /// worktree and branch rows. With something pinned, the rest folds
    /// into the "Other projects" group (2026-12-07); nothing pinned = a
    /// flat list, no group.
    private var projectGroups: (pinned: [SidebarEntry], other: [SidebarEntry], grouped: Bool) {
        let starred = starredOrder
        let rest = store.pinnedProjects.filter { !settings.starredProjects.contains($0) }
        // A dragged pinned project is out of the flow: its row (same
        // entry, so the table MOVES it and its gesture lives on) is the
        // slot. A project coming from the others gets a placeholder.
        let dragged = draggedPin.flatMap { starred.contains($0) ? $0 : nil }
        let others = starred.filter { $0 != dragged }
        let slot = dragged.flatMap { pinSlot ?? starred.firstIndex(of: $0) } ?? pinSlot
        let slotEntry = dragged.map { SidebarEntry.folder(path: $0, name: name(of: $0)) }
            ?? Self.pinSlotEntry
        var pinned: [SidebarEntry] = []
        for (index, path) in others.enumerated() {
            if slot == index { pinned.append(slotEntry) }
            pinned += projectRows(path)
        }
        if let slot, slot >= others.count { pinned.append(slotEntry) }
        return (pinned, rest.flatMap(projectRows), !starred.isEmpty && !rest.isEmpty)
    }

    /// The pinned projects in the order the user arranged them: the
    /// order of `starredProjects` itself, which only a pin, an unpin or a
    /// drag changes, so it is the same on every launch.
    private var starredOrder: [String] {
        settings.starredProjects.filter { store.pinnedProjects.contains($0) }
    }

    /// A project's rows: itself, its worktrees nested right under it and
    /// named by branch, then its local branches (2026-12-04), the default
    /// one included when there are others. A branch a worktree row
    /// already shows is left out.
    private func projectRows(_ path: String) -> [SidebarEntry] {
        var out: [SidebarEntry] = [.folder(path: path, name: name(of: path))]
        if settings.collapsedProjects.contains(path) { return out }
        var shownBranches = Set<String>()
        for tree in git.worktrees[path] ?? []
        where !store.pinnedProjects.contains(tree.path) {
            out.append(.folder(path: tree.path, name: tree.label))
            if let branch = tree.branch { shownBranches.insert(branch) }
        }
        // Merged more than a day ago: folded behind "N merged".
        var old: [String] = []
        for branch in branchPulls.listings[path]?.branches ?? []
        where !shownBranches.contains(branch) {
            if isOldMerged(branch, in: path) {
                old.append(branch)
            } else {
                out.append(.branch(repo: path, name: branch))
            }
        }
        if !old.isEmpty {
            out.append(.action(key: Self.mergedKeyPrefix + path, title: "\(old.count)"))
            if expandedMerged.contains(path) {
                out += old.map { .branch(repo: path, name: $0) }
            }
        }
        return out
    }

    static let mergedKeyPrefix = "merged:"

    /// The Branches module's list: the repo's branches without the old
    /// merged ones the sidebar folds away.
    private func branchListItems(_ path: String) -> [BranchListItem] {
        let repo = owningProject(path)
        let current = BranchPeek.branch(path)
        let listing = branchPulls.listings[repo]
        // Only pinned projects are watched; any other falls back to what
        // git itself reported for the open project.
        let names = listing?.branches
            ?? (git.path == path ? git.info?.branches : nil) ?? []
        let defaultBranch = listing?.defaultBranch
            ?? names.first { $0 == "main" || $0 == "master" }
        // Where each branch is checked out: this folder, or a worktree.
        var checkout: [String: String] = [:]
        if let current { checkout[current] = path }
        if let mainBranch = BranchPeek.branch(repo) { checkout[mainBranch] = repo }
        for tree in git.worktrees[repo] ?? [] {
            if let branch = tree.branch { checkout[branch] = tree.path }
        }
        let info = git.path == path ? git.info : nil
        return names
            .filter { $0 == current || !isOldMerged($0, in: repo) }
            .map { name in
                let folder = checkout[name]
                let count = folder == path ? (info?.changes.count ?? 0) : 0
                return BranchListItem(
                    name: name,
                    isCurrent: current == name,
                    isDefault: defaultBranch == name,
                    merged: branchPulls.mergedBranches[repo]?[name] != nil,
                    pulls: branchPulls.pulls(project: repo, branch: name),
                    dirty: count > 0
                        || folder.map { git.rowStatuses[$0]?.isDirty == true } ?? false,
                    changes: count
                )
            }
    }

    /// A branch whose work landed in the default branch over a day ago.
    /// Never the default branch or the one checked out.
    private func isOldMerged(_ branch: String, in path: String) -> Bool {
        let listing = branchPulls.listings[path]
        guard branch != listing?.current, branch != listing?.defaultBranch else { return false }
        let dayAgo = Date().addingTimeInterval(-86_400)
        if let moved = branchPulls.mergedBranches[path]?[branch] { return moved < dayAgo }
        if let pull = BranchPull.lead(branchPulls.pulls(project: path, branch: branch)),
           pull.status == .merged {
            return (pull.mergedAt ?? .distantPast) < dayAgo
        }
        return false
    }

    /// The dotted slot a dragged project would drop into. A divider, so
    /// it is inert: no hover, no click.
    static let pinSlotKey = "pin-slot"
    private static let pinSlotEntry = SidebarEntry.divider(pinSlotKey)

    /// A worktree row nested under its project (a worktree the user
    /// added as a project of its own stays a plain row).
    static let otherProjectsKey = "other-projects"

    /// The sidebar project a folder row belongs to: itself, or the main
    /// checkout of a nested worktree.
    private func owningProject(_ path: String) -> String {
        isNestedWorktree(path) ? (git.mainRepo(of: path) ?? path) : path
    }

    private func isNestedWorktree(_ path: String) -> Bool {
        !store.pinnedProjects.contains(path) && git.mainRepo(of: path) != nil
    }

    /// Pull requests behind a nested worktree row's branch.
    private func worktreePulls(_ path: String) -> [BranchPull] {
        guard !store.pinnedProjects.contains(path),
              let repo = git.mainRepo(of: path),
              let branch = git.worktrees[repo]?.first(where: { $0.path == path })?.branch
        else { return [] }
        return branchPulls.pulls(project: repo, branch: branch)
    }

    /// What a row's glyph and cards render, for its content key.
    private func pullKey(_ pulls: [BranchPull]) -> String {
        pulls.map { "\($0.number)\($0.status.rawValue)" }.joined(separator: ",")
    }

    /// Whether a project row has anything under it to fold.
    private func hasChildRows(_ path: String) -> Bool {
        if (git.worktrees[path] ?? []).contains(where: { !store.pinnedProjects.contains($0.path) }) {
            return true
        }
        return !(branchPulls.listings[path]?.branches ?? []).isEmpty
    }

    private func toggleCollapsed(_ path: String) {
        updateSettings {
            if $0.collapsedProjects.contains(path) {
                $0.collapsedProjects.removeAll { $0 == path }
            } else {
                $0.collapsedProjects.append(path)
            }
        }
    }

    private func isStarred(_ path: String) -> Bool {
        settings.starredProjects.contains(path)
    }

    /// Right-click ▸ Pin / Unpin: hoists the project above the divider
    /// (or drops it back). The list order within each group stays the
    /// sidebar's stored order — pinning never reorders anything else.
    private func toggleStar(_ path: String) {
        updateSettings {
            if $0.starredProjects.contains(path) {
                $0.starredProjects.removeAll { $0 == path }
            } else {
                $0.starredProjects.append(path)
            }
        }
        store.settingsChanged()
    }

    /// A project dropped on the pinned zone (or back on the others).
    private func setStarred(_ path: String, _ starred: Bool) {
        guard isStarred(path) != starred else { return }
        toggleStar(path)
    }

    /// A project row is being dragged (drag across the line to pin or
    /// unpin). Tracked by hand from the live pointer rather than through
    /// system drag and drop: the rows live in different hosting views
    /// (table rows, the flyout card) and `.onDrag`/`.onDrop` between them
    /// never delivered (2026-12-07). Zones hang off the "Other projects"
    /// row: above it in the same column = pinned; on it, or out over the
    /// open menu to its right = other.
    private func projectDragMoved(_ path: String) {
        let header = projectsHeaderAnchor.view.flatMap { $0.window == nil ? nil : $0 }
        let fold = otherProjectsAnchor.view.flatMap { $0.window == nil ? nil : $0 }
        guard let window = (header ?? fold)?.window, let content = window.contentView else { return }
        let height = content.bounds.height
        let pointer = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = CGPoint(x: pointer.x, y: height - pointer.y)
        func rect(_ view: NSView) -> CGRect {
            let frame = view.convert(view.bounds, to: nil)
            return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        }
        projectDrag.update(name: name(of: path), in: window)

        let starred = starredOrder
        let own = starred.firstIndex(of: path)
        if own != nil, draggedPin != path { draggedPin = path }
        let foldRow = fold.map(rect)

        // A pinned project back on the "Other projects" row, or out over
        // its open menu: unpin.
        if own != nil, let row = foldRow,
           row.insetBy(dx: -12, dy: -4).contains(point)
            || (railOtherProjectsShown && point.x > row.maxX + 12) {
            if pinSlot != nil { pinSlot = nil }
            if pinDropTarget != false { pinDropTarget = false }
            return
        }

        // The pinned rows as laid out right now: every pinned project
        // but the dragged one, with the slot's gap where it stands. Under
        // the Projects header, or (rail flyout, no header) over the line
        // above the fold row.
        let others = starred.filter { $0 != path }
        let shown = own == nil ? pinSlot : (pinSlot ?? own)
        let heights = others.map { projectRows($0).reduce(CGFloat(0)) { $0 + self.height(for: $1) } }
        let slotHeight = self.height(for: Self.pinSlotEntry)
        let total = heights.reduce(0, +) + (shown == nil ? 0 : slotHeight)
        let line = self.height(for: .divider("projects-pinned"))
        let column: CGRect, top: CGFloat
        if let header {
            column = rect(header)
            top = column.maxY
        } else if let row = foldRow {
            column = row
            top = row.minY - line - total
        } else {
            return
        }
        let inside = point.x > column.minX - 12 && point.x < column.maxX + 12
            && point.y > top - 8 && point.y < top + total + line
        var slot: Int?
        if inside {
            // Before the first project whose middle is below the pointer.
            var index = others.count
            var y = top
            for (i, rowsHeight) in heights.enumerated() {
                if shown == i { y += slotHeight }
                if point.y < y + rowsHeight / 2 {
                    index = i
                    break
                }
                y += rowsHeight
            }
            slot = index
        }
        if pinSlot != slot { pinSlot = slot }
        let zone: Bool? = slot == nil ? nil : true
        if pinDropTarget != zone { pinDropTarget = zone }
    }

    private func projectDragEnded(_ path: String) {
        projectDrag.end()
        if pinDropTarget == false {
            setStarred(path, false)
        } else if let pinSlot {
            placePinned(path, at: pinSlot)
        }
        pinSlot = nil
        draggedPin = nil
        pinDropTarget = nil
    }

    /// Pins a project at a place among the pinned ones, or moves one
    /// that is already there. `slot` counts the pinned projects without
    /// the moved one.
    private func placePinned(_ path: String, at slot: Int) {
        var order = starredOrder.filter { $0 != path }
        order.insert(path, at: min(max(slot, 0), order.count))
        guard order != starredOrder else { return }
        updateSettings { settings in
            // Starred paths the sidebar no longer lists keep their star.
            settings.starredProjects = order + settings.starredProjects.filter { !order.contains($0) }
        }
        store.settingsChanged()
    }

    private func name(of path: String) -> String {
        path == NSHomeDirectory() ? "~" : (path as NSString).lastPathComponent
    }

    /// Open a chat from the chats panel — never moves the terminal
    /// selection. The panel stays put: it's part of the project view.
    private func openChat(project: String, file: String) {
        closeHistory()
        chatTarget = ChatTarget(path: project, sessionFile: file.isEmpty ? nil : file)
        detailShowsTerminal = false
        docTarget = nil
        inboxTarget = nil
        // Click a chat → type immediately (a re-click on the open chat
        // changes no state, so the composer's onAppear can't cover it).
        NotificationCenter.default.post(name: .houstonFocusComposer, object: nil)
    }

    /// A project click: its chat home in the center, its chat list in the
    /// right sheet (2026-09-20 layout — chats live in the right sidebar,
    /// not nested under the project row).
    private func openProjectChats(_ path: String) {
        closeHistory()
        // Click a project → type immediately, whether this lands on a
        // fresh composer or the chat already open.
        defer { NotificationCenter.default.post(name: .houstonFocusComposer, object: nil) }
        // Already inside one of this project's chats: keep it; the click
        // just summons the workspace panel.
        let entering = chatTarget?.path != path
        if entering {
            docTarget = nil
            inboxTarget = nil
            // Coming back to a project lands ON a chat, not the blank
            // chat home: the one mid-turn or waiting on the user first
            // (2026-09-26 — clicking away and back shows the work), else
            // the most recent one (2026-09-27 — a project click resumes
            // where you were; "+" is for starting fresh). A project with
            // no chats yet still opens the new-chat sky.
            chatTarget = ChatTarget(
                path: path,
                sessionFile: liveChatFile(in: path) ?? mostRecentChatFile(in: path)
            )
        }
        // The user's module layout is the user's (2026-09-27): whatever
        // they docked to the bar stays there, whatever they put in the
        // panel shows — a project click never rearranges it. (It used to
        // force Chats into the panel every time.)
        chatIndex.refresh(path, force: true)
        // No chat needs the user but a terminal pane does ("needs you"
        // pulsing ring): the workspace opens on that pane instead.
        if entering, chatTarget?.sessionFile == nil,
           let tab = attentionTab(in: path) {
            let isMain = terminals.tabs[path]?.first?.id == tab
            // `select` keeps the workspace (chatTarget is this project)
            // and flips the surface to the terminal.
            select(isMain ? .project(path) : .shell(path: path, tab: tab))
            return
        }
        detailShowsTerminal = false
    }

    /// The chat a project click should land on: one of its sessions
    /// that is working, settling (reply landed, not yet seen), or holding
    /// a permission request. Waiting on the user outranks working; ties
    /// go to the most recently used. Nil when every chat is idle.
    /// The project's most recently touched chat that's still listed (not
    /// archived, dismissed, or superseded by a rollover) — what a project
    /// click opens when nothing is live. nil for a project with no chats.
    private func mostRecentChatFile(in path: String) -> String? {
        listedChats(for: path)
            .filter { !chatMeta.archived.contains($0.filePath) }
            .max { $0.modified < $1.modified }?
            .filePath
    }

    private func liveChatFile(in path: String) -> String? {
        func rank(_ s: ChatAgentSession) -> Int {
            if s.approval != nil { return 3 }
            if s.phase == .settling { return 2 }
            return s.phase == .working ? 1 : 0
        }
        return chatHub.sessions
            .filter { $0.value.projectPath == path && rank($0.value) > 0 }
            .max { a, b in
                (rank(a.value), a.value.lastUsed) < (rank(b.value), b.value.lastUsed)
            }?
            .key
    }

    /// A terminal tab in the project whose agent is waiting on the user.
    private func attentionTab(in path: String) -> UUID? {
        terminals.tabs[path]?.first { notify.hasAttention(path: path, tab: $0.id) }?.id
    }

    /// The project panel (2026-09-21 mock): its own header — folder glyph
    /// + project name, new chat / terminal / pin / close — over the
    /// project's server row(s), then the chat list. Project-scoped pages
    /// (a server's page) push INSIDE the panel with the sheet's push
    /// grammar; the global drawers (Reminders, Servers) stay their own
    /// sheets, opened from the sidebar's top list.
    /// The project panel (2026-09-22 mock): folder + NAME header with
    /// one circular chevron (collapse), server PILLS under it, the
    /// chat list, and "+ Chat / + Terminal" pills pinned at the bottom.
    /// Collapsed, only the header bar survives (see
    /// `collapsedProjectBar`).
    private func chatListPanel(for path: String) -> some View {
        let onRoot = projectPanelServer == nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                LucideIcon("folder", size: 17)
                    .foregroundStyle(Theme.text)
                Text(name(of: path).uppercased())
                    .font(.system(size: 15, weight: .semibold))
                    .kerning(0.6)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                ControlIconButton(
                    icon: "chevron-up",
                    help: "Collapse the panel",
                    circleSize: 30,
                    action: { setChatsPanelCollapsed(true) }
                )
            }
            .padding(.top, 2)
            .padding(.horizontal, 4)

            // Live server(s), as status pills — the panel's places to
            // drill into, one row under the name.
            if onRoot {
                projectStatusPills(for: path)
                    .padding(.top, 14)
                    .padding(.horizontal, 2)
            }

            // ZStack: the chat home and a pushed page (a server's, or
            // git) overlap in the same slot while a push runs — same
            // grammar as the sheet's own page swaps.
            ZStack(alignment: .top) {
                if let sid = projectPanelServer {
                    projectServerDetail(sid)
                        .transition(Self.pageChild)
                } else {
                    projectChatPage(for: path)
                        .transition(Self.pageParent)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 14)

            // New chat / terminal live at the panel's foot (per the
            // mock), only on the root page.
            if onRoot {
                HStack(spacing: 10) {
                    footPill("+ Chat") { newChat(in: path) }
                    footPill("+ Terminal") {
                        _ = terminals.pane(for: path)
                        select(.project(path))
                    }
                }
                .padding(.top, 10)
                .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// One status pill row: each live server (or the
    /// last known one, dimmed). Each pill pushes its page.
    private func projectStatusPills(for path: String) -> some View {
        let live = servers.devServers.filter { $0.cwd == path }
        let recent = live.isEmpty
            ? servers.recents.first(where: { $0.projectPath == path })
            : nil
        return HStack(spacing: 10) {
            ForEach(live, id: \.id) { server in
                statusPill(
                    "Localhost:" + String(server.port), running: true
                ) { pushProjectServer(server.id) }
            }
            if let recent {
                statusPill(
                    "Localhost:" + String(recent.port), running: false
                ) { pushProjectServer(recent.id) }
            }
            Spacer(minLength: 0)
        }
    }

    /// The mock's pill: status dot + label on the recessed tile fill.
    private func statusPill(
        _ label: String, running: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(running
                        ? Theme.dotActive
                        : Theme.textSecondary.opacity(0.5))
                    .frame(width: 6, height: 6)
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(running ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 12).fill(Theme.tileFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    /// The foot's "+ Chat" / "+ Terminal" pill.
    private func footPill(
        _ label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Theme.tileFill)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Project workspace panel (2026-09-23 floating canvas)

    // Widened 224 → 256 for the module cards (2026-09-23 mock).
    private static let subSidebarWidth: CGFloat = 256
    /// Measured content height — the card hugs it, capped at the window.
    @State private var workspaceContentHeight: CGFloat = 0
    /// Which workspace items live in the side panel; the rest ride the
    /// top bar as chips. Every item is in exactly ONE of the two homes.
    @State private var workspaceItems: Set<WorkspaceItem> = Set(
        HoustonSettings.read().workspacePanelItems
            .compactMap(WorkspaceItem.init)
    )

    /// The narrowest chat/terminal surface worth keeping the side panel
    /// for. Below it the panel's fixed 294pt came straight out of the
    /// surface — the terminal was squeezed to a handful of columns, and
    /// zsh's prompt re-wrapped at that width left fragments strewn
    /// across the line once the window grew back (2026-09-27).
    private static let minWorkspaceSurface: CGFloat = 560
    /// The panel column's full slot: card + its air on both sides.
    private static let workspacePanelSlot: CGFloat = subSidebarWidth + 24 + 14

    /// The window is too narrow for the side panel: the items are forced
    /// back into the top bar without touching the user's saved layout —
    /// widen the window and they return. Measured against what the
    /// surface would actually have left (window minus the sidebar and
    /// the right sheet's reservation), not a fixed window width.
    private var workspacePanelSuppressed: Bool {
        guard windowContentWidth > 0 else { return false }
        let sidebar = sidebarRevealed ? (sidebarCollapsed ? railWidth : sidebarWidth) : 0
        let available = windowContentWidth - sidebar - 1 - rightPanelReservedWidth
            - (simulatorShowing ? simulatorSlot : 0)
        return available - Self.workspacePanelSlot < Self.minWorkspaceSurface
    }

    /// Items actually shown in the side panel right now — the saved
    /// choice, unless the breakpoint forces them all into the bar.
    private var shownPanelItems: Set<WorkspaceItem> {
        // Terminals live in the top bar's switcher, never a module.
        workspacePanelSuppressed ? [] : workspaceItems.subtracting([.terminals])
    }

    private func moveToPanel(_ item: WorkspaceItem) {
        withAnimation(sheetSpring) { _ = workspaceItems.insert(item) }
        persistWorkspaceItems()
    }

    private func moveToBar(_ item: WorkspaceItem) {
        withAnimation(sheetSpring) { _ = workspaceItems.remove(item) }
        persistWorkspaceItems()
    }

    /// Each section's "+" — the same action its side-panel card header
    /// runs, so the bar dropdown and the card behave alike.
    private func addAction(_ item: WorkspaceItem, path: String) {
        switch item {
        case .branches: newWorktree(from: path)
        case .servers: startProjectDevServer(path)
        case .terminals: newTerminal(in: path)
        case .chats: newChat(in: path)
        case .inbox: newIssue(in: path)
        case .docs: newDocument(in: DocumentStore.docsDir(for: path))
        case .mcps: mcpDialogPath = path
        }
    }

    private func addHelp(_ item: WorkspaceItem) -> String {
        switch item {
        case .branches: "New worktree"
        case .servers: "Start the dev server"
        case .terminals: "Open a terminal in this project"
        case .chats: "Start a new chat"
        case .inbox: "New issue on GitHub"
        case .docs: "New document"
        case .mcps: "Manage MCPs"
        }
    }

    private func persistWorkspaceItems() {
        updateSettings {
            $0.workspacePanelItems = workspaceItems.map(\.rawValue).sorted()
        }
    }

    /// How far the top bar may run past the detail column: across the
    /// module cards' column, when it is showing.
    private var barOverhang: CGFloat {
        guard !historyShowing, chatTarget != nil, !shownPanelItems.isEmpty else { return 0 }
        return Self.workspacePanelSlot
    }

    /// The workspace panel's layout slot: the cards hang top-right and
    /// the rest of the slot is empty air, so the modules read as
    /// floating (2026-12-10, back from the docked column). They start
    /// BELOW the top bar's band, which a long bar may run across. The
    /// slot's right edge is pinned (the sheet reservation sits after
    /// it), so the trailing-anchored cards hold a FIXED integral x while
    /// the width animates: opening reads as a leftward reveal, and no
    /// frame can rasterize the rows at a fractional offset.
    private func workspacePanelColumn(_ path: String?) -> some View {
        let open = path != nil && !shownPanelItems.isEmpty
        let top = Self.topBarSlot + 10
        return GeometryReader { geo in
            if let path {
                workspaceCard(path, maxHeight: geo.size.height - top - 14)
                    .padding(.top, top)
                    .frame(
                        maxWidth: .infinity, maxHeight: .infinity,
                        alignment: .topTrailing
                    )
                    // Air on BOTH sides: the cards never touch the
                    // window edge or the surface beside them.
                    .padding(.trailing, 24)
                    .frame(width: Self.workspacePanelSlot)
            }
        }
        .modifier(WholePixelWidth(width: open ? Self.workspacePanelSlot : 0))
        .clipped()
    }

    /// The panel plus its air on both sides.
    private var simulatorSlot: CGFloat { shownSimulatorWidth + 24 + 14 }
    private static let minSimulatorWidth: CGFloat = 280
    /// What the chat or terminal keeps however wide the simulator gets.
    /// Before it comes to this, the modules fold into the top bar
    /// (`workspacePanelSuppressed` counts the simulator's slot).
    private static let minSurfaceBesideSimulator: CGFloat = 380

    /// The saved width, held inside what this window can give it.
    private var shownSimulatorWidth: CGFloat {
        clampSimulatorWidth(simulatorWidth).rounded()
    }

    private func clampSimulatorWidth(_ width: CGFloat) -> CGFloat {
        guard windowContentWidth > 0 else { return max(width, Self.minSimulatorWidth) }
        let sidebar = sidebarRevealed ? (sidebarCollapsed ? railWidth : sidebarWidth) : 0
        let room = windowContentWidth - sidebar - 1 - rightPanelReservedWidth
            - 38 - Self.minSurfaceBesideSimulator
        return min(max(width, Self.minSimulatorWidth), max(room, Self.minSimulatorWidth))
    }

    /// The panel's left-edge grip: dragging LEFT widens it. Global
    /// coordinates, since the grip moves with the edge it drags.
    private var simulatorResizeHandle: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let start = simulatorDragStart ?? shownSimulatorWidth
                        simulatorDragStart = start
                        simulatorWidth = clampSimulatorWidth(start - value.translation.width)
                    }
                    .onEnded { _ in
                        simulatorDragStart = nil
                        UserDefaults.standard.set(Double(simulatorWidth), forKey: "simulatorWidth")
                    }
            )
            .help("Drag to resize")
    }

    /// The simulator's layout slot, built like the modules' column:
    /// trailing-anchored content at a fixed width, the slot's width
    /// animated in whole pixels.
    private var simulatorColumn: some View {
        let top = chatTarget == nil ? 14 : Self.topBarSlot + 10
        let open = simulatorShowing
        return GeometryReader { _ in
            if open {
                SimulatorPanel(project: chatTarget?.path ?? selection?.projectPath) {
                    setSimulator(false)
                }
                    .frame(width: shownSimulatorWidth)
                    .overlay(alignment: .leading) {
                        simulatorResizeHandle.offset(x: -4)
                    }
                    .padding(.top, top)
                    .padding(.bottom, 14)
                    .frame(
                        maxWidth: .infinity, maxHeight: .infinity,
                        alignment: .topTrailing
                    )
                    .padding(.trailing, 24)
                    .frame(width: simulatorSlot)
            }
        }
        .modifier(WholePixelWidth(width: open ? simulatorSlot : 0))
        .clipped()
    }

    /// The floating workspace panel: each module is its OWN rounded
    /// card on the side chrome, stacked with a gap. Inside a card the
    /// hierarchy is three steps: the module title (13pt semibold, with
    /// its controls), its rows (13pt), and any sub-group (10pt caps).
    /// The stack is sized to CONTENT (capped at the window) and scrolls
    /// past the cap.
    private func workspaceCard(_ path: String, maxHeight: CGFloat) -> some View {
        let order: [WorkspaceItem] = [.branches, .servers, .chats, .inbox, .docs]
        let shown = order.filter { shownPanelItems.contains($0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                ForEach(shown, id: \.self) { item in
                    moduleCard {
                        switch item {
                        case .branches: subBranchesSection(path)
                        case .servers: subServersSection(path)
                        case .chats: subChatsSection(path)
                        case .inbox: subInboxSection(path)
                        case .docs: subDocsSection(path)
                        case .mcps: subMCPSection(path)
                        case .terminals: EmptyView()
                        }
                    }
                }
            }
            .background(GeometryReader { proxy in
                Color.clear.preference(
                    key: WorkspacePanelHeightKey.self,
                    value: proxy.size.height
                )
            })
        }
        // No scrollbar (2026-09-27): an indicator over the modules read
        // as a glitch.
        .hiddenScrollbar()
        .frame(width: Self.subSidebarWidth)
        .frame(height: min(max(workspaceContentHeight, 120), max(maxHeight, 120)))
        // The panel's one piece of chrome: a hairline down its left edge.
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.moduleRail).frame(width: 1)
        }
        .onPreferenceChange(WorkspacePanelHeightKey.self) {
            workspaceContentHeight = $0
        }
        .task(id: path) { chatIndex.refresh(path, force: true) }
    }

    /// One module's card: a uniform inset (the rows' own 8pt padding
    /// carries the text alignment) on the rounded side chrome.
    private func moduleCard<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        // No card (2026-12-15): modules sit on the page, set off by the
        // panel's left rule and the space between them.
        content()
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The top bar's layout slot: 16pt of air, the 40pt pill, a little
    /// below. The pill rides the titlebar row, level with the traffic
    /// lights and the sidebar's notch (2026-12-14; it hung 30pt down
    /// clear of the titlebar strip before). The collapse / settings
    /// buttons already live in that strip and take clicks there.
    private static let topBarSlot: CGFloat = 16 + 40 + 2

    /// The workspace's top bar: a pill floating centered over the chat
    /// or terminal (2026-12-09, back from the docked strip). Left to
    /// right: the project switcher, the Chat | Terminal switch (which
    /// carries the project's terminals and their "+"), then a chip for
    /// every workspace item NOT in the side panel.
    private func chatHeaderBar(_ path: String) -> some View {
        // Centered and still when the pill fits. An
        // overflowing fixed-size child pushed the WHOLE window layout
        // wider (2026-10-01), but an always-on scroll view made the
        // chips flaky to click (a click with any travel read as a pan).
        let items = barItems(path)
        let overhang = barOverhang
        return ViewThatFits(in: .horizontal) {
            // Everything, centered over the surface, when it fits there.
            chatHeaderPill(path, items: items, shown: items.count)
            // Otherwise the lane widens across the module cards' column
            // (they start below the bar), and only then do chips fold.
            GeometryReader { geo in
                ViewThatFits(in: .horizontal) {
                    // Widest first: every chip, then one fewer each time
                    // with the rest folded into the "…" menu.
                    ForEach(Array(stride(from: items.count, through: 0, by: -1)), id: \.self) { shown in
                        // A lone leftover would only trade its chip for
                        // a "…" button of the same size.
                        if items.count - shown != 1 {
                            chatHeaderPill(path, items: items, shown: shown)
                        }
                    }
                    // Many terminals expanded can still outrun it: scroll.
                    ScrollView(.horizontal, showsIndicators: false) {
                        chatHeaderPill(path, items: items, shown: 0)
                    }
                }
                .frame(width: geo.size.width + overhang, height: 40)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 2)
    }

    private func chatHeaderPill(
        _ path: String, items: [WorkspaceItem], shown: Int
    ) -> some View {
        HStack(spacing: 6) {
            projectSwitcher(path)
            surfaceSwitch(path)
            HStack(spacing: 4) {
                ForEach(items.prefix(shown), id: \.self) { barChip($0, path: path) }
                if shown < items.count {
                    moreChip(Array(items.dropFirst(shown)), path: path)
                }
                if simulatorShowing || (SimulatorStore.shared.xcodeInstalled
                    && SimulatorStore.shared.isAppleProject(path))
                    || (AndroidStore.shared.sdkInstalled
                        && AndroidStore.shared.isAndroidProject(path)) {
                    headerChip(icon: "smartphone", label: "Simulator") {
                        setSimulator(!simulatorShowing)
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        // The bar HUGS its content and floats centered: a pill, not a
        // strip.
        .fixedSize(horizontal: true, vertical: false)
        .background(ChromeGlass(
            shape: RoundedRectangle(cornerRadius: Theme.radiusFloat),
            flat: inTerminalView
        ))
    }

    /// The project name is a switcher: pick another project and the
    /// whole workspace retargets to it.
    private func projectSwitcher(_ path: String) -> some View {
        Menu {
            ForEach(store.pinnedProjects, id: \.self) { project in
                Toggle(displayProjectName(project), isOn: Binding(
                    get: { project == path },
                    set: { _ in switchWorkspaceProject(to: project) }
                ))
            }
        } label: {
            HStack(spacing: 5) {
                Text(displayProjectName(path))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                LucideIcon("chevron-down", size: 12)
                    .foregroundStyle(Theme.textSecondary)
            }
            // The whole 30pt block takes the click, not just the glyphs.
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch project")
    }

    /// Chat | Terminal | +: which surface the workspace shows. The
    /// project's terminals live HERE (2026-12-09), not in a module: "+"
    /// opens another one (it lands in the left sidebar too). With
    /// several open the switch stays one "Terminal" segment wearing the
    /// count, and grows a segment per terminal only while the pointer is
    /// on it, so a project with many terminals never crowds the bar.
    private func surfaceSwitch(_ path: String) -> some View {
        let tabs = terminals.tabs[path] ?? []
        let onTerminal = terminalSurfaceShowing && selection?.projectPath == path
        let activeID: UUID? = onTerminal ? (selection?.tabID ?? tabs.first?.id) : nil
        let expanded = terminalsExpanded && tabs.count > 1
        let menuTab = tabs.first { $0.id == activeID } ?? (tabs.count == 1 ? tabs.first : nil)
        return HStack(spacing: 2) {
            SurfaceSegment(icon: "message-square-text", label: "Chat", active: !onTerminal) {
                showChatSurface(path)
            }
            if expanded {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    SurfaceSegment(
                        icon: "square-terminal",
                        label: tab.customName ?? "Terminal \(tab.number)",
                        active: activeID == tab.id,
                        onRename: { promptRenameTerminal(path: path, tabID: tab.id) },
                        onClose: { terminals.closeTab(path: path, tabID: tab.id) }
                    ) {
                        select(index == 0 ? .project(path) : .shell(path: path, tab: tab.id))
                    }
                }
            } else {
                SurfaceSegment(
                    icon: "square-terminal",
                    label: terminalSegmentLabel(tabs, activeID: activeID),
                    count: tabs.count > 1 ? tabs.count : nil,
                    active: onTerminal,
                    // The menu acts on the terminal on screen, else the
                    // project's only one.
                    onRename: menuTab.map { tab in
                        { promptRenameTerminal(path: path, tabID: tab.id) }
                    },
                    onClose: menuTab.map { tab in
                        { terminals.closeTab(path: path, tabID: tab.id) }
                    }
                ) { showTerminalSurface(path) }
            }
            SurfaceAddButton(help: "New terminal") { newTerminal(in: path) }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.text.opacity(0.05)))
        .fixedSize()
        .contentShape(Rectangle())
        .onHover { inside in
            terminalsHoverTask?.cancel()
            // A beat before growing, so a pointer crossing the bar
            // doesn't flap it; a longer one before collapsing.
            terminalsHoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(inside ? 180 : 450))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.16)) { terminalsExpanded = inside }
            }
        }
    }

    /// The collapsed Terminal segment names the terminal on screen when
    /// it has a name of its own or there are several to tell apart.
    private func terminalSegmentLabel(_ tabs: [TerminalTab], activeID: UUID?) -> String {
        guard let activeID, let index = tabs.firstIndex(where: { $0.id == activeID }) else {
            return "Terminal"
        }
        if let name = tabs[index].customName { return name }
        return tabs.count > 1 ? "Terminal \(tabs[index].number)" : "Terminal"
    }

    /// Rename from the top bar, where there is no row to edit in place.
    private func promptRenameTerminal(path: String, tabID: UUID) {
        guard let name = promptForText(
            title: "Rename Terminal",
            message: "Leave it empty to go back to the default name.",
            placeholder: currentRowName(path: path, tabID: tabID)
        ) else { return }
        terminals.renameTab(
            path: path, tabID: tabID,
            to: name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func showChatSurface(_ path: String) {
        closeBarDropdown()
        detailShowsTerminal = false
        inboxTarget = nil
        NotificationCenter.default.post(name: .houstonFocusComposer, object: nil)
    }

    /// The project's terminal: the one last shown when there is one,
    /// else its first, else a new one.
    private func showTerminalSurface(_ path: String) {
        closeBarDropdown()
        if let current = selection, current.projectPath == path, terminals.hasPane(for: path) {
            select(current)
        } else if terminals.hasPane(for: path) {
            select(.project(path))
        } else {
            newTerminal(in: path)
        }
    }

    /// The workspace items that ride the bar, in display order.
    private func barItems(_ path: String) -> [WorkspaceItem] {
        // Servers only earns a chip while something is actually
        // listening in this project — an idle "Servers" item was dead
        // weight in the bar (the side panel's section still offers
        // Start server).
        let liveServers = servers.devServers.contains { $0.cwd == path }
        return WorkspaceItem.allCases.filter {
            $0 != .terminals
                && !shownPanelItems.contains($0) && ($0 != .servers || liveServers)
                // Inbox only once the repo is known to be on GitHub.
                && ($0 != .inbox || inbox.status(for: path) != .notGitHub)
        }
    }

    /// The "…" button: the chips that didn't fit. Picking one opens the same
    /// dropdown its chip would, hung off this chip (it publishes the
    /// hidden items' anchors).
    private func moreChip(_ hidden: [WorkspaceItem], path: String) -> some View {
        Menu {
            ForEach(hidden, id: \.self) { item in
                Button(moreLabel(item, path: path)) { toggleBarDropdown(item) }
            }
        } label: {
            // Three dots in a 30pt rounded square, the chips' height.
            LucideIcon("ellipsis", size: 15)
                .foregroundStyle(Theme.text)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.text.opacity(0.06)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .anchorPreference(key: SidebarFlyoutAnchorKey.self, value: .bounds) { bounds in
            Dictionary(uniqueKeysWithValues: hidden.map { ("barchip:" + $0.rawValue, bounds) })
        }
    }

    private func moreLabel(_ item: WorkspaceItem, path: String) -> String {
        switch item {
        case .branches: BranchPeek.branch(path) ?? "Branches"
        case .servers: "Servers"
        case .terminals: "Terminals"
        case .chats: "Chats"
        case .inbox:
            inbox.items(for: path).isEmpty ? "Inbox" : "Inbox · \(inbox.items(for: path).count)"
        case .docs: "Docs"
        case .mcps: "MCPs"
        }
    }

    /// A workspace item's top-bar chip: icon + label (Branches and Chats
    /// also carry a status dot). Clicking moves the item into the side
    /// panel.
    @ViewBuilder
    private func barChip(_ item: WorkspaceItem, path: String) -> some View {
        Group {
            switch item {
            case .branches:
                headerChip(
                    icon: "git-branch",
                    label: BranchPeek.branch(path) ?? "Branches",
                    dotColor: git.rowStatuses[path]?.isDirty == true
                        ? Theme.dotDegraded : Theme.dotActive
                ) { toggleBarDropdown(item) }
            case .servers:
                let live = servers.devServers.filter { $0.cwd == path }
                headerChip(
                    icon: "server",
                    label: live.first.map { "Localhost:" + String($0.port) } ?? "Servers"
                ) {
                    // One server: straight to its card (the dropdown
                    // would be a one-row list). Several: the list.
                    if live.count == 1, let only = live.first {
                        withAnimation(Theme.quick) {
                            barDropdown = nil
                            subServerFlyoutID = subServerFlyoutID == only.id
                                ? nil : only.id
                        }
                    } else {
                        toggleBarDropdown(item)
                    }
                }
            case .terminals:
                // Terminals ride the Chat | Terminal switch.
                EmptyView()
            case .chats:
                let busy = (chatIndex.chats[path] ?? []).contains {
                    guard let phase = ChatSessionHub.shared
                        .sessions[$0.filePath]?.phase else { return false }
                    return phase != .idle
                }
                headerChip(
                    icon: "message-square-text",
                    label: "Chats",
                    dotColor: busy ? Theme.dotActive : Theme.dotIdle
                ) { toggleBarDropdown(item) }
            case .inbox:
                let open = inbox.items(for: path).count
                let needsYou = triageStore.needsYou(project: path)
                headerChip(
                    icon: "inbox",
                    label: open > 0 ? "Inbox · \(open)" : "Inbox",
                    dotColor: needsYou > 0 ? Theme.dotDegraded : nil
                ) { toggleBarDropdown(item) }
            case .docs:
                headerChip(icon: "file-text", label: "Docs") { toggleBarDropdown(item) }
            case .mcps:
                headerChip(icon: "plug", label: "MCPs") { toggleBarDropdown(item) }
            }
        }
        // The chip anchors its dropdown (and, for Servers, the server
        // card once the dropdown hands off to it).
        .anchorPreference(key: SidebarFlyoutAnchorKey.self, value: .bounds) {
            ["barchip:" + item.rawValue: $0]
        }
    }

    private func toggleBarDropdown(_ item: WorkspaceItem) {
        withAnimation(Theme.quick) {
            barDropdown = barDropdown == item ? nil : item
        }
    }

    /// Retarget the workspace to another project: its chat landing, its
    /// side panel sections, its top bar.
    private func switchWorkspaceProject(to path: String) {
        guard chatTarget?.path != path else { return }
        chatTarget = ChatTarget(path: path, sessionFile: nil)
        detailShowsTerminal = false
        docTarget = nil
        inboxTarget = nil
        chatIndex.refresh(path, force: true)
    }

    /// "houston" the folder reads as "Houston" the header.
    private func displayProjectName(_ path: String) -> String {
        let raw = name(of: path)
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    /// Icon and dot are both optional: only Branches and Chats carry a
    /// status dot, and the "+ New Terminal" create chip is label-only.
    private func headerChip(
        icon: String?, label: String, dotColor: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        HeaderChip(icon: icon, label: label, dotColor: dotColor, action: action)
    }

    @ViewBuilder
    private func subBranchesSection(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // No "+": New Worktree lives in the branch row's menu.
            SubSectionHeader(
                title: "BRANCHES", addHelp: "",
                onMoveToBar: { moveToBar(.branches) },
                onOptions: { popBranchOptions(path) }
            )
            branchesModule(path)
        }
    }

    // MARK: - Branches module (git + worktrees)

    /// The Branches module's rows, the same in the bar dropdown and the
    /// side panel card. Actions that leave the module close the dropdown.
    private func branchesModule(_ path: String) -> some View {
        let info = git.path == path ? git.info : nil
        return BranchesModuleRows(
            branch: BranchPeek.branch(path)
                ?? (info?.isRepo == true ? info?.branchLabel : nil),
            dirty: git.rowStatuses[path]?.isDirty == true,
            status: info?.moduleStatus ?? "",
            worktrees: worktreeRows(for: path),
            branches: branchListItems(path),
            onNewBranch: {
                closeBarDropdown()
                newBranch(in: path)
            },
            onOpenBranch: { name in popBranchActions(path, branch: name) },
            path: path,
            info: info,
            onChanged: { git.refresh() },
            onBranchMenu: { popBranchOptions(path) },
            onInitialize: {
                closeBarDropdown()
                runGit("git init", in: path, execute: true)
            },
            onOpen: { tree in
                closeBarDropdown()
                openProjectChats(tree.path)
            },
            onMerge: { tree in
                closeBarDropdown()
                mergeWorktree(tree.path)
            },
            onRemove: { tree in
                closeBarDropdown()
                removeWorktree(tree.path)
            }
        )
    }

    /// Every other checkout of `path`'s repo: the main one first when
    /// `path` is itself a worktree, then the linked ones.
    private func worktreeRows(for path: String) -> [WorktreeRowModel] {
        let repo = git.mainRepo(of: path) ?? path
        guard let linked = git.worktrees[repo] else { return [] }
        var rows: [WorktreeRowModel] = []
        if repo != path {
            rows.append(WorktreeRowModel(
                path: repo, label: displayProjectName(repo), isMain: true,
                dirty: git.rowStatuses[repo]?.isDirty == true
            ))
        }
        for tree in linked where tree.path != path {
            rows.append(WorktreeRowModel(
                path: tree.path, label: tree.label, isMain: false,
                dirty: git.rowStatuses[tree.path]?.isDirty == true
            ))
        }
        return rows
    }

    private func closeBarDropdown() {
        guard barDropdown != nil else { return }
        withAnimation(Theme.quick) { barDropdown = nil }
    }

    /// The branch row's menu, popped at the pointer: switch branch, new
    /// branch / worktree, worktree merge-back, then the git command
    /// catalog, each run in the project's terminal.
    /// The Branches module's options (its ⋯): switch branch, new
    /// branch / worktree, worktree merge-back.
    /// The Chats module's ⋯ menu.
    private func popChatsOptions(_ path: String) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("New Chat") { newChat(in: path) })
        menu.addItem(ClosureMenuItem("All Chats") { openProjectChats(path) })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func popBranchOptions(_ path: String) {
        let menu = NSMenu()
        let info = git.path == path ? git.info : nil
        let current = BranchPeek.branch(path)
        if let branches = info?.branches, !branches.isEmpty {
            for branch in branches {
                let item = ClosureMenuItem(branch) {
                    guard branch != current else { return }
                    switchBranch(branch, in: path)
                }
                item.state = branch == current ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem("New Branch…") { newBranch(in: path) })
        menu.addItem(ClosureMenuItem("New Worktree…") { newWorktree(from: path) })
        if let repo = git.mainRepo(of: path) {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(
                "Merge into \(BranchPeek.branch(repo) ?? "Main") and Remove…"
            ) { mergeWorktree(path) })
            menu.addItem(ClosureMenuItem("Remove Worktree…") { removeWorktree(path) })
        }
        if menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) {
            closeBarDropdown()
        }
    }

    /// A branch row's menu: the git command catalog, then the remote.
    /// The commands act on the checkout, so a branch that isn't checked
    /// out leads with switching to it.
    private func popBranchActions(_ path: String, branch: String) {
        let menu = NSMenu()
        let info = git.path == path ? git.info : nil
        // The branch's page: its history, state and actions.
        menu.addItem(ClosureMenuItem("History") {
            closeBarDropdown()
            showHistory = false
            branchHistory = BranchRef(repo: owningProject(path), name: branch)
        })
        menu.addItem(.separator())
        if branch != BranchPeek.branch(path) {
            menu.addItem(ClosureMenuItem("Switch to \(branch)") { switchBranch(branch, in: path) })
            menu.addItem(.separator())
        }
        for section in gitCommandSections {
            let sub = NSMenu()
            for spec in section.commands {
                sub.addItem(ClosureMenuItem(spec.title) { runGitCommand(spec, in: path) })
            }
            let parent = NSMenuItem(title: section.title, action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        if let remote = info?.remoteURL {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(
                remote.contains("github.com") ? "Open on GitHub" : "Open Remote"
            ) { Actions.openExternal(remote) })
        }
        if menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) {
            closeBarDropdown()
        }
    }

    private func switchBranch(_ branch: String, in path: String) {
        runGit(
            "git switch " + branch.strippingTerminalControls.shellQuoted,
            in: path, execute: true
        )
    }

    private func runGitCommand(_ spec: GitCommandSpec, in path: String) {
        var command = spec.command
        if let input = spec.input {
            guard let text = promptForText(
                title: input.title, message: input.message,
                placeholder: input.placeholder
            ), !text.isEmpty else { return }
            command = spec.filled(text)
        }
        runGit(command, in: path, execute: !spec.typeOnly)
    }

    /// Types a git command into the project's terminal and shows it, so
    /// output and errors land where the user reads them. `execute: false`
    /// only types it (destructive commands: Return is the confirm). A
    /// project with an agent running gets a fresh tab, so the command
    /// can't land in the agent's prompt.
    private func runGit(_ command: String, in path: String, execute: Bool) {
        let text = execute ? command + "\n" : command
        if terminals.agents[path] != nil, let tab = terminals.newTab(in: path) {
            tab.panes.first?.send(text)
            select(.shell(path: path, tab: tab.id))
        } else {
            let pane = terminals.pane(for: path)
            select(.project(path))
            pane?.send(text)
        }
        git.refresh()
    }

    private func newBranch(in path: String) {
        guard let name = promptForText(
            title: "New Branch",
            message: "Created from the current branch and switched to.",
            placeholder: "feature/thing"
        ), !name.isEmpty else { return }
        runGit(
            "git switch -c " + name.strippingTerminalControls.shellQuoted,
            in: path, execute: true
        )
    }

    /// Prompt for a branch, check it out in a sibling folder
    /// (`<project>-<branch>`), and open a terminal there. It nests under
    /// the project in the sidebar.
    private func newWorktree(from path: String) {
        let base = BranchPeek.branch(path) ?? "the current branch"
        guard let name = promptForText(
            title: "New Worktree",
            message: "A second copy of the project in its own folder, on its "
                + "own branch, so an agent can work there without touching "
                + "this one. A new name branches off \(base); an existing "
                + "branch is checked out.",
            placeholder: "feature/thing"
        ), !name.isEmpty else { return }
        Task {
            let result = await Task.detached {
                GitWorktrees.create(branch: name, from: path)
            }.value
            switch result {
            case let .success(dest):
                git.refreshWorktrees()
                select(.project(dest))
            case let .failure(failure):
                showGitError("Couldn't create the worktree", failure.message)
            }
        }
    }

    /// Confirm, then delete a worktree's folder (the branch is kept).
    /// Uncommitted changes get a louder warning and a forced remove.
    private func removeWorktree(_ tree: String) {
        let label = GitWorktrees.branch(of: tree) ?? name(of: tree)
        Task {
            let dirty = await Task.detached { GitWorktrees.isDirty(tree) }.value
            let alert = NSAlert()
            alert.messageText = "Remove the \(label) worktree?"
            alert.informativeText = dirty
                ? "It has uncommitted changes. Removing it deletes them along "
                    + "with its folder. The branch is kept."
                : "Its folder is deleted. The branch and its commits are kept."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            leaveWorktree(tree)
            let result = await Task.detached {
                GitWorktrees.remove(tree, force: dirty)
            }.value
            if case let .failure(failure) = result {
                showGitError("Couldn't remove the worktree", failure.message)
            }
            git.refreshWorktrees()
        }
    }

    /// Merge a worktree's branch into whatever the main checkout has out,
    /// then remove the worktree and delete the (now merged) branch.
    /// Conflicts change nothing: the merge aborts, and the user can redo
    /// it in a terminal to resolve them.
    private func mergeWorktree(_ tree: String) {
        guard let repo = GitWorktrees.mainRepo(ofWorktree: tree),
              let branch = GitWorktrees.branch(of: tree) else {
            showGitError(
                "Can't merge this worktree",
                "It isn't on a branch. Create one in its terminal first."
            )
            return
        }
        let target = GitWorktrees.branch(of: repo) ?? "the main checkout"
        Task {
            if await Task.detached(operation: { GitWorktrees.isDirty(tree) }).value {
                showGitError(
                    "Commit first",
                    "\(branch) has uncommitted changes. Commit or stash them "
                        + "in its terminal, then merge."
                )
                return
            }
            let alert = NSAlert()
            alert.messageText = "Merge \(branch) into \(target)?"
            alert.informativeText = "Afterwards the worktree's folder is "
                + "removed and the \(branch) branch deleted. If the branches "
                + "conflict, nothing changes."
            alert.addButton(withTitle: "Merge and Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let outcome = await Task.detached {
                GitWorktrees.merge(branch: branch, into: repo)
            }.value
            switch outcome {
            case .merged:
                leaveWorktree(tree)
                let removed = await Task.detached {
                    GitWorktrees.remove(tree, force: false)
                }.value
                if case let .failure(failure) = removed {
                    showGitError("Merged, but couldn't remove the worktree", failure.message)
                } else {
                    _ = await Task.detached {
                        GitWorktrees.deleteMergedBranch(branch, in: repo)
                    }.value
                }
                git.refreshWorktrees()
                git.refresh()
            case .conflicts:
                let conflict = NSAlert()
                conflict.messageText = "\(branch) conflicts with \(target)"
                conflict.informativeText = "Nothing was changed. Merge in a "
                    + "terminal to resolve the conflicts by hand (or ask an "
                    + "agent to), then remove the worktree."
                conflict.addButton(withTitle: "Merge in Terminal")
                conflict.addButton(withTitle: "Cancel")
                if conflict.runModal() == .alertFirstButtonReturn {
                    runGit(
                        "git merge " + branch.strippingTerminalControls.shellQuoted,
                        in: repo, execute: true
                    )
                }
            case let .failed(message):
                showGitError("Couldn't merge", message)
            }
        }
    }

    /// Step off a worktree that's about to vanish: the workspace moves to
    /// the main checkout, and its shells close (a shell in a deleted
    /// folder is a dead end).
    private func leaveWorktree(_ tree: String) {
        if chatTarget?.path == tree,
           let repo = GitWorktrees.mainRepo(ofWorktree: tree) {
            openProjectChats(repo)
        }
        terminals.closePane(for: tree)
    }

    private func showGitError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    @ViewBuilder
    private func subServersSection(_ path: String) -> some View {
        let live = servers.devServers.filter { $0.cwd == path }
        let recent = live.isEmpty
            ? servers.recents.first(where: { $0.projectPath == path })
            : nil
        VStack(alignment: .leading, spacing: 2) {
            SubSectionHeader(
                title: "SERVERS", addHelp: "Start the dev server",
                onAdd: { startProjectDevServer(path) },
                onMoveToBar: { moveToBar(.servers) }
            )
            ForEach(live, id: \.id) { server in
                SubSidebarRow(
                    title: "Localhost:" + String(server.port),
                    dot: Theme.dotActive,
                    selected: subServerFlyoutID == server.id
                ) {
                    withAnimation(Theme.quick) {
                        subServerFlyoutID = server.id
                    }
                }
                .anchorPreference(
                    key: SidebarFlyoutAnchorKey.self, value: .bounds
                ) { ["subserver:" + server.id: $0] }
            }
            if let recent {
                SubSidebarRow(
                    title: "Localhost:" + String(recent.port),
                    dot: Theme.dotIdle, muted: true,
                    selected: false
                ) { toggleRightPanel(.server(recent.id)) }
            }
        }
    }

    @ViewBuilder
    private func subChatsSection(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SubSectionHeader(
                title: "CHATS", addHelp: "",
                onMoveToBar: { moveToBar(.chats) },
                onOptions: { popChatsOptions(path) }
            )
            // Ten at a time — a long-lived project has hundreds, and the
            // panel is a card that hugs its content, so an unbounded list
            // would swallow the workspace. "Show more" reveals the next
            // page; the count is per project and lives with the view.
            let all = listedChats(for: path)
            let shown = Self.chatsPageSize * (1 + chatsPagesRevealed)
            ForEach(all.prefix(shown)) { ref in
                SubSidebarRow(
                    title: chatTitler.displayTitle(ref),
                    busy: ChatSessionHub.shared.sessions[ref.filePath]
                        .map { $0.phase != .idle } ?? false,
                    selected: docTarget == nil && inboxTarget == nil && chatTarget?.sessionFile == ref.filePath
                ) { openChat(project: path, file: ref.filePath) }
                // Same menu as the chat page's rows — one definition.
                .contextMenu { chatContextMenu(project: path, ref: ref) }
            }
            if all.count > shown {
                ShowMoreRow(remaining: all.count - shown) {
                    chatsPagesRevealed += 1
                }
            }
            CreateRow(title: "New chat") { newChat(in: path) }
        }
    }

    private static let chatsPageSize = 5

    /// The project's documents as a module card: its `docs/*.md`, then
    /// the GLOBAL group shared by every project. Rows open the editor
    /// as the workspace surface.
    @ViewBuilder
    private func subDocsSection(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SubSectionHeader(
                title: "DOCS", addHelp: "New document",
                onAdd: { newDocument(in: DocumentStore.docsDir(for: path)) },
                onMoveToBar: { moveToBar(.docs) }
            )
            docRows(path, dismiss: false)
        }
    }

    /// The rows both homes share (side-panel card, bar dropdown).
    @ViewBuilder
    private func docRows(_ path: String, dismiss: Bool) -> some View {
        let project = documents.docs(for: path)
        if project.isEmpty {
            dropdownEmpty("No documents yet")
        }
        ForEach(project) { ref in
            docRow(ref, dismiss: dismiss)
        }
        DocGroupLabel(title: "GLOBAL", addHelp: "New global document") {
            newDocument(in: DocumentStore.globalDir)
        }
        if documents.globalDocs.isEmpty {
            dropdownEmpty("No global documents")
        }
        ForEach(documents.globalDocs) { ref in
            docRow(ref, dismiss: dismiss)
        }
    }

    /// The MCP servers of the chat on screen (or the project's).
    private func subMCPSection(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SubSectionHeader(
                title: "MCPS", addHelp: "",
                onMoveToBar: { moveToBar(.mcps) }
            )
            mcpRows(path, dismiss: false)
        }
    }

    /// The rows both homes share. The open chat's live Claude process
    /// when there is one; otherwise the project's list.
    private func mcpRows(_ path: String, dismiss: Bool) -> some View {
        let file = chatTarget?.path == path && docTarget == nil && inboxTarget == nil
            && !terminalSurfaceShowing ? chatTarget?.sessionFile : nil
        return MCPModuleRows(
            session: file.flatMap { chatHub.sessions[$0] },
            store: mcp, path: path
        ) {
            if dismiss { withAnimation(Theme.quick) { barDropdown = nil } }
            mcpDialogPath = path
        }
        .task(id: path) { mcp.refreshIfStale(path: path) }
    }

    /// The repo's open pull requests and issues as a module card.
    @ViewBuilder
    private func subInboxSection(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SubSectionHeader(
                title: "INBOX", addHelp: "New issue on GitHub",
                onAdd: { newIssue(in: path) },
                onMoveToBar: { moveToBar(.inbox) }
            )
            inboxRows(path, dismiss: false)
        }
    }

    /// The rows both homes share (side-panel card, bar dropdown).
    @ViewBuilder
    private func inboxRows(_ path: String, dismiss: Bool) -> some View {
        InboxModuleRows(
            project: path, store: inbox,
            selectedNumber: inboxTarget?.path == path ? inboxTarget?.number : nil
        ) { item in
            if dismiss { withAnimation(Theme.quick) { barDropdown = nil } }
            openInboxItem(project: path, number: item.number)
        }
        if inbox.repos[path] != nil {
            InboxAutomationRow(project: path) {
                if dismiss { withAnimation(Theme.quick) { barDropdown = nil } }
                toggleRightPanel(.inboxPolicy(project: path))
            }
        }
    }

    /// "Work on it": the PR as a kept worktree, selected like any project.
    private func workOnPull(number: Int, in path: String) {
        Task {
            let result = await Task.detached {
                GitWorktrees.checkoutPull(number: number, from: path)
            }.value
            switch result {
            case let .success(dest):
                git.refreshWorktrees()
                select(.project(dest))
            case let .failure(failure):
                showGitError("Couldn't check out the pull request", failure.message)
            }
        }
    }

    /// Open an issue / PR as the workspace surface.
    private func openInboxItem(project: String, number: Int) {
        if chatTarget?.path != project {
            chatTarget = ChatTarget(path: project, sessionFile: nil)
        }
        detailShowsTerminal = false
        docTarget = nil
        inboxTarget = InboxTarget(path: project, number: number)
    }

    private func closeInboxItem() {
        inboxTarget = nil
    }

    /// GitHub's own new-issue form — Houston never writes to GitHub.
    private func newIssue(in path: String) {
        guard let repo = inbox.repos[path],
              let url = URL(string: repo.url + "/issues/new") else { return }
        NSWorkspace.shared.open(url)
    }

    private func docRow(_ ref: DocRef, dismiss: Bool) -> some View {
        SubSidebarRow(title: ref.title, selected: docTarget == ref.path) {
            if dismiss { withAnimation(Theme.quick) { barDropdown = nil } }
            openDocument(ref.path)
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ref.path)])
            }
            Button("Move to Trash") {
                if docTarget == ref.path { closeDocument() }
                documents.trash(ref.path)
            }
        }
    }

    /// Open a document as the workspace surface. Its project (or, for a
    /// global doc, the current workspace) hosts the top bar.
    private func openDocument(_ path: String) {
        let project = DocumentStore.project(of: path)
            ?? chatTarget?.path ?? selection?.projectPath
        guard project != nil else { return }
        // A dialog over whatever is showing — the chat, terminal or
        // inbox page underneath stays exactly as it was.
        withAnimation(.easeOut(duration: 0.15)) { docTarget = path }
    }

    private func newDocument(in dir: String) {
        guard let ref = documents.create(in: dir) else { return }
        openDocument(ref.path)
    }

    private func closeDocument() {
        withAnimation(.easeOut(duration: 0.15)) { docTarget = nil }
    }

    private func renameDocument(_ path: String, to title: String) {
        guard let moved = documents.rename(path, to: title) else { return }
        // A shared document keeps its link through a rename.
        DocShareStore.shared.moved(from: path, to: moved)
        if docTarget == path { docTarget = moved }
    }

    /// "docs/Spec.md" under its project, "Global" for the shared folder.
    private func documentSubtitle(_ path: String) -> String {
        if let project = DocumentStore.project(of: path) {
            return "docs/" + (path as NSString).lastPathComponent
                + (chatTarget?.path == project ? "" : " · " + displayProjectName(project))
        }
        return "Global · " + (path as NSString).lastPathComponent
    }

    /// Start the project's own dev server: a terminal plus the detected
    /// dev command (plain terminal when the project declares none).
    private func startProjectDevServer(_ path: String) {
        _ = terminals.pane(for: path)
        select(.project(path))
        if let command = DevCommandDetect.detect(projectPath: path) {
            terminals.send(command.command + "\n", to: path)
        }
    }

    private func pushProjectServer(_ sid: String) {
        withAnimation(sheetSpring) { projectPanelServer = sid }
    }

    /// The pushed server page, in-panel: the SAME compact card the
    /// sidebar's servers flyout shows (2026-09-22) — back-arrow header,
    /// Browser/Inspector rows, sharing toggles, Stop.
    @ViewBuilder
    private func projectServerDetail(_ sid: String) -> some View {
        if let server = liveServer(for: sid) {
            ServerFlyoutCard(
                server: server, share: share, relay: relay,
                onBack: { popProjectServer() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 2)
        } else if let recent = servers.recent(matching: sid) {
            OffServerPanel(
                recent: recent,
                busyPorts: Dictionary(
                    servers.devServers.map { ($0.port, $0.project ?? $0.command) },
                    uniquingKeysWith: { a, _ in a }
                ),
                docked: rightPanelDocked,
                onBack: { popProjectServer() },
                onStart: { command in
                    _ = terminals.pane(for: recent.projectPath)
                    select(.project(recent.projectPath))
                    terminals.send(command + "\n", to: recent.projectPath)
                }
            )
        } else {
            rightSheetPlaceholder("This server is no longer listening.")
        }
    }

    private func popProjectServer() {
        withAnimation(sheetSpring) { projectPanelServer = nil }
    }

    /// The chats the panel lists (same filter the sidebar nesting used):
    /// dismissed husks and rolled-over segments hidden, pinned first.
    private func listedChats(for path: String) -> [ChatSessionRef] {
        let all = (chatIndex.chats[path] ?? []).filter {
            !capsuleStore.isDismissed($0.filePath)
                && !chatMeta.supersededFiles.contains($0.filePath)
        }
        return chatMeta.arrangeSidebar(all)
    }

    private func archivedChats(for path: String) -> [ChatSessionRef] {
        (chatIndex.chats[path] ?? []).filter {
            chatMeta.archived.contains($0.filePath)
                && !capsuleStore.isDismissed($0.filePath)
                && !chatMeta.supersededFiles.contains($0.filePath)
        }
    }

    /// Chat page: every chat as a two-line row (title + timestamp over a
    /// one-line snippet) — no truncation, the list just scrolls — with
    /// the Archived fold at the bottom. New chat lives in the header.
    private func projectChatPage(for path: String) -> some View {
        let refs = listedChats(for: path)
        let archived = archivedChats(for: path)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(refs) { ref in
                    chatPanelRow(project: path, ref: ref)
                }
                if !archived.isEmpty {
                    PanelRow(action: {
                        if archivedShown.contains(path) {
                            archivedShown.remove(path)
                        } else {
                            archivedShown.insert(path)
                        }
                    }) { _ in
                        Text(archivedShown.contains(path)
                            ? "Hide archived" : "Archived (\(archived.count))")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.vertical, 6)
                    }
                    if archivedShown.contains(path) {
                        ForEach(archived) { ref in
                            chatPanelRow(project: path, ref: ref)
                        }
                    }
                }
            }
            // Breathing room between the rows and the panel's edges.
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
        }
    }

    /// One chat: title + pin/branch marks + (busy dot | timestamp, or the
    /// archive ✕ on hover) over the snippet. Keeps every function the old
    /// nested rows had — click opens, drag attaches to a composer,
    /// right-click carries the full menu.
    private func chatPanelRow(project: String, ref: ChatSessionRef) -> some View {
        let file = ref.filePath
        let open = chatTarget?.path == project && chatTarget?.sessionFile == file
        let phase = ChatSessionHub.shared.sessions[file]?.phase
        let busy = phase != nil && phase != .idle
        return PanelRow(
            selected: open,
            action: { openChat(project: project, file: file) }
        ) { _ in
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(chatTitler.displayTitle(ref))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if chatMeta.pinned.contains(file) {
                        LucideIcon("pin", size: 10)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if chatMeta.branches[file] != nil {
                        LucideIcon("git-branch", size: 10)
                            .foregroundStyle(Theme.textSecondary)
                            .help("Branched from another chat")
                    }
                    Spacer(minLength: 8)
                    // Quiet rows (2026-09-21): no timestamp, no hover ✕ —
                    // archive lives in the context menu; only the busy
                    // dot surfaces state.
                    if busy {
                        Circle()
                            .fill(Theme.dotActive)
                            .frame(width: 6, height: 6)
                    }
                }
                // The snippet observes its own store in a leaf view, so
                // snippets streaming in re-render one row each — not the
                // whole window (the root observed the store before, and
                // every publish invalidated the full body).
                SnippetText(file: file)
            }
            .padding(.vertical, 7)
        }
        .contextMenu { chatContextMenu(project: project, ref: ref) }
        .onDrag {
            let reference = ChatCapsule(
                id: file, project: project, sourceFile: file,
                harness: ref.harness.rawValue,
                title: chatTitler.displayTitle(ref), sealedAt: Date()
            ).referenceText
            return NSItemProvider(object: reference as NSString)
        }
        .onAppear { ChatIndexStore.Snippets.shared.ensure(ref) }
    }

    /// Same actions the sidebar's NSMenu carried, as a SwiftUI menu.
    @ViewBuilder
    private func chatContextMenu(project: String, ref: ChatSessionRef) -> some View {
        let file = ref.filePath
        let running = ChatSessionHub.shared.sessions[file]?.running == true
        Button("Rename…") { ChatRowActions.promptRename(ref) }
        Button(chatMeta.pinned.contains(file) ? "Unpin" : "Pin") {
            chatMeta.togglePin(file)
        }
        Button(chatMeta.archived.contains(file) ? "Unarchive" : "Archive") {
            // Archiving goes through archiveChat, not a bare flag flip —
            // it refuses a chat mid-turn, shuts the warm session down,
            // and moves the open view off the archived chat.
            if chatMeta.archived.contains(file) {
                chatMeta.toggleArchive(file)
            } else {
                archiveChat(project: project, file: file)
            }
        }
        Button("Delete Permanently…") { deleteChat(project: project, file: file) }
            .disabled(running)
        Divider()
        // Another project's store — an export + remove (the CLIs key
        // sessions by directory). Disabled mid-turn: the live session
        // would keep appending to a file that's about to be trashed.
        Menu("Move to Project") {
            ForEach(store.pinnedProjects.filter { $0 != project }, id: \.self) { other in
                Button(displayProjectName(other)) {
                    moveChat(ref, from: project, to: other)
                }
            }
        }
        .disabled(running || store.pinnedProjects.count < 2)
        Divider()
        Button("Share…") { ChatRowActions.share(ref) }
        Menu("Copy") {
            Button("Copy Title") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(
                    chatTitler.displayTitle(ref), forType: .string
                )
            }
            Button("Copy Transcript") { ChatRowActions.copyTranscript(ref) }
            Button("Copy Transcript Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file, forType: .string)
            }
        }
        Menu("Fork") {
            Button("Branch Chat") {
                ChatRowActions.duplicate(ref, project: project, asBranch: true)
            }
            Button("Duplicate") { ChatRowActions.duplicate(ref, project: project) }
        }
        Divider()
        // The chat's PROJECT folder in an editor, a terminal, or Finder —
        // installed apps only, so nothing here is a dead item.
        Menu("Open in") {
            ForEach(Actions.ExternalApp.allCases.filter(\.installed)) { app in
                Button(app.title) { Actions.open(path: project, in: app) }
            }
            Divider()
            Button("Transcript in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: file)]
                )
            }
        }
    }

    /// Move a chat to another project: the row leaves this list, the
    /// open view (if it was this chat) lands on the destination's copy.
    private func moveChat(_ ref: ChatSessionRef, from project: String, to destination: String) {
        let wasOpen = chatTarget?.sessionFile == ref.filePath
        ChatRowActions.move(ref, from: project, to: destination) { moved in
            guard wasOpen else { return }
            if let moved {
                chatTarget = ChatTarget(path: destination, sessionFile: moved)
            } else {
                chatTarget = ChatTarget(path: project, sessionFile: nil)
            }
        }
    }

    /// Archive a chat: it folds under the project's Archived toggle,
    /// transcript untouched. A chat mid-turn keeps running.
    private func archiveChat(project: String, file: String) {
        guard !file.isEmpty,
              ChatSessionHub.shared.sessions[file]?.running != true else { return }
        ChatSessionHub.shared.forget(file: file)
        if !chatMeta.archived.contains(file) {
            chatMeta.toggleArchive(file)
        }
        if chatTarget?.sessionFile == file {
            chatTarget = ChatTarget(path: project, sessionFile: nil)
        }
    }

    /// Delete a chat for good: confirm, shut its live session down, remove
    /// the transcript (not trashed — the menu item says permanently, so it
    /// is), and fall back to the project's chat list if it was open.
    private func deleteChat(project: String, file: String) {
        let alert = NSAlert()
        alert.messageText = "Delete this chat permanently?"
        alert.informativeText = "The transcript is removed from disk. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ChatSessionHub.shared.forget(file: file)
        ChatMetaStore.shared.forget(file)
        CapsuleStore.shared.forget(file: file)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: file))
        if chatTarget?.sessionFile == file {
            chatTarget = ChatTarget(path: project, sessionFile: nil)
        }
        chatIndex.refresh(project, force: true)
    }

    /// The project row's "+" — the new-chat empty state; chats live
    /// outside terminals now (sends run through `ChatSessionHub`).
    private func newChat(in path: String) {
        // A stale draft (a finished turn that never promoted onto its
        // file) would hijack the empty state and make "+" look dead — a
        // fresh "+" means a fresh chat, so anything idle is discarded.
        if let draft = ChatSessionHub.shared.drafts[path], !draft.running {
            ChatSessionHub.shared.discardDraft(in: path)
        }
        chatTarget = ChatTarget(path: path, sessionFile: nil)
        detailShowsTerminal = false
        chatIndex.refresh(path, force: true)
    }

    /// The project row's terminal button — another plain shell. In the
    /// workspace (chat open on this project) the new terminal also lands
    /// the Terminals section in the side panel, so the created shell is
    /// visible as a row there — and `select` keeps the top bar + side
    /// panel on screen, swapping only the surface underneath.
    private func newTerminal(in path: String) {
        if terminals.hasPane(for: path) {
            if let tab = terminals.newTab(in: path) {
                select(.shell(path: path, tab: tab.id))
            }
        } else {
            select(.project(path))
        }
    }

    /// Types into the exact pane the status snapshot came from — the feed
    /// keys payloads by pane id, so the command can't land in a sibling
    /// shell.
    private func sendToSnapshotPane(_ text: String, snapshot: StatusLineSnapshot) {
        guard let path = selection?.projectPath,
              let pane = (terminals.tabs[path] ?? [])
                  .flatMap(\.panes)
                  .first(where: { $0.id.uuidString == snapshot.paneID })
        else { return }
        pane.send(text)
    }

    private func switchModel(to arg: String, snapshot: StatusLineSnapshot) {
        sendToSnapshotPane("/model \(arg)\n", snapshot: snapshot)
    }

    private func height(for entry: SidebarEntry) -> CGFloat {
        switch entry {
        case .header:
            // The space above the bottom-aligned label IS the gap between
            // sections; just tall enough for the "+" button's hit area.
            return 20
        case .folder:
            // 26 of content + 4 of in-row vertical padding.
            return 30
        case let .divider(key):
            // The drop slot stands in for a project row; otherwise a
            // hairline with a little air either side.
            return key == Self.pinSlotKey ? 30 : 11
        case .branch:
            return 26
        case let .action(key, _):
            // "New" stands in for the first terminal row — same height as one
            // (28pt), so the sections below don't jump when it's swapped out.
            if key == Self.otherProjectsKey { return 30 }
            if key.hasPrefix(Self.mergedKeyPrefix) { return 24 }
            return key == "new-terminal" ? 28 : 24
        case .row:
            return 28
        }
    }

    // MARK: - Sidebar rows

    /// Where the dragged project will land.
    private var pinSlotShape: some View {
        RoundedRectangle(cornerRadius: Theme.radiusControl)
            .fill(chatStyle.bubble.opacity(0.14))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .strokeBorder(
                        chatStyle.bubble.opacity(0.8),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            )
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
    }

    @ViewBuilder
    private func row(for entry: SidebarEntry, hovered: Bool) -> some View {
        switch entry {
        case .divider(Self.pinSlotKey):
            pinSlotShape
        case .divider:
            Rectangle()
                .fill(Theme.borderSidebar)
                .frame(height: 1)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
        case let .header(title):
            HStack(alignment: .bottom, spacing: 0) {
                Text(title.uppercased())
                    .font(Theme.Fonts.meta)
                    .kerning(0.5)
                    .foregroundStyle(Theme.heading)
                    .padding(.bottom, 4)
                Spacer(minLength: 0)
                if title == "Terminals" {
                    // Revealed by row hover; opacity (not `if`) so the
                    // header's layout never shifts under the pointer.
                    HeaderPlusButton(help: "New terminal in the home folder") {
                        let home = NSHomeDirectory()
                        if terminals.hasPane(for: home),
                           let tab = terminals.newTab(in: home) {
                            select(.shell(path: home, tab: tab.id))
                        } else {
                            select(.project(home))
                        }
                    }
                    .opacity(hovered ? 1 : 0)
                } else if title == "Projects" {
                    HeaderPlusButton(icon: "folder-plus", help: "Add a project") {
                        addFolder()
                    }
                    .opacity(hovered ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // The pinned rows start under this header: the drag's slots
            // are measured from it.
            .background {
                if title == "Projects" {
                    PullHoverAnchorView(anchor: projectsHeaderAnchor).allowsHitTesting(false)
                }
            }
            .padding(.leading, 10)
            // 10 + half the 20pt button = the 20pt center line every
            // hover icon in the sidebar right-aligns to (RowChrome rows:
            // 3 inset + 8 padding + half an 18pt frame).
            .padding(.trailing, 10)

        case let .action(key, title) where key == Self.otherProjectsKey:
            // Every project that isn't pinned, as a menu beside the row.
            otherProjectsRow(
                title: title,
                hovered: hovered || pinDropTarget == false || railOtherProjectsShown
            )
            .background(PullHoverAnchorView(anchor: otherProjectsAnchor).allowsHitTesting(false))
            .onTapGesture { toggleOtherProjectsFlyout() }

        case let .action(key, title) where key.hasPrefix(Self.mergedKeyPrefix):
            let repo = String(key.dropFirst(Self.mergedKeyPrefix.count))
            MergedBranchesRow(
                count: Int(title) ?? 0,
                expanded: expandedMerged.contains(repo),
                hovered: hovered
            )
            .onTapGesture {
                if !expandedMerged.insert(repo).inserted { expandedMerged.remove(repo) }
            }

        case let .action(_, title):
            // "new-terminal": the Terminals section's stand-in while no
            // shell is open.
            actionRowLabel(title: title, hovered: hovered)
                .onTapGesture { runAction("new-terminal") }

        case let .folder(path, folderName):
            // A project row (2026-09-20 layout): clicking it opens the
            // project's chat list in the right sheet and its chat home in
            // the center — nothing nests beneath it anymore. Hover carries
            // the quick actions ("+" starts a chat, the terminal glyph
            // adds an instance up in Terminals); a working chat anywhere
            // in the project surfaces as the trailing accent dot.
            let chatOpen = chatTarget?.path == path && !terminalSurfaceShowing
                && branchHistory == nil
            let busy = chatHub.sessions.values.contains {
                $0.projectPath == path && $0.phase != .idle
            }
            let nested = isNestedWorktree(path)
            let pulls = nested ? worktreePulls(path) : []
            HStack(spacing: 9) {
                // Projects carry no icon (2026-12-14): names sit flush
                // left. A worktree keeps its branch's pull request status.
                if nested {
                    PullStatusIcon(pulls: pulls)
                        .frame(width: 13, height: 18)
                }
                Text(folderName)
                    // Regular weight at 0.85 — headers should sit in the
                    // chrome, not shout over the rows (2026-09-12).
                    .font(.system(size: nested ? 12 : 14))
                    .foregroundStyle(Theme.text.opacity(0.85))
                    .lineLimit(1)
                // Fold toggle, right of the name, on hover.
                if !nested, hovered, hasChildRows(path) {
                    let collapsed = settings.collapsedProjects.contains(path)
                    FoldChevron(collapsed: collapsed) { toggleCollapsed(path) }
                }
                Spacer(minLength: 0)
                if busy, !hovered {
                    Circle()
                        .fill(Theme.dotActive)
                        .frame(width: 6, height: 6)
                }
                if hovered {
                    HStack(spacing: 1) {
                        RowActionIcon(
                            symbol: "plus", help: "New chat", size: 12
                        ) {
                            newChat(in: path)
                        }
                        RowActionIcon(
                            symbol: "square-terminal", help: "New terminal", size: 12
                        ) {
                            newTerminal(in: path)
                        }
                    }
                }
            }
            // Worktrees indent under their project; the hover chrome
            // still spans the row.
            .padding(.leading, nested ? 8 : 0)
            // The breathing room lives inside the row (and its hover
            // chrome), not as a gap between rows.
            .padding(.vertical, 2)
            .modifier(RowChrome(hovered: hovered, selected: chatOpen, cornerRadius: 7))
            .modifier(PullHover(hovered: hovered, pulls: pulls))
            .onTapGesture { openProjectChats(path) }
            // While this pinned project is dragged, its row IS the slot.
            // Hidden, not removed: the drag's gesture lives on this row.
            .opacity(draggedPin == path ? 0 : 1)
            .overlay { if draggedPin == path { pinSlotShape } }
            // Drag a project across the line to pin or unpin it.
            .modifier(ProjectPinDrag(
                enabled: !nested,
                onMove: { projectDragMoved(path) },
                onEnd: { projectDragEnded(path) }
            ))

        case let .branch(repo, branch):
            BranchSidebarRow(
                name: branch,
                current: branchPulls.listings[repo]?.current == branch,
                pulls: branchPulls.pulls(project: repo, branch: branch),
                hovered: hovered,
                isDefault: branchPulls.listings[repo]?.defaultBranch == branch,
                merged: branchPulls.mergedBranches[repo]?[branch] != nil,
                muted: isOldMerged(branch, in: repo),
                selected: branchHistory == BranchRef(repo: repo, name: branch),
                onOpen: {
                    showHistory = false
                    branchHistory = BranchRef(repo: repo, name: branch)
                }
            )

        case let .row(id, title):
            switch id {
            case let .project(path):
                let mainTab = terminals.tabs[path]?.first?.id
                let renaming = mainTab != nil
                    && renameTarget == mainTab.map { RenameTarget(path: path, tabID: $0) }
                SidebarRow(
                    name: renaming
                        ? currentRowName(path: path, tabID: mainTab!) : title,
                    hasTerminal: true,
                    // Gated on the process scan so a killed agent (no
                    // Stop hook ever fires) can't pulse forever.
                    working: terminals.agents[path] != nil
                        && notify.isWorking(path: path),
                    needsAttention: notify.hasAttention(path: path),
                    hovered: hovered,
                    selected: highlightedSelection == id,
                    onClose: { closeTerminal(path) },
                    renaming: renaming,
                    onRename: { result in
                        if let mainTab {
                            finishInlineRename(path: path, tabID: mainTab, result: result)
                        }
                    }
                )
            case let .shell(path, tabID):
                let renaming = renameTarget == RenameTarget(path: path, tabID: tabID)
                SidebarRow(
                    name: renaming ? currentRowName(path: path, tabID: tabID) : title,
                    hasTerminal: true,
                    working: terminals.agents[path] != nil
                        && notify.isWorking(path: path, tab: tabID),
                    needsAttention: notify.hasAttention(path: path, tab: tabID),
                    hovered: hovered,
                    selected: highlightedSelection == id,
                    onClose: { terminals.closeTab(path: path, tabID: tabID) },
                    renaming: renaming,
                    onRename: { result in
                        finishInlineRename(path: path, tabID: tabID, result: result)
                    }
                )
            }
        }
    }

    /// Everything `row(for:hovered:)` reads, flattened. Cheap to build and
    /// compare; keeps rows from being re-hosted on every poll.
    private func contentKey(for entry: SidebarEntry, hovered: Bool) -> String {
        switch entry {
        case let .header(title):
            // Hover is content here: the Terminals "+" reveals on it.
            return "h:\(title)|\(hovered ? "h" : "-")"
        case let .divider(key):
            return "d:\(key)|\(key == Self.pinSlotKey ? chatStyle.bubbleHex : "")"
        case let .action(key, title):
            return "a:\(key)|\(title)|\(hovered ? "h" : "-")"
                + (key == Self.otherProjectsKey && railOtherProjectsShown ? "|o" : "")
                + (key == Self.otherProjectsKey && pinDropTarget == false ? "|t" : "")
                + (expandedMerged.contains(String(key.dropFirst(Self.mergedKeyPrefix.count))) ? "|e" : "")
        case let .folder(path, folderName):
            let chatOpen = chatTarget?.path == path && !terminalSurfaceShowing
                && branchHistory == nil
            let busy = chatHub.sessions.values.contains {
                $0.projectPath == path && $0.phase != .idle
            }
            return "f:\(folderName)|\(busy ? "w" : "-")|\(isNestedWorktree(path) ? "n" : "-")"
                + (settings.collapsedProjects.contains(path) ? "|c" : "")
                + (hasChildRows(path) ? "|k" : "")
                + "|\(chatOpen ? "o" : "-")|\(hovered ? "h" : "-")|\(pullKey(worktreePulls(path)))"
                + (draggedPin == path ? "|d" + chatStyle.bubbleHex : "")
        case let .branch(repo, branch):
            let current = branchPulls.listings[repo]?.current == branch
            let open = branchHistory == BranchRef(repo: repo, name: branch)
            let base = branchPulls.listings[repo]?.defaultBranch == branch
            return "b:\(branch)|\(current ? "c" : "-")|\(hovered ? "h" : "-")|\(open ? "s" : "-")"
                + (base ? "|m" : "")
                + (branchPulls.mergedBranches[repo]?[branch] != nil ? "|g" : "")
                + (isOldMerged(branch, in: repo) ? "|o" : "")
                + "|\(pullKey(branchPulls.pulls(project: repo, branch: branch)))"
        case let .row(id, title):
            // Only what the row RENDERS rides in the key — folding in
            // agent labels and git status re-hosted rows whose pixels
            // could not change, on every poll that moved either.
            let selected = highlightedSelection == id
            switch id {
            case let .project(path):
                let renaming = renameTarget?.path == path
                    && renameTarget?.tabID == terminals.tabs[path]?.first?.id
                let working = terminals.agents[path] != nil
                    && notify.isWorking(path: path)
                return [
                    title, "t",
                    working ? "w" : "-",
                    notify.hasAttention(path: path) ? "!" : "-",
                    selected ? "s" : "-",
                    hovered ? "h" : "-",
                    renaming ? "r" : "-",
                ].joined(separator: "|")
            case let .shell(path, tab):
                let bang = notify.hasAttention(path: path, tab: tab) ? "!" : "-"
                let renaming = renameTarget == RenameTarget(path: path, tabID: tab)
                let working = terminals.agents[path] != nil
                    && notify.isWorking(path: path, tab: tab)
                return "sh:\(title)|\(tab)|\(working ? "w" : "-")|\(bang)|\(selected ? "s" : "-")|\(hovered ? "h" : "-")|\(renaming ? "r" : "-")"
            }
        }
    }

    // MARK: - Context menus

    private func menu(for entry: SidebarEntry) -> NSMenu? {
        if case let .branch(repo, branch) = entry {
            let menu = NSMenu()
            for pull in branchPulls.pulls(project: repo, branch: branch).prefix(6) {
                menu.addItem(ClosureMenuItem("Open Pull Request #\(pull.number)") {
                    Actions.openExternal(pull.url)
                })
            }
            if menu.items.count > 0 { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem("Copy Branch Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(branch, forType: .string)
            })
            return menu
        }
        if case let .folder(path, _) = entry {
            let menu = NSMenu()
            // Any directory can host a shell — a folder-of-folders group
            // included, not just its project children.
            menu.addItem(ClosureMenuItem("Open Terminal Here") {
                select(.project(path))
            })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Reveal in Finder") {
                Actions.revealInFinder(path: path)
            })
            menu.addItem(.separator())
            if isNestedWorktree(path) {
                let target = git.mainRepo(of: path).flatMap(BranchPeek.branch) ?? "Main"
                menu.addItem(ClosureMenuItem("Merge into \(target) and Remove…") {
                    mergeWorktree(path)
                })
                menu.addItem(ClosureMenuItem("Remove Worktree…") {
                    removeWorktree(path)
                })
                return menu
            }
            if BranchPeek.branch(path) != nil {
                menu.addItem(ClosureMenuItem("New Worktree…") {
                    newWorktree(from: path)
                })
                menu.addItem(.separator())
            }
            if store.pinnedProjects.contains(path) {
                menu.addItem(ClosureMenuItem(isStarred(path) ? "Unpin" : "Pin") {
                    toggleStar(path)
                })
            }
            menu.addItem(ClosureMenuItem("Remove from Sidebar") {
                // Project rows come from pinnedProjects; parent folder
                // groups from projectsDirs — clear the path from both.
                updateSettings {
                    $0.pinnedProjects.removeAll { $0 == path }
                    $0.projectsDirs.removeAll { $0 == path }
                    $0.starredProjects.removeAll { $0 == path }
                }
                store.settingsChanged()
            })
            return menu
        }
        // The "New" row: click opens a home shell; the menu carries what the
        // old header "+" offered — a second shell in the selected project.
        if case .action(key: "new-terminal", _) = entry {
            let menu = NSMenu()
            if let path = selection?.projectPath, terminals.hasPane(for: path) {
                menu.addItem(ClosureMenuItem("New shell in \(name(of: path))") {
                    if let tab = terminals.newTab(in: path) {
                        select(.shell(path: path, tab: tab.id))
                    }
                })
            }
            menu.addItem(ClosureMenuItem("New shell in home folder") {
                select(.project(NSHomeDirectory()))
            })
            return menu
        }
        guard let id = entry.selection else { return nil }
        let menu = NSMenu()
        switch id {
        case let .shell(path, tabID):
            // Key equivalents here are labels: the main menu dispatches the
            // actual shortcuts, the context menu just advertises them.
            let newHere = ClosureMenuItem("New Terminal Here") {
                if let tab = terminals.newTab(in: path) {
                    select(.shell(path: path, tab: tab.id))
                }
            }
            newHere.keyEquivalent = "d"
            newHere.keyEquivalentModifierMask = [.command]
            menu.addItem(newHere)
            let rename = ClosureMenuItem("Rename…") {
                renameTerminal(path: path, tabID: tabID)
            }
            rename.keyEquivalent = "r"
            rename.keyEquivalentModifierMask = [.command]
            menu.addItem(rename)
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Close Terminal") {
                terminals.closeTab(path: path, tabID: tabID)
            })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Reveal in Finder") {
                Actions.revealInFinder(path: path)
            })
        case let .project(path):
            if terminals.hasPane(for: path) {
                let start = ClosureMenuItem("Start Claude") {
                    terminals.start(.claude, in: path)
                }
                start.keyEquivalent = "\r"
                start.keyEquivalentModifierMask = [.command]
                menu.addItem(start)
                let newHere = ClosureMenuItem("New Terminal Here") {
                    if let tab = terminals.newTab(in: path) {
                        select(.shell(path: path, tab: tab.id))
                    }
                }
                newHere.keyEquivalent = "d"
                newHere.keyEquivalentModifierMask = [.command]
                menu.addItem(newHere)
                let rename = ClosureMenuItem("Rename…") {
                    if let tabID = terminals.tabs[path]?.first?.id {
                        renameTerminal(path: path, tabID: tabID)
                    }
                }
                rename.keyEquivalent = "r"
                rename.keyEquivalentModifierMask = [.command]
                menu.addItem(rename)
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem("Close Terminal") { closeTerminal(path) })
            } else {
                menu.addItem(ClosureMenuItem("Open Terminal") { terminals.pane(for: path) })
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Reveal in Finder") {
                Actions.revealInFinder(path: path)
            })
            if store.pinnedProjects.contains(path) {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(isStarred(path) ? "Unpin" : "Pin") {
                    toggleStar(path)
                })
                menu.addItem(ClosureMenuItem("Remove from Sidebar") {
                    updateSettings {
                        $0.pinnedProjects.removeAll { $0 == path }
                        $0.starredProjects.removeAll { $0 == path }
                    }
                    store.settingsChanged()
                })
            }
        }
        return menu
    }

    // MARK: - Selection rules

    /// Selecting a project must open its pane *before* the selection renders:
    /// the pane used to be created in a deferred Task, so SwiftUI drew a
    /// frame of the "No terminal open" fallback between the click and the
    /// pane existing — a visible flash on every first open. Every selection
    /// path (table click, quick-open, "+", server jump) runs in an event
    /// context where creating the pane synchronously is safe.
    private func select(_ target: SidebarSelection?) {
        closeHistory()
        if case let .project(path) = target {
            terminals.pane(for: path)
        }
        // A terminal always opens INSIDE the project workspace (top bar
        // + side panel) with the terminal as the surface (2026-09-27 —
        // the bare terminal page is gone from the sidebar path: a
        // Terminals row or New Terminal used to land on the old chrome-
        // less layout). Same project: just swap the surface; another
        // project: retarget the workspace to it first.
        if let target, let path = target.projectPath {
            if chatTarget?.path != path {
                chatTarget = ChatTarget(path: path, sessionFile: nil)
                chatIndex.refresh(path, force: true)
            }
            detailShowsTerminal = true
        }
        selection = target
        // Selecting a terminal row means "type here now": focus follows the
        // selection into the pane, so keys (including arrows) go to the
        // shell, not sidebar navigation.
        switch target {
        case let .project(path):
            terminals.focusTerminal(path: path)
        case let .shell(path, tabID):
            terminals.focusTerminal(path: path, tab: tabID)
        default:
            break
        }
    }

    /// What the sidebar HIGHLIGHTS as selected: nothing while a chat is
    /// on screen — the chat row wears the open state then, and a terminal
    /// row lit at the same time read as two selections. `selection` itself
    /// is untouched (git watch, status bar, and the return click's target
    /// all still need it).
    private var highlightedSelection: SidebarSelection? {
        // The terminal surface inside the workspace is a terminal on
        // screen too — its row lights; only the chat surface hides it.
        // A branch's history on screen: its own row is the lit one.
        if branchHistory != nil { return nil }
        return chatTarget == nil || detailShowsTerminal ? selection : nil
    }

    /// `$selection` for the table, routed through `select(_:)`.
    private var selectionBinding: Binding<SidebarSelection?> {
        Binding(
            get: { selection },
            set: { select($0) }
        )
    }

    /// Rows that may hold the selection, in sidebar display order: something
    /// is running in them.
    private var selectablePaths: [String] { terminalPaths }

    /// Invisible receiver for the menu's shortcut notifications. Split in
    /// two: one long onReceive chain is past what the type-checker will
    /// solve in reasonable time.
    private var shortcutListeners: some View {
        ZStack {
            primaryShortcutListeners
            chatListeners
        }
    }

    private var chatListeners: some View {
        Color.clear
            // Git follows the workspace (the Branches module's project),
            // falling back to a bare terminal selection.
            .onChange(of: chatTarget?.path) { _, path in
                git.watch(path ?? selection?.projectPath)
            }
            // A reply paragraph's "ask about this" — open (or toggle) the
            // thread panel in the right sheet.
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonOpenChatThread)
            ) { note in
                guard let info = note.userInfo,
                      let project = info["project"] as? String,
                      let file = info["file"] as? String,
                      let harness = info["harness"] as? String,
                      let anchor = info["anchor"] as? String else { return }
                toggleRightPanel(.chatThread(ChatThreadTarget(
                    project: project, file: file,
                    harnessRaw: harness, anchor: anchor
                )))
            }
            // A terminal pane's selection → a thread answered by a fork
            // of the pane's Claude session (`TerminalThreadStore`).
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonOpenTerminalThread)
            ) { note in
                guard let info = note.userInfo,
                      let paneID = info["paneID"] as? String,
                      let project = info["project"] as? String,
                      let selection = info["selection"] as? String else { return }
                openTerminalThread(paneID: paneID, project: project, selection: selection)
            }
            // A History row → a thread with a fresh Claude in the project.
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonOpenHistoryThread)
            ) { note in
                guard let project = note.userInfo?["project"] as? String,
                      let anchor = note.userInfo?["anchor"] as? String else { return }
                openHistoryThread(project: project, anchor: anchor)
            }
            // Edit ▸ Ask About Selection with a terminal focused: the
            // transcript view ignores it, the terminal manager threads it.
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonAskSelection)
            ) { _ in
                if NSApp.keyWindow?.firstResponder is HoustonTerminalView {
                    TerminalSessionManager.shared.askAboutFocusedSelection()
                }
            }
            // A chat continued under a new transcript file (context
            // rollover, cross-harness transplant): follow it, so the
            // sidebar highlight and the seal-protection don't point at
            // the sealed predecessor.
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonChatRekeyed)
            ) { note in
                guard let project = note.userInfo?["project"] as? String,
                      let file = note.userInfo?["file"] as? String
                else { return }
                // Follow when the open chat is the one being rekeyed —
                // matched by the new project, or by the path the browser
                // was opened under (`fromPath`: a project-less New Chat
                // promoted into its chosen project).
                let fromPath = note.userInfo?["fromPath"] as? String
                guard chatTarget?.path == project
                    || (fromPath != nil && chatTarget?.path == fromPath)
                else { return }
                chatTarget = ChatTarget(path: project, sessionFile: file)
            }
            // The auto-seal sweep lives in CapsuleStore; the view's only
            // job is telling it which chat is on screen (protected).
            .onChange(of: chatTarget) { old, target in
                capsuleStore.activeChatFile = target?.sessionFile
                var kept = keptChats.filter { $0 != old && $0 != target }
                if let old, old.sessionFile != nil { kept.insert(old, at: 0) }
                keptChats = Array(kept.prefix(Self.keptChatLimit))
            }
            // A CLI login flow (claude /login) runs in a home-directory
            // terminal pane — same pane→select→send pattern the server
            // panel's Start button uses.
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonRunLoginCommand)
            ) { note in
                guard let command = note.userInfo?["command"] as? String
                else { return }
                let home = NSHomeDirectory()
                _ = terminals.pane(for: home)
                chatTarget = nil
                select(.project(home))
                terminals.send(command + "\n", to: home)
            }
    }

    private var primaryShortcutListeners: some View {
        Color.clear
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonNewTerminalTab)
            ) { _ in newTerminalFromShortcut() }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonCycleTerminal)
            ) { note in cycleTerminal(by: note.userInfo?["delta"] as? Int ?? 1) }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonSelectTerminalIndex)
            ) { note in
                if let index = note.userInfo?["index"] as? Int {
                    let rows = orderedTerminalRows
                    if rows.indices.contains(index) { select(rows[index]) }
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonToggleSidebar)
            ) { _ in toggleSidebarCollapse() }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonToggleGitPanel)
            ) { _ in
                // The Branches module: its dropdown when it rides the bar;
                // in the side panel it's already on screen.
                if chatTarget != nil, !shownPanelItems.contains(.branches) {
                    toggleBarDropdown(.branches)
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonLaunchAgent)
            ) { _ in
                if let path = selection?.projectPath {
                    terminals.start(launchAgent, in: path)
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonOpenFolder)
            ) { _ in addFolder() }
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonRenameTerminal)
            ) { _ in renameSelectedTerminal() }
            // A capsule chip in a chat: open that capsule's transcript in
            // the right sheet.
            .onReceive(
                NotificationCenter.default.publisher(for: .houstonOpenCapsule)
            ) { note in
                guard let file = note.object as? String else { return }
                if let capsule = capsuleStore.capsule(forFile: file) {
                    openCapsuleDialog(capsule)
                } else if let project = chatTarget?.path {
                    // The capsule was dissolved — land on the shelf. Open,
                    // never toggle: with the shelf already showing, a
                    // toggle would CLOSE it and the click would read as
                    // doing nothing.
                    if rightPanel != .capsules(project: project) {
                        toggleRightPanel(.capsules(project: project))
                    }
                }
            }
    }

    /// ⌘R: rename whichever terminal row is selected — a nested shell
    /// renames itself, a project row renames its main terminal.
    private func renameSelectedTerminal() {
        switch selection {
        case let .shell(path, tabID):
            renameTerminal(path: path, tabID: tabID)
        case let .project(path):
            if let tabID = terminals.tabs[path]?.first?.id {
                renameTerminal(path: path, tabID: tabID)
            }
        default:
            break
        }
    }

    /// Every terminal row in sidebar display order — each project's main
    /// terminal, then its nested shells. ⌘1–⌘9 and ⌘⌥↑/↓ walk this list.
    private var orderedTerminalRows: [SidebarSelection] {
        terminalPaths.flatMap { path -> [SidebarSelection] in
            guard let tabs = terminals.tabs[path], !tabs.isEmpty else { return [] }
            return [.project(path)]
                + tabs.dropFirst().map { .shell(path: path, tab: $0.id) }
        }
    }

    /// ⌘T: another shell in the selected project's directory (the sidebar's
    /// nested "name · N" row), selected and focused. With no terminal open
    /// yet the same key opens the project's first one.
    private func newTerminalFromShortcut() {
        guard let path = selection?.projectPath else { return }
        if terminals.hasPane(for: path), let tab = terminals.newTab(in: path) {
            select(.shell(path: path, tab: tab.id))
        } else {
            select(.project(path))
        }
    }

    /// ⌘⌥↑/↓: step through `orderedTerminalRows`, wrapping at the ends.
    private func cycleTerminal(by delta: Int) {
        let rows = orderedTerminalRows
        guard !rows.isEmpty else { return }
        guard let selection, let current = rows.firstIndex(of: selection) else {
            select(rows[0])
            return
        }
        let next = ((current + delta) % rows.count + rows.count) % rows.count
        select(rows[next])
    }

    private func closeTerminal(_ path: String) {
        // Header X on a nested shell ends just that tab; the tab-prune
        // onChange moves the selection back to the project's main terminal.
        if case let .shell(shellPath, tabID) = selection, shellPath == path {
            terminals.closeTab(path: shellPath, tabID: tabID)
            return
        }
        let order = selectablePaths
        let index = order.firstIndex(of: path)
        let wasSelected = (selection == .project(path))

        // The ✕ ends only the project's main terminal. Extra "· N" tabs
        // are independent shells that happen to share the directory — the
        // next one is promoted to the main row (closeTab leaves the rest
        // of the list intact, and the sidebar derives its rows from it)
        // instead of being torn down alongside the first.
        if let main = terminals.tabs[path]?.first {
            terminals.closeTab(path: path, tabID: main.id)
        }
        if terminals.hasPane(for: path) {
            // A sibling survived and was promoted; a selection pointing
            // here still names a live terminal — nothing to reselect.
            return
        }

        guard wasSelected else { return }
        // Closing the workspace's own terminal returns to its chat — never
        // a jump to some other project's terminal.
        if chatTarget?.path == path {
            detailShowsTerminal = false
            selection = nil
            return
        }
        let remaining = order.filter { $0 != path }
        guard !remaining.isEmpty, let index else {
            selection = nil
            return
        }
        select(.project(remaining[min(index, remaining.count - 1)]))
    }

    /// A session ending on its own can strand the selection on a row that has
    /// dropped back to Projects.
    private func pruneSelectionIfStale() {
        guard let path = selection?.projectPath else { return }
        // Don't act on a partial picture — `ownedSessions` is empty before the
        // first poll completes, and pruning against that bounced the selection
        // to an unrelated project on launch.
        guard !ownedSessions.isEmpty else { return }
        guard !selectablePaths.contains(path) else { return }
        selection = selectablePaths.first.map { SidebarSelection.project($0) }
    }
}

// MARK: - Collapsed-rail pieces

/// The three sections the collapsed rail exposes as popovers.
private enum RailSection: String, Identifiable {
    case terminals, servers, projects

    var id: String { rawValue }

    var title: String {
        switch self {
        case .terminals: "Terminals"
        case .servers: "Servers"
        case .projects: "Projects"
        }
    }
}

/// One rail row for the instant-tooltip layer: label + position in the
/// rail's stack (the rule sits between rows 2 and 3).
private enum RailTipItem: Equatable {
    case newChat, newTerminal, servers, history, terminals, projects

    var label: String {
        switch self {
        case .newChat: "New Chat"
        case .newTerminal: "New Terminal"
        case .servers: "Servers"
        case .history: "History"
        case .terminals: "Terminals"
        case .projects: "Projects"
        }
    }

    var row: CGFloat {
        switch self {
        case .newChat: 0
        case .newTerminal: 1
        case .servers: 2
        case .history: 3
        case .terminals: 4
        case .projects: 5
        }
    }
}

/// `.onHover` as a passable modifier — lets a helper hand the same
/// enter/leave wiring to several buttons.
private struct HoverAction: ViewModifier {
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onHover(perform: action)
    }
}

/// A rail icon button: quiet glyph, hover fill, selected fill while its
/// popover is open.
private struct RailButton<Icon: View>: View {
    let help: String
    let active: Bool
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var hovered = false

    var body: some View {
        let button = Button(action: action) {
            icon()
                .frame(width: 34, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(active
                            ? Theme.buttonActiveFill
                            : (hovered ? Theme.rowHovered : .clear))
                )
                .overlay {
                    if active {
                        RoundedRectangle(cornerRadius: Theme.radiusControl)
                            .strokeBorder(Theme.buttonActiveStroke, lineWidth: 1.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        // Empty help = the caller labels the button itself (the rail's
        // instant tip layer) — don't stack the delayed system tooltip.
        return Group {
            if help.isEmpty { button } else { button.help(help) }
        }
    }
}

/// A row inside a rail popover. The popovers are plain SwiftUI (no
/// `NSTableView` here), so hover is tracked locally per row.
private struct PopoverRow<Content: View>: View {
    let height: CGFloat
    let action: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovered = false

    var body: some View {
        content(hovered)
            .frame(height: height)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { hovered = $0 }
    }
}

/// The floating label under the pointer while a project is dragged: its
/// own borderless child window, moved straight from the mouse events. It
/// was a SwiftUI view in the root overlay first, and re-laying that out
/// on every pointer move made the label trail the cursor (2026-12-07).
@MainActor
final class ProjectDragModel {
    private var panel: NSPanel?
    private var monitor: Any?
    private var name: String?

    func update(name: String, in window: NSWindow) {
        if self.name != name || panel?.isVisible != true { show(name, in: window) }
        follow()
    }

    func end() {
        name = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func show(_ name: String, in window: NSWindow) {
        self.name = name
        let panel = self.panel ?? {
            let p = NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: true
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            self.panel = p
            return p
        }()
        panel.appearance = window.effectiveAppearance
        let host = NSHostingView(rootView: ProjectDragGhost(name: name))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        if monitor == nil {
            // Every drag event, before SwiftUI's gesture hears of it.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
                MainActor.assumeIsolated { self?.follow() }
                return event
            }
        }
    }

    private func follow() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: mouse.x + 10, y: mouse.y - 6 - panel.frame.height))
    }
}

private struct ProjectDragGhost: View {
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            LucideIcon("folder", size: 13)
                .foregroundStyle(Theme.textSecondary)
            Text(name)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Theme.radiusControl).fill(Theme.menuFill))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .strokeBorder(Theme.borderSidebar, lineWidth: 1)
        )
        .fixedSize()
    }
}

/// A request to open the Connections dialog.
struct ConnectionsRequest: Equatable {
    let path: String
    let service: ServiceID?
}

/// One branch of one repo.
struct BranchRef: Equatable {
    let repo: String
    let name: String
}

/// The detail column's clip: its own bounds, plus a band along the top
/// that runs `overhang` further right, for a long top bar.
private struct BarOverhangClip: Shape {
    var overhang: CGFloat
    var band: CGFloat

    var animatableData: CGFloat {
        get { overhang }
        set { overhang = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if overhang > 0 {
            path.addRect(CGRect(
                x: rect.maxX - 1, y: rect.minY,
                width: overhang + 1, height: min(band, rect.height)
            ))
        }
        return path
    }
}

/// One segment of the top bar's Chat | Terminal switch. The whole
/// 28pt block is the click target.
private struct SurfaceSegment: View {
    let icon: String
    let label: String
    /// How many terminals the collapsed Terminal segment stands for.
    var count: Int? = nil
    let active: Bool
    /// Present = a terminal's segment: its right-click menu renames and
    /// closes it. No hover ✕ (2026-12-09): a control appearing under
    /// the pointer shoved the segments sideways.
    var onRename: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            LucideIcon(icon, size: 13)
            Text(label)
                .font(.system(size: 12, weight: active ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 110)
                .fixedSize()
            if let count {
                Text(String(count))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(Capsule().fill(Theme.text.opacity(0.08)))
            }
        }
        .foregroundStyle(active || hovered ? Theme.text : Theme.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: 28)
        // The selected segment is a raised chip: a clearly lighter fill,
        // a hairline edge and a soft shadow, so it reads at a glance.
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(active ? Theme.segmentActive : hovered ? Theme.text.opacity(0.05) : .clear)
                .overlay {
                    if active {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Theme.text.opacity(0.08), lineWidth: 1)
                    }
                }
                .shadow(color: .black.opacity(active ? 0.25 : 0), radius: 2, x: 0, y: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
        .help(active ? "Showing \(label)" : "Show \(label)")
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            if let onRename { Button("Rename…", action: onRename) }
            if let onClose {
                Divider()
                Button("Close Terminal", role: .destructive, action: onClose)
            }
        }
    }
}

/// The switch's "+": another terminal for this project.
private struct SurfaceAddButton: View {
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        LucideIcon("plus", size: 14)
            .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(hovered ? Theme.text.opacity(0.07) : .clear)
            )
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onTapGesture(perform: action)
            .help(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
    }
}

/// A workspace item's top-bar chip: a 30pt block that takes the click
/// anywhere on it and washes on hover.
private struct HeaderChip: View {
    let icon: String?
    let label: String
    var dotColor: Color? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 7) {
            if let icon {
                LucideIcon(icon, size: 13)
                    .foregroundStyle(Theme.textSecondary)
            }
            if let dotColor {
                Circle().fill(dotColor).frame(width: 6, height: 6)
            }
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(hovered ? Theme.text.opacity(0.06) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
        .accessibilityAddTraits(.isButton)
    }
}

/// Makes a project row draggable. The gesture only reports that the
/// pointer moved; the owner reads the live pointer itself.
private struct ProjectPinDrag: ViewModifier {
    let enabled: Bool
    let onMove: () -> Void
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { _ in onMove() }
                .onEnded { _ in onEnd() },
            including: enabled ? .all : .subviews
        )
    }
}

/// A sidebar row hosted in the rail's Projects flyout: supplies the hover
/// the table normally does. The row keeps its own tap; `dismisses` rows
/// also close the flyout.
private struct ProjectPopoverRow<Content: View>: View {
    let height: CGFloat
    let dismisses: Bool
    let onDismiss: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovered = false

    var body: some View {
        content(hovered)
            .frame(height: height)
            .onHover { hovered = $0 }
            .simultaneousGesture(TapGesture().onEnded {
                if dismisses { onDismiss() }
            })
    }
}

/// A chat row's one-line snippet. Observes the snippet store HERE, in the
/// leaf — snippets stream in one file at a time, and observing from the
/// root view invalidated the entire window per publish.
/// An animated trailing inset that only ever lands on whole pixels: the
/// animatable value is rounded every frame before it reaches layout.
/// Content that (re)renders while an ancestor sits at a fractional x
/// bakes that subpixel phase into its glyph raster and stays soft after
/// the animation settles (a full smeared pixel on a 1x display) — see
/// `rightSheetLayer`. Rounding per frame makes that impossible.
private struct WholePixelTrailingInset: ViewModifier, @MainActor Animatable {
    var inset: CGFloat
    var animatableData: CGFloat {
        get { inset }
        set { inset = newValue }
    }
    func body(content: Content) -> some View {
        content.padding(.trailing, inset.rounded())
    }
}

/// Width sibling of `WholePixelTrailingInset`, for the root HStack's
/// sheet-width reservation.
private struct WholePixelWidth: ViewModifier, @MainActor Animatable {
    var width: CGFloat
    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }
    func body(content: Content) -> some View {
        content.frame(width: width.rounded())
    }
}

/// The transition twin of `WholePixelTrailingInset`: a horizontal slide
/// whose offset is rounded every frame, used by the sheet's push/pop
/// grammar (`pageParent`/`pageChild`) in place of `.move`.
private struct WholePixelSlide: ViewModifier, @MainActor Animatable {
    var x: CGFloat
    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }
    func body(content: Content) -> some View {
        content.offset(x: x.rounded())
    }
}

private struct SnippetText: View {
    @ObservedObject private var snippets = ChatIndexStore.Snippets.shared
    let file: String

    var body: some View {
        let text = snippets.snippet(for: file) ?? ""
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }
}

/// A project-panel row: self-owned hover state, RowChrome highlight,
/// variable height (unlike `PopoverRow`, which fixes it).
private struct PanelRow<Content: View>: View {
    var selected = false
    let action: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovered = false

    var body: some View {
        content(hovered)
            .modifier(RowChrome(hovered: hovered, selected: selected))
            .onTapGesture(perform: action)
            .onHover { hovered = $0 }
    }
}

/// Accent pill in the sidebar footer while a newer release exists — the
/// quiet, persistent form of the update notice (the loud one is the manual
/// check's alert). Click installs in place and relaunches.
private struct UpdatePill: View {
    let version: String
    var busy: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                LucideIcon(busy
                    ? "refresh-ccw"
                    : "circle-arrow-down", size: 12)
                Text(busy ? "Updating…" : version)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(Theme.buttonActiveStroke)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(Theme.buttonActiveFill))
            .overlay(
                Capsule().strokeBorder(
                    Theme.buttonActiveStroke.opacity(hovered ? 0.9 : 0.35),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .disabled(busy)
        .help(busy
            ? "Updating Houston…"
            : "Update available — install Houston \(version)")
    }
}

/// A footer control in the gear's icon+label style — the bell/calendar rows
/// above Settings. With no label (the rail) it's the bare 22pt icon, badges
/// riding the corner; with one, the unread count / attention dot sits inline
/// after the text. Selected fill while its panel is open.
/// The sidebar panel's surface. Normally a frosted-glass panel with a
/// hairline on its top/right/bottom edges; in terminal view it goes
/// seamless — flat `sidebarFill`, no glass, no border — so the panel and
/// the page around the terminal read as one surface.
private struct SidebarSurface: ViewModifier {
    let shape: UnevenRoundedRectangle
    let seamless: Bool

    func body(content: Content) -> some View {
        content
            .background(ChromeGlass(shape: shape, flat: seamless))
            .clipShape(shape)
            .overlay {
                if !seamless {
                    // Hairline on top/right/bottom; the mask trims the
                    // left run, since the panel sits flush to the edge.
                    shape
                        .inset(by: 0.5)
                        .stroke(Theme.borderSidebar, lineWidth: 1)
                        .mask(Rectangle().padding(.leading, 2))
                }
            }
    }
}

/// One of the sidebar's three top tiles: icon over label in an even box,
/// a step darker than the sidebar panel, hairline border, hover lift.
/// The running-server tally: a soft green capsule badge — tinted fill,
/// text-grade green count, no stroke chrome.
/// One row of the sidebar's top list (New Chat / New Terminal / Tasks /
/// Servers): plain rows in the table's own chrome — no tile fill, no
/// box. The server tally is quiet gray text at the trailing edge, and
/// the server glyph stays neutral whatever's running (2026-09-21 — the
/// signal-green treatment came off).
private struct TopListRow: View {
    let icon: String
    let label: String
    var dot: Bool = false
    var active: Bool = false
    /// Draw the hand-drawn server glyph instead of an SF Symbol.
    var serverIcon: Bool = false
    /// Live tally (running dev servers), shown as quiet trailing text.
    var count: Int = 0
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            // Spacing 9 matches the project rows' icon-to-label gap, so
            // the labels share one left edge with the table below.
            HStack(spacing: 9) {
                Group {
                    if serverIcon {
                        ServerGlyph(color: Theme.textSecondary, size: 15)
                    } else {
                        LucideIcon(icon, size: 15)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 18)
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle()
                            .fill(Theme.dotDegraded)
                            .frame(width: 5, height: 5)
                            .offset(x: 2, y: -2)
                    }
                }
                Text(label)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    Text(String(count))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .modifier(RowChrome(hovered: hovered, selected: active, cornerRadius: 7))
            // Outside RowChrome: the chrome fills whatever height it is
            // given (table rows get theirs from the table), so a free-
            // standing row must cap itself or it stretches to share the
            // column.
            .frame(height: 30)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

private struct FooterLabeledButton: View {
    let icon: String
    var label: String? = nil
    var badgeCount: Int = 0
    var dot: Bool = false
    var active: Bool = false
    /// Overrides the glyph color (the Servers item goes signal-green
    /// while servers run).
    var iconTint: Color? = nil
    /// Quiet count to the label's right (live server tally) — plain gray
    /// text, not the amber attention badge.
    var count: Int = 0
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LucideIcon(icon, size: label == nil ? 14 : 15)
                    .foregroundStyle(iconTint ?? (label == nil
                        ? (hovered || active ? Theme.text : Theme.heading)
                        : Theme.text))
                if let label {
                    // Top-level items: 14pt regular at 0.85 — a size step
                    // above the rows without weight or full-white glare.
                    Text(label)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text.opacity(0.85))
                    badge
                    Spacer(minLength: 8)
                    // The count rides the row's far edge, right-justified.
                    if count > 0 {
                        Text(String(count))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .padding(.horizontal, label == nil ? 0 : 6)
            // Labeled items: 2px more air top and bottom, and the row
            // stretches the sidebar's width so the hover pill does too.
            .frame(width: label == nil ? 22 : nil, height: label == nil ? 22 : 30)
            .frame(
                maxWidth: label == nil ? nil : .infinity,
                alignment: .leading
            )
            // Badge INSIDE the button's frame, not overhanging the glyph —
            // an ancestor clips at the frame edge and was slicing the pill.
            .overlay(alignment: .topTrailing) {
                if label == nil { badge }
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .fill(active
                        ? Theme.buttonActiveFill
                        : (hovered ? Theme.rowHovered : .clear))
            )
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .strokeBorder(Theme.buttonActiveStroke, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }

    @ViewBuilder
    private var badge: some View {
        if badgeCount > 0 {
            // 14×14 fully-rounded; double digits widen the pill, never
            // taller.
            Text(String(badgeCount))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14)
                .frame(height: 14)
                .background(Capsule().fill(Theme.dotDegraded))
        } else if dot {
            Circle()
                .fill(Theme.dotDegraded)
                .frame(width: 5, height: 5)
        }
    }
}

/// Footer/rail icon button with the gear's quiet hover chrome.
struct FooterIconButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: 14)
                .foregroundStyle(hovered ? Theme.text : Theme.heading)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

// MARK: - Header button chrome

/// The design's header buttons: 30pt tall, #F3F3F3 fill, 6pt radius —
/// borderless unless active. Also used by the empty state's quick-open
/// buttons.
struct HeaderButtonChrome: ViewModifier {
    /// Accent fill + 2px inside border while the button's menu or panel is
    /// open.
    var active = false

    func body(content: Content) -> some View {
        content
            .frame(height: 30)
            .background(
                active ? Theme.buttonActiveFill : Theme.buttonFill,
                in: RoundedRectangle(cornerRadius: Theme.radiusControl)
            )
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .strokeBorder(Theme.buttonActiveStroke, lineWidth: 2)
                }
            }
    }
}

/// A header control that pops an `NSMenu` and reads as active while it's
/// open. SwiftUI's `Menu` exposes no open state, so the menu is popped
/// manually — `popUp` runs the tracking loop and returns on dismissal,
/// which is exactly the active window.
struct HeaderMenuButton<Label: View>: View {
    let makeMenu: () -> NSMenu
    @ViewBuilder let label: () -> Label
    @State private var box = MenuAnchorBox()
    @State private var isOpen = false

    var body: some View {
        Button {
            guard !isOpen, let anchor = box.view else { return }
            isOpen = true
            // Next tick so the active chrome renders a frame before the
            // menu's tracking loop takes over.
            DispatchQueue.main.async {
                makeMenu().popUp(
                    positioning: nil,
                    at: NSPoint(x: 0, y: -6),
                    in: anchor
                )
                isOpen = false
            }
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .modifier(HeaderButtonChrome(active: isOpen))
        .background(MenuAnchorReader(box: box))
    }
}

/// Weak handle to the AppKit view a popped menu anchors to.
final class MenuAnchorBox {
    weak var view: NSView?
}

struct MenuAnchorReader: NSViewRepresentable {
    let box: MenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}

// MARK: - Rows

/// Shared background for sidebar rows: the design's pill (8pt radius, 8pt
/// inner padding) inset `Theme.rowInset` from the sidebar edges.
///
/// Selection *and* hover are drawn here rather than by the table. Source-list
/// selection styling would only cover half of it — `NSTableView` has no hover
/// concept at all — and drawing the two in different layers is exactly what
/// produced mismatched, doubled highlights before. One place, one geometry.
struct RowChrome: ViewModifier {
    let hovered: Bool
    let selected: Bool
    var cornerRadius: CGFloat = Theme.radiusSurface

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(fill)
            )
            .padding(.horizontal, Theme.rowInset)
            .contentShape(Rectangle())
    }

    private var fill: Color {
        if selected { return Theme.rowSelected }
        if hovered { return Theme.rowHovered }
        return .clear
    }
}

struct SidebarRow: View {
    let name: String
    /// Uncommitted line counts under the name (library rows): +added −removed.
    var diff: (added: Int, removed: Int)? = nil
    var hasTerminal: Bool = false
    /// An extra terminal tab nested under its project's row: indented, no
    /// git dot (same repo as the parent), plain terminal glyph.
    var nested: Bool = false
    /// The pane's agent has a turn in flight — the dot pulses amber.
    var working: Bool = false
    /// The session is waiting on the user (permission prompt, idle, or a
    /// finished turn) — a pulsing ring around the status dot until viewed.
    /// (It was a wash over the whole row; the row itself stays calm now.)
    var needsAttention: Bool = false
    var hovered: Bool = false
    var selected: Bool = false
    /// Close action for a live terminal row — while hovered, an ✕ takes the
    /// terminal icon's place.
    var onClose: (() -> Void)? = nil
    /// Inline rename: the name becomes an editable field prefilled with the
    /// current name. Return/blur commits, Esc cancels; committing an empty
    /// string restores the default name.
    var renaming: Bool = false
    /// Called once when editing ends — the new name, or nil for cancel.
    var onRename: ((String?) -> Void)? = nil

    @State private var renameDraft = ""
    /// Guards the blur-commit: once Return or Esc has answered, the focus
    /// change they cause must not answer again. Starts `true` — only
    /// `onAppear`'s seeding arms the field — because committing a rename
    /// changes the row's title, which rebuilds the row mid-commit, and the
    /// rebuilt copy's field can fire a blur before it is ever seeded. That
    /// phantom blur used to commit this fresh copy's empty draft ("restore
    /// default name"), silently undoing the rename Return had just saved.
    @State private var renameDone = true

    var body: some View {
        HStack(spacing: 8) {
            // Every row leads with a status dot (2026-09-09, replaces the
            // terminal avatar + project glyph): gray = idle, green = shell
            // open and ready, amber pulse = a turn in flight. Needs-you is
            // a concentric ring pulsing around the dot.
            StatusDot(
                state: hasTerminal ? (working ? .working : .ready) : .idle,
                attention: needsAttention
            )
            if renaming {
                InlineRenameField(
                    text: $renameDraft,
                    fontSize: nested ? 12 : 13,
                    onSubmit: { finishRename(renameDraft) },
                    onCancel: { finishRename(nil) },
                    onBlur: { finishRename(renameDraft) }
                )
                .frame(height: 18)
                .onAppear {
                    renameDraft = name
                    renameDone = false
                }
            } else {
                Text(name)
                    .font(.system(size: nested ? 12 : 14))
                    .foregroundStyle(nested ? Theme.textSecondary : Theme.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let diff {
                HStack(spacing: 3) {
                    Text("+\(diff.added)")
                        .foregroundStyle(Theme.textPositive)
                    Text("−\(diff.removed)")
                        .foregroundStyle(Theme.textDanger)
                }
                .font(.system(size: 9, weight: .medium))
                .help("Uncommitted line changes")
            }
        }
        .padding(.leading, nested ? 17 : 0)
        .modifier(RowChrome(hovered: hovered, selected: selected))
    }

    private func finishRename(_ result: String?) {
        guard !renameDone else { return }
        renameDone = true
        onRename?(result)
    }
}

/// The sidebar's inline rename editor. AppKit-backed because SwiftUI's
/// `.plain` text field still lets the field editor draw its focus ring and
/// background box — this one is truly bare: no border, no background, no
/// focus ring, just the row's text selected with a blinking caret.
private struct InlineRenameField: NSViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    var onSubmit: () -> Void
    var onCancel: () -> Void
    var onBlur: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.textColor = NSColor(Theme.text)
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        // Claim focus once mounted; the row was just re-hosted so the
        // window may not exist yet on the first pass. selectAll leaves the
        // whole name highlighted with the live caret, Finder-style.
        func grabFocus(attempts: Int) {
            if let window = field.window, window.makeFirstResponder(field) {
                field.currentEditor()?.selectAll(nil)
                return
            }
            guard attempts > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                grabFocus(attempts: attempts - 1)
            }
        }
        DispatchQueue.main.async { grabFocus(attempts: 10) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        // Don't fight the user's typing — only push the binding's value
        // while the field isn't being edited.
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineRenameField

        init(_ parent: InlineRenameField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy selector: Selector
        ) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onBlur()
        }
    }
}

extension SidebarRow {
    fileprivate func rowIconButton(
        _ symbol: String, help: String, action: @escaping () -> Void
    ) -> some View {
        HoverBrightIcon(symbol: symbol, help: help, nested: nested, action: action)
    }
}

/// A `SidebarRow` trailing icon (the terminal ✕): no chrome, hover steps
/// the glyph up to full text color. A struct (not a helper func) because
/// the hover flag needs @State.
private struct HoverBrightIcon: View {
    let symbol: String
    let help: String
    let nested: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(symbol, size: 11)
                .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
                // Width 18 puts the glyph on the sidebar's shared 20pt
                // right-align line (see the header's trailing padding).
                .frame(width: 18, height: nested ? 13 : 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// The sidebar row's leading status dot. Gray = no shell, green = shell
/// open and ready, amber pulse = the agent is working a turn.
struct StatusDot: View {
    // Not named `State` — that shadows SwiftUI's @State attribute.
    enum Kind { case idle, ready, working }
    let state: Kind
    /// Waiting on the user: a ring pulses around the dot.
    var attention = false

    @SwiftUI.State private var dimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .frame(width: 16, height: 16)
            .opacity(state == .working && dimmed ? 0.3 : 1)
            .animation(
                state == .working
                    ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
                    : .easeOut(duration: 0.15),
                value: dimmed
            )
            .onAppear { dimmed = state == .working }
            .onChange(of: state) { _, now in dimmed = now == .working }
            // After the opacity/animation above, so the ring never dims
            // with a working dot's own pulse.
            .overlay {
                if attention { AttentionRing() }
            }
            .help(attention ? "Needs you" : help)
    }

    private var color: Color {
        switch state {
        case .idle: Theme.dotIdle
        case .ready: Theme.dotActive
        case .working: Theme.dotDegraded
        }
    }

    private var help: String {
        switch state {
        case .idle: ""
        case .ready: "Terminal open"
        case .working: "Working…"
        }
    }
}

/// The "needs you" cue: a ring concentric with the status dot that
/// breathes outward and fades, on a loop, in the brand accent. Its own
/// view so the loop starts when the ring appears and stops when it goes.
/// Reduce Motion gets a still ring.
private struct AttentionRing: View {
    @SwiftUI.State private var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .strokeBorder(Theme.buttonActiveStroke, lineWidth: 1.5)
            .frame(width: 14, height: 14)
            .scaleEffect(pulsing ? 1 : 0.62)
            .opacity(pulsing ? 0.1 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) {
                    pulsing = true
                }
            }
            .allowsHitTesting(false)
    }
}

/// A workspace sub-sidebar section header: caps label with a "+" that
/// fades in on hover — the section's add affordance.
/// A workspace item lives in exactly ONE of two homes: the chat top bar
/// (as a labeled chip) or the side panel (as a section). Order here is
/// the display order in both.
enum WorkspaceItem: String, CaseIterable {
    case branches, servers, terminals, chats, inbox, docs, mcps
}

/// A module card's header (2026-09-23 mock): caps title on the left,
/// the square controls in the top-right corner — always visible, not a
/// hover reveal.
private struct SubSectionHeader: View {
    let title: String
    let addHelp: String
    /// nil: the section has no "+".
    var onAdd: (() -> Void)? = nil
    /// Sends this section back to the top bar.
    var onMoveToBar: (() -> Void)? = nil
    /// The module's options menu (Branches: the git menu).
    var onOptions: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            // The module's name leads its rows: full ink and a step
            // heavier than them, where the 10pt caps labels are the
            // sub-groups INSIDE a module.
            Text(title == "MCPS" ? "MCPs" : title.capitalized)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            if let onAdd {
                PanelControlButton(icon: "plus", help: addHelp, action: onAdd)
            }
            if let onOptions {
                PanelControlButton(icon: "ellipsis", help: "Options", action: onOptions)
            }
            if let onMoveToBar {
                PanelControlButton(
                    icon: "pin-off", help: "Unpin to the top bar",
                    action: onMoveToBar
                )
            }
        }
        .padding(.leading, 8)
        .frame(height: 28)
        .padding(.bottom, 4)
        // Its controls' tips hang below, over the rows.
        .zIndex(1)
    }
}

/// A sub-group label inside a module's rows (the Docs card's GLOBAL
/// group): small caps title with its own "+".
private struct DocGroupLabel: View {
    let title: String
    let addHelp: String
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(Theme.heading)
            Spacer(minLength: 8)
            PanelControlButton(icon: "plus", help: addHelp, action: onAdd)
        }
        .padding(.leading, 8)
        .padding(.top, 6)
        .frame(height: 30)
    }
}

/// The module cards' corner control (and the top bar dropdowns' — same
/// size everywhere): a 24pt rounded square on the control-chip fill,
/// hover stepping the wash and the glyph up.
struct PanelControlButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                // Bare glyph at rest; the wash only on hover.
                if hovered {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.rowHovered)
                }
                LucideIcon(icon, size: 15)
                    .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
            }
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        // The tip shows the instant the pointer lands — the system
        // `.help` tooltip waits ~a second, which on a 24pt glyph-only
        // control reads as "no label". It sits ABOVE the button, clear
        // of it and of the pointer (an arrow cursor only ever extends
        // down-right from its hotspot, so nothing above the button can
        // end up under it), trailing-aligned and growing leftward since
        // these controls sit at the right edge of their header. The
        // spacer is the button's height plus the gap — fixed frames, so
        // the placement can't drift with the card's text height.
        // Below the button, not above: the controls sit at the top of a
        // card or dropdown, whose clip cut a tip above them off. Shifted
        // left of the button, clear of the pointer's arrow (which only
        // extends down-right from its hotspot).
        .overlay(alignment: .topTrailing) {
            if hovered {
                VStack(alignment: .trailing, spacing: 0) {
                    Color.clear.frame(width: 1, height: 24 + 6)
                    TipCard(text: help)
                }
                .fixedSize()
                .offset(x: -24)
                .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(help)
    }
}

/// The floating label the rail and the panel controls share: 11pt medium
/// on the menu fill with a hairline and a soft shadow.
struct TipCard: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.text)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .fill(Theme.menuFill)
                    .shadow(
                        color: Theme.floatShadowColor,
                        radius: 4, x: 0, y: 1
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .strokeBorder(Theme.borderSidebar, lineWidth: 1)
            )
    }
}

/// A workspace sub-sidebar row: optional status dot, 13pt title, hover
/// wash, selected pill, on a 30pt pitch.
private struct SubSidebarRow: View {
    let title: String
    var dot: Color? = nil
    var muted: Bool = false
    var busy: Bool = false
    var selected: Bool
    /// Hover ✕ at the row's end (terminal rows) — same affordance as the
    /// main sidebar's terminal rows.
    var onClose: (() -> Void)? = nil
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 7) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            }
            if busy {
                Circle().fill(Theme.dotActive).frame(width: 6, height: 6)
            }
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(muted ? Theme.textSecondary : Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(selected
                    ? Theme.rowSelected
                    : hovered ? Theme.rowHovered : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
    }
}

/// The CHATS section's quiet pager: a text-only row in the secondary
/// ink, brightening on hover — deliberately not a pill, so it reads as a
/// footnote under the list rather than another chat.
private struct ShowMoreRow: View {
    let remaining: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("Show more")
                .font(.system(size: 12))
                .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Show the next \(min(remaining, 10)) chats")
    }
}

/// The root's image/file drop, window-wide. `validateDrop` gates on the
/// drag's flavor AND on a chat surface being visible, so nothing lights
/// up (and nothing is swallowed) while a terminal or the empty state
/// shows; the loader is the composer's own, so a drop here stages
/// exactly like a drop on the composer would.
private struct WindowImageDropDelegate: DropDelegate {
    @Binding var targeted: Bool
    let accepts: () -> Bool
    /// Show the chat whose composer will take the drop.
    let reveal: () -> Void

    func validateDrop(info: DropInfo) -> Bool {
        accepts() && info.hasItemsConforming(to: [.image, .fileURL])
    }

    func dropEntered(info: DropInfo) {
        ImageDragHold.shared.cancel()
        targeted = true
    }

    /// "Exited" also fires when a NESTED drop target under the cursor
    /// (the composer's text — an image drag from a browser carries its
    /// URL as text too — or a selectable reply's AppKit text layer) takes
    /// the session while the drag is still inside the window. The cue
    /// used to vanish over text (2026-09-27). Hold it up until the drag
    /// truly leaves the window or the button releases.
    func dropExited(info: DropInfo) {
        let binding = $targeted
        ImageDragHold.shared.begin { binding.wrappedValue = false }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        ImageDragHold.shared.cancel()
        targeted = false
        reveal()
        return ComposerDropLoader.load(info.itemProviders(for: [.image, .fileURL]))
    }
}

/// Keeps the window-wide drop cue alive across a nested target's capture
/// of the drag: polls the global mouse state (the only signal an app gets
/// while another app's drag is over a subview it doesn't own) and clears
/// the cue once the button lifts or the pointer leaves our windows.
@MainActor
private final class ImageDragHold {
    static let shared = ImageDragHold()
    private var timer: Timer?
    private var clear: (() -> Void)?

    func begin(clear: @escaping () -> Void) {
        self.clear = clear
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        clear = nil
    }

    private func tick() {
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        let inside = NSApp.windows.contains {
            $0.isVisible && $0.frame.contains(NSEvent.mouseLocation)
        }
        guard !pressed || !inside else { return }
        let clear = self.clear
        cancel()
        // A drop that a nested target performed lands on the next
        // runloop turn; clearing after it keeps the fade in order.
        DispatchQueue.main.async { clear?() }
    }
}

/// The chat area's drop hint while an image drag is over the window: a
/// dashed accent frame inset from the edges, icon + line centered.
/// Hit-testing is off so it never becomes a drop target of its own.
private struct ImageDropField: View {
    var body: some View {
        ZStack {
            Theme.emptyStateBackground.opacity(0.72)
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    Theme.link,
                    style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])
                )
                .padding(18)
            VStack(spacing: 10) {
                LucideIcon("image-plus", size: 30)
                    .foregroundStyle(Theme.link)
                Text("Drop image anywhere")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("It attaches to your message")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Current branch by reading `.git/HEAD` directly — a tiny file, cached
/// briefly, so the sub-sidebar's render loop never shells out.
@MainActor
enum BranchPeek {
    private static var cache: [String: (name: String, at: Date)] = [:]

    static func branch(_ path: String) -> String? {
        if let hit = cache[path], Date().timeIntervalSince(hit.at) < 5 {
            return hit.name.isEmpty ? nil : hit.name
        }
        // Through the gitdir pointer: a linked worktree's `.git` is a
        // file naming its HEAD's real home.
        let dir = GitWorktrees.gitDir(of: path) ?? path + "/.git"
        let head = (try? String(
            contentsOfFile: dir + "/HEAD", encoding: .utf8
        )) ?? ""
        let name: String
        if head.hasPrefix("ref: refs/heads/") {
            name = head.dropFirst("ref: refs/heads/".count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if head.isEmpty {
            name = ""
        } else {
            name = "detached"
        }
        cache[path] = (name, Date())
        return name.isEmpty ? nil : name
    }
}

/// The workspace card's measured content height — it hugs content,
/// capped at the window.
struct WorkspacePanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The sidebar flyouts' anchors — Servers and Tasks rows publish their
/// bounds (keyed by name) so the custom cards can resolve them in the
/// root's coordinate space.
struct SidebarFlyoutAnchorKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(
        value: inout [String: Anchor<CGRect>],
        nextValue: () -> [String: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A server in the flyout's list page: name over its green localhost
/// address, chevron trailing, hover chrome.
private struct ServerFlyoutListRow: View {
    let server: DevServer
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(server.project ?? server.command)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text("Localhost:" + String(server.port))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPositive)
            }
            Spacer(minLength: 8)
            LucideIcon("chevron-right", size: 12)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(hovered ? Theme.buttonFill : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
    }
}

/// A running server as the servers flyout's card (2026-09-22 mock):
/// back circle + prettified name header, Browser/Inspector launch rows
/// with redirect glyphs, hairline-separated Wi-Fi + Live URL toggles,
/// and Stop. No pin, no sheet chrome — the flyout is its own surface.
struct ServerFlyoutCard: View {
    let server: DevServer
    @ObservedObject var share: ShareProxyStore
    @ObservedObject var relay: RelayTunnelStore
    var onBack: (() -> Void)? = nil
    /// Set when the card opened from the top bar's Servers chip: the same
    /// "move into the side panel" control the bar dropdowns carry.
    var onMoveToPanel: (() -> Void)? = nil

    @State private var stopHovered = false
    /// The Wi-Fi link's QR popover.
    @State private var showQR = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let onBack {
                    ControlIconButton(
                        icon: "arrow-left",
                        help: "Back to servers",
                        circleSize: 28,
                        action: onBack
                    )
                }
                Text(displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let onMoveToPanel {
                    PanelControlButton(
                        icon: "pin", help: "Pin to the side panel",
                        action: onMoveToPanel
                    )
                }
            }
            .padding(.bottom, 14)
            launchRow(
                "Browser", subtitle: localhost,
                help: "Open in your browser"
            ) { Actions.openExternal(server.url) }
                .padding(.bottom, 12)
            launchRow(
                "Inspector", subtitle: localhost,
                help: "Inspect elements and edit with Claude"
            ) { PreviewWindowController.present(server: server) }
                .padding(.bottom, 14)
            hairline
            // The QR + copy controls the right-sheet page carries came
            // off this card in the 2026-09-22 rebuild — restored
            // (2026-09-25): once the proxy answers, the Wi-Fi row gets
            // the phone-scannable QR and a copy; a live link gets copy.
            toggleRow(
                "Local WiFi sharing", subtitle: wifiSubtitle,
                isOn: Binding(
                    get: { share.enabled },
                    set: { share.setEnabled($0) }
                )
            ) {
                if let lanURL {
                    Button(action: { showQR = true }) {
                        LucideIcon("qr-code", size: 15)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show a QR code phones can scan")
                    .popover(isPresented: $showQR, arrowEdge: .bottom) {
                        QRCodePopover(url: lanURL)
                    }
                    CopyIconButton(text: lanURL, help: "Copy link")
                }
            }
            .padding(.vertical, 14)
            hairline
            toggleRow(
                "Live URL", subtitle: liveSubtitle,
                isOn: Binding(
                    get: { relay.isEnabled(projectLabel) },
                    set: { relay.setEnabled(projectLabel, $0) }
                ),
                disabled: relay.token.isEmpty
            ) {
                if let liveURL {
                    CopyIconButton(text: liveURL, help: "Copy link")
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 18)
            Button(action: { Actions.killPid(server.pid) }) {
                HStack(spacing: 7) {
                    LucideIcon("circle-stop", size: 15)
                    Text("Stop Server")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Theme.textDanger)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .fill(Theme.closeRed.opacity(stopHovered ? 0.15 : 0.08))
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.radiusFloat))
            }
            .buttonStyle(.plain)
            .onHover { stopHovered = $0 }
            .help("Stops the dev server (pid \(String(server.pid)))")
        }
    }

    /// "farm-chic" the folder reads as "Farm Chic" the app.
    private var displayName: String {
        (server.project ?? server.command)
            .split(whereSeparator: { "-_ ".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    private var localhost: String { "Localhost:" + String(server.port) }

    private var projectLabel: String {
        ShareProxyStore.label(for: server.project ?? server.command)
    }

    /// The full `.local` share link, once the proxy is actually answering.
    private var lanURL: String? {
        guard share.enabled, share.running else { return nil }
        return share.lanURL(forProjectNamed: server.project ?? server.command)
    }

    /// The public relay link, once the tunnel reports it online.
    private var liveURL: String? {
        guard !relay.token.isEmpty, relay.isEnabled(projectLabel),
              case let .online(url)? = relay.states[projectLabel]
        else { return nil }
        return url
    }

    private var wifiSubtitle: String {
        if let lanURL { return Self.bare(lanURL) }
        return projectLabel + ".local"
    }

    private var liveSubtitle: String {
        if relay.token.isEmpty { return "Needs a Houston Pro token" }
        if relay.isEnabled(projectLabel) {
            switch relay.states[projectLabel] {
            case let .online(url): return Self.bare(url)
            case .offline: return "Waiting for the dev server…"
            case .connecting, nil: return "Connecting…"
            }
        }
        return projectLabel + "." + RelayTunnelStore.relayHost
    }

    /// A URL without its scheme, for display.
    private static func bare(_ url: String) -> String {
        url.replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    private var hairline: some View {
        Rectangle()
            .fill(Theme.borderSidebar)
            .frame(height: 1)
    }

    private func launchRow(
        _ title: String, subtitle: String, help: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            Button(action: action) {
                SVGIcon(name: "redirect", size: 16)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
        }
        // The whole row launches, not just the glyph.
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    /// A labeled switch row; `accessory` sits between the text and the
    /// switch (QR / copy controls, shown only once there's a link).
    private func toggleRow<Accessory: View>(
        _ title: String, subtitle: String,
        isOn: Binding<Bool>, disabled: Bool = false,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) { accessory() }
            Toggle("", isOn: isOn)
                .toggleStyle(PanelSwitchStyle())
                .disabled(disabled)
                .opacity(disabled ? 0.45 : 1)
        }
    }
}

/// The server page, rendered in the right sheet like Git/Skills/Tracked —
/// flat on the sheet's background, filling its width.
struct ServerPanel: View {
    let server: DevServer
    @ObservedObject var share: ShareProxyStore
    @ObservedObject var relay: RelayTunnelStore
    var health: ServerHealth? = nil
    var onOpenTerminal: () -> Void = {}
    /// Sheet chrome, embedded in the panel's own header per the design —
    /// the server sheet hides the shared controls bar.
    var docked: Bool = false
    var onTogglePin: () -> Void = {}
    var onClose: () -> Void = {}
    /// Set when the panel is a pushed page (the menubar popover) instead of
    /// the right sheet: a back chevron leads the title and the sheet's
    /// pin/close controls come off.
    var onBack: (() -> Void)? = nil

    /// In-sheet drill-down: the project's change list replaces the server
    /// page until its back button pops it.
    @State private var showingChangeList = false
    /// Drafts for the web-share section: the Pro token paste field and the
    /// 4-digit viewer code, committed on submit.
    @State private var tokenDraft = ""
    @State private var pinDraft = ""
    /// The viewer-code field is revealed ("+" pressed) but not yet saved.
    @State private var pinEditing = false
    @FocusState private var pinFocused: Bool
    /// The Wi-Fi link's QR popover.
    @State private var showQR = false
    @State private var stopHovered = false

    var body: some View {
        // Same push grammar as the sheet's page swaps: the child change
        // list rides the trailing edge, the parent page the leading. The
        // ZStack keeps the two overlapping while the push runs.
        ZStack(alignment: .top) {
            if showingChangeList, let cwd = server.cwd {
                changeList(cwd: cwd)
                    .transition(MainWindowView.pageChild)
            } else {
                serverContent
                    .transition(MainWindowView.pageParent)
            }
        }
    }

    private func changeList(cwd: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ControlIconButton(
                    icon: "chevron-left",
                    help: "Back to server",
                    bare: true,
                    circleSize: 32,
                    action: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            showingChangeList = false
                        }
                    }
                )
                Text("Saved changes")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                pinCloseControls
            }
            AnnotationsSheetPanel(
                store: AnnotationStores.store(for: cwd),
                projectPath: cwd
            )
            .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var serverContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Health dot + name left, sheet controls right — one line.
            // Everything an operator might dig for (command, pid, port,
            // path) lives in the tooltip: this page's job is open / edit /
            // share / stop, not ops trivia.
            // Title lockup: health dot + name. The URL moved into the
            // "On this Mac" access row — one home per link.
            HStack(spacing: 8) {
                if let onBack {
                    ControlIconButton(
                        icon: "chevron-left",
                        help: "Back to servers",
                        bare: true,
                        circleSize: 32,
                        action: onBack
                    )
                }
                HStack(spacing: 8) {
                    // The list's glyph, health-tinted — the page header
                    // reads as the row it was pushed from.
                    ServerGlyph(color: healthColor, size: 15)
                    Text(displayName)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }
                .help(details)
                Spacer(minLength: 8)
                moreMenu
                pinCloseControls
            }

            // Sections separate by air alone.
            editAndTrack
                .padding(.top, 16)
            access
                .padding(.top, 26)

            Spacer(minLength: 24)

            // Stop lives alone at the drawer's foot — full width, tinted
            // red, away from everything a stray click could hit.
            Button(action: { Actions.killPid(server.pid) }) {
                HStack(spacing: 7) {
                    LucideIcon("circle-stop", size: 16)
                    Text("Stop Server")
                        .font(Theme.Fonts.title)
                }
                .foregroundStyle(Theme.textDanger)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusFloat)
                        .fill(Theme.closeRed.opacity(stopHovered ? 0.15 : 0.08))
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.radiusFloat))
            }
            .buttonStyle(.plain)
            .onHover { stopHovered = $0 }
            .help("Stops the dev server (pid \(String(server.pid)))")
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Secondary actions tucked behind an ellipsis beside the pin.
    private var moreMenu: some View {
        Menu {
            Button("Open in Browser") { Actions.openExternal(server.url) }
            if server.cwd != nil {
                Button("Open Terminal", action: onOpenTerminal)
            }
        } label: {
            LucideIcon("ellipsis", size: 15)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
    }

    /// "hierarch" the folder reads as "Hierarch" the app — title case for
    /// the page header only; links and rows keep the literal name.
    private var displayName: String {
        let name = server.project ?? server.command
        guard let first = name.first else { return name }
        return first.uppercased() + name.dropFirst()
    }

    /// The tooltip behind the health pill: the full verdict plus the facts
    /// the page no longer prints.
    private var details: String {
        var lines = [healthLabel, "\(server.command) · pid \(server.pid) · port \(String(server.port))"]
        if let cwd = server.cwd { lines.append(cwd) }
        return lines.joined(separator: "\n")
    }

    /// True once the proxy is actually answering — what lights up the
    /// pretty `.local` URL in the Wi-Fi row. The "On this Mac" row shows
    /// the raw `localhost:<port>` on purpose: no masked name unless a
    /// deliberate action turns one on.
    private var shareReady: Bool { share.enabled && share.running }

    /// Pin + close, shared by the server header and the change-list header.
    private var pinCloseControls: some View {
        HStack(spacing: 4) {
            ControlIconButton(
                icon: docked ? "pin-off" : "pin",
                help: docked ? "Float over the content" : "Dock beside the content",
                bare: true,
                circleSize: 32,
                action: onTogglePin
            )
            ControlIconButton(
                icon: "x",
                help: "Close",
                circleSize: 32,
                action: onClose
            )
        }
    }

    /// The Preview & Edit tier: the web editor window, and the project's
    /// change list (drills down in place).
    /// The project's change list. The web editor itself moved up into the
    /// "Open in Inspector" access row.
    @ViewBuilder
    private var previewEdit: some View {
        if let cwd = server.cwd {
            ChangeListCard(store: AnnotationStores.store(for: cwd)) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    showingChangeList = true
                }
            }
        }
    }

    /// The two tiers that put the app on OTHER screens, each its own
    /// labeled toggle row: Wi-Fi sharing (live — the URL field discloses
    /// under it) and the public link (relay-backed, coming soon, disabled).
    /// The three ways to view this server, one line item each: on this
    /// Mac (localhost), on the Wi-Fi (`.local` via the share proxy), and
    /// on the web (the relay live link). Same row anatomy throughout:
    /// icon + title + trailing control, detail indented underneath.
    /// "Edit and track": the web editor and the project's change list,
    /// as matching cards.
    private var editAndTrack: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Edit and track")
            // Rows stack flush so the hairlines read as one linear list,
            // matching the SERVERS page.
            VStack(spacing: 0) {
                ActionCard(
                    icon: "mouse-pointer-click",
                    title: "Open in Inspector",
                    subtitle: "Inspect elements and edit with Claude.",
                    trailing: .redirect,
                    action: { PreviewWindowController.present(server: server) }
                )
                previewEdit
            }
        }
    }

    /// "View & Share": the three ways to reach the server, each a plain
    /// label (with its toggle where sharing is optional) over a
    /// code-styled URL field whose action button lives inside the field.
    private var access: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionTitle("View & Share")
                .padding(.bottom, -4)

            VStack(alignment: .leading, spacing: 8) {
                rowLabel("Open in the browser")
                urlField(server.url) {
                    Button(action: { Actions.openExternal(server.url) }) {
                        SVGIcon(name: "redirect", size: 18)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open in your browser")
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    rowLabel("Any device on your Wi-Fi")
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { share.enabled },
                        set: { share.setEnabled($0) }
                    ))
                    .toggleStyle(PanelSwitchStyle())
                }
                if shareReady {
                    let lanURL = share.lanURL(forProjectNamed: server.project ?? server.command)
                    urlField(lanURL) {
                        Button(action: { showQR = true }) {
                            HStack(spacing: 5) {
                                LucideIcon("qr-code", size: 15)
                                Text("View QR")
                                    .font(Theme.Fonts.bodyMedium)
                            }
                            .foregroundStyle(Theme.textSecondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show a QR code phones can scan")
                        .popover(isPresented: $showQR, arrowEdge: .bottom) {
                            QRCodePopover(url: lanURL)
                        }
                    }
                    if share.port != ShareProxyStore.defaultPort {
                        caption("Port 80 was busy — links carry :\(String(share.port ?? 0)).")
                    }
                } else if share.enabled {
                    caption("Starting the share proxy…")
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    rowLabel("Live link on the web")
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { relay.isEnabled(projectLabel) },
                        set: { relay.setEnabled(projectLabel, $0) }
                    ))
                    .toggleStyle(PanelSwitchStyle())
                    .disabled(relay.token.isEmpty)
                    .opacity(relay.token.isEmpty ? 0.45 : 1)
                }
                webDetail
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .kerning(1.1)
            .foregroundStyle(Theme.textSecondary)
    }

    private func rowLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.text)
    }

    /// A share URL in code dress: monospaced in a borderless filled field
    /// with its action controls living inside. The address itself opens
    /// the link.
    private func urlField<Trailing: View>(
        _ url: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Text(
                url
                    .replacingOccurrences(of: "https://", with: "")
                    .replacingOccurrences(of: "http://", with: "")
            )
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .truncationMode(.middle)
            .onTapGesture { Actions.openExternal(url) }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: Theme.radiusFloat).fill(Theme.gitPanelFill))
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.secondary)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// This project's label in relay/proxy routing terms.
    private var projectLabel: String {
        ShareProxyStore.label(for: server.project ?? server.command)
    }

    /// Tier 3 detail: the public `https://<name>.gohouston.live` link.
    /// Locked behind the Pro token; the relay enforces everything
    /// server-side.
    @ViewBuilder
    private var webDetail: some View {
        if relay.token.isEmpty {
            caption("Needs a Houston Pro token.")
            HStack(spacing: 8) {
                TextField("Paste token (hstn_…)", text: $tokenDraft)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.mono)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(Theme.gitPanelFill))
                    .onSubmit(saveToken)
                PanelChromeButton(action: saveToken) { Text("Save") }
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } else if relay.tokenRejected {
            Text("The relay rejected this token — it may have been revoked.")
                .font(Theme.Fonts.secondary)
                .foregroundStyle(Theme.textDanger)
        } else if let other = relay.portConflicts[projectLabel] {
            InlineNotice(
                kind: .error,
                title: "Two servers on one port",
                message: "This server and \(other) share port \(String(server.port)). Move one to its own port to share it live."
            )
        } else if relay.isEnabled(projectLabel) {
            switch relay.states[projectLabel] {
            case .online(let url):
                urlField(url) {
                    HStack(spacing: 4) {
                        CopyIconButton(text: url, help: "Copy link")
                        if let shareURL = URL(string: url) {
                            ShareLink(item: shareURL) {
                                LucideIcon("share", size: 15)
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Share the link")
                        }
                    }
                }
                viewerCodeRow
            case .offline:
                caption("Waiting for the dev server…")
            case .connecting, nil:
                caption("Connecting to the relay…")
            }
        } else {
            caption("A public link you can send to anyone.")
        }
    }

    /// The optional 4-digit gate, right-aligned under the live link:
    /// "+ Add access code" reveals the code field; typing the fourth
    /// digit saves on the spot; the floating × clears it.
    private var viewerCodeRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if pinEditing || !relay.pin(for: projectLabel).isEmpty {
                Text("Access code")
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.textSecondary)
                    .help("Visitors type this on the splash page before the app loads.")
                TextField("----", text: $pinDraft)
                    .textFieldStyle(.plain)
                    .focused($pinFocused)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .kerning(3)
                    .multilineTextAlignment(.center)
                    .frame(width: 72, height: 30)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(Theme.gitPanelFill))
                    .onChange(of: pinDraft) { _, new in
                        let clean = String(new.filter(\.isNumber).prefix(4))
                        if clean != new { pinDraft = clean }
                        if clean.count == 4, clean != relay.pin(for: projectLabel) {
                            relay.setPin(projectLabel, clean)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        Button {
                            pinDraft = ""
                            pinEditing = false
                            relay.setPin(projectLabel, "")
                        } label: {
                            LucideIcon("circle-x", size: 15)
                                .foregroundStyle(Theme.textSecondary)
                                .background(Circle().fill(Theme.background))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 7, y: -7)
                        .help("Remove the code")
                    }
            } else {
                Button {
                    pinEditing = true
                    pinFocused = true
                } label: {
                    HStack(spacing: 6) {
                        LucideIcon("plus", size: 14)
                        Text("Add access code")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Require a 4-digit code from visitors")
            }
        }
        .padding(.top, 4)
        .onAppear { pinDraft = relay.pin(for: projectLabel) }
    }

    private func saveToken() {
        let tok = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty else { return }
        relay.setToken(tok)
        tokenDraft = ""
    }

    private var healthColor: Color {
        switch health {
        case .healthy: Theme.dotActive
        case .degraded: Theme.dotDegraded
        case .down: Theme.closeRed
        case nil: Theme.textSecondary
        }
    }

    private var healthLabel: String {
        switch health {
        case .healthy: "Responding"
        case .degraded: "Slow or responding with server errors"
        case .down: "Not responding"
        case nil: "Checking…"
        }
    }
}

/// The server page for a stopped server: gray dot, the project's declared
/// default command (package.json's dev-ish script), an optional port
/// override, and Start — which types the command into the project's
/// terminal. Once the scan sees the new socket, the sheet morphs into the
/// live server page in place.
struct OffServerPanel: View {
    let recent: RecentServer
    /// Ports live dev servers already hold, port → project name. The
    /// guardrail: Start is blocked while the chosen port collides.
    var busyPorts: [Int: String] = [:]
    var docked: Bool = false
    var onTogglePin: () -> Void = {}
    var onClose: () -> Void = {}
    /// Pushed-page mode (the menubar popover): back chevron in, sheet
    /// pin/close controls out. Mirrors `ServerPanel.onBack`.
    var onBack: (() -> Void)? = nil
    /// Runs the finished command line in the project's terminal.
    var onStart: (String) -> Void = { _ in }

    @State private var commandDraft = ""
    @State private var portDraft = ""
    @State private var detected: DevCommandDetect.DefaultCommand?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let onBack {
                        ControlIconButton(
                            icon: "chevron-left",
                            help: "Back to servers",
                            bare: true,
                            circleSize: 32,
                            action: onBack
                        )
                    }
                    HStack(spacing: 8) {
                        ServerGlyph(color: Theme.textSecondary, size: 15)
                        Text(displayName)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    .help("Not running\n\(recent.projectPath)")
                    Spacer(minLength: 8)
                    HStack(spacing: 4) {
                        ControlIconButton(
                            icon: docked ? "pin-off" : "pin",
                            help: docked ? "Float over the content" : "Dock beside the content",
                            bare: true,
                            circleSize: 32,
                            action: onTogglePin
                        )
                        ControlIconButton(
                            icon: "x",
                            help: "Close",
                            circleSize: 32,
                            action: onClose
                        )
                    }
                }
                Text("Not running · was localhost:" + String(recent.port))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Start server")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.text)
                if let detected {
                    // What the project itself declares — the command runs
                    // this script.
                    Text("Default for this project: \(detected.script)")
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                TextField(
                    detected == nil ? "npm run dev" : "",
                    text: $commandDraft
                )
                .textFieldStyle(.plain)
                .font(Theme.Fonts.mono)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(Theme.gitPanelFill))
                .onSubmit(startNow)
                HStack(spacing: 8) {
                    TextField(String(recent.port), text: $portDraft)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.mono)
                        .padding(.horizontal, 10)
                        .frame(width: 76, height: 32)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSurface).fill(Theme.gitPanelFill))
                        .onSubmit(startNow)
                        .help("Port to run on — leave empty to use the project's own")
                    Text("port")
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                    PanelChromeButton(action: startNow) {
                        HStack(spacing: 5) {
                            LucideIcon("play", size: 11)
                                .foregroundStyle(Theme.dotActive)
                            Text("Start")
                        }
                    }
                    .disabled(startBlocked)
                    .opacity(startBlocked ? 0.5 : 1)
                    .help(
                        conflictProject != nil
                            ? "That port is already serving — pick another"
                            : "Runs the command in this project's terminal"
                    )
                }
                if let conflictProject {
                    // The guardrail: same-port launches mostly fail or shadow
                    // each other, so Start stays off until the port is free.
                    HStack(spacing: 6) {
                        Text("Port \(String(effectivePort)) is already in use by \(conflictProject).")
                            .font(Theme.Fonts.secondary)
                            .foregroundStyle(Theme.textDanger)
                        LinkButton(title: "Use \(String(nextFreePort)) instead", size: 11) {
                            portDraft = String(nextFreePort)
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            detected = DevCommandDetect.detect(projectPath: recent.projectPath)
            commandDraft = detected?.command ?? ""
        }
    }

    /// Same title-casing as the live page.
    private var displayName: String {
        guard let first = recent.name.first else { return recent.name }
        return first.uppercased() + recent.name.dropFirst()
    }

    private var finalCommand: String {
        let base = commandDraft.trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty else { return "" }
        let usesVite = detected?.usesVite ?? base.contains("vite")
        return DevCommandDetect.apply(port: portDraft, to: base, usesVite: usesVite)
    }

    /// The port this launch will land on: the field's value, or the
    /// server's last port when the field is empty (the best guess Houston
    /// has for what the project will pick on its own).
    private var effectivePort: Int {
        Int(portDraft.trimmingCharacters(in: .whitespaces)) ?? recent.port
    }

    /// Who holds the effective port right now, if anyone.
    private var conflictProject: String? { busyPorts[effectivePort] }

    private var nextFreePort: Int {
        var port = effectivePort
        repeat { port += 1 } while busyPorts[port] != nil
        return port
    }

    private var startBlocked: Bool {
        finalCommand.isEmpty || conflictProject != nil
    }

    private func startNow() {
        let command = finalCommand
        guard !command.isEmpty, conflictProject == nil else { return }
        onStart(command)
    }
}

/// The server page's switch, drawn to the Figma design (node 511:7): a
/// capsule track with a sliding knob that goes green when on — replaces
/// the system `.switch` style, whose tint/metrics can't match the file.
struct PanelSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.switchTrackOn : Theme.switchTrack)
                    .frame(width: 38, height: 22)
                Circle()
                    .fill(.white)
                    .frame(width: 16, height: 16)
                    .padding(3)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(
            .spring(response: 0.25, dampingFraction: 0.85),
            value: configuration.isOn
        )
    }
}

/// A clickable row on the server page in the SAME anatomy and sizes as
/// `SheetServerRow` — icon centered in the fixed leading slot, title over
/// subtitle, full-width hairline underneath, hover pill. The trailing
/// affordance says what the click does: the redirect glyph for "opens a
/// window", a chevron for "drills into this sheet".
private struct ActionCard: View {
    enum Trailing {
        case redirect, chevron
    }

    let icon: String
    let title: String
    let subtitle: String
    var trailing: Trailing = .redirect
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                LucideIcon(icon, size: 17)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                trailingGlyph
                    .opacity(hovered ? 1 : 0.4)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .fill(hovered ? Theme.rowHovered : .clear)
            )
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.borderSidebar)
                    .frame(height: 1)
                    .opacity(hovered ? 0 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private var trailingGlyph: some View {
        switch trailing {
        case .redirect:
            SVGIcon(name: "redirect", size: 16)
                .foregroundStyle(Theme.heading)
        case .chevron:
            LucideIcon("chevron-right", size: 11)
                .foregroundStyle(Theme.heading)
        }
    }
}

/// The Saved changes card — its own view because the count comes from the
/// project's AnnotationStore, a nested ObservableObject the panel wouldn't
/// otherwise re-render for.
private struct ChangeListCard: View {
    @ObservedObject var store: AnnotationStore
    let action: () -> Void

    var body: some View {
        ActionCard(
            icon: "list-checks",
            title: "Saved changes",
            subtitle: subtitle,
            trailing: .chevron,
            action: action
        )
        .help("Changes saved from the web preview")
    }

    private var subtitle: String {
        switch store.open.count {
        case 0: "Nothing queued yet"
        case 1: "1 change queued for Claude"
        case let n: "\(n) changes queued for Claude"
        }
    }
}

/// A rounded chrome button for the server page — the Figma design's pill
/// buttons (tinted fill, borderless), used both standalone and nested in
/// cards.
struct PanelChromeButton<Label: View>: View {
    var height: CGFloat = 30
    let action: () -> Void
    @ViewBuilder let label: Label

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            label
                .font(Theme.Fonts.bodyMedium)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusSurface)
                .fill(Theme.buttonFill)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusSurface)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
        )
        .onHover { hovered = $0 }
    }
}

struct ServerRow: View {
    let name: String
    let port: Int
    /// Last probe verdict; nil until the first probe lands.
    var health: ServerHealth? = nil
    /// Green glyph while the socket is live, gray for a stopped (recent)
    /// server row.
    var running: Bool = true
    var hovered: Bool = false
    var selected: Bool = false

    init(
        server: DevServer, health: ServerHealth? = nil,
        hovered: Bool = false, selected: Bool = false
    ) {
        name = server.project ?? server.command
        port = server.port
        self.health = health
        running = true
        self.hovered = hovered
        self.selected = selected
    }

    init(recent: RecentServer, hovered: Bool = false) {
        name = recent.name
        port = recent.port
        health = nil
        running = false
        self.hovered = hovered
        selected = false
    }

    var body: some View {
        HStack(alignment: running ? .top : .center, spacing: 8) {
            ServerGlyph(
                color: running ? Theme.dotActive : Theme.textSecondary,
                size: 13
            )
            .help(healthHelp)
            .padding(.top, running ? 1 : 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(running ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
                // A stopped server has no URL to visit — the address line
                // is live rows only. String(...) not "\(port)" —
                // interpolating an Int applies locale digit grouping and
                // renders "localhost:3,000".
                if running {
                    Text("localhost:" + String(port))
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .modifier(RowChrome(hovered: hovered, selected: selected))
    }

    private var healthHelp: String {
        guard running else { return "Not running — click for start options" }
        switch health {
        case .healthy: return "Responding"
        case .degraded: return "Slow or responding with server errors"
        case .down: return "Not responding"
        case nil: return "Checking…"
        }
    }
}

/// Section-header "+": a 16pt glyph in a 20pt hit area, far right of the
/// label.
/// A quiet hover icon on a project header row — no chrome of its own, the
/// row's hover pill is the backdrop.
struct RowActionIcon: View {
    let symbol: String
    let help: String
    /// Glyph point size; the project-header actions run larger (12, the
    /// section-header "+" size) than the tiny ✕ (9).
    var size: CGFloat = 9
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(symbol, size: size + 2)
                // No hover pill anywhere in the sidebar (2026-09-13) —
                // the glyph stepping up to full text color is the state.
                .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// A project row's fold toggle: a rounded square lights behind it on hover.
private struct FoldChevron: View {
    let collapsed: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(collapsed ? "chevron-right" : "chevron-down", size: 12)
                .foregroundStyle(hovered ? Theme.text : Theme.textSecondary)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(hovered ? Theme.text.opacity(0.1) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(collapsed ? "Show branches" : "Hide branches")
    }
}

private struct HeaderPlusButton: View {
    var icon: String = "plus"
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: 14)
                .foregroundStyle(hovered ? Theme.text : Theme.heading)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// The footer gear: quiet glyph that gets the row-hover fill under the
/// pointer.
private struct GearLabel: View {
    var labeled: Bool = false
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            LucideIcon("settings", size: labeled ? 15 : 14)
                .foregroundStyle(labeled
                    ? Theme.text
                    : (hovered ? Theme.text : Theme.heading))
            if labeled {
                // Matches FooterLabeledButton's labeled style — the top
                // cluster reads as one set.
                Text("Settings")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text.opacity(0.85))
            }
        }
        .padding(.horizontal, labeled ? 6 : 0)
        .frame(width: labeled ? nil : 22, height: labeled ? 30 : 22)
        .frame(maxWidth: labeled ? .infinity : nil, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(hovered ? Theme.rowHovered : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

/// `NSMenuItem` that runs a closure, so menus can be built inline.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

/// The terminal-theme picker: `SearchableMenuList` over ghostty's catalog,
/// Houston's design default pinned first, recents from settings. Each row
/// carries a swatch in the theme's own background/foreground so the list
/// can be scanned without applying anything.
private struct TerminalThemePicker: View {
    let current: String
    let recents: [String]
    let select: (String) -> Void

    /// "" is Houston's design default — pinned first, never in Recents.
    private struct Option: Identifiable {
        let name: String
        let title: String
        let background: Color
        let foreground: Color
        var id: String { name }
    }

    private static let houston = Option(
        name: "",
        title: "Houston",
        background: Color(light: 0xE0E0E0, dark: 0x181818),
        foreground: Color(light: 0x111111, dark: 0xE8E8E8)
    )

    private static func option(for theme: GhosttyThemeDefinition) -> Option {
        Option(
            name: theme.name,
            title: theme.name,
            background: Color(themeHex: theme.background),
            foreground: Color(themeHex: theme.foreground)
        )
    }

    var body: some View {
        SearchableMenuList(
            items: [Self.houston] + GhosttyThemeCatalog.allThemes.map(Self.option(for:)),
            recents: recents.compactMap { name in
                GhosttyThemeCatalog.theme(named: name).map(Self.option(for:))
            },
            allTitle: "All Themes",
            matches: { option, query in
                option.title.localizedCaseInsensitiveContains(query)
            },
            select: { select($0.name) }
        ) { option in
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .fill(option.background)
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .strokeBorder(Theme.borderSidebar, lineWidth: 1)
                    Text("A")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(option.foreground)
                }
                .frame(width: 18, height: 18)
                Text(option.title)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if option.name == current {
                    LucideIcon("check", size: 12)
                        .foregroundStyle(Theme.text)
                }
            }
        }
    }
}

private extension Color {
    /// Ghostty catalog colors are hex strings ("1d1f21", with or without a
    /// leading #).
    init(themeHex: String) {
        let hex = themeHex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(hex, radix: 16) ?? 0)
    }
}
