import Foundation

/// One entry in the composer's model menu — the harness decides which CLI
/// the send runs, the arg rides its --model flag (nil = that CLI's default).
/// `effort` is the reasoning-effort level riding alongside (nil = the
/// model's default): `--effort` for Claude, `model_reasoning_effort` for
/// Codex.
/// How much a chat's agent may do without asking, mapped onto each CLI's
/// own controls: claude's `--permission-mode` (a spawn flag — changing it
/// respawns, like a model change), codex's per-turn approvalPolicy +
/// sandboxPolicy.
public enum ChatPermissionMode: String, CaseIterable, Hashable, Sendable {
    case ask, edits, auto, full

    public var label: String {
        switch self {
        case .ask: "Ask first"
        case .edits: "Allow edits"
        case .auto: "Auto mode"
        case .full: "Full access"
        }
    }

    public var detail: String {
        switch self {
        case .ask: "Approve edits and commands as they come"
        case .edits: "Edits run free; risky commands still ask"
        case .auto: "Claude judges each step; only risky ones ask"
        case .full: "No sandbox, no questions"
        }
    }

    /// The modes a harness offers. Auto is Claude Code's own mode
    /// (`--permission-mode auto`, its classifier deciding per step);
    /// the other CLIs have no equivalent.
    public static func offered(for harness: ChatHarness) -> [ChatPermissionMode] {
        harness == .claude ? allCases : allCases.filter { $0 != .auto }
    }
}

public struct ChatModelChoice: Hashable, Sendable {
    public let label: String
    public let harness: ChatHarness
    public let arg: String?
    public var effort: String? = nil
    public var permission: ChatPermissionMode = .ask
    /// Local-engine provider id (`LocalModelStore.mlxProviderID`) — makes
    /// the codex spawn carry the provider's config override and the thread
    /// start with `modelProvider`. nil = the harness's cloud default.
    public var provider: String? = nil

    /// The shipped defaults. `claude`/`openAI` start as these and are
    /// overlaid by `ModelCatalog` (menu ▸ Refresh Model List): the repo's
    /// curated models.json plus anything newer models.dev lists — a new
    /// model needs no app update, and usually no JSON edit either.
    public static let claudeDefaults: [ChatModelChoice] = [
        .init(label: "Fable 5", harness: .claude, arg: "fable"),
        .init(label: "Opus 5", harness: .claude, arg: "opus"),
        .init(label: "Sonnet 5", harness: .claude, arg: "sonnet"),
        .init(label: "Haiku 4.5", harness: .claude, arg: "haiku"),
    ]
    public static let openAIDefaults: [ChatModelChoice] = [
        .init(label: "GPT-6 Astra", harness: .codex, arg: "gpt-6-astra"),
        .init(label: "GPT-5.6 Sol", harness: .codex, arg: "gpt-5.6-sol"),
        .init(label: "GPT-5.6 Terra", harness: .codex, arg: "gpt-5.6-terra"),
        .init(label: "GPT-5.6 Luna", harness: .codex, arg: "gpt-5.6-luna"),
        .init(label: "GPT-5.5", harness: .codex, arg: "gpt-5.5"),
    ]
    @MainActor public static var claude: [ChatModelChoice] = claudeDefaults
    @MainActor public static var openAI: [ChatModelChoice] = openAIDefaults

    /// A local MLX Core model — runs through codex against the local
    /// server, so everything downstream (streaming, approvals, resume)
    /// is the codex path.
    public static func mlx(_ model: String) -> ChatModelChoice {
        .init(label: LocalModelStore.displayName(model), harness: .codex,
              arg: model, provider: LocalModelStore.mlxProviderID)
    }

    /// Effort levels each CLI accepts, as (menu label, flag value).
    public static func efforts(for harness: ChatHarness) -> [(label: String, arg: String)] {
        switch harness {
        case .claude: [
            ("Low", "low"), ("Medium", "medium"), ("High", "high"),
            ("XHigh", "xhigh"), ("Max", "max"),
        ]
        case .codex: [
            ("Minimal", "minimal"), ("Low", "low"), ("Medium", "medium"),
            ("High", "high"), ("XHigh", "xhigh"),
        ]
        // ACP harnesses choose model/effort by the model id itself (Pro
        // vs Flash, Grok 4 vs Fast); no separate effort flag. (Pi has
        // thinking levels as ACP session modes — not wired yet.)
        case .gemini, .grok, .pi: []
        }
    }

    /// The level in force when the user hasn't picked one — each CLI's own
    /// default, named explicitly so the chip always shows a real level
    /// (there is no "Default" entry; what's displayed is what's sent).
    public static func defaultEffort(for harness: ChatHarness) -> String? {
        switch harness {
        case .claude: "high"
        case .codex: "medium"
        case .gemini, .grok, .pi: nil
        }
    }

    /// Same model, one harness's effort levels only carry to that harness.
    /// Local models take no effort level — the local server decides.
    public func applying(effort chosen: String?, permission mode: ChatPermissionMode) -> ChatModelChoice {
        var out = self
        out.effort = provider == nil ? chosen.flatMap { pick in
            Self.efforts(for: harness).contains { $0.arg == pick } ? pick : nil
        } : nil
        out.permission = mode
        return out
    }

    @MainActor
    public static func fallback(for harness: ChatHarness) -> ChatModelChoice {
        switch harness {
        case .codex: openAI[0]
        case .gemini: providerFallback(.gemini)
        case .grok: providerFallback(.grok)
        case .claude: claude[0]
        case .pi: claude[0].piEquivalent ?? claude[0]
        }
    }

    /// Pi model ids (`provider/model-id`) for the models Houston already
    /// lists, keyed by (native harness/provider, native arg). VERIFIED
    /// against pi's live catalog (session/new options dump, 2026-09-16) —
    /// only ids actually present are mapped, which is why Grok and
    /// DeepSeek entries are absent (pi carries grok-4.3+ / deepseek-v4,
    /// not Houston's grok-4 / deepseek-chat generation).
    private static let piModelIDs: [String: String] = [
        "claude:fable": "anthropic/claude-fable-5",
        "claude:opus": "anthropic/claude-opus-5",
        "claude:sonnet": "anthropic/claude-sonnet-5",
        "claude:haiku": "anthropic/claude-haiku-4-5",
        "codex:gpt-6-astra": "openai/gpt-6-astra",
        "codex:gpt-5.6-sol": "openai/gpt-5.6-sol",
        "codex:gpt-5.6-terra": "openai/gpt-5.6-terra",
        "codex:gpt-5.6-luna": "openai/gpt-5.6-luna",
        "codex:gpt-5.5": "openai/gpt-5.5",
        "gemini:gemini-2.5-pro": "google/gemini-2.5-pro",
        "gemini:gemini-2.5-flash": "google/gemini-2.5-flash",
    ]

    private var piMapKey: String? {
        // Local-engine models never route through pi; cloud codex only.
        guard provider == nil || harness.isACP else { return nil }
        guard let arg else { return nil }
        switch harness {
        case .claude: return "claude:" + arg
        case .codex: return provider == nil ? "codex:" + arg : nil
        case .gemini: return "gemini:" + arg
        case .grok: return "grok:" + arg
        case .pi: return nil
        }
    }

    /// This model, run through Pi instead of its native CLI — nil when
    /// pi's catalog doesn't carry it (see `piModelIDs`).
    public var piEquivalent: ChatModelChoice? {
        guard harness != .pi else { return self }
        guard let key = piMapKey, let id = Self.piModelIDs[key] else { return nil }
        return ChatModelChoice(
            label: label, harness: .pi, arg: id,
            effort: nil, permission: permission
        )
    }

    /// A Pi-harness model, back on its native CLI — the reverse of
    /// `piEquivalent`, matched through the same table.
    @MainActor public var nativeEquivalent: ChatModelChoice? {
        guard harness == .pi, let arg else { return nil }
        let candidates = Self.claude + Self.openAI
            + ChatProvider.cloud.flatMap { provider in
                provider.models.map {
                    ChatModelChoice(
                        label: $0.label, harness: provider.harness,
                        arg: $0.arg, provider: provider.id
                    )
                }
            }
        guard var native = candidates.first(where: {
            $0.piMapKey.flatMap { Self.piModelIDs[$0] } == arg
        }) else { return nil }
        native.permission = permission
        return native
    }

    private static func providerFallback(_ provider: ChatProvider) -> ChatModelChoice {
        ChatModelChoice(
            label: provider.models[0].label, harness: provider.harness,
            arg: provider.models[0].arg, provider: provider.id
        )
    }

    // MARK: Per-project default

    /// The project's default model (composer menu ▸ "Default for
    /// <project>"), resolved against the CURRENT catalogs so a refreshed
    /// list or a signed-out provider can't hand back a dead choice. nil
    /// when none is set or it no longer resolves.
    @MainActor
    public static func projectDefault(for path: String) -> ChatModelChoice? {
        guard let stored = ChatEngine.readProjectDefault(path),
              let harnessRaw = stored["harness"],
              let harness = ChatHarness(rawValue: harnessRaw),
              let arg = stored["arg"] else { return nil }
        return resolve(harness: harness, arg: arg, provider: stored["provider"])
    }

    @MainActor
    public static func setProjectDefault(_ choice: ChatModelChoice?, for path: String) {
        if let choice, let arg = choice.arg {
            var stored = ["harness": choice.harness.rawValue, "arg": arg]
            if let provider = choice.provider { stored["provider"] = provider }
            ChatEngine.writeProjectDefault(path, stored)
        } else {
            ChatEngine.writeProjectDefault(path, nil)
        }
    }

    // MARK: Per-chat memory

    /// The model this chat was last sent on or picked in, resolved
    /// against the current catalogs (same rule as the project default),
    /// with its effort and permission restored.
    @MainActor
    public static func remembered(for file: String) -> ChatModelChoice? {
        guard let stored = ChatMetaStore.shared.models[file],
              let harnessRaw = stored["harness"],
              let harness = ChatHarness(rawValue: harnessRaw),
              let arg = stored["arg"],
              let base = resolve(harness: harness, arg: arg, provider: stored["provider"])
        else { return nil }
        return base.applying(
            effort: stored["effort"],
            permission: stored["permission"].flatMap(ChatPermissionMode.init) ?? .ask
        )
    }

    @MainActor
    public static func remember(_ choice: ChatModelChoice, for file: String) {
        guard let arg = choice.arg else { return }
        var stored = [
            "harness": choice.harness.rawValue, "arg": arg,
            "permission": choice.permission.rawValue,
        ]
        if let provider = choice.provider { stored["provider"] = provider }
        if let effort = choice.effort { stored["effort"] = effort }
        ChatMetaStore.shared.setModel(stored, for: file)
    }

    /// Whether `choice` IS the project's default — arg + harness +
    /// provider identity, not the whole value (effort and permission are
    /// per-message and never part of the default).
    public func matchesDefault(_ other: ChatModelChoice) -> Bool {
        harness == other.harness && arg == other.arg && provider == other.provider
    }

    /// The live catalog entry for a stored (harness, arg, provider).
    @MainActor
    private static func resolve(
        harness: ChatHarness, arg: String, provider: String?
    ) -> ChatModelChoice? {
        if let provider {
            if provider == LocalModelStore.mlxProviderID {
                return LocalModelStore.shared.mlxModels.contains(arg) ? .mlx(arg) : nil
            }
            guard let cloud = ChatProvider.cloud.first(where: { $0.id == provider }),
                  let m = cloud.models.first(where: { $0.arg == arg }) else { return nil }
            return ChatModelChoice(
                label: m.label, harness: cloud.harness, arg: m.arg, provider: cloud.id
            )
        }
        let list: [ChatModelChoice] = switch harness {
        case .claude: claude
        case .codex: openAI
        case .pi: claude.compactMap(\.piEquivalent) + openAI.compactMap(\.piEquivalent)
        case .gemini, .grok: []
        }
        return list.first { $0.arg == arg && $0.harness == harness }
    }

    /// The flags this choice adds to its CLI invocation. Codex takes
    /// effort as a config override; the unquoted value reaches it intact
    /// (a non-TOML value is used as a literal string).
    public var cliFlags: String {
        var out = ""
        if let arg { out += " --model \(arg)" }
        if let effort {
            out += harness == .claude
                ? " --effort \(effort)"
                : " -c model_reasoning_effort=\(effort)"
        }
        return out
    }

    public init(label: String, harness: ChatHarness, arg: String?, effort: String? = nil, permission: ChatPermissionMode = .ask, provider: String? = nil) {
        self.label = label
        self.harness = harness
        self.arg = arg
        self.effort = effort
        self.permission = permission
        self.provider = provider
    }
}
