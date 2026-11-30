import Foundation
import NoodleCore

/// What noodlectl does for the server's admin with its file alone, running or not: reading it, and signing its
/// logins in. Each returns the exit code.
public enum ServerAdminCommands {
    /// The file, or nil once why it cannot be used is said.
    static func configuration(_ file: URL) -> ServerConfiguration? {
        do {
            let configuration = try ServerConfiguration(contentsOf: file)
            let problems = configuration.problems()
            guard problems.isEmpty else {
                print("\(file.path) has \(problems.count == 1 ? "a problem" : "\(problems.count) problems"):")
                problems.forEach { print("  \($0)") }
                return nil
            }
            return configuration
        } catch {
            print("\(file.path): \(error.localizedDescription)")
            return nil
        }
    }

    /// `check`: every problem in the file, and the logins nobody has signed in to yet.
    public static func check(_ file: URL) -> Int32 {
        guard let configuration = Self.configuration(file) else { return 1 }
        let plans = configuration.plans.count, users = configuration.users.count
        print("\(file.path) is ready: \(plans) \(plans == 1 ? "plan" : "plans"), \(users) \(users == 1 ? "user" : "users").")
        // Only the server's own account can see its logins.
        if FileManager.default.isReadableFile(atPath: configuration.data.path) {
            let unsigned = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data)).unsigned()
            if !unsigned.isEmpty { print("\nBots cannot start on these logins yet:\n" + unsigned.map { "  \($0)" }.joined(separator: "\n")) }
        }
        #if os(Linux) || os(macOS) || os(Windows)
        if let problem = PlatformHarnessIsolation().problem() {
            print("\n\(problem)")
            return 1
        }
        #endif
        return 0
    }

    /// `harnesses list`: each login the file names, signed in or how to sign it in, the plans lending it, and from
    /// the running server how much of its subscription it has used; without one, the rest.
    public static func harnesses(_ file: URL) -> Int32 {
        guard let configuration = Self.configuration(file) else { return 1 }
        let statuses: [ServerLoginStatus]
        if let running = try? ServerControl.harnesses(socket: configuration.socket) {
            statuses = running
        } else {
            do {
                statuses = try ServerHarnesses.statuses(configuration: configuration,
                    logins: ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data)), usage: nil)
            } catch {
                print(error.localizedDescription)
                return 1
            }
        }
        if statuses.isEmpty { print("\(file.path) names no harnesses.") } else { print(ServerHarnesses.text(statuses)) }
        return 0
    }

    /// The login `arguments` name, as the list and the file write it (`claude-code/Work`), or with `--profile`;
    /// nil for none, or for a harness the server does not run.
    static func target(_ arguments: [String]) -> ServerConfiguration.Login? {
        var options = arguments
        var profile: String?
        if let index = options.firstIndex(of: "--profile") {
            guard index + 1 < options.count else { return nil }
            profile = options[index + 1]
            options.removeSubrange(index...index + 1)
        }
        guard options.count == 1 else { return nil }
        let parts = options[0].split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            guard profile == nil else { return nil }
            profile = parts[1]
        }
        guard let provider = HarnessProvider(rawValue: parts[0] == "claude" ? "claude-code" : parts[0]),
              ServerConfiguration.supported.contains(provider) else { return nil }
        return ServerConfiguration.Login(provider: provider, profile: profile)
    }

    /// `harnesses login <harness>[/<profile>]`, or with `--profile <name>`: the harness's own sign-in, in this terminal, as the account the server
    /// runs as, so the server can read what it writes.
    public static func login(_ arguments: [String], file: URL) -> Int32 {
        guard let target = target(arguments) else {
            FileHandle.standardError.write(Data("noodlectl harnesses login needs a login, as noodlectl harnesses list names it: claude-code, codex, or one of their profiles, such as claude-code/Work.\n".utf8))
            return 64
        }
        let provider = target.provider, profile = target.profile
        guard let configuration = Self.configuration(file) else { return 1 }
        guard let program = configuration.harnesses[provider] else {
            print("\(provider.rawValue) is not one of the harnesses in \(file.path).")
            return 1
        }
        // Logins signed in by another account, such as root, would be out of the server's reach.
        if let owner = (try? FileManager.default.attributesOfItem(atPath: configuration.data.path))?[.ownerAccountID] as? NSNumber,
           owner.uint32Value != getuid() {
            print("Sign in as the account noodled runs as, which owns \(configuration.data.path), such as: sudo -u noodled noodlectl harnesses login \(provider.rawValue)")
            return 1
        }
        do {
            let logins = ServerLogins(configuration: configuration, profiles: HarnessProfileStore(root: configuration.data))
            let login = try logins.login(provider, profile: profile)
            let command = try logins.signIn(provider, login: login)
            let status = try TerminalCommand.run(program, arguments: command.arguments, environment: command.environment)
            let name = profile.map { "\(provider.displayName)'s \($0) profile" } ?? provider.displayName
            guard status == 0, logins.isSignedIn(login) else {
                print("\(name) is not signed in.")
                return 1
            }
            // The running server restarts the bots waiting on it; without one, they use it from their next start.
            if (try? ServerControl.signedIn(target.written, socket: configuration.socket)) != nil {
                print("Signed in to \(name). Bots waiting on it start again.")
            } else {
                print("Signed in to \(name). Bots on it use this login from their next start.")
            }
            return 0
        } catch {
            print(error.localizedDescription)
            return 1
        }
    }
}
