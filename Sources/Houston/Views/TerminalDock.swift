import AppKit
import WebKit

/// The terminal dock — Trellis (github.com/DanFessler/trellis), for real.
///
/// Trellis is a DOM library and a ghostty surface is a Metal view, so the
/// dock is two layers: a transparent `DockWebView` laid over the terminal
/// area draws Trellis's panels, tab bars, dividers and drag previews, and
/// every view's content is an empty hole with a native terminal sitting
/// UNDER it. The web side (`web/dock/main.js`, built into
/// `Resources/dock`) reports each hole's rect; `TerminalSessionManager`
/// frames the pane's `DockSlotView` to match.
///
/// Trellis owns the LAYOUT, Houston owns the PANES — a Trellis view id is
/// a pane's UUID, and one page hosts a workspace per sidebar terminal.
/// A terminal with a single pane never touches any of this: its slot
/// fills the root and no chrome shows.

// MARK: - Native containers

/// One sidebar terminal's mountable root. Flipped, so slot frames are the
/// web layer's CSS rects verbatim; clips, because a maximized panel pushes
/// its neighbours off-screen.
final class DockRootView: NSView {
    /// Uptime of the last size change — layout reports landing right
    /// after one are a window/sidebar resize, and resize terminals live.
    private(set) var lastResize: TimeInterval = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DockRootView is never decoded") }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { lastResize = ProcessInfo.processInfo.systemUptime }
    }
}

/// One pane's place in the dock: a clipping frame its terminal view sits in.
///
/// Filling (a lone pane), the terminal tracks the slot. Placed, the slot
/// follows its hole every frame while the terminal keeps its own size,
/// anchored top-left — so a layout animation or a tab drag moves and crops
/// the terminal instead of re-gridding the shell sixty times a second.
final class DockSlotView: NSView {
    private let terminal: NSView

    private(set) var fills = true
    /// False until a placed slot has sized its terminal once.
    private(set) var hasPlacedSize = false

    override var isFlipped: Bool { true }

    init(terminal: NSView) {
        self.terminal = terminal
        super.init(frame: terminal.frame)
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizesSubviews = false
        terminal.translatesAutoresizingMaskIntoConstraints = true
        terminal.autoresizingMask = []
        terminal.frame = bounds
        addSubview(terminal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DockSlotView is never decoded") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fills, terminal.frame != bounds { terminal.frame = bounds }
    }

    var terminalSize: NSSize { terminal.frame.size }

    /// The lone-pane state: edge to edge in `bounds`, tracking its size.
    func fill(_ bounds: NSRect) {
        fills = true
        hasPlacedSize = false
        if autoresizingMask != [.width, .height] { autoresizingMask = [.width, .height] }
        if frame != bounds { frame = bounds }
        if terminal.frame != self.bounds { terminal.frame = self.bounds }
        layer?.cornerRadius = 0
    }

    /// Under a dock hole. Only the slot moves; see `setTerminalSize`.
    func place(_ rect: NSRect) {
        fills = false
        if !autoresizingMask.isEmpty { autoresizingMask = [] }
        if frame != rect { frame = rect }
        // The panel's bottom corners; the tab bar squares off the top.
        layer?.cornerRadius = Theme.Dock.radius
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    func setTerminalSize(_ size: NSSize) {
        hasPlacedSize = true
        let target = NSRect(origin: .zero, size: size)
        if terminal.frame != target { terminal.frame = target }
    }
}

// MARK: - Web layer

/// The transparent web view carrying Trellis's chrome.
///
/// It sits ABOVE the terminals (drop previews and drag cards must draw
/// over them), so it gives the pointer back wherever a terminal shows:
/// `hitTest` returns nil there and the click, scroll or drop lands on the
/// ghostty view underneath. It never takes the keyboard — pressing a tab
/// or a divider must not pull typing out of the shell.
final class DockWebView: WKWebView {
    /// Whether a point (top-left origin, this view's coordinates) belongs
    /// to a terminal rather than to the chrome.
    var passesThrough: ((NSPoint) -> Bool)?
    var onAppearanceChange: (() -> Void)?

    private var wasThrough = false

    override var acceptsFirstResponder: Bool { false }
    override func becomeFirstResponder() -> Bool { false }

    private func isThrough(_ local: NSPoint) -> Bool {
        let point = isFlipped ? local : NSPoint(x: local.x, y: bounds.height - local.y)
        return passesThrough?(point) ?? false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        if isThrough(local) { return nil }
        return super.hitTest(point)
    }

    /// Tracking areas ignore `hitTest`, so the page would keep hovering
    /// (and setting the cursor) while the pointer is over a terminal. The
    /// first move in forwards — it clears the chrome's hover state — and
    /// the rest are dropped.
    override func mouseMoved(with event: NSEvent) {
        let through = isThrough(convert(event.locationInWindow, from: nil))
        if through, wasThrough { return }
        wasThrough = through
        super.mouseMoved(with: event)
    }

    /// No WebKit context menu (Reload, Inspect Element) on the chrome.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

// MARK: - Bridge

/// Where the web layer says a pane goes.
struct DockPlacement {
    /// The hole, in the root's (flipped) coordinates.
    var rect: NSRect
    /// The size Trellis lays the content out at — the terminal's size.
    /// Differs from `rect.size` only mid-zoom.
    var size: NSSize
    var visible: Bool
    /// In the user's hand: the web layer draws the card, the pane hides.
    var lifted: Bool
}

/// A terminal's dock layout as a map: every panel in WORLD units (the
/// whole layout is the unit square, whatever is zoomed) plus the camera —
/// the part of that world on screen. Drawn by `DockMapView`.
struct DockMap: Equatable {
    struct Panel: Equatable, Identifiable {
        /// Trellis's panel id.
        var id: String
        var rect: CGRect
        var panes: [UUID]
        /// The pane showing in the panel, and its tab title.
        var selected: UUID?
        var title: String
    }

    /// The dock's on-screen size — the map keeps its proportions.
    var size: CGSize
    var camera: CGRect
    /// Zoomed into part of the layout (a maximized panel or group).
    var framed: Bool
    var focused: UUID?
    var panels: [Panel]
}

/// The maps, published apart from `TerminalSessionManager`: the camera
/// moves every frame of a zoom, and only the Map module should re-render
/// for it.
@MainActor
final class DockMapStore: ObservableObject {
    @Published fileprivate(set) var maps: [UUID: DockMap] = [:]

    func set(_ map: DockMap?, for tab: UUID) {
        if maps[tab] != map { maps[tab] = map }
    }
}

struct DockMenuEntry {
    var key: String?
    var label = ""
    var disabled = false
    var checked = false
    var items: [DockMenuEntry] = []
    var separator = false
}

enum DockEvent {
    case layout(tab: UUID, dragging: Bool, resizing: Bool, placements: [UUID: DockPlacement])
    /// The user closed a tab from Trellis's chrome.
    case closed(pane: UUID)
    /// Trellis's focused view — the pane that should hold the keyboard.
    /// `epoch` is the last native focus change the page had seen.
    case focus(tab: UUID, pane: UUID, epoch: Int)
    case newTab(pane: UUID)
    case split(pane: UUID, vertical: Bool)
    case menu(token: String, at: NSPoint, alignEnd: Bool, entries: [DockMenuEntry])
    case map(tab: UUID, DockMap)
}

/// Owns the dock's web view and speaks its protocol: calls into
/// `window.HoustonDock`, and `dock` script messages decoded to
/// `DockEvent`s. Calls made before the page loads queue in order.
@MainActor
final class TerminalDock: NSObject {
    let webView: DockWebView
    var onEvent: ((DockEvent) -> Void)?

    private var isReady = false
    private var pending: [String] = []
    private static let handlerName = "dock"
    /// `HOUSTON_DOCK_LOG=1` traces the bridge to the log.
    static let logs = ProcessInfo.processInfo.environment["HOUSTON_DOCK_LOG"] != nil

    private static var pageURL: URL? {
        guard let url = Bundle.module.resourceURL?
            .appendingPathComponent("dock/dock.html"),
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    override init() {
        let web = DockWebView(frame: .zero, configuration: WKWebViewConfiguration())
        // Transparent page — same long-stable key `LiquidThinkingView`
        // uses; the terminals show through everything the chrome doesn't
        // paint.
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.allowsMagnification = false
        // Safari's Develop menu can attach — the only way to debug the
        // chrome in situ.
        web.isInspectable = true
        webView = web
        super.init()
        web.configuration.userContentController.add(self, name: Self.handlerName)
        // A web view is a file-drop target by default and sits above the
        // terminals: left registered it would swallow the drops that
        // insert paths at the prompt (and navigate itself to the file).
        web.unregisterDraggedTypes()
    }

    /// Loads the chrome. False when it isn't in the bundle
    /// (`scripts/build-dock.sh` was never run).
    func load() -> Bool {
        guard let url = Self.pageURL else { return false }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return true
    }

    /// Calls `HoustonDock.<function>(…arguments)`. Arguments are JSON
    /// values; nil becomes null.
    func call(_ function: String, _ arguments: Any?...) {
        let values = arguments.map { $0 ?? NSNull() }
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let json = String(data: data, encoding: .utf8) else { return }
        let script = "HoustonDock.\(function).apply(null, \(json))"
        if Self.logs { NSLog("Houston dock → %@", script) }
        if isReady {
            webView.evaluateJavaScript(script, completionHandler: nil)
        } else {
            pending.append(script)
        }
    }
}

extension TerminalDock: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        if Self.logs, type != "layout", type != "map" { NSLog("Houston dock ← %@", "\(body)") }

        if type == "error" {
            // A script error in the chrome — always logged: a dead page
            // means panes that never get placed.
            NSLog("Houston: dock script error: %@", body["message"] as? String ?? "?")
            return
        }
        if type == "ready" {
            isReady = true
            let queued = pending
            pending = []
            for script in queued {
                webView.evaluateJavaScript(script, completionHandler: nil)
            }
            return
        }
        guard let event = Self.decode(type, body) else { return }
        if Self.logs, case let .layout(_, dragging, resizing, placements) = event {
            let rects = placements
                .sorted { $0.key.uuidString < $1.key.uuidString }
                .map { id, p in
                    "\(id.uuidString.prefix(4)) \(NSStringFromRect(p.rect))"
                        + (p.visible ? "" : " hidden") + (p.lifted ? " lifted" : "")
                }
            NSLog(
                "Houston dock ← layout%@%@ %@",
                dragging ? " dragging" : "", resizing ? " resizing" : "",
                rects.joined(separator: " | ")
            )
        }
        onEvent?(event)
    }

    private static func uuid(_ value: Any?) -> UUID? {
        (value as? String).flatMap(UUID.init(uuidString:))
    }

    private static func number(_ value: Any?) -> CGFloat {
        CGFloat((value as? NSNumber)?.doubleValue ?? 0)
    }

    private static func decode(_ type: String, _ body: [String: Any]) -> DockEvent? {
        switch type {
        case "layout":
            guard let tab = uuid(body["tab"]),
                  let views = body["views"] as? [[String: Any]] else { return nil }
            var placements: [UUID: DockPlacement] = [:]
            for view in views {
                guard let id = uuid(view["id"]) else { continue }
                // Whole points: a fractional frame rasterizes the terminal
                // off the pixel grid. Edges round, so neighbours still meet.
                let minX = number(view["x"]).rounded()
                let minY = number(view["y"]).rounded()
                let maxX = (number(view["x"]) + number(view["w"])).rounded()
                let maxY = (number(view["y"]) + number(view["h"])).rounded()
                let rect = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                // Unscaled (everything but a zoom in flight), the content
                // IS the hole — take the rect's own rounding so the
                // terminal never sits a point wider than its slot.
                var size = NSSize(
                    width: number(view["cw"]).rounded(),
                    height: number(view["ch"]).rounded()
                )
                if abs(size.width - rect.width) <= 1, abs(size.height - rect.height) <= 1 {
                    size = rect.size
                }
                placements[id] = DockPlacement(
                    rect: rect,
                    size: size,
                    visible: view["visible"] as? Bool ?? false,
                    lifted: view["lifted"] as? Bool ?? false
                )
            }
            return .layout(
                tab: tab,
                dragging: body["dragging"] as? Bool ?? false,
                resizing: body["resizing"] as? Bool ?? false,
                placements: placements
            )
        case "closed":
            return uuid(body["id"]).map { .closed(pane: $0) }
        case "focus":
            guard let tab = uuid(body["tab"]), let pane = uuid(body["id"]) else { return nil }
            return .focus(tab: tab, pane: pane, epoch: (body["epoch"] as? NSNumber)?.intValue ?? 0)
        case "newTab":
            return uuid(body["id"]).map { .newTab(pane: $0) }
        case "split":
            return uuid(body["id"]).map {
                .split(pane: $0, vertical: body["edge"] as? String != "bottom")
            }
        case "map":
            guard let tab = uuid(body["tab"]),
                  let camera = body["camera"] as? [String: Any],
                  let panels = body["panels"] as? [[String: Any]] else { return nil }
            func rect(_ raw: [String: Any]) -> CGRect {
                CGRect(
                    x: number(raw["x"]), y: number(raw["y"]),
                    width: number(raw["w"]), height: number(raw["h"])
                )
            }
            return .map(tab: tab, DockMap(
                size: CGSize(width: number(body["width"]), height: number(body["height"])),
                camera: rect(camera),
                framed: body["framed"] as? Bool ?? false,
                focused: uuid(body["focused"]),
                panels: panels.compactMap { raw in
                    guard let id = raw["id"] as? String else { return nil }
                    return DockMap.Panel(
                        id: id,
                        rect: rect(raw),
                        panes: (raw["views"] as? [String] ?? []).compactMap(UUID.init(uuidString:)),
                        selected: uuid(raw["selected"]),
                        title: raw["title"] as? String ?? ""
                    )
                }
            ))
        case "menu":
            guard let token = body["token"] as? String,
                  let entries = body["entries"] as? [[String: Any]] else { return nil }
            return .menu(
                token: token,
                at: NSPoint(x: number(body["x"]), y: number(body["y"])),
                alignEnd: body["align"] as? String == "end",
                entries: entries.map(menuEntry)
            )
        default:
            return nil
        }
    }

    private static func menuEntry(_ raw: [String: Any]) -> DockMenuEntry {
        if raw["separator"] as? Bool == true { return DockMenuEntry(separator: true) }
        return DockMenuEntry(
            key: raw["key"] as? String,
            label: raw["label"] as? String ?? "",
            disabled: raw["disabled"] as? Bool ?? false,
            checked: raw["checked"] as? Bool ?? false,
            items: (raw["items"] as? [[String: Any]] ?? []).map(menuEntry)
        )
    }
}
