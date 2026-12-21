// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Houston",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        // Prebuilt libghostty XCFramework + Swift terminal views. Pins the
        // upstream Ghostty commit in its own Ghostty.ref, so a package bump
        // can't silently move to a different Ghostty build. MIT, macOS 13+.
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", from: "1.3.2"),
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
        .executableTarget(
            name: "Houston",
            dependencies: [
                "HoustonSimShim",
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
