// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import ComputerBridge
import Foundation
import HubWire
import NoodleCore
import NoodleToolConnections
import ProductIdentity
import NoodleRuntime
import Observation

/// A bot that cannot answer because its owner's plan stopped lending its model, though it still lends the harness.
public struct HubUnlentModel: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let owner: UUID
    public let plan: UUID
    public let harness: HubHarness
    public let model: String
    /// The models the plan lends on the harness, any of which the bot can move to.
    public let lent: [String]
}

/// Bots paired devices keep on the Hub. Each belongs to one user, runs on a harness that
/// user's plan lends, and talks with that user, alone or in groups of their bots, and with
/// whoever else they share it with, each in a conversation of their own.
@MainActor public final class HubBots {
    /// Where an owner's devices are told that something changed.
    public var onChange: ((_ user: UUID, LinkEvent) -> Void)?
    /// Runs when a conversation's owner read further, for whatever else shows it: on the owner's own Mac, Noodle.
    public var onRead: ((_ conversationID: UUID, _ upTo: Date) -> Void)?
    /// Runs when a conversation's background changed, for whatever else shows it: on the owner's own Mac, Noodle.
    public var onBackgroundChanged: ((_ conversationID: UUID) -> Void)?
    /// Runs when someone a bot is shared with can no longer open their conversation with it: no
    /// longer shared, archived, deleted, or they left the Hub. What they still have open of it closes.
    public var onClosed: ((_ conversationID: UUID, _ user: UUID) -> Void)?
    /// Runs when a call stops ringing here: answered on a device, declined, or left as missed; for whatever
    /// else rings it: on the owner's own Mac, Noodle's panel.
    public var onCallStopped: ((_ id: UUID) -> Void)?

    private let repository: WorkspaceRepository
    private let runtime: AgentRuntimeCoordinator
    private let access: HubAccess
    private let connections: HubConnections
    private let computers: (any HubComputing)?
    private let browsers: (any HubBrowsing)?
    /// Noodle Applet on this Mac, for the Hub's bots' applet tool and for people's devices.
    public let applets: (any HubNoodletRunning)?
    /// The image models and which bots may use them, kept where the bots run: the Hub, or Noodle for This Mac.
    public var imageGeneration: ImageGenerationController?
    /// Who used up their plan's tokens; their bots take no new turn. Nil where nobody is on a plan: on the owner's own Mac.
    public var tokenLimits: HubTokenLimits?
    /// Each bot's own spending budget, where this app holds its bots itself, as Noodle on a PC does. Nil elsewhere: on a
    /// Mac Noodle's own store holds them.
    public var budgets: BotBudgets? {
        didSet { budgets?.onChange = { [weak self] in self?.applyBudgets() } }
    }
    /// Whether this Hub holds its suspended bots itself. On the owner's own Mac, Noodle does, for every bot there.
    public var appliesSuspensions = false

    /// Windows runs its personal workspace through HubBots. The Mac already
    /// schedules its own groups in NoodleStore, so it leaves this off.
    public var schedulesPersonalGroups = false
    /// Chooses a face for each of these names, none of those worn already, for the bots kept here that nobody chose an
    /// icon for: Noodle's drawn faces, `BotFaces.faces(for:avoiding:)`, set before `start` or `watch` by a host that has
    /// them. Nil leaves the bots their symbols: on Noodle Server, which has none, and in Noodle, which gives them itself.
    public var chooseFaces: (@Sendable (_ names: [String], _ worn: Set<Data>) async -> [Data?])?
    /// Symbols the app gave its bots itself, which a face replaces as it does the default one.
    public var symbolsNobodyChose: Set<String> = []
    private var givingFaces: Task<Void, Never>?
    /// The default image model's name, which devices show beside the tool. Nil while none is downloaded.
    public var imageModel: String? { imageGeneration?.currentModel?.name }
    /// Serves bots the tools their owners assigned them from the Hub's own connections.
    private var toolBroker: ToolBridgeBroker?
    /// The person's grants that the tool broker reads, so a call they approved for a while runs at once. Only an app that
    /// runs its own owner's bots here sets it, before `start()`; nil, as on a Hub server, holds every destructive call for
    /// its owner. What devices may do about grants is `approvalGranting`.
    public var approvalGrants: AgentApprovalGrants?
    private let messenger: MessengerBroker
    /// A host without a media backend cannot offer calls to bots or their devices.
    let voiceCallsEnabled: Bool
    /// Files arriving in pieces, until the last one lands.
    private let uploads: URL
    private var running = false
    /// The bots last handed the applet tool.
    private var appletBots: Set<UUID> = []
    /// Following bots that something else runs, as Noodle does its own.
    private var watching = false
    private var loop: Task<Void, Never>?
    private var connectionSkills: Task<Void, Never>?
    private var nextToolExpiryCheck = Date.distantPast
    private var nextAwayExpiryCheck = Date.distantPast
    /// Runs after a device made, changed or deleted a bot or group, or bots were given faces, for whatever runs the bots.
    public var onBotsEdited: (() -> Void)?
    /// Where the device that hosts a bot is told that one of its conversations changed.
    public var onHostChange: ((_ device: UUID, LinkEvent) -> Void)?
    /// Whether a device is following the Hub now, so the bots it hosts can take part.
    public var isHostConnected: (UUID) -> Bool = { _ in false }
    /// What each hosted bot's device last said it is doing, while that device stays connected.
    private var hostedPhases: [UUID: LinkBotPhase] = [:]
    /// Whether each hosted bot's device was connected when last checked, so its groups' devices hear when that changes.
    private var hostedAvailability: [UUID: Bool] = [:]
    /// The bots that cannot answer for now, with why, as Messenger last listed them for the bots here.
    private lazy var unavailable: [UUID: String] = repository.loadUnavailableAgents()
    /// Bots here that devices never see: on the owner's own Mac, its copies of bots another Hub keeps.
    public var isHidden: (UUID) -> Bool {
        get { access.isHidden }
        set { access.isHidden = newValue }
    }

    /// Conversations here that devices never see, whatever is shared, such as an app's own kind of group.
    public var isKeptOff: (UUID) -> Bool = { _ in false }

    /// Shares everything, or only the bots and groups chosen; the owners' devices list them again.
    public func setSharing(_ sharing: HubSharing) {
        guard sharing != access.sharing else { return }
        access.setSharing(sharing)
        for user in access.users {
            onChange?(user.id, .botsChanged)
            onChange?(user.id, .groupsChanged)
            if applets?.streamOnly == true { onChange?(user.id, .noodletsChanged) }
        }
    }

    /// Nil when devices see every bot. Resolve the chosen groups once for a whole listing.
    func sharedBots() -> Set<UUID>? {
        guard access.sharing.onlyChosen else { return nil }
        return access.sharing.bots(among: (try? repository.loadConversations()) ?? [])
    }
    private func isShared(_ bot: UUID) -> Bool { sharedBots()?.contains(bot) ?? true }
    /// What owners share with their bots privately. Noodle gives its own when this serves its owner, which then hears
    /// of changes and wakes the bots; otherwise that is done here.
    public let shares: PrivateShares
    /// The last seen size and date of each conversation's messages, their count, how many of the person's are delivered,
    /// and the latest reaction change.
    private var transcripts: [UUID: (size: Int, modified: Date, count: Int, delivered: Int, reactions: LinkReactionCursor)] = [:]
    /// A list can arrive before the first background check. Notify only lists that missed a cursor.
    private var waitingForCursor: Set<UUID> = []

    private func listedCursor(_ id: UUID) -> LinkReactionCursor? {
        guard let known = transcripts[id] else {
            waitingForCursor.insert(id)
            return nil
        }
        return known.reactions
    }

    /// When each conversation's chat effects last changed, as last checked.
    private var effectsChanged: [UUID: Date] = [:]
    /// Each conversation's background when last checked.
    private var backgrounds: [UUID: ConversationBackground] = [:]
    /// Each group as devices were last told of it, so one changed beside the link, such as by Noodle on This Mac as
    /// a Hub, reaches them.
    private struct GroupListing: Equatable {
        let draft: LinkGroupDraft
        let deadline: Date?
        let warning: UUID?
        let archived: Date?

        init(_ group: BotConversation) {
            draft = HubBots.draft(of: group)
            deadline = group.archiveAt
            warning = group.archiveWarningID
            archived = group.archivedAt
        }
    }
    private var groupListings: [UUID: GroupListing] = [:]
    private var nextGroupCheck: Date? = .distantPast
    // Changes and completed work can advance the next check, but cannot bypass a failed read.
    private var retryGroupCheckAfter: Date = .distantPast
    /// What each bot was last reported doing.
    private var phases: [UUID: AgentRuntimePhase] = [:]
    /// Each bot's status when last checked; an absent bot has not been checked yet.
    private var statuses: [UUID: (String?, Date?)] = [:]
    /// Why each bot was last reported paused; an absent bot has not been checked yet.
    private var pauses: [UUID: LinkBotPause?] = [:]
    /// How many checks have been applied, so a check read in the background yields to one made meanwhile.
    private var checks = 0
    /// The latest Kick a device was asked to confirm, per bot. The runtime refuses it once stale.
    private var kickRequests: [UUID: AgentKickRequest] = [:]
    /// How far each conversation's owner has read it, so all their devices agree.
    private let readMarksURL: URL
    private lazy var readMarks: [UUID: Date] = (try? JSONDecoder().decode([UUID: Date].self, from: Data(contentsOf: readMarksURL))) ?? [:]
    /// When each conversation's, noodlet's, computer's or browser's owner pinned it, so all their devices show the same pins. Nil for This Mac
    /// as a Hub, whose pins are Noodle's own, in the order they were pinned.
    private let pinsURL: URL?
    private lazy var pins: [UUID: Date] = loadPins()
    /// Runs when a device changed pins kept in Noodle's own file, so Noodle reads them again.
    public var onPinsEdited: (() -> Void)?
    /// How each group notifies its owner, when not with every reply. Nil for This Mac as a Hub, whose
    /// muted groups are Noodle's own.
    private let notificationsURL: URL?
    private lazy var notifications: [UUID: LinkNotifications] = loadNotifications()
    /// How This Mac as a Hub's groups that keep the default notify the owner, as Noodle keeps it.
    private lazy var personalGroupNotifications: LinkNotifications = loadPersonalGroupNotifications()
    /// Runs when a device muted or unmuted a group kept in Noodle's own file, so Noodle reads them again.
    public var onNotificationsEdited: (() -> Void)?

    public init(repository: WorkspaceRepository, runtime: AgentRuntimeCoordinator, access: HubAccess,
                connections: HubConnections, computers: (any HubComputing)?, browsers: (any HubBrowsing)?,
                applets: (any HubNoodletRunning)?, uploads: URL, readMarks: URL, pins: URL?, notifications: URL?,
                shares: PrivateShares? = nil, voiceCallsEnabled: Bool = true) {
        self.voiceCallsEnabled = voiceCallsEnabled
        self.shares = shares ?? PrivateShares(repository: repository, key: PrivateShares.temporaryKey())
        self.uploads = uploads
        readMarksURL = readMarks
        pinsURL = pins
        notificationsURL = notifications
        self.repository = repository
        self.runtime = runtime
        self.access = access
        self.connections = connections
        self.computers = computers
        self.browsers = browsers
        self.applets = applets
        messenger = MessengerBroker(repository: repository)
        messenger.noodletHasPreview = { [applets] url in await applets?.hasPreview(url) ?? false }
        messenger.awsCredentials = { [runtime, repository] id in await runtime.bedrockCredentials(for: id, repository: repository) }
        messenger.onWakesChanged = { [weak self] id in
            Task { @MainActor in guard let self else { return }; self.runtime.refreshWakes(for: id, repository: self.repository) }
        }
        if voiceCallsEnabled {
            messenger.onCallRequested = { [weak self] id in Task { @MainActor in self?.ringCall(of: id) } }
        }
        messenger.onTasksChanged = { [weak self] id in
            Task { @MainActor in
                guard let self else { return }
                self.runtime.recordFinishedTasks(of: id, repository: self.repository)
                self.tasksChanged(of: id)
            }
        }
        if self.shares.onChanged == nil {
            self.shares.onChanged = { [weak self] id in Task { @MainActor in self?.sharesChanged(of: id) } }
            self.shares.onAnswered = { [weak self] id, share in
                Task { @MainActor in
                    guard let self, let note = share.outcomeNote else { return }
                    self.runtime.wake(id, note: note, repository: self.repository)
                }
            }
        }
        messenger.shares = self.shares
        messenger.onApprovalsChanged = { [weak self] id in Task { @MainActor in self?.approvalsChanged(of: id) } }
        messenger.onGroupMembersChanged = { [weak self] before, after, _ in
            Task { @MainActor in self?.leadChangedMembers(from: before, to: after) }
        }
        connections.onAssignmentsChange = { [weak self] in
            self?.connectionSkills = self?.toolBroker?.synchronizeSkills()
            // Assignment can be part of answering a card. Reconcile after the decision has been saved.
            Task { @MainActor [weak self] in
                guard let self, let agents = try? self.repository.loadAgents() else { return }
                self.reconcileToolRequests(agents)
            }
        }
        connections.store.refreshSkills = { [weak self] in await self?.toolBroker?.synchronizeSkills().value }
        // The bots kept here, whose names a connection's activity gives and whom a watched connection wakes.
        connections.store.bots = { [weak self] in
            Dictionary(((try? self?.localAgents()) ?? []).map { ($0.id, $0.displayName) }) { first, _ in first }
        }
        // A bot falls back only to logins its owner's plan lends, whatever the Hub's own fallback list holds (#456).
        runtime.fallbackAllowed = { [weak self] agent, target in self?.lendsFallback(target, to: agent) ?? false }
        // And along its owner's plan's list, where the plan has one (#457).
        runtime.fallbackTargets = { [weak self] agent in self?.planFallback(for: agent) }
        computers?.onAssignmentsChange = { [weak self] in self?.toolBroker?.synchronizeSkills() }
        browsers?.onAssignmentsChange = { [weak self] in self?.toolBroker?.synchronizeSkills() }
        // A bot given a computer or browser, or losing one, is woken to hear it, as Noodle on the Mac does.
        computers?.onNote = { [weak self] bot, note in self?.tell(bot, note) }
        browsers?.onNote = { [weak self] bot, note in self?.tell(bot, note) }
        applets?.observePermissionQuestions { [weak self] questions in
            self?.replaceQuestions(questions)
        }
        clearAbandonedUploads()
    }

    /// How long a file's pieces wait for the next one. Each piece touches the file, so one quiet
    /// for longer is no longer arriving; its device starts again from the first piece.
    static let abandonedUpload: TimeInterval = 3600

    /// Deletes the pieces of files no longer arriving: at launch, and whenever another file starts.
    private func clearAbandonedUploads(now: Date = Date()) {
        let parts = (try? FileManager.default.contentsOfDirectory(at: uploads, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for part in parts where part.pathExtension == "part" {
            let touched = (try? part.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(touched) > Self.abandonedUpload { try? FileManager.default.removeItem(at: part) }
        }
    }

    /// Runs every bot, the messenger they reply through, and the checks that keep them going.
    public func start() throws {
        guard !running else { return }
        try repository.prepare()
        let agents = try repository.loadAgents()
        synchronizeSuspensions()
        try runtime.synchronizeWorkspaces(of: agents, repository: repository)
        try messenger.start(agents: agents)
        runtime.archivedAgentIDs = Set(agents.filter { $0.archivedAt != nil }.map(\.id))
        runtime.remoteAgentIDs.formUnion(agents.map(\.id).filter { access.host(ofBot: $0) != nil })
        // Suspended before the Hub last quit, so they stay held from the start.
        applySuspensions(agents)
        applyPlans(agents)
        loadBudgets()
        // As in NoodleStore, appendNotice targets only the owner's direct conversation, never a guest or group.
        runtime.onHarnessSwitch = { [weak self] id, line in
            guard let self else { return }
            do {
                if try self.repository.appendNotice(line, toAgent: id) != nil { self.checkForChanges() }
            } catch {
                HubLog.bots.error("Could not save a harness change for \(id, privacy: .public)")
            }
        }
        // Whoever looks after the Hub sees why a bot cannot run without asking its owner for its status.
        runtime.onFailed = { [weak self] id, reason in
            guard let self, let agent = try? self.repository.loadAgents().first(where: { $0.id == id }) else { return }
            let owner = self.access.owner(ofBot: id).flatMap { owner in self.access.users.first { $0.id == owner } }
            HubLog.bots.warning("\(agent.displayName, privacy: .public), \(owner.map { "\($0.name)’s" } ?? "nobody’s", privacy: .public) bot, could not run: \(reason, privacy: .public)")
        }
        let now = Date()
        // As on a Mac: a bot's first heartbeat counts from what was last said to it, or else from when it was made.
        runtime.seedHeartbeatActivity(for: agents, conversations: (try? repository.loadConversations()) ?? []) { id in
            (try? self.repository.loadMessages(conversationID: id))?.map(\.createdAt).max()
        }
        runtime.startAll(agents: agents, repository: repository)
        ringPendingCalls(now: now)
        // Devices are offered the models the Hub finds.
        runtime.refreshCapabilities()
        startApplets()
        watchNoodletOffers()
        try startTools()
        // As in Noodle: tools that watch their service wake the bots they are assigned to.
        connections.store.watch { [runtime, repository] id, note in runtime.wake(id, note: note, repository: repository) }
        running = true
        checkGroupArchivesOnStart()
        loop = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                round += 1
                if round.isMultiple(of: 60) { await self.checkIdleComputers(); await self.checkIdleBrowsers() }
                self.tokenLimits?.checkExpired()
                self.budgets?.checkExpired()
                if let agents = try? self.repository.loadAgents() {
                    self.applySuspensions(agents)
                    self.applyPlans(agents)
                    self.runtime.reconcile(agents: agents, repository: self.repository)
                }
                self.runtime.checkHeartbeats()
                self.runtime.checkWakes(repository: self.repository)
                self.runtime.checkTaskReviews(repository: self.repository)
                self.runtime.checkSessionCleanup(repository: self.repository)
                await self.checkForChangesInBackground()
            }
        }
        giveFaces()
    }

    /// Gives each bot kept here that nobody chose an icon for a face, once, and tells the devices that show it. One a
    /// device runs gets its face on that device, which sends it here. Runs in the background, one round at a time so no
    /// two give the same face.
    @discardableResult public func giveFaces() -> Task<Void, Never>? {
        guard let chooseFaces else { return nil }
        let previous = givingFaces
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let given = await self.repository.giveFaces(where: { self.access.runsHere($0) }, replacing: self.symbolsNobodyChose,
                                                        choosing: chooseFaces)
            guard !given.isEmpty else { return }
            self.onBotsEdited?()
            self.picturesChanged(of: given.map(\.id))
        }
        givingFaces = task
        return task
    }

    /// Tells the devices that show these bots, their owners' and those of the people they are shared with, to list them again.
    public func picturesChanged(of bots: [UUID]) {
        Set(bots.compactMap { access.owner(ofBot: $0) }).forEach { onChange?($0, .botsChanged) }
        bots.forEach { tellGuests(of: $0) }
    }

    /// Wakes a bot with a note from the Hub; a busy one hears it once free. A bot one of its owner's devices runs
    /// hears it from that device, which gets it once it is connected.
    func tell(_ bot: UUID, _ note: String) {
        guard let host = access.host(ofBot: bot) else { return runtime.wake(bot, note: note, repository: repository) }
        heldNotes[bot, default: []].append(note)
        if isHostConnected(host) { passHeldNotes() }
    }

    /// Notes for bots that devices run, kept until their device is connected.
    private var heldNotes: [UUID: [String]] = [:]

    private func passHeldNotes() {
        for (bot, notes) in heldNotes {
            guard let host = access.host(ofBot: bot) else { heldNotes[bot] = nil; continue }
            guard isHostConnected(host) else { continue }
            for note in notes { onHostChange?(host, .hostedNote(botID: bot, note: note)) }
            heldNotes[bot] = nil
        }
    }

    /// Asks each bot to stop a computer it started and then left running unused.
    public func checkIdleComputers() async {
        for notice in await computers?.idleNotices() ?? [] {
            guard let agent = notice.agentID else { continue }
            runtime.wake(agent, note: notice.note, repository: repository)
        }
    }

    /// Asks each bot to close tabs it opened and then left unused.
    public func checkIdleBrowsers() async {
        for notice in await browsers?.idleNotices() ?? [] {
            guard let agent = notice.agentID else { continue }
            runtime.wake(agent, note: notice.note, repository: repository)
        }
    }

    /// Tells devices what changes, for bots something else runs: Noodle, serving its own owner.
    /// A message from a device wakes its bot through that runtime.
    public func watch() {
        guard !running, !watching else { return }
        watching = true
        checkGroupArchivesOnStart()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                await self.checkForChangesInBackground()
            }
        }
        giveFaces()
    }

    public func stopWatching() {
        loop?.cancel()
        loop = nil
        watching = false
    }

    /// Stops subscription use, including calls, while preserving bots and conversations.
    public func synchronizeSuspensions() {
        guard !access.isPersonal else { return }
        let users = Set(access.users.filter(\.isSuspended).map(\.id))
        let agents = (try? repository.loadAgents()) ?? []
        let suspended = Set(agents.filter { access.owner(ofBot: $0.id).map(users.contains) ?? false }.map(\.id))
        for request in ringing.values where suspended.contains(request.agentID) {
            endUnansweredCall(request, .missed, at: Date())
        }
        for call in Array(calls.values) where users.contains(call.userID) || suspended.contains(call.agentID) {
            finish(call, failure: "This user is suspended.", hangingUp: true)
        }
        runtime.suspendedAgentIDs = suspended
    }

    /// Names each bot's owner in its agent.json, for Noodle Applet to list its noodlets under them.
    /// A personal Mac's bots are Noodle's own and name nobody.
    public func synchronizeOwners() {
        guard !access.isPersonal else { return }
        for call in Array(calls.values) where !canOpen(call.conversationID, for: call.userID) {
            finish(call, failure: "This conversation is no longer available.", hangingUp: true)
        }
        for agent in (try? repository.loadAgents()) ?? [] {
            let user = access.owner(ofBot: agent.id).flatMap { id in access.users.first { $0.id == id } }
            try? repository.updateAgentOwner(agent, owner: user.map { AgentOwner(id: $0.id, name: $0.name) })
        }
        // So a bot knows the people it is shared with by their current names.
        for var conversation in (try? repository.loadConversations()) ?? [] {
            guard let guest = conversation.guest, let user = access.users.first(where: { $0.id == guest.id }),
                  user.name != guest.name else { continue }
            conversation.guest?.name = user.name
            try? repository.updateConversation(conversation)
        }
    }

    /// Holds the bots here of everyone out of tokens, and starts again those whose owners may use them again.
    public func applyTokenLimits() {
        guard let tokenLimits, let agents = try? repository.loadAgents() else { return }
        var held: [UUID: String] = [:]
        for agent in agents where access.host(ofBot: agent.id) == nil {
            guard let owner = access.owner(ofBot: agent.id) else { continue }
            held[agent.id] = tokenLimits.verificationWait(for: owner) ?? tokenLimits.holds[owner].map(HubTokenLimits.status(until:))
        }
        let released = runtime.hold(held, for: .planLimit)
        guard running || watching else { return }
        for agent in agents where released.contains(agent.id) { runtime.start(agent: agent, repository: repository) }
    }

    /// Reads every bot's budget from its agent.json and holds those that used it up, as at launch and after an import.
    public func loadBudgets() {
        guard let budgets, let agents = try? repository.loadAgents() else { return }
        budgets.load(agents, repository: repository)
        applyBudgets()
    }

    /// Holds the bots out of budget and starts again those that may continue.
    private func applyBudgets() {
        guard let budgets, let agents = try? repository.loadAgents() else { return }
        let released = budgets.applyHolds(to: runtime)
        if running || watching {
            for agent in agents where released.contains(agent.id) && agent.archivedAt == nil { runtime.start(agent: agent, repository: repository) }
        }
        checkForChanges()
    }

    /// Holds the suspended bots here and starts again those whose suspension ended. It only compares dates,
    /// so it runs every second.
    public func applySuspensions(_ agents: [AgentRecord]) {
        guard appliesSuspensions else { return }
        let released = runtime.hold(AgentRecord.suspensions(of: agents.filter { access.host(ofBot: $0.id) == nil }), for: .suspension)
        guard running || watching else { return }
        for agent in agents where released.contains(agent.id) && agent.archivedAt == nil { runtime.start(agent: agent, repository: repository) }
    }

    /// When each bot here was first seen running on what its owner's plan does not lend.
    private var unlentSince: [UUID: Date] = [:]
    static let unlentGrace: TimeInterval = 5

    /// Holds the bots here whose owner's plan does not lend the harness or model they run on, as after it changed or they
    /// moved to another, and starts again those it lends again, which then read what came meanwhile. One that runs is held
    /// only once that has lasted a moment, as an admin may take a harness out of a plan and put it back while editing it.
    func applyPlans(_ agents: [AgentRecord], now: Date = Date()) {
        guard !access.isPersonal else { return }
        let users = Dictionary(uniqueKeysWithValues: access.users.map { ($0.id, $0) })
        var unlent: [UUID: Date] = [:], held: [UUID: String] = [:]
        for agent in agents where agent.harnessIdentifier != nil && access.host(ofBot: agent.id) == nil {
            // Suspending someone stops their bots in its own way.
            guard let owner = access.owner(ofBot: agent.id).flatMap({ users[$0] }), !owner.isSuspended, !lendsBot(agent, to: owner) else { continue }
            let since = unlentSince[agent.id] ?? now
            unlent[agent.id] = since
            guard !running && !watching || runtime.heldAgents[agent.id] != nil || now.timeIntervalSince(since) >= Self.unlentGrace else { continue }
            held[agent.id] = "Its owner’s plan does not lend this bot’s harness or model."
        }
        unlentSince = unlent
        for call in Array(calls.values) where held[call.agentID] != nil {
            let own = access.owner(ofBot: call.agentID) == call.userID
            finish(call, failure: own ? "Your plan no longer includes what this bot runs on." : "This bot cannot take calls right now.", hangingUp: true)
        }
        let released = runtime.hold(held, for: .plan)
        guard running || watching else { return }
        for agent in agents where released.contains(agent.id) && agent.archivedAt == nil { runtime.start(agent: agent, repository: repository) }
    }

    /// Suspends one of the user's bots until then, or unsuspends it when nil. It finishes a turn under way,
    /// then takes no new one; messages to it wait. It stays listed, for its owner and the people it is shared with.
    public func setSuspended(until: Date?, id: UUID, for user: HubUser) throws {
        let agent = try owned(id, by: user)
        // A device runs it and keeps it there.
        guard access.host(ofBot: id) == nil else { throw LinkError("Suspend \(agent.displayName) on the Mac it runs on.") }
        guard agent.suspendedUntil != until else { return }
        try repository.setAgentSuspended(until: until, agentID: id)
        applySuspensions(try repository.loadAgents())
        onChange?(user.id, .botsChanged)
        tellGuests(of: id)
        onBotsEdited?()
    }

    /// The same, as whoever keeps the Hub does it in Settings, for the bot's owner.
    public func setSuspended(until: Date?, id: UUID) throws {
        guard let owner = access.owner(ofBot: id), let user = access.users.first(where: { $0.id == owner }) else {
            throw LinkError("There is no such bot.")
        }
        try setSuspended(until: until, id: id, for: user)
    }

    /// Why a call or Organize cannot reach these bots now: one is suspended, or their owner used up their plan's
    /// tokens. Messages still go through: they wait in the bots' inboxes until then.
    private func requireTokens(for agents: [AgentRecord], from user: HubUser) throws {
        if let suspended = agents.first(where: { $0.isSuspended() }), let until = suspended.suspendedUntil {
            throw LinkError("\(suspended.displayName) is suspended. " + (until == AgentRecord.indefinitely ? "Unsuspend it first."
                : "It continues \(HubTokenLimits.relative(until, to: Date())), or unsuspend it first."))
        }
        guard let tokenLimits else { return }
        for agent in agents where access.host(ofBot: agent.id) == nil {
            guard let owner = access.owner(ofBot: agent.id) else { continue }
            let refusal = owner == user.id ? tokenLimits.refusal(for: user)
                : tokenLimits.refusal(forGuestOf: agent.displayName, ownedBy: owner)
            if let refusal { throw LinkError(refusal) }
        }
    }

    /// Lets bots call the tools assigned to them.
    public func startTools() throws {
        if toolBroker == nil {
            let assignments = connections.assignments
            // Tools post into the bot's conversations here and read its files, as in Noodle.
            let host = ToolHostServices.repository(repository, revoked: { [weak self] kind, id, agent in
                guard kind == "computer", let computer = UUID(uuidString: id) else { return }
                Task { @MainActor in self?.computers?.revoke(computer: computer, agent: agent) }
            }, approvalsChanged: { [weak self] id in Task { @MainActor in self?.approvalsChanged(of: id) } },
               grants: approvalGrants) { assignments.assignments(for: $0) }
            let broker = ToolBridgeBroker(registry: connections.tools, host: host) { assignments.assignments(for: $0) }
            // A bot's AGENTS.md lists its tool skills once they are written.
            runtime.observeToolSkills(of: broker, repository: repository) { [weak self] id in
                try? self?.repository.loadAgents().first { $0.id == id }
            }
            toolBroker = broker
        }
        try toolBroker?.start(agents: try localAgents().map {
            ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0))
        })
    }

    private func localAgents() throws -> [AgentRecord] {
        try repository.loadAgents().filter { access.runsHere($0.id) }
    }

    /// Hands the applet tool to the bots here whose owners the Hub and their plans give noodlets.
    private func startApplets() {
        let agents = ((try? localAgents()) ?? []).filter { access.offers(.noodlets, toBot: $0.id) }
        appletBots = Set(agents.map(\.id))
        applets?.start(agents: agents)
    }

    /// Hands the tool out again whenever who has noodlets may have changed: the Hub's or a plan's choice, someone's
    /// plan, or a bot's owner.
    private func watchNoodletOffers() {
        guard applets != nil else { return }
        withObservationTracking { _ = (access.offersNoodlets, access.plans, access.users, access.botOwners) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                let agents = ((try? self.localAgents()) ?? []).filter { self.access.offers(.noodlets, toBot: $0.id) }
                if Set(agents.map(\.id)) != self.appletBots { self.startApplets() }
                self.watchNoodletOffers()
            }
        }
    }

    /// Writes the bots' tool skills again, after a grant changed outside the assignments this watches.
    public func synchronizeToolSkills() { toolBroker?.synchronizeSkills() }

    public func stop() {
        // Leave a pending request on disk for its original deadline on restart.
        ringing.removeAll()
        for call in Array(calls.values) { finish(call, failure: nil, hangingUp: true) }
        applets?.start(agents: [])
        connections.store.stopWatching()
        toolBroker?.stop()
        toolBroker = nil
        loop?.cancel()
        loop = nil
        messenger.stop()
        runtime.stopAll()
        running = false
    }

    /// The harnesses installed here, as the Mac's bot editor offers them.
    public var installedProviders: [HarnessProvider] { runtime.availableInstallations.map(\.provider) }

    public func isOn(_ provider: HarnessProvider) -> Bool { runtime.harnesses.isOn(provider) }

    /// The models the Hub's own copy of the harness offers.
    /// The models a harness offers through one login: an FX profile has its own, through its Vercel team.
    public func models(for provider: HarnessProvider, profile: UUID? = nil) -> [HarnessModel] {
        runtime.models(for: provider.rawValue, profile: profile)
    }

    /// A long history only needs reading again when it changed. Keep just two dates,
    /// keyed by conversation (a shared bot has a different chat for each person).
    private var widgetDates: [UUID: (stamp: [Int64], latest: Date?, reply: Date?)] = [:]

    func widgetBots(for user: HubUser) async throws -> [LinkWidgetBot] {
        let listed = try bots(for: user).filter { $0.archivedAt == nil }
        for bot in listed {
            try Task.checkCancellation()
            let id = bot.conversationID
            let stamp = repository.messagesStamp(conversationID: id)
            if let stamp, widgetDates[id]?.stamp == stamp { continue }
            let messages = try await repository.readMessages(conversationID: id)
            let reply = messages.last { if case .agent = $0.author { true } else { false } }
            widgetDates[id] = (stamp ?? [], messages.last?.createdAt, reply?.createdAt)
        }
        // Visibility, read marks and requests can all change while the histories are read.
        return try bots(for: user).compactMap { bot in
            let dates = widgetDates[bot.conversationID]
            return LinkWidgetBot(bot: bot, latest: dates?.latest,
                                 unread: (dates?.reply ?? .distantPast) > (bot.readUpTo ?? .distantPast))
        }
    }

    /// The user's own bots, then those shared with them.
    public func bots(for user: HubUser) throws -> [LinkBot] {
        try bots(for: user, among: repository.loadAgents(), conversations: repository.loadConversations())
    }

    /// The same among the bots and conversations here, for an app that read them already, away from its main thread.
    public func bots(for user: HubUser, among agents: [AgentRecord], conversations: [BotConversation]) throws -> [LinkBot] {
        let agents = agents.filter { !isHidden($0.id) }
        let shared = access.sharing.bots(among: conversations)
        // A bot one of their devices hosts is that device's to show.
        var owned = try agents.filter {
            access.owner(ofBot: $0.id) == user.id && access.host(ofBot: $0.id) == nil && shared?.contains($0.id) ?? true
        }
            .compactMap { try bot($0, conversations: conversations) }
        if access.offers(.noodlets, to: user) {
            for index in owned.indices where owned[index].archivedAt == nil {
                owned[index].permissionQuestions = permissionQuestions[owned[index].id]
            }
        }
        // An archived bot is its owner's alone until they bring it back.
        let guests = conversations.compactMap { conversation -> LinkBot? in
            guard conversation.guest?.id == user.id, let agent = agents.first(where: { conversation.participantIDs == [$0.id] }),
                  agent.archivedAt == nil else {
                return nil
            }
            return sharedBot(agent, in: conversation)
        }
        return (owned + guests).map { bot in
            var listed = bot
            listed.reactionCursor = listedCursor(bot.conversationID)
            return listed
        }
    }

    /// The other people on the Hub, to share a bot with.
    public func people(for user: HubUser) throws -> [LinkPerson] {
        guard !access.isPersonal else { return [] }
        return access.users.filter { $0.id != user.id }.map { LinkPerson(id: $0.id, name: $0.name, avatar: $0.avatar) }
    }

    /// Shares one of the user's bots with exactly `people`. Each gets a conversation of their own
    /// with it; whoever it is no longer shared with loses theirs, with its messages.
    public func share(_ id: UUID, with people: [UUID], for user: HubUser) throws -> LinkBot {
        let agent = try owned(id, by: user)
        let people = Set(people)
        if access.isPersonal {
            guard people.isEmpty else { throw LinkError("This Mac is only yours; nobody else can be added.") }
            // Its conversations with people are those of another Hub it is shared through, Noodle's to keep.
            return try bot(agent, conversations: try repository.loadConversations()) ?? { throw LinkError("There is no such bot.") }()
        }
        let guests = try people.map { id in
            guard id != user.id, let person = access.users.first(where: { $0.id == id }) else {
                throw LinkError("There is no such person on this Hub.")
            }
            return ConversationGuest(id: person.id, name: person.name)
        }
        let conversations = try guestConversations(of: agent.id)
        var changed: Set<UUID> = []
        for guest in guests.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        where !conversations.contains(where: { $0.guest?.id == guest.id }) {
            _ = try repository.createGuestConversation(with: agent, guest: guest)
            changed.insert(guest.id)
            access.note("Shared \(agent.displayName) with \(guest.name)", about: [guest.id])
        }
        for conversation in conversations where !people.contains(conversation.guest!.id) {
            try repository.deleteConversation(id: conversation.id)
            forgetMarks(of: [conversation.id])
            changed.insert(conversation.guest!.id)
            onClosed?(conversation.id, conversation.guest!.id)
            access.note("Stopped sharing \(agent.displayName) with \(conversation.guest!.name)", about: [conversation.guest!.id])
        }
        changed.forEach { onChange?($0, .botsChanged) }
        onChange?(user.id, .botsChanged)
        return try bot(agent, conversations: try repository.loadConversations()) ?? {
            throw LinkError("The bot was shared but could not be read back.")
        }()
    }

    /// A bot's name, for Activity.
    public func name(ofBot id: UUID) -> String? {
        (try? repository.loadAgents())?.first { $0.id == id && !isHidden($0.id) }?.displayName
    }

    /// Tells the people a bot is shared with that it changed: its name, picture or description, or that it was archived.
    private func tellGuests(of bot: UUID) {
        ((try? guestConversations(of: bot)) ?? []).compactMap(\.guest?.id).forEach { onChange?($0, .botsChanged) }
    }

    private func guestConversations(of bot: UUID) throws -> [BotConversation] {
        try repository.loadConversations().filter { $0.guest != nil && $0.kind == .direct && $0.participantIDs == [bot] }
    }

    public func create(_ draft: LinkBotDraft, for user: HubUser) throws -> LinkBot {
        let provider = try lent(draft, to: user, verb: "does not lend")
        let created = try repository.createAgent(
            named: draft.name, harnessIdentifier: provider.rawValue, modelIdentifier: draft.model,
            reasoningEffort: draft.reasoningEffort, publicDescription: draft.publicDescription,
            avatarSymbolName: draft.avatarSymbolName, avatarColorIndex: draft.avatarColorIndex,
            avatarImageData: draft.avatarImageData, backstory: draft.backstory, iconChosen: draft.hubPicksFace != true)
        do {
            if let profile = draft.profile { try repository.updateAgentHarnessProfile(created.agent, profile: profile) }
            if let voice = provider.validVoice(draft.voice) { try repository.updateAgentVoice(created.agent, voice: voice) }
            if draft.imageGeneration { try imageGeneration?.assign(true, to: created.agent.id) }
            if !access.isPersonal, let away = try repository.loadOwnerAway(forUser: user.id), away.isActive() {
                try repository.saveOwnerAway(away, forAgent: created.agent.id)
                try repository.appendNotice(away.notice, toAgent: created.agent.id)
            }
            access.setOwner(user, ofBot: created.agent.id)
            // Made on a device, so that device shows it.
            if access.sharing.onlyChosen {
                var sharing = access.sharing
                sharing.chosen.insert(created.agent.id)
                access.setSharing(sharing)
            }
        } catch {
            try? repository.deleteAgent(created.agent)
            throw error
        }
        if running {
            try? messenger.start(agents: try repository.loadAgents())
            runtime.refresh(agents: try repository.loadAgents())
            // A new bot of someone out of tokens waits with the rest of theirs.
            applyTokenLimits()
            runtime.start(agent: created.agent, repository: repository)
        }
        if toolBroker != nil { try? startTools() }
        if running { startApplets() }
        onChange?(user.id, .botsChanged)
        onBotsEdited?()
        giveFaces()
        // As saved, so it matches every later read of the same bot.
        guard let saved = try repository.loadAgents().first(where: { $0.id == created.agent.id }),
              let bot = try bot(saved, conversations: [created.conversation]) else {
            throw LinkError("The bot was created but could not be read back.")
        }
        return bot
    }

    public func update(_ id: UUID, with draft: LinkBotDraft, for user: HubUser) throws -> LinkBot {
        let agent = try runHere(id, by: user)
        let provider = try lent(draft, to: user, verb: "does not lend")
        let updated = try repository.updateAgent(
            agent, displayName: draft.name, harnessIdentifier: provider.rawValue, modelIdentifier: draft.model,
            reasoningEffort: draft.reasoningEffort, publicDescription: draft.publicDescription,
            avatarSymbolName: draft.avatarSymbolName, avatarColorIndex: draft.avatarColorIndex,
            // A digest without the picture keeps the one the bot has.
            avatarImageData: draft.avatarImageData ?? (draft.avatarImageDigest == nil ? nil : agent.avatarImageData),
            harnessProfile: .some(draft.profile))
        try repository.updateAgentBackstory(updated, backstory: draft.backstory)
        // A device from before voices sends none, which keeps the one the bot has.
        if draft.voice != nil { try repository.updateAgentVoice(updated, voice: provider.validVoice(draft.voice)) }
        try imageGeneration?.assign(draft.imageGeneration, to: updated.id)
        // As Edit Bot does in Noodle, whose runtime runs the bot when this only watches.
        if running || watching { runtime.restart(agent: updated, repository: repository) }
        onChange?(user.id, .botsChanged)
        tellGuests(of: id)
        onBotsEdited?()
        return try bot(updated, conversations: try repository.loadConversations()) ?? {
            throw LinkError("The bot was saved but could not be read back.")
        }()
    }

    public func picture(ofBot id: UUID, for user: HubUser) throws -> Data? {
        if try guestConversations(of: id).contains(where: { $0.guest?.id == user.id }),
           let agent = try repository.loadAgents().first(where: { $0.id == id && !isHidden($0.id) }) {
            return agent.avatarImageData
        }
        return try owned(id, by: user).avatarImageData
    }

    public func delete(_ id: UUID, for user: HubUser) async throws {
        let stopping = try owned(id, by: user)
        // Its harness may still be ending once stopped, and Windows will not move a folder a process still uses.
        if running {
            runtime.stop(agentID: stopping.id, revokeAccess: false)
            guard await AgentRuntimeLock.released(layout: repository.storage(for: stopping.id), timeout: 10) else {
                throw LinkError("\(stopping.displayName) is still stopping. Try deleting it again in a moment.")
            }
        }
        // Whatever changed while it stopped, it is deleted only if it is still the user's.
        let leftGroups = try remove(try owned(id, by: user))
        onChange?(user.id, .botsChanged)
        if leftGroups { onChange?(user.id, .groupsChanged) }
        onBotsEdited?()
    }

    /// The user's groups, as `device` sees them: a copy another of their devices keeps is that device's alone.
    public func groups(for user: HubUser, on device: HubDevice? = nil) throws -> [LinkGroup] {
        let agents = try repository.loadAgents()
        return try repository.loadConversations()
            .filter { $0.kind == .group && owner(of: $0, among: agents) == user.id && $0.keptOn.map { $0.device == device?.id } ?? true }
            .map { conversation in
                var listed = group(conversation, among: agents)
                listed.reactionCursor = listedCursor(conversation.id)
                return listed
            }
    }

    /// A group of the user's bots. With `keptAs`, the copy of a group `device` keeps, made once however often it asks.
    public func createGroup(_ draft: LinkGroupDraft, for user: HubUser, on device: HubDevice? = nil) throws -> LinkGroup {
        let bots = try draft.botIDs.map { try owned($0, by: user) }
        try Self.checkLead(of: draft)
        try checkArchive(draft, keptAs: draft.keptAs)
        var kept: KeptGroup?
        if let keptAs = draft.keptAs {
            guard !access.isPersonal, let device, device.user == user.id else { throw LinkError("Only a device can keep a group here.") }
            kept = KeptGroup(device: device.id, conversation: keptAs)
            if let existing = try repository.loadConversations().first(where: {
                $0.keptOn?.device == device.id && $0.keptOn?.conversation == keptAs
            }) {
                return try updateGroup(existing.id, with: draft, for: user, on: device)
            }
        }
        var conversation = try repository.createGroup(named: draft.name, publicDescription: draft.publicDescription,
                                                      participantIDs: bots.map(\.id), existingAgents: bots, leadID: draft.leadID,
                                                      archiveSchedule: draft.archiveSchedule)
        if let kept {
            conversation.keptOn = kept
            try repository.updateConversation(conversation)
            if let date = draft.keptArchiveAt {
                conversation = try repository.setKeptGroupArchive(date, conversationID: conversation.id)
            }
        }
        if kept == nil, conversation.archiveAt != nil { nextGroupCheck = .distantPast }
        checks += 1
        groupListings[conversation.id] = GroupListing(conversation)
        // Made on a device, so that device shows it.
        if access.sharing.onlyChosen {
            var sharing = access.sharing
            sharing.chosen.insert(conversation.id)
            access.setSharing(sharing)
        }
        onChange?(user.id, .groupsChanged)
        onBotsEdited?()
        // As saved, so it matches every later read of the same group.
        return group(try repository.loadConversations().first { $0.id == conversation.id } ?? conversation)
    }

    /// The Windows app and its paired devices rely on the same timer.
    /// A paired device can still have stale status when it sends an edit.
    var schedulesGroupArchive: Bool {
        #if os(Windows)
        runsGroupClock
        #else
        true
        #endif
    }

    /// A command is for the keeper. A resolved date is only for the keeper's copy.
    private func checkArchive(_ draft: LinkGroupDraft, keptAs: UUID?) throws {
        guard schedulesGroupArchive || draft.archiveSchedule == nil || draft.archiveSchedule == .never else {
            throw LinkError("This Hub doesn’t support automatic archiving.")
        }
        if let keptAs {
            guard draft.archiveSchedule == nil, draft.keptAs == nil || draft.keptAs == keptAs,
                  draft.keptArchiveAt == nil || draft.keptArchiveCleared != true else {
                throw LinkError("Change the archive schedule on the device that keeps this group.")
            }
        } else if draft.keptAs != nil || draft.keptArchiveAt != nil || draft.keptArchiveCleared != nil {
            throw LinkError("This group is kept on the Hub.")
        }
    }

    /// Changes a group. One a device keeps changes only from that device, or, with `byAdmin`, when an admin takes a
    /// bot out of it.
    public func updateGroup(_ id: UUID, with draft: LinkGroupDraft, for user: HubUser, on device: HubDevice? = nil,
                            byAdmin: Bool = false) throws -> LinkGroup {
        let before = try ownedGroup(id, by: user)
        if !byAdmin { try checkKeeper(of: before, device) }
        try checkArchive(draft, keptAs: before.keptOn?.conversation)
        if byAdmin && (draft.archiveSchedule != nil || draft.keptArchiveCleared == true ||
                       (draft.keptArchiveAt != nil && draft.keptArchiveAt != before.archiveAt)) {
            throw LinkError("Only the owner can change the archive schedule.")
        }
        let date = draft.keptArchiveAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
        let deadline = draft.keptArchiveCleared == true ? nil : date ?? before.archiveAt
        if before.keptOn != nil, deadline == before.archiveAt {
            var echo = draft
            echo.keptArchiveAt = deadline
            echo.keptArchiveCleared = nil
            if echo == Self.draft(of: before) { return group(before) }
        }
        // A bot one of the user's devices runs joins as one the Hub runs; only its owner adds it.
        let bots = try draft.botIDs.map { try owned($0, by: user) }
        try Self.checkLead(of: draft)
        let agents = try repository.loadAgents()
        var updated = try repository.updateGroup(conversationID: id, named: draft.name, publicDescription: draft.publicDescription,
                                                 participantIDs: bots.map(\.id), existingAgents: agents,
                                                 archiveSchedule: draft.archiveSchedule)
        if before.keptOn != nil, deadline != before.archiveAt {
            updated = try repository.setKeptGroupArchive(deadline, conversationID: id)
        }
        // The notice of a new lead comes after the one of who joined, as in Group Info.
        if updated.lead != draft.leadID {
            updated = try repository.setGroupLead(conversationID: id, agentID: draft.leadID, existingAgents: agents)
        }
        // As Group Info does in Noodle: the bots hear who joined or left, of a new description and of a new lead.
        if running || watching, BotConversation.editWakesMembers(from: before, to: updated) || before.lead != updated.lead {
            runtime.notify(bots, repository: repository)
        }
        if updated.keptOn == nil, updated.archiveAt != before.archiveAt { nextGroupCheck = .distantPast }
        try restartBots(BotConversation.botsWithChangedFolders(from: before, to: updated))
        checks += 1
        groupListings[id] = GroupListing(updated)
        onChange?(user.id, .groupsChanged)
        onBotsEdited?()
        return group(updated)
    }

    /// A group a device keeps is that device's to change and write in.
    private func checkKeeper(of conversation: BotConversation, _ device: HubDevice?) throws {
        guard let kept = conversation.keptOn, kept.device != device?.id else { return }
        let name = access.devices.first { $0.id == kept.device }?.name ?? "another device"
        throw LinkError("\(conversation.displayName) is kept on \(name); change it there.")
    }

    /// Gives the copy of a group `device` keeps the group's latest messages from before the copy began, once.
    /// They come marked as imported, under the person or bots of theirs in the group, at most as many as a copy starts
    /// with, and wake nobody.
    public func importToKeptGroup(_ id: UUID, messages: [LinkImportedMessage], for user: HubUser, on device: HubDevice) throws {
        var conversation = try ownedGroup(id, by: user)
        guard var kept = conversation.keptOn, kept.device == device.id else {
            throw LinkError("Only the device that keeps a group gives its copy earlier messages.")
        }
        guard kept.filled != true else { throw LinkError("This group's copy has its earlier messages already.") }
        guard messages.count <= LinkImportedMessage.limit else {
            throw LinkError("A copy starts with at most \(LinkImportedMessage.limit) earlier messages.")
        }
        let members = Set(conversation.participantIDs), files = try attachments(in: id), now = Date()
        let copied = try messages.map { message -> ChatMessage in
            let author: MessageAuthor
            switch message.author {
            case .you: author = .user
            case .bot(let bot) where members.contains(bot) && access.owner(ofBot: bot) == user.id: author = .agent(bot)
            default: throw LinkError("An earlier message names someone who is not in the group.")
            }
            guard message.attachmentIDs.allSatisfy({ files[$0] != nil }) else { throw LinkError("An attachment has not reached the Hub yet.") }
            return ChatMessage(id: message.id, conversationID: id, author: author, body: message.body,
                               createdAt: min(message.createdAt, now), delivery: .delivered,
                               attachmentIDs: message.attachmentIDs)
        }
        try repository.importMessages(copied, into: id)
        kept.filled = true
        conversation = try repository.loadConversations().first { $0.id == id } ?? conversation
        conversation.keptOn = kept
        try repository.updateConversation(conversation)
        checkForChanges()
    }

    /// Whether the conversation is the copy of a group one of its person's devices keeps.
    public func isKept(_ conversationID: UUID) -> Bool {
        ((try? repository.loadConversations()) ?? []).contains { $0.id == conversationID && $0.keptOn != nil }
    }

    private static func checkLead(of draft: LinkGroupDraft) throws {
        if let lead = draft.leadID, !draft.botIDs.contains(lead) { throw LinkError("The group's lead must be one of its bots.") }
    }

    /// After a group's lead added or removed a member through Messenger: as after an edit from a device, the bots
    /// hear of it, and the group's user's devices list its groups again.
    private func leadChangedMembers(from before: BotConversation, to after: BotConversation) {
        let agents = (try? repository.loadAgents()) ?? []
        if running || watching, BotConversation.editWakesMembers(from: before, to: after) {
            runtime.notify(agents.filter { after.participantIDs.contains($0.id) }, repository: repository)
        }
        try? restartBots(BotConversation.botsWithChangedFolders(from: before, to: after))
        groupListings[after.id] = GroupListing(after)
        if let owner = owner(of: after, among: agents) { onChange?(owner, .groupsChanged) }
        onBotsEdited?()
    }

    private func requireToolOwner(_ botID: UUID, user: HubUser) throws {
        guard !user.isSuspended, access.canAssignTools(to: botID, for: user),
              try repository.loadAgents().contains(where: { $0.id == botID && $0.archivedAt == nil }) else {
            throw LinkError("Choose one of your bots that runs here.")
        }
    }

    public func toolRequestOptions(botID: UUID, requestID: UUID, for user: HubUser) throws -> LinkToolRequestOptions {
        try requireToolOwner(botID, user: user)
        guard let request = try repository.toolRequests(agentID: botID).first(where: { $0.id == requestID }) else {
            throw LinkError("No such tool request.")
        }
        let records = connections.connections(for: user).filter(request.accepts)
        if request.state == .connected {
            let id = try repository.toolRequestConnectionID(agentID: botID, requestID: requestID)
            return .init(choices: [], connectionName: records.first { $0.id == id }?.name)
        }
        guard request.state == .waiting else { return .init(choices: []) }
        guard let tool = ToolCatalog.entries.first(where: { $0.id == request.catalogueID }) else {
            throw LinkError("This tool is no longer available.")
        }
        try ToolRequest.requireAllowed(tool)
        let choices = records.filter { connections.store.ready.contains($0.id) }.map { LinkToolChoice(id: $0.id, name: $0.name) }
        let preset = HubConnections.catalogue.first { $0.id == request.catalogueID }
        return .init(choices: choices, preset: preset, setupHint: preset == nil
                     ? "Add this tool in Tools on the computer running the bot. The Hub supports browser sign-in only." : nil)
    }

    public func answerToolRequest(botID: UUID, requestID: UUID, connectionID: UUID?, for user: HubUser) throws {
        try requireToolOwner(botID, user: user)
        let result = try repository.answerToolRequest(agentID: botID, requestID: requestID, connectionID: connectionID) { request, id in
            guard connections.store.ready.contains(id),
                  connections.connections(for: user).contains(where: { $0.id == id && request.accepts($0) }) else {
                throw LinkError("Choose a signed-in connection for this tool.")
            }
            try connections.assign(connections.assigned(to: botID, for: user).union([id]), to: botID, for: user)
        }
        toolRequestChanged(result)
    }

    private func reconcileToolRequests(_ agents: [AgentRecord]) {
        for agent in agents where agent.archivedAt == nil && access.runsHere(agent.id) {
            for request in (try? repository.reconcileToolRequests(agentID: agent.id)) ?? [] { toolRequestChanged(request) }
        }
    }

    private func toolRequestChanged(_ request: ToolRequest) {
        // Grants are live in the broker. Let the running harness read its updated skill before it resumes.
        if request.state == .connected, let connectionSkills {
            Task { [weak self] in
                await connectionSkills.value
                self?.tell(request.botID, request.outcomeNote)
            }
        } else if request.state != .withdrawn {
            tell(request.botID, request.outcomeNote)
        }
        publishToolRequest(request)
    }

    /// An owner answering on this Mac already wakes the bot. Notify just the devices.
    public func publishToolRequest(_ request: ToolRequest) {
        guard let agents = try? repository.loadAgents(), let conversations = try? repository.loadConversations() else { return }
        for conversation in conversations where conversation.id == request.conversationID ||
            (conversation.kind == .direct && conversation.guest == nil && conversation.participantIDs == [request.botID]) {
            guard let person = person(of: conversation, among: agents, conversations: conversations),
                  let message = try? repository.loadMessages(conversationID: conversation.id).first(where: {
                      $0.id == request.id && $0.toolRequest?.id == request.id
                  }) else { continue }
            onChange?(person, .messageChanged(linkMessage(message, files: [:])))
        }
    }

    /// As in Noodle: a group's folders reach its bots' sandbox only when they launch.
    private func restartBots(_ ids: Set<UUID>) throws {
        guard running || watching, !ids.isEmpty else { return }
        for agent in try repository.loadAgents() where ids.contains(agent.id) {
            runtime.restart(agent: agent, repository: repository)
        }
    }

    /// Deletes a group and its messages. Its bots stay.
    public func deleteGroup(_ id: UUID, for user: HubUser, on device: HubDevice? = nil, byAdmin: Bool = false) throws {
        let group = try ownedGroup(id, by: user)
        if !byAdmin { try checkKeeper(of: group, device) }
        try repository.deleteConversation(id: id)
        try restartBots(BotConversation.botsWithChangedFolders(from: group, to: nil))
        forgetMarks(of: [id])
        onChange?(user.id, .groupsChanged)
        onBotsEdited?()
    }

    /// Archives or brings back one of the user's bots or groups. Everything is kept; an archived bot
    /// stops, whichever runtime runs it, and neither takes messages until brought back.
    public func setArchived(_ archived: Bool, id: UUID, for user: HubUser, on device: HubDevice? = nil) throws {
        if access.owner(ofBot: id) == user.id {
            _ = try owned(id, by: user)
            try repository.setAgentArchived(archived, agentID: id)
            runtime.archivedAgentIDs = Set(try repository.loadAgents().filter { $0.archivedAt != nil }.map(\.id))
            onChange?(user.id, .botsChanged)
            tellGuests(of: id)
            if archived {
                for conversation in try guestConversations(of: id) { onClosed?(conversation.id, conversation.guest!.id) }
            }
        } else {
            let before = try ownedGroup(id, by: user)
            try checkKeeper(of: before, device)
            let after = try repository.setConversationArchived(archived, conversationID: id)
            checks += 1
            groupListings[id] = GroupListing(after)
            try restartBots(BotConversation.botsWithChangedFolders(from: before, to: after))
            onChange?(user.id, .groupsChanged)
        }
        onBotsEdited?()
    }

    /// The same, as whoever keeps the Hub does it in Settings, for the bot's or group's owner.
    public func setArchived(_ archived: Bool, id: UUID) throws {
        let owner = try access.owner(ofBot: id) ?? everyGroup().first { $0.conversation.id == id }?.owner
        guard let owner, let user = access.users.first(where: { $0.id == owner }) else {
            throw LinkError("There is no such bot or group.")
        }
        try setArchived(archived, id: id, for: user)
    }

    /// Deletes a bot, with its workspace and conversations, or a group and its messages, as whoever keeps the Hub does it
    /// in Settings, for its owner.
    public func delete(id: UUID) async throws {
        if let agent = try repository.loadAgents().first(where: { $0.id == id }) { return try await adminDelete(agent) }
        guard let owner = try everyGroup().first(where: { $0.conversation.id == id })?.owner,
              let user = access.users.first(where: { $0.id == owner }) else {
            throw LinkError("There is no such bot or group.")
        }
        try deleteGroup(id, for: user, byAdmin: true)
    }

    /// Every group on the Hub that devices see, and whose it is, for Settings.
    public func everyGroup() throws -> [(conversation: BotConversation, owner: UUID?)] {
        let agents = try repository.loadAgents()
        return try repository.loadConversations()
            .filter { $0.kind == .group && $0.participantIDs.allSatisfy { !isHidden($0) } }
            .map { ($0, owner(of: $0, among: agents)) }
    }

    /// Kick, as in Noodle, through whichever runtime runs the bot: on the owner's own Mac, Noodle's.
    /// A failure Noodle would ask about first is kept until the device agrees with `confirmKick`.
    public func kick(_ id: UUID, for user: HubUser) throws -> LinkKickConfirmation? {
        let agent = try runHere(id, by: user)
        guard let request = runtime.kick(agent: agent, repository: repository) else { return nil }
        kickRequests[agent.id] = request
        return LinkKickConfirmation(id: request.id, title: request.title, message: request.message,
                                    confirmTitle: request.confirmTitle, offersNewSession: request.offersNewSession)
    }

    public func confirmKick(_ id: UUID, confirmation: UUID, for user: HubUser) throws {
        let agent = try runHere(id, by: user)
        guard let request = kickRequests[agent.id], request.id == confirmation else { return }
        kickRequests[agent.id] = nil
        runtime.confirmKick(request, repository: repository)
    }

    public func startNewSession(_ id: UUID, for user: HubUser) throws {
        let agent = try runHere(id, by: user)
        kickRequests[agent.id] = nil
        runtime.startNewSession(agent: agent, repository: repository)
    }

    public func organize(_ id: UUID, for user: HubUser) throws {
        let agent = try runHere(id, by: user)
        try requireTokens(for: [agent], from: user)
        guard runtime.canOrganize(agent.id) else { throw LinkError("\(agent.displayName) is busy. Try again when it is idle.") }
        runtime.organize(agent.id)
    }

    /// Stop, as in Noodle: ends the turn the user's bot is working on, through whichever runtime runs it,
    /// and says so in its conversation. It keeps its session and its unread messages wait for its next turn.
    public func stop(_ id: UUID, for user: HubUser) throws {
        let agent = try runHere(id, by: user)
        guard runtime.stopTurn(agent: agent, repository: repository) else {
            throw LinkError("\(agent.displayName) is not working on anything.")
        }
        try repository.appendStopNotice(agentID: agent.id)
        checkForChanges()
    }

    /// The same, as whoever keeps the Hub does it in Settings, for the bot's owner.
    public func stop(_ id: UUID) throws {
        guard let owner = access.owner(ofBot: id), let user = access.users.first(where: { $0.id == owner }) else {
            throw LinkError("There is no such bot.")
        }
        try stop(id, for: user)
    }

    /// Whether the bot is working on a turn that Stop can end here.
    public func canStop(_ id: UUID) -> Bool { access.host(ofBot: id) == nil && runtime.canStopTurn(id) }

    /// Only the user's own bots that run here; bots shared with them are left alone.
    public func introduce(in conversationID: UUID, for user: HubUser) throws {
        let bots = try ownedConversation(conversationID, by: user).bots
            .filter { access.owner(ofBot: $0.id) == user.id && access.host(ofBot: $0.id) == nil }
        runtime.introduce(bots.map(\.id), in: conversationID, repository: repository)
    }

    /// Deletes every bot of a user who is being removed, and their conversations with bots shared with them.
    public func removeBots(of user: HubUser) {
        for agent in (try? repository.loadAgents()) ?? [] where access.owner(ofBot: agent.id) == user.id {
            _ = try? remove(agent)
        }
        for conversation in (try? repository.loadConversations()) ?? [] where conversation.guest?.id == user.id {
            try? repository.deleteConversation(id: conversation.id)
            onClosed?(conversation.id, user.id)
            forgetMarks(of: [conversation.id])
            if let owner = conversation.participantIDs.first.flatMap(access.owner(ofBot:)) { onChange?(owner, .botsChanged) }
        }
    }

    public func messages(in conversationID: UUID, after position: Int, for user: HubUser) throws -> LinkMessages {
        _ = try ownedConversation(conversationID, by: user)
        let messages = try repository.loadMessages(conversationID: conversationID)
        let files = try attachments(in: conversationID)
        return LinkMessages(messages: messages.dropFirst(max(0, position)).map { linkMessage($0, files: files) },
                            count: messages.count)
    }

    nonisolated private static func linkReactions(_ message: ChatMessage) -> [LinkReaction] {
        return (message.reactions ?? []).compactMap { reaction -> LinkReaction? in
            switch reaction.author {
            case .user: LinkReaction(author: .you, emoji: reaction.emoji, part: reaction.part)
            case .agent(let id): LinkReaction(author: .bot(id), emoji: reaction.emoji, part: reaction.part)
            case .system: nil
            }
        }
    }

    nonisolated private static func reactionCursor(in messages: [ChatMessage]) -> LinkReactionCursor {
        var latest: MessageReactionChange?
        for message in messages {
            if let last = message.reactionChanges?.last, last.sequence > (latest?.sequence ?? 0) {
                latest = last
            }
        }
        return LinkReactionCursor(sequence: latest?.sequence ?? 0, changeID: latest?.id)
    }

    public func reactionPage(_ request: LinkReactionSync, for user: HubUser) async throws -> LinkReactionPage {
        _ = try ownedConversation(request.conversationID, by: user)
        let repository = repository
        let page = try await Task.detached(priority: .userInitiated) {
            try Self.reactions(request, in: repository.loadMessages(conversationID: request.conversationID))
        }.value
        guard canOpen(request.conversationID, for: user.id) else { throw LinkError("There is no such conversation.") }
        return page
    }

    /// A restored transcript can end before, at, or beyond the old position.
    nonisolated private static func continues(_ previous: LinkReactionCursor?, through current: LinkReactionCursor,
                                             in messages: [ChatMessage]) -> Bool {
        guard let previous else { return false }
        if previous.sequence == 0 { return previous.changeID == nil }
        if previous.sequence == current.sequence { return previous == current }
        guard previous.sequence > 0, previous.sequence < current.sequence, let id = previous.changeID else { return false }
        return messages.contains { message in
            message.reactionChanges?.contains { $0.sequence == previous.sequence && $0.id == id } == true
        }
    }

    /// All badges for each changed message, including the empty set after the final removal.
    /// Check the change ID at the device's position too. A restored backup can pass the same number twice.
    nonisolated private static func reactions(_ request: LinkReactionSync, in messages: [ChatMessage]) throws -> LinkReactionPage {
        let cursor = reactionCursor(in: messages)
        let reset = !continues(request.after, through: cursor, in: messages)
        let since = request.after?.sequence ?? 0
        // The client restarts at its saved cursor if a write occurred between pages.
        let stamp = cursor.changeID?.uuidString ?? "0"
        var index = 0, offset = 0
        if let token = request.continuation {
            let fields = token.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.count == 3, let row = Int(fields[1]), row >= 0, let part = Int(fields[2]), part >= 0 else {
                throw LinkError("The reaction page is invalid.")
            }
            if fields[0] == stamp { index = row; offset = part }
        }

        var items: [LinkReactionState] = []
        func page(_ next: String?) -> LinkReactionPage {
            LinkReactionPage(cursor: cursor, reset: reset, items: items, continuation: next)
        }
        // Reserve the envelope and token, then measure each encoded item, including JSON escaping.
        var remaining = LinkProtocol.chunkSize - 512
        let encoder = JSONEncoder()
        while index < messages.count {
            let message = messages[index]
            let include = reset ? message.reactions?.isEmpty == false : (message.reactionChanges?.last?.sequence ?? 0) > since
            if !include { index += 1; continue }
            if items.count == 256 { return page("\(stamp).\(index).0") }
            let reactions = linkReactions(message)
            guard offset == 0 || offset < reactions.count else { throw LinkError("The reaction offset is invalid.") }
            let empty = LinkReactionState(messageID: message.id, reactions: [])
            var size = try encoder.encode(empty).count + 1
            var end = offset
            while end < reactions.count {
                let extra = try encoder.encode(reactions[end]).count + 1
                if size + extra > remaining { break }
                size += extra
                end += 1
            }
            if size > remaining || (end == offset && end < reactions.count) {
                guard !items.isEmpty else { throw LinkError("One reaction is too large to send.") }
                return page("\(stamp).\(index).\(offset)")
            }
            items.append(LinkReactionState(messageID: message.id, reactions: Array(reactions[offset..<end])))
            if end < reactions.count { return page("\(stamp).\(index).\(end)") }
            remaining -= size
            offset = 0
            index += 1
        }
        return page(nil)
    }

    /// Part of a conversation, small enough for the link however long its messages are. Card
    /// pictures are left out: devices ask for each as its card comes into view.
    /// Read off the main actor: a device opening the app pages every conversation at once.
    public func page(_ request: LinkMessagePage, for user: HubUser) async throws -> LinkMessages {
        _ = try ownedConversation(request.conversationID, by: user)
        let repository = repository, known = pixelSizes, streamOnly = applets?.streamOnly == true
        let (page, measured) = try await Task.detached(priority: .userInitiated) {
            var sizes = known
            return (try Self.page(request, from: repository, streamOnly: streamOnly, pixelSizes: &sizes), sizes)
        }.value
        pixelSizes.merge(measured) { _, new in new }
        return page
    }

    /// Each message the user can read that says the term, newest first, as the Mac's sidebar finds them.
    /// Read off the main actor, like a page.
    public func searchMessages(_ request: LinkMessageSearch, for user: HubUser) async throws -> [LinkMessageMatch] {
        guard let search = ConversationSearch(request.term) else { return [] }
        let agents = try repository.loadAgents()
        let conversations = try repository.loadConversations()
        let readable = conversations.filter { isReadable($0, by: user, among: agents, conversations: conversations) }.map(\.id)
        let repository = repository, limit = min(max(1, request.limit), LinkMessageSearch.maximumLimit)
        return try await Task.detached(priority: .userInitiated) {
            let conversations = try readable.map { id in (id: id, messages: try repository.loadMessages(conversationID: id)) }
            return search.messageMatches(in: conversations, limit: limit) { message in
                (message.id, message.createdAt,
                 message.author == .system ? nil : MarkdownPlainText.convert(MessageSegment.previewText(message.body)))
            }
        }.value
    }

    private func page(_ request: LinkMessagePage) throws -> LinkMessages {
        try Self.page(request, from: repository, streamOnly: applets?.streamOnly == true, pixelSizes: &pixelSizes)
    }

    nonisolated private static func page(_ request: LinkMessagePage, from repository: WorkspaceRepository, streamOnly: Bool,
                                         pixelSizes: inout [UUID: LinkPixelSize?]) throws -> LinkMessages {
        let messages = try repository.loadMessages(conversationID: request.conversationID)
        let files = Dictionary(try repository.loadAttachments(conversationID: request.conversationID).map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        let limit = min(max(1, request.limit), 200)
        let encoder = JSONEncoder()
        var page: [LinkMessage] = [], bytes = 0
        func fits(_ message: LinkMessage) -> Bool {
            let size = (try? encoder.encode(message).count) ?? 0
            guard page.isEmpty || (page.count < limit && bytes + size <= Self.pageBytes) else { return false }
            bytes += size
            return true
        }
        var start: Int
        if let after = request.after {
            start = min(max(0, after), messages.count)
            for message in messages[start...] {
                let linked = linkMessage(message, files: files, streamOnly: streamOnly) { pixelSize(of: $0, in: repository, sizes: &pixelSizes) }
                guard fits(linked) else { break }
                page.append(linked)
            }
        } else {
            let end = min(max(0, request.before ?? messages.count), messages.count)
            start = end
            for message in messages[..<end].reversed() {
                let linked = linkMessage(message, files: files, streamOnly: streamOnly) { pixelSize(of: $0, in: repository, sizes: &pixelSizes) }
                guard fits(linked) else { break }
                page.insert(linked, at: 0)
                start -= 1
            }
        }
        return LinkMessages(messages: page, count: messages.count, start: start)
    }

    /// Most of the link's message limit, leaving room for what surrounds the page.
    nonisolated private static let pageBytes = 700_000

    /// Keeps one piece of a file; the file joins the conversation when its last piece lands.
    public func receive(_ data: Data, at offset: Int, of attachment: LinkAttachment, in conversationID: UUID,
                        for user: HubUser) throws {
        _ = try ownedConversation(conversationID, by: user)
        try receive(data, at: offset, of: attachment, in: conversationID)
    }

    private func receive(_ data: Data, at offset: Int, of attachment: LinkAttachment, in conversationID: UUID) throws {
        if try repository.loadAttachments(conversationID: conversationID).contains(where: { $0.id == attachment.id }) { return }
        guard let part = try keep(data, at: offset, of: attachment.byteCount, as: attachment.id) else { return }
        defer { try? FileManager.default.removeItem(at: part) }
        let filename = URL(fileURLWithPath: attachment.filename).lastPathComponent
        let voice = attachment.voice.map {
            VoiceMessage(transcript: $0.transcript, duration: $0.duration, waveform: $0.waveform, localeIdentifier: $0.localeIdentifier)
        }
        _ = try repository.importAttachment(from: part, into: conversationID, mediaType: attachment.mediaType, voice: voice,
                                            annotation: attachment.annotation.map { AttachmentAnnotation($0) },
                                            id: attachment.id, originalFilename: filename.isEmpty ? "Attachment" : filename)
    }

    /// Adds a piece to the file arriving as `id`, and returns the file once its last piece landed.
    private func keep(_ data: Data, at offset: Int, of byteCount: Int, as id: UUID) throws -> URL? {
        try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
        let part = uploads.appendingPathComponent("\(id.uuidString).part")
        if offset == 0 {
            clearAbandonedUploads()
            try AtomicFile.write(Data(), to: part)
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? NSNumber)?.intValue ?? -1
        guard size == offset, offset + data.count <= byteCount else {
            throw LinkError("A piece of the file arrived out of order. Send the file again.")
        }
        let handle = try FileHandle(forWritingTo: part)
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
        return offset + data.count == byteCount ? part : nil
    }

    /// A conversation's background, as devices see it.
    public func background(of conversationID: UUID) -> LinkBackground {
        let background = (try? repository.loadBackground(conversationID: conversationID)) ?? ConversationBackground()
        // A name that is not the Hub's own kind is no file to show.
        let media = repository.backgroundImageURL(background, conversationID: conversationID) == nil ? nil : background.imageFilename
        return LinkBackground(preset: background.preset?.rawValue, media: media,
                              mediaKind: media == nil ? nil : (background.mediaKind ?? .image).rawValue)
    }

    /// Sets one of the user's conversations to a gradient, or to none.
    public func setBackground(_ choice: LinkBackgroundChoice, for user: HubUser) throws -> LinkBackground {
        _ = try ownedConversation(choice.conversationID, by: user)
        let preset = try choice.preset.map {
            guard let preset = ConversationBackgroundPreset(rawValue: $0) else { throw LinkError("This Noodle Hub does not know that background.") }
            return preset
        }
        try repository.setBackground(conversationID: choice.conversationID, preset: preset)
        checkForChanges()
        return background(of: choice.conversationID)
    }

    /// Keeps one piece of a picture or video; it becomes the conversation's background when its last
    /// piece lands, checked and converted as Noodle does a file a person picks.
    public func receiveBackground(_ piece: LinkBackgroundPiece, for user: HubUser) async throws -> LinkBackground? {
        _ = try ownedConversation(piece.conversationID, by: user)
        #if !canImport(AVFoundation)
        // Pictures and videos are checked and converted with Apple's media frameworks.
        throw LinkError("This Noodle Hub keeps only the built-in backgrounds.")
        #else
        guard let part = try keep(piece.data, at: piece.offset, of: piece.byteCount, as: piece.upload) else { return nil }
        let kind = URL(fileURLWithPath: piece.filename).pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let file = uploads.appendingPathComponent("\(piece.upload.uuidString).\(kind)")
        defer { try? FileManager.default.removeItem(at: part); try? FileManager.default.removeItem(at: file) }
        try FileManager.default.moveItem(at: part, to: file)
        let prepared = try await PreparedBackgroundFile.prepare(file)
        _ = try ownedConversation(piece.conversationID, by: user)
        try repository.setBackground(conversationID: piece.conversationID, file: prepared)
        checkForChanges()
        return background(of: piece.conversationID)
        #endif
    }

    /// One piece of a conversation's background file, or of the small copy made for phones the first time one asks.
    public func backgroundChunk(_ fetch: LinkBackgroundFetch, for user: HubUser) async throws -> (Data, Int) {
        _ = try ownedConversation(fetch.conversationID, by: user)
        let background = try repository.loadBackground(conversationID: fetch.conversationID)
        guard background.imageFilename == fetch.media,
              let original = repository.backgroundImageURL(background, conversationID: fetch.conversationID),
              let url = fetch.compact ? repository.compactBackgroundURL(background, conversationID: fetch.conversationID) : original else {
            throw LinkError("This background has changed.")
        }
        guard repository.isOwnBackgroundFile(original, conversationID: fetch.conversationID) else { throw LinkError("This background has changed.") }
        if !FileManager.default.fileExists(atPath: url.path) {
            #if canImport(AVFoundation)
            try await BackgroundMedia.writeCompactCopy(of: original, kind: background.mediaKind ?? .image, to: url)
            #else
            throw LinkError("This Noodle Hub cannot make a small copy of this background.")
            #endif
        }
        guard repository.isOwnBackgroundFile(url, conversationID: fetch.conversationID) else { throw LinkError("This background has changed.") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = Int(try handle.seekToEnd())
        try handle.seek(toOffset: UInt64(min(max(0, fetch.offset), total)))
        return (try handle.read(upToCount: LinkProtocol.chunkSize) ?? Data(), total)
    }

    /// One piece of a conversation's file.
    public func chunk(of attachmentID: UUID, in conversationID: UUID, at offset: Int, for user: HubUser) throws -> (Data, Int) {
        _ = try ownedConversation(conversationID, by: user)
        return try chunk(of: attachmentID, in: conversationID, at: offset)
    }

    /// A small picture of a conversation's file, so a device shows it without downloading the file.
    /// Made once per size and kept beside the file; nil for a file with nothing to show.
    public func preview(of attachmentID: UUID, in conversationID: UUID, pixels: Int, for user: HubUser) async throws -> Data? {
        _ = try ownedConversation(conversationID, by: user)
        guard let attachment = try attachments(in: conversationID)[attachmentID] else { throw LinkError("There is no such file.") }
        let size = AttachmentPreview.size(for: pixels)
        let kept = repository.attachmentPreviewURL(attachment, pixels: size)
        if let data = try? Data(contentsOf: kept) { return data }
        guard let data = await makePreview?(repository.attachmentFileURL(attachment), attachment.mediaType, size) else { return nil }
        try? FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? AtomicFile.write(data, to: kept)
        return data
    }

    private func chunk(of attachmentID: UUID, in conversationID: UUID, at offset: Int) throws -> (Data, Int) {
        guard let attachment = try repository.loadAttachments(conversationID: conversationID).first(where: { $0.id == attachmentID }) else {
            throw LinkError("There is no such file.")
        }
        let handle = try FileHandle(forReadingFrom: repository.attachmentFileURL(attachment))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(max(0, offset)))
        return (try handle.read(upToCount: LinkProtocol.chunkSize) ?? Data(), Int(attachment.byteCount))
    }

    /// A bot added or moved one of its tasks; its owner's devices list the bots again to see it.
    public func tasksChanged(of agentID: UUID) {
        guard let owner = access.owner(ofBot: agentID) else { return }
        onChange?(owner, .botsChanged)
    }

    private var permissionQuestions: [UUID: [LinkNoodletPermission]] = [:]

    private func replaceQuestions(_ questions: [AppletPermissionQuestion]) {
        let previous = permissionQuestions
        permissionQuestions = Dictionary(grouping: questions, by: \.agentID).mapValues {
            $0.map(LinkNoodletPermission.init)
        }
        for bot in Set(previous.keys).union(permissionQuestions.keys) where previous[bot] != permissionQuestions[bot] {
            approvalsChanged(of: bot)
        }
    }

    /// Whether the answer counted: false when a bot one of the user's devices runs had its question answered before.
    func decideNoodletPermission(bot: UUID, question: UUID, allow: Bool, for user: HubUser) async throws -> Bool {
        try access.checkOffers(.noodlets, to: user)
        let agent = try owned(bot, by: user)
        guard let host = access.host(ofBot: bot) else {
            guard agent.archivedAt == nil, permissionQuestions[bot]?.contains(where: { $0.id == question && !$0.macOnly }) == true else {
                throw Self.questionClosed
            }
            try await noodletRunner().answerPermission(bot: bot, question: question, allow: allow)
            return true
        }
        guard isHostConnected(host) else { throw Self.hostAway }
        guard agent.archivedAt == nil, let asked = hostedQuestions[bot]?.first(where: { $0.id == question }) else { return false }
        guard !asked.macOnly else { throw LinkError("Only the Mac can answer this question.") }
        return try await pass(.question(asked), of: bot, allow: allow, to: host)
    }

    private static let hostAway = LinkError("Your Mac could not be reached, so nothing was answered. Try again when it is connected.")

    private static let questionClosed = LinkError("This permission question is no longer open.")

    /// The questions of bots that devices run, by bot, as each device last said.
    private var hostedQuestions: [UUID: [LinkNoodletPermission]] = [:]

    /// The calls that bots on devices hold for approval, the same way. Nowhere but here: not in a file or a log.
    private var hostedApprovals: [UUID: [LinkHostedApproval]] = [:]

    /// What is open on the device that runs a bot, for the bot's owner to answer.
    private enum HostedAsk: Equatable {
        case question(LinkNoodletPermission), approval(LinkApproval)
        var id: UUID { switch self { case .question(let question): question.id; case .approval(let approval): approval.id } }
    }

    private struct PassedDecision {
        let id: UUID
        let bot: UUID
        let ask: HostedAsk
        let device: UUID
        var claimed = false
        let answered: CheckedContinuation<Bool, Error>
    }
    /// The answers on their way to the device that runs the bot, in memory so none is carried out later.
    private var passedDecisions: [UUID: PassedDecision] = [:]
    /// How long the owner waits for that device to confirm one.
    var hostedDecisionWait: Duration = .seconds(15)

    private func openAsks(of bot: UUID) -> [HostedAsk] {
        guard access.host(ofBot: bot).map(isHostConnected) == true else { return [] }
        return (hostedQuestions[bot] ?? []).map { .question($0) } + (hostedApprovals[bot] ?? []).compactMap { $0.approval.map { .approval($0) } }
    }

    /// The bots on the user's own devices that may show them what is open there.
    private func asking(_ user: UUID) -> [AgentRecord] {
        guard access.users.contains(where: { $0.id == user && !$0.isSuspended }) else { return [] }
        return ((try? repository.loadAgents()) ?? []).filter {
            $0.archivedAt == nil && !isHidden($0.id) && access.owner(ofBot: $0.id) == user && access.host(ofBot: $0.id).map(isHostConnected) == true
        }
    }

    /// The questions open on the user's own devices, for them alone.
    func hostedQuestions(of user: UUID) -> [LinkHostedQuestion] {
        guard !hostedQuestions.isEmpty, let owner = access.users.first(where: { $0.id == user }), access.offers(.noodlets, to: owner) else { return [] }
        return asking(user).flatMap { agent in (hostedQuestions[agent.id] ?? []).map { LinkHostedQuestion(botID: agent.id, question: $0) } }
    }

    /// The calls held on the user's own devices, for them alone.
    func hostedApprovals(of user: UUID) -> [LinkHostedApproval] {
        hostedApprovals.isEmpty ? [] : asking(user).flatMap { hostedApprovals[$0.id] ?? [] }
    }

    /// Takes the questions open on a device now, for the bots it runs; what it said of them before no longer holds.
    func setHostedQuestions(_ open: [LinkHostedQuestion], on device: HubDevice) throws {
        try setOpen(Dictionary(grouping: open, by: \.botID).mapValues { $0.map(\.question) }, in: \.hostedQuestions, on: device)
    }

    /// The same for the calls its bots hold.
    func setHostedApprovals(_ open: [LinkHostedApproval], on device: HubDevice) throws {
        try setOpen(Dictionary(grouping: open, by: \.botID), in: \.hostedApprovals, on: device)
    }

    private func setOpen<Ask: Equatable>(_ open: [UUID: [Ask]], in kept: ReferenceWritableKeyPath<HubBots, [UUID: [Ask]]>, on device: HubDevice) throws {
        guard isHostConnected(device.id) else { throw LinkError("Follow the Hub before sending questions.") }
        let listed = open.filter { access.host(ofBot: $0.key) == device.id }
        for bot in Set(listed.keys).union(self[keyPath: kept].keys.filter { access.host(ofBot: $0) == device.id })
        where self[keyPath: kept][bot] != listed[bot] {
            self[keyPath: kept][bot] = listed[bot]
            endAnswersToClosedQuestions(of: bot)
            approvalsChanged(of: bot)
        }
    }

    /// Answers the device has not taken up to a question that closed: another came first.
    private func endAnswersToClosedQuestions(of bot: UUID) {
        let open = openAsks(of: bot)
        for passed in passedDecisions.values where passed.bot == bot && !passed.claimed && !open.contains(passed.ask) {
            passedDecisions[passed.id] = nil
            passed.answered.resume(returning: false)
        }
    }

    /// Passes the owner's answer to the device that runs the bot, and waits until it confirms it. False when another came first.
    private func pass(_ ask: HostedAsk, of bot: UUID, allow: Bool, to device: UUID) async throws -> Bool {
        let wait = hostedDecisionWait, id = UUID(), secondsLeft = wait / .seconds(1)
        let limit = Task { [weak self] in
            try await Task.sleep(for: wait)
            self?.abandon(id)
        }
        defer { limit.cancel() }
        return try await withCheckedThrowingContinuation { answered in
            passedDecisions[id] = PassedDecision(id: id, bot: bot, ask: ask, device: device, answered: answered)
            switch ask {
            case .question(let question):
                onHostChange?(device, .hostedDecision(LinkHostedDecision(id: id, botID: bot, question: question, allow: allow, secondsLeft: secondsLeft)))
            case .approval(let approval):
                onHostChange?(device, .hostedApprovalDecision(LinkHostedApprovalDecision(id: id, botID: bot, approval: approval, approve: allow,
                                                                                         secondsLeft: secondsLeft)))
            }
        }
    }

    /// The device is about to carry out an answer: only once, and only while the owner waits and the question is open.
    func claimHostedDecision(_ id: UUID, on device: HubDevice) throws {
        guard let passed = passedDecisions[id], passed.device == device.id, !passed.claimed, access.host(ofBot: passed.bot) == device.id,
              openAsks(of: passed.bot).contains(passed.ask) else { throw Self.questionClosed }
        passedDecisions[id]?.claimed = true
    }

    func hostedDecided(_ id: UUID, _ outcome: LinkDecisionOutcome, on device: HubDevice) {
        guard let passed = passedDecisions[id], passed.device == device.id, passed.claimed || outcome != .done else { return }
        passedDecisions[id] = nil
        if case .failed(let why) = outcome { return passed.answered.resume(throwing: LinkError(why)) }
        // It closes on every device now; the one that runs the bot says the same when it next lists what is open.
        if openAsks(of: passed.bot).contains(where: { $0.id == passed.ask.id }) {
            let questions = hostedQuestions[passed.bot]?.filter { $0.id != passed.ask.id }, calls = hostedApprovals[passed.bot]?.filter { $0.id != passed.ask.id }
            hostedQuestions[passed.bot] = questions?.isEmpty == false ? questions : nil
            hostedApprovals[passed.bot] = calls?.isEmpty == false ? calls : nil
            endAnswersToClosedQuestions(of: passed.bot)
            approvalsChanged(of: passed.bot)
        }
        passed.answered.resume(returning: outcome == .done)
    }

    private func abandon(_ id: UUID) {
        guard let passed = passedDecisions.removeValue(forKey: id) else { return }
        passed.answered.resume(throwing: passed.claimed
            ? LinkError("Your Mac took the answer but has not confirmed it. Look at it on the Mac.") : Self.hostAway)
    }

    /// A bot held a call for its owner, or one was decided; their devices list the bots again to see it.
    public func approvalsChanged(of agentID: UUID) {
        guard let owner = access.owner(ofBot: agentID) else { return }
        onChange?(owner, .botsChanged)
    }

    /// The calls the user's own bots hold for them, as their devices list them.
    public func pendingApprovalIDs(of user: UUID) -> Set<UUID> {
        let agents = ((try? repository.loadAgents()) ?? []).filter {
            $0.archivedAt == nil && access.owner(ofBot: $0.id) == user && access.host(ofBot: $0.id) == nil && isShared($0.id)
        }
        let includeQuestions = access.users.first(where: { $0.id == user && !$0.isSuspended }).map {
            access.offers(.noodlets, to: $0)
        } ?? false
        return Set(agents.flatMap { agent in
            let held = ((try? repository.currentApprovals(agentID: agent.id)) ?? []).filter { $0.state == .pending }.map(\.id)
            guard includeQuestions, !isHidden(agent.id) else { return held }
            return held + (permissionQuestions[agent.id] ?? []).filter { !$0.macOnly }.map(\.id)
        } + hostedQuestions(of: user).filter { !$0.question.macOnly }.map(\.question.id) + hostedApprovals(of: user).compactMap(\.approval?.id))
    }

    /// Carries out the owner's decision for bots something else runs, as Noodle serving its own owner, which then
    /// wakes the bot itself. Nil where the Hub runs its bots' tools.
    public var decideElsewhere: ((_ approval: UUID, _ agent: UUID, _ approve: Bool) async throws -> AgentApproval)?

    /// The owner's decision on a call one of their bots holds: an approved one runs here, once, and the bot hears how
    /// it went. Only the bot's owner decides; someone it is shared with never sees its approvals.
    /// Returns whether it counted; false when a bot on the owner's device had its answer already.
    @discardableResult
    public func decideApproval(_ decision: LinkApprovalDecision, for user: HubUser) async throws -> Bool {
        if access.owner(ofBot: decision.botID) == user.id, let host = access.host(ofBot: decision.botID) {
            guard isHostConnected(host) else { throw Self.hostAway }
            guard let held = hostedApprovals(of: user.id).first(where: { $0.id == decision.approvalID && $0.botID == decision.botID }) else { return false }
            guard let approval = held.approval else { throw LinkError("This call can’t be shown here. Decide it on your Mac.") }
            return try await pass(.approval(approval), of: decision.botID, allow: decision.approve, to: host)
        }
        try checkDecides(decision.botID, user)
        do {
            if let decideElsewhere {
                _ = try await decideElsewhere(decision.approvalID, decision.botID, decision.approve)
            } else {
                _ = try await decideHere(approval: decision.approvalID, of: decision.botID, approve: decision.approve, by: user.name)
            }
        } catch let error as AgentApprovalError { throw LinkError(error.errorDescription ?? "") }
        approvalsChanged(of: decision.botID)
        return true
    }

    /// Carries out a decision on a held call here: an approved one runs once, and the bot hears how it went. It checks
    /// no owner, so it is only for the person at this machine, as the app's own window decides; never call it for a
    /// request from a device, which goes through `decideApproval`.
    public func decideHere(approval id: UUID, of agent: UUID, approve: Bool, by person: String) async throws -> AgentApproval {
        let decided: AgentApproval
        if let toolBroker {
            decided = try await toolBroker.decide(approval: id, of: agent, approve: approve, by: person, repository: repository)
        } else if !approve {
            // Declining runs nothing, so it needs no tools.
            decided = try repository.claimApproval(agentID: agent, id: id, approve: false, by: person)
        } else {
            throw LinkError("This Hub is not running its bots' tools.")
        }
        runtime.wake(agent, note: decided.outcomeNote, repository: repository)
        return decided
    }

    /// Only a bot's owner decides its calls, and only where its calls are held here.
    private func checkDecides(_ bot: UUID, _ user: HubUser) throws {
        guard access.owner(ofBot: bot) == user.id, access.host(ofBot: bot) == nil, isShared(bot) else {
            throw LinkError("There is no such bot.")
        }
    }

    /// What devices may do about approving a bot's calls to one tool for a while, for an app serving its own owner. Nil on
    /// a Hub server, whose bots' owners decide each call. The grants the tool broker reads are `approvalGrants`.
    public var approvalGranting: AgentApprovalGranting?
    /// The longest a device can approve a bot's calls to a tool for.
    static let longestAllowance: TimeInterval = 24 * 60 * 60

    /// The owner approves a bot's calls to the tool of one that waits, for a while.
    public func allowApprovals(_ allowance: LinkApprovalAllowance, for user: HubUser) async throws {
        // One answer that lets many calls run is more than this Hub may say for a bot elsewhere.
        if access.owner(ofBot: allowance.botID) == user.id, access.host(ofBot: allowance.botID) != nil {
            throw LinkError("This bot runs on your Mac. From here, approve its calls one at a time.")
        }
        try checkDecides(allowance.botID, user)
        guard let approvalGranting, approvalGranting.running(allowance.botID) != nil else {
            throw LinkError("This bot's calls can only be approved one at a time.")
        }
        guard allowance.seconds > 0 else { throw LinkError("Choose how long to approve for.") }
        do {
            try await approvalGranting.allow(allowance.approvalID, allowance.botID, min(allowance.seconds, Self.longestAllowance))
        } catch let error as AgentApprovalError { throw LinkError(error.errorDescription ?? "") }
        approvalsChanged(of: allowance.botID)
    }

    /// The owner stops approving a tool's calls before the time is up.
    public func stopApprovals(_ stop: LinkApprovalStop, for user: HubUser) throws {
        try checkDecides(stop.botID, user)
        approvalGranting?.stop(stop.grantID, stop.botID)
        approvalsChanged(of: stop.botID)
    }

    /// `taskID` names a task of one of the conversation's bots that the message is about.
    /// When a device says a message was written, as the Hub keeps it: never later than now, nor before the
    /// conversation began. Messages still go in the order they come.
    static func writtenTime(_ claimed: Date?, in conversation: BotConversation, now: Date = Date()) -> Date {
        guard let claimed else { return now }
        return min(now, max(claimed, conversation.createdAt))
    }

    public func send(_ body: String, id: UUID, attachmentIDs: [UUID] = [], taskID: UUID? = nil, in conversationID: UUID,
                     for user: HubUser, from device: HubDevice? = nil, interrupt: Bool = false,
                     writtenAt: Date? = nil) throws -> LinkMessage {
        let (conversation, bots) = try ownedConversation(conversationID, by: user)
        try checkKeeper(of: conversation, device)
        let files = try attachments(in: conversationID)
        if let existing = try repository.loadMessages(conversationID: conversationID).first(where: { $0.id == id }) {
            return linkMessage(existing, files: files)
        }
        guard attachmentIDs.allSatisfy({ files[$0] != nil }) else {
            throw LinkError("An attachment has not reached the Hub yet.")
        }
        // The Hub keeps the message either way; a bot the plan no longer lends is not woken
        // and reads it once it runs again.
        let reached = bots.filter { agent in
            // Someone a bot is shared with talks with it on its owner's plan.
            if conversation.guest != nil {
                // A bot its owner's Mac hosts runs on no plan here.
                guard let owner = access.owner(ofBot: agent.id).flatMap({ id in access.users.first { $0.id == id } }) else { return false }
                return access.host(ofBot: agent.id) != nil || lendsBot(agent, to: owner)
            }
            // A group's bot that a device runs is woken there, but still leads: the others wait for it.
            return access.host(ofBot: agent.id) != nil || (try? requireLends(agent, to: user)) != nil
        }
        let task = taskID.flatMap { taskID in
            bots.lazy.compactMap { bot in
                ((try? self.repository.loadTasks(agentID: bot.id)) ?? []).first { $0.id == taskID }
                    .map { TaskReference($0, agentID: bot.id) }
            }.first
        }
        let message = try repository.sendUserMessage(conversationID: conversationID, body: body,
                                                     attachmentIDs: attachmentIDs, task: task, id: id,
                                                     now: Self.writtenTime(writtenAt, in: conversation))
        // As on a Mac: a group's lead, and anyone named, hears it first.
        if running || watching {
            runtime.notify(reached, in: conversation, body: body, repository: repository, interrupt: interrupt)
        }
        // The bot reads it from its inbox; the call hears about it here.
        if let call = calls[conversationID] {
            runtime.sendToVoiceCall(agentID: call.agentID, VoiceCallDocumentation.typedMessage(
                body: body, attachmentNames: attachmentIDs.compactMap { files[$0]?.originalFilename }))
        }
        expireOwnerAway()
        // A send already knows its conversation and recipients. Leave unrelated chats to the regular poll.
        let read = Self.read(conversation, from: repository, transcript: transcripts[conversationID],
                             effectsChanged: effectsChanged[conversationID])
        let changes = applyConversationReads([(conversation, user.id, read)])
        changes.bots.forEach { onChange?($0, .botsChanged) }
        changes.groups.forEach { onChange?($0, .groupsChanged) }
        wake(changes.woken, among: bots)
        return linkMessage(message, files: files)
    }

    /// Whether the owner's plan still lends what the bot runs on.
    private func requireLends(_ agent: AgentRecord, to user: HubUser) throws {
        let profile = try repository.loadAgentHarnessProfile(agent)
        // On the owner's own Mac, a bot runs on whatever Noodle gives it.
        guard access.isPersonal || agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)).map({
            lends(HubHarness(provider: $0, profile: profile), to: user)
        }) == true else {
            let name = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:))?.displayName ?? "this harness"
            throw LinkError("Your plan no longer lends \(name).")
        }
        if let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)), let model = agent.modelIdentifier,
           !access.lends(HubHarness(provider: provider, profile: profile), model: model, to: user) {
            throw LinkError("Your plan no longer lends \(model) on \(provider.displayName).")
        }
    }

    // MARK: Bots hosted on their owners' devices

    /// What a bot is doing: one its owner's device hosts only while that device is connected, as it says.
    public func phase(of agent: AgentRecord) -> AgentRuntimePhase {
        let bot = agent.id
        guard let host = access.host(ofBot: bot) else {
            // One its owner's plan no longer lends cannot answer, whatever its runtime is doing.
            if let owner = access.owner(ofBot: bot).flatMap({ id in access.users.first { $0.id == id } }),
               !lendsBot(agent, to: owner) {
                return .failed
            }
            return runtime.snapshot(for: bot).phase
        }
        guard isHostConnected(host), let phase = hostedPhases[bot] else { return .offline }
        return AgentRuntimePhase(rawValue: phase.rawValue) ?? .offline
    }

    /// Why a bot here does not answer for now, as its owner's devices show it, or someone's it is shared with:
    /// its owner's plan holds it, or it waits for Kick. Nil while it runs, and for one a device hosts.
    public func pause(of agent: AgentRecord, forOwner: Bool = true) -> LinkBotPause? {
        guard access.host(ofBot: agent.id) == nil,
              let owner = access.owner(ofBot: agent.id).flatMap({ id in access.users.first { $0.id == id } }) else { return nil }
        if agent.isSuspended(), let until = agent.suspendedUntil {
            // Each device adds the time itself, in its own time zone.
            let indefinitely = agent.isSuspendedIndefinitely
            return LinkBotPause(summary: "Suspended", until: indefinitely ? nil : until,
                                detail: forOwner ? "Messages wait for it until \(indefinitely ? "" : "then, or until ")you unsuspend it." : nil)
        }
        if let wait = tokenLimits?.verificationWait(for: owner.id) {
            return LinkBotPause(summary: "Waiting for usage history", detail: wait)
        }
        if let tokenLimits, let until = tokenLimits.holds[owner.id] {
            let detail = forOwner ? tokenLimits.refusal(for: owner) : tokenLimits.refusal(forGuestOf: agent.displayName, ownedBy: owner.id)
            return LinkBotPause(summary: "Paused: plan limit", until: until, detail: detail)
        }
        if !lendsBot(agent, to: owner) {
            return LinkBotPause(summary: "Paused: not in plan",
                                detail: forOwner ? "Your plan no longer lends this bot’s harness or model." : nil)
        }
        let snapshot = runtime.snapshot(for: agent.id)
        guard let summary = snapshot.pauseSummary else { return nil }
        // Only its owner can Kick it; the people it is shared with see that it waits.
        return forOwner ? LinkBotPause(summary: summary, detail: snapshot.detail, kickable: true) : LinkBotPause(summary: "Paused")
    }

    /// Keeps a bot that runs on the user's device here, or changes its name, description and picture.
    /// The people it is shared with talk to it here; nothing of it runs here.
    public func publish(_ id: UUID, _ draft: LinkBotDraft, for user: HubUser, on device: HubDevice) throws -> LinkHostedBot {
        guard !access.isPersonal else { throw LinkError("This Mac is only yours; nobody else can talk to your bots on it.") }
        let agents = try repository.loadAgents()
        if let agent = agents.first(where: { $0.id == id }) {
            // A device of its owner's, paired again, takes back a bot whose device is no longer paired.
            guard access.owner(ofBot: id) == user.id, access.host(ofBot: id) == device.id || lostHost(of: id) else {
                throw LinkError("There is no such bot.")
            }
            if access.host(ofBot: id) != device.id {
                access.setHost(device, ofBot: id)
                hostedQuestions[id] = nil
                hostedApprovals[id] = nil
            }
            _ = try repository.updateAgent(
                agent, displayName: draft.name, harnessIdentifier: nil, modelIdentifier: nil, reasoningEffort: nil,
                publicDescription: draft.publicDescription, avatarSymbolName: draft.avatarSymbolName,
                avatarColorIndex: draft.avatarColorIndex,
                // A digest without the picture keeps the one the bot has.
                avatarImageData: draft.avatarImageData ?? (draft.avatarImageDigest == nil ? nil : agent.avatarImageData))
            tellGuests(of: id)
            // Its groups show its new name and picture.
            if try repository.loadConversations().contains(where: { $0.kind == .group && $0.participantIDs.contains(id) }) {
                onChange?(user.id, .groupsChanged)
            }
        } else {
            guard !FileManager.default.fileExists(atPath: repository.storage(for: id).package.path) else {
                throw LinkError("There is no such bot.")
            }
            let created = try repository.createAgent(
                named: draft.name, publicDescription: draft.publicDescription, avatarSymbolName: draft.avatarSymbolName,
                avatarColorIndex: draft.avatarColorIndex, avatarImageData: draft.avatarImageData, id: id)
            runtime.remoteAgentIDs.insert(created.agent.id)
            access.setHost(device, ofBot: id)
            access.setOwner(user, ofBot: id)
            onBotsEdited?()
        }
        return hostedBot(id)
    }

    /// The bots the device hosts, each with its conversations with the people it is shared with.
    public func hostedBots(on device: HubDevice) throws -> [LinkHostedBot] {
        try repository.loadAgents().filter { access.host(ofBot: $0.id) == device.id }.map { hostedBot($0.id) }
    }

    private func hostedBot(_ id: UUID) -> LinkHostedBot {
        let conversations = ((try? guestConversations(of: id)) ?? []).compactMap { conversation in
            conversation.guest.map { LinkGuestConversation(id: conversation.id, person: $0.id, name: $0.name) }
        }
        return LinkHostedBot(id: id, conversations: conversations.sorted { $0.id.uuidString < $1.id.uuidString })
    }

    /// A conversation of a bot the device hosts, and that bot: its conversation with someone it is shared with, or a
    /// group of its owner's it is in. In a group `bot` says which of the device's bots there; nil takes any, or, for
    /// what one bot does (`replying`), the only one.
    private func hostedConversation(_ id: UUID, bot: UUID? = nil, replying: Bool = false,
                                    on device: HubDevice) throws -> AgentRecord {
        let agents = try repository.loadAgents()
        guard let conversation = try repository.loadConversations().first(where: { $0.id == id }) else {
            throw LinkError("There is no such conversation.")
        }
        if conversation.kind == .group, conversation.guest == nil {
            let hosted = conversation.participantIDs.filter { access.host(ofBot: $0) == device.id && (bot == nil || $0 == bot) }
            guard owner(of: conversation, among: agents) != nil, !hosted.isEmpty, !(replying && bot == nil && hosted.count > 1),
                  let agent = agents.first(where: { $0.id == hosted[0] }) else {
                throw LinkError("There is no such conversation.")
            }
            return agent
        }
        guard conversation.guest != nil, conversation.kind == .direct, let only = conversation.participantIDs.first,
              conversation.participantIDs.count == 1, bot == nil || bot == only,
              access.host(ofBot: only) == device.id, let agent = agents.first(where: { $0.id == only }) else {
            throw LinkError("There is no such conversation.")
        }
        return agent
    }

    /// The user's bots that their devices run and keep here, for their groups.
    public func hostedMembers(for user: HubUser) throws -> [LinkHostedMember] {
        let questions = Dictionary(grouping: hostedQuestions(of: user.id), by: \.botID)
        let calls = Dictionary(grouping: hostedApprovals(of: user.id), by: \.botID)
        return try repository.loadAgents()
            .filter { access.owner(ofBot: $0.id) == user.id && access.host(ofBot: $0.id) != nil && !isHidden($0.id) && $0.archivedAt == nil }
            .map { agent in
                var member = hostedMember(agent)
                member.permissionQuestions = questions[agent.id]?.map(\.question)
                if let held = calls[agent.id] {
                    let shown = held.compactMap(\.approval).sorted { $0.createdAt < $1.createdAt }
                    member.approvals = shown.isEmpty ? nil : shown
                    member.approvalsOnDevice = shown.count == held.count ? nil : held.count - shown.count
                }
                return member
            }
            .sorted { $0.draft.name.localizedStandardCompare($1.draft.name) == .orderedAscending }
    }

    /// A bot a device runs, as its owner's devices show it in a group.
    private func hostedMember(_ agent: AgentRecord) -> LinkHostedMember {
        var draft = LinkBotDraft(name: agent.displayName, provider: "", publicDescription: agent.publicDescription ?? "",
                                 avatarSymbolName: agent.avatarSymbolName, avatarColorIndex: agent.avatarColorIndex ?? agent.accentSeed)
        // Its picture comes with `picture`.
        draft.avatarImageDigest = agent.avatarImageData.map(LinkPicture.digest)
        let host = access.host(ofBot: agent.id)
        return LinkHostedMember(id: agent.id, draft: draft, available: host.map(isHostConnected) ?? false,
                                deviceName: access.devices.first { $0.id == host }?.name ?? "")
    }

    /// Why a bot a device runs cannot answer now, as the bots here are told; nil while it can.
    private func unavailability(of agent: UUID) -> String? {
        guard let host = access.host(ofBot: agent), !isHostConnected(host) else { return nil }
        if lostHost(of: agent) {
            return "Offline: the device that runs it is no longer paired with the Hub, so it will not answer until it pairs again. Carry on without it."
        }
        let mac = access.devices.first { $0.id == host }.map { "its Mac (\($0.name))" } ?? "its Mac"
        return "Offline: \(mac) is not connected to the Hub, so it will not answer until that Mac is back. Carry on without it."
    }

    public func hostedPage(_ request: LinkMessagePage, on device: HubDevice) throws -> LinkMessages {
        _ = try hostedConversation(request.conversationID, on: device)
        return try page(request)
    }

    public func hostedChunk(of attachmentID: UUID, in conversationID: UUID, at offset: Int, on device: HubDevice) throws -> (Data, Int) {
        _ = try hostedConversation(conversationID, on: device)
        return try chunk(of: attachmentID, in: conversationID, at: offset)
    }

    public func hostedReceive(_ data: Data, at offset: Int, of attachment: LinkAttachment, in conversationID: UUID,
                              on device: HubDevice) throws {
        _ = try hostedConversation(conversationID, on: device)
        try receive(data, at: offset, of: attachment, in: conversationID)
    }

    /// Keeps the bot's reply, once however often it comes. Its files arrived first; its links come with it.
    /// In a group, the bots the Hub runs there hear it, as they hear each other.
    public func hostedReply(_ reply: LinkHostedReply, on device: HubDevice) throws -> LinkMessage {
        let agent = try hostedConversation(reply.conversationID, bot: reply.botID, replying: true, on: device)
        if let existing = try repository.loadMessages(conversationID: reply.conversationID).first(where: { $0.id == reply.id }) {
            return linkMessage(existing, files: try attachments(in: reply.conversationID))
        }
        // What opens live would open on the Hub's own computers, browsers and noodlets, not the Mac's.
        let links = try reply.links.map { link in
            guard let url = link.url else { throw LinkError("A link arrived without its address.") }
            guard CompanionLink(url) == nil else { throw LinkError("Links that open live on the Mac cannot be sent.") }
            return (link, url)
        }
        let present = Set(try repository.loadAttachments(conversationID: reply.conversationID).map(\.id))
        // Only what opens live has a card.
        for (link, url) in links where !present.contains(link.id) {
            _ = try repository.importLinkAttachment(url, into: reply.conversationID, id: link.id)
        }
        let conversation = try repository.loadConversations().first { $0.id == reply.conversationID }
        let message = try repository.sendAgentMessage(agentID: agent.id, conversationID: reply.conversationID, body: reply.body,
                                                      attachmentIDs: reply.attachmentIDs + reply.links.map(\.id), id: reply.id,
                                                      now: conversation.map { Self.writtenTime(reply.writtenAt, in: $0) } ?? Date())
        checkForChanges()
        return linkMessage(message, files: try attachments(in: reply.conversationID))
    }

    public func hostedDelivered(_ messageIDs: [UUID], in conversationID: UUID, on device: HubDevice) throws {
        _ = try hostedConversation(conversationID, on: device)
        try repository.markDelivered(conversationID: conversationID, messageIDs: Set(messageIDs))
    }

    /// The bot's reaction to a message in one of its conversations, or taking it back.
    public func hostedReact(_ change: LinkReactionChange, on device: HubDevice) throws -> LinkMessage {
        // In a group, the device names which of its bots reacted, unless it runs only one there.
        let agent = try hostedConversation(change.conversationID, bot: change.botID, replying: true, on: device)
        return try applyReaction(change, author: .agent(agent.id))
    }

    /// A chat effect the bot sent on the Mac, kept once however often it comes, to wait for the person to see it.
    public func hostedEffect(_ kind: String, id: UUID, in conversationID: UUID, botID: UUID? = nil, on device: HubDevice) throws {
        let agent = try hostedConversation(conversationID, bot: botID, replying: true, on: device)
        do {
            _ = try repository.sendEffect(agentID: agent.id, conversationID: conversationID, kind: kind, requestID: id)
        } catch let error as ConversationEffectError {
            throw LinkError(error.localizedDescription)
        }
        checkForChanges()
    }

    public func setHostedPhase(_ phase: LinkBotPhase, of bot: UUID, on device: HubDevice) throws {
        guard access.host(ofBot: bot) == device.id else { throw LinkError("There is no such bot.") }
        hostedPhases[bot] = phase
        checkForChanges()
    }

    /// A device connected or went: what it said its bots were doing no longer holds once it is gone.
    public func hostsChanged() {
        for bot in hostedPhases.keys where !(access.host(ofBot: bot).map(isHostConnected) ?? false) { hostedPhases[bot] = nil }
        for id in passedDecisions.values.filter({ !isHostConnected($0.device) }).map(\.id) { abandon(id) }
        for bot in Set(hostedQuestions.keys).union(hostedApprovals.keys) where !(access.host(ofBot: bot).map(isHostConnected) ?? false) {
            hostedQuestions[bot] = nil
            hostedApprovals[bot] = nil
            approvalsChanged(of: bot)
        }
        passHeldNotes()
        checkForChanges()
    }

    /// A device was unpaired: the bots it runs stay here, in their groups and with their conversations, offline until
    /// one of their owner's devices pairs and takes them back, or until someone deletes them.
    public func devicesChanged() {
        hostsChanged()
    }

    /// Whether a bot a device runs has lost that device: it is no longer paired here.
    private func lostHost(of bot: UUID) -> Bool {
        guard let host = access.host(ofBot: bot) else { return false }
        return !access.devices.contains { $0.id == host }
    }

    // MARK: Voice calls

    private final class Call {
        let agentID: UUID
        let conversationID: UUID
        let peer: any VoiceCallPeering
        let userID: UUID
        let send: @MainActor (LinkCallEvent) -> Void
        var cardID: UUID?
        var lines: [VoiceCallLine] = []
        /// The call the bot placed that this answers, until it connects.
        var answered: AgentCallRequest?
        init(agentID: UUID, conversationID: UUID, peer: any VoiceCallPeering, userID: UUID,
             send: @escaping @MainActor (LinkCallEvent) -> Void) {
            self.userID = userID
            self.send = send
            self.agentID = agentID
            self.conversationID = conversationID
            self.peer = peer
        }
    }

    /// Calls in progress, by conversation. The Hub keeps their cards and passes them what is typed.
    private var calls: [UUID: Call] = [:]
    /// Calls bots placed with `messenger --call` that ring on their owners' devices, by call.
    private var ringing: [UUID: AgentCallRequest] = [:]
    /// A restart restores in-app rings, never a second Push attempt.
    var onNewRing: ((UUID, LinkIncomingCall) -> Void)?
    /// Picks a voice for a bot without one from its name; tests pass their own.
    public var voiceGuesser: any VoicePresentationGuessing = AppleVoicePresentationGuesser()
    /// Connects a call to the bot's voice service; nil on a Hub that takes no calls. Tests pass their own.
    public var makeCallPeer: (@MainActor () -> any VoiceCallPeering)?
    /// Carries a call's audio between the device's channel, through `send`, and the peer; what it returns
    /// takes the frames the device sends up. Nil on a Hub that takes no calls.
    public var makeCallAudio: (@Sendable (_ peer: any VoiceCallPeering, _ send: @escaping @Sendable (Data) -> Void) throws
                               -> @Sendable (Data) -> Void)?
    /// Makes a small picture of a conversation's file at most `pixels` on its long side. Every Hub makes them of
    /// pictures, as `Pictures` redraws them where it runs, off the caller's actor; the Mac's set their own, which also
    /// show a video's first frame and a PDF's first page.
    public var makePreview: (@Sendable (_ file: URL, _ mediaType: String, _ pixels: Int) async -> Data?)? = { file, mediaType, pixels in
        guard mediaType.hasPrefix("image/") else { return nil }
        return await Task.detached(priority: .utility) { Pictures.preview(at: file, pixels: pixels) }.value
    }

    /// Starts a call with the bot of one of the user's conversations: their own bot, or one shared
    /// with them, who calls it as they talk with it, on its owner's plan. The bot need not be
    /// running. The Hub holds the call's connection to the bot's voice: the device's audio frames go
    /// to the returned call's `hear`, and the bot's come back through `sendAudio`. `send` gets the
    /// events, ending with `ended`.
    public func startCall(_ start: LinkCallStart, for user: HubUser, connected: @MainActor () -> Bool = { true },
                          send: @escaping @MainActor (LinkCallEvent) -> Void,
                          sendAudio: @escaping @Sendable (Data) -> Void) async throws -> HubCall {
        let (conversation, bots) = try ownedConversation(start.conversationID, by: user)
        guard conversation.kind == .direct, let agent = bots.first, agent.archivedAt == nil,
              agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:))?.voices.isEmpty == false else {
            throw LinkError("This bot cannot take calls.")
        }
        guard voiceCallsEnabled, let makeCallPeer, let makeCallAudio else { throw LinkError("This Noodle Hub does not take calls.") }
        guard running || watching else { throw LinkError("This Hub is not running bots right now.") }
        if conversation.guest != nil {
            guard let owner = access.owner(ofBot: agent.id).flatMap({ id in access.users.first { $0.id == id } }),
                  lendsBot(agent, to: owner) else {
                throw LinkError("\(agent.displayName) cannot take calls right now.")
            }
        } else {
            try requireLends(agent, to: user)
        }
        try requireTokens(for: [agent], from: user)
        let recentLines = VoiceCallLine.recent(try repository.loadMessages(conversationID: conversation.id))
        let voice = await BotVoice.forCall(agent, repository: repository, guesser: voiceGuesser)
        let identity = (try? repository.loadAgentBackstory(agent)).map {
            VoiceCallIdentity(name: agent.displayName, description: agent.publicDescription, backstory: $0)
        }
        // Answering is checked last, after waiting for the voice, so two devices cannot both answer.
        guard connected(), running || watching, canOpen(conversation.id, for: user.id),
              access.users.contains(where: { $0.id == user.id && !$0.isSuspended }) else {
            throw LinkError("This conversation is no longer available.")
        }
        try requireTokens(for: [agent], from: user)
        let answered = try answer(start.answering, in: conversation, for: user)
        if let previous = calls[conversation.id] { finish(previous, failure: nil, hangingUp: true) }
        runtime.start(agent: agent, repository: repository)
        let peer = makeCallPeer()
        let hear: @Sendable (Data) -> Void
        do { hear = try makeCallAudio(peer, sendAudio) } catch {
            peer.close()
            if let answered { leaveUnanswered(answered, .missed, at: Date()) }
            throw error
        }
        let call = Call(agentID: agent.id, conversationID: conversation.id, peer: peer, userID: user.id, send: send)
        call.answered = answered
        calls[conversation.id] = call
        peer.onFailure = { [weak self, weak call] in
            guard let self, let call, self.calls[call.conversationID] === call else { return }
            let lost = "The call connection was lost."
            self.finish(call, failure: lost, hangingUp: true)
        }
        do {
            try await peer.place({ [runtime] offer, events in
                guard self.calls[conversation.id] === call, connected(), self.canOpen(conversation.id, for: user.id) else {
                    throw LinkError("The call is no longer available.")
                }
                try runtime.startVoiceCall(agentID: agent.id, VoiceCallRequest(
                    offer: offer, voice: voice, conversationID: conversation.id,
                    personName: user.name, identity: identity, recentLines: Array(recentLines),
                    answeredCallReason: answered?.reason
                ), events: events)
            }) { [weak self, weak call] event in
                guard let self, let call, self.calls[call.conversationID] === call else { return }
                switch event {
                case .answer:
                    break
                case .started:
                    // Only a call that connected gets its card in the conversation.
                    if call.cardID == nil {
                        call.answered = nil
                        call.cardID = try? self.repository.recordVoiceCall(agentID: call.agentID, conversationID: call.conversationID).id
                        self.checkForChanges()
                    }
                    send(.started)
                case .line(var line):
                    line.at = line.at ?? Date()
                    call.lines.append(line)
                    send(.line(LinkCallLine(speaker: line.speaker == .person ? .you : .bot, text: line.text, at: line.at)))
                case .ended(let detail):
                    self.finish(call, failure: detail, hangingUp: false)
                }
            }
        } catch {
            if calls[conversation.id] === call {
                calls[conversation.id] = nil
                call.peer.onFailure = nil
                peer.close()
                leaveMissedIfAnswered(call)
            }
            throw error
        }
        return HubCall(hear: hear) { [weak self, weak call] in
            guard let self, let call, self.calls[call.conversationID] === call else { return }
            self.finish(call, failure: nil, hangingUp: true)
        }
    }

    func closeCall(in conversation: UUID, for user: UUID) {
        guard let call = calls[conversation], call.userID == user else { return }
        finish(call, failure: "This conversation is no longer available.", hangingUp: true)
    }

    private func finish(_ call: Call, failure: String?, hangingUp: Bool) {
        calls[call.conversationID] = nil
        leaveMissedIfAnswered(call)
        call.peer.onFailure = nil
        call.peer.close()
        if hangingUp { runtime.endVoiceCall(agentID: call.agentID) }
        call.send(.ended(failure))
        guard let cardID = call.cardID,
              let card = try? repository.finishVoiceCall(messageID: cardID, conversationID: call.conversationID,
                                                         lines: call.lines, endedAt: Date()) else { return }
        // Finishing changes a message already sent, which a device reading on from its count would miss.
        if let agents = try? repository.loadAgents(),
           let conversation = try? repository.loadConversations().first(where: { $0.id == call.conversationID }),
           let person = person(of: conversation, among: agents), let files = try? attachments(in: call.conversationID) {
            onChange?(person, .messageChanged(linkMessage(card, files: files)))
        }
    }

    /// Rings a call one of the bots placed on its owner's devices, or leaves it as missed when it can
    /// no longer ring. Nothing connects to the bot's voice until a device answers it with `startCall`.
    public func ringCall(of agentID: UUID, now: Date = Date()) {
        ringCall(of: agentID, now: now, restoring: false)
    }

    private func ringCall(of agentID: UUID, now: Date, restoring: Bool) {
        // A bot devices don't see rings only on the Mac.
        guard let request = repository.pendingCall(agentID: agentID), ringing[request.id] == nil, isShared(agentID) else { return }
        guard voiceCallsEnabled, request.expiresAt > now, let owner = access.owner(ofBot: agentID),
              access.users.contains(where: { $0.id == owner && !$0.isSuspended }) else {
            return endUnansweredCall(request, .missed, at: now)
        }
        ringing[request.id] = request
        let call = LinkIncomingCall(request, now: now)
        onChange?(owner, .callRinging(call))
        if !restoring { onNewRing?(owner, call) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, request.expiresAt.timeIntervalSince(now))))
            self?.expireCalls(at: Date())
        }
    }

    /// Calls that rang when the Hub stopped ring on for what is left of them, or are left as missed.
    public func ringPendingCalls(now: Date = Date()) {
        for agent in (try? repository.loadAgents()) ?? [] { ringCall(of: agent.id, now: now, restoring: true) }
    }

    /// Ends the calls that rang for too long as missed.
    public func expireCalls(at now: Date) {
        for request in ringing.values where request.expiresAt <= now { endUnansweredCall(request, .missed, at: now) }
    }

    /// The calls ringing for a user now, oldest first, for a device that subscribes while they ring.
    public func ringingCalls(for user: UUID, now: Date = Date()) -> [LinkIncomingCall] {
        ringing.values.filter { $0.expiresAt > now && access.owner(ofBot: $0.agentID) == user }
            .sorted { $0.requestedAt < $1.requestedAt }.map { LinkIncomingCall($0, now: now) }
    }

    /// Declining a call that no longer rings does nothing: another device may have answered or declined it first.
    public func declineCall(_ id: UUID, for user: HubUser) throws {
        guard let request = ringing[id] else { return }
        guard access.owner(ofBot: request.agentID) == user.id else { throw LinkError("That call is not yours.") }
        let now = Date()
        endUnansweredCall(request, request.expiresAt > now ? .declined : .missed, at: now)
    }

    /// Takes the ringing call a device answers, once. Every device stops ringing.
    private func answer(_ id: UUID?, in conversation: BotConversation, for user: HubUser) throws -> AgentCallRequest? {
        guard let id else { return nil }
        guard let request = ringing[id], request.conversationID == conversation.id,
              access.owner(ofBot: request.agentID) == user.id else { throw LinkError("That call is no longer ringing.") }
        let now = Date()
        guard request.expiresAt > now else {
            endUnansweredCall(request, .missed, at: now)
            throw LinkError("That call is no longer ringing.")
        }
        guard try repository.endCall(agentID: request.agentID, id: id) != nil else {
            stopRinging(id)
            throw LinkError("That call is no longer ringing.")
        }
        stopRinging(id)
        onCallStopped?(id)
        return request
    }

    /// Stops ringing on every device a call that something else ended: on the owner's own Mac, Noodle,
    /// where it was answered, declined or missed. That leaves its card; this leaves nothing.
    public func stopRinging(_ id: UUID) {
        guard let request = ringing.removeValue(forKey: id) else { return }
        if let owner = access.owner(ofBot: request.agentID) { onChange?(owner, .callStopped(id: id)) }
    }

    /// Stops a call ringing and leaves it unanswered, once per call.
    private func endUnansweredCall(_ request: AgentCallRequest, _ outcome: UnansweredCall, at now: Date) {
        ringing[request.id] = nil
        if let owner = access.owner(ofBot: request.agentID) { onChange?(owner, .callStopped(id: request.id)) }
        onCallStopped?(request.id)
        guard (try? repository.endCall(agentID: request.agentID, id: request.id)) != nil else { return }
        leaveUnanswered(request, outcome, at: now)
    }

    /// Leaves the card in the bot's conversation and tells the bot. A bot deleted or archived meanwhile
    /// has nobody to tell, so its call ends quietly.
    private func leaveUnanswered(_ request: AgentCallRequest, _ outcome: UnansweredCall, at now: Date) {
        guard (try? repository.loadAgents())?.contains(where: { $0.id == request.agentID && $0.archivedAt == nil }) == true else { return }
        _ = try? repository.recordUnansweredCall(request, outcome, at: now)
        checkForChanges()
        let personName = access.owner(ofBot: request.agentID).flatMap { id in access.users.first { $0.id == id }?.name } ?? "Your person"
        runtime.wake(request.agentID, note: AgentCallDocumentation.unansweredNote(outcome, personName: personName, reason: request.reason,
                                                                                 conversationID: request.conversationID),
                     repository: repository)
    }

    /// A call the person answered that never connected is left as missed, so the bot still hears of it.
    private func leaveMissedIfAnswered(_ call: Call) {
        guard let answered = call.answered else { return }
        call.answered = nil
        leaveUnanswered(answered, .missed, at: Date())
    }

    private func attachments(in conversationID: UUID) throws -> [UUID: ConversationAttachment] {
        Dictionary(try repository.loadAttachments(conversationID: conversationID).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Tells owners about conversations whose messages changed since the last check.
    public func ownerAway(for user: HubUser) throws -> LinkOwnerAway? {
        let stored = try access.isPersonal ? repository.loadOwnerAway() : repository.loadOwnerAway(forUser: user.id)
        guard let stored, stored.isActive() else { return nil }
        return LinkOwnerAway(until: stored.until, note: stored.note)
    }

    public func setOwnerAway(_ requested: LinkOwnerAway?, for user: HubUser) throws {
        let away = requested.map { WorkspaceRepository.OwnerAway(until: $0.until, note: $0.note) }
        if let away {
            guard away.isActive(), away.note.count <= 2_000 else {
                throw LinkError("Choose a future end time and a note of at most 2,000 characters.")
            }
        }
        let previous = try access.isPersonal ? repository.loadOwnerAway() : repository.loadOwnerAway(forUser: user.id)
        guard previous != away else { return }
        if access.isPersonal { try repository.saveOwnerAway(away) }
        else { try repository.saveOwnerAway(away, forUser: user.id) }
        let notice = away?.notice ?? "Your person is back."
        for agent in try repository.loadAgents() where agent.archivedAt == nil && access.owner(ofBot: agent.id) == user.id {
            if !access.isPersonal { try repository.saveOwnerAway(away, forAgent: agent.id) }
            try repository.appendNotice(notice, toAgent: agent.id)
        }
        checkForChanges()
    }

    private func expireOwnerAway() {
        guard !access.isPersonal, Date() >= nextAwayExpiryCheck else { return }
        nextAwayExpiryCheck = Date().addingTimeInterval(5)
        for user in access.users {
            if let away = try? repository.loadOwnerAway(forUser: user.id), !away.isActive() {
                try? setOwnerAway(nil, for: user)
            }
        }
    }

    public func checkForChanges() {
        expireOwnerAway()
        guard let agents = try? repository.loadAgents(), let conversations = try? repository.loadConversations() else { return }
        let owned = owned(conversations, among: agents)
        let transcripts = transcripts, effectsChanged = effectsChanged
        apply(agents: agents, conversations: conversations, reads: owned.map { conversation, owner in
            (conversation, owner, Self.read(conversation, from: repository, transcript: transcripts[conversation.id],
                                            effectsChanged: effectsChanged[conversation.id]))
        })
    }

    /// The same check for the loops, which read the files off the main actor. A check made
    /// meanwhile wins; this one is left to the next pass.
    public func checkForChangesInBackground() async {
        expireOwnerAway()
        let repository = repository, checks = checks
        guard let (agents, conversations) = try? await Task.detached(priority: .utility, operation: {
            (try repository.loadAgents(), try repository.loadConversations())
        }).value, checks == self.checks else { return }
        let owned = owned(conversations, among: agents)
        let transcripts = transcripts, effectsChanged = effectsChanged
        let reads = await Task.detached(priority: .utility) {
            owned.map { conversation, owner in
                (conversation, owner, Self.read(conversation, from: repository, transcript: transcripts[conversation.id],
                                                effectsChanged: effectsChanged[conversation.id]))
            }
        }.value
        guard checks == self.checks else { return }
        // A send can publish a newer transcript while this read is off the main actor.
        // Discard only that stale result so sustained traffic never starves the other chats.
        let current = reads.filter { conversation, _, _ in
            let before = transcripts[conversation.id], after = self.transcripts[conversation.id]
            return before?.size == after?.size && before?.modified == after?.modified
        }
        apply(agents: agents, conversations: conversations, reads: current)
    }

    private func owned(_ conversations: [BotConversation], among agents: [AgentRecord]) -> [(BotConversation, UUID)] {
        conversations.compactMap { conversation in
            person(of: conversation, among: agents, conversations: conversations).map { (conversation, $0) }
        }
    }

    /// What a check reads of one conversation. Messages are read only when their file changed
    /// since the last check, and attachments only when a reaction came with them.
    private struct ConversationRead: Sendable {
        var background: ConversationBackground
        var effects: Date?
        var effectWaiting = false
        var transcript: (size: Int, modified: Date)?
        var messages: [ChatMessage]?
        var cursor: LinkReactionCursor?
        var replacedHistory = false
        var attachments: [UUID: ConversationAttachment]?
    }

    nonisolated private static func read(
        _ conversation: BotConversation, from repository: WorkspaceRepository,
        transcript known: (size: Int, modified: Date, count: Int, delivered: Int, reactions: LinkReactionCursor)?, effectsChanged: Date?
    ) -> ConversationRead {
        let directory = repository.conversationDirectory(id: conversation.id)
        var read = ConversationRead(background: (try? repository.loadBackground(conversationID: conversation.id)) ?? ConversationBackground())
        read.effects = (try? directory.appendingPathComponent("effects.json")
            .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let effects = read.effects, effects != effectsChanged {
            read.effectWaiting = (try? repository.hasPendingEffect(conversationID: conversation.id)) == true
        }
        let url = directory.appendingPathComponent("messages.json")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date else { return read }
        read.transcript = (size, modified)
        if let known, known.size == size, known.modified == modified { return read }
        guard let messages = try? repository.loadMessages(conversationID: conversation.id) else { return read }
        read.messages = messages
        let latestReaction = reactionCursor(in: messages)
        read.cursor = latestReaction
        if let known {
            read.replacedHistory = !continues(known.reactions, through: latestReaction, in: messages)
        }
        if let known, latestReaction.sequence > known.reactions.sequence, let files = try? repository.loadAttachments(conversationID: conversation.id) {
            read.attachments = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return read
    }

    private func applyConversationReads(_ reads: [(BotConversation, UUID, ConversationRead)])
        -> (bots: Set<UUID>, groups: Set<UUID>, woken: Set<UUID>) {
        var regrouped: Set<UUID> = [], woken: Set<UUID> = []
        for (conversation, owner, _) in reads where conversation.kind == .group && conversation.guest == nil {
            let listing = GroupListing(conversation)
            let known = groupListings[conversation.id]
            if known != nil, known != listing { regrouped.insert(owner) }
            if conversation.keptOn == nil, known?.deadline != listing.deadline || known?.warning != listing.warning {
                nextGroupCheck = .distantPast
            }
            groupListings[conversation.id] = listing
        }
        var relistBots: Set<UUID> = []
        for (conversation, owner, read) in reads {
            if let known = backgrounds[conversation.id], known != read.background {
                onChange?(owner, .backgroundChanged(conversationID: conversation.id, background: self.background(of: conversation.id)))
                onBackgroundChanged?(conversation.id)
            }
            backgrounds[conversation.id] = read.background
            // A device that shows the conversation takes the effect waiting there.
            if let effects = read.effects, effects != effectsChanged[conversation.id] {
                effectsChanged[conversation.id] = effects
                if read.effectWaiting {
                    onChange?(owner, .effectWaiting(conversationID: conversation.id))
                }
            }
            guard let (size, modified) = read.transcript else { continue }
            if let known = transcripts[conversation.id], known.size == size, known.modified == modified { continue }
            guard let messages = read.messages else { continue }
            guard let latestReaction = read.cursor else { continue }
            let known = transcripts[conversation.id]
            // As in Noodle: a bot's message in a group wakes its other bots, whether the Hub runs it or a device does.
            if let known, conversation.kind == .group, conversation.guest == nil, messages.count > known.count {
                for message in messages[known.count...] {
                    // What a copy started with was said before; it wakes nobody.
                    guard message.imported != true, case .agent(let author) = message.author else { continue }
                    for member in conversation.participantIDs where member != author { woken.insert(member) }
                }
            }
            // A noodlet a bot shares may be new to its owner's Library.
            let shared = known.map { messages.dropFirst($0.count).flatMap { $0.attachmentIDs ?? [] } } ?? []
            if !shared.isEmpty, let files = try? attachments(in: conversation.id), shared.contains(where: { files[$0]?.companion?.isNoodlet == true }) {
                onChange?(owner, .noodletsChanged)
            }
            // A bot taking the person's message changes no count, but devices still show it delivered.
            let delivered = messages.filter { $0.author == .user && $0.delivery == .delivered }.count
            transcripts[conversation.id] = (size, modified, messages.count, delivered, latestReaction)
            // An early list may still have advertised the cursor from before a restore.
            if waitingForCursor.remove(conversation.id) != nil || read.replacedHistory {
                if conversation.kind == .group { regrouped.insert(owner) } else { relistBots.insert(owner) }
            }
            if known.map({ $0.count != messages.count || $0.delivered != delivered }) ?? true {
                onChange?(owner, .conversationChanged(conversationID: conversation.id, count: messages.count))
                if conversation.guest != nil, let bot = conversation.participantIDs.first, let host = access.host(ofBot: bot) {
                    onHostChange?(host, .conversationChanged(conversationID: conversation.id, count: messages.count))
                }
            }
            // Reactions change messages already sent, which a device reading on from its count would miss.
            if let known, latestReaction.sequence > known.reactions.sequence, let files = read.attachments {
                let host = conversation.guest == nil ? nil : conversation.participantIDs.first.flatMap(access.host(ofBot:))
                for message in messages where (message.reactionChanges ?? []).contains(where: { $0.sequence > known.reactions.sequence }) {
                    onChange?(owner, .messageChanged(linkMessage(message, files: files)))
                    // The Mac hosting the bot passes the person's reactions on to it.
                    if let host { onHostChange?(host, .messageChanged(linkMessage(message, files: files))) }
                }
            }
        }
        return (relistBots, regrouped, woken)
    }

    /// Whether every conversation was checked once, so one seen for the first time after is new, not there before.
    private(set) var hasChecked = false

    private func apply(agents: [AgentRecord], conversations: [BotConversation], reads: [(BotConversation, UUID, ConversationRead)]) {
        checks += 1
        if Date() >= nextToolExpiryCheck {
            nextToolExpiryCheck = Date().addingTimeInterval(5)
            reconcileToolRequests(agents)
        }
        let changes = applyConversationReads(reads)
        var restated = changes.bots, availabilityChanged: Set<UUID> = []
        for agent in agents {
            guard let owner = access.owner(ofBot: agent.id) else { continue }
            let phase = self.phase(of: agent)
            if let known = phases[agent.id], known != phase, let link = LinkBotPhase(rawValue: phase.rawValue) {
                // Whether it is working reaches the people it is shared with too; the status it sets does not.
                let guests = conversations.filter { $0.participantIDs == [agent.id] }.compactMap(\.guest?.id)
                for person in [owner] + guests { onChange?(person, .botPhase(botID: agent.id, phase: link)) }
            }
            if phases[agent.id] == .working, phase != .working, nextGroupCheck != nil { nextGroupCheck = .distantPast }
            phases[agent.id] = phase
            // A bot sets its status through Messenger; devices list the bots again to see it.
            if let known = statuses[agent.id], known != (agent.status, agent.statusSetAt) { restated.insert(owner) }
            statuses[agent.id] = (agent.status, agent.statusSetAt)
            // Devices list the bots again to see why one paused, or that it no longer is; its guests too.
            // Its detail may say "in 5 hours", which changes by itself.
            var pause = self.pause(of: agent)
            pause?.detail = nil
            if let known = pauses[agent.id], known != pause {
                restated.insert(owner)
                restated.formUnion(conversations.filter { $0.participantIDs == [agent.id] }.compactMap(\.guest?.id))
            }
            pauses[agent.id] = .some(pause)
            // A group's devices show whether a member a device runs can answer.
            if access.host(ofBot: agent.id) != nil {
                let available = unavailability(of: agent.id) == nil
                if let known = hostedAvailability[agent.id], known != available,
                   conversations.contains(where: { $0.kind == .group && $0.participantIDs.contains(agent.id) }) {
                    availabilityChanged.insert(owner)
                }
                hostedAvailability[agent.id] = available
            }
        }
        if let nextGroupCheck, Date() >= nextGroupCheck, running || watching {
            checkGroupArchives(agents: agents, conversations: conversations)
        }
        restated.forEach { onChange?($0, .botsChanged) }
        changes.groups.union(availabilityChanged).forEach { onChange?($0, .groupsChanged) }
        wake(changes.woken, among: agents)
        noteUnavailable(among: agents)
        noteLocations(among: agents)
        hasChecked = true
    }

    private var runsGroupClock: Bool { !access.isPersonal || schedulesPersonalGroups }

    private func checkGroupArchivesOnStart() {
        guard runsGroupClock, let agents = try? repository.loadAgents(),
              let conversations = try? repository.loadConversations() else { return }
        checkGroupArchives(agents: agents, conversations: conversations)
    }

    /// Use the same wall-clock check on startup, after sleep and as a participant finishes work.
    /// The personal Mac runs its own check. A device's copy never runs a second clock.
    private func checkGroupArchives(agents: [AgentRecord], conversations: [BotConversation]) {
        guard runsGroupClock, Date() >= retryGroupCheckAfter else { return }
        do {
            let result = try repository.checkGroupArchives(keeps: { $0.guest == nil && $0.keptOn == nil }, isWorking: { group in
                agents.contains { group.participantIDs.contains($0.id) && self.phase(of: $0) == .working }
            })
            nextGroupCheck = result.nextCheck
            guard !result.changedGroupIDs.isEmpty else { return }
            let saved = try repository.loadConversations()
            checks += 1
            var owners: Set<UUID> = [], warned: Set<UUID> = [], restart: Set<UUID> = []
            for group in saved where result.changedGroupIDs.contains(group.id) {
                groupListings[group.id] = GroupListing(group)
                if let owner = owner(of: group, among: agents, conversations: saved) { owners.insert(owner) }
                if group.archivedAt == nil {
                    warned.formUnion(group.participantIDs)
                } else if let before = conversations.first(where: { $0.id == group.id }) {
                    restart.formUnion(BotConversation.botsWithChangedFolders(from: before, to: group))
                }
            }
            owners.forEach { onChange?($0, .groupsChanged) }
            onBotsEdited?()
            if access.isPersonal {
                let participants = agents.filter { warned.contains($0.id) && $0.archivedAt == nil && access.runsHere($0.id) }
                if !participants.isEmpty { runtime.notify(participants, repository: repository) }
            } else {
                wake(warned, among: agents)
            }
            try restartBots(restart)
        } catch {
            retryGroupCheckAfter = Date().addingTimeInterval(60)
            nextGroupCheck = retryGroupCheckAfter
        }
    }

    /// Wakes the bots the Hub runs among `ids`, for a message in a group of theirs. On the owner's own Mac, Noodle does.
    private func wake(_ ids: Set<UUID>, among agents: [AgentRecord]) {
        guard !ids.isEmpty, !access.isPersonal, running || watching else { return }
        let reached = agents.filter { agent in
            guard ids.contains(agent.id), access.host(ofBot: agent.id) == nil, agent.archivedAt == nil,
                  let owner = access.owner(ofBot: agent.id).flatMap({ id in access.users.first { $0.id == id } }) else { return false }
            return lendsBot(agent, to: owner)
        }
        if !reached.isEmpty { runtime.notify(reached, repository: repository) }
    }

    /// What this Hub is called, which its bots read as where they run. Its link service keeps it.
    public var placeName = "" {
        didSet { if placeName != oldValue, let agents = try? repository.loadAgents() { noteLocations(among: agents) } }
    }
    private lazy var locations: AgentLocations? = repository.loadAgentLocations()

    /// Keeps where each bot here runs where Messenger lists a group's members: the Hub's own on the Hub, and those a
    /// device runs on that device, by its name. On the owner's own Mac, Noodle keeps it.
    private func noteLocations(among agents: [AgentRecord]) {
        guard !access.isPersonal, !placeName.isEmpty else { return }
        let elsewhere = Dictionary(agents.compactMap { agent in
            access.host(ofBot: agent.id).map { host in (agent.id, access.devices.first { $0.id == host }?.name ?? "another device") }
        }) { first, _ in first }
        let now = AgentLocations(here: placeName, elsewhere: elsewhere)
        guard now != locations else { return }
        locations = now
        try? repository.saveAgentLocations(now)
    }

    /// Keeps which bots cannot answer for now where Messenger lists a group's members, so the bots here know.
    private func noteUnavailable(among agents: [AgentRecord]) {
        guard !access.isPersonal else { return }
        let now = Dictionary(agents.compactMap { agent in unavailability(of: agent.id).map { (agent.id, $0) } }) { first, _ in first }
        guard now != unavailable else { return }
        unavailable = now
        try? repository.saveUnavailableAgents(now)
    }

    /// The chat effect waiting in one of the user's conversations, taken by the device that shows it, so it plays once.
    public func takeEffect(in conversationID: UUID, for user: HubUser) throws -> LinkEffect? {
        _ = try ownedConversation(conversationID, by: user)
        return try repository.takePendingEffect(conversationID: conversationID).map { LinkEffect(id: $0.id, kind: $0.kind) }
    }

    /// Adds or removes the owner's reaction to a message in one of their bots' conversations.
    public func react(_ change: LinkReactionChange, for user: HubUser) throws -> LinkMessage {
        _ = try ownedConversation(change.conversationID, by: user)
        return try applyReaction(change, author: .user)
    }

    private func applyReaction(_ change: LinkReactionChange, author: MessageAuthor) throws -> LinkMessage {
        let message: ChatMessage
        do {
            message = try repository.setReaction(conversationID: change.conversationID, messageID: change.messageID,
                                                 author: author, emoji: change.emoji, present: change.present, part: change.part)
        } catch WorkspaceError.invalidReaction {
            throw LinkError("Reactions are a single emoji.")
        } catch WorkspaceError.invalidReactionPart {
            throw LinkError(WorkspaceError.invalidReactionPart.localizedDescription)
        } catch WorkspaceError.missingMessage(_) {
            throw LinkError("There is no such message.")
        }
        checkForChanges()
        return linkMessage(message, files: try attachments(in: change.conversationID))
    }

    /// Moves how far the owner has read a conversation on, never back, and tells their devices.
    public func markRead(_ mark: LinkReadMark, for user: HubUser) throws {
        _ = try ownedConversation(mark.conversationID, by: user)
        guard let upTo = try repository.loadMessages(conversationID: mark.conversationID)
            .first(where: { $0.id == mark.messageID })?.createdAt else {
            throw LinkError("There is no such message.")
        }
        guard readMarks[mark.conversationID].map({ $0 < upTo }) ?? true else { return }
        readMarks[mark.conversationID] = upTo
        try saveReadMarks()
        onChange?(user.id, .readChanged(conversationID: mark.conversationID, upTo: upTo))
        onRead?(mark.conversationID, upTo)
    }

    /// How many of the bot's replies its owner has not read.
    public func unread(in conversationID: UUID) throws -> Int {
        unread(in: conversationID, among: try repository.loadMessages(conversationID: conversationID))
    }

    /// The same among the conversation's messages, for an app that read them already.
    public func unread(in conversationID: UUID, among messages: [ChatMessage]) -> Int {
        let mark = readMarks[conversationID] ?? .distantPast
        return messages.filter { if case .agent = $0.author { $0.createdAt > mark } else { false } }.count
    }

    private func saveReadMarks() throws {
        try FileManager.default.createDirectory(at: readMarksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(JSONEncoder().encode(readMarks), to: readMarksURL)
    }

    /// When its owner pinned it; nil for what is not pinned.
    public func pinnedAt(_ id: UUID) -> Date? { pins[id] }

    /// Pins or unpins one of the user's conversations, or one of the noodlets, computers and browsers `library` says
    /// are theirs, and tells their devices. Pinning again keeps its place.
    public func setPinned(_ pinned: Bool, _ id: UUID, library: Set<UUID> = [], for user: HubUser, pinKey: UUID? = nil) throws {
        if !library.contains(id) { _ = try ownedConversation(id, by: user) }
        let key = pinsURL == nil ? id : (pinKey ?? id)
        guard (pins[key] != nil) != pinned else { return }
        guard pinsURL != nil else {
            var ids = try repository.loadPinnedConversationIDs().filter { $0 != id }
            if pinned { ids.append(id) }
            try repository.savePinnedConversationIDs(ids)
            pinsChanged(for: user)
            onPinsEdited?()
            return
        }
        pins[key] = pinned ? Date() : nil
        try savePins()
        onChange?(user.id, .pinChanged(conversationID: id, pinnedAt: pins[key]))
    }

    /// Puts the user's pins in this order and tells their devices each one that moved.
    public func arrangePins(_ order: [UUID], library: Set<UUID> = [], for user: HubUser, pinKeys: [UUID: UUID] = [:]) throws {
        let visible = order.filter { library.contains($0) || keeps(conversation: $0, for: user) }
        let owned = visible.map { pinKeys[$0] ?? $0 }.filter { pins[$0] != nil }
        guard pinsURL != nil else {
            try repository.savePinnedConversationIDs(PinOrder.arranged(try repository.loadPinnedConversationIDs(), as: owned))
            pinsChanged(for: user)
            onPinsEdited?()
            return
        }
        let before = pins
        pins.merge(PinOrder.dates(pins.filter { owned.contains($0.key) }, as: owned)) { $1 }
        try savePins()
        for id in visible {
            let key = pinKeys[id] ?? id
            if before[key] != pins[key] { onChange?(user.id, .pinChanged(conversationID: id, pinnedAt: pins[key])) }
        }
    }

    /// Noodle's own pins changed: tells the user's devices each pin that came, went or moved.
    public func pinsChanged(for user: HubUser) {
        let before = pins
        pins = loadPins()
        for id in Set(before.keys).union(pins.keys) where before[id] != pins[id] {
            onChange?(user.id, .pinChanged(conversationID: id, pinnedAt: pins[id]))
        }
    }

    private func loadPins() -> [UUID: Date] {
        guard let pinsURL else {
            // Their order, as the dates devices sort pins by.
            let ids = (try? repository.loadPinnedConversationIDs()) ?? []
            return Dictionary(ids.enumerated().map { ($1, Date(timeIntervalSinceReferenceDate: Double($0))) }) { first, _ in first }
        }
        return (try? JSONDecoder().decode([UUID: Date].self, from: Data(contentsOf: pinsURL))) ?? [:]
    }

    private func savePins() throws {
        guard let pinsURL else { return }
        try FileManager.default.createDirectory(at: pinsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(JSONEncoder().encode(pins), to: pinsURL)
    }

    /// Sets how one of the user's groups notifies them, `default` keeping their level for all groups, and tells
    /// their devices. Their bots' own conversations always notify.
    public func setNotifications(_ level: LinkNotifications, conversation id: UUID, for user: HubUser) throws {
        _ = try ownedGroup(id, by: user)
        let kept: LinkNotifications?
        switch level {
        case .all, .mentions, .muted: kept = level
        case .default: kept = nil
        default: throw LinkError("This Hub doesn’t know that notification level.")
        }
        guard notifications[id] != kept else { return }
        guard notificationsURL != nil else {
            var settings = try repository.loadGroupNotifications()
            settings.levels[id] = kept?.rawValue
            try repository.saveGroupNotifications(settings)
            notificationsChanged(for: user)
            onNotificationsEdited?()
            return
        }
        notifications[id] = kept
        try saveNotifications()
        onChange?(user.id, .notificationsChanged(conversationID: id, notifications: kept ?? .default))
    }

    /// Sets how the user's groups that keep the default notify them, and tells their devices.
    public func setGroupNotifications(_ level: LinkNotifications, for user: HubUser) throws {
        guard notificationsURL != nil else {
            guard level == .all || level == .mentions else { throw LinkError("Choose All Messages or Mentions Only.") }
            var settings = try repository.loadGroupNotifications()
            guard settings.inGroups != level.rawValue else { return }
            settings.inGroups = level.rawValue
            try repository.saveGroupNotifications(settings)
            notificationsChanged(for: user)
            onNotificationsEdited?()
            return
        }
        let before = groupNotifications(for: user)
        try access.setGroupNotifications(level, for: user)
        guard groupNotifications(for: user) != before else { return }
        onChange?(user.id, .groupNotificationsChanged(notifications: level))
    }

    /// How the user's groups that keep the default notify them: on This Mac as a Hub, as Noodle keeps it.
    public func groupNotifications(for user: HubUser) -> LinkNotifications {
        guard notificationsURL != nil else { return personalGroupNotifications }
        return access.users.first { $0.id == user.id }?.groupNotifications ?? .all
    }

    /// How a conversation notifies its owner: a group as they set it, or else as they set all groups. A bot's own conversation notifies every reply.
    public func notifications(of conversation: BotConversation, for user: HubUser) -> LinkNotifications {
        guard conversation.kind == .group else { return .all }
        return LinkNotifications.effective(notifications[conversation.id], inGroups: groupNotifications(for: user))
    }

    /// Whether a group's replies notify none of its owner's devices.
    public func isMuted(_ conversationID: UUID) -> Bool { notifications[conversationID] == .muted }

    /// How many of the bots' replies its owner has not read that notify them: every one, those naming them in Mentions
    /// only, none muted. What a device away hears of.
    public func notifyingUnread(in conversationID: UUID, for userID: UUID) throws -> Int {
        try notifyingReplies(in: conversationID, for: userID).count
    }

    /// Those replies, oldest first, and with `before` only those written by then.
    func notifyingReplies(in conversationID: UUID, for userID: UUID, before: Date = .distantFuture) throws -> [UUID] {
        let mark = readMarks[conversationID] ?? .distantPast
        var level = LinkNotifications.all, name = ""
        if let user = access.users.first(where: { $0.id == userID }),
           let conversation = try repository.loadConversations().first(where: { $0.id == conversationID }) {
            level = notifications(of: conversation, for: user)
            name = mentionName(of: user)
        }
        return try repository.loadMessages(conversationID: conversationID).filter {
            if case .agent = $0.author { $0.createdAt > mark && $0.createdAt < before && (level == .all || level.notifies($0.body, name: name)) } else { false }
        }.map(\.id)
    }

    /// Runs once for each time a bot here stops until someone signs in to its login.
    var onSignInRequired: ((UUID) -> Void)? {
        get { runtime.onSignInRequired }
        set { runtime.onSignInRequired = newValue }
    }

    /// The bot's conversation with its owner.
    func ownConversation(ofBot id: UUID) -> UUID? {
        try? repository.loadConversations().first { $0.kind == .direct && $0.guest == nil && $0.participantIDs == [id] }?.id
    }

    /// Every conversation devices see, with whom it is.
    func conversationsByPerson() -> [(UUID, UUID)] {
        guard let agents = try? repository.loadAgents(), let conversations = try? repository.loadConversations() else { return [] }
        return owned(conversations, among: agents).map { ($0.0.id, $0.1) }
    }

    /// The name that mentions the user: as the Hub lists them, or on This Mac as a Hub the Mac account's full name.
    public func mentionName(of user: HubUser) -> String {
        access.isPersonal ? NSFullUserName() : user.name
    }

    /// Noodle's own group levels changed: tells the user's devices each group whose level changed, and the level for all groups.
    public func notificationsChanged(for user: HubUser) {
        let before = notifications, beforeInGroups = personalGroupNotifications
        notifications = loadNotifications()
        personalGroupNotifications = loadPersonalGroupNotifications()
        for id in Set(before.keys).union(notifications.keys) where before[id] != notifications[id] {
            onChange?(user.id, .notificationsChanged(conversationID: id, notifications: notifications[id] ?? .default))
        }
        if notificationsURL == nil, personalGroupNotifications != beforeInGroups {
            onChange?(user.id, .groupNotificationsChanged(notifications: personalGroupNotifications))
        }
    }

    private func loadNotifications() -> [UUID: LinkNotifications] {
        guard let notificationsURL else {
            let levels = (try? repository.loadGroupNotifications().levels) ?? [:]
            return levels.mapValues(LinkNotifications.init(rawValue:))
        }
        return (try? JSONDecoder().decode([UUID: LinkNotifications].self, from: Data(contentsOf: notificationsURL))) ?? [:]
    }

    private func loadPersonalGroupNotifications() -> LinkNotifications {
        guard notificationsURL == nil, let settings = try? repository.loadGroupNotifications() else { return .all }
        return settings.inGroups == LinkNotifications.mentions.rawValue ? .mentions : .all
    }

    private func saveNotifications() throws {
        guard let notificationsURL else { return }
        try FileManager.default.createDirectory(at: notificationsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(JSONEncoder().encode(notifications), to: notificationsURL)
    }

    /// Drops how far deleted conversations were read, whether they were pinned and how they notified.
    private func forgetMarks(of conversations: [UUID]) {
        if conversations.contains(where: { readMarks[$0] != nil }) {
            conversations.forEach { readMarks[$0] = nil }
            try? saveReadMarks()
        }
        // Noodle drops its own pins and mutes of conversations that are gone.
        if pinsURL != nil, conversations.contains(where: { pins[$0] != nil }) {
            conversations.forEach { pins[$0] = nil }
            try? savePins()
        }
        if notificationsURL != nil, conversations.contains(where: { notifications[$0] != nil }) {
            conversations.forEach { notifications[$0] = nil }
            try? saveNotifications()
        }
    }

    /// Deletes a bot, and any group left without bots. Returns whether it was in a group.
    private func remove(_ agent: AgentRecord) throws -> Bool {
        try? imageGeneration?.assign(false, to: agent.id)
        let joined = (try? repository.loadConversations().filter { $0.participantIDs.contains(agent.id) }) ?? []
        let conversations = joined.filter { $0.kind == .direct || $0.participantIDs == [agent.id] }.map(\.id)
        defer {
            for conversation in joined {
                guard let guest = conversation.guest?.id else { continue }
                onClosed?(conversation.id, guest)
                onChange?(guest, .botsChanged)
            }
        }
        if running { runtime.stop(agentID: agent.id, revokeAccess: false) }
        try repository.deleteAgent(agent)
        // Nobody would see a group without bots again.
        for group in joined where group.kind == .group && group.participantIDs == [agent.id] {
            try? repository.deleteConversation(id: group.id)
        }
        if running {
            runtime.stop(agentID: agent.id)
            try? messenger.start(agents: try repository.loadAgents())
        }
        if toolBroker != nil { try? startTools() }
        connections.forget(bot: agent.id)
        computers?.forget(bot: agent.id)
        browsers?.forget(bot: agent.id)
        if running { startApplets() }
        access.setOwner(nil, ofBot: agent.id)
        if access.host(ofBot: agent.id) != nil {
            access.setHost(nil, ofBot: agent.id)
            hostedPhases[agent.id] = nil
            runtime.remoteAgentIDs.remove(agent.id)
        }
        forgetMarks(of: conversations)
        return joined.contains { $0.kind == .group }
    }

    /// The bot's owner's plan's fallback list, nil where the plan has none or the bot has no owner.
    private func planFallback(for agent: AgentRecord) -> [HarnessFallbackTarget]? {
        guard !access.isPersonal, let owner = access.owner(ofBot: agent.id),
              let user = access.users.first(where: { $0.id == owner }),
              let list = access.plans.first(where: { $0.id == user.plan })?.fallback else { return nil }
        return list.map { HarnessFallbackTarget(provider: $0.provider, profile: $0.profile) }
    }

    /// Whether the bot's owner's plan lends `target`, with the model the bot would run on it there: its own on its
    /// own harness, the harness's default on another.
    private func lendsFallback(_ target: HarnessFallbackTarget, to agent: AgentRecord) -> Bool {
        guard !access.isPersonal else { return true }
        guard let owner = access.owner(ofBot: agent.id), let user = access.users.first(where: { $0.id == owner }) else { return false }
        let model = agent.harnessIdentifier == target.provider.rawValue ? agent.modelIdentifier : nil
        return access.lends(HubHarness(provider: target.provider, profile: target.profile), model: model, to: user)
    }

    private static let noHarness = LinkError("Your plan has no harness, so bots can’t run on this Hub for you.")

    /// The bots here that their owner's plan lends what they run on, read once, to tell which ones other plans would stop.
    public func lentBots() -> HubLentBots {
        guard !access.isPersonal else { return HubLentBots() }
        let owners = Dictionary(access.users.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var lent = HubLentBots()
        for agent in (try? repository.loadAgents()) ?? [] where agent.archivedAt == nil && access.host(ofBot: agent.id) == nil {
            guard let owner = access.owner(ofBot: agent.id).flatMap({ owners[$0] }),
                  let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) else { continue }
            // Nil is the harness's own login; one that cannot be read is lent by nobody.
            let profile: UUID?
            do { profile = try repository.loadAgentHarnessProfile(agent) } catch { continue }
            let harness = HubHarness(provider: provider, profile: profile)
            if access.lends(harness, model: agent.modelIdentifier, to: owner) { lent.add(agent, on: harness, of: owner.id) }
        }
        return lent
    }

    /// Whether the user's plan lends the harness and model the bot runs on.
    private func lendsBot(_ agent: AgentRecord, to user: HubUser) -> Bool {
        guard !access.isPersonal else { return true }
        guard let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) else { return false }
        let profile: UUID?
        do { profile = try repository.loadAgentHarnessProfile(agent) } catch { return false }
        return access.lends(HubHarness(provider: provider, profile: profile), model: agent.modelIdentifier, to: user)
    }

    /// The bots here whose owner's plan still lends their harness but no longer their model, by name.
    public func unlentModels() -> [HubUnlentModel] {
        ((try? repository.loadAgents()) ?? []).compactMap(unlentModel).sorted {
            $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Nil when the bot's model is lent, or a model change would not make it answer: it runs on a device,
    /// on a harness the plan does not lend, or on the harness default.
    public func unlentModel(of agent: AgentRecord) -> HubUnlentModel? {
        guard !access.isPersonal, !isHidden(agent.id), access.host(ofBot: agent.id) == nil, let model = agent.modelIdentifier,
              let owner = access.owner(ofBot: agent.id).flatMap({ id in access.users.first { $0.id == id } }),
              let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) else { return nil }
        let profile: UUID?
        do { profile = try repository.loadAgentHarnessProfile(agent) } catch { return nil }
        let harness = HubHarness(provider: provider, profile: profile)
        guard access.lends(harness, to: owner), !access.lends(harness, model: model, to: owner),
              let lent = access.models(on: harness, for: owner) else { return nil }
        return HubUnlentModel(id: agent.id, name: agent.displayName, owner: owner.id, plan: owner.plan,
                              harness: harness, model: model, lent: lent.sorted())
    }

    /// The bots this Hub runs, leaving out those a Mac hosts, which keep only their conversations here.
    public func botsRunHere() throws -> [AgentRecord] {
        try repository.loadAgents().filter { access.host(ofBot: $0.id) == nil }
    }

    /// Moves a bot here to a model its owner's plan lends, as its owner would in Edit Bot.
    public func changeModel(of id: UUID, to model: String) throws {
        let (agent, _) = try ownedHere(id)
        guard let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) else {
            throw LinkError("This bot’s model can’t be changed here.")
        }
        let harness = HubHarness(provider: provider, profile: try repository.loadAgentHarnessProfile(agent))
        try changeHarness(of: id, to: harness, model: model, reasoningEffort: agent.reasoningEffort)
    }

    /// Moves a bot here to a harness, login and model its owner's plan lends, as its owner would in Edit Bot;
    /// a nil model is the harness default.
    public func changeHarness(of id: UUID, to harness: HubHarness, model: String?, reasoningEffort: String?) throws {
        let (agent, owner) = try ownedHere(id)
        guard access.lends(harness, model: model, to: owner) else {
            throw LinkError("\(owner.name)’s plan does not lend \(model ?? "the default model") on \(harness.provider.displayName).")
        }
        let updated = try repository.updateAgent(
            agent, displayName: agent.displayName, harnessIdentifier: harness.provider.rawValue, modelIdentifier: model,
            reasoningEffort: reasoningEffort, publicDescription: agent.publicDescription,
            avatarSymbolName: agent.avatarSymbolName, avatarColorIndex: agent.avatarColorIndex, avatarImageData: agent.avatarImageData,
            harnessProfile: .some(harness.profile))
        // A voice belongs to its harness; on another, the Hub picks one for its name.
        if agent.harnessIdentifier != harness.provider.rawValue {
            try repository.updateAgentVoice(updated, voice: harness.provider.validVoice(try repository.loadAgentVoice(agent)))
        }
        if running || watching { runtime.restart(agent: updated, repository: repository) }
        onChange?(owner.id, .botsChanged)
        tellGuests(of: id)
        onBotsEdited?()
    }

    /// A bot this Hub runs, with the person it belongs to.
    private func ownedHere(_ id: UUID) throws -> (AgentRecord, HubUser) {
        guard let agent = try repository.loadAgents().first(where: { $0.id == id }), access.host(ofBot: id) == nil,
              let owner = access.owner(ofBot: id).flatMap({ id in access.users.first { $0.id == id } }) else {
            throw LinkError("This bot’s harness can’t be changed here.")
        }
        return (agent, owner)
    }

    /// Reads the user's current plan, not the one they were on when `user` was read.
    private func lends(_ harness: HubHarness, to user: HubUser) -> Bool { access.lends(harness, to: user) }

    private func lent(_ draft: LinkBotDraft, to user: HubUser, verb: String) throws -> HarnessProvider {
        guard let provider = HarnessProvider(rawValue: draft.provider) else {
            throw LinkError("This Noodle Hub does not know the harness \(draft.provider).")
        }
        let harness = HubHarness(provider: provider, profile: draft.profile)
        guard !access.lendsNoHarness(to: user) else { throw Self.noHarness }
        guard lends(harness, to: user) else {
            throw LinkError("Your plan \(verb) \(provider.displayName).")
        }
        if let model = draft.model, !access.lends(harness, model: model, to: user) {
            throw LinkError("Your plan \(verb) \(model) on \(provider.displayName).")
        }
        return provider
    }

    /// One of the user's bots that runs here, rather than on one of their devices.
    private func runHere(_ id: UUID, by user: HubUser) throws -> AgentRecord {
        let agent = try owned(id, by: user)
        guard access.host(ofBot: id) == nil else { throw LinkError("\(agent.displayName) runs on your Mac. Change it there.") }
        return agent
    }

    private func owned(_ id: UUID, by user: HubUser) throws -> AgentRecord {
        guard access.owner(ofBot: id) == user.id, !isHidden(id), isShared(id),
              let agent = try repository.loadAgents().first(where: { $0.id == id }) else {
            throw LinkError("There is no such bot.")
        }
        return agent
    }

    /// The browser tab, computer or noodlet a link in the user's conversation names, and the bot
    /// that posted it. Only a link one of the conversation's bots posted counts, and a noodlet only
    /// if it came from that bot's folder. Anything else opens nothing.
    public func companionLink(_ attachmentID: UUID, in conversationID: UUID, for user: HubUser) async throws -> (link: CompanionLink, bot: UUID) {
        let bots = try ownedConversation(conversationID, by: user).bots
        let poster = try repository.loadMessages(conversationID: conversationID)
            .first { ($0.attachmentIDs ?? []).contains(attachmentID) }
            .flatMap { message in bots.first { message.author == .agent($0.id) } }
        guard let link = try attachments(in: conversationID)[attachmentID]?.companion, let bot = poster else {
            throw LinkError("That is not something this bot shared.")
        }
        if case .noodlet(let noodlet) = link {
            // A noodlet is the bot's whose folder it came from; Applet says which folder, and asked
            // for the bot, checks that too.
            var info = AppletRequest(.info)
            info.noodletID = noodlet
            info.owner = bot.id.uuidString.lowercased()
            let workspace = repository.directory(for: bot).resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let source = try await noodletRunner().companion(info).sourcePath.map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.pathComponents
            }
            guard let source, source.count > workspace.count, Array(source.prefix(workspace.count)) == workspace else {
                throw LinkError("That noodlet is not this bot's.")
            }
        }
        return (link, bot.id)
    }

    /// The noodlets bots shared with the user posted in their conversations with them, by ID.
    func sharedNoodlets(with user: HubUser) -> [UUID: HubSharedNoodlet] {
        (try? currentSharedNoodlets(with: user)) ?? [:]
    }

    func currentSharedNoodlets(with user: HubUser) throws -> [UUID: HubSharedNoodlet] {
        let conversations = try repository.loadConversations()
        guard conversations.contains(where: { $0.guest?.id == user.id }) else { return [:] }
        let agents = try repository.loadAgents()
        var found: [UUID: HubSharedNoodlet] = [:]
        for conversation in conversations where conversation.guest?.id == user.id && isReadable(conversation, by: user, among: agents, conversations: conversations) {
            let links = try attachments(in: conversation.id).filter { $0.value.companion?.isNoodlet == true }
            guard !links.isEmpty else { continue }
            let messages = try repository.loadMessages(conversationID: conversation.id)
            for message in messages {
                guard case .agent(let bot) = message.author else { continue }
                for id in message.attachmentIDs ?? [] {
                    guard case .noodlet(let noodlet)? = links[id]?.companion else { continue }
                    found[noodlet] = HubSharedNoodlet(bot: bot, card: .card(conversationID: conversation.id, attachmentID: id))
                }
            }
        }
        return found
    }

    /// The latest picture of what a link points at, by the same rule as opening it: a noodlet's
    /// from Noodle Applet, anything else the one its card carries.
    public func picture(of attachmentID: UUID, in conversationID: UUID, for user: HubUser) async throws -> Data? {
        let (link, _) = try await companionLink(attachmentID, in: conversationID, for: user)
        guard case .noodlet(let noodlet) = link else { return try attachments(in: conversationID)[attachmentID].flatMap(repository.cardImage) }
        guard applets?.streamOnly != true else { return nil }
        var info = AppletRequest(.info)
        info.noodletID = noodlet
        info.includePreview = true
        let response = try await noodletRunner().companion(info)
        return response.mediaType == "image/png" ? response.data : nil
    }

    /// The title and preview of a live attachment, without opening it.
    public func card(of attachmentID: UUID, in conversationID: UUID, for user: HubUser) async throws -> LinkCardInfo? {
        let (link, _) = try await companionLink(attachmentID, in: conversationID, for: user)
        if case .noodlet(let noodlet) = link {
            // Asked for as the Hub, as its picture is: Noodle Applet keeps pictures from requests made for a bot.
            var info = AppletRequest(.info)
            info.noodletID = noodlet
            let live = applets?.streamOnly == true
            if !live { info.includePreview = true }
            let response = try await noodletRunner().companion(info)
            guard let title = response.title else { return nil }
            return LinkCardInfo(title: title, image: live ? nil : response.preview, symbol: "square.grid.2x2",
                                isGame: Gamepad.legacyIsGame(category: response.category, hasControls: response.controls != nil),
                                hasControls: response.controls != nil, previewRevision: live || response.preview == nil ? nil : response.previewRevision,
                                streamOnly: live ? true : nil)
        }
        guard let attachment = try attachments(in: conversationID)[attachmentID], let card = attachment.card else { return nil }
        return LinkCardInfo(title: card.title, detail: card.detail, image: repository.cardImage(of: attachment), symbol: card.symbol,
                            colour: card.colour, icon: card.icon, capturedAt: card.capturedAt)
    }

    func cardClip(_ attachmentID: UUID, in conversationID: UUID, revision: String, offset: Int,
                  for user: HubUser) async throws -> (Data, Int) {
        guard applets?.streamOnly != true, offset >= 0, !revision.isEmpty, revision.utf8.count <= 160,
              case (.noodlet(let id), _) = try await companionLink(attachmentID, in: conversationID, for: user) else {
            throw LinkError("That preview is unavailable.")
        }
        var info = AppletRequest(.info)
        info.noodletID = id
        info.includePreview = true
        info.previewRevision = revision
        info.offset = offset
        let response = try await noodletRunner().companion(info)
        guard response.mediaType == "video/mp4", response.previewRevision == revision,
              let data = response.data, !data.isEmpty, let total = response.byteCount,
              total > offset, data.count <= total - offset, canOpen(conversationID, for: user.id) else {
            throw LinkError("That preview is unavailable.")
        }
        return (data, total)
    }

    private func noodletRunner() throws -> any HubNoodletRunning {
        guard let applets else { throw LinkError("This Noodle Hub does not run noodlets.") }
        return applets
    }

    /// A conversation the user has and its bots: one bot's own, a group of theirs, or theirs with a bot shared with them.
    func keeps(conversation id: UUID, for user: HubUser) -> Bool { (try? ownedConversation(id, by: user)) != nil }

    private func ownedConversation(_ id: UUID, by user: HubUser) throws -> (conversation: BotConversation, bots: [AgentRecord]) {
        let agents = try repository.loadAgents()
        guard let conversation = try? repository.loadConversation(id: id),
              isReadable(conversation, by: user, among: agents) else {
            throw LinkError("There is no such conversation.")
        }
        return (conversation, conversation.participantIDs.compactMap { id in agents.first { $0.id == id } })
    }

    private func isReadable(_ conversation: BotConversation, by user: HubUser, among agents: [AgentRecord],
                            conversations: [BotConversation]? = nil) -> Bool {
        guard person(of: conversation, among: agents, conversations: conversations) == user.id else { return false }
        // An archived bot is its owner's alone until they bring it back.
        return conversation.guest == nil
            || !conversation.participantIDs.contains { id in agents.first { $0.id == id }?.archivedAt != nil }
    }

    /// Whether the user can open a conversation now, for what they opened of it earlier.
    public func canOpen(_ conversationID: UUID, for user: UUID) -> Bool {
        guard let user = access.users.first(where: { $0.id == user }) else { return false }
        return (try? ownedConversation(conversationID, by: user)) != nil
    }

    /// Whether a conversation is one of the user's groups, which may notify differently from their bots' own.
    public func isGroup(_ id: UUID, of user: UUID) -> Bool {
        guard let user = access.users.first(where: { $0.id == user }) else { return false }
        return (try? ownedGroup(id, by: user)) != nil
    }

    private func ownedGroup(_ id: UUID, by user: HubUser) throws -> BotConversation {
        guard let conversation = try? ownedConversation(id, by: user).conversation, conversation.kind == .group,
              conversation.guest == nil else {
            throw LinkError("There is no such group.")
        }
        return conversation
    }

    /// The user all of a conversation's bots belong to, when they are one user's and shown to devices. A loop over
    /// conversations passes them all, so what is shared is not read again for each.
    private func owner(of conversation: BotConversation, among agents: [AgentRecord], conversations: [BotConversation]? = nil) -> UUID? {
        let bots = conversation.participantIDs
        guard !bots.isEmpty, conversation.kind == .group || bots.count == 1,
              bots.allSatisfy({ id in !isHidden(id) && agents.contains { $0.id == id } }), !isKeptOff(conversation.id) else { return nil }
        guard !access.sharing.onlyChosen
                || access.sharing.shows(conversation, among: conversations ?? (try? repository.loadConversations()) ?? []) else { return nil }
        let owners = Set(bots.map(access.owner(ofBot:)))
        guard owners.count == 1, let owner = owners.first ?? nil else { return nil }
        return owner
    }

    /// Whom a conversation devices see is with: someone its bot is shared with, or the user its bots belong to.
    private func person(of conversation: BotConversation, among agents: [AgentRecord], conversations: [BotConversation]? = nil) -> UUID? {
        guard let owner = owner(of: conversation, among: agents, conversations: conversations) else { return nil }
        return conversation.guest?.id ?? owner
    }

    /// `agents` are the bots here, for a listing that read them already.
    private func group(_ conversation: BotConversation, among agents: [AgentRecord]? = nil) -> LinkGroup {
        let hostedIDs = conversation.participantIDs.filter { access.host(ofBot: $0) != nil }
        let agents = hostedIDs.isEmpty ? [] : agents ?? (try? repository.loadAgents()) ?? []
        let hosted = hostedIDs.compactMap { id in agents.first { $0.id == id }.map(hostedMember) }
        return LinkGroup(id: conversation.id, draft: Self.draft(of: conversation),
                         createdAt: conversation.createdAt, readUpTo: readMarks[conversation.id], archivedAt: conversation.archivedAt,
                         background: background(of: conversation.id), pinnedAt: pins[conversation.id],
                         notifications: notifications[conversation.id], hostedMembers: hosted.isEmpty ? nil : hosted,
                         archiveAt: conversation.archiveAt, archiveWarningID: conversation.archiveWarningID)
    }

    private nonisolated static func draft(of conversation: BotConversation) -> LinkGroupDraft {
        LinkGroupDraft(name: conversation.displayName, publicDescription: conversation.publicDescription ?? "",
                       botIDs: conversation.participantIDs, leadID: conversation.lead, keptAs: conversation.keptOn?.conversation,
                       keptArchiveAt: conversation.keptOn == nil ? nil : conversation.archiveAt)
    }

    /// The files of private shares still arriving, in memory so none is ever written plain. Each is its sender's.
    private var shareUploads: [UUID: (user: UUID, data: Data, touched: Date)] = [:]
    static let shareUploadKept: TimeInterval = 600

    /// A piece of a file for a private share.
    public func receive(_ piece: LinkSharePiece, for user: HubUser, now: Date = Date()) throws {
        shareUploads = shareUploads.filter { now.timeIntervalSince($0.value.touched) < Self.shareUploadKept }
        if let upload = shareUploads[piece.upload], upload.user != user.id { throw LinkError("There is no such file.") }
        var data = piece.offset == 0 ? Data() : shareUploads[piece.upload]?.data ?? Data()
        guard piece.offset == data.count else { throw LinkError("The file arrived out of order. Share it again.") }
        let others = shareUploads.filter { $0.key != piece.upload && $0.value.user == user.id }.reduce(0) { $0 + $1.value.data.count }
        guard others + data.count + piece.data.count <= PrivateShareLimits.bytes else {
            shareUploads = shareUploads.filter { $0.value.user != user.id }
            throw LinkError("A private share holds at most \(PrivateShareLimits.bytes / 1_048_576) MB.")
        }
        data.append(piece.data)
        shareUploads[piece.upload] = (user.id, data, now)
    }

    /// The owner shares with their bot privately, or answers what it asked for. Only a bot kept here takes any.
    public func share(_ draft: LinkShareDraft, for user: HubUser) throws {
        try checkDecides(draft.botID, user)
        defer { shareUploads = shareUploads.filter { $0.value.user != user.id } }
        // Sent again because the answer got lost: it is shared already.
        if draft.answering == nil, try repository.loadConversations().contains(where: { conversation in
            try conversation.participantIDs == [draft.botID] && conversation.kind == .direct && conversation.guest == nil &&
                repository.loadMessages(conversationID: conversation.id).contains { $0.id == draft.messageID && $0.share != nil }
        }) { return }
        let contents = try draft.items.map { item -> PrivateShareContent in
            if let secret = item.secret { return PrivateShareContent(name: item.name, secret: secret) }
            guard let id = item.upload, let upload = shareUploads[id], upload.user == user.id else { throw LinkError("A file has not reached the Hub yet.") }
            return PrivateShareContent(name: item.name, filename: item.filename ?? item.name, data: upload.data)
        }
        let expiry = PrivateShare.Expiry(rawValue: draft.expiry.rawValue) ?? .hour
        do {
            if let request = draft.answering {
                try shares.answer(request, of: draft.botID, with: contents, for: expiry)
            } else {
                let sent = try shares.share(contents, with: draft.botID, note: draft.note, for: expiry, messageID: draft.messageID)
                noticeShare(sent.message, of: draft.botID, for: user)
            }
        } catch let error as PrivateShareError { throw LinkError(error.errorDescription ?? "") }
    }

    /// Wakes the bot for the message a share was posted with, as for any other: not one the plan no longer lends.
    private func noticeShare(_ message: ChatMessage, of agentID: UUID, for user: HubUser) {
        if running || watching, let agent = try? repository.loadAgents().first(where: { $0.id == agentID }),
           (try? requireLends(agent, to: user)) != nil,
           let conversation = try? repository.loadConversations().first(where: { $0.id == message.conversationID }) {
            runtime.notify([agent], in: conversation, body: message.body, repository: repository)
        }
        checkForChanges()
    }

    public func endShare(_ id: UUID, of bot: UUID, for user: HubUser) throws {
        try checkDecides(bot, user)
        do { try shares.end(id, of: bot) } catch let error as PrivateShareError { throw LinkError(error.errorDescription ?? "") }
    }

    /// A bot's private shares changed; its owner's devices list the bots again to see it.
    public func sharesChanged(of agentID: UUID) { approvalsChanged(of: agentID) }

    private func linkShares(of agent: AgentRecord) -> [LinkShare] {
        shares.shares(of: agent.id).map { LinkShare($0) }
    }

    private func bot(_ agent: AgentRecord, conversations: [BotConversation]) throws -> LinkBot? {
        let direct = conversations.filter { $0.kind == .direct && $0.participantIDs == [agent.id] }
        guard let conversation = direct.first(where: { $0.guest == nil }) else { return nil }
        var draft = LinkBotDraft(
            name: agent.displayName, provider: agent.harnessIdentifier ?? "", profile: try repository.loadAgentHarnessProfile(agent),
            model: agent.modelIdentifier, reasoningEffort: agent.reasoningEffort, publicDescription: agent.publicDescription ?? "",
            backstory: try repository.loadAgentBackstory(agent), avatarSymbolName: agent.avatarSymbolName,
            avatarColorIndex: agent.avatarColorIndex ?? agent.accentSeed, avatarImageData: agent.avatarImageData)
        draft.avatarImageDigest = agent.avatarImageData.map(LinkPicture.digest)
        draft.voice = try repository.loadAgentVoice(agent)
        draft.imageGeneration = imageGeneration?.isAssigned(agent.id) ?? false
        return LinkBot(id: agent.id, conversationID: conversation.id, draft: draft, createdAt: agent.createdAt,
                       phase: LinkBotPhase(rawValue: phase(of: agent).rawValue), readUpTo: readMarks[conversation.id],
                       status: agent.status, archivedAt: agent.archivedAt, background: background(of: conversation.id),
                       // On the owner's own Mac, those are people on another Hub.
                       sharedWith: access.isPersonal ? [] : direct.compactMap(\.guest?.id),
                       canCall: voiceCallsEnabled && agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:))?.voices.isEmpty == false,
                       pinnedAt: pins[conversation.id], pause: pause(of: agent),
                       suspendedUntil: agent.isSuspended() ? agent.suspendedUntil : nil,
                       tasks: tasks(of: agent, direct: conversation.id, conversations: conversations),
                       approvals: approvals(of: agent, direct: conversation.id, conversations: conversations),
                       approvalGrants: approvalGranting?.running(agent.id)?.map {
                           LinkApprovalGrant(id: $0.id, providerTitle: $0.providerTitle, tool: $0.tool, until: $0.until)
                       }, shares: linkShares(of: agent),
                       statusSetAt: agent.statusSetAt, statusStaleAt: agent.statusStaleAt(after: runtime.heartbeatConfiguration.interval))
    }

    /// The calls the bot holds for its owner's approval, each with the conversation it was asked in.
    private func approvals(of agent: AgentRecord, direct: UUID, conversations: [BotConversation]) -> [LinkApproval] {
        let pending = ((try? repository.currentApprovals(agentID: agent.id)) ?? []).filter { $0.state == .pending }
        guard !pending.isEmpty else { return [] }
        let threads = Set(conversations.filter { $0.guest == nil }.map(\.id))
        return pending.map { approval in
            LinkApproval(id: approval.id, conversationID: approval.conversationID.flatMap { threads.contains($0) ? $0 : nil } ?? direct,
                         providerTitle: approval.providerTitle, tool: approval.tool, toolDescription: approval.toolDescription,
                         input: approval.input, reason: approval.reason, createdAt: approval.createdAt)
        }
    }

    /// The bot's open and waiting tasks, each with the conversation to write about it in, and the message there it is
    /// about when that conversation is its own.
    private func tasks(of agent: AgentRecord, direct: UUID, conversations: [BotConversation]) -> [LinkTask] {
        let current = (try? repository.currentTasks(agentID: agent.id)) ?? []
        guard !current.isEmpty else { return [] }
        let threads = Set(conversations.filter { $0.guest == nil }.map(\.id))
        return current.compactMap { task in
            let state: LinkTask.State
            switch task.state {
            case .open: state = .open
            case .waiting: state = .waiting
            case .done, .dropped: return nil
            }
            let waitingOn: LinkTask.Waiting? = switch task.waitingOn {
            case .user: .you
            case .agent(let id): .bot(id)
            case .system, nil: nil
            }
            let own = task.conversationID.flatMap { threads.contains($0) ? $0 : nil }
            return LinkTask(id: task.id, title: task.title, state: state, waitingOn: waitingOn, note: task.note,
                            conversationID: own ?? direct,
                            updatedAt: task.updatedAt, priority: task.priority.flatMap { LinkTask.Priority(rawValue: $0.rawValue) },
                            createdAt: task.createdAt, messageID: own == nil ? nil : task.messageID)
        }
    }

    /// A bot as someone it is shared with sees it: whose it is and whether it is working, nothing of how it works.
    private func sharedBot(_ agent: AgentRecord, in conversation: BotConversation) -> LinkBot? {
        guard let owner = access.owner(ofBot: agent.id).flatMap({ id in access.users.first { $0.id == id } }) else { return nil }
        var draft = LinkBotDraft(name: agent.displayName, provider: "", publicDescription: agent.publicDescription ?? "",
                                 avatarSymbolName: agent.avatarSymbolName, avatarColorIndex: agent.avatarColorIndex ?? agent.accentSeed,
                                 avatarImageData: agent.avatarImageData)
        draft.avatarImageDigest = agent.avatarImageData.map(LinkPicture.digest)
        return LinkBot(id: agent.id, conversationID: conversation.id, draft: draft, createdAt: agent.createdAt,
                       phase: LinkBotPhase(rawValue: phase(of: agent).rawValue),
                       readUpTo: readMarks[conversation.id], background: background(of: conversation.id), owner: owner.name,
                       canCall: voiceCallsEnabled && agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:))?.voices.isEmpty == false,
                       pinnedAt: pins[conversation.id], pause: pause(of: agent, forOwner: false),
                       suspendedUntil: agent.isSuspended() ? agent.suspendedUntil : nil)
    }

    /// Pictures' sizes, read once each: a stored file never changes.
    private var pixelSizes: [UUID: LinkPixelSize?] = [:]

    private func pixelSize(of file: ConversationAttachment) -> LinkPixelSize? {
        Self.pixelSize(of: file, in: repository, sizes: &pixelSizes)
    }

    nonisolated private static func pixelSize(of file: ConversationAttachment, in repository: WorkspaceRepository,
                                              sizes: inout [UUID: LinkPixelSize?]) -> LinkPixelSize? {
        guard file.mediaType.hasPrefix("image/") else { return nil }
        if let known = sizes[file.id] { return known }
        let size = LinkPixelSize(pictureAt: repository.attachmentFileURL(file))
        sizes[file.id] = size
        return size
    }

    private func linkMessage(_ message: ChatMessage, files: [UUID: ConversationAttachment], pictures: Bool = true) -> LinkMessage {
        let repository = repository
        return Self.linkMessage(message, files: files, streamOnly: applets?.streamOnly == true, picture: { pictures && $0.card != nil ? repository.cardImage(of: $0) : nil }) {
            pixelSize(of: $0)
        }
    }

    nonisolated private static func linkMessage(_ message: ChatMessage, files: [UUID: ConversationAttachment], streamOnly: Bool,
                                                picture: (ConversationAttachment) -> Data? = { _ in nil },
                                                pixelSize: (ConversationAttachment) -> LinkPixelSize?) -> LinkMessage {
        let author: LinkMessage.Author = switch message.author {
        case .user: .you
        case .agent(let id): .bot(id)
        case .system: .system
        }
        let attachments = (message.attachmentIDs ?? []).compactMap { files[$0] }.map { file in
            let live = streamOnly && file.companion?.isNoodlet == true
            let card = live ? LinkCardInfo(title: file.card?.title ?? file.originalFilename, symbol: "square.grid.2x2", streamOnly: true)
                : file.card.map { LinkCardInfo(title: $0.title, detail: $0.detail, image: picture(file), symbol: $0.symbol,
                                              colour: $0.colour, icon: $0.icon, capturedAt: $0.capturedAt) }
            return LinkAttachment(id: file.id, filename: file.originalFilename, mediaType: file.mediaType, byteCount: Int(file.byteCount),
                           voice: file.voice.map { LinkVoice(transcript: $0.transcript, duration: $0.duration, waveform: $0.waveform,
                                                             localeIdentifier: $0.localeIdentifier) },
                           annotation: file.annotation.map { LinkAnnotation($0) },
                           url: file.url,
                           card: card,
                           pixelSize: pixelSize(file))
        }
        let reactions = linkReactions(message)
        let call = message.call.map { record in
            LinkCallRecord(botID: record.agentID, endedAt: record.endedAt, lines: record.lines.map {
                LinkCallLine(speaker: $0.speaker == .person ? .you : .bot, text: $0.text, at: $0.at)
            }, unanswered: record.unanswered.map { $0 == .declined ? .declined : .missed }, reason: record.reason)
        }
        var linked = LinkMessage(id: message.id, conversationID: message.conversationID, author: author, body: message.body,
                           createdAt: message.createdAt, delivered: message.delivery == .delivered, attachments: attachments,
                           reactions: reactions, call: call, task: message.task.map { LinkTaskReference(id: $0.id, botID: $0.agentID, title: $0.title) }, share: message.share,
                           toolRequest: message.toolRequest.map { request in
                               LinkToolRequest(id: request.id, botID: request.botID, conversationID: request.conversationID,
                                               catalogueID: request.catalogueID, name: request.name, summary: request.summary,
                                               iconName: request.iconName, reason: request.reason, createdAt: request.createdAt,
                                               expiresAt: request.expiresAt, state: .init(rawValue: request.state.rawValue) ?? .expired)
                           })
        linked.quietArchiveNotice = message.quietArchiveNotice
        return linked
    }
}

extension LinkShare {
    public init(_ share: PrivateShare) {
        self.init(id: share.id, requested: share.requested, items: share.items.map {
            Item(name: $0.name, kind: $0.kind == .file ? .file : .secret, filename: $0.filename)
        }, note: share.note, state: State(rawValue: share.state.rawValue) ?? .expired, once: share.once,
                  expiresAt: share.expiresAt, createdAt: share.createdAt, openedUntil: share.openedUntil)
    }
}

extension LinkAnnotation {
    init(_ annotation: AttachmentAnnotation) {
        self.init(version: annotation.version, sourceAttachmentID: annotation.sourceAttachmentID,
                  sourceFilename: annotation.sourceFilename, sourceMessageID: annotation.sourceMessageID, quote: annotation.quote,
                  comment: annotation.comment, region: annotation.region.map { Region(x: $0.x, y: $0.y, width: $0.width, height: $0.height) },
                  pointContext: annotation.pointContext)
    }
}

extension AttachmentAnnotation {
    /// Checked when the file it came with is kept.
    init(_ link: LinkAnnotation) {
        self.init(version: link.version, sourceAttachmentID: link.sourceAttachmentID, sourceFilename: link.sourceFilename,
                  sourceMessageID: link.sourceMessageID, quote: link.quote, comment: link.comment,
                  region: link.region.map { Region(x: $0.x, y: $0.y, width: $0.width, height: $0.height) },
                  pointContext: link.pointContext)
    }
}

/// The sizes of the small pictures of conversation files `HubBots.makePreview` makes for devices.
enum AttachmentPreview {
    /// The sizes made, so a few copies serve every device: the smallest as big as asked, else the largest.
    static let sizes = [360, 720, 1440, 2048]

    static func size(for pixels: Int) -> Int { sizes.first { $0 >= pixels } ?? sizes[sizes.count - 1] }
}

/// A call the Hub holds for a device.
public struct HubCall: Sendable {
    /// Takes the frames the device sends up the call's channel.
    public let hear: @Sendable (Data) -> Void
    public let hangUp: @MainActor () -> Void
}

extension LinkIncomingCall {
    init(_ request: AgentCallRequest, now: Date) {
        self.init(id: request.id, botID: request.agentID, conversationID: request.conversationID, reason: request.reason,
                  secondsLeft: max(0, request.expiresAt.timeIntervalSince(now)))
    }
}

/// A bot as the Hub's admin sees it.
public struct HubBotSummary: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var owner: String?
    public var harness: String?
    public var model: String?
    /// Restricted, in its sandbox, or extended.
    public var access: String
    public var heartbeat: Bool
    public var state: String
    public var archived: Bool
}

// MARK: The Hub's admin

extension HubBots {
    /// Every bot people keep on the Hub, or one person's, for its admin; archived ones only when asked. Bots one of
    /// people's devices runs are their device's, not the Hub's.
    public func everyBot(of person: HubUser? = nil, archived: Bool = false) throws -> [HubBotSummary] {
        try adminBots(of: person).filter { archived || $0.archivedAt == nil }.map(summary)
    }

    private func summary(_ agent: AgentRecord) -> HubBotSummary {
        // As its agent.json says, which it runs with.
        let settings = (try? repository.loadBotSettings(agentID: agent.id)) ?? BotSettings()
        var granted = runtime.accessConfiguration
        granted.apply(settings, for: agent.id)
        return HubBotSummary(id: agent.id, name: agent.displayName,
                             owner: access.owner(ofBot: agent.id).flatMap { id in access.users.first { $0.id == id }?.name },
                             harness: agent.harnessIdentifier, model: agent.modelIdentifier,
                             access: granted.isExtended(for: agent) ? "extended" : "restricted",
                             heartbeat: runtime.heartbeatConfiguration.isEnabled && settings.heartbeat != false,
                             state: runtime.snapshot(for: agent.id).phase.rawValue, archived: agent.archivedAt != nil)
    }

    /// The person a bot is, who the Hub's admin acts for.
    public func adminOwner(of agent: AgentRecord) throws -> HubUser {
        guard let owner = access.owner(ofBot: agent.id), let user = access.users.first(where: { $0.id == owner }) else {
            throw LinkError("\(agent.displayName) is nobody's, so it is not the Hub's to change.")
        }
        return user
    }

    /// What a bot is set to, as its owner's bot editor shows it.
    public func adminDraft(of agent: AgentRecord) throws -> LinkBotDraft {
        guard let bot = try bot(agent, conversations: try repository.loadConversations()) else { throw LinkError("There is no such bot.") }
        return bot.draft
    }

    /// Makes a bot for someone, as they would in the apps.
    public func adminCreate(_ draft: LinkBotDraft, for user: HubUser) throws -> HubBotSummary {
        let bot = try create(draft, for: user)
        guard let agent = try repository.loadAgents().first(where: { $0.id == bot.id }) else {
            throw LinkError("The bot was created but could not be read back.")
        }
        noteAdmin("Created", agent)
        return summary(agent)
    }

    /// The groups that can move with the Hub's own bots, every bot in each one the Hub runs; with `person`, only theirs.
    public func exportableGroups(of person: UUID? = nil) throws -> [BotConversation] {
        let agents = try repository.loadAgents()
        let movable = try botsRunHere().filter { $0.archivedAt == nil && (person == nil || access.owner(ofBot: $0.id) == person) }
        return NoodleExport.groups(in: try repository.loadConversations().filter { owner(of: $0, among: agents) != nil },
                                   movable: Set(movable.map(\.id)))
    }

    /// Packs these bots and groups, the Hub's own, with every bot in those groups, into one export in `folder` to move to
    /// another Hub or Server, and archives them here, each bot marked as moved, so none runs in two places. Brought back
    /// meanwhile, a bot stays.
    public func moveOut(bots ids: [UUID], groups: [UUID], into folder: URL) throws -> URL {
        let movable = Set(try botsRunHere().map(\.id))
        let chosen = try exportableGroups().filter { groups.contains($0.id) }
        guard chosen.count == Set(groups).count else { throw LinkError("A group in which a device runs a bot stays where it is.") }
        let bots = ids.filter(movable.contains)
        let moving = Set(bots + chosen.flatMap(\.participantIDs))
        let agents = try repository.loadAgents().filter { moving.contains($0.id) }
        if running || watching { for agent in agents { runtime.stop(agentID: agent.id) } }
        let bundle = try repository.moveOut(bots: bots, groups: chosen.map(\.id), into: folder)
        var owners: Set<UUID> = []
        for agent in agents {
            noteAdmin("Exported", agent)
            if let owner = access.owner(ofBot: agent.id) { owners.insert(owner) }
        }
        for owner in owners {
            onChange?(owner, .botsChanged)
            if !chosen.isEmpty { onChange?(owner, .groupsChanged) }
        }
        onBotsEdited?()
        return bundle
    }

    /// Takes bots and groups exported on another machine for someone, each under its own ID, as if they had made them
    /// here. `configure` puts each bot on a login and model their plan lends, and throws when it cannot; nothing of the
    /// export is left then.
    public func adminImport(_ bundle: URL, for user: HubUser,
                            configure: (inout LinkBotDraft) throws -> Void = { _ in }) throws -> (bots: [HubBotSummary], contents: NoodleExport.Contents) {
        let contents = try repository.importExport(from: bundle)
        do {
            for agent in contents.bots {
                if agent.archivedAt != nil { _ = try repository.setAgentArchived(false, agentID: agent.id) }
                access.setOwner(user, ofBot: agent.id)
                let before = try adminDraft(of: agent)
                var draft = before
                try configure(&draft)
                if draft != before { _ = try update(agent.id, with: draft, for: user) }
            }
        } catch {
            for agent in contents.bots { _ = try? remove(agent) }
            for group in contents.groups { try? repository.deleteConversation(id: group.id) }
            throw error
        }
        let saved = try repository.loadAgents().filter { agent in contents.bots.contains { $0.id == agent.id } }
        if running {
            try? messenger.start(agents: try repository.loadAgents())
            runtime.refresh(agents: try repository.loadAgents())
            applyTokenLimits()
            for agent in saved { runtime.start(agent: agent, repository: repository) }
        }
        if toolBroker != nil { try? startTools() }
        if running { startApplets() }
        onChange?(user.id, .botsChanged)
        if !contents.groups.isEmpty { onChange?(user.id, .groupsChanged) }
        onBotsEdited?()
        giveFaces()
        for agent in saved { noteAdmin("Imported", agent) }
        return (saved.map(summary), NoodleExport.Contents(bots: saved, groups: contents.groups))
    }

    /// Saves a bot's settings, as its owner would in the apps; it starts again with them.
    public func adminUpdate(_ agent: AgentRecord, with draft: LinkBotDraft) throws -> HubBotSummary {
        _ = try update(agent.id, with: draft, for: try adminOwner(of: agent))
        guard let saved = try repository.loadAgents().first(where: { $0.id == agent.id }) else {
            throw LinkError("The bot was saved but could not be read back.")
        }
        noteAdmin("Changed", saved)
        return summary(saved)
    }

    /// The bot `typed` names, by ID or by name however it was typed; `person` narrows a name several people's bots
    /// share.
    public func adminBot(_ typed: String, of person: HubUser?) throws -> AgentRecord {
        let matches = NameMatching.matches(try adminBots(of: person), named: typed, id: \.id, name: \.displayName)
        guard let found = matches.first else {
            throw LinkError(UUID(uuidString: typed) == nil ? "There is no bot called \(typed)\(person.map { " of \($0.name)'s" } ?? "")."
                                                           : "That bot is no longer on this Hub.")
        }
        guard matches.count == 1 else {
            throw LinkError("Several people's bots are called \(typed); say whose with --person, or name it by its ID.")
        }
        return found
    }

    /// Turns a bot's heartbeat on or off, within the Hub's: with heartbeats off for the whole Hub, none is turned on.
    public func setHeartbeat(_ on: Bool, of agent: AgentRecord) throws {
        guard !on || runtime.heartbeatConfiguration.isEnabled else {
            throw LinkError("Heartbeats are off on this Hub, so no bot's can be turned on.")
        }
        guard runtime.heartbeatConfiguration.isEnabled(for: agent.id) != on else { return }
        runtime.setHeartbeatEnabled(on, for: agent.id, repository: repository)
        noteAdmin(on ? "Turned on the heartbeat of" : "Turned off the heartbeat of", agent)
    }

    /// Runs a bot in its sandbox, or with extended access where the Hub allows it, restarting it as the apps do.
    public func setExtendedAccess(_ on: Bool, of agent: AgentRecord) throws {
        let provider = HarnessProvider(rawValue: agent.harnessIdentifier ?? "")
        if !on, provider?.supportsRestrictedAccess == false {
            throw LinkError("\(agent.displayName) runs on \(provider!.displayName), which has no sandbox; it always has extended access.")
        }
        if on, !runtime.accessConfiguration.allowsUnrestrictedAccess {
            throw LinkError("Extended access is not allowed on this Hub.")
        }
        guard runtime.accessConfiguration.isExtended(for: agent) != on else { return }
        runtime.setExtendedAccess(on, agent: agent, repository: repository)
        noteAdmin(on ? "Gave extended access to" : "Put back in its sandbox", agent)
    }

    /// Archives or brings back a bot, as its owner would.
    public func adminSetArchived(_ archived: Bool, of agent: AgentRecord) throws {
        guard (agent.archivedAt != nil) != archived else { return }
        try setArchived(archived, id: agent.id)
        noteAdmin(archived ? "Archived" : "Brought back", agent)
    }

    /// Gives a bot to someone else, on `draft`, with its workspace and its owner's conversations with it, as if they
    /// had made it. What only its old owner chose stays theirs: whom it is shared with, their groups, and their
    /// connections, computers and browsers it may use. What they shared with it privately is deleted.
    public func adminTransfer(_ agent: AgentRecord, to user: HubUser, with draft: LinkBotDraft) throws -> HubBotSummary {
        let previous = try adminOwner(of: agent)
        guard previous.id != user.id else { throw LinkError("\(agent.displayName) is \(user.name)'s already.") }
        let before = try adminDraft(of: agent)
        // First, so a bot whose shares cannot be deleted is not given away with them.
        try shares.forget(agent.id)
        // While it is still theirs, as they would themselves.
        if try !guestConversations(of: agent.id).isEmpty { _ = try share(agent.id, with: [], for: previous) }
        for conversation in try repository.loadConversations() where conversation.kind == .group && conversation.participantIDs.contains(agent.id) {
            var group = group(conversation).draft
            group.botIDs.removeAll { $0 == agent.id }
            if group.leadID == agent.id { group.leadID = nil }
            if group.botIDs.isEmpty { try deleteGroup(conversation.id, for: previous, byAdmin: true) }
            else { _ = try updateGroup(conversation.id, with: group, for: previous, byAdmin: true) }
        }
        connections.forget(bot: agent.id)
        computers?.forget(bot: agent.id)
        browsers?.forget(bot: agent.id)
        if toolBroker != nil { try? startTools() }
        forgetMarks(of: try repository.loadConversations().filter { $0.guest == nil && $0.participantIDs == [agent.id] }.map(\.id))
        if !access.isPersonal {
            let away = try repository.loadOwnerAway(forUser: user.id).flatMap { $0.isActive() ? $0 : nil }
            try repository.saveOwnerAway(away, forAgent: agent.id)
        }
        access.setOwner(user, ofBot: agent.id)
        try repository.appendNotice("Your person is \(user.name) now.", toAgent: agent.id)
        access.note("Gave \(previous.name)'s bot \(agent.displayName) to \(user.name)", about: [previous.id, user.id])
        if draft != before {
            _ = try update(agent.id, with: draft, for: user)
        } else if running || watching, let saved = try repository.loadAgents().first(where: { $0.id == agent.id }) {
            // It runs as the new owner's, within their plan's limits.
            runtime.restart(agent: saved, repository: repository)
        }
        applyTokenLimits()
        onChange?(previous.id, .botsChanged)
        onChange?(user.id, .botsChanged)
        onBotsEdited?()
        guard let saved = try repository.loadAgents().first(where: { $0.id == agent.id }) else {
            throw LinkError("The bot was given but could not be read back.")
        }
        return summary(saved)
    }

    /// What a bot has been doing since the Hub started, as Show Activity shows it on the Mac: the lines added or changed
    /// after `revision`, all of them for 0.
    public func activity(of agent: AgentRecord, folded: Bool, after revision: Int = 0) -> [HubActivityLine] {
        let entries = runtime.activity.log(for: agent.id).entries.filter { $0.revision > revision }
        return (folded ? ActivityEntry.collapsingRepeats(entries) : entries).map {
            HubActivityLine(id: $0.id, date: $0.date, title: $0.title, detail: $0.detail)
        }
    }

    /// The same for the owner's devices, as their Show Activity shows it: only for one of their own bots that runs here,
    /// never one shared with them. A revision ahead of the log's is from before the Hub started again: all of it is new.
    public func activity(of id: UUID, after revision: Int?, for user: HubUser) throws -> LinkActivity {
        let agent = try runHere(id, by: user)
        let log = runtime.activity.log(for: agent.id)
        let after = revision.map { $0 <= log.revision ? $0 : 0 } ?? 0
        let header = log.header(forOwner: access.owner(ofBot: id) == user.id)
        return LinkActivity(lines: activity(of: agent, folded: false, after: after), revision: log.revision,
                            activityTitle: header.activityTitle, modelID: log.modelID, fallbackLogin: header.fallbackLogin)
    }

    /// Deletes a bot, as its owner would: its workspace and conversations go.
    public func adminDelete(_ agent: AgentRecord) async throws {
        guard let owner = access.owner(ofBot: agent.id), let user = access.users.first(where: { $0.id == owner }) else {
            throw LinkError("\(agent.displayName) is nobody's, so it is not the Hub's to delete.")
        }
        noteAdmin("Deleted", agent)
        try await delete(agent.id, for: user)
    }

    private func adminBots(of person: HubUser?) throws -> [AgentRecord] {
        try repository.loadAgents().filter { agent in
            guard !isHidden(agent.id), access.host(ofBot: agent.id) == nil, let owner = access.owner(ofBot: agent.id) else { return false }
            return person.map { $0.id == owner } ?? true
        }
    }

    /// The activity log says who did what to whose bot, and tells the owner's devices.
    private func noteAdmin(_ what: String, _ agent: AgentRecord) {
        let owner = access.owner(ofBot: agent.id)
        let whose = owner.flatMap { id in access.users.first { $0.id == id }?.name }.map { "\($0)'s bot " } ?? ""
        access.note("\(what) \(whose)\(agent.displayName)", about: owner.map { [$0] } ?? [])
        if let owner { onChange?(owner, .botsChanged) }
    }
}

/// Who a notice from the Hub's admin reaches, each named as typed: bots, groups, people's bots and conversations, or
/// everyone.
public struct HubNotice: Codable, Equatable, Sendable {
    public var text: String
    public var bots: [String]
    public var groups: [String]
    public var people: [String]
    public var everyone: Bool

    public init(text: String, bots: [String] = [], groups: [String] = [], people: [String] = [], everyone: Bool = false) {
        self.text = text; self.bots = bots; self.groups = groups; self.people = people; self.everyone = everyone
    }
}

extension HubBots {
    /// What a bot is woken with: the admin's words, marked as theirs and not a request, so it plans around them.
    static func adminNote(_ text: String) -> String {
        """
        A notice from this Hub's admin, not a request from anyone you work with: \(text)
        Plan around it: finish or save your work as it says, and don't start what it would cut short. You need not \
        reply to it.
        """
    }

    /// Sends a notice from the Hub's admin. Groups and people's conversations get it as the Hub's own line, which
    /// their people see on their devices; every bot it reaches is woken with it, a busy one once it is free.
    /// Returns how many bots and conversations it reached.
    public func notify(_ text: String, bots: [AgentRecord], groups: [BotConversation], people: [HubUser],
                       everyone: Bool) throws -> (bots: Int, conversations: Int) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LinkError("Say what the notice is.") }
        guard everyone || !(bots.isEmpty && groups.isEmpty && people.isEmpty) else {
            throw LinkError("Say who the notice is for: a bot, a group, a person, or everyone.")
        }
        let owned = try adminBots(of: nil).filter { $0.archivedAt == nil }
        let reached = everyone ? owned : owned.filter { agent in
            people.contains { access.owner(ofBot: agent.id) == $0.id }
        }
        var woken = Set(bots.map(\.id) + reached.map(\.id)), lines: Set<UUID> = []
        let conversations = try repository.loadConversations()
        // Each person's own conversations with their bots, where they see it.
        for agent in reached {
            if let direct = conversations.first(where: { $0.kind == .direct && $0.participantIDs == [agent.id] && $0.guest == nil }) {
                lines.insert(direct.id)
            }
        }
        for group in (everyone ? try everyGroup().map(\.conversation).filter { $0.archivedAt == nil } : []) + groups {
            lines.insert(group.id)
            woken.formUnion(group.participantIDs)
        }
        let line = LinkMessage.adminNoticePrefix + text
        for conversation in lines { try repository.appendNotice(line, toConversation: conversation) }
        let note = Self.adminNote(text)
        for bot in woken { tell(bot, note) }
        let names = (everyone ? ["everyone"] : bots.map(\.displayName) + groups.map(\.displayName) + people.map(\.name))
        access.note("Sent a notice to \(names.joined(separator: ", ")): \(text)", about: everyone ? access.users.map(\.id) : people.map(\.id))
        for owner in Set(woken.compactMap { access.owner(ofBot: $0) }) { onChange?(owner, .botsChanged) }
        return (woken.count, lines.count)
    }

    /// The group `typed` names, by ID or by name however it was typed.
    public func adminGroup(_ typed: String) throws -> BotConversation {
        let matches = NameMatching.matches(try everyGroup().map(\.conversation), named: typed, id: \.id, name: \.displayName)
        guard let found = matches.first else { throw LinkError("There is no group called \(typed).") }
        guard matches.count == 1 else { throw LinkError("Several groups are called \(typed); name it by its ID.") }
        return found
    }
}

// MARK: Usage

extension HubBots {
    /// What the Hub's bots used over `query`'s period, summed by the Usage window's own report: everyone's, or with
    /// `only`, one person's bots alone, and each person's standing against their plan's token limit.
    public func usage(_ query: LinkUsageQuery, only: HubUser?) async throws -> LinkUsageSummary {
        guard let tokenLimits else { throw LinkError("This Hub keeps no record of usage.") }
        let owners = Dictionary(uniqueKeysWithValues: try repository.loadAgents().compactMap { agent in
            access.owner(ofBot: agent.id).map { (agent.id, $0) }
        })
        let people = UsagePeople(names: Dictionary(uniqueKeysWithValues: access.users.map { ($0.id, $0.name) }), botOwners: owners)
        let days = await tokenLimits.usage.loadDays(from: query.from, to: query.to, agentID: nil)
        let grouping: UsageReport.Grouping = switch query.by {
        case .bot: .agent
        case .person: .user
        case .harness: .harness
        case .profile: .profile
        case .model: .model
        }
        let profiles = Dictionary(((try? repository.harnessProfiles.load()) ?? []).map { ($0.id, $0.displayName) }) { first, _ in first }
        let report = UsageReport(days: days, range: query.from..<query.to, bucket: .day, grouping: grouping, metric: .tokens,
                                 user: only.map { .user($0.id) }, people: people, profiles: profiles)
        func tokens(_ value: UsageTokens) -> LinkUsageSummary.Tokens {
            .init(input: value.input, output: value.output, cacheRead: value.cacheRead, cacheWrite: value.cacheWrite, total: value.total)
        }
        let limits = (only.map { [$0] } ?? access.users).compactMap { user -> LinkUsageSummary.Limit? in
            guard let used = tokenLimits.used(by: user) else { return nil }
            return .init(person: user.name, plan: access.plans.first { $0.id == user.plan }?.name ?? "Default", used: used.tokens,
                         limit: used.limit.tokens, period: used.limit.periodName, heldUntil: tokenLimits.holds[user.id])
        }
        return LinkUsageSummary(from: query.from, to: query.to, by: query.by, tokens: tokens(report.tokens), cost: report.cost, tasks: report.tasks,
                                rows: report.rows.map { .init(name: $0.group, tokens: tokens($0.tokens), cost: $0.cost, tasks: $0.tasks, share: report.share(of: $0)) },
                                limits: limits)
    }
}
