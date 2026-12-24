import AppKit
import SwiftUI

// Houston's menu: the Super DS menu (`~/Apps/Super DS/src/styles/
// elements.css`, "Menu (dropdown + context)") drawn by Houston, because a
// native NSMenu can't be restyled. One presenter draws every menu in the
// app: dropdowns (`DropdownMenu`), right-click menus
// (`.dropdownContextMenu`), and any `NSMenu` built elsewhere
// (`MenuPresenter.popUp`). The app's menu BAR stays native.
//
// The numbers are the CSS's: surface min 192 wide, max 360 tall, 4 padding,
// 1 border, radius lg, md shadow, popover fill; items 6 / 8 padding (32
// tall), 8 gap, radius 6, 14 / 20 type, 16pt muted icons, `accent` under
// the pointer; option items start 32 in with the indicator at 8; separator
// 1pt with 4 above and below, bleeding to the edges; group label 12 / 500
// on a 16 line; shortcut 12 with 0.1em tracking; a submenu overlaps its
// parent by 4 and lines its first row up with its trigger; 8 between a
// trigger and its menu; opens with a fade and a 0.96 scale in 150ms, closes
// at once.

// MARK: - Model

/// One row of a menu: an item, an option item (check or radio), a
/// separator, a group label, or an item that opens a submenu.
public struct MenuEntry: Identifiable {
    public enum Mark: Equatable {
        case none
        /// A checkbox item: a check while on.
        case check(Bool)
        /// One of a group of exclusive choices: a dot while selected.
        case radio(Bool)
    }

    public enum Icon {
        /// A vendored Lucide icon, by name.
        case lucide(String)
        /// Any image (an NSMenu item's); drawn as a template.
        case image(NSImage)
    }

    enum Kind { case item, separator, label }

    public let id = UUID()
    var kind: Kind
    public var title: String
    public var subtitle: String?
    public var icon: Icon?
    public var mark: Mark = .none
    public var shortcut: String?
    public var enabled = true
    public var destructive = false
    var children: (@MainActor () -> [MenuEntry])?
    var action: (@MainActor () -> Void)?

    var isSubmenu: Bool { children != nil }
    var selectable: Bool { kind == .item && enabled }

    /// A plain item.
    public static func item(
        _ title: String, subtitle: String? = nil, icon: String? = nil,
        shortcut: String? = nil, enabled: Bool = true, destructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> MenuEntry {
        var entry = MenuEntry(kind: .item, title: title)
        entry.subtitle = subtitle
        entry.icon = icon.map { .lucide($0) }
        entry.shortcut = shortcut
        entry.enabled = enabled
        entry.destructive = destructive
        entry.action = action
        return entry
    }

    /// A checkbox item: shows a check while `isOn`. The action flips the
    /// app's own state; the menu closes on a pick.
    public static func check(
        _ title: String, subtitle: String? = nil, isOn: Bool, icon: String? = nil,
        enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> MenuEntry {
        var entry = item(title, subtitle: subtitle, icon: icon, enabled: enabled, action: action)
        entry.mark = .check(isOn)
        return entry
    }

    /// One of a group of exclusive choices: shows a dot while `selected`.
    public static func radio(
        _ title: String, subtitle: String? = nil, selected: Bool, icon: String? = nil,
        enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> MenuEntry {
        var entry = item(title, subtitle: subtitle, icon: icon, enabled: enabled, action: action)
        entry.mark = .radio(selected)
        return entry
    }

    public static var separator: MenuEntry { MenuEntry(kind: .separator, title: "") }

    /// A group label (12 / 500, muted). Not selectable.
    public static func label(_ title: String) -> MenuEntry {
        MenuEntry(kind: .label, title: title)
    }

    /// An item that opens a submenu beside it. The children are built when
    /// it opens.
    public static func submenu(
        _ title: String, icon: String? = nil, enabled: Bool = true,
        @MenuBuilder _ children: @escaping @MainActor () -> [MenuEntry]
    ) -> MenuEntry {
        var entry = MenuEntry(kind: .item, title: title)
        entry.icon = icon.map { .lucide($0) }
        entry.enabled = enabled
        entry.children = children
        return entry
    }

    /// No leading, trailing or doubled separators (conditionals leave
    /// them behind), and no label with nothing under it.
    static func tidied(_ entries: [MenuEntry]) -> [MenuEntry] {
        var out: [MenuEntry] = []
        for entry in entries {
            if entry.kind == .separator {
                if out.isEmpty || out.last?.kind == .separator { continue }
                if out.last?.kind == .label { out.removeLast() }
                if out.isEmpty || out.last?.kind == .separator { continue }
            }
            out.append(entry)
        }
        while let last = out.last, last.kind != .item { out.removeLast() }
        return out
    }
}

/// Rows written one under another with a leading dot. Swift reads
///
///     .item("A") { }
///     .separator
///     .item("B") { }
///
/// as ONE expression (`.item("A") { }.separator.item("B") { }`), so every
/// row maker also exists as a method on what the row before it produced,
/// and the chain collects the rows in order. Nobody names this type: it is
/// what a `@MenuBuilder` closure sees. One trap is left: a leading-dot row
/// straight after a `let x = …` chains onto the `let`'s value. Write that
/// row in full (`MenuEntry.item(…)`).
public struct MenuChain: MenuRows {
    public var menuEntries: [MenuEntry]

    public static func item(
        _ title: String, subtitle: String? = nil, icon: String? = nil,
        shortcut: String? = nil, enabled: Bool = true, destructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> MenuChain {
        MenuChain(menuEntries: [.item(
            title, subtitle: subtitle, icon: icon, shortcut: shortcut,
            enabled: enabled, destructive: destructive, action: action
        )])
    }

    public static func check(
        _ title: String, subtitle: String? = nil, isOn: Bool, icon: String? = nil,
        enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> MenuChain {
        MenuChain(menuEntries: [.check(
            title, subtitle: subtitle, isOn: isOn, icon: icon, enabled: enabled, action: action
        )])
    }

    public static func radio(
        _ title: String, subtitle: String? = nil, selected: Bool, icon: String? = nil,
        enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> MenuChain {
        MenuChain(menuEntries: [.radio(
            title, subtitle: subtitle, selected: selected, icon: icon, enabled: enabled, action: action
        )])
    }

    public static var separator: MenuChain { MenuChain(menuEntries: [.separator]) }

    public static func label(_ title: String) -> MenuChain {
        MenuChain(menuEntries: [.label(title)])
    }

    public static func submenu(
        _ title: String, icon: String? = nil, enabled: Bool = true,
        @MenuBuilder _ children: @escaping @MainActor () -> [MenuEntry]
    ) -> MenuChain {
        MenuChain(menuEntries: [.submenu(title, icon: icon, enabled: enabled, children)])
    }
}

/// Anything a following leading-dot row can hang off: one entry, a list
/// of them, or a chain.
public protocol MenuRows {
    var menuEntries: [MenuEntry] { get }
}

extension MenuEntry: MenuRows {
    public var menuEntries: [MenuEntry] { [self] }
}

extension Array: MenuRows where Element == MenuEntry {
    public var menuEntries: [MenuEntry] { self }
}

extension MenuRows {
    private func adding(_ entry: MenuEntry) -> MenuChain {
        MenuChain(menuEntries: menuEntries + [entry])
    }

    public func item(
        _ title: String, subtitle: String? = nil, icon: String? = nil,
        shortcut: String? = nil, enabled: Bool = true, destructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> MenuChain {
        adding(.item(
            title, subtitle: subtitle, icon: icon, shortcut: shortcut,
            enabled: enabled, destructive: destructive, action: action
        ))
    }

    public func check(
        _ title: String, subtitle: String? = nil, isOn: Bool, icon: String? = nil,
        enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> MenuChain {
        adding(.check(
            title, subtitle: subtitle, isOn: isOn, icon: icon, enabled: enabled, action: action
        ))
    }

    public func radio(
        _ title: String, subtitle: String? = nil, selected: Bool, icon: String? = nil,
        enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> MenuChain {
        adding(.radio(
            title, subtitle: subtitle, selected: selected, icon: icon, enabled: enabled, action: action
        ))
    }

    public var separator: MenuChain { adding(.separator) }

    public func label(_ title: String) -> MenuChain { adding(.label(title)) }

    public func submenu(
        _ title: String, icon: String? = nil, enabled: Bool = true,
        @MenuBuilder _ children: @escaping @MainActor () -> [MenuEntry]
    ) -> MenuChain {
        adding(.submenu(title, icon: icon, enabled: enabled, children))
    }
}

/// Builds a menu's rows: `if`, `if let`, `switch` and `for` work, and an
/// array of entries splices in.
@resultBuilder
public enum MenuBuilder {
    public static func buildExpression(_ entry: MenuEntry) -> [MenuEntry] { [entry] }
    public static func buildExpression(_ entries: [MenuEntry]) -> [MenuEntry] { entries }
    /// Rows chained by their leading dots (see `MenuChain`). Disfavored so
    /// a lone `.item(…)` resolves to the plain entry, not ambiguously.
    @_disfavoredOverload
    public static func buildExpression(_ chain: MenuChain) -> [MenuEntry] { chain.menuEntries }
    public static func buildBlock(_ parts: [MenuEntry]...) -> [MenuEntry] { parts.flatMap { $0 } }
    public static func buildOptional(_ part: [MenuEntry]?) -> [MenuEntry] { part ?? [] }
    public static func buildEither(first: [MenuEntry]) -> [MenuEntry] { first }
    public static func buildEither(second: [MenuEntry]) -> [MenuEntry] { second }
    public static func buildArray(_ parts: [[MenuEntry]]) -> [MenuEntry] { parts.flatMap { $0 } }
    public static func buildLimitedAvailability(_ part: [MenuEntry]) -> [MenuEntry] { part }
}

// MARK: - NSMenu adapter

extension MenuEntry {
    /// An `NSMenu` as entries: titles, subtitles, images, on-states (as
    /// checks), key equivalents, section headers, separators and submenus
    /// carry over; a pick sends the item's own action to its target.
    /// Items with a custom `view` show their title only.
    @MainActor
    public static func entries(from menu: NSMenu) -> [MenuEntry] {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu.items.compactMap { item -> MenuEntry? in
            if item.isHidden { return nil }
            if item.isSeparatorItem { return .separator }
            if #available(macOS 14.0, *), item.isSectionHeader { return .label(item.title) }
            var entry = MenuEntry(kind: .item, title: item.title)
            if #available(macOS 14.4, *) { entry.subtitle = item.subtitle }
            entry.icon = item.image.map { .image($0) }
            if item.state != .off { entry.mark = .check(true) }
            entry.shortcut = shortcutText(item)
            if let submenu = item.submenu {
                entry.enabled = item.isEnabled
                entry.children = { entries(from: submenu) }
            } else {
                entry.enabled = item.isEnabled && item.action != nil
                entry.action = {
                    guard let action = item.action else { return }
                    NSApp.sendAction(action, to: item.target, from: item)
                }
            }
            return entry
        }
    }

    @MainActor
    private static func shortcutText(_ item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return nil }
        let flags = item.keyEquivalentModifierMask
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) || (key != key.lowercased()) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let named: [String: String] = [
            "\r": "↩", "\u{1B}": "⎋", "\u{7F}": "⌫", "\u{08}": "⌫", "\t": "⇥", " ": "Space",
        ]
        return text + (named[key] ?? key.uppercased())
    }
}

// MARK: - Presenter

/// Opens and closes Houston's menus. One menu (with its submenus) is open
/// at a time.
@MainActor
public enum MenuPresenter {
    public enum Align { case leading, trailing }

    /// Whether a menu is on screen. Hover code under a menu can read this
    /// to stand down while it is.
    public static var isOpen: Bool { MenuSession.current != nil }

    /// A context menu: its top-left corner at `point` (screen
    /// coordinates), or at the pointer.
    public static func show(
        _ entries: [MenuEntry], at point: NSPoint? = nil, minWidth: CGFloat? = nil,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        open(entries, placement: .point(point ?? NSEvent.mouseLocation), minWidth: minWidth, onClose: onClose)
    }

    /// A dropdown: 8 under `anchor` (a screen rect), leading or trailing
    /// edges lined up; above it when there is no room below. `maxHeight`
    /// replaces the spec's 360 for a menu that must show every row
    /// (`.infinity`: as tall as the screen allows).
    public static func show(
        _ entries: [MenuEntry], below anchor: NSRect, align: Align = .leading,
        minWidth: CGFloat? = nil, maxHeight: CGFloat? = nil,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        open(
            entries, placement: .anchor(anchor, align), minWidth: minWidth,
            maxHeight: maxHeight, onClose: onClose
        )
    }

    /// Stands in for `NSMenu.popUp(positioning: nil, at:in:)`: the menu's
    /// top-left at `point` in `view`'s coordinates (screen coordinates
    /// without a view). Returns at once; the menu's actions fire later.
    public static func popUp(_ menu: NSMenu, at point: NSPoint, in view: NSView?) {
        var screenPoint = point
        if let view, let window = view.window {
            screenPoint = window.convertPoint(toScreen: view.convert(point, to: nil))
        }
        show(MenuEntry.entries(from: menu), at: screenPoint)
    }

    /// Stands in for `NSMenu.popUpContextMenu(_:with:for:)`: at the
    /// pointer.
    public static func popUpContextMenu(_ menu: NSMenu) {
        show(MenuEntry.entries(from: menu))
    }

    public static func dismiss() {
        MenuSession.current?.close()
    }

    private static func open(
        _ entries: [MenuEntry], placement: MenuSession.Placement, minWidth: CGFloat?,
        maxHeight: CGFloat? = nil, onClose: (@MainActor () -> Void)?
    ) {
        MenuSession.current?.close()
        let tidy = MenuEntry.tidied(entries)
        guard !tidy.isEmpty else {
            onClose?()
            return
        }
        let session = MenuSession(onClose: onClose)
        MenuSession.current = session
        session.start(tidy, placement: placement, minWidth: minWidth, maxHeight: maxHeight)
    }
}

// MARK: - Layout

/// The CSS's numbers, in one place.
enum MenuMetrics {
    static let minWidth: CGFloat = 192
    static let maxWidth: CGFloat = 420
    static let maxHeight: CGFloat = 360
    /// Border (1) + padding (4): where rows start inside the surface.
    static let inset: CGFloat = 5
    static let itemHeight: CGFloat = 32
    static let subtitleHeight: CGFloat = 16
    static let labelHeight: CGFloat = 28
    static let separatorHeight: CGFloat = 9
    /// Trigger to menu.
    static let gutter: CGFloat = 8
    /// A submenu over its parent's edge.
    static let submenuOverlap: CGFloat = 4
    /// Clear room round the surface inside its window, for the shadow.
    static let shadowMargin: CGFloat = 20
    static let screenMargin: CGFloat = 8
    /// How long the pointer may rest between a submenu's trigger and the
    /// submenu before it closes.
    static let submenuGrace: TimeInterval = 0.3
    static let submenuOpenDelay: TimeInterval = 0.1

    static var titleFont: NSFont { NSFont.systemFont(ofSize: 14) }
    static var smallFont: NSFont { NSFont.systemFont(ofSize: 12) }
    static var labelFont: NSFont { NSFont.systemFont(ofSize: 12, weight: .medium) }

    static func height(_ entry: MenuEntry) -> CGFloat {
        switch entry.kind {
        case .separator: separatorHeight
        case .label: labelHeight
        case .item: itemHeight + (entry.subtitle == nil ? 0 : subtitleHeight)
        }
    }

    static func width(_ text: String, _ font: NSFont, tracking: CGFloat = 0) -> CGFloat {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if tracking != 0 { attributes[.kern] = tracking }
        return ceil((text as NSString).size(withAttributes: attributes).width)
    }

    /// The surface's width for these rows.
    static func surfaceWidth(_ entries: [MenuEntry], inset marks: Bool, floor: CGFloat?) -> CGFloat {
        var widest: CGFloat = 0
        for entry in entries {
            var row: CGFloat = 16
            switch entry.kind {
            case .separator:
                continue
            case .label:
                row += width(entry.title, labelFont) + (marks ? 24 : 0)
            case .item:
                if marks { row += 24 }
                if entry.icon != nil { row += 24 }
                var text = width(entry.title, titleFont)
                if let subtitle = entry.subtitle { text = max(text, width(subtitle, smallFont)) }
                row += text
                if let shortcut = entry.shortcut { row += 16 + width(shortcut, smallFont, tracking: 1.2) }
                if entry.isSubmenu { row += 32 }
            }
            widest = max(widest, row)
        }
        let natural = widest + inset * 2
        return min(maxWidth, max(minWidth, floor ?? 0, natural))
    }
}

// MARK: - One open level

@MainActor
final class MenuLevel: ObservableObject {
    let entries: [MenuEntry]
    /// Each row's top, from the first row's top.
    let tops: [CGFloat]
    let contentHeight: CGFloat
    let hasMarks: Bool
    @Published var highlighted: Int?
    /// The row whose submenu is open.
    @Published var openChild: Int?
    @Published var scroll: CGFloat = 0
    @Published var shown = false
    /// The surface, in screen coordinates.
    var frame: NSRect = .zero
    var scaleAnchor: UnitPoint = .topLeading
    var panel: NSPanel?

    init(entries: [MenuEntry]) {
        self.entries = entries
        var y: CGFloat = 0
        var tops: [CGFloat] = []
        for entry in entries {
            tops.append(y)
            y += MenuMetrics.height(entry)
        }
        self.tops = tops
        contentHeight = y
        hasMarks = entries.contains { $0.mark != .none }
    }

    var maxScroll: CGFloat {
        max(0, contentHeight + MenuMetrics.inset * 2 - frame.height)
    }

    /// The row under a screen point, or nil (off the rows, or on a
    /// separator or label).
    func row(at point: NSPoint) -> Int? {
        guard frame.contains(point) else { return nil }
        let y = frame.maxY - point.y - MenuMetrics.inset + scroll
        guard y >= 0, y < contentHeight else { return nil }
        guard let index = tops.lastIndex(where: { $0 <= y }) else { return nil }
        return entries[index].kind == .item ? index : nil
    }

    /// A row's top edge on screen (y grows upward there).
    func screenTop(of index: Int) -> CGFloat {
        frame.maxY - MenuMetrics.inset - tops[index] + scroll
    }

    func reveal(_ index: Int) {
        let top = tops[index]
        let bottom = top + MenuMetrics.height(entries[index])
        let viewport = frame.height - MenuMetrics.inset * 2
        if top < scroll { scroll = top }
        if bottom > scroll + viewport { scroll = min(maxScroll, bottom - viewport) }
    }
}

// MARK: - Session

/// One open menu and its submenus: the windows, and every event while
/// they are up. The menu's windows never take the keyboard: the app's key
/// window keeps its first responder, and a local monitor routes the keys,
/// clicks and scrolls here instead.
@MainActor
final class MenuSession {
    enum Placement {
        case point(NSPoint)
        case anchor(NSRect, MenuPresenter.Align)
    }

    static var current: MenuSession?
    /// Off in the self-test, which moves the pointer with events only.
    static var pollsPointer = true

    private(set) var levels: [MenuLevel] = []
    private let onClose: (@MainActor () -> Void)?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    /// The windows the menu belongs to: the key and main ones, and the one
    /// whose click opened it.
    private var owners: Set<ObjectIdentifier> = []
    private var pollTimer: Timer?
    private var lastPointer = NSPoint(x: -1, y: -1)
    private var pressedInside = false
    private var closed = false
    private var appearance: NSAppearance?
    /// The pointer left a submenu's trigger toward the submenu: where it
    /// left from, while the move is still in the safe triangle.
    private var graceApex: NSPoint?
    private var graceTimer: Timer?
    private var openTimer: Timer?
    private var typed = ""
    private var typedAt = Date.distantPast

    init(onClose: (@MainActor () -> Void)?) {
        self.onClose = onClose
    }

    // MARK: Open / close

    func start(
        _ entries: [MenuEntry], placement: Placement, minWidth: CGFloat?,
        maxHeight: CGFloat? = nil
    ) {
        appearance = (NSApp.keyWindow ?? NSApp.mainWindow)?.effectiveAppearance
            ?? NSApp.effectiveAppearance
        lastPointer = NSEvent.mouseLocation
        owners = Set(
            [NSApp.keyWindow, NSApp.mainWindow, NSApp.currentEvent?.window]
                .compactMap { $0 }.map { ObjectIdentifier($0) }
        )
        let level = MenuLevel(entries: entries)
        place(level, placement, minWidth: minWidth, cap: maxHeight ?? MenuMetrics.maxHeight)
        push(level)
        installMonitors()
    }

    func close() {
        guard !closed else { return }
        closed = true
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        pollTimer?.invalidate()
        graceTimer?.invalidate()
        openTimer?.invalidate()
        // No exit animation, as in the CSS.
        for level in levels { level.panel?.orderOut(nil) }
        levels = []
        if MenuSession.current === self { MenuSession.current = nil }
        onClose?()
    }

    private func push(_ level: MenuLevel) {
        let margin = MenuMetrics.shadowMargin
        // On whole points: a trigger's fractional position would otherwise
        // carry into the panel, which AppKit then resizes to fit.
        level.frame = NSRect(
            x: level.frame.minX.rounded(), y: level.frame.minY.rounded(),
            width: level.frame.width.rounded(.down), height: level.frame.height.rounded(.down)
        )
        let panel = NSPanel(
            contentRect: level.frame.insetBy(dx: -margin, dy: -margin),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = appearance
        // Listed BEFORE it gets its content: a window resized while it is
        // being set up posts didResize, and one that isn't in `levels` reads
        // as somebody else's and closes the whole menu, leaving this panel
        // on screen with nothing driving it.
        level.panel = panel
        levels.append(level)
        let host = NSHostingView(rootView: MenuLevelView(level: level))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = host
        panel.orderFrontRegardless()
        DispatchQueue.main.async { level.shown = true }
    }

    /// Closes every level deeper than `depth`.
    private func pop(to depth: Int) {
        while levels.count > depth + 1 {
            levels.removeLast().panel?.orderOut(nil)
        }
        levels[depth].openChild = nil
        graceApex = nil
        graceTimer?.invalidate()
    }

    // MARK: Placement

    private func screen(for point: NSPoint) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return visible.insetBy(dx: MenuMetrics.screenMargin, dy: MenuMetrics.screenMargin)
    }

    private func place(
        _ level: MenuLevel, _ placement: Placement, minWidth: CGFloat?,
        cap: CGFloat = MenuMetrics.maxHeight
    ) {
        let width = MenuMetrics.surfaceWidth(level.entries, inset: level.hasMarks, floor: minWidth)
        let natural = level.contentHeight + MenuMetrics.inset * 2
        switch placement {
        case .point(let point):
            let bounds = screen(for: point)
            let height = min(natural, cap, bounds.height)
            // Right of and under the point; left of it at the screen's
            // right edge, and slid up at its bottom.
            var x = point.x
            var right = false
            if x + width > bounds.maxX { x = point.x - width; right = true }
            x = max(bounds.minX, min(x, bounds.maxX - width))
            let top = max(bounds.minY + height, min(point.y, bounds.maxY))
            level.frame = NSRect(x: x, y: top - height, width: width, height: height)
            level.scaleAnchor = right ? .topTrailing : .topLeading
        case .anchor(let anchor, let align):
            let bounds = screen(for: NSPoint(x: anchor.midX, y: anchor.midY))
            let below = anchor.minY - MenuMetrics.gutter - bounds.minY
            let above = bounds.maxY - anchor.maxY - MenuMetrics.gutter
            let wanted = min(natural, cap)
            let goesUp = below < wanted && above > below
            let height = min(wanted, max(64, goesUp ? above : below))
            var x = align == .leading ? anchor.minX : anchor.maxX - width
            x = max(bounds.minX, min(x, bounds.maxX - width))
            let y = goesUp
                ? anchor.maxY + MenuMetrics.gutter
                : anchor.minY - MenuMetrics.gutter - height
            level.frame = NSRect(x: x, y: y, width: width, height: height)
            let leading = align == .leading
            level.scaleAnchor = goesUp
                ? (leading ? .bottomLeading : .bottomTrailing)
                : (leading ? .topLeading : .topTrailing)
        }
    }

    private func placeSubmenu(_ child: MenuLevel, under parent: MenuLevel, row: Int) {
        let width = MenuMetrics.surfaceWidth(child.entries, inset: child.hasMarks, floor: nil)
        let bounds = screen(for: NSPoint(x: parent.frame.midX, y: parent.frame.midY))
        let height = min(child.contentHeight + MenuMetrics.inset * 2, MenuMetrics.maxHeight, bounds.height)
        var x = parent.frame.maxX - MenuMetrics.submenuOverlap
        var flipped = false
        if x + width > bounds.maxX {
            x = parent.frame.minX + MenuMetrics.submenuOverlap - width
            flipped = true
        }
        x = max(bounds.minX, x)
        // Its first row level with the trigger row.
        var top = parent.screenTop(of: row) + MenuMetrics.inset
        top = max(bounds.minY + height, min(top, bounds.maxY))
        child.frame = NSRect(x: x, y: top - height, width: width, height: height)
        child.scaleAnchor = flipped ? .topTrailing : .topLeading
    }

    private func openSubmenu(at depth: Int, row: Int, highlightFirst: Bool) {
        guard depth < levels.count else { return }
        let parent = levels[depth]
        guard row < parent.entries.count, let build = parent.entries[row].children,
              parent.entries[row].enabled else { return }
        if parent.openChild == row, levels.count > depth + 1 {
            if highlightFirst { levels[depth + 1].highlighted = firstSelectable(levels[depth + 1]) }
            return
        }
        pop(to: depth)
        let entries = MenuEntry.tidied(build())
        guard !entries.isEmpty else { return }
        let child = MenuLevel(entries: entries)
        placeSubmenu(child, under: parent, row: row)
        parent.openChild = row
        parent.highlighted = row
        if highlightFirst { child.highlighted = firstSelectable(child) }
        push(child)
    }

    // MARK: Events

    private func installMonitors() {
        let mask: NSEvent.EventTypeMask = [
            .keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown,
            .mouseMoved, .leftMouseDragged, .scrollWheel,
        ]
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return swallow ? nil : event
        }) {
            monitors.append(monitor)
        }
        // The pointer, polled too: a window that doesn't take the keyboard
        // isn't promised mouse-moved events.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if MenuSession.pollsPointer { self?.pointerMoved(NSEvent.mouseLocation) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        let center = NotificationCenter.default
        for name in [
            NSApplication.didResignActiveNotification, NSWindow.willMoveNotification,
            NSWindow.didResizeNotification, NSWindow.willCloseNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Only the window the menu belongs to counts (or the app,
                // which posts with no window): a tooltip going away or a
                // hover card resizing must not take the menu with it.
                let window = (note.object as? NSWindow).map { ObjectIdentifier($0) }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let window, !self.owners.contains(window) { return }
                    self.close()
                }
            })
        }
    }

    /// True when the menu took the event.
    private func handle(_ event: NSEvent) -> Bool {
        // Where the pointer was when the event happened, on screen (an
        // event with no window already carries screen coordinates).
        let point = event.type == .keyDown ? lastPointer
            : event.window.map { $0.convertPoint(toScreen: event.locationInWindow) }
                ?? event.locationInWindow
        switch event.type {
        case .mouseMoved, .leftMouseDragged:
            pointerMoved(point)
            return depth(at: point) != nil
        case .leftMouseDown:
            if depth(at: point) != nil {
                pressedInside = true
                return true
            }
            close()
            return true
        case .rightMouseDown, .otherMouseDown:
            if depth(at: point) != nil { return true }
            // A right-click elsewhere closes this menu and goes on to open
            // that place's own.
            close()
            return false
        case .leftMouseUp:
            guard pressedInside else { return false }
            pressedInside = false
            pointerMoved(point, force: true)
            if let depth = depth(at: point), let row = levels[depth].row(at: point) {
                activate(depth: depth, row: row, byKey: false)
            }
            return true
        case .scrollWheel:
            if let depth = depth(at: point) {
                let level = levels[depth]
                if level.maxScroll > 0 {
                    let delta = event.hasPreciseScrollingDeltas
                        ? event.scrollingDeltaY : event.scrollingDeltaY * 12
                    level.scroll = max(0, min(level.maxScroll, level.scroll - delta))
                    pop(to: depth)
                    pointerMoved(point, force: true)
                }
            }
            return true
        case .keyDown:
            return key(event)
        default:
            return false
        }
    }

    /// The deepest level whose surface is under the point.
    private func depth(at point: NSPoint) -> Int? {
        levels.indices.reversed().first { levels[$0].frame.contains(point) }
    }

    // MARK: Pointer

    private func pointerMoved(_ point: NSPoint, force: Bool = false) {
        guard !closed, force || point != lastPointer else { return }
        let previous = lastPointer
        lastPointer = point
        guard let depth = depth(at: point) else {
            // Off the menu: nothing is highlighted, except a trigger whose
            // submenu is open.
            if let last = levels.last, last.openChild == nil { last.highlighted = nil }
            return
        }
        let level = levels[depth]
        let row = level.row(at: point).flatMap { level.entries[$0].enabled ? $0 : nil }
        // Over the parent on the way to an open submenu: inside the safe
        // triangle the submenu stays, for as long as the pointer keeps
        // moving.
        if let open = level.openChild, row != open, depth + 1 < levels.count {
            let child = levels[depth + 1]
            let apex = graceApex ?? previous
            if inTriangle(point, apex: apex, toward: child.frame) {
                graceApex = apex
                graceTimer?.invalidate()
                let timer = Timer(timeInterval: MenuMetrics.submenuGrace, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.graceApex = NSPoint(x: -10_000, y: -10_000)
                        self.pointerMoved(NSEvent.mouseLocation, force: true)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                graceTimer = timer
                return
            }
        }
        graceApex = nil
        graceTimer?.invalidate()
        // The pointer is in this level: deeper ones lose their highlight.
        for deeper in levels.dropFirst(depth + 1) { deeper.highlighted = nil }
        if level.openChild != nil, level.openChild != row { pop(to: depth) }
        level.highlighted = row
        openTimer?.invalidate()
        guard let row, level.entries[row].isSubmenu, level.openChild != row else { return }
        let timer = Timer(timeInterval: MenuMetrics.submenuOpenDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, depth < self.levels.count,
                      self.levels[depth].highlighted == row else { return }
                self.openSubmenu(at: depth, row: row, highlightFirst: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        openTimer = timer
    }

    /// Whether `point` lies in the triangle from `apex` to the near edge
    /// of `target` (grown a little, so a move along its edge counts).
    private func inTriangle(_ point: NSPoint, apex: NSPoint, toward target: NSRect) -> Bool {
        let edgeX = target.midX > apex.x ? target.minX : target.maxX
        let a = NSPoint(x: apex.x + (target.midX > apex.x ? -4 : 4), y: apex.y)
        let b = NSPoint(x: edgeX, y: target.maxY + 8)
        let c = NSPoint(x: edgeX, y: target.minY - 8)
        func side(_ p: NSPoint, _ q: NSPoint, _ r: NSPoint) -> CGFloat {
            (p.x - r.x) * (q.y - r.y) - (q.x - r.x) * (p.y - r.y)
        }
        let d1 = side(point, a, b), d2 = side(point, b, c), d3 = side(point, c, a)
        let negative = d1 < 0 || d2 < 0 || d3 < 0
        let positive = d1 > 0 || d2 > 0 || d3 > 0
        return !(negative && positive)
    }

    // MARK: Activation

    private func activate(depth: Int, row: Int, byKey: Bool) {
        let entry = levels[depth].entries[row]
        guard entry.selectable else { return }
        if entry.isSubmenu {
            openTimer?.invalidate()
            openSubmenu(at: depth, row: row, highlightFirst: byKey)
            return
        }
        let action = entry.action
        close()
        // After the event that picked it has finished: the action may open
        // a dialog, an alert, or another menu.
        DispatchQueue.main.async { action?() }
    }

    // MARK: Keyboard

    private func firstSelectable(_ level: MenuLevel) -> Int? {
        level.entries.firstIndex { $0.selectable }
    }

    private func move(_ level: MenuLevel, by step: Int) {
        let indices = level.entries.indices.filter { level.entries[$0].selectable }
        guard !indices.isEmpty else { return }
        let next: Int
        if let current = level.highlighted, let position = indices.firstIndex(of: current) {
            next = indices[max(0, min(indices.count - 1, position + step))]
        } else {
            next = step > 0 ? indices[0] : indices[indices.count - 1]
        }
        level.highlighted = next
        level.reveal(next)
    }

    private func key(_ event: NSEvent) -> Bool {
        // A command shortcut closes the menu and runs as usual.
        if event.modifierFlags.contains(.command) {
            close()
            return false
        }
        guard let level = levels.last else { return true }
        let depth = levels.count - 1
        switch event.keyCode {
        case 125: move(level, by: 1)                       // ↓
        case 126: move(level, by: -1)                      // ↑
        case 115, 116: move(level, by: -level.entries.count) // Home, Page Up
        case 119, 121: move(level, by: level.entries.count)  // End, Page Down
        case 124:                                          // →
            if let row = level.highlighted, level.entries[row].isSubmenu {
                openSubmenu(at: depth, row: row, highlightFirst: true)
            }
        case 123:                                          // ←
            if depth > 0 { pop(to: depth - 1) }
        case 36, 76, 49:                                   // Return, Enter, Space
            if let row = level.highlighted { activate(depth: depth, row: row, byKey: true) }
        case 53, 48:                                       // Esc, Tab
            close()
        default:
            typeahead(event, in: level)
        }
        return true
    }

    /// Typing jumps to the next item whose title starts with the letters.
    private func typeahead(_ event: NSEvent, in level: MenuLevel) {
        guard let characters = event.charactersIgnoringModifiers?.lowercased(),
              let first = characters.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first) else { return }
        let now = Date()
        typed = now.timeIntervalSince(typedAt) > 0.6 ? characters : typed + characters
        typedAt = now
        let indices = level.entries.indices.filter { level.entries[$0].selectable }
        // One letter repeated steps through its matches.
        let start = (level.highlighted.flatMap { indices.firstIndex(of: $0) } ?? -1)
            + (typed.count == 1 ? 1 : 0)
        let ordered = indices.isEmpty ? [] : (0..<indices.count).map { indices[($0 + max(0, start)) % indices.count] }
        if let match = ordered.first(where: { level.entries[$0].title.lowercased().hasPrefix(typed) }) {
            level.highlighted = match
            level.reveal(match)
        }
    }
}

// MARK: - Views

private struct MenuLevelView: View {
    @ObservedObject var level: MenuLevel

    var body: some View {
        let size = level.frame.size
        VStack(spacing: 0) {
            ForEach(Array(level.entries.enumerated()), id: \.element.id) { index, entry in
                row(index, entry)
            }
        }
        .padding(4)
        .offset(y: -level.scroll)
        .frame(width: size.width - 2, height: size.height - 2, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg - 1, style: .continuous))
        .frame(width: size.width, height: size.height)
        .background(SurfaceShape(fill: Theme.popover, radius: Theme.Radius.lg, elevation: .md))
        .scaleEffect(level.shown ? 1 : 0.96, anchor: level.scaleAnchor)
        .opacity(level.shown ? 1 : 0)
        .animation(Theme.quick, value: level.shown)
        .padding(MenuMetrics.shadowMargin)
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder
    private func row(_ index: Int, _ entry: MenuEntry) -> some View {
        switch entry.kind {
        case .separator:
            // Bleeds to the surface's edges: -4 either side of the padding.
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, 4)
                .padding(.horizontal, -4)
        case .label:
            Text(entry.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.mutedForeground)
                .lineLimit(1)
                .padding(.leading, level.hasMarks ? 32 : 8)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: MenuMetrics.labelHeight)
        case .item:
            MenuItemRow(
                entry: entry,
                highlighted: level.highlighted == index || level.openChild == index,
                inset: level.hasMarks
            )
            .equatable()
        }
    }
}

private struct MenuItemRow: View, Equatable {
    let entry: MenuEntry
    let highlighted: Bool
    /// The menu has option items: every item starts 32 in.
    let inset: Bool
    let entryID: UUID

    init(entry: MenuEntry, highlighted: Bool, inset: Bool) {
        self.entry = entry
        self.highlighted = highlighted
        self.inset = inset
        entryID = entry.id
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.entryID == b.entryID && a.highlighted == b.highlighted && a.inset == b.inset
    }

    /// Destructive text under the pointer: 80% destructive, 20% the
    /// popover's text.
    private var textColor: Color {
        guard entry.destructive else { return Theme.foreground }
        return highlighted ? Theme.destructive.opacity(0.9) : Theme.destructive
    }

    var body: some View {
        HStack(spacing: 8) {
            if inset { mark.frame(width: 16, height: 16) }
            if let icon = entry.icon {
                iconView(icon)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(entry.destructive ? textColor : Theme.mutedForeground)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title)
                    .font(Theme.Fonts.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 20)
                if let subtitle = entry.subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                        .frame(height: MenuMetrics.subtitleHeight)
                }
            }
            Spacer(minLength: 0)
            if let shortcut = entry.shortcut {
                Text(shortcut)
                    .font(.system(size: 12))
                    .tracking(1.2)
                    .foregroundStyle(Theme.mutedForeground)
                    .padding(.leading, 8)
            }
            if entry.isSubmenu {
                LucideIcon("chevron-right", size: 16)
                    .foregroundStyle(Theme.mutedForeground)
                    .padding(.leading, 8)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: MenuMetrics.height(entry))
        .foregroundStyle(textColor)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.item, style: .continuous)
                .fill(highlighted
                    ? (entry.destructive ? Theme.destructive.opacity(0.12) : Theme.accent)
                    : Color.clear)
        )
        .opacity(entry.enabled ? 1 : 0.5)
    }

    @ViewBuilder
    private var mark: some View {
        switch entry.mark {
        case .check(true):
            LucideIcon("check", size: 16)
        case .radio(true):
            Circle().frame(width: 8, height: 8)
        default:
            Color.clear
        }
    }

    @ViewBuilder
    private func iconView(_ icon: MenuEntry.Icon) -> some View {
        switch icon {
        case .lucide(let name):
            LucideIcon(name, size: 16)
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
        }
    }
}

// MARK: - SwiftUI: dropdown

/// A button that opens a menu under itself. Use it where SwiftUI's `Menu`
/// would go; give it the button style the trigger should wear.
///
///     DropdownMenu {
///         .item("Rename", icon: "pencil") { rename() }
///         .separator
///         .item("Delete", icon: "trash", destructive: true) { delete() }
///     } label: {
///         Text("More")
///     }
///     .buttonStyle(.plain)
///
/// The label closure can take the open state, to keep the trigger lit
/// while its menu is up.
public struct DropdownMenu<Label: View>: View {
    private let align: MenuPresenter.Align
    private let minWidth: CGFloat?
    private let maxHeight: CGFloat?
    private let entries: @MainActor () -> [MenuEntry]
    private let label: (Bool) -> Label
    @State private var open = false
    @State private var anchor = MenuAnchorBox()

    public init(
        align: MenuPresenter.Align = .leading, minWidth: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        @MenuBuilder entries: @escaping @MainActor () -> [MenuEntry],
        @ViewBuilder label: @escaping (Bool) -> Label
    ) {
        self.align = align
        self.minWidth = minWidth
        self.maxHeight = maxHeight
        self.entries = entries
        self.label = label
    }

    public init(
        align: MenuPresenter.Align = .leading, minWidth: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        @MenuBuilder entries: @escaping @MainActor () -> [MenuEntry],
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.init(
            align: align, minWidth: minWidth, maxHeight: maxHeight,
            entries: entries, label: { _ in label() }
        )
    }

    public var body: some View {
        Button(action: present) { label(open) }
            .background(MenuAnchor(box: anchor))
    }

    private func present() {
        guard let rect = anchor.screenRect else { return }
        open = true
        MenuPresenter.show(
            entries(), below: rect, align: align, minWidth: minWidth, maxHeight: maxHeight
        ) {
            open = false
        }
    }
}

/// Holds the AppKit view that marks a trigger's place on screen.
@MainActor
final class MenuAnchorBox {
    weak var view: NSView?

    var screenRect: NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

private struct MenuAnchor: NSViewRepresentable {
    let box: MenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        box.view = view
    }

    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - SwiftUI: context menu

extension View {
    /// A right-click (or control-click) menu, in place of `.contextMenu`.
    /// An empty list shows nothing.
    public func dropdownContextMenu(
        @MenuBuilder _ entries: @escaping @MainActor () -> [MenuEntry]
    ) -> some View {
        overlay(ContextMenuCatcher(entries: entries))
    }
}

private struct ContextMenuCatcher: NSViewRepresentable {
    let entries: @MainActor () -> [MenuEntry]

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.entries = entries
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.entries = entries
    }

    /// Sits over the content and is invisible to every event but a
    /// right-click or a control-click: clicks, hover and drags go to what
    /// is underneath.
    final class CatcherView: NSView {
        var entries: (@MainActor () -> [MenuEntry])?

        private static func isContextClick(_ event: NSEvent?) -> Bool {
            guard let event else { return false }
            if event.type == .rightMouseDown { return true }
            return event.type == .leftMouseDown && event.modifierFlags.contains(.control)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            Self.isContextClick(NSApp.currentEvent) ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) {
            if !present() { super.rightMouseDown(with: event) }
        }

        override func mouseDown(with event: NSEvent) {
            if !(Self.isContextClick(event) && present()) { super.mouseDown(with: event) }
        }

        override func menu(for event: NSEvent) -> NSMenu? { nil }

        private func present() -> Bool {
            guard let list = entries?(), !list.isEmpty else { return false }
            MenuPresenter.show(list)
            return true
        }
    }
}

// MARK: - Self-test

/// `HOUSTON_MENU_SELFTEST=1 .build/debug/Houston`: the menu's model,
/// layout arithmetic, NSMenu adapter, keyboard, clicks, and that a
/// `.dropdownContextMenu` takes right-clicks while left clicks still reach
/// the view under it. Events are posted to the app, not typed.
@MainActor
public enum MenuSelfTest {
    private final class Counter { var left = 0; var picked = 0; var sub = 0; var native = 0 }

    private final class NativeTarget: NSObject {
        var fired = 0
        @objc func fire() { fired += 1 }
    }

    public static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) \(detail)") }
        }
        func pump(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true
                ) {
                    NSApp.sendEvent(event)
                }
            }
        }
        func mouse(_ type: NSEvent.EventType, at point: NSPoint, window: NSWindow? = nil, flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                clickCount: type == .mouseMoved ? 0 : 1, pressure: 1
            ) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        func key(_ code: UInt16, _ characters: String = "") {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code
            ) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        MenuSession.pollsPointer = false
        let counter = Counter()

        // Model: conditionals leave stray separators behind.
        let tidy = MenuEntry.tidied([
            .separator, .item("A") {}, .separator, .separator, .label("Empty"), .separator,
            .item("B") {}, .separator,
        ])
        expect("tidy", tidy.map(\.title) == ["A", "", "B"], "\(tidy.map(\.title))")

        // Rows under one another chain into one expression: every shape
        // a call site writes must still come out in order.
        @MenuBuilder func rows(_ flag: Bool) -> [MenuEntry] {
            .item("a") {}
            .separator
            .check("b", isOn: true) {}
            if flag {
                .label("group")
                .radio("c", selected: true) {}
            }
            .separator
            for name in ["x", "y"] { .item(name) {} }
            .submenu("sub") {
                .item("d") {}
                .separator
                .item("e") {}
            }
            [MenuEntry.item("spliced") {}]
            .item("z") {}
        }
        expect("builder keeps rows in order",
               rows(true).map(\.title) == ["a", "", "b", "group", "c", "", "x", "y", "sub", "spliced", "z"],
               "\(rows(true).map(\.title))")
        expect("builder with a false branch", rows(false).map(\.title) == ["a", "", "b", "", "x", "y", "sub", "spliced", "z"])
        expect("submenu rows", rows(true)[8].children?().map(\.title) == ["d", "", "e"])

        // Layout arithmetic.
        let level = MenuLevel(entries: [
            .item("One") {}, .separator, .label("Group"),
            .check("Two", subtitle: "With a line under it", isOn: true) {},
        ])
        expect("row tops", level.tops == [0, 32, 41, 69] && level.contentHeight == 117, "\(level.tops)")
        expect("inset when a menu has option items", level.hasMarks)
        expect("min width", MenuMetrics.surfaceWidth([.item("A") {}], inset: false, floor: nil) == 192)
        level.frame = NSRect(x: 100, y: 100, width: 192, height: 127)
        expect("row under a point", level.row(at: NSPoint(x: 150, y: 227 - 5 - 16)) == 0)
        expect("separator is not a row", level.row(at: NSPoint(x: 150, y: 227 - 5 - 36)) == nil)
        expect("label is not a row", level.row(at: NSPoint(x: 150, y: 227 - 5 - 50)) == nil)
        expect("last row", level.row(at: NSPoint(x: 150, y: 227 - 5 - 100)) == 3)

        // NSMenu adapter.
        let target = NativeTarget()
        let native = NSMenu()
        native.autoenablesItems = false
        let first = NSMenuItem(title: "Copy", action: #selector(NativeTarget.fire), keyEquivalent: "c")
        first.target = target
        first.state = .on
        native.addItem(first)
        native.addItem(.separator())
        let parent = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let inner = NSMenuItem(title: "Inner", action: #selector(NativeTarget.fire), keyEquivalent: "")
        inner.target = target
        sub.addItem(inner)
        parent.submenu = sub
        native.addItem(parent)
        let hidden = NSMenuItem(title: "Hidden", action: nil, keyEquivalent: "")
        hidden.isHidden = true
        native.addItem(hidden)
        let converted = MenuEntry.entries(from: native)
        expect("adapter rows", converted.map(\.title) == ["Copy", "", "More"], "\(converted.map(\.title))")
        expect("adapter check and shortcut", converted[0].mark == .check(true) && converted[0].shortcut == "⌘C",
               "\(String(describing: converted[0].shortcut))")
        expect("adapter submenu", converted[2].isSubmenu && converted[2].children?().map(\.title) == ["Inner"])

        // Keyboard: ↓ ↓ skips the separator, → opens the submenu on its
        // first row, Return picks it.
        MenuPresenter.show(converted, at: NSPoint(x: 300, y: 600))
        pump(0.1)
        expect("menu opens", MenuSession.current?.levels.count == 1)
        key(125); key(125); pump(0.1)
        expect("arrows skip the separator", MenuSession.current?.levels.first?.highlighted == 2,
               "\(String(describing: MenuSession.current?.levels.first?.highlighted))")
        key(124); pump(0.1)
        expect("right opens the submenu", MenuSession.current?.levels.count == 2
               && MenuSession.current?.levels.last?.highlighted == 0)
        key(123); pump(0.1)
        expect("left closes it", MenuSession.current?.levels.count == 1)
        key(124); pump(0.05); key(36); pump(0.15)
        expect("return picks", target.fired == 1 && MenuSession.current == nil, "fired \(target.fired)")

        // Pointer: hover highlights, a click picks, a click outside closes.
        MenuPresenter.show([
            .item("First") { counter.picked += 1 },
            .submenu("Sub") { .item("Deep") { counter.sub += 1 } },
        ], at: NSPoint(x: 300, y: 600))
        pump(0.1)
        if let top = MenuSession.current?.levels.first {
            let subRow = NSPoint(x: top.frame.minX + 30, y: top.screenTop(of: 1) - 16)
            mouse(.mouseMoved, at: subRow); pump(0.3)
            expect("hover opens a submenu", MenuSession.current?.levels.count == 2)
            if let deep = MenuSession.current?.levels.last, MenuSession.current?.levels.count == 2 {
                expect("submenu overlaps its parent by 4", deep.frame.minX == top.frame.maxX - 4,
                       "\(deep.frame.minX) vs \(top.frame.maxX)")
                expect("submenu's first row lines up with its trigger",
                       deep.screenTop(of: 0) == top.screenTop(of: 1))
                let deepRow = NSPoint(x: deep.frame.minX + 30, y: deep.screenTop(of: 0) - 16)
                mouse(.mouseMoved, at: deepRow); pump(0.05)
                mouse(.leftMouseDown, at: deepRow); mouse(.leftMouseUp, at: deepRow); pump(0.15)
                expect("click picks in a submenu", counter.sub == 1 && MenuSession.current == nil)
            }
        } else {
            expect("menu opens at a point", false)
        }
        MenuPresenter.show([.item("First") { counter.picked += 1 }], at: NSPoint(x: 300, y: 600))
        pump(0.1)
        mouse(.leftMouseDown, at: NSPoint(x: 40, y: 40)); mouse(.leftMouseUp, at: NSPoint(x: 40, y: 40)); pump(0.1)
        expect("a click outside closes without picking", MenuSession.current == nil && counter.picked == 0)

        // A submenu under a trigger at fractional coordinates, as a chip in
        // a laid-out window has: its panel must join the session, not end it.
        for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
            MenuPresenter.show([
                .submenu("Models") { .radio("Deep", selected: true) { counter.sub += 1 } },
                .submenu("Permissions") { .check("Ask", subtitle: "Before each step", isOn: true) {} },
            ], below: NSRect(x: 300 + offset, y: 300 + offset, width: 90, height: 24))
            pump(0.1)
            let session = MenuSession.current
            var depths: [Int] = []
            for row in 0...1 {
                guard MenuSession.current === session, let top = session?.levels.first else { break }
                mouse(.mouseMoved, at: NSPoint(x: top.frame.minX + 30, y: top.screenTop(of: row) - 16))
                pump(0.6)
                depths.append(session?.levels.count ?? 0)
            }
            expect("submenus keep the menu open at +\(offset)",
                   depths == [2, 2] && MenuSession.current === session, "\(depths)")
            MenuPresenter.dismiss()
        }

        // Another window resizing or closing (a tooltip, a hover card) is
        // none of the menu's business.
        let other = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 80, height: 40),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        other.isReleasedWhenClosed = false
        other.orderFrontRegardless()
        MenuPresenter.show([.item("First") {}], at: NSPoint(x: 300, y: 600))
        other.setContentSize(NSSize(width: 120, height: 60))
        other.close()
        expect("another window's changes leave the menu open", MenuSession.current?.levels.count == 1)
        MenuPresenter.dismiss()

        // A right-click layer must not eat left clicks.
        func window(_ view: some View) -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(x: 200, y: 200, width: 240, height: 120),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = NSHostingView(rootView: view)
            window.orderFrontRegardless()
            return window
        }
        let plain = window(
            Button { counter.left += 1 } label: { Color.blue.frame(width: 240, height: 120) }
                .buttonStyle(.plain)
        )
        pump(0.3)
        let center = NSPoint(x: 120, y: 60)
        mouse(.leftMouseDown, at: center, window: plain); mouse(.leftMouseUp, at: center, window: plain); pump(0.3)
        let control = counter.left
        plain.orderOut(nil)
        if control != 1 {
            print("skip right-click layer: posted clicks don't drive a SwiftUI button here (\(control))")
        } else {
            counter.left = 0
            let layered = window(
                Button { counter.left += 1 } label: { Color.blue.frame(width: 240, height: 120) }
                    .buttonStyle(.plain)
                    .dropdownContextMenu { .item("Picked") { counter.picked += 1 } }
            )
            pump(0.3)
            mouse(.leftMouseDown, at: center, window: layered); mouse(.leftMouseUp, at: center, window: layered); pump(0.3)
            expect("left click passes the right-click layer", counter.left == 1, "\(counter.left)")
            mouse(.rightMouseDown, at: center, window: layered); mouse(.rightMouseUp, at: center, window: layered); pump(0.3)
            expect("right click opens the menu", MenuSession.current?.levels.first?.entries.first?.title == "Picked")
            MenuPresenter.dismiss()
            mouse(.leftMouseDown, at: center, window: layered, flags: .control)
            mouse(.leftMouseUp, at: center, window: layered, flags: .control); pump(0.3)
            expect("control-click opens the menu", MenuSession.current != nil && counter.left == 1)
            MenuPresenter.dismiss()
            layered.orderOut(nil)
        }

        print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }
}
