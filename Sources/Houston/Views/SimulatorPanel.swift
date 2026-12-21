import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// The simulator column right of the modules: a device menu, the live
/// screen (Xcode's own display view, clicks are touches), and the
/// controls to boot, shut down, or hand the device to Simulator.app.
struct SimulatorPanel: View {
    /// The workspace's project: its iOS app is what Run builds.
    let project: String?
    let onClose: () -> Void
    @ObservedObject private var store = SimulatorStore.shared
    @ObservedObject private var runner = SimulatorRunner.shared
    @ObservedObject private var android = AndroidStore.shared

    /// The selected Android device, when the pick is one.
    private var androidDevice: AndroidDeviceInfo? { android.device(store.selectedUDID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.moduleRail).frame(width: 1)
        }
        .onAppear {
            store.load()
            store.refresh()
            android.refresh()
            if let project { runner.loadSchemes(project) }
        }
        .onChange(of: project) { _, project in
            if let project { runner.loadSchemes(project) }
        }
        // Booted elsewhere, shut down elsewhere: keep the state honest.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                store.refresh()
                android.refresh()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Simulator")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            if let device = androidDevice, let serial = device.serial,
               !android.pending.contains(device.avd) {
                PanelControlButton(icon: "arrow-left", help: "Back") {
                    android.sendNavigation(.back, serial: serial)
                }
                PanelControlButton(icon: "circle", help: "Home") {
                    android.sendNavigation(.home, serial: serial)
                }
                PanelControlButton(icon: "square", help: "Recent apps") {
                    android.sendNavigation(.recents, serial: serial)
                }
                PanelControlButton(icon: "power", help: "Shut down") {
                    android.shutdown(device)
                }
            } else if let device = store.selected {
                if device.booted {
                    PanelControlButton(icon: "external-link", help: "Open in Simulator") {
                        store.openInSimulatorApp(device.udid)
                    }
                    PanelControlButton(icon: "power", help: "Shut down") {
                        store.shutdown(device.udid)
                    }
                }
            }
            PanelControlButton(icon: "x", help: "Close", action: onClose)
        }
        .padding(.leading, 8)
        .frame(height: 28)
        .zIndex(1)
    }

    private var deviceMenu: some View {
        Menu {
            ForEach(runtimes, id: \.self) { runtime in
                Section(runtime) {
                    ForEach(store.devices.filter { $0.runtime == runtime }) { device in
                        Button {
                            store.selectedUDID = device.udid
                        } label: {
                            Text(device.booted ? "\(device.name) (running)" : device.name)
                        }
                    }
                }
            }
            if !android.devices.isEmpty {
                Section("Android") {
                    ForEach(android.devices) { device in
                        Button {
                            store.selectedUDID = device.id
                        } label: {
                            Text(device.booted
                                 ? "\(device.name) · \(device.runtime) (running)"
                                 : "\(device.name) · \(device.runtime)")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                LucideIcon("smartphone", size: 14)
                Text(androidDevice.map { "\($0.name) · \($0.runtime)" }
                     ?? store.selected.map { "\($0.name) · \($0.runtime)" }
                     ?? "Choose a device")
                    .lineLimit(1)
                    .truncationMode(.tail)
                LucideIcon("chevron-down", size: 12)
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.text.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var runtimes: [String] {
        var seen = Set<String>()
        return store.devices.map(\.runtime).filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private var content: some View {
        if !store.xcodeInstalled && !android.sdkInstalled {
            message(
                "The simulator needs Xcode or Android Studio.",
                detail: "Install Xcode for iPhone simulators, or Android Studio for Android emulators, then open this panel again."
            )
        } else if store.devices.isEmpty && android.devices.isEmpty {
            message("Looking for simulators…", detail: nil)
        } else if let device = androidDevice {
            VStack(spacing: 12) {
                deviceMenu
                    .frame(maxWidth: .infinity, alignment: .leading)
                androidContent(device)
            }
        } else {
            VStack(spacing: 12) {
                deviceMenu
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let project, let device = store.selected,
                   XcodeProjectRef.locate(in: project) != nil {
                    runRow(project: project, device: device)
                }
                if let device = store.selected {
                    if store.pending.contains(device.udid) || device.transitioning {
                        message(device.booted ? "Shutting down…" : "Starting \(device.name)…", detail: nil)
                    } else if device.booted {
                        SimulatorScreen(udid: device.udid)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let problem = store.problem {
                            Text(problem)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    } else {
                        bootPrompt(device)
                    }
                }
            }
        }
    }

    /// The project's app: scheme menu + Run (Stop while it works), and
    /// a line saying where it got to.
    private func runRow(project: String, device: SimDeviceInfo) -> some View {
        let phase = runner.phase(project)
        let schemes = runner.schemes[project] ?? []
        let scheme = runner.scheme(for: project)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(schemes, id: \.self) { name in
                        Button(name) { runner.choose(name, for: project) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        LucideIcon("package", size: 14)
                        Text(scheme ?? "Reading schemes…")
                            .lineLimit(1)
                            .truncationMode(.tail)
                        LucideIcon("chevron-down", size: 12)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.text.opacity(0.05)))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(schemes.isEmpty || phase.busy)
                Spacer(minLength: 0)
                Button {
                    if phase.busy {
                        runner.stop(project)
                    } else {
                        runner.run(project: project, udid: device.udid, booted: device.booted)
                    }
                } label: {
                    HStack(spacing: 6) {
                        LucideIcon(phase.busy ? "square" : "play", size: 13)
                        Text(phase.busy ? "Stop" : "Run")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(phase.busy ? Theme.text : Theme.primaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(
                        phase.busy ? AnyShapeStyle(Theme.text.opacity(0.08)) : AnyShapeStyle(Theme.primaryFill)
                    ))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(scheme == nil || store.pending.contains(device.udid))
                .help(phase.busy ? "Stop" : "Build \(scheme ?? "the app") and open it on \(device.name)")
            }
            if let words = phase.words {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(words)
                        .font(.system(size: 12))
                        .foregroundStyle(isFailure(phase) ? Theme.textDanger : Theme.textSecondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                    if isFailure(phase) {
                        LinkButton(title: "Build log") {
                            NSWorkspace.shared.open(SimulatorRunner.logURL(project))
                        }
                    }
                }
            }
        }
    }

    private func isFailure(_ phase: SimulatorRunner.Phase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    @ViewBuilder
    private func androidContent(_ device: AndroidDeviceInfo) -> some View {
        if android.pending.contains(device.avd) {
            message(device.booted ? "Shutting down…" : "Starting \(device.name)…",
                    detail: device.booted ? nil : "Android takes a minute or so to boot.")
        } else if let serial = device.serial {
            AndroidScreen(serial: serial)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                Spacer()
                Text("\(device.name) isn't running.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                startButton { android.boot(device) }
                if let problem = android.problem {
                    Text(problem)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textDanger)
                        .multilineTextAlignment(.center)
                    LinkButton(title: "Emulator log") {
                        NSWorkspace.shared.open(AndroidStore.logURL(device.avd))
                    }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func startButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LucideIcon("play", size: 13)
                Text("Start")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.primaryText)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.primaryFill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func bootPrompt(_ device: SimDeviceInfo) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Text("\(device.name) isn't running.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            Button {
                store.boot(device.udid)
            } label: {
                HStack(spacing: 6) {
                    LucideIcon("play", size: 13)
                    Text("Start")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.primaryFill))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func message(_ title: String, detail: String?) -> some View {
        VStack(spacing: 6) {
            Spacer()
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// The live screen. The display view belongs to the store (one per
/// boot), so closing and reopening the panel reattaches it instead of
/// reconnecting.
private struct SimulatorScreen: NSViewRepresentable {
    let udid: String

    func makeNSView(context: Context) -> SimulatorScreenHost {
        let host = SimulatorScreenHost()
        host.show(SimulatorStore.shared.displayView(for: udid))
        return host
    }

    func updateNSView(_ host: SimulatorScreenHost, context: Context) {
        host.show(SimulatorStore.shared.displayView(for: udid))
    }

    static func dismantleNSView(_ host: SimulatorScreenHost, coordinator: ()) {
        host.show(nil)
    }
}

/// The Android screen: the store's stream for this boot, reattached
/// across panel opens like the iOS display view.
private struct AndroidScreen: NSViewRepresentable {
    let serial: String

    func makeNSView(context: Context) -> AndroidScreenHost {
        let host = AndroidScreenHost()
        host.show(AndroidStore.shared.session(for: serial))
        return host
    }

    func updateNSView(_ host: AndroidScreenHost, context: Context) {
        if host.session?.serial != serial || host.session?.ended == true {
            host.show(AndroidStore.shared.session(for: serial))
        }
    }

    static func dismantleNSView(_ host: AndroidScreenHost, coordinator: ()) {
        host.show(nil)
    }
}
