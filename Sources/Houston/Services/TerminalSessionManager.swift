import AppKit
import GhosttyTerminal
import GhosttyTheme
import SwiftUI

/// Owns the single libghostty runtime and every terminal pane Houston hosts.
///
/// `TerminalController` initialises the ghostty app runtime, so there is
/// exactly one for the process. Panes are cheap surfaces created against it.
///
/// **Panes own their `AppTerminalView`, not SwiftUI.** A pane's surface is a
/// live PTY; if SwiftUI were allowed to own the view it would destroy and
/// recreate it whenever the layout re-rendered or the selection changed,
/// killing the claude process each time. `TerminalHostView` therefore only
/// *adopts* a project's existing view tree as a subview.
///
/// **Splits are a dock** (`TerminalDock.swift`): Trellis, in a transparent
/// web layer over the terminal area, owns the layout — panels, tab bars,
/// dividers, drags — and reports a rect for every pane; this manager frames
/// each pane's `DockSlotView` under its hole. Panes never move between
/// parents (slots are siblings in the tab's root, positioned by frame), so
/// nothing a dock drag or a selection change does can touch a PTY. A
/// terminal with ONE pane involves none of it: its slot fills the root.
/// One sidebar terminal for a project: an independent root holding its
/// panes' slots. A project's first tab is its main terminal; additional
/// tabs appear as nested "Shell N" rows under it in the sidebar, each
/// hosting its own shell in the same directory.
@MainActor
final class TerminalTab: Identifiable {
    nonisolated let id = UUID()
    let projectPath: String
    /// The mountable view: every pane's slot is a direct child.
    let root: DockRootView
    /// Panes living inside this tab (grows via splits and dock tabs).
    fileprivate(set) var panes: [TerminalPane]
    /// User-given sidebar name; nil falls back to the directory-based title.
    fileprivate(set) var customName: String?
    /// Its number among the project's terminals, fixed at creation (one
    /// past the highest still open), so closing "houston 1" never
    /// renames "houston 2" under the user.
    let number: Int

<<<<<<< Updated upstream
    fileprivate init(projectPath: String, root: NSView, panes: [TerminalPane], number: Int) {
        self.number = number
=======
    /// Registered with the web dock (it has held 2+ panes at some point).
    fileprivate var isDocked = false
    /// Where the dock last said each pane goes. Empty while a lone pane
    /// fills the root, and until the first report after a split.
    fileprivate var placements: [UUID: DockPlacement] = [:]
    /// A tab is being dragged — terminals hold their size until it lands.
    fileprivate var isDragging = false
    /// A divider is being dragged — terminals resize live.
    fileprivate var isResizing = false
    /// Debounced "the layout stopped moving, size the terminals" pass.
    fileprivate var sizeSettle: DispatchWorkItem?
    /// The pane that last held the keyboard here.
    fileprivate weak var lastFocused: TerminalPane?
    /// Bumped on every native focus change and sent to the dock, which
    /// echoes it back — a focus report carrying an older one raced a
    /// newer native change and is dropped.
    fileprivate var focusEpoch = 0

    fileprivate init(projectPath: String, root: DockRootView, panes: [TerminalPane]) {
>>>>>>> Stashed changes
        self.projectPath = projectPath
        self.root = root
        self.panes = panes
    }
}

@MainActor
final class TerminalSessionManager: NSObject, ObservableObject {

    static let shared = TerminalSessionManager()

    /// Every project's terminal tabs, in creation order. A project with any
    /// tabs has a shell; each tab owns its own on-screen view tree.
    @Published private(set) var tabs: [String: [TerminalTab]] = [:] {
        didSet { updateNapActivity() }
    }

    /// Held while any terminal exists. App Nap throttles a bundled app that
    /// hasn't seen input for a while, freezing the visible terminal's
    /// rendering until the next click (the shell-spawned debug binary was
    /// never napped, which is why this only surfaced in the packaged build).
    /// `.userInitiatedAllowingIdleSystemSleep` defeats nap without keeping
    /// the whole Mac awake.
    private var napActivity: NSObjectProtocol?

    private func updateNapActivity() {
        let hasPanes = tabs.contains { !$0.value.isEmpty }
        if hasPanes, napActivity == nil {
            napActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Hosting terminal sessions"
            )
        } else if !hasPanes, let activity = napActivity {
            ProcessInfo.processInfo.endActivity(activity)
            napActivity = nil
        }
    }

    /// Which coding agent is running in each project's panes, by path.
    /// Refreshed by polling the process tree, so it reflects
    /// `claude`/`codex`/etc. typed directly into the shell — not just agents
    /// Houston started.
    @Published private(set) var agents: [String: CodingAgent] = [:]

    /// The project whose terminal is currently displayed — the target for
    /// menu-bar split commands. Set by the window on selection change; not
    /// published (nothing renders from it).
    var activeProjectPath: String?

    /// The displayed tab within that project (nil means its first tab).
    /// Also set by the window on selection change.
    var activeTabID: UUID?

    /// Launchable agents whose CLI is actually installed — what the header's
    /// harness dropdown offers. Empty until detection completes.
    @Published private(set) var installedAgents: [CodingAgent] = []

    private var agentTimer: Timer?
    private var agentScanInFlight = false

    private var _controller: TerminalController?

    /// The one container every project root is mounted into.
    ///
    /// Owned here rather than returned fresh from `makeNSView` because SwiftUI
    /// recreates representables freely (the sidebar republishes every 2s). A
    /// per-render container meant the pane's view was detached and reattached
    /// constantly, and every reattach with a torn-down surface made libghostty
    /// build a **new** one — observed as three shells spawned for a single
    /// pane. One stable container makes re-parenting a no-op.
    let paneContainer: NSView = {
        let v = NSView()
        v.wantsLayer = true
        return v
    }()

    /// Lazily built so Houston doesn't pay ghostty runtime init unless a
    /// terminal is actually opened.
    ///
    /// No `command` is configured, so surfaces launch the user's **default
    /// login shell**. Selecting a project therefore just opens a terminal in
    /// that directory — it does not start an agent. Starting claude is an
    /// explicit act (`start(_:in:)` / the header's play button), which also means
    /// clicking a project that already has a session running elsewhere can no
    /// longer spawn a duplicate agent.
    var controller: TerminalController {
        if let _controller { return _controller }
        // Font, cursor style and padding ride in the base configuration so
        // they hold across any theme; colors come from the theme, which the
        // surface resolves per light/dark appearance automatically.
        var base = TerminalConfiguration()
            .fontSize(13)
            .cursorStyle(.bar)
            .windowPaddingX(24)
            .windowPaddingY(12)
        // Ghostty ships default ⌘ keybinds (new tab, clear, goto-tab 1–9,
        // fullscreen, split focus) and `performKeyEquivalent` feeds a bound
        // key to the surface BEFORE the menu bar sees it — which silently
        // ate Houston's shortcuts whenever a terminal had focus (always,
        // since selection focuses the terminal). Unbind everything
        // Houston's menu owns; the actions were no-ops in an embedded
        // surface anyway.
        let houstonOwned = [
            "super+t", "super+d", "super+shift+d", "super+k", "super+enter",
            "super+shift+enter",
            "super+r", "super+alt+up", "super+alt+down",
            "super+physical:one", "super+physical:two", "super+physical:three",
            "super+physical:four", "super+physical:five", "super+physical:six",
            "super+physical:seven", "super+physical:eight", "super+physical:nine",
        ]
        for trigger in houstonOwned {
            base = base.custom("keybind", "\(trigger)=unbind")
        }
        let c = TerminalController(
            configSource: .none,
            theme: Self.resolvedTheme(named: HoustonSettings.read().terminalTheme),
            terminalConfiguration: base
        )
        _controller = c
        return c
    }

    /// Houston's design-matched terminal: #111 over the alabaster ANSI
    /// palette in light, #E8E8E8 over afterglow in dark. The background sits
    /// a step *darker* than the chrome in both modes (chrome is #EBEBEB /
    /// #1E1E1E), so the terminal reads as its own recessed surface.
    private static var designTheme: TerminalTheme {
        TerminalTheme(
            light: TerminalConfiguration.alabaster
                .background("E0E0E0")
                .foreground("111111")
                .cursorColor("111111"),
            dark: TerminalConfiguration.afterglow
                .background("181818")
                .foreground("E8E8E8")
                .cursorColor("E8E8E8")
        )
    }

    /// A ghostty catalog theme by name, or the design default for "" and
    /// unknown names.
    private static func resolvedTheme(named name: String) -> TerminalTheme {
        guard !name.isEmpty, let def = GhosttyThemeCatalog.theme(named: name) else {
            return designTheme
        }
        return def.toTerminalTheme()
    }

    /// Restyles running shells live; new shells pick the setting up on their
    /// own.
    func applyTerminalTheme(named name: String) {
        _controller?.setTheme(Self.resolvedTheme(named: name))
        dockThemeName = name
        configureDock()
    }

    /// The resolved theme's background as a chrome color — the full-bleed
    /// band the floating terminal controls sit on must match the terminal
    /// surface exactly. Catalog themes carry one background for both
    /// appearances; the fallback mirrors `designTheme`'s pair.
    static func themeBackgroundColor(named name: String) -> Color {
        if let rgb = catalogBackgroundRGB(named: name) {
            return Color(light: rgb, dark: rgb)
        }
        return Color(
            light: designBackgroundRGB(dark: false), dark: designBackgroundRGB(dark: true)
        )
    }

    /// `designTheme`'s background pair, for chrome that must match it.
    private static func designBackgroundRGB(dark: Bool) -> UInt32 {
        dark ? 0x181818 : 0xE0E0E0
    }

    /// Whether that background reads dark — chrome glyphs over it flip to
    /// their dark-appearance colors when it does.
    static func themeBackgroundIsDark(named name: String, darkAppearance: Bool) -> Bool {
        guard let rgb = catalogBackgroundRGB(named: name) else {
            // Design default follows the appearance.
            return darkAppearance
        }
        let r = Double((rgb >> 16) & 0xFF)
        let g = Double((rgb >> 8) & 0xFF)
        let b = Double(rgb & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) < 128
    }

    private static func catalogBackgroundRGB(named name: String) -> UInt32? {
        guard !name.isEmpty, let def = GhosttyThemeCatalog.theme(named: name)
        else { return nil }
        return UInt32(
            def.background.replacingOccurrences(of: "#", with: ""), radix: 16
        )
    }

    // MARK: - Tabs

    /// Opens a project's shell if it has none. Idempotent: clicking back to a
    /// project re-attaches to its existing tabs rather than opening more.
    @discardableResult
    func pane(for projectPath: String) -> TerminalPane? {
        if let existing = tabs[projectPath]?.first?.panes.first { return existing }
        // A brand-new first pane can't have an agent yet, but the polled
        // `agents` map can hold a stale entry from a just-closed session for
        // up to a scan cycle — which flashed the status bar's session items
        // for a couple of seconds on open.
        agents.removeValue(forKey: projectPath)
        guard let tab = makeTab(projectPath) else { return nil }
        tabs[projectPath] = [tab]
        return tab.panes.first
    }

    /// A further shell in the same directory, as its own sidebar row nested
    /// under the project's terminal. Only meaningful once the project has one.
    @discardableResult
    /// A tab's display name: its custom name, else the folder's name,
    /// numbered once the project has more than one terminal so no two
    /// rows read the same.
    func title(of tab: TerminalTab, base: String) -> String {
        if let custom = tab.customName, !custom.isEmpty { return custom }
        let several = (tabs[tab.projectPath]?.count ?? 0) > 1
        return several || tab.number > 1 ? "\(base) \(tab.number)" : base
    }

    func newTab(in projectPath: String) -> TerminalTab? {
        guard tabs[projectPath]?.isEmpty == false,
              let tab = makeTab(projectPath) else { return nil }
        tabs[projectPath]?.append(tab)
        return tab
    }

    private func makeTab(_ projectPath: String) -> TerminalTab? {
        // Defensive: only ever open a shell in a real directory. A sidebar row
        // whose selection tag wasn't a path once got this far and spawned a
        // shell with a bogus cwd.
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: projectPath, isDirectory: &isDir),
              isDir.boolValue else {
            return nil
        }
        let pane = makePane(projectPath)
        let root = DockRootView()
        let tab = TerminalTab(projectPath: projectPath, root: root, panes: [pane])
        root.addSubview(pane.slot)
        layoutDock(tab)
        revealAfterBoot(pane)
        return tab
    }

    private func makePane(_ projectPath: String) -> TerminalPane {
        let pane = TerminalPane(projectPath: projectPath, controller: controller)
        pane.view.contextMenu = terminalContextMenu(path: projectPath)
        hookExit(pane)
<<<<<<< Updated upstream
        let root = NSView()
        fill(root, with: pane.view)
        revealAfterBoot(pane)
        let number = (tabs[projectPath]?.map(\.number).max() ?? 0) + 1
        return TerminalTab(projectPath: projectPath, root: root, panes: [pane], number: number)
=======
        pane.onTitleChange = { [weak self, weak pane] in
            guard let self, let pane, let tab = self.tab(of: pane), tab.isDocked else { return }
            self.dock?.call(
                "setTitle", tab.id.uuidString, pane.id.uuidString, pane.displayTitle
            )
        }
        pane.view.onBecameFirstResponder = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.paneDidTakeFocus(pane)
        }
        return pane
>>>>>>> Stashed changes
    }

    /// The shell exiting (ctrl-D, `exit`) closes its pane — ghostty's
    /// close-surface callback, routed through the pane's delegate.
    private func hookExit(_ pane: TerminalPane) {
        pane.onShellExit = { [weak self, weak pane] in
            guard let pane else { return }
            self?.closePane(pane)
        }
    }

    func hasPane(for projectPath: String) -> Bool {
        !(tabs[projectPath]?.isEmpty ?? true)
    }

    /// Runs an agent's CLI in the project's focused pane, opening a shell if
    /// needed. Explicit by design — see `controller`.
    func start(_ agent: CodingAgent, in projectPath: String) {
        guard let binary = agent.binary else { return }
        if tabs[projectPath]?.isEmpty ?? true { pane(for: projectPath) }
        actionPane(in: projectPath)?.send(binary + "\n")
    }

    /// Renames a terminal's sidebar row; nil or empty restores the default.
    /// `TerminalTab` is a class, so republishing needs an explicit nudge.
    func renameTab(path: String, tabID: UUID, to name: String?) {
        guard let tab = tabs[path]?.first(where: { $0.id == tabID }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.customName = (trimmed?.isEmpty ?? true) ? nil : trimmed
        objectWillChange.send()
    }

    /// Writes into the project's focused pane (used by the skills panel).
    func send(_ text: String, to projectPath: String) {
        actionPane(in: projectPath)?.send(text)
    }

    /// ⌘K — Ghostty's clear_screen on the displayed project's focused pane.
    func clearFocused() {
        guard let path = activeProjectPath else { return }
        actionPane(in: path)?.view.performBindingAction("clear_screen")
    }

    // MARK: - Splits

    /// Splits the focused pane's panel: a fresh shell opens in a new panel
    /// beside (`vertical`) or below it, and takes keyboard focus —
    /// Ghostty's behaviour.
    func split(path: String? = nil, vertical: Bool) {
        guard let path = path ?? activeProjectPath,
              let tab = actionTab(in: path),
              let target = actionPane(in: path) else { return }
        addPane(to: tab, anchor: target, edge: vertical ? "right" : "bottom")
    }

    /// A fresh shell as a new TAB in the focused pane's panel (⌥⌘T).
    func newPaneTab(path: String? = nil) {
        guard let path = path ?? activeProjectPath,
              let tab = actionTab(in: path),
              let target = actionPane(in: path) else { return }
        addPane(to: tab, anchor: target, edge: nil)
    }

    /// Maximizes the focused pane's panel over its terminal, or restores
    /// the layout (⇧⌘↩) — Trellis's framing.
    func toggleMaximize(path: String? = nil) {
        guard let path = path ?? activeProjectPath,
              let tab = actionTab(in: path), tab.panes.count > 1,
              let target = actionPane(in: path) else { return }
        dock?.call("toggleFrame", tab.id.uuidString, target.id.uuidString)
    }

    /// Maximizes (or restores) one specific pane — the Map's double-click.
    func toggleMaximize(paneID: UUID) {
        guard let pane = pane(id: paneID), let tab = tab(of: pane),
              tab.panes.count > 1 else { return }
        dock?.call("toggleFrame", tab.id.uuidString, pane.id.uuidString)
    }

    /// Zooms a terminal's dock out one level: from a maximized panel to
    /// the group holding it, and on up to the whole layout.
    func zoomOut(tabID: UUID) {
        dock?.call("run", tabID.uuidString, "navigation.stepOut")
    }

    /// Hands one specific pane the keyboard — the Map's click. If the
    /// dock is zoomed elsewhere, Trellis widens the frame to show it.
    func focusPane(id: UUID) {
        guard let pane = pane(id: id) else { return }
        if pane.view.window?.firstResponder === pane.view {
            paneDidTakeFocus(pane)
        } else {
            Self.focusWhenMounted(pane.view)
        }
    }

    /// Closes the focused pane within its tab — see `closePane(_:)`.
    func closeFocusedSplit(path: String? = nil) {
        guard let path = path ?? activeProjectPath,
              let target = actionPane(in: path) else { return }
        closePane(target)
    }

    /// Closes one specific pane wherever it lives (⇧⌘W on it, its tab's ✕
    /// in the dock, or its shell exiting). A terminal's last pane closing
    /// closes the terminal; the project's last terminal closing ends its
    /// shell entirely.
    func closePane(_ target: TerminalPane) {
        guard let tab = tab(of: target) else { return }
        guard tab.panes.count > 1 else {
            closeTab(path: tab.projectPath, tabID: tab.id)
            return
        }

        dock?.call("close", tab.id.uuidString, target.id.uuidString)
        target.teardown()
        tab.panes.removeAll { $0 === target }
        tab.placements[target.id] = nil
        // Back to a lone pane: it fills the root and the chrome goes away.
        if tab.panes.count == 1 {
            tab.placements = [:]
            dockMaps.set(nil, for: tab.id)
        }
        // Pane counts aren't published state; the Map module's presence
        // hangs on them.
        objectWillChange.send()
        layoutDock(tab)
        // With panels left, the dock reports which pane inherits the
        // keyboard; a lone survivor just takes it.
        if tab.panes.count == 1, tab === displayedTab, let last = tab.panes.first {
            Self.focusWhenMounted(last.view)
        }
    }

    // MARK: - Dock

    /// Every split terminal's layout as a map, for the Map module.
    let dockMaps = DockMapStore()

    /// Built on the first split, so a Houston that never splits a terminal
    /// never pays for a web view.
    private var dock: TerminalDock?
    /// The terminal whose workspace the web layer is showing.
    private var dockDisplayedID: UUID?
    /// The native menu standing in for a Trellis panel menu.
    private var dockMenuToken: String?
    private lazy var dockThemeName = HoustonSettings.read().terminalTheme

    private func ensureDock() -> TerminalDock? {
        if let dock { return dock }
        let made = TerminalDock()
        guard made.load() else {
            NSLog("Houston: dock chrome missing from bundle (run scripts/build-dock.sh); splits disabled")
            return nil
        }
        made.onEvent = { [weak self] event in self?.handleDock(event) }
        made.webView.passesThrough = { [weak self] point in
            self?.dockPassesThrough(point) ?? true
        }
        made.webView.onAppearanceChange = { [weak self] in self?.configureDock() }
        dock = made
        fill(paneContainer, with: made.webView)
        configureDock()
        return made
    }

    /// Hands the chrome its colors. It sits on the terminal's own
    /// background, so a catalog theme pins light/dark ink by its
    /// luminance; the design default follows the app like the terminal.
    private func configureDock() {
        guard let dock else { return }
        let catalog = Self.catalogBackgroundRGB(named: dockThemeName)
        let appAppearance = dock.webView.effectiveAppearance
        let dark = Self.themeBackgroundIsDark(
            named: dockThemeName, darkAppearance: appAppearance.isDark
        )
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? appAppearance
        let background = NSColor(hex: catalog ?? Self.designBackgroundRGB(dark: dark))
        dock.call("configure", [
            "theme": dark ? "dark" : "light",
            "vars": [
                "--houston-term-bg": background.css(in: appearance),
                "--houston-ink": Theme.Dock.ink.css(in: appearance),
                "--houston-text": Theme.Dock.text.css(in: appearance),
                "--houston-text-muted": Theme.Dock.textMuted.css(in: appearance),
                "--houston-accent": Theme.Dock.accent.css(in: appearance),
            ],
            "tokens": ["--trellis-radius": "\(Int(Theme.Dock.radius))px"],
        ] as [String: Any])
    }

    /// Adds a pane to a terminal: in a new panel on `edge` of the anchor's
    /// ("right" / "bottom"), or — nil — as a tab right after the anchor.
    private func addPane(to tab: TerminalTab, anchor: TerminalPane, edge: String?) {
        guard let dock = ensureDock() else {
            NSSound.beep()
            return
        }
        if !tab.isDocked, let first = tab.panes.first {
            tab.isDocked = true
            dock.call("seed", tab.id.uuidString, first.id.uuidString, first.displayTitle)
        }
        let pane = makePane(tab.projectPath)
        objectWillChange.send()
        tab.panes.append(pane)
        tab.root.addSubview(pane.slot)

        var placement = [edge == nil ? "into" : "beside": anchor.id.uuidString]
        if let edge { placement["edge"] = edge }
        tab.focusEpoch += 1
        dock.call(
            "open", tab.id.uuidString, pane.id.uuidString, pane.displayTitle,
            placement, tab.focusEpoch
        )

        syncDockDisplay()
        layoutDock(tab)
        revealAfterBoot(pane)
        tab.lastFocused = pane
        Self.focusWhenMounted(pane.view)
    }

    /// Forgets a closing terminal's workspace.
    private func releaseDock(_ tab: TerminalTab) {
        tab.sizeSettle?.cancel()
        dockMaps.set(nil, for: tab.id)
        guard tab.isDocked else { return }
        dock?.call("destroy", tab.id.uuidString)
        if dockDisplayedID == tab.id { dockDisplayedID = nil }
    }

    /// Points the web layer at the displayed terminal's workspace.
    private func syncDockDisplay() {
        guard let dock else { return }
        let id = displayedTab.flatMap { $0.isDocked ? $0.id : nil }
        guard id != dockDisplayedID else { return }
        dockDisplayedID = id
        dock.call("display", id?.uuidString)
    }

    private func handleDock(_ event: DockEvent) {
        switch event {
        case let .layout(tabID, dragging, resizing, placements):
            // A lone pane is laid out natively; its workspace's reports
            // (it keeps one once docked) don't apply.
            guard let tab = tab(id: tabID), tab.panes.count > 1 else { return }
            tab.isDragging = dragging
            tab.isResizing = resizing
            tab.placements = placements
            layoutDock(tab)
        case let .closed(paneID):
            if let pane = pane(id: paneID) { closePane(pane) }
        case let .focus(tabID, paneID, epoch):
            guard let tab = tab(id: tabID), tab === displayedTab, tab.panes.count > 1,
                  epoch == tab.focusEpoch,
                  let pane = tab.panes.first(where: { $0.id == paneID }) else { return }
            tab.lastFocused = pane
            if pane.view.window?.firstResponder !== pane.view {
                Self.focusWhenMounted(pane.view)
            }
        case let .newTab(paneID):
            if let pane = pane(id: paneID), let tab = tab(of: pane) {
                addPane(to: tab, anchor: pane, edge: nil)
            }
        case let .split(paneID, vertical):
            if let pane = pane(id: paneID), let tab = tab(of: pane) {
                addPane(to: tab, anchor: pane, edge: vertical ? "right" : "bottom")
            }
        case let .menu(token, point, alignEnd, entries):
            showDockMenu(token: token, at: point, alignEnd: alignEnd, entries: entries)
        case let .map(tabID, map):
            // Same rule as layout: a lone pane has no dock to map.
            guard let tab = tab(id: tabID), tab.panes.count > 1 else { return }
            dockMaps.set(map, for: tabID)
        }
    }

    /// Frames every pane's slot: under its hole when the dock has placed
    /// it, edge to edge when the terminal holds a single pane.
    private func layoutDock(_ tab: TerminalTab) {
        let docked = tab.panes.count > 1 && !tab.placements.isEmpty
        let now = ProcessInfo.processInfo.systemUptime
        var unsettled = false

        for (index, pane) in tab.panes.enumerated() {
            let slot = pane.slot
            guard docked else {
                // No layout (yet): the original pane fills; a pane just
                // added waits, hidden, for the dock's first report.
                let fills = index == 0
                if fills { slot.fill(tab.root.bounds) }
                if slot.isHidden == fills { slot.isHidden = !fills }
                pane.isDockVisible = fills
                continue
            }
            guard let placement = tab.placements[pane.id] else {
                if !slot.isHidden { slot.isHidden = true }
                pane.isDockVisible = false
                continue
            }
            slot.place(placement.rect)
            let shows = placement.visible && !placement.lifted
            if slot.isHidden == shows { slot.isHidden = !shows }
            pane.isDockVisible = shows

            guard slot.terminalSize != placement.size else { continue }
            // Resize the shell live only when the user is sizing it —
            // a divider drag, or the window itself. Anything else that
            // moves the layout (a tab drag's previews, Trellis's layout
            // tween, a zoom) holds the grid until the motion stops:
            // re-gridding every frame storms the shell with SIGWINCH.
            let live = tab.isResizing || now - tab.root.lastResize < 0.3
            if !slot.hasPlacedSize || (live && !tab.isDragging) {
                slot.setTerminalSize(placement.size)
            } else {
                unsettled = true
            }
        }

        if unsettled, !tab.isDragging {
            tab.sizeSettle?.cancel()
            let work = DispatchWorkItem { [weak self, weak tab] in
                guard let self, let tab else { return }
                self.settleDock(tab)
            }
            tab.sizeSettle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
        applySurfaceVisibility()
    }

    /// The layout has held still: give every terminal its final size.
    private func settleDock(_ tab: TerminalTab) {
        guard !tab.isDragging, tab.panes.count > 1 else { return }
        for pane in tab.panes {
            guard let placement = tab.placements[pane.id] else { continue }
            pane.slot.setTerminalSize(placement.size)
        }
    }

    /// Whether a point in the web layer belongs to a terminal (the click
    /// goes to ghostty) rather than to the chrome. Slots give up a few
    /// points of their edge: Trellis's divider grips reach that far in.
    private func dockPassesThrough(_ point: NSPoint) -> Bool {
        guard let tab = displayedTab, tab.panes.count > 1, !tab.placements.isEmpty
        else { return true }
        return tab.panes.contains { pane in
            !pane.slot.isHidden && pane.slot.frame.insetBy(dx: 3, dy: 3).contains(point)
        }
    }

    /// A pane took the keyboard (a click into it, a sidebar selection) —
    /// the dock's focused panel follows.
    private func paneDidTakeFocus(_ pane: TerminalPane) {
        guard let tab = tab(of: pane) else { return }
        tab.lastFocused = pane
        guard tab.isDocked, tab.panes.count > 1 else { return }
        tab.focusEpoch += 1
        dock?.call("focus", tab.id.uuidString, pane.id.uuidString, tab.focusEpoch)
    }

    /// Trellis's panel menu, shown as a real NSMenu: the chrome's own
    /// would draw inside the web layer, where clicks over a terminal pass
    /// straight through it.
    private func showDockMenu(
        token: String, at point: NSPoint, alignEnd: Bool, entries: [DockMenuEntry]
    ) {
        guard let dock else { return }
        dockMenuToken = token
        let menu = dockMenu(entries)
        let view = dock.webView
        var origin = NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
        if alignEnd { origin.x -= menu.size.width }
        // Out of the script-message callback before spinning the menu's
        // tracking loop.
        DispatchQueue.main.async { [weak self] in
            menu.popUp(positioning: nil, at: origin, in: view)
            // One more hop: a picked item's action must land first.
            DispatchQueue.main.async { self?.finishDockMenu(nil) }
        }
    }

    private func dockMenu(_ entries: [DockMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            if entry.separator {
                menu.addItem(.separator())
                continue
            }
            let item = ClosureMenuItem(entry.label) { [weak self] in
                self?.finishDockMenu(entry.key)
            }
            item.isEnabled = !entry.disabled
            item.state = entry.checked ? .on : .off
            if !entry.items.isEmpty { item.submenu = dockMenu(entry.items) }
            menu.addItem(item)
        }
        return menu
    }

    /// Reports the menu's outcome (nil: dismissed) exactly once.
    private func finishDockMenu(_ key: String?) {
        guard let token = dockMenuToken else { return }
        dockMenuToken = nil
        dock?.call("menuDone", token, key)
    }

    private func tab(id: UUID) -> TerminalTab? {
        tabs.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    private func tab(of pane: TerminalPane) -> TerminalTab? {
        tabs[pane.projectPath]?.first { tab in tab.panes.contains { $0 === pane } }
    }

    private func pane(id: UUID) -> TerminalPane? {
        tabs.values.lazy.flatMap { $0 }.flatMap(\.panes).first { $0.id == id }
    }

    /// Dev hook (`HOUSTON_TEST_DOCK`, with `HOUSTON_TEST_PANE`): drives a
    /// split, a dock tab, a maximize and the closes, logging where every
    /// pane landed (and the map) after each — the bridge can be checked from the log without
    /// touching the UI.
    func runDockSmokeTest(path: String) {
        Task { @MainActor in
            let steps: [(String, () -> Void)] = [
                ("split right", { self.split(path: path, vertical: true) }),
                ("new tab", { self.newPaneTab(path: path) }),
                ("split down", { self.split(path: path, vertical: false) }),
                ("maximize", { self.toggleMaximize(path: path) }),
                ("zoom out", {
                    if let tab = self.tabs[path]?.first { self.zoomOut(tabID: tab.id) }
                }),
                ("close pane", { self.closeFocusedSplit(path: path) }),
                ("close pane", { self.closeFocusedSplit(path: path) }),
                ("close pane", { self.closeFocusedSplit(path: path) }),
            ]
            // Visible without taking the keyboard from whatever app the
            // developer is in.
            paneContainer.window?.orderFrontRegardless()
            for (name, step) in steps {
                try? await Task.sleep(for: .seconds(2))
                step()
                try? await Task.sleep(for: .seconds(2))
                for tab in tabs[path] ?? [] {
                    // An occluded window throttles the web layer's
                    // frames: springs (zooms) crawl, so read those
                    // results only when this says visible.
                    let visible = paneContainer.window?.occlusionState.contains(.visible) == true
                    NSLog(
                        "Houston dock test: after %@, root %@, window %@", name,
                        NSStringFromRect(tab.root.frame), visible ? "visible" : "occluded"
                    )
                    if let map = dockMaps.maps[tab.id] {
                        NSLog(
                            "Houston dock test:   map %d panels, framed %d, camera %@, focused %@",
                            map.panels.count, map.framed ? 1 : 0,
                            NSStringFromRect(map.camera),
                            String(map.focused?.uuidString.prefix(8) ?? "-")
                        )
                    }
                    for pane in tab.panes {
                        NSLog(
                            "Houston dock test:   pane %@ slot %@ hidden %d terminal %@ focused %d",
                            String(pane.id.uuidString.prefix(8)),
                            NSStringFromRect(pane.slot.frame),
                            pane.slot.isHidden ? 1 : 0,
                            NSStringFromSize(pane.slot.terminalSize),
                            pane.view.window?.firstResponder === pane.view ? 1 : 0
                        )
                    }
                }
            }
        }
    }

    /// Ends one tab and releases its surfaces. The last tab going ends the
    /// project's shell.
    func closeTab(path: String, tabID: UUID) {
        guard var list = tabs[path],
              let index = list.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = list.remove(at: index)
        releaseDock(tab)
        tab.panes.forEach { $0.teardown() }
        tab.root.removeFromSuperview()
        if list.isEmpty {
            tabs.removeValue(forKey: path)
            agents.removeValue(forKey: path)
        } else {
            tabs[path] = list
        }
    }

    /// Ends every tab of a project and releases its surfaces.
    func closePane(for projectPath: String) {
        guard let list = tabs[projectPath] else { return }
        for tab in list {
            releaseDock(tab)
            tab.panes.forEach { $0.teardown() }
            tab.root.removeFromSuperview()
        }
        tabs.removeValue(forKey: projectPath)
        agents.removeValue(forKey: projectPath)
    }

    // MARK: - Mounting

    /// Shows one tab's pane tree inside `container` (the shared
    /// `paneContainer`); nil `tabID` means the project's first tab.
    /// Re-parenting an existing root is a no-op for the running PTYs.
    func mountRoot(for path: String?, tab tabID: UUID?, in container: NSView) {
        let selected = path.flatMap { resolveTab(path: $0, id: tabID) }

        // EVERY tab root stays attached to the window — hidden when not
        // displayed — instead of only the selected one. Not cosmetic:
        // ghostty has ONE app-level wakeup callback, and the wrapper points
        // it at whichever surface was built LAST; that coordinator's gate
        // refuses wakeups while its view is detached. With several
        // terminals open the last-built pane was often a detached one, so
        // the tick that pumps ghostty's IO was dropped for the WHOLE app
        // and the visible pane froze — "type Enter, nothing happens until I
        // switch tabs and back" (the switch forced a redraw of state that
        // had long since advanced). Hidden-but-attached views keep every
        // gate open (isAttached is just window != nil), the pump always
        // runs, and each pane redraws itself off its own per-surface
        // RENDER action.
        let liveTabs = tabs.values.flatMap { $0 }
        let liveRoots = Set(liveTabs.map { ObjectIdentifier($0.root) })
        let dockView = dock?.webView
        for sub in container.subviews
        where sub !== dockView && !liveRoots.contains(ObjectIdentifier(sub)) {
            sub.removeFromSuperview()
        }
        for tab in liveTabs {
            if tab.root.superview !== container {
                // Roots go in UNDER the dock's web layer, which must stay
                // the topmost sibling.
                fill(container, with: tab.root, below: dockView)
            }
            // Guarded write: this runs on every SwiftUI render pass.
            let hidden = tab !== selected
            if tab.root.isHidden != hidden { tab.root.isHidden = hidden }
        }
        displayedTab = selected
        syncDockDisplay()
        applySurfaceVisibility()
        guard let tab = selected else { return }

        // The terminal claims focus on a tab's first display only —
        // re-grabbing on every selection yanked focus out of the sidebar the
        // instant a row was clicked, so arrow-key navigation never worked.
        if let first = focusTarget(in: tab), !first.hasAutoFocused {
            first.hasAutoFocused = true
            DispatchQueue.main.async {
                first.view.window?.makeFirstResponder(first.view)
            }
        }
    }

    /// The tab currently mounted visible, for occlusion bookkeeping.
    private weak var displayedTab: TerminalTab?
    /// The pane whose surface was built last — the wrapper points ghostty's
    /// app-wide wakeup gate at ITS coordinator, so this one pane must never
    /// be told it's occluded, or every pane in the app stops updating.
    private var gateOwnerPaneID: UUID?

    /// A pane's surface just (re)built — it now owns the wakeup gate.
    func noteSurfaceAttached(_ pane: TerminalPane) {
        gateOwnerPaneID = pane.id
        applySurfaceVisibility()
    }

    /// The active tab's panes render; every other pane sleeps via ghostty's
    /// occlusion flag (no offscreen draws while hidden agents stream) —
    /// EXCEPT the gate owner, which must always report visible: its
    /// coordinator answers for the whole app's wakeup pump, and occluding
    /// it brings back the "type Enter, nothing happens" freeze. At most one
    /// hidden pane therefore keeps rendering; usually it's the newest pane,
    /// which is usually the displayed one anyway.
    private func applySurfaceVisibility() {
        for tab in tabs.values.flatMap({ $0 }) {
            let shown = tab === displayedTab
            for pane in tab.panes {
                // A dock panel's background tabs sleep like hidden
                // terminals do.
                let visible = shown && pane.isDockVisible
                pane.view.setSurfaceVisible(visible || pane.id == gateOwnerPaneID)
            }
        }
    }

    private func resolveTab(path: String, id: UUID?) -> TerminalTab? {
        guard let list = tabs[path] else { return nil }
        guard let id else { return list.first }
        return list.first { $0.id == id }
    }

    /// Moves keyboard focus into a project's terminal, so selecting a row
    /// means "type here now". If focus already sits in one of the tab's
    /// panes (a split), it stays put. Async because on a first open the
    /// view isn't in the window until the render pass mounts it.
    func focusTerminal(path: String, tab tabID: UUID? = nil) {
        guard let tab = resolveTab(path: path, id: tabID) else { return }
        if let responder = paneContainer.window?.firstResponder as? NSView,
           tab.panes.contains(where: {
               responder === $0.view || responder.isDescendant(of: $0.view)
           }) {
            return
        }
        guard let pane = focusTarget(in: tab) else { return }
        pane.hasAutoFocused = true
        Self.focusWhenMounted(pane.view)
    }

    /// A first open mounts the pane on the *next* render pass, and one async
    /// hop isn't always enough — an in-flight animation (the onboarding
    /// dismissal springs, a sheet transition) can push the mount past it,
    /// and the old single-shot `makeFirstResponder` then silently dropped
    /// focus: the terminal looked open but typing went nowhere until the
    /// row was clicked again. Retry briefly instead. A retry can only ever
    /// land on a mounted, displayed pane (unmounted views have no window),
    /// so a stale one after a quick selection change is a harmless no-op.
    private static func focusWhenMounted(_ view: NSView, attempts: Int = 10) {
        DispatchQueue.main.async {
            if let window = view.window, window.makeFirstResponder(view) {
                return
            }
            guard attempts > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focusWhenMounted(view, attempts: attempts - 1)
            }
        }
    }

    // MARK: - Internals

    /// Right-click menu for a terminal pane. Copy/Paste dispatch through the
    /// responder chain to the clicked pane (right-click focuses it first —
    /// see `HoustonTerminalView`), which is also what points the split
    /// commands at it.
    private func terminalContextMenu(path: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"
        )
        menu.addItem(
            withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"
        )
        menu.addItem(.separator())
        // Terminal threads: the selection becomes a side question answered
        // by a fork of the pane's Claude session, in the right sheet.
        let ask = ClosureMenuItem("Ask About Selection") { [weak self] in
            self?.askAboutSelection(path: path)
        }
        ask.keyEquivalent = "a"
        ask.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(ask)
        menu.addItem(.separator())
        let right = ClosureMenuItem("Split Right") { [weak self] in
            self?.split(path: path, vertical: true)
        }
        right.keyEquivalent = "d"
        right.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(right)
        let down = ClosureMenuItem("Split Down") { [weak self] in
            self?.split(path: path, vertical: false)
        }
        down.keyEquivalent = "d"
        down.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(down)
        let newTab = ClosureMenuItem("New Tab Here") { [weak self] in
            self?.newPaneTab(path: path)
        }
        newTab.keyEquivalent = "t"
        newTab.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(newTab)
        let maximize = ClosureMenuItem("Maximize Pane") { [weak self] in
            self?.toggleMaximize(path: path)
        }
        maximize.keyEquivalent = "\r"
        maximize.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(maximize)
        menu.addItem(.separator())
        let close = ClosureMenuItem("Close Pane") { [weak self] in
            self?.closeFocusedSplit(path: path)
        }
        close.keyEquivalent = "w"
        close.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(close)
        return menu
    }

    /// The tab a split/close/send should act on: the one holding keyboard
    /// focus, else the displayed one, else the project's first.
    private func actionTab(in path: String) -> TerminalTab? {
        let list = tabs[path] ?? []
        if let responder = paneContainer.window?.firstResponder as? NSView,
           let focused = list.first(where: { responder.isDescendant(of: $0.root) }) {
            return focused
        }
        if let activeTabID, let displayed = list.first(where: { $0.id == activeTabID }) {
            return displayed
        }
        return list.first
    }

    /// Thread the focused pane's selection (context menu, or Edit ▸ Ask
    /// About Selection with a terminal focused). Beeps without one; the
    /// window resolves the pane's Claude session and opens the sheet.
    func askAboutSelection(path: String) {
        guard let pane = actionPane(in: path) else { NSSound.beep(); return }
        thread(selectionOf: pane)
    }

    /// The Edit-menu path: whichever pane holds keyboard focus, in any
    /// project. False when focus isn't in a terminal.
    @discardableResult
    func askAboutFocusedSelection() -> Bool {
        guard let responder = paneContainer.window?.firstResponder as? NSView,
              let pane = tabs.values.lazy.flatMap({ $0 }).flatMap(\.panes).first(where: {
                  responder === $0.view || responder.isDescendant(of: $0.view)
              }) else { return false }
        thread(selectionOf: pane)
        return true
    }

    private func thread(selectionOf pane: TerminalPane) {
        guard let text = pane.view.selectedText() else { NSSound.beep(); return }
        NotificationCenter.default.post(
            name: .houstonOpenTerminalThread, object: nil,
            userInfo: [
                "paneID": pane.id.uuidString,
                "project": pane.projectPath,
                "selection": text,
            ]
        )
    }

    /// The pane within that tab: the one holding keyboard focus, else the
    /// one that last did, else the most recently created one on show.
    private func actionPane(in path: String) -> TerminalPane? {
        guard let tab = actionTab(in: path) else { return nil }
        if let responder = paneContainer.window?.firstResponder as? NSView,
           let focused = tab.panes.first(where: {
               responder === $0.view || responder.isDescendant(of: $0.view)
           }) {
            return focused
        }
        return focusTarget(in: tab)
    }

    /// The pane a tab hands the keyboard to: whichever held it last, if
    /// the dock still shows it; else the newest showing pane.
    private func focusTarget(in tab: TerminalTab) -> TerminalPane? {
        if let last = tab.lastFocused, last.isDockVisible,
           tab.panes.contains(where: { $0 === last }) {
            return last
        }
        return tab.panes.last(where: \.isDockVisible) ?? tab.panes.last
    }

    /// Frame-based fill — the whole tree uses autoresizing, so views can move
    /// between root, split cells and the shared container without constraint
    /// surgery.
    private func fill(_ parent: NSView, with child: NSView, below sibling: NSView? = nil) {
        child.translatesAutoresizingMaskIntoConstraints = true
        child.frame = parent.bounds
        child.autoresizingMask = [.width, .height]
        if let sibling, sibling.superview === parent {
            parent.addSubview(child, positioned: .below, relativeTo: sibling)
        } else {
            parent.addSubview(child)
        }
    }

    /// First display of a fresh surface: keep it invisible for a beat while
    /// Metal's first paint and the grid resize settle, then fade in.
    private func revealAfterBoot(_ pane: TerminalPane) {
        let view = pane.view
        view.alphaValue = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak view] in
            guard let view else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                view.animator().alphaValue = 1
            }
        }
    }

    // MARK: - Agent polling

    /// One-shot: resolves which agent CLIs exist on this machine (login-shell
    /// PATH). Runs detached — the lookup spawns a login shell.
    func detectInstalledAgents() {
        guard installedAgents.isEmpty else { return }
        Task.detached(priority: .utility) {
            let found = AgentDetect.installedAgents()
            let needsSudo = Self.npmGlobalNeedsSudo()
            await MainActor.run {
                self.installedAgents = found
                self.npmNeedsSudo = needsSudo
            }
        }
    }

    /// The npm global prefix is root-owned (stock /usr/local) — installs
    /// there need sudo. On Homebrew/nvm setups the prefix is user-writable
    /// and sudo would just booby-trap `~/.npm` with root-owned cache files.
    private(set) var npmNeedsSudo = false

    private nonisolated static func npmGlobalNeedsSudo() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Login shell so npm resolves through the user's real PATH.
        process.arguments = ["-lc", "npm prefix -g"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        guard let data = try? out.fileHandleForReading.readToEnd(),
              let prefix = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !prefix.isEmpty else { return false }
        let fm = FileManager.default
        // Global installs write into <prefix>/lib/node_modules.
        let modules = prefix + "/lib/node_modules"
        let target = fm.fileExists(atPath: modules) ? modules : prefix
        return !fm.isWritableFile(atPath: target)
    }

    /// The agent's install command, with `sudo` prepended for npm installs
    /// when the global prefix isn't user-writable. Shown verbatim in the
    /// confirm dialog, so the sudo is never a surprise.
    func installCommand(for agent: CodingAgent) -> String? {
        guard let command = agent.installCommand else { return nil }
        guard npmNeedsSudo, command.hasPrefix("npm ") else { return command }
        return "sudo " + command
    }

    /// Types the agent's install command into the project's focused pane —
    /// in the open, where the user watches it run — then re-probes until the
    /// binary appears so the dropdown unmarks it.
    func install(_ agent: CodingAgent, in projectPath: String) {
        guard let command = installCommand(for: agent) else { return }
        if tabs[projectPath]?.isEmpty ?? true { pane(for: projectPath) }
        actionPane(in: projectPath)?.send(command + "\n")
        Task.detached(priority: .utility) {
            for _ in 0..<24 {
                try? await Task.sleep(for: .seconds(5))
                let found = AgentDetect.installedAgents()
                let done = found.contains(agent)
                await MainActor.run { self.installedAgents = found }
                if done { return }
            }
        }
    }

    /// Starts polling the process tree for agents running in panes. Cheap and
    /// idle when there are no panes.
    func startAgentPolling() {
        guard agentTimer == nil else { return }
        refreshAgents()
        agentTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAgents() }
        }
    }

    /// The scan shells out to `ps` and `lsof`, so it runs detached — on the
    /// main thread it stalled the UI for the duration of both, every tick.
    private func refreshAgents() {
        let paths = Set(tabs.keys)
        guard !paths.isEmpty else {
            if !agents.isEmpty { agents = [:] }
            return
        }
        guard !agentScanInFlight else { return }
        agentScanInFlight = true
        Task.detached(priority: .utility) {
            let found = AgentDetect.snapshot(paths: paths)
            await MainActor.run {
                self.agentScanInFlight = false
                if found != self.agents { self.agents = found }
            }
        }
    }
}
