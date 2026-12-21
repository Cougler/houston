import HoustonChatUI
import HoustonChatEngine
import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// `.regular` (was `.accessory`): Houston now has a real desktop window, which
// needs a Dock presence, normal key-window activation, and — most importantly
// for the embedded terminal — a main menu, since ⌘C/⌘V inside the terminal are
// dispatched through the Edit menu. The menubar status item is unaffected.
app.setActivationPolicy(.regular)
// System / Light / Dark, from settings (nil follows the system). All chrome
// colors are dynamic (`Theme`), so the override restyles everything.
app.appearance = HoustonSettings.read().nsAppearance
// The chat engine's hooks into Houston, before any chat or self-test.
MainActor.assumeIsolated { HoustonChatSetup.install() }
// Headless editor checks (see `DocumentSelfTest`) — exits without a window.
if ProcessInfo.processInfo.environment["HOUSTON_DOC_SELFTEST"] == "1" {
    exit(DocumentSelfTest.run())
}
// Chat scroll cost benchmark (see `ScrollBench`).
if let path = ProcessInfo.processInfo.environment["HOUSTON_SCROLL_BENCH"] {
    exit(MainActor.assumeIsolated { ScrollBench.run(path: path) })
}
// Headless chat-renderer checks (see `ChatRenderSelfTest`).
if ProcessInfo.processInfo.environment["HOUSTON_CHAT_SELFTEST"] == "1" {
    exit(ChatRenderSelfTest.run())
}
// Simulator embed check (see `SimulatorSelfTest`): needs Xcode; with a
// booted iOS simulator it also connects a live screen.
if ProcessInfo.processInfo.environment["HOUSTON_SIM_SELFTEST"] == "1" {
    exit(MainActor.assumeIsolated { SimulatorSelfTest.run() })
}
MainMenu.install(into: app)
app.run()
