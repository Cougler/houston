// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Houston",
    platforms: [
        .macOS(.v14)
    ],
    // The three libraries are what another app adds: the chat engine, the
    // chat UI kit on top of it, and the terminal. Houston is their first
    // client.
    products: [
        .executable(name: "Houston", targets: ["Houston"]),
        .library(name: "HoustonChatEngine", targets: ["HoustonChatEngine"]),
        .library(name: "HoustonChatUI", targets: ["HoustonChatUI"]),
        .library(name: "HoustonTerminal", targets: ["HoustonTerminal"]),
    ],
    dependencies: [
        // Prebuilt libghostty XCFramework + Swift terminal views. Pins the
        // upstream Ghostty commit in its own Ghostty.ref, so a package bump
        // can't silently move to a different Ghostty build. MIT, macOS 13+.
        // A REVISION, not a version: an app adding these libraries resolves
        // fresh, the 1.3.2 tag has since moved upstream, and 1.6 drops the
        // `sendText` API TerminalPane is built on. This is 1.3.2 as Houston
        // has always built it.
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", revision: "b146b73a8ba3ed2678a22a9de5feecfcbf298d48"),
    ],
    targets: [
        // The embedded iOS Simulator's one call Swift can't make: a
        // Swift-only SimulatorKit method reached through its dispatch
        // thunk with clang's swiftcall convention.
        .target(
            name: "HoustonSimShim",
            path: "Sources/HoustonSimShim",
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        // The chat engine: agent CLIs (Claude Code, Codex, Gemini, Grok,
        // Pi, local models through Codex) driven as persistent processes,
        // their transcripts parsed into one message model. No UI, no
        // Houston: the host app plugs in through `ChatEngine`.
        .target(
            name: "HoustonChatEngine",
            path: "Sources/HoustonChatEngine"
        ),
        // The chat UI kit: message rendering (markdown, code, tool cards,
        // diffs), the live turn, approval / question / plan cards, the
        // theme and icons. Built on HoustonChatEngine.
        .target(
            name: "HoustonChatUI",
            dependencies: ["HoustonChatEngine"],
            path: "Sources/HoustonChatUI",
            resources: [.copy("Resources/icons")]
        ),
        // The terminal: a real shell in a libghostty surface (`TerminalPane`),
        // drag-and-drop, selection and screen reads, and the shared
        // controller/theme setup. `TerminalSurfaceView` hosts one in SwiftUI.
        .target(
            name: "HoustonTerminal",
            dependencies: [
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
                .product(name: "GhosttyKit", package: "libghostty-spm"),
                .product(name: "GhosttyTheme", package: "libghostty-spm"),
            ],
            path: "Sources/HoustonTerminal"
        ),
        .executableTarget(
            name: "Houston",
            dependencies: [
                "HoustonSimShim",
                "HoustonChatEngine",
                "HoustonChatUI",
                "HoustonTerminal",
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
                // The C API itself, for `ghostty_surface_read_text`
                // (HoustonTerminalView.screenText).
                .product(name: "GhosttyKit", package: "libghostty-spm"),
                .product(name: "GhosttyTheme", package: "libghostty-spm"),
            ],
            path: "Sources/Houston",
            resources: [
                .copy("Resources/icons"),
                .copy("Resources/skills"),
                .copy("Resources/inspect.js"),
                .copy("Resources/android"),
            ]
        )
    ]
)
