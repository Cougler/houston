import AppKit
import GhosttyTerminal
import GhosttyTheme
import SwiftUI

/// The terminal package's link to the app hosting it, plus the shared
/// ghostty controller setup. A pane is a real shell in a libghostty
/// surface (`TerminalPane`); the host decides where its view goes.
@MainActor
public enum TerminalKit {
    /// A click landed in a terminal (ghostty consumes it, so SwiftUI
    /// never sees it).
    public static var onClick: () -> Void = {}
    /// A pane's surface (and its shell) now exists.
    public static var onSurfaceAttached: (TerminalPane) -> Void = { _ in }
    /// A pane was torn down; its id is gone for good.
    public static var onTeardown: (_ paneID: String) -> Void = { _ in }
    /// Shows a pane's right-click menu, for a host that draws its own
    /// menus. The pane is already first responder when this runs. Nil:
    /// the native `NSMenu.popUpContextMenu`.
    public static var presentContextMenu: ((NSMenu, NSEvent, NSView) -> Void)?

    /// A controller for panes: font, cursor and padding in the base
    /// configuration (they hold across themes), colors from `theme`.
    /// `unbinding` drops ghostty's default key bindings for shortcuts the
    /// host's menu owns: ghostty sees key equivalents before the menu bar.
    public static func makeController(
        theme: TerminalTheme = designTheme,
        fontSize: Float = 13,
        unbinding: [String] = []
    ) -> TerminalController {
        var base = TerminalConfiguration()
            .fontSize(fontSize)
            .cursorStyle(.bar)
            .windowPaddingX(24)
            .windowPaddingY(12)
        for trigger in unbinding {
            base = base.custom("keybind", "\(trigger)=unbind")
        }
        return TerminalController(
            configSource: .none, theme: theme, terminalConfiguration: base
        )
    }

    /// The design-matched terminal: #111 over the alabaster ANSI palette in
    /// light, #E8E8E8 over afterglow in dark, each a step darker than the
    /// chrome so the terminal reads as its own recessed surface.
    public static var designTheme: TerminalTheme {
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
    public static func theme(named name: String) -> TerminalTheme {
        guard !name.isEmpty, let def = GhosttyThemeCatalog.theme(named: name) else {
            return designTheme
        }
        return def.toTerminalTheme()
    }
}

/// One pane's terminal in SwiftUI. The pane owns the view, so SwiftUI
/// re-rendering (or this view leaving the screen) never touches the
/// shell; tear the pane down to end it.
public struct TerminalSurfaceView: NSViewRepresentable {
    public let pane: TerminalPane

    public init(pane: TerminalPane) {
        self.pane = pane
    }

    public func makeNSView(context: Context) -> NSView {
        let box = NSView()
        mount(in: box)
        return box
    }

    public func updateNSView(_ box: NSView, context: Context) {
        mount(in: box)
    }

    private func mount(in box: NSView) {
        guard pane.view.superview !== box else { return }
        pane.view.removeFromSuperview()
        pane.view.frame = box.bounds
        pane.view.autoresizingMask = [.width, .height]
        box.addSubview(pane.view)
    }
}
