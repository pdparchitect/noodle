import Foundation

/// A throwaway copy of a login for a harness to answer about, whose it is, whether it works, how much is used, on
/// every host. A harness answering may renew or sign out the login it runs on, and a renewal spends the refresh token
/// everyone else holds, so it never runs on a login Noodle shares with bots: the copy holds no refresh token, as a
/// bot's copy does, and only Noodle's own renewal changes the login. Signing in still runs on the login itself.
public struct HarnessLoginInspection: Sendable {
    /// The stand-in for the home folder, which `discard` removes.
    public let home: URL
    /// What points the harness at the copy, over the environment it would run with on the login.
    public let environment: [String: String]

    /// Nil for a harness this does not cover, or a login nobody has signed in to. `secret` reads the Keychain item
    /// Claude Code keeps a login in on a Mac, which comes before its file there.
    public init?(provider: HarnessProvider, loginHome: URL, storageRoot: URL? = nil,
                 secret: (String, String) throws -> Data? = { _, _ in nil }) {
        guard [.claudeCode, .codex, .copilot, .grokBuild].contains(provider), let folder = provider.accountFolder else { return nil }
        let source = loginHome.appendingPathComponent(folder, isDirectory: true)
        let name = switch provider { case .claudeCode: ".credentials.json"; case .copilot: "config.json"; default: "auth.json" }
        let file = try? Data(contentsOf: source.appendingPathComponent(name))
        let found = switch provider {
        case .claudeCode:
            ((try? secret("Claude Code-credentials", NSUserName())) ?? file).flatMap {
                try? RestrictedHarnessStorage.claudeLoginForInspection($0, loginHome: loginHome, storageRoot: storageRoot)
            }
        // Copilot writes its configuration before anyone signs in; it holds a login once it names a GitHub account.
        case .copilot: file.flatMap { CopilotProtocol.accountName(fromConfig: $0) == nil ? nil : $0 }
        default: file
        }
        guard let found, let login = try? RestrictedHarnessStorage.withoutRefreshToken(found, provider: provider) else { return nil }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-login-\(UUID().uuidString)", isDirectory: true)
        let account = home.appendingPathComponent(folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try AtomicFile.write(login, to: account.appendingPathComponent(name))
            switch provider {
            case .claudeCode:
                // Claude Code's settings say whose the login is: in its folder when pointed at one, as here, else
                // beside it.
                for (from, to) in [(source, account), (loginHome, home)] {
                    let settings = from.appendingPathComponent(".claude.json")
                    if FileManager.default.fileExists(atPath: settings.path) {
                        try FileManager.default.copyItem(at: settings, to: to.appendingPathComponent(".claude.json"))
                    }
                }
            case .copilot:
                // As a bot's copy: the login in its configuration file, never the system's keyring.
                try Data(#"{"storeTokenPlaintext": true}"#.utf8).write(to: account.appendingPathComponent("settings.json"))
            case .grokBuild: break // Its login is its file alone.
            default:
                // As a bot's copy: the login in its file, never the system's keyring.
                try Data("cli_auth_credentials_store = \"file\"\n".utf8).write(to: account.appendingPathComponent("config.toml"))
            }
        } catch {
            try? FileManager.default.removeItem(at: home)
            return nil
        }
        self.home = home
        let variable = switch provider {
        case .claudeCode: "CLAUDE_CONFIG_DIR"; case .copilot: "COPILOT_HOME"; case .grokBuild: "GROK_HOME"; default: "CODEX_HOME"
        }
        // Copilot falls back on gh's login, whose folder HOME does not move on Windows: it is looked for in the empty home.
        environment = ["HOME": home.path, variable: account.path].merging(provider == .copilot ? ["GH_CONFIG_DIR": home.path] : [:]) { a, _ in a }
    }

    /// The copy's account folder, such as CODEX_HOME.
    public var account: URL {
        URL(fileURLWithPath: environment["CLAUDE_CONFIG_DIR"] ?? environment["CODEX_HOME"] ?? environment["COPILOT_HOME"] ?? environment["GROK_HOME"]
                ?? home.path,
            isDirectory: true)
    }

    public func discard() { try? FileManager.default.removeItem(at: home) }
}

/// What a login's harness says of it, asked on a copy of the login: whether it works, whose it is and, where the
/// harness says, how much of its subscription is used. A failed probe leaves sign-in unknown until the harness can
/// answer; no login to copy is no login, whatever files are left.
public struct HarnessLoginReading: Sendable {
    public var signedIn: Bool?
    public var account: String?
    public var usage: SubscriptionUsage?

    public init(signedIn: Bool? = nil, account: String? = nil, usage: SubscriptionUsage? = nil) {
        self.signedIn = signedIn
        self.account = account
        self.usage = usage
    }

    /// `environment` is what the harness runs with on the login itself; `program` is the harness, if installed.
    @MainActor public static func read(_ provider: HarnessProvider, loginHome: URL, storageRoot: URL, program: String?,
                                       environment: [String: String]) async -> HarnessLoginReading {
        guard let copy = HarnessLoginInspection(provider: provider, loginHome: loginHome, storageRoot: storageRoot) else {
            return HarnessLoginReading(signedIn: false)
        }
        defer { copy.discard() }
        guard let program else { return HarnessLoginReading() }
        let environment = environment.merging(copy.environment) { _, copy in copy }
        switch provider {
        case .claudeCode:
            // On a thread of its own: it waits for Claude Code to answer.
            let read: HarnessLoginReading? = await withCheckedContinuation { answer in
                Thread {
                    let status = try? ClaudeAccountStatus.read(executable: URL(fileURLWithPath: program), environment: environment)
                    answer.resume(returning: status.map { HarnessLoginReading(signedIn: $0.loggedIn, account: $0.email) })
                }.start()
            }
            return read ?? HarnessLoginReading()
        case .codex:
            let setup = CodexSetupProvider(codexHome: copy.account, environment: environment)
            var name: String?, usage: SubscriptionUsage?
            setup.onAccount = { name = $0 }
            setup.onUsage = { usage = $0 }
            guard let status = try? await setup.status(for: HarnessInstallation(provider: .codex, executablePath: program)) else {
                return HarnessLoginReading()
            }
            return HarnessLoginReading(signedIn: status == .authenticated, account: name, usage: usage)
        case .copilot:
            // Copilot says whether the login works only by opening a session, as the Mac's Agent Host asks it; the
            // account is the GitHub login its configuration names.
            let account = (try? Data(contentsOf: copy.account.appendingPathComponent("config.json"))).flatMap(CopilotProtocol.accountName)
            let read: CopilotInspectionResult? = await withCheckedContinuation { answer in
                Thread {
                    answer.resume(returning: try? CopilotInspection.inspect(executable: URL(fileURLWithPath: program),
                                                                            installationPath: program, environment: environment))
                }.start()
            }
            guard let read else { return HarnessLoginReading() }
            return HarnessLoginReading(signedIn: read.authenticated, account: read.authenticated ? account : nil)
        case .grokBuild:
            // As the Mac's Agent Host asks it, over ACP; Grok says nothing of whose the login is.
            let read: GrokInspectionResult? = await withCheckedContinuation { answer in
                Thread {
                    answer.resume(returning: try? GrokInspection.inspect(executable: URL(fileURLWithPath: program),
                                                                         installationPath: program, environment: environment))
                }.start()
            }
            return HarnessLoginReading(signedIn: read?.authenticated)
        default:
            return HarnessLoginReading()
        }
    }
}
