import HoustonChatUI
import HoustonChatEngine
import AppKit
import HoustonSimShim

/// One simulator from `simctl list`.
struct SimDeviceInfo: Identifiable, Hashable, Sendable {
    let udid: String
    let name: String
    /// "iOS 27.2"
    let runtime: String
    let state: String
    var id: String { udid }
    var booted: Bool { state == "Booted" }
    var transitioning: Bool { state == "Booting" || state == "Shutting Down" }
}

/// The embedded iOS Simulator (2026-12-16). Xcode's own display view
/// (`SimulatorKit.SimDisplayView`) hosted in Houston's panel: devices
/// come from `simctl`, the screen from the shim (`HoustonSimShim`),
/// which reaches the private frameworks Simulator.app is built on.
/// Nothing here works without a full Xcode; the panel says so.
@MainActor
final class SimulatorStore: ObservableObject {
    static let shared = SimulatorStore()

    @Published private(set) var devices: [SimDeviceInfo] = []
    @Published var selectedUDID: String? {
        didSet { UserDefaults.standard.set(selectedUDID, forKey: Self.selectedKey) }
    }
    /// A boot or shutdown in flight, by udid.
    @Published private(set) var pending: Set<String> = []
    @Published private(set) var problem: String?
    @Published private(set) var loaded = false

    private static let selectedKey = "simulatorDevice"
    private var live: (udid: String, view: NSView)?
    /// A device whose screen failed to connect: not retried on every
    /// render, only after the next boot.
    private var failedUDID: String?
    private var refreshing = false

    /// The Xcode to drive: the selected developer dir when it's a full
    /// Xcode, else /Applications/Xcode.app.
    nonisolated static let developerDir: String? = {
        let out = run("/usr/bin/xcode-select", ["-p"], developerDir: nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let out, out.hasSuffix("/Contents/Developer"),
           FileManager.default.fileExists(atPath: out) {
            return out
        }
        let fallback = "/Applications/Xcode.app/Contents/Developer"
        return FileManager.default.fileExists(atPath: fallback) ? fallback : nil
    }()

    var xcodeInstalled: Bool { Self.developerDir != nil }

    var selected: SimDeviceInfo? {
        devices.first { $0.udid == selectedUDID }
    }

    private init() {
        selectedUDID = UserDefaults.standard.string(forKey: Self.selectedKey)
    }

    /// Loads the frameworks once (cheap after the first call).
    func load() {
        guard !loaded else { return }
        guard let dir = Self.developerDir else {
            problem = "The simulator needs Xcode."
            return
        }
        var reason: NSString?
        if HoustonSimLoad(dir, &reason) {
            loaded = true
            problem = nil
        } else {
            problem = (reason as String?) ?? "The simulator frameworks didn't load."
        }
    }

    func refresh() {
        guard let dir = Self.developerDir, !refreshing else { return }
        refreshing = true
        Task.detached {
            let list = Self.listDevices(developerDir: dir)
            await MainActor.run {
                self.refreshing = false
                guard let list else { return }
                self.devices = list
                // An Android pick belongs to AndroidStore; leave it.
                if self.selected == nil,
                   self.selectedUDID?.hasPrefix(AndroidStore.idPrefix) != true {
                    self.selectedUDID = (list.first { $0.booted } ?? list.first)?.udid
                }
                // A device that stopped under us takes its screen with it.
                if let live = self.live,
                   list.first(where: { $0.udid == live.udid })?.booted != true {
                    self.live = nil
                }
            }
        }
    }

    /// Boots and waits until the device is usable (`bootstatus -b`).
    func boot(_ udid: String) {
        guard let dir = Self.developerDir, !pending.contains(udid) else { return }
        pending.insert(udid)
        if failedUDID == udid { failedUDID = nil }
        Task.detached {
            _ = Self.run("/usr/bin/xcrun", ["simctl", "bootstatus", udid, "-b"], developerDir: dir)
            await MainActor.run {
                self.pending.remove(udid)
                self.refresh()
            }
        }
    }

    func shutdown(_ udid: String) {
        guard let dir = Self.developerDir, !pending.contains(udid) else { return }
        pending.insert(udid)
        if live?.udid == udid {
            live?.view.removeFromSuperview()
            live = nil
        }
        Task.detached {
            _ = Self.run("/usr/bin/xcrun", ["simctl", "shutdown", udid], developerDir: dir)
            await MainActor.run {
                self.pending.remove(udid)
                self.refresh()
            }
        }
    }

    func openInSimulatorApp(_ udid: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid]
        try? task.run()
    }

    /// The device's live screen, made once per boot and reused across
    /// panel opens.
    func displayView(for udid: String) -> NSView? {
        if let live, live.udid == udid { return live.view }
        guard failedUDID != udid else { return nil }
        load()
        guard loaded else { return nil }
        var reason: NSString?
        guard let view = HoustonSimDisplayView(udid, &reason) else {
            failedUDID = udid
            let text = (reason as String?) ?? "Couldn't show the simulator."
            // Called from a view update: publish on the next turn.
            Task { @MainActor in self.problem = text }
            return nil
        }
        live?.view.removeFromSuperview()
        live = (udid, view)
        if problem != nil { Task { @MainActor in self.problem = nil } }
        return view
    }

    // MARK: - simctl

    nonisolated private static func listDevices(developerDir: String) -> [SimDeviceInfo]? {
        guard let out = run(
            "/usr/bin/xcrun", ["simctl", "list", "devices", "available", "--json"],
            developerDir: developerDir
        ) else { return nil }
        return parseDevices(Data(out.utf8))
    }

    /// iOS devices only, newest runtime first, then by name.
    nonisolated static func parseDevices(_ data: Data) -> [SimDeviceInfo]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let byRuntime = json["devices"] as? [String: [[String: Any]]] else { return nil }
        var result: [(version: [Int], device: SimDeviceInfo)] = []
        for (key, list) in byRuntime {
            // com.apple.CoreSimulator.SimRuntime.iOS-27-2
            guard let tail = key.split(separator: ".").last, tail.hasPrefix("iOS-") else { continue }
            let parts = tail.dropFirst(4).split(separator: "-").compactMap { Int($0) }
            let runtime = "iOS " + parts.map(String.init).joined(separator: ".")
            for entry in list {
                guard let udid = entry["udid"] as? String,
                      let name = entry["name"] as? String else { continue }
                result.append((parts, SimDeviceInfo(
                    udid: udid, name: name, runtime: runtime,
                    state: entry["state"] as? String ?? "Shutdown"
                )))
            }
        }
        return result.sorted {
            if $0.version != $1.version { return $0.version.lexicographicallyPrecedes($1.version) == false }
            return $0.device.name.localizedStandardCompare($1.device.name) == .orderedAscending
        }.map(\.device)
    }

    nonisolated private static func run(
        _ tool: String, _ args: [String], developerDir: String?
    ) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = args
        if let developerDir {
            var env = ProcessInfo.processInfo.environment
            env["DEVELOPER_DIR"] = developerDir
            task.environment = env
        }
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    private var appleProjects: [String: Bool] = [:]

    /// `isAppleProject`, remembered (the top bar asks on every render).
    func isAppleProject(_ path: String) -> Bool {
        if let known = appleProjects[path] { return known }
        let answer = Self.isAppleProject(path)
        appleProjects[path] = answer
        return answer
    }

    /// A project that builds for iOS: an Xcode project or workspace (at
    /// the root or one folder down, like Hierarch's `apple/` or React
    /// Native's `ios/`), a Swift package, or an Expo app.
    nonisolated static func isAppleProject(_ path: String) -> Bool {
        if XcodeProjectRef.locate(in: path) != nil { return true }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return false }
        return names.contains("Package.swift") || names.contains("project.yml")
            || names.contains("app.json")
    }

    /// For the runner: `xcrun`/`xcodebuild` with this Xcode.
    nonisolated static func tool(_ tool: String, _ args: [String]) -> String? {
        run(tool, args, developerDir: developerDir)
    }
}

/// Hosts the display view scaled to fit. SimDisplayView draws at its
/// intrinsic point size (device + bezel) whatever its frame, so the
/// scaling is a bounds transform on an inner box: the layers scale with
/// it and clicks map back through the same transform (both measured).
final class SimulatorScreenHost: NSView {
    private let box = NSView()
    private(set) var display: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        box.wantsLayer = true
        addSubview(box)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ view: NSView?) {
        guard view !== display else { return }
        display?.removeFromSuperview()
        display = view
        if let view {
            view.removeFromSuperview()
            box.addSubview(view)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let display else { return }
        var natural = display.intrinsicContentSize
        if natural.width <= 0 || natural.height <= 0 {
            natural = NSSize(width: 456, height: 910)
        }
        let scale = min(bounds.width / natural.width, bounds.height / natural.height, 1)
        let size = NSSize(
            width: (natural.width * scale).rounded(),
            height: (natural.height * scale).rounded()
        )
        box.frame = NSRect(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: (bounds.height - size.height).rounded(),
            width: size.width, height: size.height
        )
        box.setBoundsSize(natural)
        display.frame = NSRect(origin: .zero, size: natural)
    }
}

/// `HOUSTON_SIM_SELFTEST=1 .build/debug/Houston`: the simctl parser, the
/// framework load, and (when an iOS simulator is booted) a real screen
/// connection, measured by its intrinsic size and renderable view.
@MainActor
enum SimulatorSelfTest {
    static func run() -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "ok   \(what)" : "FAIL \(what)")
            if !ok { failures += 1 }
        }
        let sample = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-2":[{"udid":"A","name":"iPhone 17","state":"Shutdown"}],
        "com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"udid":"C","name":"iPhone 18 Pro","state":"Booted"},{"udid":"B","name":"iPad Air","state":"Shutdown"}],
        "com.apple.CoreSimulator.SimRuntime.watchOS-27-2":[{"udid":"W","name":"Watch","state":"Shutdown"}]}}
        """
        let parsed = SimulatorStore.parseDevices(Data(sample.utf8)) ?? []
        check(parsed.map(\.udid) == ["B", "C", "A"], "parse: iOS only, newest runtime first, by name")
        check(parsed.first?.runtime == "iOS 27.2", "parse: runtime label")
        check(parsed.first { $0.udid == "C" }?.booted == true, "parse: booted state")

        check(
            SimulatorRunner.defaultScheme(
                ["Hierarch", "HierarchCore", "HierarchiOS", "HierarchShare"], projectName: "Hierarch"
            ) == "HierarchiOS",
            "default scheme prefers the iOS one"
        )
        check(SimulatorRunner.defaultScheme(["App", "AppTests"], projectName: "App") == "App",
              "default scheme falls back to the project's name")
        let fixture = NSTemporaryDirectory() + "houston-sim-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(
            atPath: fixture + "/apple/Demo.xcodeproj", withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(
            atPath: fixture + "/node_modules/x/Bad.xcodeproj", withIntermediateDirectories: true)
        check(XcodeProjectRef.locate(in: fixture)?.path == fixture + "/apple/Demo.xcodeproj",
              "finds an Xcode project one folder down, not in node_modules")
        check(SimulatorStore.isAppleProject(fixture), "a nested Xcode project counts as Apple")
        try? FileManager.default.removeItem(atPath: fixture)

        failures += AndroidSelfTest.run(check)
        guard let dir = SimulatorStore.developerDir else {
            print("skip no Xcode")
            return failures == 0 ? 0 : 1
        }
        let store = SimulatorStore.shared
        store.load()
        check(store.loaded, "frameworks load from \(dir) \(store.problem ?? "")")
        guard store.loaded else { return 1 }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        task.arguments = ["simctl", "list", "devices", "booted", "--json"]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let booted = SimulatorStore.parseDevices(data)?.first(where: \.booted) else {
            print("skip no booted iOS simulator")
            return failures == 0 ? 0 : 1
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let host = SimulatorScreenHost(frame: window.contentView!.bounds)
        window.contentView!.addSubview(host)
        let view = store.displayView(for: booted.udid)
        check(view != nil, "connect \(booted.name): \(store.problem ?? "")")
        host.show(view)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        host.layoutSubtreeIfNeeded()
        let size = view?.intrinsicContentSize ?? .zero
        check(size.width > 100 && size.height > 100, "intrinsic size \(size)")
        if let view, let renderable = view.value(forKey: "renderableView") as? NSView {
            let r = renderable.convert(renderable.bounds, to: nil)
            check(r.width > 50 && r.width <= 320 && r.height <= 640, "scaled into the host: \(r)")
        } else {
            check(false, "renderable view")
        }
        check(store.displayView(for: booted.udid) === view, "display view reused")

        // HOUSTON_SIM_RUN=<project>: build, install and launch its app.
        if let project = ProcessInfo.processInfo.environment["HOUSTON_SIM_RUN"] {
            let runner = SimulatorRunner.shared
            runner.loadSchemes(project)
            let deadline = Date().addingTimeInterval(900)
            while runner.schemes[project] == nil, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            }
            print("     schemes \(runner.schemes[project] ?? []) → \(runner.scheme(for: project) ?? "none")")
            runner.run(project: project, udid: booted.udid, booted: true)
            var last = ""
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                let words = runner.phase(project).words ?? ""
                if words != last { print("     \(words)"); last = words }
            } while (runner.phase(project).busy || runner.phase(project) == .idle) && Date() < deadline
            if case .launched = runner.phase(project) {
                check(true, "run: built, installed, launched")
            } else {
                check(false, "run: \(runner.phase(project).words ?? "timed out")")
            }
        }
        return failures == 0 ? 0 : 1
    }
}
