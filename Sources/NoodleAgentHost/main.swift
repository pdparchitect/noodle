import Darwin
import Foundation
import ProductIdentity
import Security
import NoodleCore
import NoodleAgentBridge

private enum HostPaths {
    static var application: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    static var apple: URL { application.appendingPathComponent("Contents/Helpers/NoodleAppleAgent") }
    static var appleModels: URL {
        storage.appendingPathComponent("AppleModels", isDirectory: true)
    }
    /// Where harnesses are installed and keep their logins, as the app's own storage decides.
    static let home: URL = HarnessStorage.accountHome(applicationSupport: applicationSupport)

    /// The Keychain a bot's login comes from: its profile's own item, never one of the
    /// person's, which belong to their own harness.
    static func loginSecret(_ profile: HarnessProfile?) -> (String, String) throws -> Data? {
        profile.map { profiles.loginSecret($0) } ?? { _, _ in nil }
    }

    /// Where Noodle's renewal of that login goes back to, so a bot with extended access,
    /// which reads the item itself, is not left holding the token the renewal spent.
    /// A Hub runs bots for other people, who must not change a login in its Keychain.
    static func loginWriter(_ profile: HarnessProfile?) -> ((String, String, Data) throws -> Void)? {
        guard Bundle.main.object(forInfoDictionaryKey: "NoodleHostServesOtherPeople") as? Bool != true else { return nil }
        return profile.flatMap { profiles.loginWriter($0) }
    }

    /// The account environment pointed at a harness's default profile, for the checks
    /// that read the login of a bot without a profile.
    static func defaultEnvironment(_ provider: HarnessProvider) throws -> [String: String] {
        profiles.environment(try profiles.defaultProfile(provider), over: accountEnvironment)
    }

    static func executable(_ path: String, provider: HarnessProvider) throws -> URL {
        // A harness Noodle installed is held to the same vendor signature, in Noodle's storage.
        if let managed = try managedHarnesses.trustedExecutable(at: path, provider: provider) { return managed }
        switch provider {
        case .apple:
            guard let requirement = AgentHostIdentity.requirement(for: AgentHostIdentity.application + ".apple-agent") else {
                throw HostError("Apple harness signing configuration is missing.")
            }
            return try AppleExecutableTrust.executable(at: path, application: application, requirement: requirement)
        case .codex: return try CodexExecutableTrust.executable(at: path, home: home)
        case .claudeCode: return try ClaudeExecutableTrust.executable(at: path, home: home)
        case .fx: return try FxExecutableTrust.executable(at: path, home: home)
        case .grokBuild: return try GrokExecutableTrust.executable(at: path, home: home)
        case .muse: return try MuseExecutableTrust.executable(at: path, home: home)
        case .openCode: return try OpenCodeExecutableTrust.executable(at: path, home: home)
        case .antigravity: return try AntigravityExecutableTrust.executable(at: path, home: home)
        case .copilot: return try CopilotExecutableTrust.executable(at: path, home: home)
        case .devin: return try DevinExecutableTrust.executable(at: path, home: home)
        }
    }

    /// Set in the host's own Info.plist by an app whose restricted bots are siloed: they reach the network only
    /// through this host's proxy, to the addresses their harness lists. Unrestricted bots are left as they are.
    static var silo: Bool { Bundle.main.object(forInfoDictionaryKey: "NoodleHarnessSilo") as? Bool == true }

    static let egressLog = ProductLog(.runtime, .audit)

    static var container: URL {
        HarnessStorage.systemHome.appendingPathComponent("Library/Containers/\(AgentHostIdentity.application)", isDirectory: true)
    }

    static var applicationSupport: URL {
        container.appendingPathComponent("Data/Library/Application Support", isDirectory: true)
    }

    /// The app's storage: its bots, the harnesses it installed and their profiles.
    static let storage: URL = HarnessStorage.dataRoot(applicationSupport: applicationSupport)

    static var accountEnvironment: [String: String] {
        [
            "HOME": home.path,
            "USER": NSUserName(), "LOGNAME": NSUserName(),
            "PATH": RestrictedAgentSandbox.searchPath(home: home),
            "TMPDIR": NSTemporaryDirectory()
        ]
    }

    static var profiles: HarnessProfileStore {
        HarnessProfileStore(root: storage)
    }

    static var managedHarnesses: ManagedHarnessStore {
        ManagedHarnessStore(root: storage)
    }

    /// The copy Noodle installed, verified, for inspections that otherwise look
    /// only at the vendor's own location.
    static func managedExecutable(_ provider: HarnessProvider) throws -> URL? {
        guard let path = managedHarnesses.executable(provider)?.path else { return nil }
        return try managedHarnesses.trustedExecutable(at: path, provider: provider)
    }

    static func workspace(_ id: String) throws -> URL {
        guard let uuid = UUID(uuidString: id) else { throw HostError("Invalid bot identifier.") }
        let root = storage.appendingPathComponent("Agents", isDirectory: true).resolvingSymlinksInPath()
        let layout = AgentStorageLayout(package: root.appendingPathComponent(uuid.uuidString.lowercased(), isDirectory: true))
        try layout.validate()
        return layout.workspace
    }
}

private struct HostError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func isolateProcessGroup() throws {
    // Foundation Process already creates a process group on macOS. setsid()
    // fails with EPERM for its leader, so retain that group or create one
    // explicitly when invoked by a launcher that does not provide it.
    if getpgrp() != getpid(), setpgid(0, 0) != 0 {
        throw HostError("Could not isolate the runtime process group: \(String(cString: strerror(errno)))")
    }
    guard getpgrp() == getpid() else { throw HostError("The runtime process group is not isolated.") }
}

// Fixed startup regression probe: no workspace, credentials, or model access.
if CommandLine.arguments == [CommandLine.arguments[0], "--check-process-group"] {
    do {
        try isolateProcessGroup()
        print("\(getpid()) \(getpgrp())")
        exit(0)
    } catch {
        fputs("\(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

func harnessChildArguments(provider: HarnessProvider, executablePath: String, agentID: String,
                           sessionID: String?, resumeSession: Bool, model: String?, effort: String?,
                           restricted: Bool, appsEnabled: Bool, profile: HarnessProfile?, egressPort: UInt16?) -> [String] {
    ["--harness-child", provider.rawValue, executablePath, agentID, sessionID ?? "", resumeSession ? "1" : "0",
     model ?? "", effort ?? "", restricted ? "restricted" : "autonomous", appsEnabled ? "1" : "0",
     profile?.id.uuidString ?? "", egressPort.map { "\($0)" } ?? ""]
}

func harnessChildProfile(_ argument: String, provider: HarnessProvider, profiles: HarnessProfileStore) throws -> HarnessProfile? {
    if argument.isEmpty, !provider.supportsProfiles { return nil }
    guard let id = UUID(uuidString: argument) else { throw HostError("Invalid profile identifier.") }
    return try profiles.validated(id, for: provider)
}

// The child creates a dedicated process group before starting the harness. Disabling
// extended access terminates this group, including ordinary tool descendants.
if CommandLine.arguments.count == 13, CommandLine.arguments[1] == "--harness-child" {
    do {
        guard let provider = HarnessProvider(rawValue: CommandLine.arguments[2]) else {
            throw HostError("Unsupported harness.")
        }
        let executable = try HostPaths.executable(CommandLine.arguments[3], provider: provider)
        let workspace = try HostPaths.workspace(CommandLine.arguments[4])
        let sessionID = CommandLine.arguments[5].isEmpty ? nil : UUID(uuidString: CommandLine.arguments[5])
        let resumeSession = CommandLine.arguments[6] == "1"
        let model = CommandLine.arguments[7].isEmpty ? nil : CommandLine.arguments[7]
        let effort = CommandLine.arguments[8].isEmpty ? nil : CommandLine.arguments[8]
        let restricted = CommandLine.arguments[9] == "restricted"
        guard ["0", "1"].contains(CommandLine.arguments[10]) else { throw HostError("Unsupported apps selection.") }
        let appsEnabled = CommandLine.arguments[10] == "1"
        guard !appsEnabled || provider.supportsAccountApps else { throw HostError("This harness does not support account apps.") }
        guard restricted || CommandLine.arguments[9] == "autonomous",
              !restricted || provider.supportsRestrictedAccess else { throw HostError("Unsupported runtime access mode.") }
        // The parent's proxy port, present exactly when this host silos a restricted bot.
        let egressPort = UInt16(CommandLine.arguments[12])
        guard (egressPort != nil) == (HostPaths.silo && restricted) else { throw HostError("Unsupported network access.") }
        // Use the login the parent checked, even if the saved selection changed while it renewed.
        // Revalidate the ID in this process before giving the harness access to its credentials.
        let profiles = HostPaths.profiles
        let harnessProfile = try harnessChildProfile(CommandLine.arguments[11], provider: provider, profiles: profiles)
        let loginHome = harnessProfile.map(profiles.loginHome) ?? HostPaths.home
        let bedrock = provider.supportsBedrock ? harnessProfile?.bedrock : nil
        try isolateProcessGroup()
        guard chdir(workspace.path) == 0 else { throw HostError("Could not open the bot workspace: \(String(cString: strerror(errno)))") }
        // Taken before any storage is prepared and kept open through execv.
        _ = try AgentRuntimeLock.acquire(layout: AgentStorageLayout(workspace: workspace))
        var strings: [String]
        switch provider {
        case .apple:
            guard effort == nil, model.map(FxProtocol.validIdentifier) ?? true else { throw HostError("Unsupported Apple model configuration.") }
            if let model, let remote = RemoteModelID(model) {
                guard remote.isOffered else { throw HostError("\(ProductIdentity.current.name) no longer offers this remote model.") }
            } else if let model, model != "default" { _ = try AppleLocalModelStore(directory: HostPaths.appleModels).model(id: model) }
            strings = [executable.path, "--serve"]
        case .muse:
            guard model.map(FxProtocol.validIdentifier) ?? true,
                  effort.map(MuseProtocol.efforts.contains) ?? true else { throw HostError("Unsupported Muse model or effort.") }
            strings = [executable.path] + MuseProtocol.serveArguments
        case .codex:
            // ChatGPT's apps need its account, which a bot on Bedrock does not use.
            strings = [executable.path] + CodexLaunch.appServerArguments(appsEnabled: appsEnabled && bedrock == nil)
                + (bedrock?.codexArguments(workspace: workspace) ?? [])
        case .openCode:
            guard model.map(OpenCodeProtocol.validModel) ?? true,
                  effort.map(FxProtocol.validIdentifier) ?? true else { throw HostError("Unsupported OpenCode model or effort.") }
            strings = [executable.path, "acp"]
            setenv("OPENCODE_DISABLE_AUTOUPDATE", "true", 1)
            for (key, value) in try bedrock?.openCodeEnvironment(workspace: workspace) ?? [:] { setenv(key, value, 1) }
        case .fx:
            guard effort == nil, model.map(FxProtocol.validIdentifier) ?? true else { throw HostError("Unsupported FX model or effort.") }
            strings = [executable.path, "acp"]
            if let model { strings += ["--model", model] }
        case .grokBuild:
            guard model.map(FxProtocol.validIdentifier) ?? true,
                  effort.map(GrokProtocol.efforts.contains) ?? true else { throw HostError("Unsupported Grok Build model or effort.") }
            for (key, value) in GrokProtocol.environment { setenv(key, value, 1) }
            strings = [executable.path, "agent", "--no-leader"]
            if let model { strings += ["--model", model] }
            if let effort { strings += ["--reasoning-effort", effort] }
            strings += ["stdio"]
        case .copilot:
            // The model is chosen in the session, where Copilot refuses one its plan does not offer.
            guard effort == nil, model.map(FxProtocol.validIdentifier) ?? true else { throw HostError("Unsupported Copilot model or effort.") }
            strings = [executable.path] + CopilotLaunch.arguments
        case .devin:
            // The model is chosen in the session, where Devin refuses one its account does not offer.
            guard effort == nil, model.map(FxProtocol.validIdentifier) ?? true else { throw HostError("Unsupported Devin model or effort.") }
            strings = [executable.path] + DevinLaunch.arguments
        case .antigravity:
            guard effort == nil else { throw HostError("Unsupported Antigravity effort.") }
            // Noodle updates the copy it installed; the CLI updating itself would replace it unverified.
            if HostPaths.managedHarnesses.manages(HarnessInstallation(provider: provider, executablePath: CommandLine.arguments[3])) {
                setenv("AGY_CLI_DISABLE_AUTO_UPDATE", "true", 1)
            }
            strings = [executable.path] + (try AntigravityProtocol.launchArguments(
                conversationID: resumeSession ? sessionID : nil, model: model))
        case .claudeCode:
            // Noodle updates the copy it installed. Claude Code updating itself would
            // install a second one into the user's home and retire this one.
            if HostPaths.managedHarnesses.manages(HarnessInstallation(provider: provider, executablePath: CommandLine.arguments[3])) {
                setenv("DISABLE_AUTOUPDATER", "1", 1)
            }
            for (key, value) in ClaudeLaunch.environment.merging(bedrock?.claudeEnvironment ?? [:], uniquingKeysWith: { $1 }) {
                setenv(key, value, 1)
            }
            strings = [executable.path] + (try ClaudeLaunch.arguments(sessionID: sessionID,
                resumeSession: resumeSession, model: model, effort: effort, restricted: restricted,
                appsEnabled: appsEnabled && bedrock == nil, bedrockWorkspace: bedrock == nil ? nil : workspace))
        }
        if restricted {
            let layout = AgentStorageLayout(workspace: workspace)
            let repository = layout.package.deletingLastPathComponent().deletingLastPathComponent()
            // A bot on the default login keeps the person's own Codex model routing.
            let settingsHome = harnessProfile?.id == HarnessProfileStore.defaultID(provider) ? HostPaths.home : nil
            try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace, loginHome: loginHome,
                                                 settingsHome: settingsHome, profileID: harnessProfile?.id,
                                                 bedrock: bedrock != nil,
                                                 secret: HostPaths.loginSecret(harnessProfile))
            let privateHome = RestrictedHarnessStorage.home(workspace: workspace)
            let codexHome = privateHome.appendingPathComponent(".codex", isDirectory: true)
            let temporary = workspace.appendingPathComponent(".noodle/tmp", isDirectory: true)
            // Only paths derived by this host enter the profile. The XPC caller
            // cannot supply policy text, writable roots, or a command. Shared
            // folders come from the bot's own agent.json, which the bot cannot
            // write, and are revalidated here against Noodle's storage.
            let folders = try AgentFolder.granted(workspace: workspace, protecting: [HostPaths.container])
            let profile: String
            switch provider {
            case .apple:
                let localModel = model.map(AppleLocalModelStore.validIdentifier) ?? false
                let modelDirectory = try localModel ? AppleLocalModelStore(directory: HostPaths.appleModels).folder(id: model!) : nil
                profile = AppleAgentSandbox.profile(application: HostPaths.application, workspace: workspace, repository: repository,
                    modelsDirectory: modelDirectory, localModel: localModel,
                    remoteClient: model.flatMap(RemoteModelID.init) == nil ? nil : executable, folders: folders,
                    egressPort: egressPort)
            case .codex:
                let certificates = try RestrictedCodexCertificates.prepare(workspace: workspace)
                setenv("CODEX_CA_CERTIFICATE", certificates.path, 1)
                profile = RestrictedAgentSandbox.profile(workspace: workspace, repository: repository,
                    codexHome: codexHome, executableDirectory: executable.deletingLastPathComponent().deletingLastPathComponent(),
                    application: HostPaths.application, temporary: temporary, folders: folders, egressPort: egressPort)
            case .claudeCode, .fx, .grokBuild, .muse, .openCode, .antigravity, .copilot, .devin:
                // Copilot runs the package it unpacked once for every bot, and Devin its version folder, which the bot may only read.
                var package: URL?
                if provider == .copilot {
                    let cache = CopilotLaunch.cacheHome(root: HostPaths.storage)
                    // The lock stays open through execv, so no later start removes the package this bot runs.
                    package = try CopilotPackages.prepare(cacheHome: cache) {
                        try CopilotLaunch.package(executable: executable, cacheHome: cache, environment: HostPaths.accountEnvironment)
                    }.folder
                    if let package { setenv("COPILOT_CLI_DIST_DIR", package.path, 1) }
                } else if provider == .devin { package = DevinLaunch.package(executable: executable) }
                profile = try RestrictedAgentSandbox.profile(provider: provider, workspace: workspace, repository: repository,
                    home: HostPaths.home, executable: executable, package: package, application: HostPaths.application,
                    temporary: temporary, folders: folders, egressPort: egressPort)
            }
            if let egressPort {
                for (key, value) in HarnessEgressProxy.environment(port: egressPort) { setenv(key, value, 1) }
            }
            setenv("TMPDIR", temporary.path, 1)
            setenv("TMPPREFIX", temporary.appendingPathComponent("zsh").path, 1)
            setenv("CODEX_HOME", codexHome.path, 1)
            if provider != .codex && provider != .apple {
                for (key, value) in try RestrictedAgentSandbox.environment(provider: provider, home: HostPaths.home, workspace: workspace) {
                    setenv(key, value, 1)
                }
            } else { setenv("HOME", privateHome.path, 1) }
            if provider == .openCode {
                guard let harnessProfile else { throw HostError("OpenCode has no login for this bot.") }
                _ = try OpenCodeStorage.seed(workspace: workspace, harnessProfile: harnessProfile, profiles: profiles,
                    executable: executable, environment: ProcessInfo.processInfo.environment, profile: profile)
                // ACP v2 keeps the first catalogue it sees for its process lifetime.
                // Refresh this bot's private cache before it opens a session.
                try OpenCodeInspection.prepareCatalogue(executable: executable, workspace: workspace,
                    environment: ProcessInfo.processInfo.environment, profile: profile)
            }
            strings = ["/usr/bin/sandbox-exec", "-p", profile] + strings
        } else if let harnessProfile {
            for (key, value) in profiles.environment(harnessProfile) { setenv(key, value, 1) }
            // This Copilot finds its package itself, in the same folder; the lock stays open through execv.
            if provider == .copilot { _ = try CopilotPackages.hold(cacheHome: CopilotLaunch.cacheHome(root: HostPaths.storage)) }
        }
        for (key, value) in provider.reportingOffEnvironment { setenv(key, value, 1) }
        var arguments: [UnsafeMutablePointer<CChar>?] = strings.map { value in value.withCString { strdup($0) } }
        arguments.append(nil)
        execv(strings[0], arguments)
        throw HostError("Could not execute \(provider.displayName).")
    } catch {
        fputs("\(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

private final class HostSession: NSObject, AgentHostService {
    private weak var connection: NSXPCConnection?
    private let queue = DispatchQueue(label: "Noodle.agent-host-session")
    private var process: Process?
    private var activity: HostActivity.Hold?
    private var audit: HarnessProcessAudit?
    private var egress: HarnessEgressProxy?
    private var accountProcess: Process?
    private var devinSignIn: DevinSignIn?
    /// OpenCode's server while the app signs a login in through it; it exits once its input closes.
    private var openCodeSignIn: (process: Process, input: Pipe)?
    private var codexAccount: Task<Void, Never>?
    private var input: ProcessInputWriter?
    private var stopping = false
    /// The running harness's lines in the log, and why it is being ended, once it is.
    private var lifecycle: HarnessLifecycleLog?
    private var stopReason: HarnessLifecycleLog.Stop?
    private var stopReplies: [(Bool) -> Void] = []
    private var groupID: Int32?
    private var loginText = ""
    private var loginChallengeSent = false

    init(connection: NSXPCConnection) { self.connection = connection }

    private var client: AgentHostClient? { connection?.remoteObjectProxy as? AgentHostClient }

    func start(
        harnessIdentifier: String,
        agentID: String,
        executablePath: String,
        sessionID: String?,
        resumeSession: Bool,
        modelIdentifier: String?,
        effortIdentifier: String?,
        appsEnabled: Bool,
        withReply reply: @escaping (Int32, String?) -> Void
    ) {
        startRuntime(harnessIdentifier: harnessIdentifier, agentID: agentID, executablePath: executablePath,
                     sessionID: sessionID, resumeSession: resumeSession, modelIdentifier: modelIdentifier,
                     effortIdentifier: effortIdentifier, restricted: false, appsEnabled: appsEnabled, reply: reply)
    }

    func startRestrictedCodex(agentID: String, executablePath: String, appsEnabled: Bool,
                              withReply reply: @escaping (Int32, String?) -> Void) {
        startRuntime(harnessIdentifier: HarnessProvider.codex.rawValue, agentID: agentID, executablePath: executablePath,
                     sessionID: nil, resumeSession: false, modelIdentifier: nil, effortIdentifier: nil,
                     restricted: true, appsEnabled: appsEnabled, reply: reply)
    }

    func startRestrictedClaude(agentID: String, executablePath: String, sessionID: String?, resumeSession: Bool,
                               modelIdentifier: String?, effortIdentifier: String?, appsEnabled: Bool,
                               withReply reply: @escaping (Int32, String?) -> Void) {
        startRuntime(harnessIdentifier: HarnessProvider.claudeCode.rawValue, agentID: agentID, executablePath: executablePath,
                     sessionID: sessionID, resumeSession: resumeSession, modelIdentifier: modelIdentifier,
                     effortIdentifier: effortIdentifier, restricted: true, appsEnabled: appsEnabled, reply: reply)
    }

    func startRestrictedApple(agentID: String, modelIdentifier: String?, withReply reply: @escaping (Int32, String?) -> Void) {
        startRuntime(harnessIdentifier: HarnessProvider.apple.rawValue, agentID: agentID, executablePath: HostPaths.apple.path,
                     sessionID: nil, resumeSession: false, modelIdentifier: modelIdentifier, effortIdentifier: nil,
                     restricted: true, reply: reply)
    }

    func startRestrictedACP(harnessIdentifier: String, agentID: String, executablePath: String,
                            modelIdentifier: String?, effortIdentifier: String?,
                            withReply reply: @escaping (Int32, String?) -> Void) {
        guard let provider = HarnessProvider(rawValue: harnessIdentifier), [.fx, .grokBuild, .openCode, .copilot, .devin].contains(provider) else {
            reply(0, "Unsupported restricted ACP harness.")
            return
        }
        startRuntime(harnessIdentifier: provider.rawValue, agentID: agentID, executablePath: executablePath,
                     sessionID: nil, resumeSession: false, modelIdentifier: modelIdentifier, effortIdentifier: effortIdentifier,
                     restricted: true, reply: reply)
    }

    func inspectApple(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let executable = try HostPaths.executable(HostPaths.apple.path, provider: .apple)
                let result = try AppleHarnessProbe.inspect(executable: executable, application: HostPaths.application, modelsDirectory: HostPaths.appleModels)
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func startRestrictedMuse(agentID: String, executablePath: String, modelIdentifier: String?, effortIdentifier: String?,
                             withReply reply: @escaping (Int32, String?) -> Void) {
        startRuntime(harnessIdentifier: HarnessProvider.muse.rawValue, agentID: agentID, executablePath: executablePath,
                     sessionID: nil, resumeSession: false, modelIdentifier: modelIdentifier, effortIdentifier: effortIdentifier,
                     restricted: true, reply: reply)
    }

    func startRestrictedAntigravity(agentID: String, executablePath: String, conversationID: String?, modelIdentifier: String?,
                                    withReply reply: @escaping (Int32, String?) -> Void) {
        startRuntime(harnessIdentifier: HarnessProvider.antigravity.rawValue, agentID: agentID, executablePath: executablePath,
                     sessionID: conversationID, resumeSession: conversationID != nil, modelIdentifier: modelIdentifier,
                     effortIdentifier: nil, restricted: true, reply: reply)
    }

    func startProfileHarness(harnessIdentifier: String, agentID: String, executablePath: String, profileID: String,
                             restricted: Bool, appsEnabled: Bool, sessionID: String?, resumeSession: Bool,
                             modelIdentifier: String?, effortIdentifier: String?,
                             withReply reply: @escaping (Int32, String?) -> Void) {
        guard let profile = UUID(uuidString: profileID) else { reply(0, "Invalid profile identifier."); return }
        startRuntime(harnessIdentifier: harnessIdentifier, agentID: agentID, executablePath: executablePath,
            sessionID: sessionID, resumeSession: resumeSession, modelIdentifier: modelIdentifier,
            effortIdentifier: effortIdentifier, restricted: restricted, appsEnabled: appsEnabled,
            profileOverride: profile, reply: reply)
    }

    private func startRuntime(harnessIdentifier: String, agentID: String, executablePath: String,
                              sessionID: String?, resumeSession: Bool, modelIdentifier: String?, effortIdentifier: String?,
                              restricted: Bool, appsEnabled: Bool = false, profileOverride: UUID? = nil, reply: @escaping (Int32, String?) -> Void) {
        queue.async { [self] in
            guard self.process == nil, !self.stopping else { reply(0, "Runtime already started or stopping."); return }
            do {
                guard let provider = HarnessProvider(rawValue: harnessIdentifier) else {
                    throw HostError("Unsupported harness.")
                }
                let executable = try HostPaths.executable(executablePath, provider: provider)
                let workspace = try HostPaths.workspace(agentID)
                guard !restricted || provider.supportsRestrictedAccess else { throw HostError("Unsupported runtime access mode.") }
                let profile = try HostPaths.profiles.selected(workspace: workspace, provider: provider, override: profileOverride)
                let loginHome = profile.map(HostPaths.profiles.loginHome) ?? HostPaths.home
                // A Bedrock login has no vendor login to renew, check or share: its keys come from the app.
                let bedrock = provider.supportsBedrock ? profile?.bedrock : nil
                if let bedrock, !bedrock.isComplete {
                    throw RestrictedHarnessStorage.missingLogin("Choose the AWS account and role for this profile’s Amazon Bedrock sign-in in Settings, then retry startup.")
                }
                if provider == .codex, bedrock == nil { SharedLogins.shared.refreshCodexIfDue(loginHome: loginHome, executable: executable, environment: HostPaths.accountEnvironment) }
                // A restricted bot gets no refresh token, so a login about to expire is renewed before it starts on it.
                if restricted, provider == .claudeCode, bedrock == nil {
                    SharedLogins.shared.refreshClaudeIfDue(workspace: workspace, loginHome: loginHome, executable: executable,
                                                           secret: HostPaths.loginSecret(profile), writeSecret: HostPaths.loginWriter(profile))
                }
                // Refused before the child starts, so the bot never shows as ready on a login that cannot work.
                if restricted, bedrock == nil, let issue = RestrictedHarnessStorage.launchIssue(provider: provider, workspace: workspace, loginHome: loginHome,
                                                                     secret: HostPaths.loginSecret(profile)) {
                    HarnessLoginLog.logger.notice("start-refused bot=\(agentID, privacy: .public) harness=\(provider.rawValue, privacy: .public)")
                    throw issue
                }
                let egress = try HostPaths.silo && restricted ? Self.siloProxy(provider: provider, model: modelIdentifier,
                                                                    appsEnabled: appsEnabled, bedrock: bedrock, bot: agentID) : nil
                var started = false
                defer { if !started { egress?.stop() } }
                let child = Process()
                child.executableURL = Bundle.main.executableURL
                // Preserve the approved installation path for the child's independent
                // trust check. Passing the resolved release path would fall outside the
                // intentionally narrow installation allowlist on the second check.
                child.arguments = harnessChildArguments(provider: provider, executablePath: executablePath, agentID: agentID,
                    sessionID: sessionID, resumeSession: resumeSession, model: modelIdentifier, effort: effortIdentifier,
                    restricted: restricted, appsEnabled: appsEnabled, profile: profile, egressPort: egress?.port)
                child.currentDirectoryURL = workspace
                // Do not inherit DYLD, shell startup hooks, or arbitrary app environment.
                child.environment = [
                    "HOME": HostPaths.home.path,
                    "USER": NSUserName(), "LOGNAME": NSUserName(),
                    "PATH": RestrictedAgentSandbox.searchPath(home: HostPaths.home),
                    "TMPDIR": NSTemporaryDirectory(),
                    "CODEX_HOME": HostPaths.home.appendingPathComponent(".codex").path,
                    "NOODLE_AGENT_ID": agentID.lowercased(), "NOODLE_WORKSPACE": workspace.path
                ]
                let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
                child.standardInput = stdinPipe
                child.standardOutput = stdoutPipe
                child.standardError = stderrPipe
                let name = AgentStorageLayout(workspace: workspace).displayName
                let lifecycle = HarnessLifecycleLog(bot: agentID.lowercased(), name: name, harness: provider)
                child.terminationHandler = { [weak self] child in
                    let status = child.terminationStatus, signaled = child.terminationReason == .uncaughtSignal
                    // Why it was being ended, if it was, is kept on the session's queue.
                    self?.queue.async { lifecycle.exited(status: status, signaled: signaled, stopped: self?.stopReason) }
                    self?.client?.terminated(child.terminationStatus)
                    self?.end(nil) { _ in }
                }
                try child.run()
                // Read once it runs; its exit ends the reading, as on every host.
                for (index, handle) in [stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading].enumerated() {
                    PipeReader.read(handle, each: { [weak self] data in self?.client?.receive(data, isError: index == 1) }, end: {})
                }
                started = true
                self.egress = egress
                if bedrock == nil {
                    SharedLogins.shared.add(self, provider: provider, workspace: workspace, loginHome: loginHome,
                                            secret: HostPaths.loginSecret(profile), writeSecret: HostPaths.loginWriter(profile),
                                            restricted: restricted, executable: executable, environment: HostPaths.accountEnvironment)
                }
                self.process = child
                self.activity = HostActivity.shared.hold()
                self.groupID = child.processIdentifier
                let audit = HarnessProcessAudit(bot: agentID.lowercased(), name: name,
                                                harness: provider.rawValue, group: child.processIdentifier)
                audit.start()
                self.audit = audit
                self.input = ProcessInputWriter(handle: stdinPipe.fileHandleForWriting)
                self.lifecycle = lifecycle
                lifecycle.started(profile: profile, restricted: restricted, process: child.processIdentifier)
                reply(child.processIdentifier, nil)
            } catch { reply(0, error.localizedDescription) }
        }
    }

    /// The proxy a siloed bot reaches the network through: its harness's own list, and for Apple Intelligence
    /// on a remote model, that provider's fixed address. Every request is logged, refused ones included.
    private static func siloProxy(provider: HarnessProvider, model: String?, appsEnabled: Bool, bedrock: BedrockLogin?,
                                  bot: String) throws -> HarnessEgressProxy {
        var allowed = bedrock?.siloAllowlist ?? provider.siloAllowlist(appsEnabled: appsEnabled)
        if provider == .apple, let remote = model.flatMap(RemoteModelID.init),
           let url = RemoteProviders.provider(id: remote.providerID)?.baseURL, url.scheme == "https", let host = url.host {
            allowed.insert("\(host.lowercased()):\(url.port ?? 443)")
        }
        return try HarnessEgressProxy(allowed: allowed) { address, permitted in
            HostPaths.egressLog.notice("\(permitted ? "allowed" : "refused", privacy: .public) bot=\(bot, privacy: .public) harness=\(provider.rawValue, privacy: .public) address=\(address, privacy: .public)")
        }
    }

    func write(_ data: Data) {
        queue.async { [self] in
            guard !self.stopping, data.count <= 16 * 1_024 * 1_024 else { return }
            self.input?.write(data) { [weak self] _ in self?.end(.inputClosed) { _ in } }
        }
    }

    func stop(withReply reply: @escaping (Bool) -> Void) { end(.requested, reply: reply) }

    /// Ends the harness and everything it started, logging why while it still runs; `nil` once it exited.
    func end(_ reason: HarnessLifecycleLog.Stop?, reply: @escaping (Bool) -> Void) {
        queue.async {
            if self.stopping, self.groupID == nil { reply(true); return }
            self.stopReplies.append(reply)
            guard !self.stopping else { return }
            self.stopping = true
            if let reason, self.process?.isRunning == true {
                self.stopReason = reason
                self.lifecycle?.stopping(reason)
            }
            SharedLogins.shared.remove(self)
            self.accountProcess?.terminationHandler = nil
            if self.accountProcess?.isRunning == true { self.accountProcess?.terminate() }
            self.accountProcess = nil
            self.devinSignIn?.cancel()
            self.devinSignIn = nil
            self.endOpenCodeSignIn()
            self.codexAccount?.cancel()
            self.codexAccount = nil
            self.loginText = ""
            self.input = nil
            guard let id = self.groupID else { self.finishStop(true); return }
            kill(-id, SIGTERM)
            if self.process?.isRunning == true { self.process?.terminate() }
            self.queue.asyncAfter(deadline: .now() + 0.5) {
                if kill(-id, 0) == 0 { kill(-id, SIGKILL) }
                if self.process?.isRunning == true { kill(id, SIGKILL) }
                ProcessExitConfirmation.wait(process: self.process, groupID: id, queue: self.queue) { stopped in
                    if stopped {
                        self.egress?.stop()
                        self.egress = nil
                        self.audit?.finish()
                        self.groupID = nil; self.process = nil; self.activity = nil; self.audit = nil
                    }
                    self.finishStop(stopped)
                }
            }
        }
    }

    private func finishStop(_ stopped: Bool) {
        let replies = stopReplies
        stopReplies = []
        if !stopped { stopping = false }
        replies.forEach { $0(stopped) }
    }

    func checkCompatibility(withReply reply: @escaping (Bool, String) -> Void) {
        queue.async {
            // A fixed, read-only probe: no shell, model, user data, or custom policy.
            let probe = Process(), errors = Pipe()
            probe.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            probe.arguments = ["-p", "(version 1)(allow default)", "/usr/bin/true"]
            probe.standardError = errors
            do {
                try probe.run()
                probe.waitUntilExit()
                let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                reply(probe.terminationStatus == 0, probe.terminationStatus == 0 ? "Runtime isolation check passed." : detail)
            } catch { reply(false, error.localizedDescription) }
        }
    }

    func inspectHarnessVersion(harnessIdentifier: String, executablePath: String, withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                guard let provider = HarnessProvider(rawValue: harnessIdentifier) else { throw HostError("Unknown harness.") }
                let executable = try HostPaths.executable(executablePath, provider: provider)
                let report = try provider == .apple
                    ? HarnessVersionReport(installedVersion: AppleHarnessProbe.inspect(executable: executable, application: HostPaths.application).version)
                    : HarnessVersionInspection.inspect(provider: provider, executable: executable, environment: self.accountEnvironment)
                reply(try JSONEncoder().encode(report), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func publishHarness(harnessIdentifier: String, version: String, stagingID: String,
                        withReply reply: @escaping (String?, String?) -> Void) {
        queue.async {
            do {
                guard let provider = HarnessProvider(rawValue: harnessIdentifier), let staging = UUID(uuidString: stagingID) else {
                    throw HostError("Invalid harness installation request.")
                }
                reply(try HostPaths.managedHarnesses.publish(provider, version: version, staging: staging).path, nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func inspectGrok(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let result = try GrokInspection.inspect(home: HostPaths.home, environment: HostPaths.defaultEnvironment(.grokBuild),
                                                        managed: HostPaths.managedExecutable(.grokBuild),
                                                        prefersManaged: HostPaths.managedHarnesses.isPreferred(.grokBuild))
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func inspectCopilot(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let result = try CopilotInspection.inspect(home: HostPaths.home, environment: HostPaths.defaultEnvironment(.copilot),
                                                           managed: HostPaths.managedExecutable(.copilot),
                                                           prefersManaged: HostPaths.managedHarnesses.isPreferred(.copilot))
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func inspectDevin(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let result = try DevinInspection.inspect(home: HostPaths.home, environment: HostPaths.defaultEnvironment(.devin),
                                                         managed: HostPaths.managedExecutable(.devin),
                                                         prefersManaged: HostPaths.managedHarnesses.isPreferred(.devin))
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func inspectOpenCode(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                // Bots share one model list per harness, so Bedrock's models are offered when any login uses it.
                let profiles = HostPaths.profiles, defaultLogin = try profiles.defaultProfile(.openCode)
                let bedrock = ([defaultLogin] + ((try? profiles.load()) ?? []).filter { $0.provider == .openCode })
                    .lazy.compactMap(\.bedrock).first(where: \.isComplete)
                let result = try OpenCodeInspection.inspect(home: HostPaths.home,
                                                            loginHome: profiles.loginHome(defaultLogin),
                                                            application: HostPaths.application,
                                                            managed: HostPaths.managedExecutable(.openCode),
                                                            prefersManaged: HostPaths.managedHarnesses.isPreferred(.openCode),
                                                            bedrock: bedrock)
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func inspectMuse(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let result = try MuseInspection.inspect(home: HostPaths.home, environment: HostPaths.defaultEnvironment(.muse),
                                                        managed: HostPaths.managedExecutable(.muse),
                                                        prefersManaged: HostPaths.managedHarnesses.isPreferred(.muse))
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func inspectAntigravity(withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let result = try AntigravityInspection.inspect(home: HostPaths.home, environment: HostPaths.defaultEnvironment(.antigravity),
                                                               managed: HostPaths.managedExecutable(.antigravity),
                                                               prefersManaged: HostPaths.managedHarnesses.isPreferred(.antigravity))
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func checkProfileAuthentication(profileID: String, executablePath: String,
                                    withReply reply: @escaping (Bool, String?) -> Void) {
        queue.async {
            do {
                if let codex = try self.codexProfile(profileID, executablePath: executablePath) {
                    // Asked about a copy, as every host asks, never the login bots share.
                    guard let copy = HarnessLoginInspection(provider: .codex, loginHome: codex.home.deletingLastPathComponent()) else {
                        return reply(false, nil)
                    }
                    return self.runCodexAccount(codex.executable, home: copy.account, signIn: false, then: copy.discard, reply: reply)
                }
                let account = try self.profileAccount(profileID, executablePath: executablePath)
                reply(try account.status(), nil)
            } catch { reply(false, error.localizedDescription) }
        }
    }

    func signInProfile(profileID: String, executablePath: String,
                       withReply reply: @escaping (Bool, String?) -> Void) {
        queue.async { [self] in
            do {
                if let codex = try self.codexProfile(profileID, executablePath: executablePath) {
                    return self.runCodexAccount(codex.executable, home: codex.home, signIn: true, reply: reply)
                }
                let account = try self.profileAccount(profileID, executablePath: executablePath)
                if account.provider == .claudeCode {
                    // Claude Code signs in through the browser.
                    return self.runLogin(executable: account.executable, arguments: ["auth", "login", "--claudeai"],
                                         environment: account.environment, provider: account.provider,
                                         challenge: nil, status: account.status, reply: reply)
                }
                if account.provider == .devin {
                    // Devin signs in through the browser, over its ACP server.
                    return self.runDevinSignIn(account, reply: reply)
                }
                if account.provider == .fx {
                    // FX signs in with Vercel.
                    return self.runLogin(executable: account.executable, arguments: ["login"], environment: account.environment,
                                         provider: account.provider, challenge: FxProtocol.loginChallenge,
                                         status: account.status, reply: reply)
                }
                guard let arguments = HarnessProfileLogin.arguments(account.provider) else {
                    throw HostError("This harness does not support this sign-in flow.")
                }
                self.runLogin(executable: account.executable, arguments: arguments, environment: account.environment,
                              provider: account.provider,
                              challenge: { HarnessProfileLogin.challenge(provider: account.provider, text: $0) },
                              status: account.status, reply: reply)
            } catch { reply(false, error.localizedDescription) }
        }
    }

    /// Only this app's own login for the profile goes. The folder derives from the
    /// identifier, so the caller cannot name the person's own login or another app's.
    func signOutProfile(profileID: String, withReply reply: @escaping (String?) -> Void) {
        queue.async {
            do {
                guard let id = UUID(uuidString: profileID) else { throw HostError("Invalid profile identifier.") }
                let profiles = HostPaths.profiles
                try profiles.signOut(try profiles.validated(id))
                reply(nil)
            } catch { reply(error.localizedDescription) }
        }
    }

    /// Codex reports its account over its own app-server protocol, not a login
    /// command. The app runs this itself for a Codex it can execute; a copy Noodle
    /// installed sits in the app's container, where only this host can run it.
    /// `then` runs once Codex has answered.
    private func runCodexAccount(_ executable: URL, home: URL, signIn: Bool, then finish: @escaping @Sendable () -> Void = {},
                                 reply: @escaping (Bool, String?) -> Void) {
        let environment = accountEnvironment
        codexAccount?.cancel()
        codexAccount = Task { @MainActor [weak self] in
            defer { finish() }
            let provider = CodexSetupProvider(codexHome: home, environment: environment)
            let installation = HarnessInstallation(provider: .codex, executablePath: executable.path)
            // Only plan limits and the account's email address cross back, never the login itself.
            if !signIn {
                provider.onUsage = { usage in
                    if let data = try? JSONEncoder().encode(usage) { self?.client?.accountUsage(data) }
                }
            }
            provider.onAccount = { self?.client?.accountName($0) }
            do {
                let status = try await signIn
                    ? provider.signIn(for: installation) { self?.client?.signInChallenge($0.url.absoluteString, code: $0.code) }
                    : provider.status(for: installation)
                reply(status != .unauthenticated, nil)
            } catch { reply(false, error is CancellationError ? "Sign-in was cancelled." : error.localizedDescription) }
        }
    }

    /// Nil unless the identifier names a Codex profile; its folder is resolved here.
    private func codexProfile(_ profileID: String, executablePath: String) throws -> (executable: URL, home: URL)? {
        guard let id = UUID(uuidString: profileID) else { throw HostError("Invalid profile identifier.") }
        let profiles = HostPaths.profiles
        let profile = try profiles.validated(id)
        guard profile.provider == .codex else { return nil }
        return (try HostPaths.executable(executablePath, provider: .codex), profiles.accountHome(profile))
    }

    private struct ProfileAccount {
        let provider: HarnessProvider
        let executable: URL
        let environment: [String: String]
        let status: () throws -> Bool
    }

    /// Everything here derives from the profile's identifier. The caller
    /// cannot supply a folder, an environment, or a command.
    private func profileAccount(_ profileID: String, executablePath: String) throws -> ProfileAccount {
        guard let id = UUID(uuidString: profileID) else { throw HostError("Invalid profile identifier.") }
        let profiles = HostPaths.profiles
        let profile = try profiles.validated(id)
        let provider = profile.provider
        guard HarnessProfileLogin.arguments(provider) != nil || [.antigravity, .claudeCode, .fx, .openCode, .devin].contains(provider) else {
            throw HostError("This harness does not support this sign-in flow.")
        }
        let executable = try HostPaths.executable(executablePath, provider: provider)
        let environment = profiles.environment(profile, over: accountEnvironment)
        return ProfileAccount(provider: provider, executable: executable, environment: environment) {
            switch provider {
            case .grokBuild:
                return try GrokInspection.inspect(home: HostPaths.home, environment: environment,
                                                  managed: HostPaths.managedExecutable(.grokBuild),
                                                  prefersManaged: HostPaths.managedHarnesses.isPreferred(.grokBuild)).authenticated
            case .muse:
                guard !profiles.loginIsShared(profile) else {
                    throw HostError("This Muse Code version saved the sign-in to the shared Keychain item, so it cannot be kept as a separate profile.")
                }
                return MuseAuthentication.inspect(home: HostPaths.home, environment: environment) == .authenticated
            case .antigravity:
                return try AntigravityInspection.authenticated(executable: executable, environment: environment)
            case .claudeCode:
                // Asked about a copy, as every host asks, never the login bots share.
                guard let copy = HarnessLoginInspection(provider: .claudeCode, loginHome: profiles.loginHome(profile),
                                                        storageRoot: HostPaths.storage, secret: profiles.loginSecret(profile)) else { return false }
                defer { copy.discard() }
                return try self.claudeAuthenticationStatus(executable, environment: environment.merging(copy.environment) { _, copy in copy }) {
                    self.client?.accountName($0)
                }
            case .fx:
                let signedIn = try FxInspection.status(executable: executable, environment: environment).authenticated
                // Only the team's Token Pass balance and reset cross, or that it has none.
                if signedIn, let usage = FxInspection.tokenPass(executable: executable, environment: environment),
                   let data = try? JSONEncoder().encode(usage) { self.client?.accountUsage(data) }
                return signedIn
            case .openCode:
                return try profiles.openCodeSignedIn(profile)
            case .copilot:
                let signedIn = try CopilotInspection.inspect(home: HostPaths.home, environment: environment,
                                                             managed: HostPaths.managedExecutable(.copilot),
                                                             prefersManaged: HostPaths.managedHarnesses.isPreferred(.copilot)).authenticated
                // Only the GitHub login crosses, never the configuration file or its tokens.
                if signedIn, let files = try? WorkspaceMailbox(workspace: profiles.accountHome(profile), path: ""),
                   files.contains("config.json"), let data = try? files.read("config.json", limit: 1_048_576),
                   let name = CopilotProtocol.accountName(fromConfig: data) { self.client?.accountName(name) }
                return signedIn
            case .devin:
                let signedIn = try DevinInspection.inspect(home: HostPaths.home, environment: environment,
                                                           managed: HostPaths.managedExecutable(.devin),
                                                           prefersManaged: HostPaths.managedHarnesses.isPreferred(.devin)).authenticated
                // Only the account's email crosses.
                if signedIn, let name = try? DevinInspection.accountName(executable: executable, environment: environment) {
                    self.client?.accountName(name)
                }
                return signedIn
            default: throw HostError("This harness does not support this sign-in flow.")
            }
        }
    }

    /// One account command at a time. Output is read only to find the sign-in
    /// challenge; nothing else the harness prints leaves the host.
    private func runLogin(executable: URL, arguments: [String], environment: [String: String], provider: HarnessProvider,
                          challenge: ((String) -> HarnessSignInChallenge?)?, status: @escaping () throws -> Bool,
                          reply: @escaping (Bool, String?) -> Void) {
        do {
            let login = Process()
            let launch = HarnessProfileLogin.launch(provider, executable: executable, arguments: arguments)
            login.executableURL = launch.executable
            login.arguments = launch.arguments
            login.currentDirectoryURL = FileManager.default.temporaryDirectory
            login.standardInput = FileHandle.nullDevice
            login.standardOutput = FileHandle.nullDevice
            login.standardError = FileHandle.nullDevice
            login.environment = environment
            var loginOutput: FileHandle?, loginReader: ((Data) -> Void)?
            if let challenge {
                let output = Pipe()
                login.standardOutput = output
                login.standardError = output
                self.loginText = ""
                self.loginChallengeSent = false
                loginOutput = output.fileHandleForReading
                loginReader = { [weak self] data in
                    self?.queue.async {
                        guard let self, self.accountProcess === login, !self.loginChallengeSent else { return }
                        self.loginText += String(decoding: data, as: UTF8.self)
                        self.loginText = String(self.loginText.prefix(16_384))
                        if let challenge = challenge(self.loginText) {
                            self.loginChallengeSent = true
                            self.loginText = ""
                            self.client?.signInChallenge(challenge.url.absoluteString, code: challenge.code)
                        }
                    }
                }
            }
            login.terminationHandler = { [weak self] login in
                self?.queue.async {
                    guard let self, self.accountProcess === login else { return }
                    self.accountProcess = nil
                    self.loginText = ""
                    do {
                        guard login.terminationStatus == 0 else {
                            throw HostError("\(provider.displayName) sign-in did not complete. Try signing in from Terminal.")
                        }
                        reply(try status(), nil)
                    } catch { reply(false, error.localizedDescription) }
                }
            }
            try login.run()
            self.accountProcess = login
            // Read once it runs; its exit ends the reading, as on every host.
            if let loginOutput, let loginReader { PipeReader.read(loginOutput, each: { loginReader($0) }, end: {}) }
        } catch { reply(false, error.localizedDescription) }
    }

    /// Devin's sign-in waits on the person in the browser, so it runs off this session's queue,
    /// where Stop can still reach it.
    private func runDevinSignIn(_ account: ProfileAccount, reply: @escaping (Bool, String?) -> Void) {
        let signIn = DevinSignIn(executable: account.executable, environment: account.environment)
        devinSignIn = signIn
        DispatchQueue.global().async { [weak self] in
            let outcome = Result { try signIn.run() }
            self?.queue.async {
                guard let self, self.devinSignIn === signIn else { return }
                self.devinSignIn = nil
                do {
                    try outcome.get()
                    reply(try account.status(), nil)
                } catch is CancellationError {
                    reply(false, "Sign-in was cancelled.")
                } catch { reply(false, error.localizedDescription) }
            }
        }
    }

    private var accountEnvironment: [String: String] { HostPaths.accountEnvironment }

    /// Only an OpenCode profile's own login, under a password made here; the server answers on this computer only,
    /// opens no pages itself, and is ended after twenty minutes if the app has not ended it first.
    func startOpenCodeSignIn(profileID: String, executablePath: String, withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async { [self] in
            do {
                let account = try self.profileAccount(profileID, executablePath: executablePath)
                guard account.provider == .openCode else { throw HostError("Only OpenCode signs in through its own server.") }
                self.endOpenCodeSignIn()
                let password = (0..<2).map { _ in UUID().uuidString.replacingOccurrences(of: "-", with: "") }.joined()
                let process = Process(), input = Pipe(), output = Pipe()
                BrowserlessLaunch.configure(process, executable: account.executable, arguments: OpenCodeSignInServer.arguments)
                process.environment = OpenCodeSignInServer.environment(password: password, over: account.environment)
                process.currentDirectoryURL = FileManager.default.temporaryDirectory
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                try process.run()
                self.openCodeSignIn = (process, input)
                var answered = false
                let answer: (OpenCodeSignInServer?) -> Void = { server in
                    self.queue.async {
                        guard !answered else { return }
                        answered = true
                        guard let server, let data = try? JSONEncoder().encode(server) else {
                            if self.openCodeSignIn?.process === process { self.endOpenCodeSignIn() }
                            return reply(nil, "OpenCode could not start its sign-in.")
                        }
                        reply(data, nil)
                    }
                }
                DispatchQueue.global().async {
                    let reader = output.fileHandleForReading
                    var line = Data()
                    while line.count < 4_096 {
                        let byte = reader.readData(ofLength: 1)
                        if byte.isEmpty || byte == Data([10]) { break }
                        line.append(byte)
                    }
                    answer(OpenCodeSignInServer.listening(String(decoding: line, as: UTF8.self), password: password))
                    // Whatever else it prints is read and dropped, so it never waits on a full pipe.
                    while !reader.readData(ofLength: 65_536).isEmpty {}
                }
                self.queue.asyncAfter(deadline: .now() + 30) { answer(nil) }
                self.queue.asyncAfter(deadline: .now() + 1_200) {
                    if self.openCodeSignIn?.process === process { self.endOpenCodeSignIn() }
                }
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func stopOpenCodeSignIn() { queue.async { self.endOpenCodeSignIn() } }

    /// Closing its input ends the server; one that does not end in two seconds is terminated.
    private func endOpenCodeSignIn() {
        guard let (process, input) = openCodeSignIn else { return }
        openCodeSignIn = nil
        try? input.fileHandleForWriting.close()
        queue.asyncAfter(deadline: .now() + 2) { if process.isRunning { process.terminate() } }
    }

    func fxModels(profileID: String?, executablePath: String, withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let models: [HarnessModel]
                if let profileID {
                    // Each login sends requests through its own team, which decides the models.
                    let account = try self.profileAccount(profileID, executablePath: executablePath)
                    guard account.provider == .fx else { throw HostError("Only FX lists models for a profile.") }
                    models = try FxInspection.models(executable: account.executable, environment: account.environment)
                } else {
                    let executable = try HostPaths.executable(executablePath, provider: .fx)
                    models = try FxInspection.models(executable: executable, environment: HostPaths.defaultEnvironment(.fx))
                }
                reply(try JSONEncoder().encode(models), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func fxTeams(profileID: String, executablePath: String, selecting slug: String?,
                 withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let account = try self.profileAccount(profileID, executablePath: executablePath)
                guard account.provider == .fx else { throw HostError("Only FX sends model requests through a Vercel team.") }
                let teams = try slug.map { try FxInspection.selectTeam($0, executable: account.executable, environment: account.environment) }
                    ?? FxInspection.teams(executable: account.executable, environment: account.environment)
                reply(try JSONEncoder().encode(teams), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func codexModels(executablePath: String, withReply reply: @escaping (Data?, String?) -> Void) {
        queue.async {
            do {
                let executable = try HostPaths.executable(executablePath, provider: .codex)
                let environment = try HostPaths.defaultEnvironment(.codex)
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                reply(try JSONEncoder().encode(CodexInspection.models(executable: executable, environment: environment,
                                                                      clientVersion: version)), nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    /// `onAccount` hears the signed-in account's email address, the only detail of the login that leaves the host.
    private func claudeAuthenticationStatus(_ executable: URL, environment: [String: String]? = nil,
                                            onAccount: ((String) -> Void)? = nil) throws -> Bool {
        let status = try ClaudeAccountStatus.read(executable: executable, environment: environment ?? accountEnvironment)
        if let email = status.email { onAccount?(email) }
        return status.loggedIn
    }
}

private final class HostDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid(),
              let requirement = AgentHostIdentity.requirement(for: AgentHostIdentity.application) else { return false }
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: AgentHostService.self)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentHostClient.self)
        let session = HostSession(connection: connection)
        connection.exportedObject = session
        connection.invalidationHandler = { session.end(.disconnected) { _ in } }
        connection.interruptionHandler = { session.end(.disconnected) { _ in } }
        connection.resume()
        return true
    }
}

// A harness that exits while it is being written to is an error for its session, never the end of every bot.
signal(SIGPIPE, SIG_IGN)
private let delegate = HostDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
