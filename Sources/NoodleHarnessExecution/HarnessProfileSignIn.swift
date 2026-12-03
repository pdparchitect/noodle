import Foundation
import NoodleCore

/// The console commands that authenticate a local harness profile.
public enum HarnessProfileSignIn {
    public static func arguments(for provider: HarnessProvider, account: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        switch provider {
        case .claudeCode:
            return ["auth", "login", "--claudeai"]
        case .codex:
            let settings = account.appendingPathComponent("config.toml")
            let current = (try? String(contentsOf: settings, encoding: .utf8)) ?? ""
            if !current.contains("cli_auth_credentials_store") {
                try Data(("cli_auth_credentials_store = \"file\"\n" + current).utf8).write(to: settings)
            }
            return ["login", "--device-auth"]
        default:
            throw HarnessSetupError("Only Claude Code and Codex support this sign-in.")
        }
    }
}
