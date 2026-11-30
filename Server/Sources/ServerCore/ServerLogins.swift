import Foundation
import NoodleCore

/// The server's logins: each harness's own and each of its profiles', kept as files in the Hub's harness
/// profiles inside the data folder. `noodlectl harnesses login` signs one in with the harness's own sign-in; a bot
/// works on its own copy of the one its plan lends, and refreshed logins go back to be shared.
public struct ServerLogins: Sendable {
    public let configuration: ServerConfiguration
    public let profiles: HarnessProfileStore

    public init(configuration: ServerConfiguration, profiles: HarnessProfileStore) {
        self.configuration = configuration
        self.profiles = profiles
    }

    /// The profile holding a login: the harness's own, or its profile of that name in the file, made the first time.
    public func login(_ provider: HarnessProvider, profile name: String?) throws -> HarnessProfile {
        if let existing = try existing(provider, profile: name) { return existing }
        guard let name else { return try profiles.defaultProfile(provider) }
        return try profiles.create(provider: provider, named: name)
    }

    /// The profile if it is there already; nothing is made, so a check run by another account leaves no files.
    private func existing(_ provider: HarnessProvider, profile name: String?) throws -> HarnessProfile? {
        guard let name else { return try? profiles.validated(HarnessProfileStore.defaultID(provider)) }
        guard configuration.profiles[provider]?.contains(name) == true else {
            throw ServerConfigurationError("\(provider.displayName) has no profile called \(name); add it under harnesses.\(provider.rawValue).profiles first.")
        }
        return try profiles.load().first { $0.provider == provider && $0.displayName == name }
    }

    /// What says nobody has signed in to a login, and how to.
    private func unsigned(_ provider: HarnessProvider, profile name: String?) -> String {
        let login = name.map { "\(provider.displayName)'s \($0) profile" } ?? provider.displayName
        let command = "noodlectl harnesses login \(provider.rawValue)" + (name.map { "/\($0)" } ?? "")
        return "Nobody has signed in to \(login) on this server. Run: \(command)"
    }

    private func name(of login: HarnessProfile) -> String? {
        login.id == HarnessProfileStore.defaultID(login.provider) ? nil : login.displayName
    }

    public func isSignedIn(_ login: HarnessProfile) -> Bool {
        let file = login.provider == .claudeCode ? ".credentials.json" : "auth.json"
        return FileManager.default.fileExists(atPath: profiles.accountHome(login).appendingPathComponent(file).path)
    }

    /// What a login's harness says of it: whether it works, whose it is and, where the harness says, how much of its
    /// subscription is used. Asked as Noodle on the Mac asks, through the shared checks; where the harness cannot be
    /// asked, signed in means its login is there.
    public struct Reading: Sendable {
        public var signedIn: Bool
        public var account: String?
        public var usage: SubscriptionUsage?
    }

    @MainActor public func status(_ login: HarnessProfile) async -> Reading {
        let fallback = Reading(signedIn: isSignedIn(login))
        guard let program = configuration.harnesses[login.provider], let folder = login.provider.accountFolder,
              let copy = try? scratchCopy(of: login, folder: folder) else { return fallback }
        defer { try? FileManager.default.removeItem(at: copy) }
        let account = copy.appendingPathComponent(folder, isDirectory: true)
        // Pointed at the copy, as the login's own environment points at the login.
        var environment = environment(login)
        environment["HOME"] = copy.path
        switch login.provider {
        case .claudeCode:
            environment["CLAUDE_CONFIG_DIR"] = account.path
            // On a thread of its own: it waits for Claude Code to answer.
            let read: Reading? = await withCheckedContinuation { answer in
                Thread {
                    let status = try? ClaudeAccountStatus.read(executable: URL(fileURLWithPath: program), environment: environment)
                    answer.resume(returning: status.map { Reading(signedIn: $0.loggedIn, account: $0.email) })
                }.start()
            }
            return read ?? fallback
        case .codex:
            environment["CODEX_HOME"] = account.path
            let setup = CodexSetupProvider(codexHome: account, environment: environment)
            var name: String?, usage: SubscriptionUsage?
            setup.onAccount = { name = $0 }
            setup.onUsage = { usage = $0 }
            guard let status = try? await setup.status(for: HarnessInstallation(provider: .codex, executablePath: program)) else { return fallback }
            return Reading(signedIn: status == .authenticated, account: name, usage: usage)
        default:
            return fallback
        }
    }

    /// A throwaway copy of `login`'s account files for a harness to answer from: asked about a login, a harness may
    /// renew or sign out what it runs on, and only the server's own renewal may change the login it shares with bots.
    private func scratchCopy(of login: HarnessProfile, folder: String) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-status-\(UUID().uuidString)", isDirectory: true)
        let source = profiles.accountHome(login), target = home.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in ["auth.json", "config.toml", ".credentials.json"] where FileManager.default.fileExists(atPath: source.appendingPathComponent(name).path) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: target.appendingPathComponent(name))
        }
        // Claude Code's settings beside its folder, which say whose the login is.
        let settings = profiles.loginHome(login).appendingPathComponent(".claude.json")
        if login.provider == .claudeCode, FileManager.default.fileExists(atPath: settings.path) {
            try FileManager.default.copyItem(at: settings, to: home.appendingPathComponent(".claude.json"))
        }
        return home
    }

    /// Every login in the file nobody has signed in to yet, each with how to.
    public func unsigned() -> [String] {
        configuration.harnesses.keys.filter(ServerConfiguration.supported.contains).sorted { $0.rawValue < $1.rawValue }.flatMap { provider in
            ([nil] + (configuration.profiles[provider] ?? []).map(Optional.some)).compactMap { name -> String? in
                guard let login = try? existing(provider, profile: name), isSignedIn(login) else { return unsigned(provider, profile: name) }
                return nil
            }
        }
    }

    /// Gives the bot at `workspace` its copy of `login`, or the latest one if it has one already.
    public func prepare(_ provider: HarnessProvider, login: HarnessProfile, workspace: URL) throws {
        guard isSignedIn(login) else { throw RestrictedHarnessStorage.missingLogin(unsigned(provider, profile: name(of: login))) }
        try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace, loginHome: profiles.loginHome(login),
                                             secret: { _, _ in nil })
    }

    /// What a harness working on `login` itself runs with, such as to sign in or renew it: the login's
    /// folder in place of a home.
    public func environment(_ login: HarnessProfile) -> [String: String] {
        #if os(Windows)
        let home = profiles.loginHome(login), temporary = home.appendingPathComponent("tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        return profiles.environment(login, over: RestrictedTokenSandbox.environment(home: home, temporary: temporary))
        #else
        profiles.environment(login, over: ["HOME": profiles.loginHome(login).path, "PATH": Self.searchPath, "LANG": "C.UTF-8"])
        #endif
    }

    /// Where a harness working on a login looks for programs. On a Mac, Claude Code keeps its login in the Keychain
    /// through `security`, found on this path, when it can. Without /usr/bin it keeps it in the login's folder, as on
    /// Linux: there bots get their copy of it, and the server reads it with nobody signed in to the Mac.
    static var searchPath: String {
        #if os(macOS)
        "/usr/local/bin:/bin:/usr/sbin:/sbin"
        #else
        "/usr/local/bin:/usr/bin:/bin"
        #endif
    }

    /// The harness's own sign-in for `login`, kept to the login's folder, so nothing lands in the home of
    /// the account running it.
    public func signIn(_ provider: HarnessProvider, login: HarnessProfile) throws -> (arguments: [String], environment: [String: String]) {
        let account = profiles.accountHome(login)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let environment = environment(login)
        switch provider {
        case .claudeCode:
            return (["auth", "login", "--claudeai"], environment)
        case .codex:
            // A server has no keyring for Codex to keep the login in.
            let settings = account.appendingPathComponent("config.toml")
            let current = (try? String(contentsOf: settings, encoding: .utf8)) ?? ""
            if !current.contains("cli_auth_credentials_store") {
                try Data(("cli_auth_credentials_store = \"file\"\n" + current).utf8).write(to: settings)
            }
            return (["login", "--device-auth"], environment)
        default:
            throw HarnessSetupError("noodled signs in only to Claude Code and Codex.")
        }
    }
}
