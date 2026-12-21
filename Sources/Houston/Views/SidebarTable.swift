import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

/// One row in the sidebar. Headers are non-selectable group rows; folders are
/// collapsible parents inside the Projects section — clickable (to toggle)
/// but never *selected*. Collapse state deliberately lives outside the entry:
/// inside it, toggling would change the element's hash and the diff would
/// rebuild the row (remove+insert) instead of updating it in place.
enum SidebarEntry: Identifiable, Hashable {
    case header(String)
    case folder(path: String, name: String)
    /// A project row carries ONE identity whether it sits in the library
    /// (no shell) or hoisted to the top of the Projects section (shell
    /// open) — the differ animates the hoist and the return as `moveRow`s
    /// instead of tearing the row down.
    case row(id: SidebarSelection, title: String)
    /// A clickable affordance inside a section (e.g. "New Terminal" while no
    /// terminal is open) — like a folder, tappable but never *selected*.
    case action(key: String, title: String)
    /// A hairline between groups inside one section (pinned projects
    /// above the rest). Inert: no hover, no click, no selection.
    case divider(String)
    /// A local branch nested under its project (`repo` is the project's
    /// path). Like a folder: hoverable and clickable, never *selected*.
    case branch(repo: String, name: String)

    var id: String {
        switch self {
        case let .header(title): "header:\(title)"
        case let .folder(path, _): "folder:\(path)"
        case let .action(key, _): "action:\(key)"
        case let .divider(key): "divider:\(key)"
        case let .branch(repo, name): "branch:\(repo):\(name)"
        case let .row(id, _):
            switch id {
            case let .project(path): "project:\(path)"
            case let .shell(_, tab): "shell:\(tab)"
            }
        }
    }

    var selection: SidebarSelection? {
        switch self {
        case let .row(id, _): return id
        default: return nil
        }
    }

    var isHeader: Bool {
        if case .header = self { return true }
        return false
    }

    /// Only real rows can hold the selection — headers and actions can't,
    /// which also keeps arrow-key navigation from parking on them.
    var isSelectable: Bool {
        if case .row = self { return true }
        return false
    }
}

/// An `NSTableView`-backed sidebar with SwiftUI row content.
///
/// SwiftUI's `List` is fine until you need control of the row *box*: on macOS
/// it layers self-sizing on top of `NSTableView` in a way Apple doesn't
/// support, so row height can't be driven from content, and it draws selection
/// but not hover. Wrapping `NSTableView` directly keeps everything the platform
/// gives for free — arrow-key navigation, type-ahead, VoiceOver rows,
/// scroll-to-selection, native source-list selection styling — while handing us
/// exact row heights and a real hover signal.
///
/// Rows are still ordinary SwiftUI views; they're hosted per row.
struct SidebarTable<Row: View>: NSViewRepresentable {
    let entries: [SidebarEntry]
    @Binding var selection: SidebarSelection?
    /// Height for a given entry, in points. This is the whole reason for the
    /// wrapper — `List` won't honour it.
    let heightForEntry: (SidebarEntry) -> CGFloat
    /// Row content. `isHovered` is supplied by the table's tracking area.
    @ViewBuilder let content: (SidebarEntry, Bool) -> Row
    /// A cheap signature of everything `content` renders for this row.
    ///
    /// The stores republish every ~2s, so `updateNSView` runs constantly even
    /// when nothing visible changed. Re-hosting each row's SwiftUI view on
    /// every tick is what made the sidebar flicker; comparing keys means a row
    /// is only rebuilt when its own content actually differs.
    let contentKey: (SidebarEntry, Bool) -> String
    /// How long rows take to slide into place on a structural update;
    /// nil = AppKit's own pace.
    var updateDuration: TimeInterval? = nil
    /// Right-click menu for a row, if any.
    var menuForEntry: ((SidebarEntry) -> NSMenu?)? = nil
    /// Fired on every left click that lands on a selectable row — including
    /// one that's already selected, which `selection` alone can't report.
    /// Used to hand keyboard focus back to the row's terminal.
    var onRowClick: ((SidebarEntry) -> Void)? = nil
    /// Fired when a left click lands below/between the rows — the sidebar's
    /// dead space. Used to dismiss the floating right sheet.
    var onEmptyClick: (() -> Void)? = nil
    /// Fired on a double click on a selectable row — inline rename.
    var onRowDoubleClick: ((SidebarEntry) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = HoverTableView()
        // `.fullWidth`, not `.sourceList`: the source-list style stacks its
        // own ~16pt horizontal cell insets on top of the row padding, pushing
        // every row well right of the design's metrics. Rows draw all their
        // own chrome anyway.
        table.style = .fullWidth
        table.headerView = nil
        table.backgroundColor = .clear
        // We draw selection ourselves in `RowChrome`. Leaving the source-list
        // style to also draw it stacked a slightly wider native pill behind
        // ours — the same mismatched-geometry problem as the old hover layer.
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.intercellSpacing = NSSize(width: 0, height: 0)
        // Pinned group rows draw their own background + hairline while
        // floating — the design has no rules between sections.
        table.floatsGroupRows = false
        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.onHoverChange = { [weak coordinator = context.coordinator] row in
            coordinator?.setHovered(row)
        }
        table.menuProvider = { [weak coordinator = context.coordinator] row in
            coordinator?.menuForRow(row)
        }
        table.onRowClick = { [weak coordinator = context.coordinator] row in
            coordinator?.rowClicked(row)
        }
        table.onRowDoubleClick = { [weak coordinator = context.coordinator] row in
            coordinator?.rowDoubleClicked(row)
        }
        table.onEmptyClick = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onEmptyClick?()
        }
        context.coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        // No scroller at all — trackpad scrolling still works, and the
        // design's sidebar has no scroll bar. (An overlay scroller still
        // renders persistently when "Show scroll bars: Always" is on.)
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.apply(entries)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: SidebarTable
        var entries: [SidebarEntry] = []
        weak var table: NSTableView?
        private var hoveredRow: Int?
        /// Last rendered content key per entry id — see `contentKey`.
        private var renderedKeys: [String: String] = [:]
        /// Set while pushing a selection *into* the table, so the resulting
        /// delegate callback doesn't echo back and fight the binding.
        private var isSyncing = false

        init(_ parent: SidebarTable) {
            self.parent = parent
            self.entries = parent.entries
        }

        // MARK: Data

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard entries.indices.contains(row) else { return 24 }
            return parent.heightForEntry(entries[row])
        }

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            entries.indices.contains(row) && entries[row].isHeader
        }

        func tableView(
            _ tableView: NSTableView,
            selectionIndexesForProposedSelection proposed: IndexSet
        ) -> IndexSet {
            proposed.filter { entries.indices.contains($0) && entries[$0].isSelectable }
                .reduce(into: IndexSet()) { $0.insert($1) }
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard entries.indices.contains(row) else { return nil }
            let entry = entries[row]
            let id = NSUserInterfaceItemIdentifier("row")
            let host: HostingRowView<Row>
            if let reused = tableView.makeView(withIdentifier: id, owner: self) as? HostingRowView<Row> {
                host = reused
            } else {
                host = HostingRowView<Row>()
                host.identifier = id
            }
            // A reused view still holds another row's content, so always set.
            render(host, entry: entry, row: row, force: true)
            return host
        }

        /// Re-hosts a row's SwiftUI content only when its key changed.
        private func render(
            _ host: HostingRowView<Row>,
            entry: SidebarEntry,
            row: Int,
            force: Bool
        ) {
            let key = parent.contentKey(entry, hoveredRow == row)
            if !force, renderedKeys[entry.id] == key { return }
            renderedKeys[entry.id] = key
            host.set(parent.content(entry, hoveredRow == row))
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            // A plain row view keeps the source-list selection pill but drops
            // the default alternating/backing fills.
            let id = NSUserInterfaceItemIdentifier("rowbg")
            if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableRowView {
                return reused
            }
            let view = NSTableRowView()
            view.identifier = id
            return view
        }

        // MARK: Selection

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncing, let table else { return }
            let row = table.selectedRow
            guard entries.indices.contains(row) else {
                parent.selection = nil
                return
            }
            parent.selection = entries[row].selection
        }

        /// Reconciles the table with a new entry list.
        ///
        /// `reloadData()` was the flicker: it discards and rebuilds *every* row
        /// view, and the list changes on every 2s poll and on every click (a
        /// project moves from Projects to Shells the moment its pane opens).
        /// Instead, structural changes are applied as row moves, inserts and
        /// removes, and rows that persist just get their hosted SwiftUI content
        /// refreshed in place — SwiftUI diffs that internally, so nothing
        /// visibly redraws.
        ///
        /// Moves matter as much as the diff itself: a project entering Shells
        /// keeps its entry id, so without `inferringMoves()` it diffs as a
        /// remove+insert pair and its row view — hosted SwiftUI content and
        /// all — is torn down and rebuilt. `moveRow` keeps the same row view
        /// alive across the jump, so nothing flashes.
        func apply(_ newEntries: [SidebarEntry]) {
            guard let table else { return }

            if newEntries != entries {
                let diff = newEntries.difference(from: entries).inferringMoves()
                // Mirror of the table's row order mid-batch, used to locate a
                // move's source row at the moment the move is issued —
                // NSTableView applies batched calls serially, not all-at-once.
                var order = entries.map(\.id)
                entries = newEntries

                // Structural calls can bounce selection through the delegate
                // (removing the selected row fires `selectionDidChange`),
                // which would write into the SwiftUI binding mid-update and
                // blank the detail pane for a frame. Gate the echo; selection
                // is reconciled in `syncSelectionToTable` below.
                isSyncing = true
                NSAnimationContext.beginGrouping()
                if let duration = parent.updateDuration {
                    NSAnimationContext.current.duration = duration
                }
                table.beginUpdates()
                // Pure removals high-to-low (offsets index the old array),
                // then insertions/moves low-to-high (offsets index the new
                // array) — the order under which serial application matches
                // `CollectionDifference.applying`.
                for case let .remove(offset, _, associatedWith) in diff.removals.reversed()
                where associatedWith == nil {
                    table.removeRows(at: IndexSet(integer: offset), withAnimation: [])
                    order.remove(at: offset)
                }
                for case let .insert(offset, element, associatedWith) in diff.insertions {
                    if associatedWith != nil, let from = order.firstIndex(of: element.id) {
                        table.moveRow(at: from, to: offset)
                        order.remove(at: from)
                    } else {
                        table.insertRows(at: IndexSet(integer: offset), withAnimation: [])
                    }
                    order.insert(element.id, at: offset)
                }
                // A moved row keeps its view but may change height (a project
                // row is shorter than a shell row) — heights aren't re-queried
                // without an explicit note.
                table.noteHeightOfRows(
                    withIndexesChanged: IndexSet(integersIn: 0..<newEntries.count)
                )
                table.endUpdates()
                NSAnimationContext.endGrouping()
                isSyncing = false

                // Rows shifted: drop keys for entries that left, and re-derive
                // which row is under the pointer — hover is tracked by index,
                // and the old index now names whatever row slid into it.
                let ids = Set(newEntries.map(\.id))
                renderedKeys = renderedKeys.filter { ids.contains($0.key) }
                refreshHoverFromPointer()
            }

            refreshVisibleRows()
            syncSelectionToTable()
        }

        /// Recomputes the hovered row from the pointer's actual location.
        private func refreshHoverFromPointer() {
            guard let table, let window = table.window else { return }
            let point = table.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let row = table.row(at: point)
            setHovered(row >= 0 ? row : nil)
        }

        /// Push current state into the rows already on screen. Row *identity*
        /// is unchanged here — only its contents (context %, agent badge,
        /// selection tint), so replacing the hosted root view is enough.
        private func refreshVisibleRows() {
            guard let table else { return }
            let visible = table.rows(in: table.visibleRect)
            guard visible.length > 0 else { return }
            for row in visible.lowerBound..<visible.upperBound {
                guard entries.indices.contains(row) else { continue }
                guard let host = table.view(atColumn: 0, row: row, makeIfNecessary: false)
                    as? HostingRowView<Row> else { continue }
                render(host, entry: entries[row], row: row, force: false)
            }
        }

        func syncSelectionToTable() {
            guard let table else { return }
            let target = parent.selection.flatMap { sel in
                entries.firstIndex { $0.selection == sel }
            }
            let current = table.selectedRow >= 0 ? table.selectedRow : nil
            guard target != current else { return }
            isSyncing = true
            if let target {
                table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
                table.scrollRowToVisible(target)
            } else {
                table.deselectAll(nil)
            }
            isSyncing = false
        }

        // MARK: Hover

        func setHovered(_ row: Int?) {
            guard hoveredRow != row else { return }
            let previous = hoveredRow
            hoveredRow = row
            // Rebuild only the two rows whose hover state actually changed.
            for candidate in [previous, row].compactMap({ $0 }) {
                guard let table, entries.indices.contains(candidate) else { continue }
                if let host = table.view(atColumn: 0, row: candidate, makeIfNecessary: false)
                    as? HostingRowView<Row> {
                    render(host, entry: entries[candidate], row: candidate, force: false)
                }
            }
        }

        // MARK: Context menu

        func menuForRow(_ row: Int) -> NSMenu? {
            guard entries.indices.contains(row) else { return nil }
            return parent.menuForEntry?(entries[row])
        }

        // MARK: Clicks

        func rowClicked(_ row: Int) {
            guard entries.indices.contains(row) else { return }
            let entry = entries[row]
            guard entry.isSelectable else { return }
            parent.onRowClick?(entry)
        }

        func rowDoubleClicked(_ row: Int) {
            guard entries.indices.contains(row) else { return }
            let entry = entries[row]
            guard entry.isSelectable else { return }
            parent.onRowDoubleClick?(entry)
        }
    }
}

/// `NSTableView` has no hover concept, so we add one: a tracking area reports
/// the row under the pointer, which the SwiftUI row content renders.
private final class HoverTableView: NSTableView {
    var onHoverChange: ((Int?) -> Void)?
    /// Supplied by `makeNSView` so the menu lookup never crosses an isolation
    /// boundary (a `SidebarMenuProviding` conformance did, and `NSMenu` isn't
    /// `Sendable`).
    var menuProvider: ((Int) -> NSMenu?)?
    /// Every left click on a row, selected or not — `selectionDidChange`
    /// stays silent when the clicked row is already selected.
    var onRowClick: ((Int) -> Void)?
    /// A click that hits no row at all — the space below the last row.
    var onEmptyClick: (() -> Void)?
    /// The second click of a double click on a row.
    var onRowDoubleClick: ((Int) -> Void)?
    private var tracking: NSTrackingArea?
    private var moveMonitor: Any?

    /// Hover follows the LIVE pointer, not AppKit's cached tracking rect
    /// (2026-10-18). The `.inVisibleRect` area below is only re-registered
    /// when the TABLE's frame changes — and once the list is at least as
    /// tall as the clip, the table is content-sized, so a window resize
    /// moves the clip (SwiftUI lays the host out after AppKit's own resize
    /// pass) without touching the table. The area kept its old window-space
    /// rect: rows that slid out of it — the bottom ones, in a shorter
    /// window — got no mouseMoved, while clicks (hit-tested live) still
    /// landed. "Hover works at one height, not another." Two guards: the
    /// area is re-registered whenever the clip or scroll view's geometry
    /// changes, and a local mouseMoved monitor derives the row from a live
    /// hit-test — which also keeps hover OFF under a flyout or sheet that
    /// covers the rows, something the tracking area never knew about.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
        guard window != nil else { return }
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.pointerMoved(event)
            return event
        }
    }

    /// The views whose geometry we watch — removed one by one, never via
    /// `removeObserver(self)`: that also strips NSTableView's OWN clip-view
    /// observers, and the table then never resizes its column to the
    /// scroll view (every label truncated at the column's creation width).
    private var geometryObserved: [NSView] = []
    private static let geometryNames: [Notification.Name] = [
        NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification,
    ]

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        let center = NotificationCenter.default
        for view in geometryObserved {
            for name in Self.geometryNames {
                center.removeObserver(self, name: name, object: view)
            }
        }
        geometryObserved = []
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        geometryObserved = [clip]
        if let scroll = clip.enclosingScrollView {
            scroll.postsFrameChangedNotifications = true
            geometryObserved.append(scroll)
        }
        for view in geometryObserved {
            for name in Self.geometryNames {
                center.addObserver(
                    self, selector: #selector(geometryChanged), name: name, object: view
                )
            }
        }
    }

    @objc private func geometryChanged(_ note: Notification) {
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerMoved(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard !MenuPresenter.isOpen else { return }
        onHoverChange?(nil)
    }

    /// The row under the pointer, or nil when it's outside the visible
    /// rows or something else (a sheet, a flyout) is on top of them.
    private func pointerMoved(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        updateHover(at: event.locationInWindow)
    }

    /// Hover from a point in the window. Stands still while a menu is
    /// up: the row a right-click menu is for keeps its highlight until
    /// the menu closes, as it did under a native menu's tracking loop
    /// (which delivered no mouse-moved events at all).
    private func updateHover(at windowPoint: NSPoint) {
        guard let window, !MenuPresenter.isOpen else { return }
        let point = convert(windowPoint, from: nil)
        var row = visibleRect.contains(point) ? self.row(at: point) : -1
        if row >= 0, let content = window.contentView, let frame = content.superview {
            let hit = content.hitTest(frame.convert(windowPoint, from: nil))
            if !(hit?.isDescendant(of: self) ?? false) { row = -1 }
        }
        onHoverChange?(row >= 0 ? row : nil)
    }

    /// Reports every left click: `selectionDidChange` stays silent when
    /// the clicked row is already selected, and a selected terminal row
    /// whose terminal is hidden behind a chat must still answer a click.
    /// The three hooks were declared and never fired (found 2026-12-07),
    /// which is why chat → terminal failed on an already-selected row.
    override func mouseDown(with event: NSEvent) {
        // A control-click is a right-click: the row's menu, and no
        // selection. (AppKit asks `menu(for:)` first and, getting nil
        // back, would go on to treat it as a plain click.)
        if event.modifierFlags.contains(.control), presentMenu(for: event) { return }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        let clicks = event.clickCount
        // Runs the click through to mouse-up (and any selection change).
        super.mouseDown(with: event)
        if row < 0 {
            onEmptyClick?()
        } else if clicks >= 2 {
            onRowDoubleClick?(row)
        } else {
            onRowClick?(row)
        }
    }

    /// Right-click should target the row under the cursor without stealing
    /// selection, matching Finder/Xcode behaviour. The row's menu is
    /// Houston's own (drawn by `MenuPresenter`), so AppKit gets nil back
    /// and shows nothing natively.
    override func menu(for event: NSEvent) -> NSMenu? {
        presentMenu(for: event) ? nil : super.menu(for: event)
    }

    /// Opens the menu of the row under the event, at the pointer. False
    /// when the event is on no row, or the row has no menu.
    private func presentMenu(for event: NSEvent) -> Bool {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let menu = menuProvider?(row) else { return false }
        let entries = MenuEntry.entries(from: menu)
        guard !entries.isEmpty else { return false }
        // The presenter returns at once (a native menu blocked here until
        // it closed). Hover stood still while the menu was up; when it
        // closes, the pointer may be anywhere, so hover is read again.
        MenuPresenter.show(entries) { [weak self] in
            guard let self, let window = self.window else { return }
            self.updateHover(at: window.mouseLocationOutsideOfEventStream)
        }
        return true
    }
}

/// A table cell that hosts the table's SwiftUI row content. Generic over
/// the concrete row type — erasing to `AnyView` defeated SwiftUI's
/// structural diffing inside the row, turning every contentKey change
/// (hover, selection, badge) into a full re-layout instead of a diff.
private final class HostingRowView<Row: View>: NSTableCellView {
    private var hosting: NSHostingView<Row>?

    func set(_ view: Row) {
        if let hosting {
            hosting.rootView = view
            return
        }
        let host = NSHostingView(rootView: view)
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        hosting = host
    }
}
