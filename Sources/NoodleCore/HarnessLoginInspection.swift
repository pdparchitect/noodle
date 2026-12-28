// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A throwaway copy of a login for a harness to answer about, whose it is, whether it works, how much is used, on
/// every host. A harness answering may renew or sign out the login it runs on, and a renewal spends the refresh token
/// everyone else holds, so it never runs on a login Noodle shares with bots: the copy holds no refresh token, as a
/// bot's copy does, and only Noodle's own renewal changes the login. Where Noodle does not keep Codex's refresh token,
/// as on Windows, the copy holds it, and what Codex renews on it goes back to the login. Signing in still runs on the
/// login itself. Grok Build, which renews its login itself and locks it while it does, is asked on the login itself.
public struct HarnessLoginInspection: Sendable {
    /// The stand-in for the home folder, which `discard` removes.
    public let home: URL
    /// What points the harness at the copy, over the environment it would run with on the login.
    public let environment: [String: String]
    /// Codex's login file and what the copy started as, when that is the login as it is, refresh token and all. Codex
    /// leaves a login it could not renew as it was; Claude Code clears it, which must never go back.
    private let login: (file: URL, copied: Data)?

    /// Nil for a harness this does not cover, or a login nobody has signed in to. `secret` reads the Keychain item
    /// Claude Code keeps a login in on a Mac, which comes before its file there.
    public init?(provider: HarnessProvider, loginHome: URL, storageRoot: URL? = nil,
                 secret: (String, String) throws -> Data? = { _, _ in nil }) {
        guard [.claudeCode, .codex, .copilot].contains(provider), let folder = provider.accountFolder else { return nil }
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
            default:
                // As a bot's copy: the login in its file, never the system's keyring.
                try Data("cli_auth_credentials_store = \"file\"\n".utf8).write(to: account.appendingPathComponent("config.toml"))
            }
        } catch {
            try? FileManager.default.removeItem(at: home)
            return nil
        }
        self.home = home
        self.login = provider == .codex && login == file ? (source.appendingPathComponent(name), login) : nil
        let variable = switch provider { case .claudeCode: "CLAUDE_CONFIG_DIR"; case .copilot: "COPILOT_HOME"; default: "CODEX_HOME" }
        // Copilot falls back on gh's login, whose folder HOME does not move on Windows: it is looked for in the empty home.
        environment = ["HOME": home.path, variable: account.path].merging(provider == .copilot ? ["GH_CONFIG_DIR": home.path] : [:]) { a, _ in a }
    }

    /// The copy's account folder, such as CODEX_HOME.
    public var account: URL {
        URL(fileURLWithPath: environment["CLAUDE_CONFIG_DIR"] ?? environment["CODEX_HOME"] ?? environment["COPILOT_HOME"] ?? home.path,
            isDirectory: true)
    }

    /// Removes the copy. A copy that held the refresh token and was renewed gives the renewal back to the login, whose
    /// refresh token it spent, unless the login changed meanwhile, as with a new sign-in. Only a complete login goes
    /// back, one that holds a refresh token: Codex is ended at once when asked, and a write it was cut off in would
    /// otherwise replace a login that works.
    public func discard() {
        if let login, let renewed = try? Data(contentsOf: account.appendingPathComponent(login.file.lastPathComponent)),
           renewed != login.copied,
           let tokens = (try? JSONSerialization.jsonObject(with: renewed) as? [String: Any])?["tokens"] as? [String: Any],
           (tokens["refresh_token"] as? String)?.isEmpty == false,
           (try? Data(contentsOf: login.file)) == login.copied {
            try? AtomicFile.write(renewed, to: login.file)
        }
        try? FileManager.default.removeItem(at: home)
    }
}

/// What a login's harness says of it, asked on a copy of the login: whether it works, whose it is and, where the
/// harness says, how much of its subscription is used. A failed probe leaves sign-in unknown until the harness can
/// answer; no login to copy is no login, whatever files are left.
public struct HarnessLoginReading: Sendable {
    public var signedIn: Bool?
    public var account: String?
    public var usage: SubscriptionUsage?
    /// For Devin and Antigravity, whether their login's own file is in the login's folder, where bots' copies come from:
    /// a harness that keeps its login elsewhere can answer that it is signed in without one. Nil where not looked at.
    public var loginFile: Bool?

    public init(signedIn: Bool? = nil, account: String? = nil, usage: SubscriptionUsage? = nil, loginFile: Bool? = nil) {
        self.signedIn = signedIn
        self.account = account
        self.usage = usage
        self.loginFile = loginFile
    }

    /// `environment` is what the harness runs with on the login itself; `program` is the harness, if installed.
    @MainActor public static func read(_ provider: HarnessProvider, loginHome: URL, storageRoot: URL, program: String?,
                                       environment: [String: String]) async -> HarnessLoginReading {
        if provider == .grokBuild {
            // On the login itself, as the Mac's Agent Host asks it: Grok renews its login itself and locks auth.json while
            // it does, and a renewal on a copy would be lost, leaving the login with a spent refresh token. Over ACP; Grok
            // says nothing of whose the login is.
            let account = loginHome.appendingPathComponent(provider.accountFolder!, isDirectory: true)
            guard FileManager.default.fileExists(atPath: account.appendingPathComponent("auth.json").path) else {
                return HarnessLoginReading(signedIn: false)
            }
            guard let program else { return HarnessLoginReading() }
            let environment = environment.merging(["GROK_HOME": account.path]) { _, login in login }
            let read: GrokInspectionResult? = await withCheckedContinuation { answer in
                Thread {
                    answer.resume(returning: try? GrokInspection.inspect(executable: URL(fileURLWithPath: program),
                                                                         installationPath: program, environment: environment))
                }.start()
            }
            return HarnessLoginReading(signedIn: read?.authenticated)
        }
        switch provider {
        case .muse:
            // Its file says, as the Mac's Agent Host reads it; the profile keeps the login in the file, not the system's store.
            switch MuseAuthentication.inspect(home: loginHome, environment: environment) {
            case .authenticated: return HarnessLoginReading(signedIn: true)
            case .unauthenticated: return HarnessLoginReading(signedIn: false)
            default: return HarnessLoginReading()
            }
        case .devin:
            // On the login itself, as the Mac's Agent Host asks it: Devin's token is not renewed. It opens a session, which
            // offers models only when signed in, and names the account in `auth status`.
            guard FileManager.default.fileExists(atPath: loginHome.appendingPathComponent(provider.accountFolder!)
                .appendingPathComponent("credentials.toml").path) else { return HarnessLoginReading(signedIn: false, loginFile: false) }
            guard let program else { return HarnessLoginReading(loginFile: true) }
            let executable = URL(fileURLWithPath: program)
            return await onThread {
                guard let read = try? DevinInspection.inspect(executable: executable, installationPath: program, environment: environment) else {
                    return HarnessLoginReading()
                }
                return HarnessLoginReading(signedIn: read.authenticated, account: read.authenticated
                    ? (try? DevinInspection.accountName(executable: executable, environment: environment)) : nil, loginFile: true)
            }
        case .antigravity:
            // On the login itself, as the Mac's Agent Host asks it: its model listing, which answers only when signed in.
            let loginFile = FileManager.default.fileExists(atPath: loginHome.appendingPathComponent(provider.accountFolder!)
                .appendingPathComponent("antigravity-oauth-token").path)
            guard let program else { return HarnessLoginReading(loginFile: loginFile) }
            return await onThread {
                HarnessLoginReading(signedIn: try? AntigravityInspection.authenticated(executable: URL(fileURLWithPath: program),
                                                                                      environment: environment), loginFile: loginFile)
            }
        default: break
        }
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
        default:
            return HarnessLoginReading()
        }
    }

    /// `read` on a thread of its own: it waits for the harness to answer.
    private static func onThread(_ read: @escaping @Sendable () -> HarnessLoginReading) async -> HarnessLoginReading {
        await withCheckedContinuation { answer in Thread { answer.resume(returning: read()) }.start() }
    }
}
