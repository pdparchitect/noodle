// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import ComputerBridge
import Foundation
import enum HubWire.GroupSuspension
import protocol HubWire.SuspendableBot
import struct HubWire.ReactionPart

public struct AgentRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public let createdAt: Date
    public var updatedAt: Date
    public var harnessIdentifier: String?
    public var modelIdentifier: String?
    public var reasoningEffort: String?
    public var publicDescription: String?
    public let accentSeed: Int
    public var avatarSymbolName: String?
    public var avatarColorIndex: Int?
    public var avatarImageData: Data?
    /// True once a person chose how the bot looks, in the editor that made it or by changing its picture or symbol since.
    /// A bot nobody chose for is given a face; see `needsFace`. Versions from before leave this out, which reads as nobody.
    public var iconChosen: Bool?
    /// The symbol a bot wears until it is given another, or a picture.
    public static let defaultSymbol = "sparkles"
    /// Whether it still looks as a bot does that nobody chose a picture or a symbol for. `symbols` are others an app gave
    /// its bots itself, as Pion does its starter team.
    public func needsFace(replacing symbols: Set<String> = []) -> Bool {
        let symbol = avatarSymbolName ?? Self.defaultSymbol
        return avatarImageData == nil && iconChosen != true && (symbol == Self.defaultSymbol || symbols.contains(symbol))
    }
    /// One short line the bot sets itself through Messenger, such as what it is busy with.
    public var status: String?
    /// When the bot last set its status; nil without one, or when nobody knows, as for a bot mirrored from an older Hub.
    public var statusSetAt: Date?
    /// Short enough for the bubble over a pinned bot.
    public static let statusLimit = 60
    /// An archived bot keeps everything but never runs and is left out of lists until unarchived.
    public var archivedAt: Date?
    /// A suspended bot stays listed but takes no new turn until then; `indefinitely` until someone unsuspends it.
    public var suspendedUntil: Date?

    public init(
        id: UUID = UUID(),
        displayName: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        harnessIdentifier: String? = nil,
        modelIdentifier: String? = nil,
        reasoningEffort: String? = nil,
        publicDescription: String? = nil,
        accentSeed: Int = Int.random(in: 0...5),
        avatarSymbolName: String? = nil,
        avatarColorIndex: Int? = nil,
        avatarImageData: Data? = nil,
        status: String? = nil,
        archivedAt: Date? = nil,
        suspendedUntil: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.harnessIdentifier = harnessIdentifier
        self.modelIdentifier = modelIdentifier
        self.reasoningEffort = reasoningEffort
        self.publicDescription = publicDescription
        self.accentSeed = accentSeed
        self.avatarSymbolName = avatarSymbolName
        self.avatarColorIndex = avatarColorIndex
        self.avatarImageData = avatarImageData
        self.status = status
        self.archivedAt = archivedAt
        self.suspendedUntil = suspendedUntil
    }

    /// When its status, set `interval` earlier, may no longer hold.
    public func statusStaleAt(after interval: TimeInterval) -> Date? { statusSetAt?.addingTimeInterval(interval) }

    /// Whether its status was set longer than `interval` ago, so it may no longer hold.
    public func isStatusStale(at now: Date = Date(), after interval: TimeInterval) -> Bool {
        statusStaleAt(after: interval).map { now > $0 } ?? false
    }

    /// Far enough off that the bot waits for someone to unsuspend it.
    public static let indefinitely = Date.distantFuture

    /// Whether it is suspended at `now`; a suspension that ran out no longer counts.
    public func isSuspended(at now: Date = Date()) -> Bool { suspendedUntil.map { $0 > now } ?? false }

    /// Whether it waits for someone to unsuspend it, rather than for a time.
    public var isSuspendedIndefinitely: Bool { suspendedUntil.map { $0 >= Self.indefinitely } ?? false }

    /// Whether task lists show its tasks: not while it is archived or suspended until someone unsuspends it, and
    /// again once it is back. A bot suspended until a time keeps showing them.
    public var showsTasks: Bool { archivedAt == nil && !isSuspendedIndefinitely }

    /// What a suspended bot shows: "Suspended until 14:20", "Suspended until 5 Nov at 09:00" or "Suspended".
    public static func suspension(until: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard until < Date(timeIntervalSinceNow: 50 * 365 * 86_400) else { return "Suspended" }
        let time = until.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(until, inSameDayAs: now) { return "Suspended until \(time)" }
        return "Suspended until \(until.formatted(.dateTime.day().month(.abbreviated))) at \(time)"
    }

    /// The bots suspended at `now`, each with what it shows, for the runtime to hold.
    public static func suspensions(of agents: [AgentRecord], now: Date = Date()) -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: agents.compactMap { agent in
            guard agent.archivedAt == nil, let until = agent.suspendedUntil, until > now else { return nil }
            return (agent.id, suspension(until: until, now: now))
        })
    }

    /// `GroupSuspension`'s rule, for the bots here.
    public static func groupSuspension(of agents: [AgentRecord], until: Date?, now: Date = Date()) -> [AgentRecord] {
        GroupSuspension.changed(agents, until: until, now: now)
    }

    public static func isGroupSuspended(_ agents: [AgentRecord], now: Date = Date()) -> Bool {
        GroupSuspension.isComplete(agents, now: now)
    }
}

extension AgentRecord: SuspendableBot {}

/// The device that keeps a group, and the group's ID there.
public struct KeptGroup: Codable, Hashable, Sendable {
    public var device: UUID
    public var conversation: UUID
    /// True once the device gave the copy the group's latest messages from before it began.
    public var filled: Bool?

    public init(device: UUID, conversation: UUID) {
        self.device = device
        self.conversation = conversation
    }
}

public enum ConversationKind: String, Codable, Hashable, Sendable {
    case direct
    case group
}

public struct BotConversation: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public var publicDescription: String?
    public let kind: ConversationKind
    public var participantIDs: [UUID]
    public let createdAt: Date
    public var updatedAt: Date
    /// Only groups are archived; a bot's direct conversation follows its bot.
    public var archivedAt: Date?
    /// The keeper's deadline, and the one line that offers to keep this group longer.
    public var archiveAt: Date?
    public var archiveWarningID: UUID?
    /// Folders a group on this Mac shares with its bots; nil when there are none.
    public var folders: [AgentFolder]?
    /// On a Noodle Hub, someone the bot's owner shared it with, who talks with it here.
    public var guest: ConversationGuest?
    /// The bot a person made this group's lead, if any. It hears each of the person's new messages a
    /// moment before the others, so it can answer or hand the message on before they all reply.
    public var leadID: UUID?
    /// On a Noodle Hub, the copy of a group one of its person's devices keeps, for the Hub's bots in it to take part
    /// from here. That device decides who is in it and is the only one that writes in it for the person.
    public var keptOn: KeptGroup?

    /// The lead while it is still a member of the group; nil otherwise.
    public var lead: UUID? {
        guard kind == .group, let leadID, participantIDs.contains(leadID) else { return nil }
        return leadID
    }

    public init(
        id: UUID = UUID(),
        displayName: String,
        publicDescription: String? = nil,
        kind: ConversationKind,
        participantIDs: [UUID],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        archivedAt: Date? = nil,
        folders: [AgentFolder]? = nil,
        guest: ConversationGuest? = nil,
        leadID: UUID? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.publicDescription = publicDescription
        self.kind = kind
        self.participantIDs = participantIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.archivedAt = archivedAt
        self.folders = folders
        self.guest = guest
        self.leadID = leadID
    }
}

extension BotConversation {
    /// Whether editing a group wakes its bots, in every app: who is in it or what it is for changed, which the
    /// group's notice tells them. A new name alone does not.
    public static func editWakesMembers(from before: BotConversation, to after: BotConversation) -> Bool {
        Set(before.participantIDs) != Set(after.participantIDs) || (before.publicDescription ?? "") != (after.publicDescription ?? "")
    }

    /// A group is archived itself; a bot's direct conversation follows its bot.
    public func isArchived(among agents: [AgentRecord]) -> Bool { isArchived(bot: Self.finding(in: agents)) }

    /// `bot` finds one by its ID, for an app that keeps them that way: with many chats, going through all bots for each
    /// costs more than all else.
    public func isArchived(bot: (UUID) -> AgentRecord?) -> Bool {
        if kind == .group { return archivedAt != nil }
        return participantIDs.first.flatMap(bot)?.archivedAt != nil
    }

    private static func finding(in agents: [AgentRecord]) -> (UUID) -> AgentRecord? { { id in agents.first { $0.id == id } } }

    /// Whether it waits for someone to unsuspend its bots: a bot's direct conversation follows its bot, and a group
    /// counts once each of its bots, archived ones aside, does. A suspension until a time does not count.
    public func isSuspendedIndefinitely(among agents: [AgentRecord]) -> Bool { isSuspendedIndefinitely(bot: Self.finding(in: agents)) }

    public func isSuspendedIndefinitely(bot: (UUID) -> AgentRecord?) -> Bool {
        let kept = participants(bot: bot).filter { $0.archivedAt == nil }
        return !kept.isEmpty && kept.allSatisfy(\.isSuspendedIndefinitely)
    }

    /// A conversation someone this Mac's bot is shared with keeps with it through a Hub is theirs; the bot reads it here.
    public var isShownHere: Bool { guest == nil }

    /// The conversation's bots that are still there, in its own order.
    public func participants(among agents: [AgentRecord]) -> [AgentRecord] { participants(bot: Self.finding(in: agents)) }

    public func participants(bot: (UUID) -> AgentRecord?) -> [AgentRecord] { participantIDs.compactMap(bot) }

    /// The bots a conversation's picture and member line show: archived bots leave a group's unless every one is
    /// archived; a direct conversation always shows its bot.
    public func shownParticipants(among agents: [AgentRecord]) -> [AgentRecord] { shownParticipants(bot: Self.finding(in: agents)) }

    public func shownParticipants(bot: (UUID) -> AgentRecord?) -> [AgentRecord] {
        let all = participants(bot: bot)
        guard kind == .group else { return all }
        let active = all.filter { $0.archivedAt == nil }
        return active.isEmpty ? all : active
    }

    /// What a front end calls the conversation: a bot's own by the bot's name, a group by its own.
    public func title(among agents: [AgentRecord]) -> String {
        if kind == .direct, let agent = participants(among: agents).first { return ConversationName.display(agent.displayName) }
        return ConversationName.display(displayName)
    }

    /// When anything was last said, by anyone, given its messages oldest first; renaming or editing does not count.
    /// The conversation list orders by it and shows it on each row.
    public func lastMessageDate(in messages: [ChatMessage]) -> Date {
        messages.last?.createdAt ?? createdAt
    }

    /// Whether a group's sheet changes it, in every app, so Save waits for a change: its name, description, members,
    /// folders or lead. Spaces around the words and the members' order are not a change.
    public func editChanges(name: String, description: String, members: Set<UUID>, folders: [AgentFolder], lead: UUID?) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines) != displayName
            || description.trimmingCharacters(in: .whitespacesAndNewlines) != (publicDescription ?? "")
            || members != Set(participantIDs) || folders != (self.folders ?? []) || lead != self.lead
    }
}

/// Why nothing can be sent in a conversation, as its message field says in every app, or nil when something can.
public enum ComposerAvailability {
    /// `members` are the conversation's participants, archived ones included; `member` is what the app calls them.
    public static func unavailableReason(for conversation: BotConversation, members: [AgentRecord], member: String) -> String? {
        if conversation.kind == .group {
            if conversation.archivedAt != nil { return "This group is archived" }
            return !members.isEmpty && members.allSatisfy({ $0.archivedAt != nil }) ? "Every \(member) in this group is archived" : nil
        }
        guard let agent = members.first, agent.archivedAt != nil else { return nil }
        return "\(agent.displayName) is archived"
    }
}

/// Someone other than a bot's owner who talks with it, as its bot knows them.
public struct ConversationGuest: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public enum MessageAuthor: Codable, Hashable, Sendable {
    case user
    case agent(UUID)
    case system
}

public enum MessageDelivery: String, Codable, Hashable, Sendable {
    case saved
    case queued
    case delivered
    case failed
}

extension MessageDelivery {
    /// Under the person's own message, in every app: whether it reached the conversation, and whether a bot got it.
    public var title: String {
        switch self {
        case .saved: "Saved"
        case .queued: "Sent"
        case .delivered: "Delivered"
        case .failed: "Not delivered"
        }
    }
}

public struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let conversationID: UUID
    public let author: MessageAuthor
    public let body: String
    public let createdAt: Date
    public var delivery: MessageDelivery
    public var attachmentIDs: [UUID]?
    public var reactions: [MessageReaction]?
    public var reactionChanges: [MessageReactionChange]?
    public var call: VoiceCallRecord?
    /// The task a person's message is about, when they wrote from the task.
    public var task: TaskReference?
    public var interrupt: Bool?
    /// True for a message written before the conversation was here, brought along with it, such as a group's latest
    /// messages given to a Hub's copy of a group kept on a Mac. It woke nobody here.
    public var imported: Bool?
    /// The `PrivateShare` its card shows; what was shared is never in the message.
    public var share: UUID?
    public var toolRequest: ToolRequest?
    /// A schedule edit is visible in the transcript but must not start a turn on a mirror.
    public var quietArchiveNotice: Bool?

    public init(
        id: UUID = UUID(),
        conversationID: UUID,
        author: MessageAuthor,
        body: String,
        createdAt: Date = Date(),
        delivery: MessageDelivery,
        attachmentIDs: [UUID] = []
    ) {
        self.id = id
        self.conversationID = conversationID
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.delivery = delivery
        self.attachmentIDs = attachmentIDs.isEmpty ? nil : attachmentIDs
    }

    public var attachments: [UUID] { attachmentIDs ?? [] }
}

public struct MessageReaction: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let author: MessageAuthor
    public let emoji: String
    public let createdAt: Date
    public let part: ReactionPart?

    public init(id: UUID, author: MessageAuthor, emoji: String, createdAt: Date, part: ReactionPart? = nil) {
        self.id = id
        self.author = author
        self.emoji = emoji
        self.createdAt = createdAt
        self.part = part
    }

    public static func isValidEmoji(_ value: String) -> Bool {
        value.count == 1 && value.unicodeScalars.contains {
            ($0.properties.isEmoji && $0.value > 127) || $0.value == 0x20E3
        }
    }
}

public struct MessageReactionChange: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let conversationID: UUID
    public let messageID: UUID
    public let sequence: Int
    public let author: MessageAuthor
    public let emoji: String
    public let removed: Bool
    public let createdAt: Date
    public var part: ReactionPart?
}

public struct MessengerReaction: Codable, Hashable, Sendable {
    public let emoji: String
    public let sender: MessengerIdentity
    public var part: ReactionPart?
    public var quote: String?
}

public struct MessengerReactionChange: Codable, Hashable, Sendable {
    public let id: UUID
    public let emoji: String
    public let removed: Bool
    public let sender: MessengerIdentity
    public let createdAt: Date
    public var part: ReactionPart?
    public var quote: String?
}

public struct ConversationAttachment: Identifiable, Codable, Hashable, Sendable {
    public let annotation: AttachmentAnnotation?
    /// Present for a link to a browser tab, computer or noodlet: its label and last picture.
    public let card: LinkCard?
    public let id: UUID
    public let conversationID: UUID
    public let originalFilename: String
    public let storedFilename: String
    public let mediaType: String
    public let byteCount: Int64
    public let createdAt: Date
    /// Present for link attachments. The owned file is a small .webloc bookmark, not downloaded page content.
    public let url: URL?
    public let voice: VoiceMessage?

    public init(
        id: UUID = UUID(),
        conversationID: UUID,
        originalFilename: String,
        storedFilename: String,
        mediaType: String,
        byteCount: Int64,
        createdAt: Date = Date(),
        url: URL? = nil,
        voice: VoiceMessage? = nil,
        card: LinkCard? = nil,
        annotation: AttachmentAnnotation? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.originalFilename = originalFilename
        self.storedFilename = storedFilename
        self.mediaType = mediaType
        self.byteCount = byteCount
        self.createdAt = createdAt
        self.url = url
        self.voice = voice
        self.card = card
        self.annotation = annotation
    }

    /// What a companion link points at; nil for files and web links.
    public var companion: CompanionLink? { url.flatMap(CompanionLink.init) }
}

public struct AgentInbox: Codable, Hashable, Sendable {
    public var conversationOffsets: [String: Int]
    public var reactionOffsets: [String: Int]?

    public init(conversationOffsets: [String: Int] = [:]) {
        self.conversationOffsets = conversationOffsets
    }
}

public enum MessengerHandle: String, Codable, Hashable, Sendable {
    /// The bot's owner.
    case user
    /// Someone the bot's owner shared it with.
    case guest
    case me
    case bot
    case system
}

public struct MessengerIdentity: Codable, Hashable, Sendable {
    public let handle: MessengerHandle
    public let agentID: UUID?
    public let displayName: String

    public init(handle: MessengerHandle, agentID: UUID? = nil, displayName: String) {
        self.handle = handle
        self.agentID = agentID
        self.displayName = displayName
    }
}

public struct MessengerAttachment: Codable, Hashable, Sendable {
    public let annotation: AttachmentAnnotation?
    public let card: LinkCard?
    public let id: UUID
    public let conversationID: UUID
    public let originalFilename: String
    public let storedFilename: String
    public let mediaType: String
    public let byteCount: Int64
    public let createdAt: Date
    public var absolutePath: String
    public let url: URL?
    public let voice: VoiceMessage?

    public init(attachment: ConversationAttachment, absolutePath: String) {
        id = attachment.id
        conversationID = attachment.conversationID
        originalFilename = attachment.originalFilename
        storedFilename = attachment.storedFilename
        mediaType = attachment.mediaType
        byteCount = attachment.byteCount
        createdAt = attachment.createdAt
        self.absolutePath = absolutePath
        url = attachment.url
        voice = attachment.voice
        card = attachment.card
        annotation = attachment.annotation?.forDelivery
    }
}

public struct MessengerDelivery: Codable, Hashable, Sendable {
    public let me: MessengerIdentity
    public let conversation: BotConversation
    public let participants: [MessengerIdentity]
    public let sender: MessengerIdentity
    public let message: ChatMessage
    public var attachments: [MessengerAttachment]
    public var reactions: [MessengerReaction]?
    public var reactionChange: MessengerReactionChange?

    public init(
        me: MessengerIdentity,
        conversation: BotConversation,
        participants: [MessengerIdentity],
        sender: MessengerIdentity,
        message: ChatMessage,
        attachments: [MessengerAttachment]
    ) {
        self.me = me
        self.conversation = conversation
        self.participants = participants
        self.sender = sender
        self.message = message
        self.attachments = attachments
    }
}

public struct MessengerParticipantStatus: Codable, Hashable, Sendable {
    public let participant: MessengerIdentity
    public let publicDescription: String?
    public let lastActiveAt: Date?
    /// Set while the bot is suspended: it takes no new turn until then, and messages wait for it.
    public let suspendedUntil: Date?
    /// True for the group's lead; left out for everyone else.
    public let isLead: Bool?
    /// False while the bot cannot answer, such as one whose Mac is not connected to its Hub; left out while it can.
    public let available: Bool?
    /// Why it cannot answer, while `available` is false.
    public let unavailableReason: String?
    /// The name of the machine it runs on: a Mac, a Noodle Hub or a Noodle Server.
    public let location: String?
    /// True when that is another machine than the one the reading bot runs on.
    public let remote: Bool?

    public init(
        participant: MessengerIdentity,
        publicDescription: String?,
        lastActiveAt: Date?,
        suspendedUntil: Date? = nil,
        isLead: Bool = false,
        unavailable reason: String? = nil,
        location: String? = nil,
        remote: Bool? = nil
    ) {
        self.participant = participant
        self.publicDescription = publicDescription
        self.lastActiveAt = lastActiveAt
        self.suspendedUntil = suspendedUntil
        self.isLead = isLead ? true : nil
        available = reason == nil ? nil : false
        unavailableReason = reason
        self.location = location
        self.remote = remote
    }
}

/// Where the bots of this data folder's conversations run: the machine itself, by its name, and each bot that runs
/// on another one, by that one's name. Kept by whatever runs the bots here, read by Messenger.
public struct AgentLocations: Codable, Equatable, Sendable {
    /// The name of this machine.
    public var here: String
    /// Bots that run on another machine, with its name.
    public var elsewhere: [UUID: String]

    public init(here: String, elsewhere: [UUID: String] = [:]) {
        self.here = here
        self.elsewhere = elsewhere
    }

    /// Where `agentID` runs, by name.
    public func location(of agentID: UUID) -> String { elsewhere[agentID] ?? here }
}

/// A bot a lead knows, from a group they share. Never its private backstory.
public struct MessengerKnownBot: Codable, Hashable, Sendable {
    public let participant: MessengerIdentity
    public let publicDescription: String?
    /// Set while the bot is suspended: it takes no new turn until then.
    public let suspendedUntil: Date?
}

public struct MessengerKnownBots: Codable, Hashable, Sendable {
    public let me: MessengerIdentity
    public let bots: [MessengerKnownBot]
}

public struct MessengerRoster: Codable, Hashable, Sendable {
    public let me: MessengerIdentity
    public let conversation: BotConversation
    public let participants: [MessengerParticipantStatus]

    public init(
        me: MessengerIdentity,
        conversation: BotConversation,
        participants: [MessengerParticipantStatus]
    ) {
        self.me = me
        self.conversation = conversation
        self.participants = participants
    }
}
