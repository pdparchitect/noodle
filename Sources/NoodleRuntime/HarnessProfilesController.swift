// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import NoodleCore

/// Noodle-owned harness logins. Each profile signs in through the same
/// account-only session as its harness's default login, pointed at its own home.
@MainActor @Observable
public final class HarnessProfilesController {
    public private(set) var profiles: [HarnessProfile] = []
    /// The default logins that use Amazon Bedrock, by harness; named profiles carry theirs in `profiles`.
    public private(set) var defaultBedrock: [HarnessProvider: BedrockLogin] = [:]
    public private(set) var authentication: [UUID: HarnessAuthenticationStatus] = [:]
    public private(set) var errors: [UUID: String] = [:]
    public private(set) var activity: [UUID: String] = [:]
    public private(set) var challenges: [UUID: HarnessSignInChallenge] = [:]
    /// The command a profile signs in with from Terminal, once the person asks to.
    public private(set) var terminalSignIns: [UUID: String] = [:]
    @ObservationIgnored private let store: HarnessProfileStore
    /// Where a profile's plan limits go when its sign-in check reads them.
    @ObservationIgnored public var subscriptionUsage: SubscriptionUsageStore?
    /// Called with the profile once a sign-in here completes, so bots waiting on it retry at once.
    @ObservationIgnored public var onSignedIn: ((UUID) -> Void)?
    @ObservationIgnored private var operations: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    /// Settings refreshes and bot retry checks can overlap. Only the current check for a login can report it.
    @ObservationIgnored private var statusChecks: [UUID: UUID] = [:]
    /// Bots recovering together share one host reply. Key it by check token so changing a login
    /// invalidates every waiter without letting a late reply affect the replacement check.
    @ObservationIgnored private var retries: [UUID: (installation: HarnessInstallation, task: Task<HarnessAuthenticationStatus, Error>, waiters: Int)] = [:]
    /// Who each profile is signed in as, when its check could tell. Kept only while the app runs.
    public private(set) var accounts: [UUID: String] = [:]
    /// The name the check under way reported, until it returns.
    @ObservationIgnored private var reportedAccounts: [UUID: String] = [:]
    @ObservationIgnored private let accountProvider: (HarnessProfile) -> (any HarnessProfileAccount)?
    @ObservationIgnored private let signOutLogin: @MainActor (HarnessProfile) async throws -> Void

    /// `signOut` removes a profile's login; by default the Agent Host does, as it signs in.
    public convenience init(store: HarnessProfileStore, signOut: (@MainActor (HarnessProfile) async throws -> Void)? = nil) {
        self.init(store: store, signOut: signOut ?? { try await HarnessProfileAccounts.signOut($0, store: store) },
                  accountProvider: { HarnessProfileAccounts.provider(for: $0, store: store) })
    }

    /// `accountProvider` checks and signs in to a profile, for a host that runs its harnesses itself, as Noodle on a PC does.
    public init(store: HarnessProfileStore, signOut: (@MainActor (HarnessProfile) async throws -> Void)? = nil,
         accountProvider: @escaping (HarnessProfile) -> (any HarnessProfileAccount)?) {
        self.store = store
        self.accountProvider = accountProvider
        signOutLogin = signOut ?? { try await HarnessAccountOperation().signOut(profile: $0.id) }
        reload()
    }

    public func profiles(for provider: HarnessProvider) -> [HarnessProfile] {
        profiles.filter { $0.provider == provider }
    }

    public func profile(_ id: UUID?) -> HarnessProfile? {
        profiles.first { $0.id == id }
    }

    /// `id` when it is a profile of the harness named by `harnessIdentifier`; nil otherwise, the harness's default login.
    public func validProfile(_ id: UUID?, harnessIdentifier: String?) -> UUID? {
        guard let profile = profile(id), profile.provider.rawValue == harnessIdentifier else { return nil }
        return profile.id
    }

    func reload() {
        profiles = (try? store.load()) ?? []
        defaultBedrock = HarnessProvider.allCases.filter(\.supportsBedrock).reduce(into: [:]) { logins, provider in
            logins[provider] = (try? store.profile(HarnessProfileStore.defaultID(provider)))?.bedrock
        }
    }

    /// The Amazon Bedrock login a profile, the default one included, uses instead of its vendor's account.
    public func bedrock(_ profile: HarnessProfile) -> BedrockLogin? {
        profile.id == HarnessProfileStore.defaultID(profile.provider) ? defaultBedrock[profile.provider] : self.profile(profile.id)?.bedrock
    }

    /// Where a login signs in: a Bedrock login still without its account and role finishes setting up, OpenCode
    /// signs in through its own server, and every other login through its harness. The Default login's too.
    public func signInRoute(_ profile: HarnessProfile) -> HarnessSignInRoute {
        if let login = bedrock(profile) { return login.isComplete ? .harness : .setUpBedrock }
        return profile.provider == .openCode ? .openCode : .harness
    }

    /// Switches a profile, the default one included, between its vendor's account (nil) and Amazon Bedrock.
    /// Leaving Bedrock forgets its sign-in; the vendor's login was kept all along.
    public func setBedrock(_ login: BedrockLogin?, for profile: HarnessProfile) throws {
        let previous = bedrock(profile)
        _ = try store.setBedrock(login, for: profile)
        if login == nil, previous != nil { try BedrockLogins.shared.signOut(profile: profile.id) }
        BedrockLogins.shared.forgetKeys(profile: profile.id)
        authentication[profile.id] = nil
        accounts[profile.id] = nil
        reload()
    }

    public func create(provider: HarnessProvider, named name: String) throws -> HarnessProfile {
        let profile = try store.create(provider: provider, named: name)
        reload()
        return profile
    }

    public func rename(_ profile: HarnessProfile, to name: String) throws {
        _ = try store.rename(profile, to: name)
        reload()
    }

    public func delete(_ profile: HarnessProfile) throws {
        cancel(profile)
        try store.delete(profile)
        subscriptionUsage?.forget(profile.provider, profile: profile.id)
        authentication[profile.id] = nil
        accounts[profile.id] = nil
        errors[profile.id] = nil
        terminalSignIns[profile.id] = nil
        reload()
    }

    /// Signs the profile out of this app, keeping it to sign in to again. `then` runs once
    /// its login is gone, so the bots that used it can stop using their copies.
    public func signOut(_ profile: HarnessProfile, then done: @escaping @MainActor () -> Void = {}) {
        guard operations[profile.id] == nil else { return }
        let id = profile.id, token = UUID(), signOut = signOutLogin
        statusChecks[id] = nil
        reportedAccounts[id] = nil
        errors[id] = nil
        terminalSignIns[id] = nil
        activity[id] = "Signing out…"
        let task = Task { [weak self] in
            defer { self?.finish(id, token: token) }
            do {
                try await signOut(profile)
                done()
                guard let self, self.operations[id]?.id == token else { return }
                self.record(id, .unauthenticated)
                self.subscriptionUsage?.forget(profile.provider, profile: id)
            } catch {
                guard let self, self.operations[id]?.id == token else { return }
                if !(error is CancellationError), !Task.isCancelled { self.errors[id] = error.localizedDescription }
            }
        }
        operations[id] = (token, task)
    }

    private func record(_ id: UUID, _ status: HarnessAuthenticationStatus?) {
        authentication[id] = status
        let reported = reportedAccounts.removeValue(forKey: id)
        accounts[id] = status == .authenticated ? reported ?? accounts[id] : nil
    }

    public func refresh(_ installation: HarnessInstallation) async {
        let candidates = profiles(for: installation.provider).filter { profile in
            operations[profile.id] == nil && statusChecks[profile.id].flatMap { retries[$0]?.installation } != installation
        }
        let token = UUID()
        // Reserve the entire batch before suspending. Removing a harness or changing a later
        // profile while the first one answers also supersedes the rest of this older refresh.
        for profile in candidates { statusChecks[profile.id] = token }
        defer {
            for profile in candidates where statusChecks[profile.id] == token { statusChecks[profile.id] = nil }
        }
        for profile in candidates where statusChecks[profile.id] == token {
            do { _ = try await check(profile, installation: installation, token: token) }
            catch { return } // A cancelled refresh leaves the last completed check alone.
        }
    }

    /// A sign-in check for one profile, so a bot waiting on sign-in can ask in the background.
    public func signedIn(_ id: UUID, installation: HarnessInstallation) async -> Bool? {
        guard !Task.isCancelled, installation.isAvailable, operations[id] == nil, let profile = profile(id),
              profile.provider == installation.provider else { return nil }
        let token: UUID
        if let current = statusChecks[id], retries[current]?.installation == installation {
            token = current
            retries[token]?.waiters += 1
        } else {
            token = UUID()
            statusChecks[id] = token
        }
        defer {
            if let count = retries[token]?.waiters, count > 1 {
                retries[token]?.waiters -= 1
            } else {
                retries[token] = nil
                if statusChecks[id] == token { statusChecks[id] = nil }
            }
        }
        let status = try? await check(profile, installation: installation, token: token, retry: true)
        guard statusChecks[id] == token, !Task.isCancelled else { return nil }
        return status.map { $0 != .unauthenticated }
    }

    private func check(_ profile: HarnessProfile, installation: HarnessInstallation, token: UUID, retry: Bool = false) async throws -> HarnessAuthenticationStatus? {
        let id = profile.id
        try Task.checkCancellation()
        let status: HarnessAuthenticationStatus
        do {
            if let pending = retries[token] {
                status = try await pending.task.value
            } else {
                guard installation.isAvailable, let provider = setupProvider(for: profile, token: token) else {
                    record(id, nil)
                    terminalSignIns[id] = nil
                    return nil
                }
                if retry {
                    let task = Task { try await provider.status(for: installation) }
                    retries[token] = (installation, task, 1)
                    status = try await task.value
                } else {
                    status = try await provider.status(for: installation)
                }
            }
        }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            guard statusChecks[id] == token, self.profile(id) != nil else { return nil }
            record(id, nil)
            errors[id] = error.localizedDescription
            return nil
        }
        try Task.checkCancellation()
        guard statusChecks[id] == token, self.profile(id) != nil else { return nil }
        record(id, status)
        errors[id] = nil
        if status != .unauthenticated { terminalSignIns[id] = nil }
        return status
    }

    /// A sign-in finished in its own sheet, as OpenCode's does: the login is checked again,
    /// and the bots waiting for it are retried.
    public func signedInElsewhere(_ profile: HarnessProfile, installation: HarnessInstallation) async {
        terminalSignIns[profile.id] = nil
        errors[profile.id] = nil
        if await signedIn(profile.id, installation: installation) == true { onSignedIn?(profile.id) }
    }

    public func signIn(_ profile: HarnessProfile, installation: HarnessInstallation) {
        guard operations[profile.id] == nil, installation.isAvailable, installation.provider == profile.provider else { return }
        let id = profile.id, token = UUID()
        guard let provider = setupProvider(for: profile, token: token) else { return }
        statusChecks[id] = nil
        errors[id] = nil
        if let command = terminalSignIn(for: profile, installation: installation) {
            terminalSignIns[id] = command
            return
        }
        activity[id] = "Starting sign-in…"
        let task = Task { [weak self] in
            defer { self?.finish(id, token: token) }
            do {
                let status = try await provider.signIn(for: installation) { [weak self] challenge in
                    guard let self, self.operations[id]?.id == token else { return }
                    self.challenges[id] = challenge
                    self.activity[id] = "Waiting for sign-in…"
                }
                try Task.checkCancellation()
                guard let self, self.operations[id]?.id == token else { return }
                self.record(id, status)
                if status != .unauthenticated { self.onSignedIn?(id) }
            } catch {
                guard let self, self.operations[id]?.id == token else { return }
                if !(error is CancellationError), !Task.isCancelled { self.errors[id] = error.localizedDescription }
            }
        }
        operations[id] = (token, task)
    }

    public func cancel(_ profile: HarnessProfile) {
        statusChecks[profile.id] = nil
        reportedAccounts[profile.id] = nil
        terminalSignIns[profile.id] = nil
        guard let operation = operations[profile.id] else { return }
        operation.task.cancel()
        finish(profile.id, token: operation.id)
    }

    public func cancelAll() { profiles.forEach(cancel) }

    private func finish(_ id: UUID, token: UUID) {
        guard operations[id]?.id == token else { return }
        operations[id] = nil; activity[id] = nil; challenges[id] = nil
    }

    private func setupProvider(for profile: HarnessProfile, token: UUID) -> (any HarnessProfileAccount)? {
        let provider = accountProvider(profile)
        let id = profile.id
        let isCurrent = { [weak self] in self?.statusChecks[id] == token || self?.operations[id]?.id == token }
        HarnessProfileAccounts.usageReporting(provider)?.onUsage = { [weak usage = self.subscriptionUsage] in
            if isCurrent() { usage?.record($0, provider: profile.provider, profile: id) }
        }
        reportedAccounts[id] = nil
        provider?.onAccount = { [weak self] name in
            if isCurrent() { self?.reportedAccounts[id] = name }
        }
        return provider
    }

    private func terminalSignIn(for profile: HarnessProfile, installation: HarnessInstallation) -> String? {
        HarnessProfileAccounts.terminalSignIn(for: profile, installation: installation, store: store)
    }
}

public extension HarnessProfilesController {
    /// Deletes the login profile after moving its bots back to their harness's default login, never to another
    /// account, then restarts them. Stops at the first failure, before the profile is gone.
    func delete(_ profile: HarnessProfile, movingBotsAmong agents: [AgentRecord], runtime: AgentRuntimeCoordinator,
                repository: WorkspaceRepository) throws {
        let affected = agents.filter { (try? repository.loadAgentHarnessProfile($0)) == profile.id }
        for agent in affected { try repository.updateAgentHarnessProfile(agent, profile: nil) }
        try delete(profile)
        for agent in affected { runtime.restart(agent: agent, repository: repository) }
    }
}

public extension AgentRuntimeCoordinator {
    /// Bots keep a copy of the login they started with; restarting those it signs in drops a signed-out one, so they
    /// wait for the next sign-in instead.
    func restart(_ agents: [AgentRecord], signedInWith profile: HarnessProfile, repository: WorkspaceRepository) {
        for agent in repository.agents(among: agents, signedInWith: profile) { restart(agent: agent, repository: repository) }
    }

    /// Profiles a bot running on them waits to sign in to again: its own, or the one it moved to on a fallback. The
    /// sign-in check only reads the saved login, so it still says signed in after the vendor refused that login. Only
    /// bots waiting for sign-in have their profile read.
    func profilesWaitingForSignIn(_ provider: HarnessProvider, among agents: [AgentRecord], repository: WorkspaceRepository) -> Set<UUID> {
        Set(agents.compactMap { agent in
            guard snapshot(for: agent.id).failure == .authenticationRequired,
                  (runningHarness(for: agent.id) ?? HarnessProvider(rawValue: agent.harnessIdentifier ?? "")) == provider else { return nil }
            return runningProfile(for: agent, repository: repository)
        })
    }
}

public extension WorkspaceRepository {
    /// The bots a login signs in: those on the profile, or, for a harness's Default login, those of the harness that
    /// chose no profile.
    func agents(among agents: [AgentRecord], signedInWith profile: HarnessProfile) -> [AgentRecord] {
        let isDefault = profile.id == HarnessProfileStore.defaultID(profile.provider)
        return agents.filter { agent in
            guard agent.harnessIdentifier == profile.provider.rawValue else { return false }
            let chosen = (try? loadAgentHarnessProfile(agent)) ?? nil
            return chosen == profile.id || isDefault && chosen == nil
        }
    }
}

public enum HarnessSignInRoute: Equatable, Sendable {
    case setUpBedrock, openCode, harness
}

/// How a profile's login is checked and signed in, for named profiles and default logins alike.
@MainActor enum HarnessProfileAccounts {
    fileprivate static func provider(for profile: HarnessProfile, store: HarnessProfileStore) -> (any HarnessProfileAccount)? {
        switch profile.provider {
        case .codex: BedrockOrVendorAccount(vendor: CodexAccountProvider(codexHome: store.accountHome(profile), profile: profile.id),
                                            profile: profile, store: store)
        case .claudeCode, .openCode: BedrockOrVendorAccount(vendor: HostProfileSetupProvider(profile: profile), profile: profile, store: store)
        case .grokBuild, .muse, .fx, .antigravity, .copilot, .devin: HostProfileSetupProvider(profile: profile)
        default: nil
        }
    }

    /// The account check inside a login's setup that also reads its plan limits: Codex's, or FX's Token Pass.
    static func usageReporting(_ setup: Any?) -> (any HarnessUsageReporting)? {
        let account = (setup as? DefaultLoginSetupProvider)?.account ?? setup
        return ((account as? BedrockOrVendorAccount)?.vendor ?? account) as? any HarnessUsageReporting
    }

    /// Removes a login: a Bedrock sign-in here, a vendor's through the Agent Host, which signed it in.
    static func signOut(_ profile: HarnessProfile, store: HarnessProfileStore?) async throws {
        if (try? store?.profile(profile.id))?.bedrock != nil { try BedrockLogins.shared.signOut(profile: profile.id) }
        else { try await HarnessAccountOperation().signOut(profile: profile.id) }
    }

    static func usesBedrock(_ profile: HarnessProfile, store: HarnessProfileStore) -> Bool {
        (try? store.profile(profile.id))?.bedrock != nil
    }

    /// Antigravity and OpenCode have no login the host can run; the person signs
    /// in from Terminal, pointed at the profile's folders.
    static func terminalSignIn(for profile: HarnessProfile, installation: HarnessInstallation,
                               store: HarnessProfileStore) -> String? {
        // Bedrock signs in here, in the browser.
        guard !usesBedrock(profile, store: store) else { return nil }
        return switch profile.provider {
        case .antigravity: AntigravitySetupProvider.command(for: installation, home: store.loginHome(profile))
        // A private server, so no background service is left running for the profile.
        case .openCode: OpenCodeSetupProvider.command(for: installation, environment: store.environment(profile)) + " auth login --standalone"
        default: nil
        }
    }

    /// Each harness's setup, signing in and checking its default login. Each folder is
    /// made when a check or sign-in first needs it.
    static func defaultLogins(_ store: HarnessProfileStore) -> [HarnessProvider: any HarnessSetupProviding] {
        let guides: [HarnessProvider: HarnessInstallationGuide] = [
            .claudeCode: ClaudeCodeSetupProvider.installationGuide, .fx: FxSetupProvider.installationGuide,
            .grokBuild: GrokSetupProvider.installationGuide, .muse: MuseSetupProvider.installationGuide,
            .openCode: OpenCodeSetupProvider.installationGuide, .antigravity: AntigravitySetupProvider.installationGuide,
            .copilot: CopilotSetupProvider.installationGuide, .devin: DevinSetupProvider.installationGuide
        ]
        var providers: [HarnessProvider: any HarnessSetupProviding] = [.apple: AppleSetupProvider()]
        for provider in HarnessProvider.allCases where provider.supportsProfiles {
            let profile = HarnessProfileStore.defaultRecord(provider)
            let prepare = { _ = try store.defaultProfile(provider) }
            if provider == .codex {
                let codex = CodexAccountProvider(codexHome: store.accountHome(profile), profile: profile.id, prepare: prepare)
                providers[provider] = DefaultLoginSetupProvider(guide: codex.installationGuide,
                    account: BedrockOrVendorAccount(vendor: codex, profile: profile, store: store), profile: profile, store: store, prepare: prepare)
            } else if let guide = guides[provider], let account = Self.provider(for: profile, store: store) {
                providers[provider] = DefaultLoginSetupProvider(guide: guide, account: account, profile: profile, store: store, prepare: prepare)
            }
        }
        return providers
    }
}

/// A harness's installation guide, with sign-in and its check on the default login.
@MainActor fileprivate final class DefaultLoginSetupProvider: HarnessSetupProviding, HarnessAccountNaming {
    let installationGuide: HarnessInstallationGuide
    let account: any HarnessProfileAccount
    let profile: HarnessProfile
    let store: HarnessProfileStore
    let prepare: () throws -> Void

    init(guide: HarnessInstallationGuide, account: any HarnessProfileAccount, profile: HarnessProfile,
         store: HarnessProfileStore, prepare: @escaping () throws -> Void) {
        installationGuide = guide; self.account = account; self.profile = profile; self.store = store; self.prepare = prepare
    }

    var onAccount: (@MainActor (String) -> Void)? {
        get { account.onAccount }
        set { account.onAccount = newValue }
    }

    func terminalSignIn(for installation: HarnessInstallation) -> String? {
        try? prepare()
        return HarnessProfileAccounts.terminalSignIn(for: profile, installation: installation, store: store)
    }
    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus {
        try prepare()
        let status = try await account.status(for: installation)
        // OpenCode's free models need no account; Bedrock does.
        return profile.provider == .openCode && status == .unauthenticated && !HarnessProfileAccounts.usesBedrock(profile, store: store)
            ? .notRequired : status
    }
    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus {
        try prepare()
        return try await account.signIn(for: installation, onChallenge: onChallenge)
    }
}

/// The account half of harness setup; a profile has no installation of its own.
@MainActor public protocol HarnessProfileAccount: HarnessAccountNaming {
    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus
    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus
}

extension CodexAccountProvider: HarnessProfileAccount, HarnessUsageReporting {}

/// An account check that can read the account's plan limits too.
@MainActor protocol HarnessUsageReporting: AnyObject {
    var onUsage: (@MainActor (SubscriptionUsage) -> Void)? { get set }
}

/// A harness that can also reach its models through Amazon Bedrock: the profile's record says which login is
/// checked and signed in, read each time since the person can switch it while the app runs.
@MainActor fileprivate final class BedrockOrVendorAccount: HarnessProfileAccount {
    let vendor: any HarnessProfileAccount
    private let profile: HarnessProfile
    private let store: HarnessProfileStore
    var onAccount: (@MainActor (String) -> Void)? {
        didSet { vendor.onAccount = onAccount }
    }

    init(vendor: any HarnessProfileAccount, profile: HarnessProfile, store: HarnessProfileStore) {
        self.vendor = vendor; self.profile = profile; self.store = store
    }

    private var bedrock: BedrockLogin? { (try? store.profile(profile.id))?.bedrock }

    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus {
        guard let login = bedrock else { return try await vendor.status(for: installation) }
        guard try await BedrockLogins.shared.isSignedIn(profile: profile.id, login: login) else { return .unauthenticated }
        onAccount?(login.accountLabel)
        return .authenticated
    }

    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus {
        guard let login = bedrock else { return try await vendor.signIn(for: installation, onChallenge: onChallenge) }
        try await BedrockLogins.shared.signIn(profile: profile.id, login: login, onChallenge: onChallenge)
        return try await status(for: installation)
    }
}

/// Grok Build, Muse Code, Claude Code, FX, Copilot and Devin sign in through the Agent Host, which
/// resolves the profile's folder itself and runs the harness's own login.
/// Antigravity and OpenCode have no such login: the host only checks the profile.
@MainActor private final class HostProfileSetupProvider: HarnessProfileAccount, HarnessUsageReporting {
    private let profile: HarnessProfile
    var onAccount: (@MainActor (String) -> Void)?
    var onUsage: (@MainActor (SubscriptionUsage) -> Void)?
    init(profile: HarnessProfile) { self.profile = profile }

    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus {
        try await run(installation, signIn: false, onChallenge: nil)
    }
    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus {
        try await run(installation, signIn: true, onChallenge: onChallenge)
    }
    private func run(_ installation: HarnessInstallation, signIn: Bool,
                     onChallenge: (@MainActor (HarnessSignInChallenge) -> Void)?) async throws -> HarnessAuthenticationStatus {
        guard installation.provider == profile.provider, let path = installation.executablePath else {
            throw HarnessSetupError("Install the harness first.")
        }
        return try await HarnessAccountOperation().run(executablePath: path, signIn: signIn, provider: profile.provider,
                                                       profile: profile.id, onChallenge: onChallenge,
                                                       onUsage: onUsage, onAccount: onAccount)
    }
}
