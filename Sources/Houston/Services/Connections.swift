import HoustonChatUI
import HoustonChatEngine
import AppKit
import Foundation

extension Notification.Name {
    /// Open the Connections dialog. userInfo: `path` (the project the
    /// sign-in terminal should use) and optionally `service` (a
    /// `ServiceID` raw value to put first).
    static let houstonOpenConnections = Notification.Name("houstonOpenConnections")
}

/// A service a chat's model runs through, and so a sign-in the user can
/// be missing (2026-12-14).
enum ServiceID: String, CaseIterable, Identifiable {
    case claude, openai, grok, gemini, deepseek, pi

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .openai: "OpenAI"
        case .grok: "Grok"
        case .gemini: "Gemini"
        case .deepseek: "DeepSeek"
        case .pi: "Pi"
        }
    }

    /// What signing in unlocks, in the user's terms.
    var unlocks: String {
        switch self {
        case .claude: "Claude models"
        case .openai: "GPT models, through Codex"
        case .grok: "Grok models, through Grok Build"
        case .gemini: "Gemini models, through the Gemini CLI"
        case .deepseek: "DeepSeek models"
        case .pi: "Any model, through Pi"
        }
    }

    /// How the sign-in goes.
    var method: String {
        switch self {
        case .claude, .openai, .grok: "Browser sign-in, in the terminal"
        case .gemini: "Google sign-in in the browser, or an API key"
        case .deepseek: "API key"
        case .pi: "Set up in the terminal"
        }
    }

    /// The command-line tool the service's chats run through.
    var binary: String {
        switch self {
        case .claude: "claude"
        case .openai, .deepseek: "codex"
        case .grok: "grok"
        case .gemini: "gemini"
        case .pi: "pi-acp"
        }
    }

    /// The sign-in runs in a Houston terminal, which the app switches to.
    var usesTerminal: Bool {
        switch self {
        case .claude, .openai, .grok, .pi: true
        case .gemini, .deepseek: false
        }
    }
}

/// Which services are signed in, and the way in for each. One place for
/// what used to be scattered across the model menu, the composer's
/// signed-out row and the failed-turn card.
@MainActor
final class ConnectionStore: ObservableObject {
    static let shared = ConnectionStore()

    /// Bumped by `recheck`, so views that read `connected` re-render.
    @Published private(set) var tick = 0
    /// binary name → on this Mac. Missing until the first probe answers.
    @Published private(set) var installed: [String: Bool] = [:]
    private var probing = false

    /// nil = not probed yet.
    func isInstalled(_ service: ServiceID) -> Bool? { installed[service.binary] }

    /// Look for each tool (a login-shell lookup each, so off the main
    /// thread and one pass at a time).
    func probeInstalled() {
        guard !probing else { return }
        probing = true
        let names = Array(Set(ServiceID.allCases.map(\.binary)))
        Task.detached(priority: .utility) {
            var found: [String: Bool] = [:]
            for name in names { found[name] = AgentTransport.resolveBinary(name) != nil }
            let result = found
            await MainActor.run {
                self.probing = false
                if result != self.installed { self.installed = result }
                self.tick += 1
            }
        }
    }

    /// The command that installs the service's tool, shown as it runs in
    /// the terminal.
    func installCommand(for service: ServiceID) -> String? {
        switch service {
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash"
        case .openai, .deepseek: TerminalSessionManager.shared.installCommand(for: .codex)
        case .gemini: TerminalSessionManager.shared.installCommand(for: .gemini)
        case .grok: "curl -fsSL https://x.ai/cli/install.sh | bash"
        case .pi: "npm install -g @earendil-works/pi-coding-agent pi-acp"
        }
    }

    func install(_ service: ServiceID, project: String) {
        guard let command = installCommand(for: service) else { return }
        PromptDelivery.runCommand(command, project: project)
        // Keep looking until it shows up.
        Task {
            for _ in 0..<40 {
                try? await Task.sleep(for: .seconds(5))
                probeInstalled()
                if isInstalled(service) == true { return }
            }
        }
    }

    /// The service a model needs, or nil when it needs none (a local
    /// model).
    func service(for model: ChatModelChoice) -> ServiceID? {
        if let provider = model.provider {
            switch provider {
            case ChatProvider.grok.id: return .grok
            case ChatProvider.gemini.id: return .gemini
            case ChatProvider.deepseek.id: return .deepseek
            default: return nil
            }
        }
        switch model.harness {
        case .claude: return .claude
        case .codex: return .openai
        case .gemini: return .gemini
        case .grok: return .grok
        case .pi: return .pi
        }
    }

    /// nil = not known yet (Claude's first check is still out).
    func connected(_ service: ServiceID) -> Bool? {
        let auth = ProviderAuthStore.shared
        switch service {
        case .claude: return ClaudeAuthStore.shared.loggedIn
        case .openai: return auth.codexSignedIn
        case .grok: return auth.signedIn(ChatProvider.grok.id)
        case .gemini: return auth.signedIn(ChatProvider.gemini.id)
        case .deepseek: return auth.signedIn(ChatProvider.deepseek.id)
        case .pi:
            let file = NSHomeDirectory() + "/.pi/agent/auth.json"
            let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int ?? 0
            // `{}` is an empty store; any key Houston holds rides Pi's
            // spawn env too.
            return size > 4 || !auth.keys.isEmpty
        }
    }

    /// The model's service when it can't run yet: its tool is missing, or
    /// it is signed out. nil when it is ready (or not known to be not).
    func blocked(for model: ChatModelChoice) -> ServiceID? {
        guard let service = service(for: model) else { return nil }
        return isInstalled(service) == false || connected(service) == false ? service : nil
    }

    /// Look again (a CLI may have written its credentials since).
    /// Claude's answer costs a `claude auth status` process, so it is
    /// only asked for on request; the rest are file checks.
    func recheck(includeClaude: Bool = false) {
        ProviderAuthStore.shared.recheckCLICredentials()
        if includeClaude { ClaudeAuthStore.shared.noteAuthFailure() }
        tick += 1
    }

    /// Start the sign-in for a service.
    func connect(_ service: ServiceID, project: String) {
        let auth = ProviderAuthStore.shared
        switch service {
        case .claude: ClaudeAuthStore.shared.signIn(project: project)
        case .openai: PromptDelivery.login(.codex, project: project)
        case .grok: PromptDelivery.login(.grok, project: project)
        case .pi: PromptDelivery.login(.pi, project: project)
        case .gemini: auth.signInGemini()
        case .deepseek: auth.beginSignIn(ChatProvider.deepseek)
        }
    }

    /// Ask for the Connections dialog, optionally with one service first.
    static func present(project: String, service: ServiceID? = nil) {
        var info: [String: Any] = ["path": project]
        if let service { info["service"] = service.rawValue }
        NotificationCenter.default.post(name: .houstonOpenConnections, object: nil, userInfo: info)
    }
}
