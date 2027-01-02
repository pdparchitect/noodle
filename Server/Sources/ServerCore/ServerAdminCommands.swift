// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleHarnessExecution

/// What noodlectl does for the server's admin with its file alone, running or not: reading it, and signing its
/// logins in. Each returns the exit code.
public enum ServerAdminCommands {
    /// The file, or nil once why it cannot be used is said.
    static func configuration(_ file: URL) -> ServerConfiguration? {
        do {
            let configuration = try ServerConfiguration(contentsOf: file)
            let problems = configuration.problems()
            guard problems.isEmpty else {
                let text = "\(file.path) has \(problems.count == 1 ? "a problem" : "\(problems.count) problems"):\n"
                    + problems.map { "  \($0)" }.joined(separator: "\n")
                AdminCommandLine.fail(AdminCommandLine.json ? problems.joined(separator: "\n") : text, code: .invalid, complain: { print($0) })
                return nil
            }
            return configuration
        } catch {
            AdminCommandLine.fail("\(file.path): \(error.localizedDescription)", code: .invalid, complain: { print($0) })
            return nil
        }
    }

    /// `check`: every problem in the file, and the logins nobody has signed in to yet.
    public static func check(_ file: URL) -> Int32 {
        guard let configuration = Self.configuration(file) else { return 1 }
        let plans = configuration.plans.count
        // Only the server's own account can see its logins.
        let unsigned = FileManager.default.isReadableFile(atPath: configuration.data.path)
            ? ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data)).unsigned() : []
        var problem: String?, notice: String?
        #if os(Linux)
        (problem, notice) = sandboxCheck(HarnessSandbox().probeFailure())
        notice = [notice, callNotice(configuration)].compactMap { $0 }.joined(separator: "\n\n")
        if notice?.isEmpty == true { notice = nil }
        #elseif os(macOS) || os(Windows)
        problem = PlatformHarnessIsolation().problem()
        #endif
        var text = "\(file.path) is ready: \(plans) \(plans == 1 ? "plan" : "plans"). People are managed with noodlectl user."
        if !unsigned.isEmpty { text += "\n\nBots cannot start on these logins yet:\n" + unsigned.map { "  \($0)" }.joined(separator: "\n") }
        let notices = configuration.notices()
        if !notices.isEmpty { text += "\n\n" + notices.joined(separator: "\n") }
        // Only the running server knows whose bots run on what.
        var stopping: [String] = [], unchecked: String?
        do { stopping = try ServerControl.stopping(with: file, socket: configuration.socket) } catch {
            // While the server is off nothing stops. Anything else must not pass for "none would".
            if (error as? ServerControlError)?.notRunning != true {
                unchecked = "Could not check whether bots would stop with this file: \(error.localizedDescription)"
            }
        }
        if !stopping.isEmpty {
            text += "\n\nThese bots stop once the server starts again with this file, as their owner's plan no longer lends what they run on:\n" + stopping.map { "  \($0)" }.joined(separator: "\n")
        }
        if let unchecked { text += "\n\n\(unchecked)" }
        if let problem { text += "\n\n\(problem)" }
        if let notice { text += "\n\n\(notice)" }
        AdminCommandLine.answer(text, document: Check(file: file.path, plans: plans, unsignedLogins: unsigned, problem: problem, notice: notice,
                                                      planNotices: notices.isEmpty ? nil : notices, stopping: stopping.isEmpty ? nil : stopping, stoppingUnchecked: unchecked))
        return problem == nil ? 0 : 1
    }

    /// What `check --json` says.
    private struct Check: Encodable {
        var file: String
        var plans: Int
        var unsignedLogins: [String]
        var problem: String?
        var notice: String?
        var planNotices: [String]?
        var stopping: [String]?
        /// Why it is not known which bots would stop.
        var stoppingUnchecked: String?
    }

    #if os(Linux)
    /// Why bots on this server cannot call, which `noodled` also says as it starts; nil when they can or none would.
    public static func callNotice(_ configuration: ServerConfiguration) -> String? { LinuxCallMedia.notice(for: configuration.harnesses.keys) }

    static func sandboxCheck(_ failure: HarnessSandbox.ProbeFailure?) -> (problem: String?, notice: String?) {
        guard failure?.appArmor == true else { return (failure?.message, nil) }
        return (nil, "AppArmor profiles apply to individual programs. noodlectl cannot verify the sandbox for noodled. "
            + "Check the service log after startup. See AppArmor on Ubuntu 24.04 in the Server README.")
    }
    #endif

    /// `harness`: each login the file names, whether its harness accepts it and whose it is, the plans lending
    /// it and its usage; from the running server too, when one that ran out comes back.
    @MainActor public static func harnesses(_ file: URL) async -> Int32 {
        guard let configuration = Self.configuration(file) else { return 1 }
        let statuses: [ServerLoginStatus]
        if let running = try? ServerControl.harnesses(socket: configuration.socket) {
            statuses = running
        } else {
            do {
                statuses = try await ServerHarnesses.statuses(configuration: configuration,
                    logins: ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data)), returns: nil)
            } catch {
                return AdminCommandLine.fail(error)
            }
        }
        AdminCommandLine.answer(statuses.isEmpty ? "\(file.path) names no harnesses." : ServerHarnesses.text(statuses),
                                document: ["logins": statuses])
        return 0
    }

    /// The login `arguments` name, as the list and the file write it (`claude-code/Work`), or with `--profile`;
    /// nil for none, or for a harness the server does not run.
    static func target(_ arguments: [String]) -> ServerConfiguration.Login? {
        var options = arguments
        var profile: String?
        if let index = options.firstIndex(of: "--profile") {
            guard index + 1 < options.count, !options[index + 1].isEmpty else { return nil }
            profile = options[index + 1]
            options.removeSubrange(index...index + 1)
        }
        guard options.count == 1, var login = try? ServerConfiguration.Login(options[0], at: "login", allowClaudeAlias: true),
              ServerConfiguration.supported.contains(login.provider) else { return nil }
        if let profile {
            guard login.profile == nil else { return nil }
            login.profile = profile
        }
        return login
    }

    /// `harness login <harness>[/<profile>]`, or with `--profile <name>`, as the account the server runs as, so it
    /// can read what is written. Codex signs in as Noodle Hub signs it in, through the same shared code: its device
    /// code and page, shown alone, then the account. Claude Code's own sign-in runs in this terminal, where it may ask
    /// for a code back.
    @MainActor public static func login(_ arguments: [String], file: URL, say: @escaping (String) -> Void = { print($0) }) async -> Int32 {
        guard let target = target(arguments) else {
            FileHandle.standardError.write(Data("noodlectl harness login needs a login, as noodlectl harness names it: claude-code, codex, or one of their profiles, such as claude-code/Work.\n".utf8))
            return 64
        }
        let provider = target.provider, name = target.written
        guard let configuration = Self.configuration(file) else { return 1 }
        guard let program = configuration.harnesses[provider] else {
            say("\(provider.rawValue) is not one of the harnesses in \(file.path).")
            return 1
        }
        // Logins signed in by another account, such as root, would be out of the server's reach. On Windows the
        // server's data is always the account's own that runs it.
        #if !os(Windows)
        if let owner = (try? FileManager.default.attributesOfItem(atPath: configuration.data.path))?[.ownerAccountID] as? NSNumber,
           owner.uint32Value != getuid() {
            say("Sign in as the account noodled runs as, which owns \(configuration.data.path), such as: sudo -u noodled noodlectl harness login \(name)")
            return 1
        }
        #endif
        do {
            let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data))
            let login = try logins.login(provider, profile: target.profile)
            // The login's own folder and environment, which keep it in a file where a server has no keyring.
            let command = try logins.signIn(provider, login: login)
            var account: String?
            let signedIn: Bool
            if provider == .codex {
                let setup = CodexSetupProvider(codexHome: logins.profiles.accountHome(login), environment: command.environment)
                setup.onAccount = { account = $0 }
                let status = try await setup.signIn(for: HarnessInstallation(provider: .codex, executablePath: program)) { challenge in
                    say("Sign in to \(name): open \(challenge.url.absoluteString) and enter \(challenge.code). Waiting…")
                }
                signedIn = status == .authenticated
            } else {
                signedIn = try TerminalCommand.run(program, arguments: command.arguments, environment: command.environment) == 0
                account = signedIn ? await logins.status(login).account : nil
            }
            guard signedIn, logins.isSignedIn(login) else {
                say("\(name) is not signed in.")
                return 1
            }
            let who = account.map { " as \($0)" } ?? ""
            // The running server restarts the bots waiting on it; without one, they use it from their next start.
            if (try? ServerControl.signedIn(name, socket: configuration.socket)) != nil {
                say("Signed in to \(name)\(who). Bots waiting on it start again.")
            } else {
                say("Signed in to \(name)\(who). Bots on it use this login from their next start.")
            }
            return 0
        } catch {
            say(error.localizedDescription)
            return 1
        }
    }
}
