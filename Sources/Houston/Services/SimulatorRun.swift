import HoustonChatUI
import HoustonChatEngine
import Foundation

/// The Xcode workspace or project an app builds from.
struct XcodeProjectRef: Hashable, Sendable {
    let path: String
    let isWorkspace: Bool

    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var flag: [String] { [isWorkspace ? "-workspace" : "-project", path] }

    /// A workspace beats a project (CocoaPods / RN put the buildable one
    /// there). Looks at the project root, then one folder down, skipping
    /// dependency and build folders.
    static func locate(in root: String) -> XcodeProjectRef? {
        let fm = FileManager.default
        func scan(_ dir: String) -> XcodeProjectRef? {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
            let sorted = names.sorted()
            if let ws = sorted.first(where: { $0.hasSuffix(".xcworkspace") }) {
                return XcodeProjectRef(path: dir + "/" + ws, isWorkspace: true)
            }
            if let proj = sorted.first(where: { $0.hasSuffix(".xcodeproj") }) {
                return XcodeProjectRef(path: dir + "/" + proj, isWorkspace: false)
            }
            return nil
        }
        if let found = scan(root) { return found }
        let skip: Set<String> = ["node_modules", "Pods", "build", "dist", "DerivedData", "vendor"]
        guard let names = try? fm.contentsOfDirectory(atPath: root) else { return nil }
        for name in names.sorted() where !name.hasPrefix(".") && !skip.contains(name) {
            var isDir: ObjCBool = false
            let sub = root + "/" + name
            guard fm.fileExists(atPath: sub, isDirectory: &isDir), isDir.boolValue,
                  !name.hasSuffix(".xcodeproj"), !name.hasSuffix(".xcworkspace") else { continue }
            if let found = scan(sub) { return found }
        }
        return nil
    }
}

/// Build → install → launch a project's iOS app on the panel's simulator
/// (2026-12-16). Plain `xcodebuild` into Xcode's own DerivedData, so a
/// project Xcode already built starts warm; `simctl install` +
/// `simctl launch`. Verified by hand on Hierarch (HierarchiOS scheme,
/// 30s cold build).
@MainActor
final class SimulatorRunner: ObservableObject {
    static let shared = SimulatorRunner()

    enum Phase: Equatable {
        case idle
        case booting, preparing, building, installing, launching
        case launched(app: String, at: Date)
        case failed(String)

        var busy: Bool {
            switch self {
            case .booting, .preparing, .building, .installing, .launching: true
            default: false
            }
        }

        var words: String? {
            switch self {
            case .idle: nil
            case .booting: "Starting the simulator…"
            case .preparing: "Reading the project…"
            case .building: "Building…"
            case .installing: "Installing…"
            case .launching: "Opening the app…"
            case .launched(let app, _): "\(app) is running."
            case .failed(let why): why
            }
        }
    }

    /// By project path.
    @Published private(set) var phase: [String: Phase] = [:]
    @Published private(set) var schemes: [String: [String]] = [:]
    @Published private var chosen: [String: String] =
        UserDefaults.standard.dictionary(forKey: "simulatorSchemes") as? [String: String] ?? [:]
    private var builds: [String: Process] = [:]
    private var listing: Set<String> = []

    func phase(_ project: String) -> Phase { phase[project] ?? .idle }

    func scheme(for project: String) -> String? {
        let list = schemes[project] ?? []
        if let pick = chosen[project], list.isEmpty || list.contains(pick) { return pick }
        return Self.defaultScheme(list, projectName: XcodeProjectRef.locate(in: project)?.name)
    }

    func choose(_ scheme: String, for project: String) {
        chosen[project] = scheme
        UserDefaults.standard.set(chosen, forKey: "simulatorSchemes")
    }

    /// An iOS-named scheme first (Hierarch has a Mac app named after the
    /// project), then the project's own name, then the first.
    nonisolated static func defaultScheme(_ list: [String], projectName: String?) -> String? {
        list.first { $0.lowercased().hasSuffix("ios") }
            ?? list.first { $0.lowercased().contains("ios") }
            ?? list.first { $0 == projectName }
            ?? list.first
    }

    func loadSchemes(_ project: String) {
        guard schemes[project] == nil, !listing.contains(project),
              let ref = XcodeProjectRef.locate(in: project) else { return }
        listing.insert(project)
        Task.detached {
            let list = Self.schemeList(ref)
            await MainActor.run {
                self.listing.remove(project)
                self.schemes[project] = list
            }
        }
    }

    nonisolated private static func schemeList(_ ref: XcodeProjectRef) -> [String] {
        guard let out = SimulatorStore.tool("/usr/bin/xcrun", ["xcodebuild", "-list", "-json"] + ref.flag),
              let start = out.firstIndex(of: "{"),
              let json = try? JSONSerialization.jsonObject(with: Data(out[start...].utf8)) as? [String: Any]
        else { return [] }
        let body = (json["workspace"] ?? json["project"]) as? [String: Any]
        return body?["schemes"] as? [String] ?? []
    }

    func stop(_ project: String) {
        builds[project]?.terminate()
        builds[project] = nil
        phase[project] = .idle
    }

    func run(project: String, udid: String, booted: Bool) {
        guard !phase(project).busy else { return }
        guard let ref = XcodeProjectRef.locate(in: project) else {
            phase[project] = .failed("No Xcode project in this folder.")
            return
        }
        guard let scheme = scheme(for: project) else {
            phase[project] = .failed("This project has no schemes to build.")
            return
        }
        let log = Self.logPath(project)
        Task {
            if !booted {
                phase[project] = .booting
                await Self.detached { _ = SimulatorStore.tool("/usr/bin/xcrun", ["simctl", "bootstatus", udid, "-b"]) }
                SimulatorStore.shared.refresh()
            }
            phase[project] = .preparing
            let base = ref.flag + ["-scheme", scheme, "-destination", "id=\(udid)", "-configuration", "Debug"]
            let product = await Self.detached { Self.appProduct(base) }
            guard let product else {
                phase[project] = .failed("\(scheme) doesn't build an iOS app. Pick another scheme.")
                return
            }
            guard phase(project) == .preparing else { return }  // stopped
            phase[project] = .building
            let status = await build(project: project, args: base + ["build"], log: log)
            builds[project] = nil
            guard phase(project) == .building else { return }  // stopped
            guard status == 0 else {
                phase[project] = .failed(Self.firstErrors(log) ?? "The build failed.")
                return
            }
            phase[project] = .installing
            let installed = await Self.detached {
                SimulatorStore.tool("/usr/bin/xcrun", ["simctl", "install", udid, product.appPath]) != nil
            }
            guard installed else {
                phase[project] = .failed("Couldn't install \(product.name) on the simulator.")
                return
            }
            phase[project] = .launching
            let launched = await Self.detached {
                SimulatorStore.tool("/usr/bin/xcrun", [
                    "simctl", "launch", "--terminate-running-process", udid, product.bundleID,
                ]) != nil
            }
            phase[project] = launched
                ? .launched(app: product.name, at: Date())
                : .failed("\(product.name) installed but didn't open.")
        }
    }

    nonisolated static func logURL(_ project: String) -> URL {
        URL(fileURLWithPath: logPath(project))
    }

    // MARK: - Pieces

    private struct Product: Sendable {
        let appPath: String
        let bundleID: String
        let name: String
    }

    nonisolated private static func detached<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached { work() }.value
    }

    /// The scheme's simulator app: where the build puts it and its id.
    nonisolated private static func appProduct(_ base: [String]) -> Product? {
        guard let out = SimulatorStore.tool(
            "/usr/bin/xcrun", ["xcodebuild"] + base + ["-showBuildSettings", "-json"]
        ), let start = out.firstIndex(of: "["),
              let targets = try? JSONSerialization.jsonObject(with: Data(out[start...].utf8)) as? [[String: Any]]
        else { return nil }
        for target in targets {
            guard let s = target["buildSettings"] as? [String: String],
                  s["WRAPPER_EXTENSION"] == "app", s["PLATFORM_NAME"] == "iphonesimulator",
                  let dir = s["TARGET_BUILD_DIR"], let file = s["FULL_PRODUCT_NAME"],
                  let id = s["PRODUCT_BUNDLE_IDENTIFIER"] else { continue }
            return Product(
                appPath: dir + "/" + file, bundleID: id,
                name: (file as NSString).deletingPathExtension
            )
        }
        return nil
    }

    private func build(project: String, args: [String], log: String) async -> Int32 {
        FileManager.default.createFile(atPath: log, contents: nil)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        task.arguments = ["xcodebuild"] + args
        var env = ProcessInfo.processInfo.environment
        if let dir = SimulatorStore.developerDir { env["DEVELOPER_DIR"] = dir }
        task.environment = env
        let handle = FileHandle(forWritingAtPath: log)
        task.standardOutput = handle
        task.standardError = handle
        builds[project] = task
        return await withCheckedContinuation { done in
            task.terminationHandler = { finished in
                try? handle?.close()
                done.resume(returning: finished.terminationStatus)
            }
            do { try task.run() } catch {
                task.terminationHandler = nil
                try? handle?.close()
                done.resume(returning: -1)
            }
        }
    }

    nonisolated private static func logPath(_ project: String) -> String {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Houston/simulator-builds")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let munged = project.replacingOccurrences(of: "/", with: "-")
        return dir.appendingPathComponent(munged + ".log").path
    }

    /// The build's first errors, short enough for the panel.
    nonisolated static func firstErrors(_ log: String) -> String? {
        guard let text = try? String(contentsOfFile: log, encoding: .utf8) else { return nil }
        let errors = text.split(separator: "\n")
            .filter { $0.contains("error:") }
            .map { line -> String in
                // "/path/File.swift:12:5: error: message" → "File.swift:12: message"
                let parts = line.components(separatedBy: " error: ")
                guard parts.count == 2 else { return String(line) }
                let loc = (parts[0] as NSString).lastPathComponent
                    .split(separator: ":").prefix(2).joined(separator: ":")
                return loc.isEmpty ? parts[1] : "\(loc): \(parts[1])"
            }
        var seen = Set<String>()
        let unique = errors.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return nil }
        return "Build failed. " + unique.prefix(2).joined(separator: "\n")
    }
}
