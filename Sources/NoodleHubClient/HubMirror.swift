// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import Observation

/// This Mac's copy of the bots it keeps on one Noodle Hub. The Hub runs the bots and holds
/// their conversations; the copy lets Noodle show and send like any other bot. Message IDs
/// are the Hub's, so nothing is doubled however often the two are compared.
@MainActor @Observable public final class HubMirror: HubPins {
    /// One bot on the Hub and its local stand-in.
    struct Entry: Codable, Equatable {
        var remote: UUID
        var remoteConversation: UUID
        var agent: UUID
        var conversation: UUID
        /// How many of the Hub's messages this copy has.
        var synced: Int
        var reactionCursor: LinkReactionCursor?
        /// The Hub's profile for the harness, which means nothing on this Mac.
        var profile: UUID?
        /// The Hub's background for the conversation, as last copied here.
        var background: LinkBackground?
        /// Whose it is, when someone shared it with this Mac's user.
        var owner: String?
        /// Whom it is shared with, when it is this Mac's user's.
        var sharedWith: [UUID]?
        /// Whether the Hub takes calls with it. Nil from before calls.
        var canCall: Bool?
        /// When this Mac's user pinned it, as the Hub last said, so pins show before the Hub answers.
        var pinnedAt: Date?
        /// Whether it may make images with the Hub's image models.
        var imageGeneration: Bool?
    }

    /// A group of bots on the Hub and its local copy.
    struct GroupEntry: Codable, Equatable {
        var remote: UUID
        var conversation: UUID
        var synced: Int
        var reactionCursor: LinkReactionCursor?
        var background: LinkBackground?
        var pinnedAt: Date?
        /// How it notifies this Mac's user, as the Hub last said. Nil for every reply.
        var notifications: LinkNotifications?
        /// This Mac's user's messages here up to this moment are on the Hub, when this Mac's own bots are in the group:
        /// they may take one before it went, so it is no longer waiting.
        var sentUpTo: Date?
        /// The messages of this Mac's own bots here up to this moment are on the Hub.
        var repliedUpTo: Date?
        /// True while a copy made here of a group already on the Hub takes its earlier messages, this Mac's own bots'
        /// among them. After that, a message under one of their names that this Mac did not send is the Hub's, and is
        /// left out.
        var filling: Bool?
        /// This Mac's own bots' reactions here up to this change are on the Hub.
        var reactionsSent: Int?
        /// This Mac's own bots' chat effects here up to this moment are on the Hub, waiting for the person.
        var effectsSentUpTo: Date?
        /// The person's messages here up to this moment that this Mac's own bots took are marked taken on the Hub.
        var deliveredUpTo: Date?
        /// True for a group kept on this Mac, whose copy on the Hub is for the Hub's bots in it: the group here decides
        /// who is in it, and only those bots' messages come back.
        var keptHere: Bool?
        /// The group as last sent to the Hub's copy, while the copy is known to match it.
        var sentDraft: LinkGroupDraft?
        /// In a group kept here, how many messages it held when the Hub's copy began: those stay here. Messages are only
        /// ever added, and their times are kept to the second, so the count tells them apart where a time would not.
        var keptFrom: Int?
    }

    /// A conversation on the Hub, a bot's own or a group's, and its local copy.
    private struct Thread {
        var remote: UUID
        var local: UUID
        var synced: Int
        var reactionCursor: LinkReactionCursor?
        var background: LinkBackground?
    }

    public private(set) var isConnected = false
    public private(set) var error: String?
    /// Runs when bots here were added, removed or changed, so the app can reload them.
    /// New messages need no call: they land in the conversation files the app already watches.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Runs with a bot here whose status, tasks or held calls changed: bots change these all day, and only that bot needs
    /// reading again.
    @ObservationIgnored public var onBotChanged: ((_ localAgentID: UUID) -> Void)?
    /// Runs with how far this Mac's user has read a conversation here, as the Hub keeps it: read on
    /// another device, or as the Hub had it when this Mac connected.
    @ObservationIgnored public var onRead: ((_ conversation: UUID, _ upTo: Date) -> Void)?
    /// Runs with a conversation here whose background changed to the Hub's.
    @ObservationIgnored public var onBackgroundChanged: ((_ conversation: UUID) -> Void)?
    /// Runs with a group here whose notifications changed, here or on another device, or with each group when the level for all groups did.
    @ObservationIgnored public var onNotificationsChanged: ((_ conversation: UUID) -> Void)?
    /// Runs with what the user wrote on another device, or the Hub noted, in a group here that this Mac's own bots are
    /// in, so they hear it as in any group here: `members` are those bots. What the group's other bots say they hear as
    /// any bot's message here.
    @ObservationIgnored public var onGroupArrivals: ((_ conversation: UUID, _ members: [UUID], _ messages: [ChatMessage]) -> Void)?
    /// A note the Hub gives one of this Mac's own bots, such as an admin's notice to a group it is in, to wake it with.
    @ObservationIgnored public var onNote: ((_ bot: UUID, _ note: String) -> Void)?
    /// One of this Mac's user's bots on the Hub is calling them, with the bot and conversation here.
    @ObservationIgnored public var onCallRinging: ((AgentCallRequest) -> Void)?
    /// A call that rang was answered on some device, declined, or not answered in time.
    @ObservationIgnored public var onCallStopped: ((_ id: UUID) -> Void)?
    /// This Mac's user's tool connections on the Hub, as last listed.
    public private(set) var connections: [LinkConnection] = []
    /// This Mac's user's computers on the Hub, as last listed.
    public private(set) var computers: [LinkComputer] = []
    /// This Mac's user's browsers on the Hub, as last listed.
    public private(set) var browsers: [LinkBrowser] = []
    /// This Mac's user's noodlets on the Hub.
    public let library: HubLibrary
    private var keptComputers = HubKept()
    private var keptBrowsers = HubKept()
    /// Counts the Hub saying its users changed, which it tells admins only, so their list can follow.
    public private(set) var usersChanges = 0
    /// Counts files come down from the Hub, so a view that asked `isOnHubOnly` asks again: the disk tells nobody.
    private var downloads = 0
    /// What each bot is doing on the Hub, by its stand-in here.
    private var phases: [UUID: AgentRuntimePhase] = [:]
    /// Why each bot on the Hub does not answer for now, by its stand-in here, as the Hub last listed it.
    private var pauses: [UUID: LinkBotPause] = [:]
    /// Each bot's open tasks as the Hub last listed them, by its ID there.
    @ObservationIgnored private var listedTasks: [UUID: [LinkTask]] = [:]
    /// Each bot's calls held for this Mac's user, as the Hub last listed them, by its ID there.
    @ObservationIgnored private var listedApprovals: [UUID: [LinkApproval]] = [:]
    /// What the user shares privately with each bot on the Hub, by its ID here. What is shared is only on the Hub.
    public private(set) var shares: [UUID: [PrivateShare]] = [:]
    /// Computers being made, waiting for the Hub to say they are done.
    @ObservationIgnored private var making: [UUID: CheckedContinuation<LinkComputer, Error>] = [:]
    /// Opens a connection's sign-in page in the browser and returns the address it came back to.
    @ObservationIgnored public var onSignInPage: ((LinkConnection, URL) async throws -> URL)?


    public let pairing: HubPairing
    /// This Mac's own bots that people on the Hub talk to.
    public let hosting: HubHosting
    @ObservationIgnored private let repository: WorkspaceRepository
    @ObservationIgnored private let url: URL
    private var entries: [Entry] = [] { didSet { noteOwned() } }
    @ObservationIgnored private let reactionsURL: URL
    @ObservationIgnored private var pendingReactions: [LinkReactionChange] = []
    @ObservationIgnored private var sendingReactions = false
    @ObservationIgnored private let groupsURL: URL
    private var groups: [GroupEntry] = [] { didSet { noteOwned() } }
    @ObservationIgnored private let elsewhereURL: URL
    /// Bots another of the person's devices runs in this Hub's groups, by that device's name. Each is a bot here with the
    /// same ID, for the group's members and messages, that this Mac never runs, offers, or keeps on the Hub as its own.
    private var elsewhere: [UUID: String] = [:]
    /// Whether each of them can answer now: its device is connected to the Hub.
    private var elsewhereAvailable: [UUID: Bool] = [:]
    /// The names of the other people on the Hub, as last listed, for the bots shared with them.
    private var peopleNames: [UUID: String] = [:]
    /// Local messages the Hub already has, so they are not sent again.
    @ObservationIgnored private var acknowledged: Set<UUID> = []
    /// Conversations on the Hub whose background is being sent from here, which the Hub's answer settles.
    @ObservationIgnored private var sharingBackgrounds: Set<UUID> = []

    public init(pairing: HubPairing, repository: WorkspaceRepository, directory: URL) {
        self.pairing = pairing
        library = HubLibrary(pairing: pairing)
        self.repository = repository
        hosting = HubHosting(pairing: pairing, repository: repository, directory: directory)
        url = directory.appendingPathComponent("mirror.json")
        groupsURL = directory.appendingPathComponent("groups.json")
        reactionsURL = directory.appendingPathComponent("pending-reactions.json")
        pendingReactions = (try? JSONDecoder().decode([LinkReactionChange].self, from: Data(contentsOf: reactionsURL))) ?? []
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))) ?? []
        groups = (try? JSONDecoder().decode([GroupEntry].self, from: Data(contentsOf: groupsURL))) ?? []
        elsewhereURL = directory.appendingPathComponent("elsewhere.json")
        elsewhere = (try? JSONDecoder().decode([UUID: String].self, from: Data(contentsOf: elsewhereURL))) ?? [:]
        noteOwned()
        noteGroupMembers()
    }

    /// This Hub's stand-ins here. Kept apart from `entries`, which change with every message, as every row in the app's
    /// list asks whose its bots are.
    public private(set) var localAgentIDs: Set<UUID> = []
    /// The conversations here that are this Hub's, kept apart for the same reason.
    private var ownedConversations: Set<UUID> = []

    private func noteOwned() {
        let agents = Set(entries.map(\.agent)), conversations = Set(localConversationIDs)
        if localAgentIDs != agents { localAgentIDs = agents }
        if ownedConversations != conversations { ownedConversations = conversations }
    }

    /// How many of a group's latest messages a Hub's copy of a group kept here starts with: as many as the Hub takes.
    /// One number for now; it may become a setting.
    public static let keptHistoryCount = LinkImportedMessage.limit

    /// The bots here that run elsewhere and never here: this Hub's stand-ins, and those another device runs in its groups.
    public var remoteAgentIDs: Set<UUID> { localAgentIDs.union(elsewhere.keys) }

    /// Whether a bot here is one another of the person's devices runs, shown in the groups it shares with this Mac.
    public func runsElsewhere(_ id: UUID) -> Bool { elsewhere[id] != nil }

    /// The name of the device that runs a bot here another of the person's devices runs.
    public func device(running id: UUID) -> String? { elsewhere[id] }

    /// Why each Hub's bots cannot answer in this Mac's groups for now, by their stand-ins: their Hub is not connected,
    /// or it holds them. Messenger tells the Mac's bots in a group of it.
    public static func unavailableAgents(mirrors: [HubMirror]) -> [UUID: String] {
        mirrors.reduce(into: [:]) { reasons, mirror in
            let name = mirror.pairing.hub?.name ?? "Noodle Hub"
            for id in mirror.localAgentIDs where reasons[id] == nil {
                if !mirror.isConnected {
                    reasons[id] = "Offline: \(name) is not connected to this Mac. Carry on without it."
                } else if let pause = mirror.pause(ofAgent: id) {
                    reasons[id] = pause.shown()
                }
            }
            for (id, device) in mirror.elsewhere where reasons[id] == nil && mirror.elsewhereAvailable[id] != true {
                reasons[id] = "Offline: its Mac (\(device)) is not connected to \(name). Carry on without it."
            }
        }
    }

    /// Where the bots of this Mac's conversations run: here, by `here`, and each Hub's bots on that Hub, by its name.
    public static func agentLocations(here: String, mirrors: [HubMirror]) -> AgentLocations {
        AgentLocations(here: here, elsewhere: mirrors.reduce(into: [:]) { elsewhere, mirror in
            let name = mirror.pairing.hub?.name ?? "Noodle Hub"
            for id in mirror.localAgentIDs where elsewhere[id] == nil { elsewhere[id] = name }
            // Another device's bot runs on that device.
            for (id, device) in mirror.elsewhere where elsewhere[id] == nil { elsewhere[id] = device }
        })
    }

    /// Whether a conversation here is this Hub's: a bot's own, or a group kept on the Hub.
    public func owns(conversation id: UUID) -> Bool { ownedConversations.contains(id) }

    /// Whether a conversation here goes to and from this Hub: one it keeps, or a group kept here that its bots are in.
    public func relays(conversation id: UUID) -> Bool { thread(local: id) != nil }

    /// Whether a group here is kept on this Mac, with a copy on the Hub for the Hub's bots in it.
    private func keeps(_ local: UUID) -> Bool { groups.contains { $0.conversation == local && $0.keptHere == true } }

    /// Gives this Hub's bots in groups kept here a copy of each on the Hub to take part from, keeps it as the group here
    /// is, and takes it away once none of them is left in it or the group is archived.
    public func reconcileLocalGroups() async {
        do {
            try await keepCopies()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func keepCopies() async throws {
        let standIns = localAgentIDs
        let copies = try repository.loadConversations()
        for conversation in copies where conversation.kind == .group && conversation.guest == nil {
            let entry = groups.first { $0.conversation == conversation.id }
            // A group kept on the Hub follows the Hub.
            guard entry == nil || entry?.keptHere == true else { continue }
            // An archived group, as one exported to the Hub is, keeps no copy there.
            guard conversation.archivedAt == nil, conversation.participantIDs.contains(where: standIns.contains) else {
                if let entry { try await dropCopy(entry) }
                continue
            }
            var draft = LinkGroupDraft(name: conversation.displayName, publicDescription: conversation.publicDescription ?? "",
                                       botIDs: try await remoteBots(conversation.participantIDs), keptAs: conversation.id)
            if let lead = conversation.lead { draft.leadID = try await remoteBots([lead]).first }
            // The Mac keeps the timer. The Hub needs only the resolved date to tell its bots.
            if schedulesGroupArchive { draft.keptArchiveAt = conversation.archiveAt }
            if let entry, entry.sentDraft == draft { continue }
            // Clearing is a command. Keep it out of the snapshot compared with the next Hub listing.
            var outgoing = draft
            if schedulesGroupArchive, entry != nil, conversation.archiveAt == nil {
                outgoing.keptArchiveCleared = true
            }
            guard case .group(let group) = try await pairing.request(entry.map { .updateGroup(id: $0.remote, outgoing) } ?? .createGroup(outgoing)) else {
                throw LinkError("The Hub sent an unexpected answer.")
            }
            if entry == nil {
                // What was said before the Hub's bots joined stays here; the copy starts with only the latest of it.
                let messages = try repository.loadMessages(conversationID: conversation.id)
                do { try await fill(group.id, with: messages) } catch { self.error = error.localizedDescription }
                groups.append(GroupEntry(remote: group.id, conversation: conversation.id, synced: 0,
                                         reactionsSent: messages.flatMap { $0.reactionChanges ?? [] }.map(\.sequence).max(),
                                         effectsSentUpTo: Date(), keptHere: true, sentDraft: draft, keptFrom: messages.count))
                saveGroups()
            } else {
                setGroup(conversation.id) { $0.remote = group.id; $0.sentDraft = draft }
            }
        }
        for entry in groups where entry.keptHere == true && !copies.contains(where: { $0.id == entry.conversation }) {
            try await dropCopy(entry)
        }
        noteGroupMembers()
    }

    /// The Hub listed its copy of a group kept here: one changed there is sent again, one whose record here was lost is
    /// taken up again, and one of a group gone from here goes.
    private func notice(copyOf kept: UUID, _ group: LinkGroup) async throws {
        if let entry = groups.first(where: { $0.remote == group.id }) {
            if entry.sentDraft != group.draft { setGroup(entry.conversation) { $0.sentDraft = nil } }
        } else if groups.contains(where: { $0.conversation == kept && $0.keptHere == true }) {
            setGroup(kept) { $0.remote = group.id; $0.sentDraft = nil }
        } else if try repository.loadConversations().contains(where: { $0.id == kept }) {
            // Taken up again, it sends on only what is said from now; the Hub keeps each message once anyway.
            let messages = try repository.loadMessages(conversationID: kept)
            groups.append(GroupEntry(remote: group.id, conversation: kept, synced: 0,
                                     reactionsSent: messages.flatMap { $0.reactionChanges ?? [] }.map(\.sequence).max(),
                                     effectsSentUpTo: Date(), keptHere: true, keptFrom: messages.count))
            saveGroups()
        } else {
            try await dropCopy(GroupEntry(remote: group.id, conversation: kept, synced: 0))
        }
    }

    /// Keeps a bot here for each one another of the person's devices runs in this Hub's groups, as the Hub lists it, and
    /// takes away those no longer in any. They get no conversation of their own: nobody talks with them from here.
    private func keepElsewhere(_ listed: [LinkGroup]) throws {
        let agents = try repository.loadAgents()
        let standIns = localAgentIDs
        // A bot of this Mac's own is in its groups as itself.
        let own = Set(agents.map(\.id)).subtracting(standIns).subtracting(elsewhere.keys)
        var wanted: [UUID: LinkHostedMember] = [:]
        for group in listed where group.draft.keptAs == nil {
            for member in group.hostedMembers ?? [] where !own.contains(member.id) && !standIns.contains(member.id) {
                wanted[member.id] = member
            }
        }
        for (id, member) in wanted {
            let draft = member.draft
            if let agent = agents.first(where: { $0.id == id }) {
                if agent.displayName != draft.name || agent.publicDescription != draft.publicDescription
                    || agent.avatarSymbolName != draft.avatarSymbolName || agent.avatarColorIndex != draft.avatarColorIndex {
                    _ = try repository.updateAgent(agent, displayName: draft.name, harnessIdentifier: nil, modelIdentifier: nil,
                                                   reasoningEffort: nil, publicDescription: draft.publicDescription,
                                                   avatarSymbolName: draft.avatarSymbolName, avatarColorIndex: draft.avatarColorIndex,
                                                   avatarImageData: agent.avatarImageData)
                }
            } else {
                let created = try repository.createAgent(named: draft.name, publicDescription: draft.publicDescription,
                                                         avatarSymbolName: draft.avatarSymbolName,
                                                         avatarColorIndex: draft.avatarColorIndex, id: id)
                try repository.deleteConversation(id: created.conversation.id)
            }
            elsewhere[id] = member.deviceName
            elsewhereAvailable[id] = member.available
        }
        for id in elsewhere.keys where wanted[id] == nil {
            if let agent = agents.first(where: { $0.id == id }) { try? repository.deleteAgent(agent) }
            elsewhere[id] = nil
            elsewhereAvailable[id] = nil
        }
        try? FileManager.default.createDirectory(at: elsewhereURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(elsewhere).write(to: elsewhereURL, options: .atomic)
    }

    /// Gives the Hub's new copy of a group kept here the group's latest messages, under who wrote them, with their files.
    private func fill(_ remote: UUID, with messages: [ChatMessage]) async throws {
        let standIns = Dictionary(entries.map { ($0.agent, $0.remote) }) { first, _ in first }
        let own = Set(try ownAgents().map(\.id))
        let latest = messages.filter { $0.author != .system }.suffix(Self.keptHistoryCount).compactMap { message -> (ChatMessage, LinkMessage.Author)? in
            switch message.author {
            case .user: return (message, .you)
            case .agent(let id):
                if let remote = standIns[id] { return (message, .bot(remote)) }
                return own.contains(id) || elsewhere[id] != nil ? (message, .bot(id)) : nil
            case .system: return nil
            }
        }
        guard !latest.isEmpty else { return }
        let local = latest[latest.startIndex].0.conversationID
        let files = Dictionary(try repository.loadAttachments(conversationID: local).map { ($0.id, $0) }) { first, _ in first }
        var imported: [LinkImportedMessage] = []
        for (message, author) in latest {
            var sent: [UUID] = []
            for id in message.attachmentIDs ?? [] {
                guard let file = files[id], file.url == nil,
                      FileManager.default.fileExists(atPath: repository.attachmentFileURL(file).path) else { continue }
                try await pairing.upload(repository.attachmentFileURL(file), as: LinkAttachment(
                    id: file.id, filename: file.originalFilename, mediaType: file.mediaType, byteCount: Int(file.byteCount)), to: remote)
                sent.append(id)
            }
            imported.append(LinkImportedMessage(id: message.id, author: author, body: message.body, createdAt: message.createdAt,
                                                attachmentIDs: sent))
        }
        _ = try await pairing.request(.importToKeptGroup(id: remote, messages: imported))
    }

    /// Takes away the Hub's copy of a group kept here. The group here stays.
    private func dropCopy(_ entry: GroupEntry) async throws {
        do {
            _ = try await pairing.request(.deleteGroup(id: entry.remote))
        } catch let failure as LinkError where failure.message == "There is no such group." {
            // Gone already.
        }
        comparingReactions.forget(entry.remote)
        groups.removeAll { $0.remote == entry.remote }
        saveGroups()
    }

    /// The local copies of this Hub's bots' conversations and its groups. A group kept here is this Mac's, though the Hub
    /// holds a copy of it for its bots.
    public var localConversationIDs: [UUID] { threads.map(\.local).filter { !keeps($0) } }

    private var threads: [Thread] {
        entries.map { Thread(remote: $0.remoteConversation, local: $0.conversation, synced: $0.synced, reactionCursor: $0.reactionCursor, background: $0.background) }
            + groups.map { Thread(remote: $0.remote, local: $0.conversation, synced: $0.synced, reactionCursor: $0.reactionCursor, background: $0.background) }
    }

    /// A conversation's ID on the Hub, as the person's other devices know it.
    public func remoteConversation(local id: UUID) -> UUID? { thread(local: id)?.remote }

    /// The local copy of a conversation on the Hub.
    public func localConversation(remote id: UUID) -> UUID? { thread(remote: id)?.local }

    private func thread(remote id: UUID) -> Thread? { threads.first { $0.remote == id } }

    private func thread(local id: UUID) -> Thread? { threads.first { $0.local == id } }

    /// Conversations here where a chat effect may wait on the Hub: it said so, or this Mac was away when it might have.
    @ObservationIgnored private var waitingEffects: Set<UUID> = []

    public func hasWaitingEffect(in conversation: UUID) -> Bool { waitingEffects.contains(conversation) }

    /// Takes the chat effect waiting on the Hub in a conversation here, now that it is in front, so it plays on no
    /// other device. Nil when none waits, or when the Hub cannot be asked now; it is asked again once it says so.
    public func takeEffect(in conversation: UUID) async -> LinkEffect? {
        guard waitingEffects.remove(conversation) != nil, let thread = thread(local: conversation),
              case .effect(let effect)? = try? await pairing.request(.takeEffect(conversationID: thread.remote)) else { return nil }
        return effect
    }

    /// What the bot a stand-in here keeps on the Hub is doing there, as last heard.
    public func phase(ofAgent id: UUID) -> AgentRuntimePhase? { phases[id] }

    /// Why the bot a stand-in here keeps on the Hub does not answer for now, as the Hub last listed it. Nil while it runs,
    /// and from a Hub that does not say.
    public func pause(ofAgent id: UUID) -> LinkBotPause? { pairing.status?.explainsPauses == true ? pauses[id] : nil }

    private func record(_ phase: LinkBotPhase?, ofBot remote: UUID) {
        guard let agent = entries.first(where: { $0.remote == remote })?.agent else { return }
        let phase = phase.flatMap { AgentRuntimePhase(rawValue: $0.rawValue) }
        if phases[agent] != phase { phases[agent] = phase }
    }

    /// How the Hub knows a card in a conversation here, to open what it points at with `pairing`.
    public func source(of attachment: UUID, in conversation: UUID) throws -> LinkSource {
        guard let thread = thread(local: conversation) else { throw LinkError("That conversation is not on this Hub.") }
        return .card(conversationID: thread.remote, attachmentID: attachment)
    }

    /// Whether the Hub finds and fills the sign-in fields of a browser watched live.
    public var signsInToBrowsers: Bool { pairing.status?.signsInToBrowsers == true }

    /// Whether the Hub takes calls with a bot here, as it said when it last listed it.
    public func canCall(agent: UUID) -> Bool { entries.first { $0.agent == agent }?.canCall == true }

    /// Whether a call can start now. A call needs the bot running, unlike a message, which it picks up later: the
    /// Hub in reach, the bot ready or working, and not paused.
    public func canCallNow(agent: UUID) -> Bool {
        Self.canCallNow(canCall: canCall(agent: agent), isConnected: isConnected, phase: phase(ofAgent: agent),
                        isPaused: pause(ofAgent: agent) != nil)
    }

    /// A Hub that does not say how its bot is lets the call be tried.
    public static func canCallNow(canCall: Bool, isConnected: Bool, phase: AgentRuntimePhase?, isPaused: Bool) -> Bool {
        guard canCall, isConnected, !isPaused else { return false }
        switch phase {
        case .offline, .starting, .failed: return false
        default: return true
        }
    }

    /// Calls the bot of a conversation here on the Hub. What happens comes down the channel as
    /// `LinkCallEvent`s among the bot's `LinkCallAudio`, which the person's goes up; cancelling it hangs up.
    /// `answering` names the call the bot placed, as `onCallRinging` gave it, when this answers it.
    public func openCall(in conversation: UUID, answering: UUID? = nil) async throws -> LinkChannel {
        guard let thread = thread(local: conversation) else { throw LinkError("That conversation is not on this Hub.") }
        return try await pairing.channel(.startCall(LinkCallStart(conversationID: thread.remote, answering: answering)))
    }

    /// Declines a call a bot on the Hub placed; the Hub leaves it as declined and stops it ringing everywhere.
    public func declineCall(_ id: UUID) async throws {
        _ = try await pairing.request(.declineCall(id: id))
    }

    /// Where this Hub's noodlets are kept on this Mac.
    public var noodletCache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Noodlets/\(pairing.directory.lastPathComponent)")
    }

    /// The Hub harness a local stand-in runs on.
    public func harness(ofAgent id: UUID) -> HubHarnessChoice? {
        guard let entry = entries.first(where: { $0.agent == id }), entry.owner == nil,
              let agent = try? repository.loadAgents().first(where: { $0.id == id }) else { return nil }
        return HubHarnessChoice(hub: pairing.hub?.key, provider: agent.harnessIdentifier ?? "", profile: entry.profile)
    }

    /// Deletes the local stand-ins, as when leaving the Hub. The bots stay on the Hub.
    public func forgetLocalCopies() {
        // A group kept here stays; the Hub's bots leave it as their stand-ins go.
        for group in groups where group.keptHere != true { try? forget(group) }
        for entry in entries { try? forget(entry) }
        try? keepElsewhere([])
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: groupsURL)
        pendingReactions = []
        try? FileManager.default.removeItem(at: reactionsURL)
        hosting.forgetLocalCopies()
        onChange?()
    }

    public func createBot(_ draft: LinkBotDraft) async throws -> AgentRecord {
        guard case .bot(let bot) = try await pairing.request(.createBot(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        let agent = try adopt(bot)
        onChange?()
        return agent
    }

    /// Asks a bot just made on the Hub to introduce itself in its conversation.
    public func introduce(_ localAgentID: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        guard case .done = try await pairing.request(.introduce(conversationID: entry.remoteConversation)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    public func updateBot(localAgentID: UUID, with draft: LinkBotDraft) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        guard case .bot(let bot) = try await pairing.request(.updateBot(id: entry.remote, draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try apply(bot, to: entry)
        onChange?()
    }

    /// The other people on the Hub, to share a bot with.
    public func people() async throws -> [LinkPerson] {
        try await fetchPeople()
    }

    /// How long the people on the Hub are kept before they are fetched again, in the background.
    nonisolated public static let peopleKeptFor: TimeInterval = 60
    /// How long the owner's phone waits for the people on a Hub not asked before, before leaving it out.
    nonisolated public static let peopleWait: Duration = .seconds(3)
    /// When it is, for keeping the people; tests pass their own.
    @ObservationIgnored public var now: () -> Date = Date.init
    /// The people on the Hub, as last fetched, and when.
    @ObservationIgnored private var keptPeople: (people: [LinkPerson], at: Date)?
    /// The fetch under way, which everyone asking meanwhile waits for.
    @ObservationIgnored private var fetchingPeople: Task<[LinkPerson], Error>?

    /// Fetches the people on the Hub once however many ask at the same time, and keeps them and their names.
    private func fetchPeople() async throws -> [LinkPerson] {
        if let fetchingPeople { return try await fetchingPeople.value }
        let fetch = Task { try await pairing.people() }
        fetchingPeople = fetch
        defer { if fetchingPeople == fetch { fetchingPeople = nil } }
        let people = try await fetch.value
        keptPeople = (people, now())
        peopleNames = Dictionary(people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return people
    }

    /// The people on the Hub at once when kept, fetching newer ones in the background once they are a while
    /// old; otherwise fetched, waiting at most `wait`. A fetch that takes longer is kept for next time.
    private func knownPeople(within wait: Duration) async -> [LinkPerson]? {
        if let kept = keptPeople {
            if now().timeIntervalSince(kept.at) > Self.peopleKeptFor, fetchingPeople == nil {
                Task { _ = try? await fetchPeople() }
            }
            return kept.people
        }
        // Whichever comes first: a task group would wait out the fetch, which goes on to be kept.
        let fetch = Task { try? await fetchPeople() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[LinkPerson]?, Never>) in
            let race = FirstAnswer(continuation)
            Task { @MainActor in race.answer(await fetch.value) }
            Task { @MainActor in
                try? await Task.sleep(for: wait)
                race.answer(nil)
            }
        }
    }

    /// What this Hub is known by to this Mac's own devices, which share its bots through it.
    public var sharingID: String { pairing.hub?.key.spaceKey ?? pairing.directory.lastPathComponent }

    /// A bot on this Mac's sharing on this Hub, for its owner's phone.
    public func sharing(of agent: UUID, within wait: Duration = HubMirror.peopleWait) async throws -> LinkHubSharing {
        guard let people = await knownPeople(within: wait) else { throw LinkError("\(pairing.hub?.name ?? "The Hub") did not answer.") }
        return LinkHubSharing(id: sharingID, name: pairing.hub?.name ?? "Noodle Hub", people: people,
                              sharedWith: hosting.sharedWith(agent: agent))
    }

    /// Shares one of this Mac's user's bots on the Hub with exactly `people`.
    public func share(localAgentID: UUID, with people: [UUID]) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        guard case .bot(let bot) = try await pairing.request(.shareBot(id: entry.remote, people: people)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try apply(bot, to: entry)
        await listPeople()
        onChange?()
    }

    /// Learns the names of the people the bots here are shared with. A Hub that does not answer keeps the last names.
    private func listPeople() async {
        guard entries.contains(where: { !($0.sharedWith ?? []).isEmpty }) else { return }
        _ = try? await fetchPeople()
    }

    /// Whom a bot of this Mac's user is shared with on the Hub.
    /// Whether a bot may make images with the Hub's image models.
    public func imageGeneration(forAgent id: UUID) -> Bool { entries.first { $0.agent == id }?.imageGeneration ?? false }

    /// The Hub's default image model, which its bots with Image Generation use. Nil while it has none.
    public var imageModel: String? { pairing.status?.imageModel }

    public func sharedWith(agent id: UUID) -> [UUID] { entries.first { $0.agent == id }?.sharedWith ?? [] }

    /// The names of the people a bot of this Mac's user is shared with on the Hub.
    public func sharedNames(agent id: UUID) -> [String] { sharedWith(agent: id).compactMap { peopleNames[$0] } }

    /// Whose a bot someone shared with this Mac's user is; nil for their own. They only talk with it.
    public func owner(ofAgent id: UUID) -> String? { entries.first { $0.agent == id }?.owner }

    public func deleteBot(localAgentID: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        _ = try await pairing.request(.deleteBot(id: entry.remote))
        try forget(entry)
        onChange?()
    }

    /// Archives or brings back a bot on the Hub, for every device, and its copy here.
    public func setArchived(_ archived: Bool, localAgentID: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        _ = try await pairing.request(.archive(LinkArchiveChange(id: entry.remote, archived: archived)))
        try repository.setAgentArchived(archived, agentID: localAgentID)
        onChange?()
    }

    /// Whether the Hub can suspend its bots, as its last status said.
    public var suspendsBots: Bool { pairing.status?.suspendsBots == true }

    /// Suspends a bot on the Hub until then, or unsuspends it when nil, for every device, and its copy here.
    public func setSuspended(until: Date?, localAgentID: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        guard suspendsBots else { throw LinkError("This Noodle Hub cannot suspend bots. Update Noodle Hub.") }
        _ = try await pairing.request(.suspend(LinkSuspension(id: entry.remote, until: until)))
        try repository.setAgentSuspended(until: until, agentID: localAgentID)
        onChange?()
    }

    /// Whether the Hub can stop a working bot, as its last status said.
    public var stopsBots: Bool { pairing.status?.stopsBots == true }

    /// Ends the turn a bot on the Hub is working on. The Hub says so in its conversation, which comes here as any message.
    public func stop(localAgentID: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        guard stopsBots else { throw LinkError("This Noodle Hub cannot stop bots. Update Noodle Hub.") }
        _ = try await pairing.request(.stop(botID: entry.remote))
    }

    /// Whether the Hub shows its user their own bots' activity, as its last status said.
    public var showsActivity: Bool { pairing.status?.showsActivity == true }

    /// Follows lines and header changes together, including a switch with no new lines.
    public func followActivity(localAgentID: UUID, show: (LinkActivity) -> Void) async {
        guard let entry = entries.first(where: { $0.agent == localAgentID }), entry.owner == nil, showsActivity else { return }
        await pairing.followActivity(of: entry.remote, take: show)
    }

    public func setArchived(_ archived: Bool, conversation: UUID) async throws {
        guard let entry = groups.first(where: { $0.conversation == conversation }) else { throw LinkError("This group is not on the Hub.") }
        _ = try await pairing.request(.archive(LinkArchiveChange(id: entry.remote, archived: archived)))
        try repository.setConversationArchived(archived, conversationID: conversation)
        onChange?()
    }

    /// When its user pinned each thing in this Hub's space, by its ID on the Hub.
    public var pinDates: [UUID: Date] {
        let dates = entries.map { ($0.remoteConversation, $0.pinnedAt) } + groups.map { ($0.remote, $0.pinnedAt) }
            + computers.map { ($0.id, $0.pinnedAt) } + browsers.map { ($0.id, $0.pinnedAt) } + library.noodlets.map { ($0.id, $0.pinnedAt) }
        return Dictionary(dates.compactMap { id, date in date.map { (id, $0) } }) { first, _ in first }
    }

    /// Whether the Hub can mute groups; an older one cannot.
    public var mutesGroups: Bool { pairing.status?.mutesGroups == true }

    /// Whether the Hub knows Mentions only, for a group and for all of them; an older one only mutes.
    public var notifiesMentions: Bool { pairing.status?.notifiesMentions == true }

    /// How this Hub's groups that keep the default notify its user.
    public var groupNotifications: LinkNotifications { pairing.status?.groupNotifications ?? .all }

    /// The name that mentions this Hub's user, as the Hub lists them.
    public var mentionName: String { pairing.status?.userName ?? pairing.hub?.userName ?? "" }

    /// The local copies of this Hub's groups its user muted.
    public var mutedConversations: Set<UUID> { Set(groups.filter { $0.notifications == .muted }.map(\.conversation)) }

    /// How the local copy of a group on this Hub was set to notify. Nil keeps the default.
    public func notifications(of conversation: UUID) -> LinkNotifications? {
        groups.first { $0.conversation == conversation }?.notifications
    }

    /// Sets how a group notifies, `default` keeping the level for all groups, on the Hub, for every device of its user.
    /// It shows here at once, and goes back when the Hub refuses. A Hub that only mutes takes All Messages for unmuting.
    public func setNotifications(_ level: LinkNotifications, conversation: UUID) async throws {
        guard let entry = groups.first(where: { $0.conversation == conversation }) else { throw LinkError("This group is not on the Hub.") }
        let sent = !notifiesMentions && level != .muted ? .all : level
        let before = entry.notifications
        guard before != (sent == .default ? nil : sent) else { return }
        setNotifications(sent, remote: entry.remote)
        do {
            _ = try await pairing.request(.setNotifications(LinkNotificationsChange(conversationID: entry.remote, notifications: sent)))
        } catch {
            setNotifications(before, remote: entry.remote)
            throw error
        }
    }

    /// Sets how this Hub's groups that keep the default notify its user, for every device.
    public func setGroupNotifications(_ level: LinkNotifications) async throws {
        defer { groups.forEach { onNotificationsChanged?($0.conversation) } }
        try await pairing.setGroupNotifications(level)
    }

    private func setNotifications(_ level: LinkNotifications?, remote id: UUID) {
        let kept = level == .default ? nil : level
        guard let index = groups.firstIndex(where: { $0.remote == id }), groups[index].notifications != kept else { return }
        groups[index].notifications = kept
        saveGroups()
        onNotificationsChanged?(groups[index].conversation)
    }

    public func setPinnedAt(_ date: Date?, of id: UUID) {
        if let index = entries.firstIndex(where: { $0.remoteConversation == id }), entries[index].pinnedAt != date {
            entries[index].pinnedAt = date
            save()
        }
        if let index = groups.firstIndex(where: { $0.remote == id }), groups[index].pinnedAt != date {
            groups[index].pinnedAt = date
            saveGroups()
        }
        if let index = computers.firstIndex(where: { $0.id == id }) { computers[index].pinnedAt = date }
        if let index = browsers.firstIndex(where: { $0.id == id }) { browsers[index].pinnedAt = date }
        library.setPinnedAt(date, of: id)
    }

    /// Whether the Hub's groups may hold this Mac's own bots beside the Hub's, as its last status said.
    public var hostsGroupMembers: Bool { pairing.status?.hostsGroupMembers == true }

    /// An older Hub would accept the edit but silently lose the time limit.
    public var schedulesGroupArchive: Bool { pairing.status?.schedulesGroupArchive == true }

    private func checkSchedule(_ schedule: LinkGroupArchiveSchedule?) throws {
        if schedule != nil && !schedulesGroupArchive {
            throw LinkError("Update Noodle Hub to archive groups automatically.")
        }
    }

    /// Makes a group on the Hub of bots kept there, by their local stand-ins, and of this Mac's own bots, which run here
    /// and take part from here; and its local copy.
    public func createGroup(named name: String, publicDescription: String, agentIDs: [UUID],
                            archiveSchedule: LinkGroupArchiveSchedule? = nil) async throws -> BotConversation {
        try checkSchedule(archiveSchedule)
        var draft = LinkGroupDraft(name: name, publicDescription: publicDescription, botIDs: try await remoteBots(agentIDs))
        draft.archiveSchedule = archiveSchedule
        guard case .group(let group) = try await pairing.request(.createGroup(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        let conversation = try adopt(group)
        noteGroupMembers()
        onChange?()
        return conversation
    }

    public func updateGroup(_ conversation: UUID, named name: String, publicDescription: String, agentIDs: [UUID],
                            lead: UUID?, archiveSchedule: LinkGroupArchiveSchedule? = nil) async throws {
        try checkSchedule(archiveSchedule)
        guard let entry = groups.first(where: { $0.conversation == conversation && $0.keptHere != true }) else { throw LinkError("This group is not on the Hub.") }
        let bots = try await remoteBots(agentIDs)
        var leadID: UUID?
        if let lead { leadID = try await remoteBots([lead]).first }
        var draft = LinkGroupDraft(name: name, publicDescription: publicDescription, botIDs: bots, leadID: leadID)
        draft.archiveSchedule = archiveSchedule
        try await saveGroup(draft, for: entry)
    }

    /// Keep the Hub's current membership and lead when extending from a reminder.
    public func keepLonger(_ conversation: UUID, warning: UUID, schedule: LinkGroupArchiveSchedule) async throws {
        try checkSchedule(schedule)
        guard let entry = groups.first(where: { $0.conversation == conversation && $0.keptHere != true }),
              case .groups(let listed) = try await pairing.request(.groups),
              let group = listed.first(where: { $0.id == entry.remote }), group.archivedAt == nil,
              group.archiveAt != nil, group.archiveWarningID == warning else {
            throw LinkError("This group’s time limit has changed. Check Group Info.")
        }
        var draft = group.draft
        draft.archiveSchedule = schedule
        try await saveGroup(draft, for: entry)
    }

    private func saveGroup(_ draft: LinkGroupDraft, for entry: GroupEntry) async throws {
        guard case .group(let group) = try await pairing.request(.updateGroup(id: entry.remote, draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try apply(group, to: entry)
        noteGroupMembers()
        onChange?()
    }

    /// Deletes a group here and on the Hub. Its bots stay.
    public func deleteGroup(_ conversation: UUID) async throws {
        guard let entry = groups.first(where: { $0.conversation == conversation }) else { throw LinkError("This group is not on the Hub.") }
        _ = try await pairing.request(.deleteGroup(id: entry.remote))
        try forget(entry)
        onChange?()
    }

    /// The bots' IDs on the Hub: a stand-in's, or this Mac's own bot's, which is kept there under its own first.
    private func remoteBots(_ agentIDs: [UUID]) async throws -> [UUID] {
        var remote: [UUID] = []
        for id in agentIDs {
            if let entry = entries.first(where: { $0.agent == id }) {
                remote.append(entry.remote)
                continue
            }
            // Another device's bot keeps its ID; that device keeps it on the Hub.
            if elsewhere[id] != nil {
                remote.append(id)
                continue
            }
            guard let agent = try ownAgents().first(where: { $0.id == id }) else { throw LinkError("A bot in this group is not on this Hub.") }
            guard hostsGroupMembers else {
                throw LinkError("\(pairing.hub?.name ?? "This Noodle Hub") cannot have \(agent.displayName) in its groups. Update Noodle Hub.")
            }
            try await hosting.publishForGroups(agent)
            remote.append(id)
        }
        return remote
    }

    /// This Mac's own bots: not stand-ins of this Hub's. Such a bot keeps its ID on the Hub.
    private func ownAgents() throws -> [AgentRecord] {
        let elsewhere = remoteAgentIDs
        return try repository.loadAgents().filter { !elsewhere.contains($0.id) }
    }

    /// This Mac's own bots in a group here, which run here and take part on the Hub from here.
    private func ownMembers(of thread: Thread, among copies: [BotConversation]? = nil) -> [UUID] {
        guard groups.contains(where: { $0.conversation == thread.local }),
              let copy = (copies ?? (try? repository.loadConversations()))?.first(where: { $0.id == thread.local }) else { return [] }
        let elsewhere = remoteAgentIDs
        return copy.participantIDs.filter { !elsewhere.contains($0) }
    }

    /// Tells `hosting` which of this Mac's bots are in groups here, which keep them on the Hub.
    private func noteGroupMembers() {
        let copies = (try? repository.loadConversations()) ?? []
        hosting.groupMembers = Set(threads.flatMap { ownMembers(of: $0, among: copies) })
    }

    /// Adds a connection on the Hub, or changes one. It reaches no bot until assigned.
    @discardableResult public func saveConnection(_ draft: LinkConnectionDraft) async throws -> LinkConnection {
        guard case .connection(let saved) = try await pairing.request(.saveConnection(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try await syncConnections()
        return saved
    }

    public func deleteConnection(_ id: UUID) async throws {
        _ = try await pairing.request(.deleteConnection(id: id))
        try await syncConnections()
    }

    /// The Hub connections a bot kept there may use, by its local stand-in.
    public func connectionIDs(forAgent id: UUID) -> Set<UUID> {
        guard let entry = entries.first(where: { $0.agent == id }) else { return [] }
        return Set(connections.filter { $0.botIDs.contains(entry.remote) }.map(\.id))
    }

    public func assignConnections(_ ids: Set<UUID>, toAgent id: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == id }) else { throw LinkError("That bot is not on this Hub.") }
        _ = try await pairing.request(.assignConnections(botID: entry.remote, connectionIDs: ids.sorted { $0.uuidString < $1.uuidString }))
        try await syncConnections()
    }

    private func toolOwner(_ request: ToolRequest) throws -> UUID {
        guard let entry = entries.first(where: { $0.agent == request.botID }), entry.owner == nil else {
            throw LinkError("Only this bot’s owner can answer.")
        }
        return entry.remote
    }

    public func toolOptions(_ request: ToolRequest) async throws -> LinkToolRequestOptions {
        let bot = try toolOwner(request)
        guard case .toolRequestOptions(let options) = try await pairing.request(.toolRequestOptions(botID: bot, requestID: request.id)),
              try toolOwner(request) == bot else { throw LinkError("This tool request is unavailable.") }
        return options
    }

    public func answer(_ request: ToolRequest, connection: UUID?) async throws {
        let bot = try toolOwner(request)
        guard case .done = try await pairing.request(.answerToolRequest(botID: bot, requestID: request.id, connectionID: connection)) else {
            throw LinkError("The Hub could not answer this request.")
        }
    }

    @ObservationIgnored private var signingInForCard: Set<UUID> = []
    @ObservationIgnored private var cardBrowsers: [UUID: Task<Void, Never>] = [:]

    /// A cancellation can happen while this Mac is offline. Remember only the
    /// fresh drafts we created, and retry their cleanup on the next connection.
    @ObservationIgnored private var abandonedDrafts: [UUID: LinkConnectionDraft] = [:]

    private func discardDraft(_ draft: LinkConnectionDraft) async throws {
        try await syncConnections()
        if let account = connections.first(where: { $0.id == draft.id }),
           account.draft == draft, account.botIDs.isEmpty, !account.signedIn {
            try await deleteConnection(draft.id)
        }
        abandonedDrafts[draft.id] = nil
    }

    /// A Hub accepts sign-in before the browser opens. Only its later confirmation
    /// for this new account can complete the request.
    public func signInForRequest(_ request: ToolRequest, preset: LinkToolPreset, redirect: URL) async throws -> UUID {
        _ = try toolOwner(request)
        guard request.catalogueID == preset.id else { throw LinkError("This tool is no longer available.") }
        for draft in abandonedDrafts.values where draft.endpoint == preset.endpoint {
            try await discardDraft(draft)
        }
        try Task.checkCancellation()
        let id = UUID()
        var name = preset.name
        var number = 1
        while connections.contains(where: { $0.draft.name == name }) {
            number += 1
            name = "\(preset.name) \(number)"
        }
        let draft = LinkConnectionDraft(id: id, name: name, endpoint: preset.endpoint,
                                        description: preset.summary, instructions: preset.instructions)
        do {
            _ = try await saveConnection(draft)
            try Task.checkCancellation()
            try await waitForSignIn(id, request: request, redirect: redirect)
            return id
        } catch {
            // The caller may already be cancelled. Finish cleanup independently.
            abandonedDrafts[id] = draft
            await Task { try? await self.discardDraft(draft) }.value
            throw error
        }
    }

    private func waitForSignIn(_ id: UUID, request: ToolRequest, redirect: URL) async throws {
        signingInForCard.insert(id)
        defer {
            signingInForCard.remove(id)
            cardBrowsers.removeValue(forKey: id)?.cancel()
        }
        try await signIn(id, redirect: redirect)
        let deadline = ContinuousClock.now + .seconds(300)
        while .now < deadline && Date() < request.expiresAt {
            try Task.checkCancellation()
            guard signingInForCard.contains(id) else { throw CancellationError() }
            guard let account = connections.first(where: { $0.id == id }) else { throw LinkError("This connection was removed.") }
            if let problem = account.problem { throw LinkError(problem) }
            if account.signedIn { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw LinkError("Sign-in timed out. Try again.")
    }

    /// Asks the Hub to sign a connection in; its page opens through `onSignInPage`.
    public func signIn(_ id: UUID, redirect: URL) async throws {
        try await pairing.signIn(connectionID: id, redirect: redirect)
    }

    /// The files of one of this user's computers on the Hub, to browse from here.
    public func files(of computer: UUID) -> HubComputerFiles { HubComputerFiles(computer: computer, on: pairing) }

    /// A shell of this user's own in one of their computers on the Hub.
    public func terminal(on computer: UUID) -> HubComputerTerminal { HubComputerTerminal(computer: computer, on: pairing) }

    public func computerTemplates() async throws -> [LinkComputerTemplate] {
        guard case .computerTemplates(let templates) = try await pairing.request(.computerTemplates) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return templates
    }

    /// Makes a computer on the Hub, which may first download its image. Needs `run` to be
    /// following the Hub, which says when the computer is ready.
    public func createComputer(_ draft: LinkComputerDraft) async throws -> LinkComputer {
        let id = UUID()
        let made = try await withCheckedThrowingContinuation { continuation in
            making[id] = continuation
            Task {
                do { _ = try await pairing.request(.createComputer(requestID: id, draft)) }
                catch { making.removeValue(forKey: id)?.resume(throwing: error) }
            }
        }
        try await syncComputers()
        return made
    }

    public func updateComputer(_ id: UUID, with draft: LinkComputerDraft) async throws -> LinkComputer {
        guard case .computer(let changed) = try await pairing.request(.updateComputer(id: id, draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try await syncComputers()
        return changed
    }

    public func deleteComputer(_ id: UUID) async throws {
        _ = try await pairing.request(.deleteComputer(id: id))
        try await syncComputers()
    }

    /// The Hub computers a bot kept there may use, by its local stand-in.
    public func computerIDs(forAgent id: UUID) -> Set<UUID> {
        guard let entry = entries.first(where: { $0.agent == id }) else { return [] }
        return Set(computers.filter { $0.botIDs.contains(entry.remote) }.map(\.id))
    }

    public func assignComputers(_ ids: Set<UUID>, toAgent id: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == id }) else { throw LinkError("That bot is not on this Hub.") }
        _ = try await pairing.request(.assignComputers(botID: entry.remote, computerIDs: ids.sorted { $0.uuidString < $1.uuidString }))
        try await syncComputers()
    }

    public func createBrowser(_ draft: LinkBrowserDraft) async throws -> LinkBrowser {
        guard case .browser(let made) = try await pairing.request(.createBrowser(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try await syncBrowsers()
        return made
    }

    /// Whether the Hub and the person's plan include computers; one from before it could say includes them.
    public var offersComputers: Bool { pairing.status?.offersComputers != false }
    /// Whether the Hub and the person's plan include browsers; one from before it could say includes them.
    public var offersBrowsers: Bool { pairing.status?.offersBrowsers != false }
    /// Whether the Hub and the person's plan include noodlets; one from before it could say includes them.
    public var offersNoodlets: Bool { pairing.status?.offersNoodlets != false }

    /// Whether `link` may still open: not when its computer or browser is known to be gone from the Hub, or the Hub
    /// leaves out what it is.
    public func offers(_ link: CompanionLink) -> Bool {
        switch link {
        case .computer(let id, _, _): offersComputers && keptComputers.mayHave(id)
        case .browser(let id, _): offersBrowsers && keptBrowsers.mayHave(id)
        case .noodlet: offersNoodlets
        }
    }

    /// Lists this Mac's user's computers on the Hub again. Throws for a Hub that keeps none or cannot list them now.
    public func refreshComputers() async throws { try await syncComputers() }

    /// Lists this Mac's user's browsers on the Hub again. Throws for a Hub that keeps none or cannot list them now.
    public func refreshBrowsers() async throws { try await syncBrowsers() }

    /// The local stand-in of one of this Mac's user's bots on the Hub.
    public func localAgentID(remote id: UUID) -> UUID? { entries.first { $0.remote == id }?.agent }

    public func updateBrowser(_ id: UUID, with draft: LinkBrowserDraft) async throws -> LinkBrowser {
        guard case .browser(let changed) = try await pairing.request(.updateBrowser(id: id, draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try await syncBrowsers()
        return changed
    }

    public func deleteBrowser(_ id: UUID) async throws {
        _ = try await pairing.request(.deleteBrowser(id: id))
        try await syncBrowsers()
    }

    /// The Hub browsers a bot kept there may use, by its local stand-in.
    public func browserIDs(forAgent id: UUID) -> Set<UUID> {
        guard let entry = entries.first(where: { $0.agent == id }) else { return [] }
        return Set(browsers.filter { $0.botIDs.contains(entry.remote) }.map(\.id))
    }

    public func assignBrowsers(_ ids: Set<UUID>, toAgent id: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == id }) else { throw LinkError("That bot is not on this Hub.") }
        _ = try await pairing.request(.assignBrowsers(botID: entry.remote, browserIDs: ids.sorted { $0.uuidString < $1.uuidString }))
        try await syncBrowsers()
    }

    private func syncBrowsers() async throws {
        guard case .browsers(let listed) = try await pairing.request(.browsers) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        await pairing.fetchPictures(listed)
        browsers = pairing.keptPictures(listed)
        keptBrowsers.listed(listed.map(\.id))
    }

    private func syncComputers() async throws {
        guard case .computers(let listed) = try await pairing.request(.computers) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        await pairing.fetchPictures(listed)
        computers = pairing.keptPictures(listed)
        keptComputers.listed(listed.map(\.id))
    }

    private func syncConnections() async throws {
        guard case .connections(let listed) = try await pairing.request(.connections) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        await pairing.fetchPictures(listed)
        connections = pairing.keptPictures(listed)
    }

    private func openSignInPage(_ id: UUID, url: URL) async {
        do {
            guard pairing.takeSignInPage(for: id, url: url) else {
                throw LinkError("Noodle did not open a sign-in page it had not asked for.")
            }
            guard let connection = connections.first(where: { $0.id == id }), let onSignInPage else {
                throw LinkError("This Mac cannot open that sign-in.")
            }
            let callback = try await onSignInPage(connection, url)
            try Task.checkCancellation()
            _ = try await pairing.request(.finishSignIn(connectionID: id, callback: callback))
        } catch {
            signingInForCard.remove(id)
            if Task.isCancelled { return }
            self.error = error.localizedDescription
        }
    }

    /// Brings bots and messages up to date with the Hub, and sends what is waiting here.
    public func sync() async {
        do {
            var cursors = try await syncBots()
            do { cursors.merge(try await syncGroups()) { _, group in group } } catch {
                // A Hub from before groups says it does not know the request; it has none to copy.
            }
            try await keepCopies()
            // After the groups, whose conversations tasks may be in.
            copyTasks()
            // Effects sent while this Mac was away were heard of by nobody here, whatever else fails to sync.
            waitingEffects.formUnion(threads.map(\.local))
            try await syncConnections()
            for draft in abandonedDrafts.values { try? await discardDraft(draft) }
            try await syncComputers()
            try await syncBrowsers()
            // The app that lists noodlets may not answer; messages come all the same.
            try? await library.refresh()
            for thread in threads { try await syncMessages(thread.remote, reconnecting: true) }
            // Files earlier versions downloaded with every message go too, past the limit.
            await dropOldFiles()
            try await sendPending()
            try await sendOwnReplies()
            try await sendPersonReactions(using: pairing.response(to:))
            try await sendOwnReactionsAndEffects()
            try await sendOwnDeliveries()
            try await refreshReactions(cursors)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Sends messages written here that the Hub does not have yet.
    public func setOwnerAway(_ away: LinkOwnerAway?) async throws {
        guard case .ownerAway = try await pairing.request(.setOwnerAway(away)) else {
            throw LinkError("The Hub could not change Away mode.")
        }
    }

    /// Also sends what this Mac's own bots said in groups here.
    public func pushPending() async {
        do {
            try await sendPending()
            try await sendOwnReplies()
            try await sendPersonReactions(using: pairing.response(to:))
            try await sendOwnReactionsAndEffects()
            try await sendOwnDeliveries()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Keeps a stream open to the Hub and follows what it pushes, reconnecting until cancelled.
    public func run() async {
        // This Mac's own bots take part through the same stream.
        let hosted = Task { await hosting.run() }
        let relayed = Task { await relayOwnReactionsAndEffects() }
        defer { hosted.cancel(); relayed.cancel() }
        await pairing.follow(backoff: HubBackoff(longest: .seconds(60), jitter: { 1 })) { [self] in
            var opened = false
            do {
                let events = try await pairing.subscribe()
                pairing.refreshOpenNoodlets()
                isConnected = true
                hosting.isConnected = true
                opened = true
                await sync()
                for try await event in events {
                    hosting.heard(event)
                    switch event {
                    case .botsChanged:
                        let cursors = try await syncBots()
                        try await refreshReactions(cursors)
                    case .groupsChanged:
                        let cursors = try await syncGroups()
                        try await refreshReactions(cursors)
                        try await keepCopies()
                    case .conversationChanged(let id, _):
                        try await syncMessages(id)
                    case .connectionsChanged:
                        try await syncConnections()
                    case .computersChanged:
                        try await syncComputers()
                    case .browsersChanged:
                        try await syncBrowsers()
                    case .noodletDataChanged(let id, let path, let personal, let pageID):
                        pairing.noodletDataChanged(id, path: path, personal: personal, pageID: pageID)
                    case .noodletsChanged:
                        try await library.refresh()
                    // Surfaces have their own streams.
                    case .surfaceOpened, .surfaceFailed, .surfaceControls:
                        break
                    case .computerCreated(let id, let computer, let error):
                        if let computer { making.removeValue(forKey: id)?.resume(returning: computer) }
                        else { making.removeValue(forKey: id)?.resume(throwing: LinkError(error ?? "The Hub could not make the computer.")) }
                    case .signInPage(let id, let url):
                        // The person may take minutes in the browser; other events keep flowing meanwhile.
                        let browser = Task { await openSignInPage(id, url: url) }
                        if signingInForCard.contains(id), cardBrowsers[id] == nil { cardBrowsers[id] = browser }
                    case .botPhase(let bot, let phase):
                        record(phase, ofBot: bot)
                    case .hostedNote(let bot, let note):
                        // This Mac's own bots keep their IDs on the Hub.
                        if try ownAgents().contains(where: { $0.id == bot }) { onNote?(bot, note) }
                    case .hostedDecision(let decision):
                        // Other events keep flowing while the noodlet takes it.
                        Task { await hosting.decide(decision) }
                    case .hostedApprovalDecision(let decision):
                        Task { await hosting.decide(decision) }
                    case .messageChanged(let message):
                        if message.call != nil { try await syncMessages(message.conversationID) } else { try await copyChanges(of: message) }
                    case .usersChanged:
                        usersChanges += 1
                    case .effectWaiting(let id):
                        if let thread = thread(remote: id) { waitingEffects.insert(thread.local) }
                    case .readChanged(let id, let upTo):
                        if let thread = thread(remote: id) { onRead?(thread.local, upTo) }
                    case .pinChanged(let id, let pinnedAt):
                        setPinnedAt(pinnedAt, of: id)
                    case .notificationsChanged(let id, let level):
                        setNotifications(level, remote: id)
                    case .groupNotificationsChanged(let level):
                        pairing.groupNotificationsChanged(to: level)
                        groups.forEach { onNotificationsChanged?($0.conversation) }
                    case .backgroundChanged(let id, let background):
                        // One that cannot be fetched now is tried again at the next sync.
                        try? await copyBackground(background, of: id)
                    case .callRinging(let call):
                        guard let agent = entries.first(where: { $0.remote == call.botID })?.agent,
                              let thread = thread(remote: call.conversationID) else { break }
                        onCallRinging?(AgentCallRequest(id: call.id, agentID: agent, conversationID: thread.local, reason: call.reason,
                                                        requestedAt: Date(), expiresAt: Date().addingTimeInterval(call.secondsLeft)))
                    case .callStopped(let id):
                        onCallStopped?(id)
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            isConnected = false
            hosting.isConnected = false
            return opened
        }
        isConnected = false
        hosting.isConnected = false
    }

    private func syncBots() async throws -> [UUID: LinkReactionCursor] {
        guard case .bots(let listed) = try await pairing.request(.bots) else { throw LinkError("The Hub sent an unexpected answer.") }
        await pairing.fetchPictures(listed)
        let bots = pairing.keptPictures(listed)
        listedTasks = Dictionary(bots.map { ($0.id, $0.tasks) }, uniquingKeysWith: { first, _ in first })
        listedApprovals = Dictionary(bots.map { ($0.id, $0.approvals) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for bot in bots {
            if let entry = entries.first(where: { $0.remote == bot.id }) {
                if try apply(bot, to: entry) { changed = true }
            } else {
                _ = try adopt(bot)
                changed = true
            }
        }
        for entry in entries where !bots.contains(where: { $0.id == entry.remote }) {
            try forget(entry)
            changed = true
        }
        for bot in bots { record(bot.phase, ofBot: bot.id) }
        // After new bots are in, so theirs are found too.
        shares = Dictionary(bots.compactMap { bot in
            entries.first { $0.remote == bot.id }.map { entry in (entry.agent, bot.shares.map { PrivateShare($0, conversationID: entry.conversation) }) }
        }, uniquingKeysWith: { first, _ in first })
        let paused = Dictionary(bots.compactMap { bot in
            entries.first { $0.remote == bot.id }.flatMap { entry in bot.pause.map { (entry.agent, $0) } }
        }, uniquingKeysWith: { first, _ in first })
        if pauses != paused { pauses = paused }
        await listPeople()
        if changed { onChange?() }
        for bot in bots { if let background = bot.background { try? await copyBackground(background, of: bot.conversationID) } }
        for bot in bots {
            if let upTo = bot.readUpTo, let entry = entries.first(where: { $0.remote == bot.id }) { onRead?(entry.conversation, upTo) }
        }
        var cursors = [UUID: LinkReactionCursor]()
        for item in bots { cursors[item.conversationID] = item.reactionCursor }
        return cursors
    }

    /// Puts each bot's tasks, as last listed, beside its copy here, in this Mac's conversations and bots.
    private func copyTasks() {
        for entry in entries {
            var changed = false
            let tasks = (listedTasks[entry.remote] ?? []).map { task in
                AgentTask(id: task.id, title: task.title, state: task.state == .waiting ? .waiting : .open,
                          conversationID: localConversation(remote: task.conversationID) ?? entry.conversation,
                          waitingOn: task.waitingOn.map { waiting in
                              switch waiting {
                              case .you: .user
                              case .bot(let bot): .agent(entries.first { $0.remote == bot }?.agent ?? bot)
                              }
                          },
                          // A Hub that does not send when the task began leaves its last change in its place.
                          note: task.note, createdAt: task.createdAt ?? task.updatedAt, updatedAt: task.updatedAt,
                          priority: task.priority.flatMap { AgentTask.Priority(rawValue: $0.rawValue) },
                          // Messages keep their IDs here, so it lands on the same message.
                          messageID: task.messageID)
            }
            if (try? repository.replaceTasks(agentID: entry.agent, with: tasks)) == true { changed = true }
            // The Hub runs a held call and keeps how it ended; here they show only while they wait.
            let approvals = (listedApprovals[entry.remote] ?? []).map { approval in
                AgentApproval(id: approval.id, conversationID: localConversation(remote: approval.conversationID) ?? entry.conversation,
                              provider: "", providerTitle: approval.providerTitle, tool: approval.tool,
                              toolDescription: approval.toolDescription, input: approval.input, reason: approval.reason,
                              createdAt: approval.createdAt)
            }
            if (try? repository.replaceApprovals(agentID: entry.agent, with: approvals)) == true { changed = true }
            if changed { onBotChanged?(entry.agent) }
        }
    }

    /// The user's decision on a call a bot on the Hub holds. The Hub runs it and wakes the bot; its list here follows.
    public func decideApproval(_ id: UUID, localAgentID: UUID, approve: Bool) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        _ = try await pairing.request(.decideApproval(LinkApprovalDecision(botID: entry.remote, approvalID: id, approve: approve)))
        listedApprovals[entry.remote]?.removeAll { $0.id == id }
        copyTasks()
    }

    /// Shares with a bot on the Hub privately, or answers its request; the Hub keeps it and wakes the bot.
    public func share(_ contents: [PrivateShareContent], localAgentID: UUID, answering request: UUID? = nil, note: String? = nil,
                      for expiry: PrivateShare.Expiry) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        try await pairing.share(contents.map { content in
            (content.name, content.kind == .file ? .file(name: content.filename ?? content.name, content.data) : .secret(String(decoding: content.data, as: UTF8.self)))
        }, with: entry.remote, answering: request, note: note, for: LinkShare.Expiry(rawValue: expiry.rawValue) ?? .hour)
    }

    public func endShare(_ id: UUID, localAgentID: UUID) async throws {
        guard let entry = entries.first(where: { $0.agent == localAgentID }) else { throw LinkError("This bot is not on the Hub.") }
        try await pairing.endShare(id, of: entry.remote)
    }

    private func syncGroups() async throws -> [UUID: LinkReactionCursor] {
        guard case .groups(let listed) = try await pairing.request(.groups) else { throw LinkError("The Hub sent an unexpected answer.") }
        try keepElsewhere(listed)
        var changed = false
        for group in listed {
            if let kept = group.draft.keptAs {
                try await notice(copyOf: kept, group)
                continue
            }
            if let entry = groups.first(where: { $0.remote == group.id }) {
                if try apply(group, to: entry) { changed = true }
                setPinnedAt(group.pinnedAt, of: group.id)
                setNotifications(group.notifications, remote: group.id)
            } else {
                _ = try adopt(group, filling: true)
                changed = true
            }
        }
        for entry in groups where !listed.contains(where: { $0.id == entry.remote }) {
            // A copy of a group kept here went on the Hub; the group stays, and gets a copy again.
            if entry.keptHere == true {
                comparingReactions.forget(entry.remote)
                groups.removeAll { $0.remote == entry.remote }
                saveGroups()
                continue
            }
            try forget(entry)
            changed = true
        }
        noteGroupMembers()
        if changed { onChange?() }
        for group in listed { if let background = group.background { try? await copyBackground(background, of: group.id) } }
        for group in listed {
            if let upTo = group.readUpTo, let entry = groups.first(where: { $0.remote == group.id }) { onRead?(entry.conversation, upTo) }
        }
        var cursors = [UUID: LinkReactionCursor]()
        for item in listed { cursors[item.id] = item.reactionCursor }
        return cursors
    }

    /// This Mac's user read a conversation here, up to its latest message the Hub has; their other devices show it read.
    public func markRead(conversation id: UUID) async {
        guard let thread = thread(local: id),
              let latest = try? await repository.readMessages(conversationID: id)
                .last(where: { $0.author != .user || $0.delivery != .queued || acknowledged.contains($0.id) }) else { return }
        do {
            _ = try await pairing.request(.markRead(LinkReadMark(conversationID: thread.remote, messageID: latest.id)))
        } catch {
            // A Hub from before read state was shared says it does not know the request; the Mac keeps its own.
        }
    }

    /// Makes a conversation's background here the Hub's, fetching its file once until it changes.
    private func copyBackground(_ background: LinkBackground, of remote: UUID) async throws {
        guard let thread = thread(remote: remote), thread.background != background, !sharingBackgrounds.contains(remote) else { return }
        if let media = background.media {
            // Only a name a Hub gives becomes a file here.
            guard let filename = background.mediaFilename else { throw LinkError("The Hub sent a background this Noodle cannot use.") }
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-background-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let file = staging.appendingPathComponent(filename)
            try await pairing.downloadBackground(media, of: remote, compact: false, to: file)
            try repository.setBackground(conversationID: thread.local, file: try await PreparedBackgroundFile.prepare(file))
        } else {
            try repository.setBackground(conversationID: thread.local, preset: background.preset.flatMap(ConversationBackgroundPreset.init(rawValue:)))
        }
        setBackground(background, in: remote)
        onBackgroundChanged?(thread.local)
    }

    /// Sends the background a conversation here has to the Hub, for every device. A Hub that does
    /// not keep backgrounds leaves this Mac's own.
    public func shareBackground(conversation id: UUID) async {
        guard let thread = thread(local: id), let background = try? repository.loadBackground(conversationID: id) else { return }
        sharingBackgrounds.insert(thread.remote)
        defer { sharingBackgrounds.remove(thread.remote) }
        do {
            let kept: LinkBackground
            if let file = repository.backgroundImageURL(background, conversationID: id) {
                kept = try await pairing.uploadBackground(file, to: thread.remote)
            } else {
                guard case .background(let answer) = try await pairing.request(.setBackground(
                    LinkBackgroundChoice(conversationID: thread.remote, preset: background.preset?.rawValue))) else {
                    throw LinkError("The Hub sent an unexpected answer.")
                }
                kept = answer
            }
            setBackground(kept, in: thread.remote)
            error = nil
        } catch let failure as LinkError where failure.message == LinkProtocol.unknownRequest {
            // An older Hub.
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func setBackground(_ background: LinkBackground, in remote: UUID) {
        if let entry = entries.first(where: { $0.remoteConversation == remote }) {
            update(entry.remote) { $0.background = background }
        } else if let index = groups.firstIndex(where: { $0.remote == remote }), groups[index].background != background {
            groups[index].background = background
            saveGroups()
        }
    }

    /// Copies what is new on the Hub a page at a time, so no answer grows with the conversation.
    private func syncMessages(_ remote: UUID, reconnecting: Bool = false) async throws {
        guard var thread = thread(remote: remote) else { return }
        var revisitCards = reconnecting
        while true {
            let page = try await syncPage(thread, revisitCards: revisitCards)
            revisitCards = false
            guard let next = self.thread(remote: remote),
                  next.synced > thread.synced, next.synced < page.count, page.messages.count > 0 else { return }
            thread = next
        }
    }

    private func syncPage(_ thread: Thread, revisitCards: Bool) async throws -> LinkMessages {
        guard case .messages(let page) = try await pairing.request(.messagePage(LinkMessagePage(
            conversationID: thread.remote, after: thread.synced, limit: 100))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        // The transcript is read and the page written off the main actor, once per page: a long history is thousands
        // of messages, and each read or write is the whole transcript.
        let repository = repository, local = thread.local
        let stamp = repository.messagesStamp(conversationID: local)
        let existing = try await repository.readMessages(conversationID: local)
        if revisitCards { try await refreshToolRequests(in: thread, messages: existing) }
        var known = Set(existing.map(\.id))
        var copies: [ChatMessage] = []
        var delivered: Set<UUID> = []
        var latest: Date?
        // This Mac's own bots in a group read its files here, so those come down at once.
        let members = ownMembers(of: thread)
        let own = Set(((try? ownAgents()) ?? []).map(\.id))
        let filling = groups.first { $0.conversation == thread.local }?.filling == true
        // In a group kept here, the Hub's copy brings back only its own bots' messages: never the person's, this Mac's
        // bots' or its notices, which the group here has or does not need.
        let kept = keeps(thread.local)
        let keptMembers = kept ? Set(((try? repository.loadConversations()) ?? []).first { $0.id == thread.local }?.participantIDs ?? []) : []
        var arrived: [ChatMessage] = []
        for message in page.messages {
            acknowledged.insert(message.id)
            if message.author == .you, message.delivered { delivered.insert(message.id) }
            if known.contains(message.id), let call = message.call {
                // A call's card gets what was said when the call ends.
                _ = try? repository.finishVoiceCall(messageID: message.id, conversationID: thread.local,
                                                    lines: callRecord(call).lines, endedAt: call.endedAt ?? Date())
                continue
            }
            guard !known.contains(message.id) else { continue }
            let author: MessageAuthor
            switch message.author {
            case .you:
                guard !kept else { continue }
                author = .user
            case .bot(let bot):
                if let standIn = entries.first(where: { $0.remote == bot })?.agent {
                    guard !kept || keptMembers.contains(standIn) else { continue }
                    author = .agent(standIn)
                } else if elsewhere[bot] != nil {
                    // A bot another of the person's devices runs, in a group of the Hub's.
                    guard !kept else { continue }
                    author = .agent(bot)
                } else if own.contains(bot) {
                    // This Mac's own bots' replies are here already; anything else under their names is the Hub's.
                    guard filling else { continue }
                    author = .agent(bot)
                } else {
                    guard !kept else { continue }
                    // A bot since deleted on the Hub keeps its ID, as a deleted bot's messages do here.
                    author = .agent(bot)
                }
            case .system:
                guard !kept else { continue }
                author = .system
            }
            // The bots in a group here read its files here, so those come down at once.
            try await fetchMissing(message.attachments, into: thread, all: !members.isEmpty || kept)
            var copy = ChatMessage(id: message.id, conversationID: thread.local, author: author, body: message.body,
                                   createdAt: message.createdAt, delivery: message.delivered ? .delivered : .queued,
                                   attachmentIDs: message.attachments.map(\.id))
            copy.call = message.call.map(callRecord)
            copy.task = message.task.map { task in
                TaskReference(id: task.id, agentID: entries.first { $0.remote == task.botID }?.agent ?? task.botID, title: task.title)
            }
            copy.share = message.share
            copy.toolRequest = mirroredRequest(message, in: thread)
            if author == .system { copy.quietArchiveNotice = message.quietArchiveNotice }
            // A new mirror gets existing badges without manufacturing new reaction events.
            if !message.reactions.isEmpty {
                copy.reactions = mirroredReactions(message.reactions, in: copy).map {
                    MessageReaction(id: UUID(), author: $0.author, emoji: $0.emoji, createdAt: message.createdAt, part: $0.part)
                }
            }
            copies.append(copy)
            known.insert(message.id)
            latest = message.createdAt
            if copy.author == .user || (copy.author == .system && message.quietArchiveNotice != true) { arrived.append(copy) }
        }
        if !copies.isEmpty {
            let order = page.messages.map(\.id), countsPositions = kept || !members.isEmpty
            try await Task.detached { [copies] in
                if countsPositions { try repository.append(contentsOf: copies) }
                else { try repository.append(copies, ordered: order, to: local, known: (existing, stamp)) }
            }.value
        }
        if !delivered.isEmpty {
            try await Task.detached { [delivered] in try repository.markDelivered(conversationID: local, messageIDs: delivered) }.value
        }
        if let latest, var conversation = try repository.loadConversations().first(where: { $0.id == thread.local }) {
            conversation.updatedAt = max(conversation.updatedAt, latest)
            try repository.updateConversation(conversation)
        }
        // Delivery changes after the first read, so the last user message is read again until the bot
        // takes it, and a call's card until the call ends.
        let pendingFrom = page.messages.firstIndex { ($0.author == .you && !$0.delivered) || ($0.call != nil && $0.call?.endedAt == nil) }
        setSynced(pendingFrom.map { thread.synced + $0 } ?? thread.synced + page.messages.count, in: thread.remote)
        if filling, thread.synced + page.messages.count >= page.count { setGroup(thread.local) { $0.filling = nil } }
        if !members.isEmpty, !arrived.isEmpty { onGroupArrivals?(thread.local, members, arrived) }
        return page
    }

    private func callRecord(_ record: LinkCallRecord) -> VoiceCallRecord {
        VoiceCallRecord(agentID: entries.first { $0.remote == record.botID }?.agent ?? record.botID, endedAt: record.endedAt,
                        lines: record.lines.map { VoiceCallLine($0.speaker == .you ? .person : .bot, $0.text, at: $0.at) },
                        unanswered: record.unanswered.map { $0 == .declined ? .declined : .missed }, reason: record.reason)
    }

    private func refreshReactions(_ cursors: [UUID: LinkReactionCursor]) async throws {
        for thread in threads {
            guard let cursor = cursors[thread.remote], cursor != thread.reactionCursor else { continue }
            try await syncReactions(in: thread.remote, advertised: cursor, using: pairing.request)
        }
    }

    /// A live update or a successful send can change the transcript without advancing
    /// the cursor. Invalidate an older comparison before it can overwrite that badge.
    @ObservationIgnored private let comparingReactions = HubReactionComparisons()

    /// Only a complete comparison advances the cursor. Replaying a page after a lost
    /// connection is harmless, and a reset never clears badges from an incomplete list.
    func syncReactions(in remote: UUID, advertised: LinkReactionCursor?,
                       using request: @MainActor (LinkRequest) async throws -> LinkResponse) async throws {
        guard let advertised, let original = thread(remote: remote), original.reactionCursor != advertised else { return }
        try await comparingReactions.sync(in: remote, after: original.reactionCursor, using: request, read: {
            try await repository.readMessages(conversationID: original.local)
        }) { batch, messages in
            guard let current = thread(remote: remote), current.local == original.local,
                  current.reactionCursor == original.reactionCursor else { return }
            try applyReactions(batch, messages: messages, to: original)
        }
    }

    private func applyReactions(_ batch: HubReactionBatch, messages: [ChatMessage], to original: Thread) throws {
        let remote = original.remote
        let (cursor, states, reset) = (batch.cursor, batch.states, batch.reset)
        var changes = [UUID: [MessageReaction]]()
        for message in messages {
            guard states[message.id] != nil || (reset && message.reactions?.isEmpty == false) else { continue }
            changes[message.id] = mirroredReactions(states[message.id] ?? [], in: message).map {
                MessageReaction(id: UUID(), author: $0.author, emoji: $0.emoji, createdAt: message.createdAt, part: $0.part)
            }
        }
        var keep = [UUID: Set<ReactionKey>]()
        for pending in pendingReactions where pending.conversationID == remote {
            keep[pending.messageID, default: []].insert(ReactionKey(emoji: pending.emoji, part: pending.part))
        }
        var authors = Set(localAgentIDs.union(elsewhere.keys).map(MessageAuthor.agent))
        authors.insert(.user)
        try Task.checkCancellation()
        // Apply alongside the pending choices on this actor, without yielding between
        // taking their snapshot and committing it. No catch-up change wakes a bot.
        if !changes.isEmpty {
            try repository.replaceMirroredReactions(conversationID: original.local, byMessage: changes,
                                                     authors: authors, preserving: keep)
        }
        if let entry = entries.first(where: { $0.remoteConversation == remote }) {
            update(entry.remote) { $0.reactionCursor = cursor }
        } else {
            setGroup(original.local) { $0.reactionCursor = cursor }
        }
    }

    private func setSynced(_ count: Int, in remote: UUID) {
        if let entry = entries.first(where: { $0.remoteConversation == remote }) {
            update(entry.remote) { $0.synced = count }
        } else if let index = groups.firstIndex(where: { $0.remote == remote }), groups[index].synced != count {
            groups[index].synced = count
            saveGroups()
        }
    }

    private func sendPending() async throws {
        let copies = try repository.loadConversations()
        for thread in threads {
            // A bot of this Mac's may have taken it already; the Hub keeps each message once however often it goes.
            // Times are kept to the second, so one sent in the same second as the last is sent too.
            let sentUpTo = ownMembers(of: thread, among: copies).isEmpty ? nil
                : groups.first { $0.conversation == thread.local }?.sentUpTo ?? copies.first { $0.id == thread.local }?.createdAt
            // In a group kept here, only what the person wrote since the Hub's bots joined.
            let keptFrom = keeps(thread.local) ? groups.first { $0.conversation == thread.local }?.keptFrom ?? 0 : nil
            let keptSent = groups.first { $0.conversation == thread.local }?.sentUpTo ?? .distantPast
            let waiting = try await newMessages(in: thread.local).filter { message in
                guard message.author == .user, !acknowledged.contains(message.id) else { return false }
                if keptFrom != nil { return message.createdAt >= keptSent }
                return message.delivery == .queued || sentUpTo.map { message.createdAt >= $0 } == true
            }
            guard !waiting.isEmpty else { continue }
            let files = Dictionary(try repository.loadAttachments(conversationID: thread.local).map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
            for message in waiting {
                // Files first: the Hub refuses a message that points at a file it lacks.
                for id in message.attachmentIDs ?? [] {
                    // A file not here came from the Hub, which has it.
                    guard let file = files[id], file.url == nil,
                          FileManager.default.fileExists(atPath: repository.attachmentFileURL(file).path) else { continue }
                    try await pairing.upload(repository.attachmentFileURL(file), as: LinkAttachment(
                        id: file.id, filename: file.originalFilename, mediaType: file.mediaType, byteCount: Int(file.byteCount),
                        voice: file.voice.map { LinkVoice(transcript: $0.transcript, duration: $0.duration, waveform: $0.waveform,
                                                          localeIdentifier: $0.localeIdentifier) },
                        annotation: file.annotation.map { LinkAnnotation($0) }),
                        to: thread.remote)
                }
                let sent = (message.attachmentIDs ?? []).filter { files[$0]?.url == nil }
                _ = try await pairing.request(.send(LinkOutgoingMessage(conversationID: thread.remote, id: message.id, body: message.body,
                                                    attachmentIDs: sent, taskID: message.task?.id, interrupt: message.interrupt,
                                                    writtenAt: message.createdAt)))
                acknowledged.insert(message.id)
                if sentUpTo != nil || keptFrom != nil { setGroup(thread.local) { $0.sentUpTo = max($0.sentUpTo ?? .distantPast, message.createdAt) } }
            }
        }
    }

    /// Sends what this Mac's own bots said in groups here as their replies on the Hub, each once, in order.
    private func sendOwnReplies() async throws {
        let copies = try repository.loadConversations()
        for thread in threads {
            let members = ownMembers(of: thread, among: copies)
            guard !members.isEmpty, let entry = groups.first(where: { $0.conversation == thread.local }) else { continue }
            // The Hub takes nothing from an archived bot; what it wrote meanwhile goes once it is back.
            let running = Set(try repository.loadAgents().filter { members.contains($0.id) && $0.archivedAt == nil }.map(\.id))
            let replies = try await newMessages(in: thread.local).filter { message in
                guard case .agent(let author) = message.author, running.contains(author) else { return false }
                // Times are kept to the second; the Hub keeps a reply once however often it goes.
                return !acknowledged.contains(message.id) && message.createdAt >= (entry.repliedUpTo ?? .distantPast)
            }
            guard !replies.isEmpty else { continue }
            let files = Dictionary(try repository.loadAttachments(conversationID: thread.local).map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
            for message in replies {
                guard case .agent(let author) = message.author else { continue }
                try await hosting.post(message, to: thread.remote, files: files, botID: author)
                acknowledged.insert(message.id)
                setGroup(thread.local) { $0.repliedUpTo = max($0.repliedUpTo ?? .distantPast, message.createdAt) }
            }
        }
    }

    /// Called only after a local user action. A reaction copied from another device is never sent back.
    /// Keep only the latest choice per target while offline, including across relaunches.
    public func queueReaction(_ emoji: String, on message: ChatMessage, part: ReactionPart? = nil) throws {
        guard let thread = thread(local: message.conversationID),
              let latest = try repository.loadMessages(conversationID: thread.local).last(where: { $0.id == message.id }) else { return }
        let present = latest.reactions?.contains { $0.author == .user && $0.emoji == emoji && $0.part == part } == true
        var queue = pendingReactions.filter {
            !($0.conversationID == thread.remote && $0.messageID == message.id && $0.emoji == emoji && $0.part == part)
        }
        queue.append(LinkReactionChange(conversationID: thread.remote, messageID: message.id, emoji: emoji, present: present, part: part))
        try saveReactions(queue)
    }

    private func saveReactions(_ queue: [LinkReactionChange]) throws {
        try AtomicFile.write(JSONEncoder().encode(queue), to: reactionsURL)
        pendingReactions = queue
    }

    func sendPersonReactions(using request: @MainActor (LinkRequest) async throws -> LinkResponse) async throws {
        guard !sendingReactions else { return }
        sendingReactions = true
        defer { sendingReactions = false }
        while let change = pendingReactions.first {
            var reply: LinkMessage?
            if thread(remote: change.conversationID) != nil {
                // No reply leaves the change on disk. A refusal is final, including for
                // a group we no longer belong to, and must not block later deliveries.
                switch try await request(.react(change)) {
                case .message(let updated): reply = updated
                case .failure: break
                default: throw LinkError("The Hub sent an unexpected answer.")
                }
            }
            // The person can change their mind while the previous request is in flight.
            guard pendingReactions.first == change else { continue }
            try saveReactions(Array(pendingReactions.dropFirst()))
            if let reply { try await copyChanges(of: reply) }
        }
    }

    /// Sends what this Mac's own bots reacted with, or took back, in groups here, and the chat effects they sent there,
    /// each under the bot's name and in order.
    private func sendOwnReactionsAndEffects() async throws {
        let copies = try repository.loadConversations()
        for thread in threads {
            let members = Set(ownMembers(of: thread, among: copies))
            guard !members.isEmpty, let entry = groups.first(where: { $0.conversation == thread.local }) else { continue }
            let changes = try await repository.readMessages(conversationID: thread.local).flatMap { $0.reactionChanges ?? [] }
                .filter { change in
                    guard case .agent(let author) = change.author else { return false }
                    return members.contains(author) && change.sequence > entry.reactionsSent ?? 0
                }
                .sorted { $0.sequence < $1.sequence }
            for change in changes {
                guard case .agent(let bot) = change.author else { continue }
                do {
                    _ = try await pairing.request(.host(.react(LinkReactionChange(
                        conversationID: thread.remote, messageID: change.messageID, emoji: change.emoji, present: !change.removed,
                        botID: bot, part: change.part))))
                } catch let failure as LinkError where failure.message == "There is no such message."
                    || failure.message == WorkspaceError.invalidReactionPart.localizedDescription {
                    // A message or attachment the Hub never had.
                }
                setGroup(thread.local) { $0.reactionsSent = change.sequence }
            }
            for effect in try repository.waitingEffects(conversationID: thread.local)
            where members.contains(effect.agentID) && effect.createdAt > entry.effectsSentUpTo ?? .distantPast {
                _ = try await pairing.request(.host(.effect(conversationID: thread.remote, id: effect.id, kind: effect.kind, botID: effect.agentID)))
                setGroup(thread.local) { $0.effectsSentUpTo = effect.createdAt }
            }
        }
    }

    /// Sends this Mac's own bots' reactions and chat effects in groups here once their files change, looking each second
    /// while connected, as `HubHosting` does for a bot's own conversations: neither is a new message, which is all the app
    /// sends on.
    private func relayOwnReactionsAndEffects() async {
        var sentFrom: [String: String]?
        while !Task.isCancelled {
            if isConnected, !hosting.groupMembers.isEmpty {
                let stamps = groupFileStamps()
                if stamps != sentFrom {
                    do {
                        try await sendOwnReactionsAndEffects()
                        sentFrom = stamps
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            } else {
                // Reconnecting syncs everything anyway; what changes after that is looked for again.
                sentFrom = nil
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// When each group's messages and chat effects here last changed, and their sizes: one `stat` per file, not a read.
    private func groupFileStamps() -> [String: String] {
        var stamps: [String: String] = [:]
        for entry in groups {
            let directory = repository.conversationDirectory(id: entry.conversation)
            for name in ["messages.json", "effects.json"] {
                let file = directory.appendingPathComponent(name)
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                stamps[file.path] = "\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0) \(values?.fileSize ?? -1)"
            }
        }
        return stamps
    }

    /// Marks taken on the Hub the person's messages in groups here that this Mac's own bots took, which the Hub's bots
    /// may not have, so their other devices show them taken.
    private func sendOwnDeliveries() async throws {
        let copies = try repository.loadConversations()
        for thread in threads {
            guard !ownMembers(of: thread, among: copies).isEmpty, let entry = groups.first(where: { $0.conversation == thread.local }) else { continue }
            // Times are kept to the second; marking one taken again changes nothing.
            let taken = try await newMessages(in: thread.local).filter {
                $0.author == .user && $0.delivery == .delivered && $0.createdAt >= entry.deliveredUpTo ?? .distantPast
            }
            guard let latest = taken.map(\.createdAt).max() else { continue }
            _ = try await pairing.request(.host(.delivered(conversationID: thread.remote, messageIDs: taken.map(\.id))))
            setGroup(thread.local) { $0.deliveredUpTo = latest }
        }
    }

    /// Map both the remote author and the card to the same local stand-in.
    private func mirroredRequest(_ message: LinkMessage, in thread: Thread) -> ToolRequest? {
        guard let card = message.toolRequest, card.id == message.id, message.author == .bot(card.botID),
              let bot = localAgentID(remote: card.botID) else { return nil }
        return ToolRequest(id: card.id, botID: bot, conversationID: thread.local, catalogueID: card.catalogueID,
                           name: card.name, summary: card.summary, iconName: card.iconName, reason: card.reason,
                           createdAt: card.createdAt, expiresAt: card.expiresAt,
                           state: .init(rawValue: card.state.rawValue) ?? .expired)
    }

    /// On reconnect, revisit pending cards even if the message count did not change.
    /// A long wait must not hold the ordinary paging cursor back.
    private func refreshToolRequests(in thread: Thread, messages: [ChatMessage]) async throws {
        let standIns = localAgentIDs
        let waiting = messages.compactMap(\.toolRequest).filter { $0.state == .waiting && standIns.contains($0.botID) }
        guard let oldest = waiting.map(\.createdAt).min() else { return }
        var pending = Set(waiting.map(\.id))
        var end = thread.synced
        while !pending.isEmpty && end > 0 {
            let query = LinkMessagePage(conversationID: thread.remote, before: end, limit: 100)
            guard case .messages(let page) = try await pairing.request(.messagePage(query)),
                  let start = page.start, start < end else { return }
            for message in page.messages where pending.remove(message.id) != nil {
                if let card = mirroredRequest(message, in: thread), card.state != .waiting {
                    try repository.updateToolRequestCard(card, in: thread.local)
                }
            }
            // A deleted request need not send us back through years of unrelated history.
            guard let first = page.messages.first, first.createdAt >= oldest else { return }
            end = start
        }
    }

    private struct Reaction: Hashable, Sendable {
        let author: MessageAuthor
        let emoji: String
        let part: ReactionPart?
    }

    private func mirroredReactions(_ reactions: [LinkReaction], in copy: ChatMessage) -> [Reaction] {
        var seen = Set<Reaction>()
        return reactions.compactMap { reaction in
            let author: MessageAuthor
            switch reaction.author {
            case .you: author = .user
            case .bot(let bot):
                if let id = localAgentID(remote: bot) { author = .agent(id) }
                else if elsewhere[bot] != nil { author = .agent(bot) }
                else { return nil }
            case .system: return nil
            }
            let matched = Reaction(author: author, emoji: reaction.emoji, part: reaction.matched(to: copy).part)
            return seen.insert(matched).inserted ? matched : nil
        }
    }

    /// Copy decisions and reactions in place. This Mac's own bots' reactions are made here.
    func copyChanges(of message: LinkMessage) async throws {
        // Invalidate once on receipt. The retry sees this change on the Hub even if the local write is still finishing.
        comparingReactions.changed(message.conversationID)
        guard let thread = thread(remote: message.conversationID),
              let copy = try await repository.readMessages(conversationID: thread.local).first(where: { $0.id == message.id }) else { return }
        if let card = mirroredRequest(message, in: thread), copy.toolRequest?.state == .waiting, card.state != .waiting {
            try repository.updateToolRequestCard(card, in: thread.local)
        }
        try await copyReactions(of: message, to: copy, in: thread)
    }

    private func copyReactions(of message: LinkMessage, to copy: ChatMessage, in thread: Thread) async throws {
        let standIns = localAgentIDs
        let wanted = Set(mirroredReactions(message.reactions, in: copy))
        let present = Set((copy.reactions ?? []).compactMap { reaction -> Reaction? in
            switch reaction.author {
            case .user: Reaction(author: .user, emoji: reaction.emoji, part: reaction.part)
            case .agent(let id): standIns.contains(id) || elsewhere[id] != nil ? Reaction(author: reaction.author, emoji: reaction.emoji, part: reaction.part) : nil
            case .system: nil
            }
        })
        let pending = pendingReactions.contains { $0.conversationID == thread.remote && $0.messageID == message.id }
        let changed = wanted.symmetricDifference(present).filter { !pending || $0.author != .user }
        guard !changed.isEmpty else { return }
        try await Task.detached { [repository] in
            for reaction in changed {
                _ = try repository.setReaction(conversationID: thread.local, messageID: message.id, author: reaction.author,
                                               emoji: reaction.emoji, present: wanted.contains(reaction), part: reaction.part)
            }
        }.value
    }

    /// A conversation's messages that go to the Hub: all of a group kept on the Hub, and those of a group kept here
    /// since the Hub's copy began.
    private func newMessages(in local: UUID) async throws -> ArraySlice<ChatMessage> {
        let messages = try await repository.readMessages(conversationID: local)
        guard keeps(local), let from = groups.first(where: { $0.conversation == local })?.keptFrom else { return messages[...] }
        return messages.dropFirst(from)
    }

    private func setGroup(_ local: UUID, _ change: (inout GroupEntry) -> Void) {
        guard let index = groups.firstIndex(where: { $0.conversation == local }) else { return }
        let before = groups[index]
        change(&groups[index])
        if groups[index] != before { saveGroups() }
    }

    /// Lists the files of an incoming message that this copy lacks, keeping their IDs. Files come down
    /// when opened, or with `all` at once; voice messages and comments on files come at once, as their bubbles need them.
    private func fetchMissing(_ attachments: [LinkAttachment], into thread: Thread, all: Bool = false) async throws {
        guard !attachments.isEmpty else { return }
        let present = Set(try repository.loadAttachments(conversationID: thread.local).map(\.id))
        for attachment in attachments where !present.contains(attachment.id) {
            // A link travels as its address; one to something live keeps its card, and opens live here.
            if let url = attachment.url {
                // Pages leave card pictures out; each comes on its own.
                var image = attachment.card?.image
                if image == nil, attachment.card != nil,
                   case .picture(let picture)? = try? await pairing.request(.linkPreview(conversationID: thread.remote,
                                                                                         attachmentID: attachment.id)) {
                    image = picture
                }
                _ = try repository.importLinkAttachment(url, into: thread.local, card: attachment.card.map {
                    LinkCard(title: $0.title, detail: $0.detail, image: image, symbol: $0.symbol, colour: $0.colour,
                             icon: $0.icon, capturedAt: $0.capturedAt)
                }, id: attachment.id)
                continue
            }
            if !all, attachment.voice == nil, attachment.annotation == nil {
                _ = try repository.recordAttachment(id: attachment.id, originalFilename: attachment.filename, into: thread.local,
                                                    mediaType: attachment.mediaType, byteCount: Int64(attachment.byteCount))
                continue
            }
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-\(attachment.id.uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            try await pairing.download(attachment, from: thread.remote, to: staging)
            let name = URL(fileURLWithPath: attachment.filename).lastPathComponent
            let voice = attachment.voice.map {
                VoiceMessage(transcript: $0.transcript, duration: $0.duration, waveform: $0.waveform, localeIdentifier: $0.localeIdentifier)
            }
            let filename = name.isEmpty ? "Attachment" : name
            _ = try repository.importAttachment(from: staging, into: thread.local, mediaType: attachment.mediaType,
                                                voice: voice, annotation: attachment.annotation.map { AttachmentAnnotation($0) },
                                                id: attachment.id, originalFilename: filename)
        }
    }

    /// Pixels on the long side of the Hub's pictures of files, enough for a bubble in a large window.
    nonisolated public static let previewPixels = 1440
    /// How much room files downloaded from each Hub take on this Mac before the least recently opened go.
    nonisolated public static let keptFilesLimit: Int64 = 2 << 30

    /// The file of an attachment here, downloaded from the Hub the first time it is opened. Files downloaded
    /// before go past `keptFilesLimit`, the least recently opened first; the Hub still has them.
    public func file(for attachment: ConversationAttachment) async throws -> URL {
        let url = repository.attachmentFileURL(attachment)
        if FileManager.default.fileExists(atPath: url.path) {
            // Notes it as just opened, so it is among the last to go past the limit.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return url
        }
        guard let thread = thread(local: attachment.conversationID) else { throw LinkError("That conversation is not on this Hub.") }
        let remote = LinkAttachment(id: attachment.id, filename: attachment.originalFilename, mediaType: attachment.mediaType,
                                    byteCount: Int(attachment.byteCount))
        let kept = try await pairing.cachedFile(remote, from: thread.remote, savingTo: url)
        downloads += 1
        await dropOldFiles(keeping: attachment.id, in: attachment.conversationID)
        return kept
    }

    /// Whether an attachment here waits on the Hub to be opened, its contents not downloaded yet.
    public func isOnHubOnly(_ attachment: ConversationAttachment) -> Bool {
        _ = downloads
        return Self.comesWhenOpened(attachment) && thread(local: attachment.conversationID) != nil
            && !FileManager.default.fileExists(atPath: repository.attachmentFileURL(attachment).path)
    }

    /// The Hub's picture of a picture, video or PDF here, so its bubble shows without the file coming down;
    /// kept beside the conversation's files. Nil when the Hub has nothing to show for it.
    public func preview(of attachment: ConversationAttachment) async throws -> URL? {
        if let kept = keptPreview(of: attachment) { return kept }
        guard Self.hasPreview(attachment), let thread = thread(local: attachment.conversationID) else { return nil }
        let url = repository.attachmentPreviewURL(attachment, pixels: Self.previewPixels)
        return try await pairing.preview(of: attachment.id, in: thread.remote, pixels: Self.previewPixels, savingTo: url)
    }

    /// The Hub's picture of a file here, when it was fetched before.
    public func keptPreview(of attachment: ConversationAttachment) -> URL? {
        let url = repository.attachmentPreviewURL(attachment, pixels: Self.previewPixels)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Drops the least recently opened files downloaded from the Hub past the limit; they come down
    /// again when opened. Files of messages the bot has not taken yet, and those still being written, stay.
    public func dropOldFiles(over limit: Int64 = HubMirror.keptFilesLimit, keeping kept: UUID? = nil, in conversationID: UUID? = nil) async {
        // Off the main actor: it reads every transcript the Hub keeps.
        let repository = repository, conversations = threads.map(\.local)
        await Task.detached {
            var files: [(url: URL, size: Int64, used: Date, keep: Bool)] = []
            for conversation in conversations {
                guard let messages = try? repository.loadMessages(conversationID: conversation),
                      let attachments = try? repository.loadAttachments(conversationID: conversation) else { continue }
                let waiting = Set(messages.filter { $0.author == .user && $0.delivery == .queued }.flatMap { $0.attachmentIDs ?? [] })
                let sent = Set(messages.flatMap { $0.attachmentIDs ?? [] }).subtracting(waiting)
                for attachment in attachments where sent.contains(attachment.id) && Self.comesWhenOpened(attachment) {
                    let url = repository.attachmentFileURL(attachment)
                    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                          let size = values.fileSize else { continue }
                    let keep = attachment.id == kept && (conversationID == nil || conversationID == conversation)
                    files.append((url, Int64(size), values.contentModificationDate ?? .distantPast, keep))
                }
            }
            HubPairing.trimCachedFiles(files, over: limit)
        }.value
    }

    /// Files, not links, voice messages or comments on files, which come with their messages.
    private nonisolated static func comesWhenOpened(_ attachment: ConversationAttachment) -> Bool {
        attachment.url == nil && attachment.voice == nil && attachment.annotation == nil
    }

    /// What the Hub makes pictures of.
    private static func hasPreview(_ attachment: ConversationAttachment) -> Bool {
        attachment.mediaType.hasPrefix("image/") || attachment.mediaType.hasPrefix("video/") || attachment.mediaType == "application/pdf"
    }

    /// Makes the local stand-in for a bot on the Hub.
    private func adopt(_ bot: LinkBot) throws -> AgentRecord {
        let draft = bot.draft
        // A bot moved from here to the Hub: the copy archived here gives way, and the Hub's takes its place in its groups.
        var rejoined: [BotConversation] = []
        if repository.isMovedOut(bot.id), let moved = try repository.loadAgents().first(where: { $0.id == bot.id }) {
            rejoined = try repository.loadConversations().filter { $0.kind == .group && $0.participantIDs.contains(bot.id) }
            try repository.deleteAgent(moved)
        }
        // Its own ID while no bot here has it, so a bot moved from this Mac to the Hub keeps its messages here.
        let free = !FileManager.default.fileExists(atPath: repository.storage(for: bot.id).package.path)
        let created = try repository.createAgent(
            named: draft.name, harnessIdentifier: draft.provider, modelIdentifier: draft.model,
            reasoningEffort: draft.reasoningEffort, publicDescription: draft.publicDescription,
            avatarSymbolName: draft.avatarSymbolName, avatarColorIndex: draft.avatarColorIndex,
            avatarImageData: draft.avatarImageData, backstory: draft.backstory, id: free ? bot.id : UUID())
        entries.append(Entry(remote: bot.id, remoteConversation: bot.conversationID, agent: created.agent.id,
                             conversation: created.conversation.id, synced: 0, reactionCursor: bot.reactionCursor, profile: draft.profile, owner: bot.owner,
                             sharedWith: bot.sharedWith, canCall: bot.canCall, pinnedAt: bot.pinnedAt,
                             imageGeneration: draft.imageGeneration))
        save()
        var agent = created.agent
        for group in rejoined {
            guard let now = try repository.loadConversations().first(where: { $0.id == group.id }) else { continue }
            _ = try repository.updateGroup(conversationID: now.id, named: now.displayName, publicDescription: now.publicDescription,
                                           participantIDs: now.participantIDs + [agent.id], existingAgents: repository.loadAgents())
            if group.lead == agent.id { _ = try repository.setGroupLead(conversationID: now.id, agentID: agent.id, existingAgents: repository.loadAgents()) }
        }
        // Shown in the bot's editor here; the Hub calls with it.
        if let voice = draft.voice { try repository.updateAgentVoice(agent, voice: voice) }
        if let archivedAt = bot.archivedAt { agent = try repository.setAgentArchived(true, agentID: agent.id, now: archivedAt) }
        if let until = bot.suspendedUntil { agent = try repository.setAgentSuspended(until: until, agentID: agent.id) }
        // The Hub checked it when the bot set it.
        guard let status = bot.status, let withStatus = try? repository.setAgentStatus(status, agentID: agent.id, setAt: bot.statusSetAt) else {
            return agent
        }
        return withStatus
    }

    /// Brings the bot here up to date, and says whether the app must reload; its status alone is told apart.
    @discardableResult private func apply(_ bot: LinkBot, to entry: Entry) throws -> Bool {
        guard let agent = try repository.loadAgents().first(where: { $0.id == entry.agent }) else { return false }
        var changed = false
        if agent.status != bot.status || agent.statusSetAt != bot.statusSetAt,
           (try? repository.setAgentStatus(bot.status, agentID: agent.id, setAt: bot.statusSetAt)) != nil { onBotChanged?(agent.id) }
        if (agent.archivedAt != nil) != (bot.archivedAt != nil) {
            try repository.setAgentArchived(bot.archivedAt != nil, agentID: agent.id, now: bot.archivedAt ?? Date())
            changed = true
        }
        if agent.suspendedUntil != bot.suspendedUntil {
            try repository.setAgentSuspended(until: bot.suspendedUntil, agentID: agent.id)
            changed = true
        }
        var draft = bot.draft
        // A picture that could not be fetched yet keeps the one here.
        if draft.avatarImageData == nil, draft.avatarImageDigest != nil { draft.avatarImageData = agent.avatarImageData }
        update(entry.remote) {
            $0.profile = draft.profile
            $0.owner = bot.owner
            $0.sharedWith = bot.sharedWith
            $0.canCall = bot.canCall
            $0.pinnedAt = bot.pinnedAt
            $0.imageGeneration = draft.imageGeneration
        }
        let unchanged = agent.displayName == draft.name && agent.harnessIdentifier == draft.provider
            && agent.modelIdentifier == draft.model && agent.reasoningEffort == draft.reasoningEffort
            && (agent.publicDescription ?? "") == draft.publicDescription && agent.avatarSymbolName == draft.avatarSymbolName
            && agent.avatarColorIndex == draft.avatarColorIndex && agent.avatarImageData == draft.avatarImageData
        if !unchanged {
            _ = try repository.updateAgent(
                agent, displayName: draft.name, harnessIdentifier: draft.provider, modelIdentifier: draft.model,
                reasoningEffort: draft.reasoningEffort, publicDescription: draft.publicDescription,
                avatarSymbolName: draft.avatarSymbolName, avatarColorIndex: draft.avatarColorIndex,
                avatarImageData: draft.avatarImageData)
            changed = true
        }
        if try repository.loadAgentBackstory(agent) != draft.backstory {
            try repository.updateAgentBackstory(agent, backstory: draft.backstory)
        }
        try repository.updateAgentVoice(agent, voice: draft.voice)
        return changed
    }

    private func forget(_ entry: Entry) throws {
        if let agent = try repository.loadAgents().first(where: { $0.id == entry.agent }) {
            try repository.deleteAgent(agent)
        }
        comparingReactions.forget(entry.remoteConversation)
        entries.removeAll { $0.remote == entry.remote }
        save()
    }

    /// Makes the local copy of a group on the Hub, of its bots' stand-ins here.
    /// `filling` for a group made elsewhere, whose earlier messages this copy takes as they are.
    private func adopt(_ group: LinkGroup, filling: Bool = false) throws -> BotConversation {
        var conversation = try repository.createGroup(named: group.draft.name, publicDescription: group.draft.publicDescription,
                                                      participantIDs: localAgents(group.draft.botIDs),
                                                      existingAgents: try repository.loadAgents(),
                                                      leadID: group.draft.leadID.flatMap { localAgents([$0]).first })
        groups.append(GroupEntry(remote: group.id, conversation: conversation.id, synced: 0, reactionCursor: group.reactionCursor, pinnedAt: group.pinnedAt,
                                 notifications: group.notifications, filling: filling ? true : nil))
        saveGroups()
        // The Hub already chose the deadline and wrote its notice. Its message
        // IDs survive mirroring, so only that notice can offer Keep Longer.
        if group.archiveAt != nil || group.archivedAt != nil {
            conversation.archivedAt = group.archivedAt
            conversation.archiveAt = group.archiveAt
            conversation.archiveWarningID = group.archiveWarningID
            try repository.updateConversation(conversation)
        }
        return conversation
    }

    /// Copies a group's name, description, bots, lead and whether it is archived. The notices Group Info leaves come from the
    /// Hub with its messages.
    @discardableResult private func apply(_ group: LinkGroup, to entry: GroupEntry) throws -> Bool {
        guard var conversation = try repository.loadConversations().first(where: { $0.id == entry.conversation }) else { return false }
        let bots = localAgents(group.draft.botIDs).sorted { $0.uuidString < $1.uuidString }
        let description = group.draft.publicDescription.isEmpty ? nil : group.draft.publicDescription
        let lead = group.draft.leadID.flatMap { localAgents([$0]).first }
        let archivedChanged = conversation.archivedAt != group.archivedAt || conversation.archiveAt != group.archiveAt
            || conversation.archiveWarningID != group.archiveWarningID
        guard conversation.displayName != group.draft.name || conversation.publicDescription != description
                || conversation.participantIDs != bots || conversation.lead != lead || archivedChanged else { return false }
        conversation.displayName = group.draft.name
        conversation.publicDescription = description
        conversation.participantIDs = bots
        conversation.leadID = lead
        conversation.archivedAt = group.archivedAt
        conversation.archiveAt = group.archiveAt
        conversation.archiveWarningID = group.archiveWarningID
        try repository.updateConversation(conversation)
        return true
    }

    /// Each bot's stand-in here, or this Mac's own bot, which has the same ID on the Hub.
    private func localAgents(_ bots: [UUID]) -> [UUID] {
        let own = Set(((try? ownAgents()) ?? []).map(\.id))
        return bots.compactMap { id in entries.first { $0.remote == id }?.agent ?? (own.contains(id) || elsewhere[id] != nil ? id : nil) }
    }

    private func forget(_ group: GroupEntry) throws {
        if FileManager.default.fileExists(atPath: repository.conversationDirectory(id: group.conversation).path) {
            try repository.deleteConversation(id: group.conversation)
        }
        comparingReactions.forget(group.remote)
        groups.removeAll { $0.remote == group.remote }
        saveGroups()
    }

    private func saveGroups() {
        try? FileManager.default.createDirectory(at: groupsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(groups).write(to: groupsURL, options: .atomic)
    }

    private func update(_ remote: UUID, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.remote == remote }) else { return }
        let before = entries[index]
        change(&entries[index])
        if entries[index] != before { save() }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}

@MainActor extension Array where Element == HubMirror {
    /// Keep the Mac’s order and counts, even when a Hub is offline. If its people are unknown, its own row reports that.
    public func sharing(of agent: UUID) async -> [LinkHubSharing] {
        await withTaskGroup(of: (Int, LinkHubSharing?).self) { group in
            for (index, hub) in enumerated() {
                group.addTask { (index, try? await hub.sharing(of: agent)) }
            }
            var found: [(Int, LinkHubSharing)] = []
            for await (index, sharing) in group {
                if let sharing {
                    found.append((index, sharing))
                } else {
                    let hub = self[index]
                    var offline = LinkHubSharing(id: hub.sharingID, name: hub.pairing.hub?.name ?? "Noodle Hub",
                                                 people: [], sharedWith: hub.hosting.sharedWith(agent: agent))
                    offline.unavailable = true
                    found.append((index, offline))
                }
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Shares a bot on this Mac with exactly `people` on the one of these Hubs that goes by `id` for this Mac's devices.
    public func share(_ agent: AgentRecord, onHub id: String, with people: [UUID]) async throws {
        guard let hub = first(where: { $0.sharingID == id }) else { throw LinkError("That Hub is not one this Mac can share the bot on.") }
        try await hub.hosting.share(agent, with: people)
    }
}

/// Resumes once, with whichever answer comes first.
@MainActor private final class FirstAnswer<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }

    func answer(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// A harness a joined Hub lends, as the bot editor's harness selection holds it.
public struct HubHarnessChoice: Equatable, Sendable {
    private static let prefix = "hub|"

    public var hub: LinkPublicKey?
    public var provider: String
    public var profile: UUID?

    public init(hub: LinkPublicKey?, provider: String, profile: UUID?) {
        self.hub = hub
        self.provider = provider
        self.profile = profile
    }

    public var identifier: String {
        Self.prefix + [hub?.x963.base64EncodedString() ?? "", provider, profile?.uuidString ?? ""].joined(separator: "|")
    }

    public init?(identifier: String) {
        guard identifier.hasPrefix(Self.prefix) else { return nil }
        let parts = identifier.dropFirst(Self.prefix.count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let key = Data(base64Encoded: parts[0]), let hub = try? LinkPublicKey(x963: key) else { return nil }
        self.init(hub: hub, provider: parts[1], profile: UUID(uuidString: parts[2]))
    }
}

extension LinkConnection {
    /// As this Mac shows a connection, with the Hub's icon.
    public var record: ToolConnection? {
        var record = try? ToolConnection(id: draft.id, name: draft.name, endpoint: draft.endpoint,
                                              description: draft.description, instructions: draft.instructions)
        record?.iconData = iconData
        return record
    }
}

extension LinkConnectionDraft {
    public init(_ record: ToolConnection) {
        self.init(id: record.id, name: record.name, endpoint: record.endpoint,
                  description: record.description, instructions: record.instructions)
    }
}

// As HubCore has them, which this module does not depend on.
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

extension PrivateShare {
    /// A share a Hub keeps, as the Mac shows it.
    init(_ share: LinkShare, conversationID: UUID) {
        self.init(id: share.id, conversationID: conversationID, requested: share.requested, items: share.items.map {
            Item(id: UUID(), name: $0.name, kind: $0.kind == .file ? .file : .secret, variable: "", filename: $0.filename)
        }, note: share.note, state: State(rawValue: share.state.rawValue) ?? .expired, once: share.once, expiresAt: share.expiresAt,
                  createdAt: share.createdAt, updatedAt: share.createdAt)
    }
}
