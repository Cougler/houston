import HoustonChatUI
import HoustonChatEngine
import AppKit
import Foundation
import UserNotifications

/// "Needs you" notifications, fed by Claude Code's hooks.
///
/// Claude Code fires a `Notification` hook when it needs the user — a
/// permission request, or sitting idle waiting for input — and a `Stop` hook
/// when a response turn finishes. Houston installs one tiny script as both:
/// it dumps the hook's JSON payload (which carries `hook_event_name`) to a
/// per-event file keyed by the pane's `HOUSTON_PANE` id, and `NotifyStore`
/// turns those into native banners, a menubar badge, and sidebar row badges.
///
/// Unlike the statusline takeover, installing is a non-destructive *merge*:
/// Houston appends its own entry to the `hooks` arrays in
/// `~/.claude/settings.json` and removal deletes exactly that entry, so the
/// user's own hooks are never touched. It still only happens after an
/// explicit consent dialog.
enum NotifyFeed {

    private static var supportDir: String {
        ("~/Library/Application Support/Houston" as String).expandingTildePath
    }

    static var scriptPath: String { supportDir + "/notify-feed.sh" }

    /// Quoted for `sh -c` — `Application Support` contains a space (the
    /// statusline feed's measured bug).
    static var hookCommand: String { "'" + scriptPath + "'" }

    /// Directory of per-event payload dumps.
    static var eventsDir: String { supportDir + "/notify" }

    /// The hook events Houston listens to. `UserPromptSubmit` marks the
    /// start of a turn — the sidebar's "working" pulse — and `Stop` /
    /// `Notification` end it.
    private static let hookEvents = ["Notification", "Stop", "UserPromptSubmit"]

    /// Event files are `<pane-uuid>.<pid>.<epoch>.json` — a UUID has no dots,
    /// so the pane id is everything before the first one.
    private static var scriptSource: String {
        """
        #!/bin/sh
        # Houston notify feed — installed and managed by Houston.app.
        # Prints nothing; dumps each hook payload where Houston reads it.
        DIR="$HOME/Library/Application Support/Houston/notify"
        if [ -z "$HOUSTON_PANE" ]; then
          cat > /dev/null
          exit 0
        fi
        mkdir -p "$DIR"
        TMP="$DIR/.$HOUSTON_PANE.$$.tmp"
        cat > "$TMP" && mv -f "$TMP" "$DIR/$HOUSTON_PANE.$$.$(date +%s).json"
        exit 0
        """
    }

    // MARK: - Claude settings state

    /// Installed = our command appears under every hook event we need.
    /// Cached behind settings.json's mtime — the store polls this every
    /// 2s on the main thread, and re-parsing the whole file each tick
    /// was 30 JSON parses a minute for an answer that almost never
    /// changes.
    nonisolated(unsafe) private static var installedCache: (mtime: Date, value: Bool)?
    private static let installedLock = NSLock()
    static var isInstalled: Bool {
        let mtime = (try? FileManager.default.attributesOfItem(
            atPath: StatusLineFeed.claudeSettingsURL.path
        ))?[.modificationDate] as? Date ?? .distantPast
        installedLock.lock()
        if let hit = installedCache, hit.mtime == mtime {
            let value = hit.value
            installedLock.unlock()
            return value
        }
        installedLock.unlock()
        let value: Bool = {
            guard let settings = readClaudeSettings(),
                  let hooks = settings["hooks"] as? [String: Any] else { return false }
            return hookEvents.allSatisfy { event in
                groups(of: hooks, event: event).contains { groupHasOurCommand($0) }
            }
        }()
        installedLock.lock()
        installedCache = (mtime, value)
        installedLock.unlock()
        return value
    }

    /// Installed for some events but not all — an older install predating a
    /// newly-listened event. The user already consented to this exact
    /// script, so completing the set silently is within that consent.
    static var isPartiallyInstalled: Bool {
        guard let settings = readClaudeSettings(),
              let hooks = settings["hooks"] as? [String: Any] else { return false }
        let installed = hookEvents.filter { event in
            groups(of: hooks, event: event).contains { groupHasOurCommand($0) }
        }
        return !installed.isEmpty && installed.count < hookEvents.count
    }

    // MARK: - Install / restore

    @discardableResult
    static func install() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: eventsDir, withIntermediateDirectories: true)
        do {
            try scriptSource.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        } catch {
            return false
        }

        guard var settings = settingsForEdit() else { return false }
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in hookEvents {
            var eventGroups = groups(of: hooks, event: event)
            if !eventGroups.contains(where: { groupHasOurCommand($0) }) {
                eventGroups.append([
                    "hooks": [["type": "command", "command": hookCommand]]
                ])
            }
            hooks[event] = eventGroups
        }
        settings["hooks"] = hooks
        return writeClaudeSettings(settings)
    }

    /// Removes exactly our entries; the user's own hooks stay.
    @discardableResult
    static func restore() -> Bool {
        guard var settings = settingsForEdit() else { return false }
        guard var hooks = settings["hooks"] as? [String: Any] else { return true }
        for event in hookEvents {
            let remaining = groups(of: hooks, event: event)
                .filter { !groupHasOurCommand($0) }
            if remaining.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = remaining
            }
        }
        if hooks.isEmpty {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }
        return writeClaudeSettings(settings)
    }

    private static func groups(
        of hooks: [String: Any], event: String
    ) -> [[String: Any]] {
        hooks[event] as? [[String: Any]] ?? []
    }

    private static func groupHasOurCommand(_ group: [String: Any]) -> Bool {
        let entries = group["hooks"] as? [[String: Any]] ?? []
        return entries.contains { entry in
            let command = entry["command"] as? String
            return command == hookCommand || command == scriptPath
        }
    }

    private static func readClaudeSettings() -> [String: Any]? {
        guard let data = try? Data(contentsOf: StatusLineFeed.claudeSettingsURL)
        else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Settings safe to MODIFY and write back: an absent file edits as
    /// empty, a present-but-unparseable one aborts — writing on the old
    /// `?? [:]` fallback replaced the user's whole settings.json with
    /// only our hooks.
    private static func settingsForEdit() -> [String: Any]? {
        guard let data = try? Data(contentsOf: StatusLineFeed.claudeSettingsURL)
        else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func writeClaudeSettings(_ obj: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]
        ) else { return false }
        return (try? data.write(
            to: StatusLineFeed.claudeSettingsURL, options: .atomic
        )) != nil
    }

    // MARK: - Event files

    struct Event {
        enum Kind {
            /// The `Notification` hook: permission request or waiting idle.
            case needsInput
            /// The `Stop` hook: the response turn ended.
            case finished
            /// The `UserPromptSubmit` hook: a turn just started.
            case turnStarted
        }
        let paneID: String
        let kind: Kind
        let message: String
    }

    /// Sessions die with Houston — at launch everything on disk is stale.
    static func clearAllEvents() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: eventsDir) else { return }
        for name in names {
            try? fm.removeItem(atPath: eventsDir + "/" + name)
        }
    }

    /// Reads and consumes every pending event, oldest first.
    static func drainEvents() -> [Event] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: eventsDir) else { return [] }
        var events: [Event] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let path = eventsDir + "/" + name
            defer { try? fm.removeItem(atPath: path) }
            guard let dot = name.firstIndex(of: "."),
                  let data = fm.contents(atPath: path),
                  let obj = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any]
            else { continue }
            let paneID = String(name[name.startIndex..<dot])
            switch obj["hook_event_name"] as? String {
            case "Notification":
                events.append(Event(
                    paneID: paneID,
                    kind: .needsInput,
                    message: obj["message"] as? String ?? "Claude needs your input"
                ))
            case "Stop":
                events.append(Event(paneID: paneID, kind: .finished, message: ""))
            case "UserPromptSubmit":
                events.append(Event(paneID: paneID, kind: .turnStarted, message: ""))
            default:
                continue
            }
        }
        return events
    }
}

// MARK: - Store

/// Turns hook events into attention state and native notifications.
///
/// An event for a pane the user is already looking at (its tab displayed,
/// app active) is dropped — they can see it. Anything else becomes a badge
/// on the project's sidebar row, a dot on the menubar item, and — packaged
/// builds only, `UNUserNotificationCenter` needs a bundle — a banner whose
/// click brings Houston up on that project.
@MainActor
final class NotifyStore: ObservableObject {
    static let shared = NotifyStore()

    struct Attention: Equatable {
        enum Kind: Equatable { case needsInput, finished }
        let kind: Kind
        let message: String
        let projectPath: String
        let tabID: UUID
    }

    /// Pending attention by pane id.
    @Published private(set) var attention: [String: Attention] = [:] {
        didSet { badgeChanged() }
    }

    struct Working: Equatable {
        let projectPath: String
        let tabID: UUID
    }

    /// Panes with a turn in flight (`UserPromptSubmit` seen, no `Stop` /
    /// `Notification` yet) — the sidebar's pulsing dot.
    @Published private(set) var working: [String: Working] = [:]

    func isWorking(path: String) -> Bool {
        working.values.contains { $0.projectPath == path }
    }

    func isWorking(path: String, tab: UUID) -> Bool {
        working.values.contains { $0.projectPath == path && $0.tabID == tab }
    }

    /// Projects with any pending attention — the sidebar badge source.
    var attentionPaths: Set<String> { Set(attention.values.map(\.projectPath)) }

    func hasAttention(path: String) -> Bool {
        attention.values.contains { $0.projectPath == path }
    }

    func hasAttention(path: String, tab: UUID) -> Bool {
        attention.values.contains { $0.projectPath == path && $0.tabID == tab }
    }

    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        // An older install that predates a newly-listened hook event gets
        // the missing entries merged in silently — same script, same
        // consent; without this, isInstalled goes false and the whole feed
        // stops for existing users.
        if NotifyFeed.isPartiallyInstalled { NotifyFeed.install() }
        NotifyFeed.clearAllEvents()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            Task { @MainActor in NotifyStore.shared.poll() }
        }
        // Hooks installed but macOS never asked (an install that predates
        // the permission request, or a dialog dismissed by a relaunch):
        // the consent already covers "notify me", so ask the system now.
        // Anything else just refreshes the cached status.
        refreshAuthorization { [weak self] status in
            if status == .notDetermined, NotifyFeed.isInstalled {
                self?.requestAuthorization()
            }
        }
        // The user may flip Houston's switch in System Settings while
        // we're in the background — re-read on every return.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in NotifyStore.shared.refreshAuthorization() }
        }
    }

    /// The user is looking at this project — its attention is spent, and
    /// its banners leave Notification Center too.
    func markSeen(projectPath: String?) {
        guard let projectPath else { return }
        let spent = attention.filter { $0.value.projectPath == projectPath }
        guard !spent.isEmpty else { return }
        attention = attention.filter { $0.value.projectPath != projectPath }
        if Self.canBanner {
            UNUserNotificationCenter.current().removeDeliveredNotifications(
                withIdentifiers: spent.keys.map(Self.bannerIdentifier)
            )
        }
    }

    /// Single-flight, like the detector stores — a slow disk pass must
    /// not stack onto the next tick.
    private var pollInFlight = false

    private func poll() {
        guard !pollInFlight, NotifyFeed.isInstalled else { return }
        pollInFlight = true
        // The drain is directory listing + per-file read/parse/delete —
        // disk work that has no business on the 2s main-thread timer.
        Task.detached(priority: .utility) {
            let events = NotifyFeed.drainEvents()
            await MainActor.run {
                let store = NotifyStore.shared
                store.pollInFlight = false
                for event in events { store.handle(event) }
                // A pane that closed mid-turn never fires Stop — drop
                // its pulse.
                let stale = store.working.keys
                    .filter { store.locate(paneID: $0) == nil }
                for key in stale { store.working.removeValue(forKey: key) }
            }
        }
    }

    private func handle(_ event: NotifyFeed.Event) {
        guard let location = locate(paneID: event.paneID) else { return }
        // Working state first, and regardless of visibility — the pulse is
        // ambient status, not an announcement.
        if event.kind == .turnStarted {
            working[event.paneID] = Working(
                projectPath: location.path, tabID: location.tabID
            )
            // A fresh turn consumes any stale attention on the pane.
            attention.removeValue(forKey: event.paneID)
            return
        }
        working.removeValue(forKey: event.paneID)
        // Visible and frontmost: the user is watching this pane — nothing to
        // announce.
        if isDisplayed(location) && NSApp.isActive {
            attention.removeValue(forKey: event.paneID)
            return
        }
        switch event.kind {
        case .needsInput:
            let new = Attention(
                kind: .needsInput,
                message: event.message,
                projectPath: location.path,
                tabID: location.tabID
            )
            // The hook re-fires while Claude keeps waiting — one banner per
            // distinct state, not one per reminder.
            let changed = attention[event.paneID] != new
            attention[event.paneID] = new
            if changed {
                EventFeed.shared.post(
                    .needsInput,
                    title: projectName(location.path),
                    detail: event.message,
                    projectPath: location.path
                )
                deliverBanner(
                    paneID: event.paneID,
                    title: projectName(location.path),
                    body: event.message,
                    path: location.path
                )
            }
        case .finished:
            // The turn ended: any needs-input state is moot. Announce the
            // finish once, and not on the heels of a needs-input banner.
            let hadNeedsInput = attention[event.paneID]?.kind == .needsInput
            let new = Attention(
                kind: .finished,
                message: "Claude finished and is ready for you",
                projectPath: location.path,
                tabID: location.tabID
            )
            let changed = attention[event.paneID] != new
            attention[event.paneID] = new
            if changed && !hadNeedsInput {
                EventFeed.shared.post(
                    .finished,
                    title: projectName(location.path),
                    detail: new.message,
                    projectPath: location.path
                )
                deliverBanner(
                    paneID: event.paneID,
                    title: projectName(location.path),
                    body: new.message,
                    path: location.path
                )
            }
        case .turnStarted:
            break // handled above
        }
    }

    // MARK: - Pane geography

    private func locate(paneID: String) -> (path: String, tabID: UUID)? {
        for (path, tabs) in TerminalSessionManager.shared.tabs {
            for tab in tabs
            where tab.panes.contains(where: { $0.id.uuidString == paneID }) {
                return (path, tab.id)
            }
        }
        return nil
    }

    private func isDisplayed(_ location: (path: String, tabID: UUID)) -> Bool {
        let terminals = TerminalSessionManager.shared
        guard terminals.activeProjectPath == location.path else { return false }
        if let active = terminals.activeTabID { return active == location.tabID }
        return terminals.tabs[location.path]?.first?.id == location.tabID
    }

    private func projectName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    // MARK: - Delivery

    /// `UNUserNotificationCenter` aborts without a bundle — debug builds
    /// (`swift run`) get badges only.
    static var canBanner: Bool { Bundle.main.bundleIdentifier != nil }

    /// macOS's answer to "may Houston notify?" — nil until the first read
    /// (and forever in a debug build, which has no notification center).
    /// The gear menu and the consent flow read it to tell "never asked"
    /// from "switched off in System Settings" — the two need different
    /// remedies (ask again vs. open System Settings).
    @Published private(set) var authorization: UNAuthorizationStatus?

    /// Hooks are feeding events but macOS won't show them — the one state
    /// where Houston can't fix itself and has to send the user to System
    /// Settings.
    var bannersBlocked: Bool { Self.canBanner && authorization == .denied }

    func refreshAuthorization(
        _ completion: (@MainActor (UNAuthorizationStatus) -> Void)? = nil
    ) {
        guard Self.canBanner else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                // Runs on every app activation; an unchanged answer must
                // not publish (the root window observes this store).
                if NotifyStore.shared.authorization != status {
                    NotifyStore.shared.authorization = status
                }
                completion?(status)
            }
        }
    }

    /// Puts up the system permission dialog when macOS hasn't asked yet;
    /// otherwise just reports the standing answer. `granted` is false when
    /// the user declined the system dialog or had already switched Houston
    /// off in System Settings — the caller offers the settings pane then.
    func requestAuthorization(_ completion: (@MainActor (Bool) -> Void)? = nil) {
        guard Self.canBanner else { completion?(false); return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            // Copy the status out: `UNNotificationSettings` isn't Sendable,
            // so it can't ride into the main-actor hop.
            let status = settings.authorizationStatus
            switch status {
            case .notDetermined:
                // `current()` again rather than a captured center — the
                // center isn't Sendable either.
                UNUserNotificationCenter.current().requestAuthorization(
                    options: [.alert, .sound]
                ) { granted, _ in
                    Task { @MainActor in
                        NotifyStore.shared.authorization = granted ? .authorized : .denied
                        completion?(granted)
                    }
                }
            case .authorized, .provisional, .ephemeral:
                Task { @MainActor in
                    NotifyStore.shared.authorization = status
                    completion?(true)
                }
            default:
                Task { @MainActor in
                    NotifyStore.shared.authorization = status
                    completion?(false)
                }
            }
        }
    }

    /// Houston's row in System Settings ▸ Notifications — where a denied
    /// permission gets turned back on.
    static func openSystemNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? "com.cougler.houston"
        let deepLink = URL(string:
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)"
        )
        let pane = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        if let deepLink, NSWorkspace.shared.open(deepLink) { return }
        if let pane { NSWorkspace.shared.open(pane) }
    }

    /// One banner per pane: a re-fired state replaces its predecessor
    /// instead of stacking, and `markSeen` can pull it back by id.
    private static func bannerIdentifier(_ paneID: String) -> String {
        "needs-you-" + paneID
    }

    private func deliverBanner(paneID: String, title: String, body: String, path: String) {
        guard Self.canBanner, authorization != .denied else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["path": path]
        // Grouped per project in Notification Center.
        content.threadIdentifier = path
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: Self.bannerIdentifier(paneID),
                content: content,
                trigger: nil
            )
        )
    }

    private func badgeChanged() { refreshBadge() }

    /// The menubar's amber dot: any pane attention.
    func refreshBadge() {
        (NSApp.delegate as? AppDelegate)?.setNeedsAttentionBadge(!attention.isEmpty)
    }

    /// A banner for a pull request whose checks finished. Keyed by PR so
    /// a newer result replaces its predecessor; a click opens the project.
    func deliverPullBanner(project: String, number: Int, title: String, body: String) {
        guard Self.canBanner, authorization != .denied else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["path": project]
        content.threadIdentifier = project
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: "pull-" + String(number) + "-" + project,
                content: content,
                trigger: nil
            )
        )
    }
}
