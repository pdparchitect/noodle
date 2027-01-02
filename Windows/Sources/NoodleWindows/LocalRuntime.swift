// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubCore
import HubLink
import NoodleBrand
import NoodleCore
import NoodleHarnessExecution
import NoodleRuntime
import NoodleToolConnections
import WinSDK

/// Runs this PC's bots in the app using the shared runtime and workspace store.
@MainActor final class LocalRuntime {
    static var defaultRoot: URL {
        if let path = ProcessInfo.processInfo.environment["NOODLE_LOCAL_DATA"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return HubSource.folder.appendingPathComponent("Workspace", isDirectory: true)
    }

    let repository: WorkspaceRepository
    let hub: HubBots
    let desktopHub: DesktopHub
    /// This PC's tool connections, which its bots are given.
    let toolConnections: HubConnections
    /// Why tool sign-ins cannot be kept on this PC, when the key for them cannot be unlocked.
    let toolCredentialProblem: String?
    let owner: HubUser
    let coordinator: AgentRuntimeCoordinator
    /// The calls this PC's bots hold for the person, and their decisions on them, as on a Mac.
    let approvals = AgentApprovalDesk()
    /// What this PC's bots used, for Usage, and the budgets the person gave them.
    let usage: UsageHistory
    let budgets: BotBudgets
    /// Sign-ins this PC started, until the shared flow for each ends, worked or not.
    private var signInWaits: [Foundation.UUID: SignInWait] = [:]
    /// Connections whose sign-in flow just returned, which `onSignInEnded`, coming right after, ends the waits of.
    private var signInsEnding: Set<Foundation.UUID> = []
    private let discovery: HarnessDiscovery
    /// The copies of the harnesses Noodle installs and keeps updated, as on a Mac.
    let managedHarnesses: ManagedHarnessStore
    /// Installing, signing in to and checking this PC's harnesses, as every app does it.
    let harnessSetup: HarnessSetupController
    let harnessLogins: [HarnessProvider: LocalHarnessLogin]
    let harnessInstaller: LocalHarnessInstaller
    /// The person's other logins of a harness, which bots can run on instead of its default one.
    let harnessProfiles: HarnessProfilesController
    /// Keeps the copies Noodle installed current while the app runs.
    private var harnessUpdates: Task<Void, Never>?
    /// How long an update of the person's own installation waits for its bots to finish their turns.
    var updateWait: Duration = .seconds(120)
    /// What to tell the person of a bot here, as Noodle on a Mac notifies it: a title, the words, the bot's conversation,
    /// and whether it is told even while the app is in front, as a sign-in that is needed is, unlike a pause.
    var onAlert: ((_ title: String, _ body: String, _ conversation: Foundation.UUID?, _ whileInFront: Bool) -> Void)?

    /// `credentialKey` unwraps this PC's key for tool sign-ins; tests give their own, so the person's key is left alone, and
    /// their own `defaults`, `discovery` and stand-in processes so no harness runs.
    init(root: URL, messenger: URL, credentialKey loadCredentialKey: @MainActor () throws -> Data = ToolCredentialKey.load,
         defaults: UserDefaults = .standard, discovery supplied: HarnessDiscovery? = nil,
         makeProcess: (@MainActor (AgentRuntimeLaunch) -> any AgentRuntimeProcess)? = nil) throws {
        let repository = WorkspaceRepository(rootURL: root, launcherExecutableURL: messenger, handlesToolRequests: true)
        try repository.prepare()
        let profiles = repository.harnessProfiles
        let managedHarnesses = repository.managedHarnesses
        self.managedHarnesses = managedHarnesses
        let discovery = supplied ?? HarnessDiscovery(managedHarnesses: managedHarnesses)
        self.discovery = discovery
        // Noodle's copy goes once the person has their own, unless they chose Noodle's, as on a Mac: before any bot starts.
        discovery.removeSupersededManagedHarnesses()
        let sandbox = RestrictedTokenSandbox(messenger: messenger)
        func connection(_ workspace: URL, profile: Foundation.UUID?) -> SandboxedHarnessConnection {
            SandboxedHarnessConnection(workspace: workspace, profiles: profiles, profileOverride: profile,
                                       messenger: messenger, isolation: sandbox, loginEnvironment: { login in
                RestrictedTokenSandbox.environment(login: login, profiles: profiles, messenger: messenger)
            }, prepareLogin: { provider, login, workspace in
                try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace,
                                                     loginHome: profiles.loginHome(login), secret: { _, _ in nil })
            }, missingLogin: { provider in
                RestrictedHarnessStorage.missingLogin("Sign in to \(provider.displayName) in Noodle Settings.")
            }, trustProgram: { provider, program in
                // Noodle's copy is held to its vendor's signature at each start, as on a Mac; an unchanged one is
                // checked once while the app runs.
                _ = try managedHarnesses.trustedExecutable(at: program.path, provider: provider)
            })
        }
        // Claude Code, Codex, Muse Code and Grok Build are on until the person turns one off, and the rest off until
        // turned on, with the choice kept, as on the Mac.
        let selection = HarnessSelection(defaults: defaults, onByDefault: Set(Self.harnesses.map(\.provider).filter(\.isOnByDefault)))
        let runtime = AgentRuntimeCoordinator(discovery: discovery, defaults: defaults,
                                              memory: RuntimeMemory(file: root.appendingPathComponent("runtime-memory.json")),
                                              harnesses: selection, makeProcess: makeProcess ?? { launch in
            launch.makeProcess { connection(launch.workspaceURL, profile: launch.profileOverride) }
        }, connectHarness: { _, workspace in
            connection(workspace, profile: nil)
        })
        runtime.harnessProfiles = profiles
        coordinator = runtime
        let usage = UsageHistory(url: root.appendingPathComponent("usage.sqlite")), budgets = BotBudgets(usage: usage)
        self.usage = usage
        self.budgets = budgets
        runtime.onUsage = { sample in
            usage.record(sample)
            budgets.check()
        }
        runtime.recordedUsage = { usage.recorded(session: $0) }
        let access = HubAccess(url: root.appendingPathComponent("access.json"), personal: true)
        guard let owner = access.users.first else { throw CocoaError(.fileReadCorruptFile) }
        // Tool sign-ins are encrypted on this PC with a key DPAPI keeps for the person. Without the key the store stays
        // locked, with no systemd key to fall back on: saved sign-ins can still be removed, and no new one is accepted.
        let credentialKey: Data?
        do {
            credentialKey = try loadCredentialKey()
            toolCredentialProblem = nil
        } catch {
            NoodleApp.log.error("Tool sign-ins are unavailable: \(error.localizedDescription, privacy: .public)")
            credentialKey = nil
            toolCredentialProblem = error.localizedDescription
        }
        let toolService = ToolConnectionService(namespace: "com.pdparchitect.noodle.windows",
                                                credentialDirectory: root.appendingPathComponent("ToolCredentials", isDirectory: true),
                                                credentialKey: credentialKey, credentialEnvironment: [:])
        let connections = HubConnections(root: root, access: access, service: toolService,
                                         tools: ToolProviderRegistry(), assignments: ToolAssignmentStore())
        toolConnections = connections
        hub = HubBots(repository: repository, runtime: runtime, access: access, connections: connections,
                       computers: nil, browsers: nil, applets: nil,
                       uploads: root.appendingPathComponent("Uploads", isDirectory: true),
                       readMarks: root.appendingPathComponent("read.json"),
                       pins: root.appendingPathComponent("pins.json"),
                       notifications: root.appendingPathComponent("notifications.json"),
                       shares: PrivateShares(repository: repository, key: credentialKey.map { key in { @Sendable in key } }
                                             ?? PrivateShares.temporaryKey()))
        // This PC holds its suspended bots itself, as Noodle on a Mac does: they take no new turn until unsuspended.
        hub.appliesSuspensions = true
        hub.schedulesPersonalGroups = true
        hub.budgets = budgets
        // Bots nobody chose an icon for get one of Noodle's faces, once, as on the Mac.
        hub.chooseFaces = { BotFaces.faces(for: $0, avoiding: $1) }
        desktopHub = DesktopHub(repository: repository, access: access, bots: hub, connections: connections)
        self.repository = repository
        self.owner = owner
        var holdBots: @MainActor (HarnessProvider) async throws -> @MainActor () -> Void = { _ in {} }
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: managedHarnesses),
                                              ownExecutable: { discovery.ownExecutable($0)?.path },
                                              pauseBots: { try await holdBots($0) })
        harnessInstaller = installer
        harnessLogins = Dictionary(uniqueKeysWithValues: Self.harnesses.map { harness in
            (harness.provider, LocalHarnessLogin(harness, profiles: profiles))
        })
        let harnessProfiles = HarnessProfilesController(store: profiles, signOut: { try profiles.signOut($0, deleteSecret: { _, _ in }) },
                                                        accountProvider: { profile in
            Self.harnesses.first { $0.provider == profile.provider }.map { LocalHarnessLogin($0, profiles: profiles, named: profile.id) }
        })
        harnessProfiles.subscriptionUsage = runtime.subscriptionUsage
        self.harnessProfiles = harnessProfiles
        harnessSetup = HarnessSetupController(
            providers: harnessLogins, defaults: defaults,
            // The Mac's version check, with the harness asked here rather than by an Agent Host, off the main thread
            // as it waits for the harness to answer.
            versionChecker: HarnessVersionChecker(inspect: { installation in
                guard let path = installation.executablePath else { throw HarnessSetupError("Install the harness first.") }
                let environment = ProcessInfo.processInfo.environment
                return try await Task.detached {
                    try HarnessVersionInspection.inspect(provider: installation.provider, executable: URL(fileURLWithPath: path),
                                                         environment: environment)
                }.value
            }),
            installer: installer,
            profiles: profiles, signOut: { login in try profiles.signOut(login, deleteSecret: { _, _ in }) })
        holdBots = { [weak self] provider in try await self?.holdBots(on: provider) ?? {} }
        runtime.connectSignIns(setup: harnessSetup, profiles: harnessProfiles, repository: repository) {
            (try? repository.loadAgents()) ?? []
        }
        runtime.onSignInRequired = { [weak self] id in self?.signInRequired(id) }
        runtime.onPaused = { [weak self] id in self?.paused(id) }
        // The shared sign-in says which person's sign-in ended, not which connection's: the flow says that, just before.
        let flow = connections.signInFlow
        connections.signInFlow = { [weak self] record, redirect, browser in
            do {
                let signed = try await flow(record, redirect, browser)
                await self?.signInEnding(record.id)
                return signed
            } catch {
                await self?.signInEnding(record.id)
                throw error
            }
        }
        let ended = connections.onSignInEnded
        connections.onSignInEnded = { [weak self] user in
            ended?(user)
            MainActor.assumeIsolated { self?.endSignIns() }
        }
        Self.connect(approvals, to: hub, repository: repository, owner: owner)
    }

    private func signInEnding(_ id: Foundation.UUID) { signInsEnding.insert(id) }

    /// A bot waits until the person signs in to its harness again, said with the harness's name, as on the Mac.
    private func signInRequired(_ id: Foundation.UUID) {
        guard let agent = try? repository.loadAgents().first(where: { $0.id == id }) else { return }
        let harness = HarnessProvider(rawValue: agent.harnessIdentifier ?? "")?.displayName ?? "The harness"
        onAlert?(agent.displayName, "\(harness) needs you to sign in again.", conversation(of: id), true)
    }

    /// A bot paused until Kick, for a reason other than a sign-in: why, in a few words and in full.
    private func paused(_ id: Foundation.UUID) {
        guard let agent = try? repository.loadAgents().first(where: { $0.id == id }) else { return }
        let snapshot = coordinator.snapshot(for: id)
        guard let summary = snapshot.pauseSummary else { return }
        let body = [summary, snapshot.detail].filter { !$0.isEmpty }.joined(separator: "\n")
        onAlert?(agent.displayName, body, conversation(of: id), false)
    }

    /// The bot's own conversation.
    private func conversation(of bot: Foundation.UUID) -> Foundation.UUID? {
        (try? repository.loadConversations())?.first { $0.kind == .direct && $0.participantIDs == [bot] }?.id
    }

    private func endSignIns() {
        for id in signInsEnding { signInWaits.removeValue(forKey: id)?.end() }
        signInsEnding = []
    }

    /// The harnesses this PC can run, those Noodle runs on Windows, in the order the Mac lists them.
    static let harnesses = HarnessProvider.allCases.filter { $0.systems.contains(.windows) }.compactMap(WindowsHarness.init)

    /// The harnesses this PC's bots run on: those it can run that the person has on, as Choose Harnesses sets.
    var offeredHarnesses: [HarnessProvider] {
        Self.harnesses.map(\.provider).filter(coordinator.harnesses.isOn)
    }

    /// The harness as this PC has it, installed or not: the person's own, or Noodle's copy where they have none or chose
    /// it, by the Mac's rules.
    func installation(_ provider: HarnessProvider) -> HarnessInstallation {
        discovery.discover(provider)
    }

    /// Looks for the harnesses again and checks their sign-ins, then their versions, as Check Again does. `forceLatest`
    /// asks each vendor for its latest release even when it was asked in the last six hours, as Check Again does.
    func checkHarnesses(forceLatest: Bool = false) async {
        await coordinator.refreshInstallations()
        guard !Task.isCancelled, !coordinator.isRefreshingInstallations else { return }
        let offered = offeredHarnesses
        let installations = coordinator.installations.filter { offered.contains($0.provider) }
        await harnessSetup.refresh(installations)
        await harnessSetup.refreshVersions(installations, forceLatest: forceLatest)
    }

    /// Installs or updates the copy Noodle keeps of the harness, or with `byVendor` runs its vendor's own installer, or
    /// the update of the person's own installation.
    func installHarness(_ provider: HarnessProvider, byVendor: Bool = false) {
        guard harnessSetup.activity[provider] == nil else { return }
        if byVendor { harnessInstaller.byVendor.insert(provider) }
        harnessSetup.install(provider, runtime: coordinator)
        // One that did not start leaves no vendor install waiting for the next install, such as an automatic update.
        if harnessSetup.activity[provider] == nil { harnessInstaller.byVendor.remove(provider) }
    }

    /// Harnesses whose card asks for attention, or whose bots failed and can be kicked: Settings' badge on Harness.
    var harnessesNeedingAttention: Int {
        harnessSetup.harnessesNeedingAttention(among: (try? repository.loadAgents()) ?? [], runtime: coordinator)
    }

    /// The bots of this PC that run on the harness.
    private func bots(on provider: HarnessProvider) -> [AgentRecord] {
        ((try? repository.loadAgents()) ?? []).filter { $0.harnessIdentifier == provider.rawValue && coordinator.runsHere($0.id) }
    }

    /// Removes Noodle's copy of the harness. Windows deletes no program while it runs, so its bots are held first, as for
    /// an update, and it goes once nothing runs from it; one still at work after `updateWait` is named and the copy stays.
    /// Cancel on the card ends the wait. `done` says whether it was removed.
    func removeHarness(_ provider: HarnessProvider, then done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let folder = managedHarnesses.folder(provider)
        harnessSetup.removeManaged(provider, runtime: coordinator, holding: { [weak self] in
            try await self?.holdBots(on: provider, while: .removal, program: { Self.within(folder, $0) }) ?? {}
        }, then: done)
    }

    /// Starts the harness's bots again on the copy now found, as after the person chose which copy runs.
    func restartBots(on provider: HarnessProvider) {
        for agent in bots(on: provider) { coordinator.restart(agent: agent, repository: repository) }
    }

    /// What the harness's bots are held for, which they show, and which the card names when one is still at work.
    enum HoldPurpose {
        case update, removal
        func reason(_ provider: HarnessProvider) -> String {
            self == .update ? "Held while \(provider.displayName) updates" : "Held while \(provider.displayName) is removed"
        }
        var outcome: String { self == .update ? "updated" : "removed" }
    }

    /// Windows replaces no program while it runs, so a vendor's update of the person's own installation would fail
    /// while a bot runs it: its bots are held for the update, as an export holds them on the Mac, each saying why. One at
    /// work finishes its turn first; one still at work after `updateWait` keeps working, and the update does not run.
    /// Then it waits until no process runs the harness's program, or what `program` matches. Cancelling ends either wait
    /// at once and lets the bots go. Answers what lets them go and starts them again on the version then installed.
    func holdBots(on provider: HarnessProvider, while purpose: HoldPurpose = .update,
                  program: ((String) -> Bool)? = nil) async throws -> @MainActor () -> Void {
        let agents = bots(on: provider)
        heldForHarness[provider] = Dictionary(agents.map { ($0.id, purpose.reason(provider)) }) { first, _ in first }
        holdHarnessesBots()
        let release: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            // A vendor update can change the program's name, as Muse's does. Find it before any bot resumes.
            self.coordinator.refreshInstallation(provider)
            self.heldForHarness[provider] = nil
            let released = self.holdHarnessesBots()
            for agent in agents where released.contains(agent.id) { self.coordinator.start(agent: agent, repository: self.repository) }
        }
        do {
            let clock = ContinuousClock(), deadline = clock.now + updateWait
            var working = agents
            while true {
                working = agents.filter { coordinator.snapshot(for: $0.id).phase == .working }
                guard !working.isEmpty, clock.now < deadline else { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard working.isEmpty else {
                let names = working.map(\.displayName), one = names.count == 1
                let who = one ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
                throw HarnessSetupError("\(who) \(one ? "is" : "are") still working, so \(provider.displayName) was not \(purpose.outcome). "
                                        + "Try again when \(one ? who + " finishes" : "they finish").")
            }
            if let program {
                try await Self.waitUntilNoneRuns(program)
            } else if let path = installation(provider).executablePath {
                try await Self.waitUntilNotRunning(path)
            }
            try Task.checkCancellation()
        } catch {
            release()
            throw error
        }
        return release
    }

    /// The bots each harness's update or removal holds, with why. The coordinator holds exactly the bots it is last given
    /// for a reason, so it is always given all of these: one harness's update ending lets only its own bots go.
    private var heldForHarness: [HarnessProvider: [Foundation.UUID: String]] = [:]

    /// Holds the bots of every harness updating or being removed, and answers those no longer held.
    @discardableResult private func holdHarnessesBots() -> Set<Foundation.UUID> {
        coordinator.hold(heldForHarness.values.reduce(into: [:]) { all, held in all.merge(held) { first, _ in first } }, for: .update)
    }

    /// Until no process runs from `program`, or 15 seconds have passed and the update may say why it failed. Throws once
    /// its task is cancelled.
    static func waitUntilNotRunning(_ program: String, timeout: Duration = .seconds(15)) async throws {
        let path = ManagedHarnessStore.comparable(program)
        try await waitUntilNoneRuns(timeout: timeout) { ManagedHarnessStore.comparable($0) == path }
    }

    /// Until no running process's executable matches, or `timeout` has passed. Throws once its task is cancelled.
    static func waitUntilNoneRuns(timeout: Duration = .seconds(15), _ matches: @escaping (String) -> Bool) async throws {
        let clock = ContinuousClock(), deadline = clock.now + timeout
        while clock.now < deadline {
            let running = await Task.detached { ManagedHarnessStore.runningExecutables() }.value
            guard running.contains(where: matches) else { return }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Whether the executable at `path` is inside `folder`.
    nonisolated static func within(_ folder: URL, _ path: String) -> Bool {
        ManagedHarnessStore.comparable(path).hasPrefix(ManagedHarnessStore.comparable(folder.path) + "/")
    }

    /// Where a held call shows and how it is decided, as on a Mac: the person here and their phone decide through the desk,
    /// one decision at a time, and a call they approved for a while runs at once.
    private static func connect(_ approvals: AgentApprovalDesk, to hub: HubBots, repository: WorkspaceRepository, owner: HubUser) {
        approvals.agent = { id in (try? repository.loadAgents())?.first { $0.id == id } }
        approvals.load = { id in (try? repository.currentApprovals(agentID: id)) ?? [] }
        approvals.person = { owner.name }
        approvals.decide = { [weak hub] approval, agent, approve in
            guard let hub else { throw AgentApprovalError("Noodle is closing.") }
            return try await hub.decideHere(approval: approval.id, of: agent.id, approve: approve, by: owner.name)
        }
        // The owner's phones list a bot's held calls and running grants with it.
        approvals.onAgentChanged = { [weak hub] id in hub?.approvalsChanged(of: id) }
        hub.approvalGrants = approvals.grants
        hub.decideElsewhere = { [weak approvals] id, agent, approve in
            guard let approvals else { throw AgentApprovalError("Noodle is closing.") }
            return try await approvals.settle(id, of: agent, approve: approve)
        }
        hub.approvalGranting = approvals.granting
    }

    func start() throws {
        try hub.start()
        // Let StoreSource install its refresh callback before the link starts forwarding events.
        desktopHub.restore()
        // Versions a running bot kept, or Windows would not let go of, go once nothing runs from them.
        for harness in Self.harnesses { managedHarnesses.prune(harness.provider) }
        harnessUpdates = harnessSetup.keepUpdated(coordinator)
    }
    func stop() {
        harnessUpdates?.cancel()
        desktopHub.close()
        hub.stop()
    }

    /// Deletes a login profile, its bots back on their harness's default login.
    func deleteProfile(_ profile: HarnessProfile) throws {
        try harnessProfiles.delete(profile, movingBotsAmong: repository.loadAgents(), runtime: coordinator, repository: repository)
    }

    func creationHint(for rawValue: String, profile: Foundation.UUID? = nil) -> String? {
        guard let provider = HarnessProvider(rawValue: rawValue) else {
            return "Install a harness in Settings to create a bot on this PC."
        }
        switch profile.map({ harnessProfiles.authentication[$0] }) ?? harnessSetup.authentication[provider] {
        case .authenticated: return nil
        case .unauthenticated: return "This bot will start paused. Sign in to \(provider.displayName) in Settings to let it reply."
        default: return "If you’re signed out of \(provider.displayName), this bot will start paused until you sign in."
        }
    }

    var installedHarnesses: [HarnessProvider] {
        offeredHarnesses.filter { installation($0).isAvailable }
    }

    /// Why the conversation's bot, or bots of the group, don't answer for now, as every app works it out. Nil while all
    /// answer. Every bot here runs on this PC, and its owner may unsuspend it.
    func pause(of conversationID: Foundation.UUID) -> ShownChat.Pause? {
        guard let conversation = try? repository.loadConversations().first(where: { $0.id == conversationID }),
              let agents = try? repository.loadAgents() else { return nil }
        return pause(of: conversation, among: agents)
    }

    /// The same for a conversation and its bots already read, as for each sidebar row, where `namingSuspended` false
    /// leaves a group's suspended bots out, as suspending one was deliberate.
    func pause(of conversation: BotConversation, among agents: [AgentRecord], namingSuspended: Bool = true) -> ShownChat.Pause? {
        guard let pause = ConversationPause.of(conversation, participants: conversation.shownParticipants(among: agents),
                                               runtime: coordinator, waitsForKick: { _ in true }, canUnsuspend: { _ in true },
                                               heldElsewhere: { [budgets] agent in
                                                   budgets.holds[agent.id].map { ("Spending budget reached", BotBudgets.status(until: $0)) }
                                               },
                                               namingSuspended: namingSuspended) else { return nil }
        var needsSignIn = false
        var unsuspend: Foundation.UUID?
        var kick: Foundation.UUID?
        switch pause.action {
        case .signIn: needsSignIn = true
        case .unsuspend(let agent): unsuspend = agent.id
        case .kick(let agent): kick = agent.id
        case nil: break
        }
        return ShownChat.Pause(summary: pause.summary, detail: pause.detail, needsSignIn: needsSignIn, unsuspend: unsuspend,
                               tone: pause.tone, kick: kick)
    }

    func retryAfterSignIn() throws {
        let agents = try repository.loadAgents()
        for provider in installedHarnesses {
            for profile in [nil] + harnessProfiles.profiles(for: provider).map({ Optional($0.id) }) {
                coordinator.retryAfterSignIn(provider: provider, profile: profile, agents: agents, repository: repository)
            }
        }
    }
}

extension LocalRuntime: ConversationActions {
    func send(_ text: String, files: [URL], recording: VoiceUpload? = nil, to conversationID: Foundation.UUID, interrupt: Bool) throws {
        try Self.withAttachments(files, recording: recording, in: conversationID, repository: repository) { attachments in
            let body = recording == nil ? PersonMessage.body(text, files: attachments.count) : VoiceMessage.messageBody
            _ = try hub.send(body, id: Foundation.UUID(), attachmentIDs: attachments.map { $0.id }, in: conversationID, for: owner,
                             interrupt: interrupt)
        }
    }

    static func withAttachments(_ files: [URL], recording: VoiceUpload?, in conversationID: Foundation.UUID,
                                repository: WorkspaceRepository, send: ([ConversationAttachment]) throws -> Void) throws {
        // All or none: files kept before one that failed, or before the send failed, go again, as Messenger's do.
        var attachments: [ConversationAttachment] = []
        do {
            for file in files {
                attachments.append(try repository.importAttachment(from: file, into: conversationID, mediaType: HubChats.mediaType(of: file)))
            }
            if let recording {
                let voice = recording.voice
                let metadata = VoiceMessage(transcript: voice.transcript, duration: voice.duration, waveform: voice.waveform,
                                            localeIdentifier: voice.localeIdentifier)
                attachments.append(try repository.importAttachment(from: recording.url, into: conversationID,
                                                                   mediaType: "audio/wav", voice: metadata))
            }
            try send(attachments)
        } catch {
            for attachment in attachments { try? repository.removeAttachment(attachment) }
            throw error
        }
    }

    /// What is shared privately with the conversation's bot, and what it asks for.
    func shares(in conversationID: Foundation.UUID) -> [LinkShare] { bots.first { $0.conversationID == conversationID }?.shares ?? [] }

    /// Through the same doors as a paired device's.
    func share(_ items: [(name: String, content: ShareContent)], in conversationID: Foundation.UUID, answering request: Foundation.UUID?,
               note: String?, for expiry: LinkShare.Expiry) async throws {
        guard let bot = bots.first(where: { $0.conversationID == conversationID }) else { throw LinkError("There is no such bot.") }
        let draft = try await LinkShareDraft(items, with: bot.id, answering: request, note: note, for: expiry) { try hub.receive($0, for: owner) }
        try hub.share(draft, for: owner)
    }

    func endShare(_ share: Foundation.UUID, in conversationID: Foundation.UUID) throws {
        guard let bot = bots.first(where: { $0.conversationID == conversationID }) else { throw LinkError("There is no such bot.") }
        try hub.endShare(share, of: bot.id, for: owner)
    }

    var working: Set<Foundation.UUID> { Self.working(among: bots) }

    /// The conversations of those of this PC's bots working on a turn.
    static func working(among bots: [LinkBot]) -> Set<Foundation.UUID> { Set(bots.filter { $0.isWorking }.map { $0.conversationID }) }

    func stop(_ conversationID: Foundation.UUID) throws {
        guard let bot = bots.first(where: { $0.conversationID == conversationID }) else { throw LinkError("There is no such bot.") }
        try hub.stop(bot.id, for: owner)
    }

    func react(_ emoji: String, present: Bool, on messageID: Foundation.UUID, in conversationID: Foundation.UUID, part: ReactionPart?) throws {
        _ = try hub.react(LinkReactionChange(conversationID: conversationID, messageID: messageID, emoji: emoji, present: present, part: part),
                          for: owner)
    }

    func unread(in conversationID: Foundation.UUID) -> Int { (try? hub.unread(in: conversationID)) ?? 0 }

    func markRead(_ conversationID: Foundation.UUID, upTo messageID: Foundation.UUID) throws {
        try hub.markRead(LinkReadMark(conversationID: conversationID, messageID: messageID), for: owner)
    }

    /// Until when the person is away, as Set Away… keeps it on this PC, while they are.
    var ownerAway: LinkOwnerAway? { try? hub.ownerAway(for: owner) }

    /// Sets the person away, or back with nil, and tells this PC's bots, as Noodle on a Mac does.
    func setOwnerAway(_ away: LinkOwnerAway?) throws { try hub.setOwnerAway(away, for: owner) }

    func notifies(_ body: String, in conversation: BotConversation) -> Bool {
        hub.notifications(of: conversation, for: owner).notifies(body, name: hub.mentionName(of: owner))
    }
}

extension LocalRuntime: ConversationEditing {
    var schedulesGroupArchive: Bool { true }
    var bots: [LinkBot] { (try? hub.bots(for: owner)) ?? [] }
    func bots(among agents: [AgentRecord], conversations: [BotConversation]) -> [LinkBot] {
        (try? hub.bots(for: owner, among: agents, conversations: conversations)) ?? []
    }
    var groups: [LinkGroup] { (try? hub.groups(for: owner)) ?? [] }

    func harnesses(keeping draft: LinkBotDraft?) -> [LinkHarness] {
        var providers = hub.installedProviders
        if let draft, let provider = HarnessProvider(rawValue: draft.provider), !providers.contains(provider) {
            providers.append(provider)
        }
        // Each harness's default login, then its profiles, by name.
        return providers.flatMap { provider in
            [LinkHarness(provider: provider.rawValue, providerName: provider.displayName, profileName: nil)]
                + harnessProfiles.profiles(for: provider).map {
                    LinkHarness(provider: provider.rawValue, providerName: provider.displayName, profile: $0.id, profileName: $0.displayName)
                }
        }
    }

    func create(_ draft: LinkBotDraft) async throws -> LinkBot {
        try hub.create(draft, for: owner)
    }

    func update(_ bot: LinkBot, to draft: LinkBotDraft) async throws {
        _ = try hub.update(bot.id, with: draft, for: owner)
    }

    func createGroup(_ draft: LinkGroupDraft) async throws -> LinkGroup {
        try hub.createGroup(draft, for: owner)
    }

    func updateGroup(_ group: LinkGroup, to draft: LinkGroupDraft) async throws {
        _ = try hub.updateGroup(group.id, with: draft, for: owner)
    }

    func setBackground(preset: String?, for thread: HubThread) async throws {
        _ = try hub.setBackground(LinkBackgroundChoice(conversationID: thread.conversationID, preset: preset), for: owner)
    }

    /// Kept as the Mac keeps a picture it chose, through the workspace store; the Hub then tells every device.
    func setBackground(file: URL, for thread: HubThread) async throws {
        try repository.setBackground(conversationID: thread.conversationID, imageData: Data(contentsOf: file))
        hub.checkForChanges()
    }

    func backgroundPicture(of thread: HubThread) -> URL? { backgroundPicture(of: thread.conversationID) }

    /// A still picture's file in the conversation's folder; a video or shader made on a Mac is not drawn here.
    func backgroundPicture(of conversationID: Foundation.UUID) -> URL? {
        guard let background = try? repository.loadBackground(conversationID: conversationID),
              (background.mediaKind ?? .image) == .image,
              let url = repository.backgroundImageURL(background, conversationID: conversationID),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

// MARK: Pinning, archiving, export and import

extension LocalRuntime {
    /// The conversations pinned here, in the order they were pinned, with this PC's bots as listed already.
    func pinnedConversations(among conversations: [BotConversation]) -> [Foundation.UUID] {
        let pins = conversations.filter(\.isShownHere).compactMap { chat in hub.pinnedAt(chat.id).map { (chat.id, $0) } }
        return pins.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func setPinned(_ pinned: Bool, conversation: Foundation.UUID) throws {
        try hub.setPinned(pinned, conversation, for: owner)
    }

    /// Archives or brings back the bot of a conversation, or the group it is. An archived bot stops until it is back.
    func setArchived(_ archived: Bool, conversation: Foundation.UUID) throws {
        let id = bots.first { $0.conversationID == conversation }?.id ?? conversation
        try hub.setArchived(archived, id: id, for: owner)
        // An archived bot keeps no grant, as on a Mac.
        if archived { approvals.endGrants(of: id) }
    }

    /// The bots that can move to another machine: this PC's own, not archived.
    var exportableBots: [LinkBot] { bots.filter { $0.owner == nil && $0.archivedAt == nil } }

    /// The groups that can move with them: every bot in each can.
    var exportableGroups: [LinkGroup] {
        let ids = Set((try? hub.exportableGroups(of: owner.id))?.map(\.id) ?? [])
        return groups.filter { ids.contains($0.id) }
    }

    /// Packs these bots and groups, with every bot in those groups, into one export in `folder` to move to another
    /// machine, and archives them here, as the Mac does, so none runs in two places. Answers where the export went.
    func export(bots: [Foundation.UUID], groups: [Foundation.UUID], into folder: URL) throws -> URL {
        try hub.moveOut(bots: bots, groups: groups, into: folder)
    }

    /// Takes bots and groups exported on another machine here, each under its own ID, and starts the bots.
    func importExport(from bundle: URL) throws -> NoodleExport.Contents {
        let contents = try hub.adminImport(bundle, for: owner).contents
        hub.loadBudgets()
        return contents
    }
}

extension LocalRuntime: ProfileActions {
    var keptOn: String { "this PC" }
    var suspendsBots: Bool { true }
    var mutesGroups: Bool { true }
    var notifiesMentions: Bool { true }
    var everyGroupNotifications: LinkNotifications { hub.groupNotifications(for: owner) }

    func activity(of bot: LinkBot) -> ActivityWindow.Source? { .init(log: coordinator.activity.log(for: bot.id)) }

    func members(of group: LinkGroup) -> [LinkBot] {
        let bots = self.bots
        return group.draft.botIDs.compactMap { id in bots.first { $0.id == id } }
    }

    func chosenNotifications(of group: LinkGroup) -> LinkNotifications? { group.notifications }

    func setNotifications(_ level: LinkNotifications, of group: LinkGroup) async throws {
        try hub.setNotifications(level, conversation: group.id, for: owner)
    }

    func setSuspended(until: Date?, _ bot: LinkBot) async throws { try hub.setSuspended(until: until, id: bot.id, for: owner) }
    func kick(_ bot: LinkBot) async throws -> LinkKickConfirmation? { try hub.kick(bot.id, for: owner) }

    func confirmKick(_ confirmation: LinkKickConfirmation, for bot: LinkBot) async throws {
        try hub.confirmKick(bot.id, confirmation: confirmation.id, for: owner)
    }

    /// Sets how many tokens the bot may use per period, or any number when nil. It counts those already used in the period.
    func setBudget(_ limit: TokenLimit?, for id: Foundation.UUID) throws { try budgets.setLimit(limit, for: agent(id), repository: repository) }
    /// Forgets the tokens used so far, so the bot may use its whole budget again from now.
    func resetBudget(for id: Foundation.UUID) throws { try budgets.reset(agent(id), repository: repository) }

    private func agent(_ id: Foundation.UUID) throws -> AgentRecord {
        guard let agent = try repository.loadAgents().first(where: { $0.id == id }) else { throw LinkError("There is no such bot.") }
        return agent
    }

    func startNewSession(_ bot: LinkBot) async throws { try hub.startNewSession(bot.id, for: owner) }
    func organize(_ bot: LinkBot) async throws { try hub.organize(bot.id, for: owner) }
    func setArchived(_ archived: Bool, _ thread: HubThread) async throws {
        try hub.setArchived(archived, id: thread.id, for: owner)
        if archived { approvals.endGrants(of: thread.id) }
    }
    func delete(_ bot: LinkBot) async throws {
        try await hub.delete(bot.id, for: owner)
        approvals.endGrants(of: bot.id)
    }
    func deleteGroup(_ group: LinkGroup) async throws { try hub.deleteGroup(group.id, for: owner) }
}

extension LocalRuntime: ToolActions {
    var connections: [LinkConnection] { toolConnections.link(for: owner) }
    func loadConnections() async throws {}
    func toolCatalog() async throws -> [LinkToolPreset] { HubConnections.catalogue }

    @discardableResult func saveConnection(_ draft: LinkConnectionDraft) async throws -> LinkConnection {
        _ = try await toolConnections.saveMetadata(draft, for: owner)
        guard let saved = connections.first(where: { $0.id == draft.id }) else {
            throw LinkError("The tool was saved but could not be read back.")
        }
        return saved
    }

    func deleteConnection(_ connection: LinkConnection) async throws { try toolConnections.remove(connection.id, for: owner) }

    /// Whether Sign Out applies: signed in, to a service that has a sign-in to forget, as on the Mac.
    func offersSignOut(_ connection: LinkConnection) -> Bool {
        connection.signedIn && toolConnections.connections(for: owner).first { $0.id == connection.id }
            .map { !ToolConnectionService.needsNoSignIn($0) } == true
    }

    /// Sign Out, as the Mac's Settings › Tools offers it: revokes what the connection signed in with at its service,
    /// where the service allows it, and forgets it here; the connection stays, to sign in again. Says what the service
    /// could not revoke, if anything.
    func signOut(_ connection: LinkConnection) async -> String? {
        guard let record = toolConnections.connections(for: owner).first(where: { $0.id == connection.id }) else { return nil }
        let revocation = await toolConnections.store.signOut(record)
        switch revocation {
        case .revoked: return nil
        case .notOffered:
            return "\(record.name) is signed out of Noodle, but the service offers no way to revoke its key from here. Revoke it in the service’s account settings."
        case .failed(let reason):
            return "\(record.name) is signed out of Noodle, but the service could not revoke it: \(reason) Revoke it in the service’s account settings."
        }
    }

    func startSignIn(_ connectionID: Foundation.UUID, redirect: URL) async throws {
        try toolConnections.signIn(connectionID, redirect: redirect, for: owner) { page in
            Browser.open(page)
            return true
        }
        signInWaits[connectionID] = SignInWait()
    }

    /// Returns once this PC's sign-in of the connection has ended: its token exchanged and the service checked, or
    /// failed, as the connection's `problem` then says. One that needs no browser ends without coming back to it.
    func signInEnded(_ connectionID: Foundation.UUID) async {
        await signInWaits[connectionID]?.wait()
    }

    func finishSignIn(_ connectionID: Foundation.UUID, callback: URL) async throws {
        try toolConnections.finishSignIn(connectionID, callback: callback, for: owner)
    }

    /// Only tool connections: this PC lends no computers or browsers.
    func tools(_ kind: HubChats.Tool, for bot: LinkBot) -> [(id: Foundation.UUID, name: String, detail: String?, assigned: Bool)] {
        guard kind == .connection else { return [] }
        return connections.map { ($0.id, $0.draft.name, $0.problem ?? ($0.signedIn ? nil : "Not signed in"), $0.botIDs.contains(bot.id)) }
    }

    func setAssigned(_ assigned: Bool, _ kind: HubChats.Tool, _ id: Foundation.UUID, for bot: LinkBot) async throws {
        guard kind == .connection else { return }
        var ids = Set(tools(.connection, for: bot).filter(\.assigned).map(\.id))
        if assigned { ids.insert(id) } else { ids.remove(id) }
        try toolConnections.assign(ids, to: bot.id, for: owner)
    }
}

/// One sign-in being waited for, which ends once.
@MainActor private final class SignInWait {
    private var ended = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !ended else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func end() {
        ended = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
