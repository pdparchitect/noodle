#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import ProductIdentity

/// Keeps every running bot on a harness login using the same, current copy of it.
/// A restricted bot's refresh is handed to the others as soon as it lands. Claude Code
/// and Codex logins are renewed here, since their bots hold no refresh token.
public final class SharedLogins: @unchecked Sendable {
    public static let shared = SharedLogins()

    struct Bot {
        let provider: HarnessProvider
        let workspace: URL
        let loginHome: URL
        let secret: (String, String) throws -> Data?
        let writeSecret: ((String, String, Data) throws -> Void)?
        let restricted: Bool
        let executable: URL
        /// The account's environment, for Codex's own renewal.
        let environment: [String: String]
    }

    private let queue = DispatchQueue(label: "Noodle.shared-logins")
    private let renewalCondition = NSCondition()
    private var bots: [ObjectIdentifier: Bot] = [:]
    private var timer: DispatchSourceTimer?
    /// Both collections are guarded by renewalCondition.
    private var renewing: Set<URL> = []
    private var failedRefreshes: [URL: FailedRefresh] = [:]

    /// A profile can be signed in again during a cooldown. Delay only the credentials that failed.
    private struct FailedRefresh {
        let digest: SHA256.Digest
        let retryAfter: Date

        init(_ login: Data, retryIn seconds: TimeInterval) {
            digest = SHA256.hash(data: login)
            retryAfter = Date().addingTimeInterval(seconds)
        }

        func delays(_ login: Data) -> Bool {
            Date() <= retryAfter && SHA256.hash(data: login) == digest
        }
    }

    /// Only one caller may spend a profile's refresh token. Other profiles can start or renew independently.
    private func withRenewal(in directory: URL, _ operation: (inout FailedRefresh?) -> Void) {
        let key = AgentStorageLayout.canonicalURL(directory)
        renewalCondition.lock()
        while renewing.contains(key) { renewalCondition.wait() }
        renewing.insert(key)
        var failure = failedRefreshes[key]
        renewalCondition.unlock()

        operation(&failure)

        renewalCondition.lock()
        failedRefreshes[key] = failure
        renewing.remove(key)
        renewalCondition.broadcast()
        renewalCondition.unlock()
    }

    public func add(_ owner: AnyObject, provider: HarnessProvider, workspace: URL, loginHome: URL,
                    secret: @escaping (String, String) throws -> Data?, writeSecret: ((String, String, Data) throws -> Void)?,
                    restricted: Bool, executable: URL, environment: [String: String]) {
        queue.async { [self] in
            bots[ObjectIdentifier(owner)] = Bot(provider: provider, workspace: workspace, loginHome: loginHome,
                                                secret: secret, writeSecret: writeSecret, restricted: restricted, executable: executable,
                                                environment: environment)
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(2))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.keepCurrent(Array(self.bots.values))
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// A bot that refreshed just before stopping still hands its login back.
    public func remove(_ owner: AnyObject) {
        queue.async { [self] in
            guard let bot = bots.removeValue(forKey: ObjectIdentifier(owner)) else { return }
            if bot.restricted { try? RestrictedHarnessStorage.exchange(provider: bot.provider, workspace: bot.workspace, loginHome: bot.loginHome) }
        }
    }

    func keepCurrent(_ running: [Bot]) {
        var refreshed = Set<URL>()
        for bot in running where bot.provider == .codex && refreshed.insert(bot.loginHome).inserted {
            refreshCodexIfDue(loginHome: bot.loginHome, executable: bot.executable, environment: bot.environment)
        }
        var renewed = Set<URL>()
        for bot in running where bot.provider == .claudeCode && bot.restricted && renewed.insert(bot.loginHome).inserted {
            // Write-back re-reads the item after the CLI returns. A sign-in during renewal takes precedence.
            refreshClaudeIfDue(workspace: bot.workspace, loginHome: bot.loginHome, executable: bot.executable,
                               secret: bot.secret, writeSecret: bot.writeSecret)
        }
        // Share a fresh read among bots during distribution, after all renewals and their write-backs.
        var items: [String: Data?] = [:]
        func secret(_ bot: Bot) -> (String, String) throws -> Data? {
            { service, account in
                let key = [bot.loginHome.path, service, account].joined(separator: "\n")
                if let item = items[key] { return item }
                let item = try? bot.secret(service, account)
                items[key] = item
                return item
            }
        }
        // The first pass collects a refresh; the second passes it to the bots before it.
        for _ in 0..<2 {
            for bot in running where bot.restricted {
                try? RestrictedHarnessStorage.exchange(provider: bot.provider, workspace: bot.workspace, loginHome: bot.loginHome,
                                                       secret: secret(bot))
            }
        }
    }

    /// Renews the Claude login a bot starts or runs on before Claude Code would, where Noodle
    /// keeps it, and in the Keychain item given `writeSecret`. Bots hold no refresh token, so
    /// they cannot renew it themselves; the exchange that follows hands every bot on the login
    /// its new access token. Waits for the renewal, so a bot starting on a due login starts on the new one.
    public func refreshClaudeIfDue(workspace: URL, loginHome: URL, executable: URL,
                                   secret: @escaping (String, String) throws -> Data? = { _, _ in nil },
                                   writeSecret: ((String, String, Data) throws -> Void)? = nil) {
        withRenewal(in: loginHome.appendingPathComponent(".claude", isDirectory: true)) { failure in
            let bot = HarnessLoginLog.bot(workspace)
            var due: Data?
            let renewed: Bool
            do {
                renewed = try RestrictedHarnessStorage.refreshLogin(provider: .claudeCode, workspace: workspace, loginHome: loginHome,
                                                                    secret: secret, writeSecret: writeSecret) { login in
                    guard ClaudeLoginRefresh.isDue(login), failure?.delays(login) != true else { return nil }
                    due = login
                    HarnessLoginLog.logger.notice("refresh-start bot=\(bot, privacy: .public) harness=claude-code login=\(HarnessLoginLog.fingerprint(login), privacy: .public) expires-in=\(ClaudeLoginRefresh.expiresIn(login) ?? 0)s")
                    return try ClaudeLoginRefresh.refresh(login, executable: executable)
                }
            } catch {
                renewed = false
                if due != nil { HarnessLoginLog.logger.error("refresh-failed bot=\(bot, privacy: .public) harness=claude-code error=\(String(describing: type(of: error)), privacy: .public)") }
            }
            guard let due else { return }
            failure = renewed ? nil : FailedRefresh(due, retryIn: 300)
            HarnessLoginLog.logger.notice("refresh-end bot=\(bot, privacy: .public) harness=claude-code login=\(HarnessLoginLog.fingerprint(due), privacy: .public) written=\(renewed)")
        }
    }

    /// Waits for the refresh, so a bot starting on a due login starts on the new one.
    public func refreshCodexIfDue(loginHome: URL, executable: URL, environment: [String: String]) {
        let home = loginHome.appendingPathComponent(".codex", isDirectory: true)
        withRenewal(in: home) { failure in
            guard let files = try? WorkspaceMailbox(workspace: loginHome, path: ".codex"), files.contains("auth.json"),
                  let auth = try? files.read("auth.json", limit: 1_048_576), CodexLoginRefresh.isDue(auth),
                  failure?.delays(auth) != true else { return }
            HarnessLoginLog.logger.notice("refresh-start harness=codex login=\(HarnessLoginLog.fingerprint(auth), privacy: .public)")
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var succeeded = false
            Task { @MainActor in
                let provider = CodexSetupProvider(codexHome: home, environment: environment)
                let status = try? await provider.refresh(for: HarnessInstallation(provider: .codex, executablePath: executable.path))
                succeeded = status == .authenticated
                done.signal()
            }
            if done.wait(timeout: .now() + 30) == .timedOut { succeeded = false }
            failure = succeeded ? nil : FailedRefresh(auth, retryIn: 3_600)
            let renewed = (try? files.read("auth.json", limit: 1_048_576)).map { HarnessLoginLog.fingerprint($0) } ?? "none"
            HarnessLoginLog.logger.notice("refresh-end harness=codex login=\(HarnessLoginLog.fingerprint(auth), privacy: .public) new=\(renewed, privacy: .public) renewed=\(succeeded)")
        }
    }
}
