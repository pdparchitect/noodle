// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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

    private let updateInterval: DispatchTimeInterval
    private let waitForCodex: (DispatchSemaphore) -> DispatchTimeoutResult

    init(updateInterval: DispatchTimeInterval = .seconds(15),
         waitForCodex: @escaping (DispatchSemaphore) -> DispatchTimeoutResult = { $0.wait(timeout: .now() + 30) }) {
        self.updateInterval = updateInterval
        self.waitForCodex = waitForCodex
    }

    private let queue = DispatchQueue(label: "Noodle.shared-logins")
    private let renewalCondition = NSCondition()
    private final class ProfileUpdates {
        let worker = DispatchQueue(label: "Noodle.shared-logins.profile")
        lazy var timer = DispatchSource.makeTimerSource(queue: worker)
        // Only the registry queue changes membership or retires the worker.
        var bots: [ObjectIdentifier: Bot] = [:]
        var pendingRemovals = 0
    }
    private var profiles: [URL: ProfileUpdates] = [:]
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
    private func beginRenewal(for key: URL) -> FailedRefresh? {
        renewalCondition.lock()
        defer { renewalCondition.unlock() }
        while renewing.contains(key) { renewalCondition.wait() }
        renewing.insert(key)
        return failedRefreshes[key]
    }

    private func finishRenewal(for key: URL, failure: FailedRefresh?) {
        renewalCondition.lock()
        failedRefreshes[key] = failure
        renewing.remove(key)
        renewalCondition.broadcast()
        renewalCondition.unlock()
    }

    public func add(_ owner: AnyObject, provider: HarnessProvider, workspace: URL, loginHome: URL,
                    secret: @escaping (String, String) throws -> Data?, writeSecret: ((String, String, Data) throws -> Void)?,
                    restricted: Bool, executable: URL, environment: [String: String]) {
        let directory = AgentStorageLayout.canonicalURL(loginHome.appendingPathComponent(provider.accountFolder ?? provider.rawValue, isDirectory: true))
        queue.async { [self] in
            let id = ObjectIdentifier(owner)
            if profiles[directory]?.bots[id] == nil { removeBot(id) }
            let profile: ProfileUpdates
            if let existing = profiles[directory] {
                profile = existing
            } else {
                profile = ProfileUpdates()
                profiles[directory] = profile
                profile.timer.schedule(deadline: .now() + updateInterval, repeating: updateInterval, leeway: .seconds(2))
                profile.timer.setEventHandler { [weak self, weak profile] in
                    guard let self, let profile else { return }
                    let bots = self.queue.sync { Array(profile.bots.values) }
                    self.keepCurrent(bots)
                }
                profile.timer.resume()
            }
            profile.bots[id] = Bot(provider: provider, workspace: workspace, loginHome: loginHome, secret: secret,
                                   writeSecret: writeSecret, restricted: restricted, executable: executable, environment: environment)
        }
    }

    /// A bot that refreshed just before stopping still hands its login back.
    public func remove(_ owner: AnyObject) {
        queue.async { self.removeBot(ObjectIdentifier(owner)) }
    }

    private func removeBot(_ id: ObjectIdentifier) {
        guard let (directory, profile) = profiles.first(where: { $0.value.bots[id] != nil }),
              let bot = profile.bots.removeValue(forKey: id) else { return }
        profile.pendingRemovals += 1
        profile.worker.async { [self] in
            if bot.restricted { try? RestrictedHarnessStorage.exchange(provider: bot.provider, workspace: bot.workspace, loginHome: bot.loginHome) }
            queue.async { [self] in
                profile.pendingRemovals -= 1
                if profile.bots.isEmpty && profile.pendingRemovals == 0 {
                    profile.timer.cancel()
                    profiles.removeValue(forKey: directory)
                }
            }
        }
    }

    /// One profile's worker renews its login once and distributes it to all its restricted bots.
    func keepCurrent(_ running: [Bot]) {
        if let bot = running.first, bot.provider == .codex {
            refreshCodexIfDue(loginHome: bot.loginHome, executable: bot.executable, environment: bot.environment)
        }
        let restricted = running.filter(\.restricted)
        if let bot = restricted.first, bot.provider == .claudeCode {
            refreshClaudeIfDue(workspace: bot.workspace, loginHome: bot.loginHome, executable: bot.executable,
                               secret: bot.secret, writeSecret: bot.writeSecret)
        }
        // Share a fresh read among bots during distribution, after all renewals and their write-backs.
        var items: [String: Data?] = [:]
        func secret(_ bot: Bot) -> (String, String) throws -> Data? {
            { service, account in
                let key = [service, account].joined(separator: "\n")
                if let item = items[key] { return item }
                let item = try? bot.secret(service, account)
                items[key] = item
                return item
            }
        }
        // The first pass collects a refresh; the second passes it to the bots before it.
        for _ in 0..<2 {
            for bot in restricted {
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
        let key = AgentStorageLayout.canonicalURL(loginHome.appendingPathComponent(".claude", isDirectory: true))
        var failure = beginRenewal(for: key)
        defer { finishRenewal(for: key, failure: failure) }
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

    /// Waits for the refresh, so a bot starting on a due login starts on the new one.
    public func refreshCodexIfDue(loginHome: URL, executable: URL, environment: [String: String]) {
        let home = loginHome.appendingPathComponent(".codex", isDirectory: true)
        let key = AgentStorageLayout.canonicalURL(home)
        let failure = beginRenewal(for: key)
        guard let files = try? WorkspaceMailbox(workspace: loginHome, path: ".codex"), files.contains("auth.json"),
              let auth = try? files.read("auth.json", limit: 1_048_576), CodexLoginRefresh.isDue(auth),
              failure?.delays(auth) != true else {
            finishRenewal(for: key, failure: failure)
            return
        }
        HarnessLoginLog.logger.notice("refresh-start harness=codex login=\(HarnessLoginLog.fingerprint(auth), privacy: .public)")
        let done = DispatchSemaphore(value: 0)
        // The RPC owns this profile until it completes, including when the waiting caller cancels it.
        let renewal = Task.detached { [self] in
            let provider = await CodexSetupProvider(codexHome: home, environment: environment)
            let status = try? await provider.refresh(for: HarnessInstallation(provider: .codex, executablePath: executable.path))
            let succeeded = status == .authenticated
            let renewed = (try? files.read("auth.json", limit: 1_048_576)).map { HarnessLoginLog.fingerprint($0) } ?? "none"
            HarnessLoginLog.logger.notice("refresh-end harness=codex login=\(HarnessLoginLog.fingerprint(auth), privacy: .public) new=\(renewed, privacy: .public) renewed=\(succeeded)")
            finishRenewal(for: key, failure: succeeded ? nil : FailedRefresh(auth, retryIn: 3_600))
            done.signal()
        }
        if waitForCodex(done) == .timedOut { renewal.cancel() }
    }
}
