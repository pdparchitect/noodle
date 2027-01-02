// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Listed everywhere in this order: the four the welcome offers, then the rest, experimental last.
public enum HarnessProvider: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case codex
    case claudeCode = "claude-code"
    case muse
    case grokBuild = "grok-build"
    case fx
    case openCode = "opencode"
    case antigravity
    case copilot
    case devin
    case apple

    public var id: String { rawValue }

    public var isExperimental: Bool { self == .apple }

    /// Where Noodle runs the harness: on a Mac, every one; on Windows, those with a Windows build Noodle runs; on Linux,
    /// where noodled is Noodle, those its sandbox signs in to and runs. FX has no Windows build and Apple Intelligence
    /// is the Mac's own. OpenCode's sign-in and the login each bot is given still need the Mac's Agent Host.
    public var systems: Set<HarnessSystem> {
        switch self {
        case .claudeCode, .codex: [.macOS, .windows, .linux]
        // Devin and Antigravity have not been tried with a real install on Windows: where a login lands elsewhere than
        // the login's own folder, as Devin asking Windows for its folder or Antigravity keeping it in Credential Manager
        // would, the harness's card says so rather than offering Sign In again.
        case .muse, .grokBuild, .antigravity, .copilot, .devin: [.macOS, .windows]
        case .fx, .openCode, .apple: [.macOS]
        }
    }

    /// On for a new install, and offered by the welcome; the rest wait to be turned on in Settings.
    public var isOnByDefault: Bool { self == .codex || self == .claudeCode || self == .muse || self == .grokBuild }

    public var supportsAccountApps: Bool { self == .codex || self == .claudeCode }

    /// Whether the Agent Host can apply a separate restricted runtime policy.
    public var supportsRestrictedAccess: Bool {
        switch self {
        case .apple, .codex, .claudeCode, .fx, .grokBuild, .muse, .openCode, .antigravity, .copilot, .devin: return true
        }
    }

    /// Tells the harness not to report usage or errors to its maker, for bots outside the silo, which nothing else
    /// stops. DO_NOT_TRACK is the common signal, read by Claude Code and by the Bun runtime OpenCode is built on;
    /// the rest are the switches each executable reads itself. Codex reads only its configuration, so it is turned
    /// off in its arguments. Antigravity keeps its setting with the account and FX was found to report nothing,
    /// so neither has more to set. Copilot ignores DO_NOT_TRACK; its own switch was measured to stop its reports.
    /// Devin has no switch: whether it reports is a setting of the account, and its reports go to the same address
    /// as its model requests, so the silo cannot tell them apart either.
    public var reportingOffEnvironment: [String: String] {
        switch self {
        case .apple: [:]
        case .claudeCode: ["DO_NOT_TRACK": "1", "DISABLE_TELEMETRY": "1", "DISABLE_ERROR_REPORTING": "1"]
        case .grokBuild: ["DO_NOT_TRACK": "1", "DISABLE_TELEMETRY": "1", "DISABLE_ERROR_REPORTING": "1"]
        case .muse: ["DO_NOT_TRACK": "1", "TBH_DISABLE_TELEMETRY": "1"]
        case .copilot: ["DO_NOT_TRACK": "1", "COPILOT_TELEMETRY_DISABLED": "true"]
        case .codex, .fx, .openCode, .antigravity, .devin: ["DO_NOT_TRACK": "1"]
        }
    }

    /// The only addresses a siloed harness may open, through the Agent Host's proxy: its model services and the
    /// sign-in renewal it does itself. Telemetry, updaters, search and anything a tool asks for are refused. Claude
    /// Code, Codex, Muse Code, Antigravity, Copilot and Devin were measured running a turn; Grok Build, FX and OpenCode are the
    /// services their executables name. OpenCode reaches every model provider it ships with, whichever its login
    /// uses. A star stands for part of one name label. Apple Intelligence reaches nothing; a remote model adds its
    /// provider in the host.
    public func siloAllowlist(appsEnabled: Bool) -> Set<String> {
        let hosts: [String]
        switch self {
        case .claudeCode: hosts = ["api.anthropic.com"] + (appsEnabled ? ["mcp-proxy.anthropic.com"] : [])
        case .codex: hosts = ["chatgpt.com", "api.openai.com", "auth.openai.com"]
        case .muse: hosts = ["api.meta.ai"]
        case .antigravity: hosts = ["cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com",
                                    "oauth2.googleapis.com", "www.googleapis.com"]
        case .grokBuild: hosts = ["cli-chat-proxy.grok.com", "api.x.ai", "auth.x.ai", "accounts.x.ai"]
        // Copilot looks its account up on GitHub, then sends requests to its plan's own service.
        case .copilot: hosts = ["api.github.com", "api.githubcopilot.com", "api.individual.githubcopilot.com",
                                "api.business.githubcopilot.com", "api.enterprise.githubcopilot.com"]
        // Devin runs without its feature flags, plugins, update check and the search tool it downloads.
        case .devin: hosts = ["server.codeium.com"]
        case .fx: hosts = ["ai-gateway.vercel.sh", "api.vercel.com", "vercel.com", "api.typesafe.ai"]
        case .openCode: hosts = [
            "opencode.ai", "models.opencode.ai", "models.dev", "opencode.models.dev",
            "api.anthropic.com", "api.openai.com", "auth.openai.com", "chatgpt.com", "api.x.ai", "auth.x.ai", "api.meta.ai",
            "ai-gateway.vercel.sh", "openrouter.ai", "zenmux.ai", "api.cerebras.ai", "api.cohere.ai", "api.cohere.com",
            "api.deepinfra.com", "api.deepseek.com", "api.fireworks.ai", "api.groq.com", "api.kilo.ai", "api.llmgateway.io",
            "api.minimax.io", "api.mistral.ai", "api.moonshot.ai", "api.perplexity.ai", "api.poe.com", "api.together.xyz",
            "api.v0.dev", "api.venice.ai", "api.z.ai", "inference.baseten.co", "inference.do-ai.run",
            "integrate.api.nvidia.com", "gateway.ai.cloudflare.com", "api.cloudflare.com",
            // GitHub Copilot and GitLab Duo sign in through their forges.
            "api.githubcopilot.com", "api.github.com", "github.com", "gitlab.com", "cloud.gitlab.com",
            // Google Vertex AI and Gemini, with the token exchanges their credentials use.
            "generativelanguage.googleapis.com", "aiplatform.googleapis.com", "*-aiplatform.googleapis.com",
            "oauth2.googleapis.com", "sts.googleapis.com", "iamcredentials.googleapis.com",
            "cloudresourcemanager.googleapis.com",
            "*.openai.azure.com", "*.cognitiveservices.azure.com", "cognitiveservices.azure.com", "ai.azure.com",
            "bedrock-runtime.*.amazonaws.com", "bedrock-mantle.*.api.aws", "sts.amazonaws.com",
            "*.snowflakecomputing.com"]
        case .apple: hosts = []
        }
        return Set(hosts.map { $0 + ":443" })
    }

    /// ACP harnesses that report a saved session gone, which Kick then replaces from the conversation's history.
    public var recoversACPSessions: Bool { self == .grokBuild || self == .openCode || self == .copilot }

    /// Harnesses whose whole login lives in one relocatable configuration home.
    public var supportsProfiles: Bool { self != .apple }

    /// Harnesses a profile can sign in to Amazon Bedrock for, in place of the vendor's own login.
    public var supportsBedrock: Bool { [.claudeCode, .codex, .openCode].contains(self) }

    public var displayName: String {
        switch self {
        case .apple: return "Apple Intelligence"
        case .codex: return "Codex"
        case .claudeCode: return "Claude Code"
        case .fx: return "FX"
        case .grokBuild: return "Grok Build"
        case .muse: return "Muse Code"
        case .openCode: return "OpenCode"
        case .antigravity: return "Antigravity"
        case .copilot: return "Copilot"
        case .devin: return "Devin"
        }
    }

}

/// A system Noodle runs harnesses on.
public enum HarnessSystem: Hashable, Sendable {
    case macOS, windows, linux

    /// The one this build runs on.
    public static let current: HarnessSystem = {
        #if os(Windows)
        .windows
        #elseif os(Linux)
        .linux
        #else
        .macOS
        #endif
    }()
}

public struct HarnessInstallation: Identifiable, Codable, Hashable, Sendable {
    public let provider: HarnessProvider
    public let executablePath: String?

    public init(provider: HarnessProvider, executablePath: String?) {
        self.provider = provider
        self.executablePath = executablePath
    }

    public var id: String { provider.id }
    public var isAvailable: Bool { executablePath != nil }
    public var detail: String { isAvailable ? "Installed" : "Not installed" }
}

public struct HarnessEffort: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let description: String

    public init(id: String, description: String) {
        self.id = id
        self.description = description
    }

    public var displayName: String {
        switch id {
        case "xhigh": return "Extra High"
        default: return id.capitalized
        }
    }
}

public struct HarnessModel: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let description: String
    public let supportedEfforts: [HarnessEffort]
    public let defaultEffort: String
    public let isDefault: Bool
    /// Where the model runs or whose account it uses, shown as a badge beside its name.
    public let tag: String?

    public init(
        id: String,
        displayName: String,
        description: String,
        supportedEfforts: [HarnessEffort],
        defaultEffort: String,
        isDefault: Bool,
        tag: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.supportedEfforts = supportedEfforts
        self.defaultEffort = defaultEffort
        self.isDefault = isDefault
        self.tag = tag
    }
}

/// Claude Code does not expose its interactive `/model` picker as a machine-readable
/// command. Keep its standard model aliases available without duplicating the CLI's
/// changing version catalogue.
public enum ClaudeCodeCapabilities {
    public static let efforts = [
        HarnessEffort(id: "low", description: "Faster responses with less reasoning."),
        HarnessEffort(id: "medium", description: "Balanced reasoning."),
        HarnessEffort(id: "high", description: "More thorough reasoning."),
        HarnessEffort(id: "xhigh", description: "Extended reasoning for difficult work."),
        HarnessEffort(id: "max", description: "Maximum available reasoning effort.")
    ]

    public static let models: [HarnessModel] = [
        model("fable", "Fable", "The latest Fable model for the hardest, longest-running tasks."),
        model("opus", "Opus", "The latest Opus model for complex reasoning and large changes."),
        model("sonnet", "Sonnet", "The latest Sonnet model for everyday coding work.", isDefault: true),
        model("haiku", "Haiku", "The latest fast model for quick and mechanical work.")
    ]

    public static func isValidModelIdentifier(_ identifier: String) -> Bool {
        models.contains { $0.id == identifier }
    }

    private static func model(
        _ id: String,
        _ displayName: String,
        _ description: String,
        isDefault: Bool = false
    ) -> HarnessModel {
        HarnessModel(
            id: id,
            displayName: displayName,
            description: description,
            supportedEfforts: efforts,
            defaultEffort: "high",
            isDefault: isDefault
        )
    }
}

public struct HarnessDiscovery: Sendable {
    private let executableSearchDirectories: [URL]
    #if os(Windows)
    private let userProfile: URL?
    private let localAppData: URL?
    #else
    private let bundledAppleURL: URL
    private let applicationsDirectory: URL
    private let standaloneCodexURL: URL
    private let standaloneClaudeURL: URL
    private let standaloneFxURL: URL
    private let standaloneGrokURL: URL
    private let standaloneOpenCodeURL: URL
    private let standaloneMuseURL: URL
    private let standaloneAntigravityURL: URL
    private let standaloneCopilotURL: URL
    private let standaloneDevinURL: URL
    #endif
    private let managedHarnesses: ManagedHarnessStore?
    /// Where each harness is, when someone said so; then nothing else is looked for.
    private var fixed: [HarnessProvider: String]?
    #if NOODLE_DEV_HOOKS
    private let simulateNoHarnesses: Bool
    private var externalInstallChecks: Set<HarnessProvider> = []
    #endif

    public init(
        homeDirectory: URL = HarnessStorage.userHome,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        executableSearchDirectories: [URL]? = nil,
        applicationBundleURL: URL = Bundle.main.bundleURL,
        managedHarnesses: ManagedHarnessStore? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        #if NOODLE_DEV_HOOKS
        simulateNoHarnesses = environment["NOODLE_SIMULATE_NO_HARNESSES"] == "1"
        #endif
        self.managedHarnesses = managedHarnesses
        #if os(Windows)
        userProfile = environment["USERPROFILE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        localAppData = environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let path = environment["PATH"] ?? environment["Path"] ?? ""
        self.executableSearchDirectories = executableSearchDirectories ?? path.split(separator: ";").map {
            URL(fileURLWithPath: String($0), isDirectory: true)
        }
        #else
        self.applicationsDirectory = applicationsDirectory.standardizedFileURL
        self.bundledAppleURL = applicationBundleURL.appendingPathComponent("Contents/Helpers/NoodleAppleAgent")
        self.standaloneCodexURL = homeDirectory.appendingPathComponent(".codex/packages/standalone/current/bin/codex")
        self.standaloneClaudeURL = homeDirectory.appendingPathComponent(".local/bin/claude")
        self.standaloneFxURL = homeDirectory.appendingPathComponent(".local/bin/fx")
        self.standaloneGrokURL = homeDirectory.appendingPathComponent(".grok/bin/grok")
        self.standaloneOpenCodeURL = homeDirectory.appendingPathComponent(".opencode/bin/opencode")
        self.standaloneMuseURL = homeDirectory.appendingPathComponent(".local/bin/muse")
        self.standaloneAntigravityURL = homeDirectory.appendingPathComponent(".local/bin/agy")
        self.standaloneCopilotURL = homeDirectory.appendingPathComponent(".local/bin/copilot")
        self.standaloneDevinURL = homeDirectory.appendingPathComponent(".local/bin/devin")
        #if os(Linux)
        // Where Linux installers put a harness with everything it runs beside it, as a bot's sandbox needs: the
        // account's own folders first, as on a Mac, then the system's and Homebrew's, then the PATH. Version managers'
        // shims, as mise's, asdf's and Volta's, are left out: one starts the manager, which a bot's sandbox does not have.
        let path = (environment["PATH"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        self.executableSearchDirectories = executableSearchDirectories ?? [
            homeDirectory.appendingPathComponent(".local/bin", isDirectory: true),
            homeDirectory.appendingPathComponent(".npm-global/bin", isDirectory: true),
            homeDirectory.appendingPathComponent(".bun/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/bin", isDirectory: true),
            URL(fileURLWithPath: "/home/linuxbrew/.linuxbrew/bin", isDirectory: true)
        ] + path.filter { !$0.path.contains("/shims") && !$0.path.contains("/.volta/") }
        #else
        self.executableSearchDirectories = executableSearchDirectories ?? [
            homeDirectory.appendingPathComponent(".local/bin", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
        ]
        #endif
        #endif
    }

    /// Only these harnesses, where they are: a server's are named in its configuration.
    public init(fixed: [HarnessProvider: String], managedHarnesses: ManagedHarnessStore? = nil) {
        self.init(homeDirectory: URL(fileURLWithPath: "/nonexistent"), executableSearchDirectories: [],
                  managedHarnesses: managedHarnesses, environment: [:])
        self.fixed = fixed
    }

    public func discover() -> [HarnessInstallation] {
        HarnessProvider.allCases.map(discover)
    }

    public func allowsHostDiscovery(for provider: HarnessProvider) -> Bool {
        #if os(Windows)
        // Windows looks directly. There is no Mac Agent Host to ask about other installations.
        return false
        #elseif NOODLE_DEV_HOOKS
        return fixed == nil && (!simulateNoHarnesses || externalInstallChecks.contains(provider))
        #else
        return fixed == nil
        #endif
    }

    public func discover(_ provider: HarnessProvider) -> HarnessInstallation {
        #if NOODLE_DEV_HOOKS
        // Keep the override at discovery so startup, Settings, and refresh agree.
        // Apple's harness ships inside the app, so even a Mac without harnesses has it.
        if simulateNoHarnesses, provider != .apple {
            // Noodle's own copy stays visible: simulation is how its install flow is exercised.
            let own = externalInstallChecks.contains(provider) && managedHarnesses?.isPreferred(provider) != true
                ? standaloneCandidates(for: provider).first(where: isExecutable) : nil
            let executable = own ?? managedHarnesses?.executable(provider)
            return HarnessInstallation(provider: provider, executablePath: executable?.path)
        }
        #endif
        // The person's own installation wins over the copy Noodle installed, unless they chose Noodle's.
        if managedHarnesses?.isPreferred(provider) == true, let managed = managedHarnesses?.executable(provider) {
            return HarnessInstallation(provider: provider, executablePath: managed.path)
        }
        // A fixed path is kept as it was given.
        let own = fixed.map { $0[provider] } ?? ownExecutable(provider)?.path
        return HarnessInstallation(provider: provider, executablePath: own ?? managedHarnesses?.executable(provider)?.path)
    }

    /// The person's own installation, where this process can see it. The sandboxed app sees
    /// only some vendors' locations; the Agent Host reports the others.
    public func ownExecutable(_ provider: HarnessProvider) -> URL? {
        if let fixed { return fixed[provider].map { URL(fileURLWithPath: $0) } }
        return executableCandidates(for: provider).first(where: isExecutable)
    }

    /// Noodle's copy goes once the person installs their own, unless they chose to keep
    /// Noodle's. Call before any bot starts, so none is running from it.
    public func removeSupersededManagedHarnesses() {
        guard let managedHarnesses else { return }
        for provider in HarnessProvider.allCases where managedHarnesses.executable(provider) != nil && !managedHarnesses.isPreferred(provider) {
            if discover(provider).isAvailable, !managedHarnesses.manages(discover(provider)) {
                try? managedHarnesses.remove(provider)
            }
        }
    }

    #if NOODLE_DEV_HOOKS
    /// Explicitly checking a completed external install never enables app-bundled fallbacks.
    public mutating func checkExternalInstallationDuringSimulation(_ provider: HarnessProvider) {
        externalInstallChecks.insert(provider)
    }
    #endif

    private func executableCandidates(for provider: HarnessProvider) -> [URL] {
        #if os(Windows)
        return standaloneCandidates(for: provider)
        #else
        switch provider {
        case .apple: return [bundledAppleURL]
        case .codex:
            return standaloneCandidates(for: provider) + [
                applicationsDirectory.appendingPathComponent("ChatGPT.app/Contents/Resources/codex"),
                applicationsDirectory.appendingPathComponent("Codex.app/Contents/Resources/codex")
            ]
        case .claudeCode, .fx, .grokBuild, .muse, .openCode, .antigravity, .copilot, .devin:
            return standaloneCandidates(for: provider)
        }
        #endif
    }

    private func standaloneCandidates(for provider: HarnessProvider) -> [URL] {
        #if os(Windows)
        // PATH is the one Noodle started with. Check the vendor's folder first on every lookup, even
        // for a harness installed since then. Muse's self-updating launcher is never a candidate.
        func programs(_ root: URL?, _ folder: String, _ name: String) -> [URL] {
            let installer = root.map { [$0.appendingPathComponent(folder, isDirectory: true)] } ?? []
            return (installer + executableSearchDirectories).map { $0.appendingPathComponent(name, isDirectory: false) }
        }
        switch provider {
        case .codex: return programs(localAppData, "Programs/OpenAI/Codex/bin", "codex.exe")
        case .claudeCode: return programs(userProfile, ".local/bin", "claude.exe")
        case .grokBuild: return programs(userProfile, ".grok/bin", "grok.exe")
        case .antigravity: return programs(localAppData, "agy/bin", "agy.exe")
        case .copilot: return programs(localAppData, "GitHubCopilotCLI", "copilot.exe")
        case .devin: return programs(localAppData, "devin/cli/bin", "devin.exe")
        case .muse:
            guard let directory = localAppData?.appendingPathComponent("Programs/muse", isDirectory: true),
                  let native = try? MuseExecutableTrust.native(in: directory) else { return [] }
            return [native]
        case .apple, .fx, .openCode: return []
        }
        #else
        switch provider {
        case .apple: return []
        // The package location is accessible through the existing ~/.codex grant,
        // even when the sandbox cannot traverse the shell's ~/.local/bin symlink.
        case .codex: return [standaloneCodexURL] + executableSearchDirectories.map { $0.appendingPathComponent("codex") }
        case .claudeCode:
            return [standaloneClaudeURL] + executableSearchDirectories
                .map { $0.appendingPathComponent("claude") }
                .filter { $0.standardizedFileURL != standaloneClaudeURL.standardizedFileURL }
        case .fx: return [standaloneFxURL]
        case .grokBuild: return [standaloneGrokURL]
        case .muse: return [standaloneMuseURL]
        case .openCode: return [standaloneOpenCodeURL]
        case .antigravity: return [standaloneAntigravityURL]
        case .copilot: return [standaloneCopilotURL]
        case .devin: return [standaloneDevinURL]
        }
        #endif
    }

    private func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) &&
            !isDirectory.boolValue &&
            FileManager.default.isExecutableFile(atPath: url.path)
    }
}

public enum AgentRuntimePhase: String, Codable, Hashable, Sendable {
    case offline
    case starting
    case ready
    case working
    case failed
}

/// Actionable failures supplied by the adapter, never inferred from display text.
public enum AgentRuntimeFailure: Codable, Hashable, Sendable {
    case missingSession(String)
    case usageLimit
    case authenticationRequired
    case recoveryFailed
    /// The model's safeguards stopped a response; the bot waits for Kick or a new session.
    case safetyStop
    /// Amazon Bedrock refused the bot's model for this AWS account; another model has to be chosen.
    case modelUnavailable
}

public struct AgentRuntimeSnapshot: Codable, Hashable, Sendable {
    public let agentID: UUID
    public var phase: AgentRuntimePhase
    public var detail: String
    public var processIdentifier: Int32?
    public var failure: AgentRuntimeFailure?
    /// First connection retry in the current episode; repeated errors do not advance it.
    public var reconnectingSince: Date?
    /// When the harness said its usage comes back, for a usage limit; nil when it did not say.
    public var usageResetsAt: Date?
    /// For a start refused before it reached the harness, because the harness already refused
    /// the login and nobody has signed in since: when that refusal lapses.
    public var signInRefusedUntil: Date?
    /// For a usage limit: the login the bot would have continued on, had it been signed in.
    public var fallbackNeedsSignIn: String?

    public var canKick: Bool { phase == .failed || reconnectingSince != nil }

    /// Why a bot waits for Kick, in a few words for its sidebar row and conversation; nil while it does not.
    public var pauseSummary: String? {
        guard phase == .failed else { return nil }
        switch failure {
        case .recoveryFailed: return "Paused: recovery interrupted"
        case .missingSession: return "Paused: session missing"
        case .usageLimit: return "Paused: " + (fallbackNeedsSignIn.map { "\($0) needs sign-in · " } ?? "") + "usage limit reached"
        case .authenticationRequired: return "Paused: sign-in needed"
        case .safetyStop: return "Paused: safety stop"
        case .modelUnavailable: return "Paused: model unavailable"
        case nil: return "Stopped"
        }
    }

    public init(
        agentID: UUID,
        phase: AgentRuntimePhase,
        detail: String,
        processIdentifier: Int32? = nil,
        failure: AgentRuntimeFailure? = nil,
        reconnectingSince: Date? = nil,
        usageResetsAt: Date? = nil,
        signInRefusedUntil: Date? = nil
    ) {
        self.agentID = agentID
        self.phase = phase
        self.detail = detail
        self.processIdentifier = processIdentifier
        self.failure = failure
        self.reconnectingSince = reconnectingSince
        self.usageResetsAt = usageResetsAt
        self.signInRefusedUntil = signInRefusedUntil
    }
}

public enum AgentSleepPolicy {
    public static func shouldPreventIdleSleep(
        enabled: Bool,
        phases: some Sequence<AgentRuntimePhase>
    ) -> Bool {
        enabled && phases.contains(.working)
    }
}

extension HarnessProvider {
    /// Where the harness keeps its account inside a home, such as a profile's or a bot's: one table for profiles,
    /// bots' logins and their sandboxes, on the Mac and the server alike. Nil for one without an account.
    public var accountFolder: String? {
        switch self {
        case .codex: ".codex"
        case .claudeCode: ".claude"
        case .fx: ".fx"
        case .grokBuild: ".grok"
        case .muse: ".config/muse"
        case .openCode: ".local/share/opencode"
        case .antigravity: ".gemini/antigravity-cli"
        case .copilot: ".copilot"
        #if os(Windows)
        // Where APPDATA points, as Devin keeps it on Windows.
        case .devin: "AppData/Roaming/devin"
        #else
        case .devin: ".local/share/devin"
        #endif
        default: nil
        }
    }
}
