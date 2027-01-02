// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import PushWire
#if canImport(ImageIO)
import ImageIO
#endif
// Link events carry gamepads.
@_exported import SurfaceWire

/// The version of the requests below. A Hub serves the versions it knows and names the app
/// to update for any other, rather than failing mid-conversation. Adding a request, an event
/// or a field keeps the version; changing what one means raises it. A field added later must
/// decode with a default when missing, and a request that may grow takes a struct, since an
/// enum case cannot. `LinkCompatibilityTests` holds version 1 as sent and must keep decoding.
public enum LinkProtocol {
    public static let version = 1
    /// Files travel in pieces this size, each one request, so no request nears the message limit.
    public static let chunkSize = 512 * 1024
    public static let supportedVersions: ClosedRange<Int> = 1...1
    /// How a Hub from before a request answers it, so a device can do without.
    public static let unknownRequest = "This Noodle Hub does not know that request. Update Noodle Hub."
    /// How a Hub answers for a noodlet it no longer has open, as after it restarted.
    public static let noodletForgotten = "Open this noodlet again."

    public static func encode(_ request: LinkRequest) throws -> Data {
        try encoder.encode(Envelope(version: version, fetchesPictures: true, waitsWhilePacking: true, request: request))
    }

    /// Whether the device asks again for a noodlet's archive while the Hub still packs it, so
    /// `noodlet` may answer first, with the size of its files. Devices from before it was added get
    /// the answer once the archive is packed, with its size, as they always did.
    public static func waitsWhilePacking(_ data: Data) -> Bool {
        (try? decoder.decode(Header.self, from: data))?.waitsWhilePacking ?? false
    }

    /// Whether the device fetches pictures with `picture` itself, so lists may leave them out.
    /// Devices from before it was added get them in lists, as they always did.
    public static func fetchesPictures(_ data: Data) -> Bool {
        (try? decoder.decode(Header.self, from: data))?.fetchesPictures ?? false
    }

    /// The request, or the failure to answer with when it cannot be served.
    public static func decode(_ data: Data) -> Result<LinkRequest, LinkError> {
        guard let header = try? decoder.decode(Header.self, from: data) else {
            return .failure(LinkError("The request could not be read."))
        }
        if header.version > supportedVersions.upperBound {
            return .failure(LinkError("This device needs a newer Noodle Hub. Update Noodle Hub."))
        }
        if header.version < supportedVersions.lowerBound {
            return .failure(LinkError("This Noodle Hub needs a newer Noodle. Update Noodle."))
        }
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else {
            return .failure(LinkError(unknownRequest))
        }
        return .success(envelope.request)
    }

    public static func encode(_ response: LinkResponse) -> Data {
        (try? encoder.encode(response)) ?? Data()
    }

    public static func decodeResponse(_ data: Data) throws -> LinkResponse {
        do { return try decoder.decode(LinkResponse.self, from: data) }
        catch { throw LinkError("This Noodle Hub sent an answer this Noodle does not know. Update Noodle.") }
    }

    public static func encode(_ event: LinkEvent) -> Data {
        (try? encoder.encode(event)) ?? Data()
    }

    /// Events this Noodle does not know yet are skipped.
    public static func decodeEvent(_ data: Data) -> LinkEvent? {
        try? decoder.decode(LinkEvent.self, from: data)
    }

    private struct Header: Decodable {
        var version: Int
        var fetchesPictures: Bool?
        var waitsWhilePacking: Bool?
    }
    private struct Envelope: Codable {
        var version: Int
        var fetchesPictures: Bool?
        var waitsWhilePacking: Bool?
        var request: LinkRequest
    }

    package static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    package static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

public enum LinkRequest: Codable, Equatable, Sendable {
    /// Sent with the invitation's key, which works once: pairs `deviceKey` to the invitation's user.
    /// `proof` is `deviceKey`'s signature of the invitation's key, so nobody pairs a key they do not hold.
    case enroll(deviceKey: LinkPublicKey, proof: Data, deviceName: String)
    /// What the Hub lends this device's user.
    case status
    /// Keeps a stream open that the Hub pushes `LinkEvent`s down.
    case subscribe
    /// This user's bots on the Hub.
    case bots
    case createBot(LinkBotDraft)
    case updateBot(id: UUID, LinkBotDraft)
    case deleteBot(id: UUID)
    /// The other people on the Hub, to share a bot with. Answered with `people`.
    case people
    /// Shares one of this user's bots with exactly these other people on the Hub, each in a
    /// conversation of their own with it. Answers `bot`.
    case shareBot(id: UUID, people: [UUID])
    /// Changes this user's picture, as everyone on the Hub sees it, or nil for their initials. Answers `status`.
    case setAvatar(LinkAvatar?)
    /// This user's groups on the Hub: conversations with several of their bots.
    case groups
    /// Makes a group of this user's bots. Answers `group`.
    case createGroup(LinkGroupDraft)
    /// Renames a group or changes its bots. Answers `group`.
    case updateGroup(id: UUID, LinkGroupDraft)
    /// Deletes a group and its messages. Its bots stay.
    case deleteGroup(id: UUID)
    /// Gives the Hub's copy of a group this device keeps the group's latest messages from before the copy began, once,
    /// marked as imported. Answers `done`.
    case importToKeptGroup(id: UUID, messages: [LinkImportedMessage])
    /// Archives or brings back one of this user's bots or groups. Answers `done`.
    case archive(LinkArchiveChange)
    /// Suspends one of this user's bots for a while, or unsuspends it. Answers `done`. Only for a Hub
    /// whose status says `suspendsBots`.
    case suspend(LinkSuspension)
    /// Ends the turn one of this user's bots is working on, keeping its session; it goes back to idle
    /// and its unread messages wait for its next turn. Answers `done`. Only for a Hub whose status says `stopsBots`.
    case stop(botID: UUID)
    /// Starts a failed bot again, as Kick does in Noodle. Answers `done`, or `kickConfirmation`
    /// when the failure needs the person to agree first.
    case kick(botID: UUID)
    /// Agrees to what a `kickConfirmation` asked, once, while the bot is still failing that way.
    case confirmKick(botID: UUID, confirmationID: UUID)
    /// Starts the bot with a fresh context, keeping its workspace, memory and messages.
    case newSession(botID: UUID)
    /// Asks an idle bot to tidy its own workspace files, as Organize does in Noodle. Answers `done`;
    /// refused while the bot is busy.
    case organize(botID: UUID)
    /// Wakes this user's bots in a conversation to introduce themselves there, as bots do once
    /// made. Answers `done`.
    case introduce(conversationID: UUID)
    /// Messages of one of this user's conversations, from position `after` on.
    case messages(conversationID: UUID, after: Int)
    /// Part of a conversation, answered with `messages`: the newest first, earlier pages as the
    /// person scrolls back, or onward from where a device got to. Card pictures are left out;
    /// ask for each with `linkPreview` as its card comes into view.
    case messagePage(LinkMessagePage)
    /// Each message in this user's conversations that says a term, newest first, with the text around it.
    /// Answered with `messageMatches`.
    case searchMessages(LinkMessageSearch)
    /// Sends as this user. Attachments are uploaded first.
    case send(LinkOutgoingMessage)
    /// One piece of a file for a conversation, starting at `offset`. Pieces go in order.
    case upload(conversationID: UUID, attachment: LinkAttachment, offset: Int, data: Data)
    /// One piece of a conversation's file, starting at `offset`.
    case download(conversationID: UUID, attachmentID: UUID, offset: Int)
    /// Adds or removes this user's reaction to a message. Answers with the message.
    case react(LinkReactionChange)
    /// Current reactions for messages changed since this device last caught up.
    case reactionSync(LinkReactionSync)
    /// This user has read a conversation up to a message, on this device. The Hub keeps the
    /// furthest and pushes `readChanged` to the user's devices.
    case markRead(LinkReadMark)
    /// Pins or unpins one of this user's conversations, noodlets, computers or browsers, for all their devices. The Hub pushes `pinChanged`.
    case pin(LinkPin)
    /// Puts this user's pins in this order, for all their devices. The Hub pushes `pinChanged` for each
    /// that moved. Pins left out keep their places among the rest.
    case arrangePins([UUID])
    /// Approves or declines a call one of this user's bots is holding for them, listed in `LinkBot.approvals`.
    /// An approved one runs on the Hub before this answers `done`; the bot is woken with the outcome.
    case decideApproval(LinkApprovalDecision)
    /// The owner's one-time choice on a Mac Applet sheet, separate from tool approvals.
    case decideNoodletPermission(botID: UUID, questionID: UUID, allow: Bool)
    /// Approves a bot's calls to one tool for a while: those waiting, before this answers `done`, and new ones as the bot
    /// makes them. Only for a bot listed with `approvalGrants`.
    case allowApprovals(LinkApprovalAllowance)
    /// Stops one of those before it ends; the bot's next call to the tool waits again. Answered with `done`, also when it
    /// had ended.
    case stopApprovals(LinkApprovalStop)
    /// Shares files and secrets with one of this user's bots privately, or answers its request, listed in
    /// `LinkBot.shares`. Files are sent first with `uploadShareFile`. Answered with `done`.
    case sharePrivately(LinkShareDraft)
    /// One piece of a file for a private share, starting at `offset`. Pieces go in order. The Hub keeps them in memory
    /// only, until the share takes them. Answered with `done`.
    case uploadShareFile(LinkSharePiece)
    /// Declines a bot's request, or removes what was shared. Answered with `done`.
    case endShare(botID: UUID, shareID: UUID)
    /// Sets how one of this user's groups notifies them, for all their devices. The Hub pushes
    /// `notificationsChanged`. Only a Hub whose status says `mutesGroups` knows it.
    case setNotifications(LinkNotificationsChange)
    /// Sets how this user's groups that keep the default notify them, `all` or `mentions`, for all their devices.
    /// The Hub pushes `groupNotificationsChanged` and answers with `status`. Only a Hub whose status says
    /// `notifiesMentions` knows it.
    case setGroupNotifications(LinkNotifications)
    case ownerAway
    case setOwnerAway(LinkOwnerAway?)
    /// Where this device hears of unread replies while it is away from the Hub, or nil to stop.
    case pushTopic(LinkPushTopic)
    /// Lets the Hub ring this device through Noodle Push while it is away or Noodle is closed, or with no
    /// grant stops it. Answered with `done`. Only a Hub whose status says `ringsThroughPush` knows it.
    case callPush(LinkCallPush)
    /// Lets the Hub alert this device through Noodle Push while it is away, or stops it. Only for a Hub whose status says
    /// `repliesThroughPush`.
    case replyPush(LinkCallPush)
    case addressReader
    /// The phone grants a separate key read-only access to its bot summaries. Nil revokes it.
    case widgetAccess(key: LinkPublicKey?, proof: Data?, grant: CallGrant?)
    case widgetBots
    /// This user's tool connections on the Hub.
    case toolRequestOptions(botID: UUID, requestID: UUID)
    case answerToolRequest(botID: UUID, requestID: UUID, connectionID: UUID?)
    case connections
    /// Adds a connection, or changes one of this user's. It reaches no bot until assigned.
    case saveConnection(LinkConnectionDraft)
    /// The services the Hub offers ready to connect, in the order to show them.
    case toolCatalog
    /// Deletes one of this user's connections and its sign-in.
    case deleteConnection(id: UUID)
    /// Replaces which of this user's connections one of their bots may use.
    case assignConnections(botID: UUID, connectionIDs: [UUID])
    /// Starts signing a connection in. The Hub pushes `signInPage` to this device; `redirect`
    /// is where this device's browser returns.
    case signIn(connectionID: UUID, redirect: URL)
    /// The address the browser returned to, which carries the sign-in's answer.
    case finishSignIn(connectionID: UUID, callback: URL)
    /// This user's computers on the Hub.
    case computers
    /// The kinds of computer the Hub can make.
    case computerTemplates
    /// Starts making a computer for this user. Making one can take many minutes, so the Hub
    /// answers at once and pushes `computerCreated` with the same `requestID` when it is done.
    case createComputer(requestID: UUID, LinkComputerDraft)
    /// Changes one of this user's computers. Answers with it.
    case updateComputer(id: UUID, LinkComputerDraft)
    /// Replaces which of this user's computers one of their bots may use.
    case assignComputers(botID: UUID, computerIDs: [UUID])
    /// Moves one of this user's computers to the Trash on the Hub's Mac.
    case deleteComputer(id: UUID)
    /// A folder in one of this user's running computers, as Noodle Computer's Files lists it. `browsesComputerFiles` knows it.
    case computerFiles(LinkComputerFiles)
    /// Makes a folder in one of this user's computers, or renames, removes or copies what is in one. Answers done.
    case changeComputerFile(LinkComputerFileChange)
    /// A piece of a file in one of this user's computers, from `offset`: the first piece fetches it from the computer,
    /// and the Hub keeps it until the last is sent. Answers with a chunk.
    case downloadComputerFile(LinkComputerFileFetch)
    /// A piece of a file for one of this user's computers; the last one puts it there, replacing nothing. Answers done.
    case uploadComputerFile(LinkComputerFilePiece)
    /// Sent only after a Hub answers copyingComputerFile. Ask for the original answer, or stop the copy.
    case computerFileCopy(id: UUID, cancel: Bool)
    /// Opens the user's own shell in one of their computers, starting it if it is stopped, on a stream of its own:
    /// `surfaceOpened` first, then what the shell prints, a piece a frame, until it ends; or `surfaceFailed` and the end.
    /// The device sends what is typed and the terminal's size up it as `TerminalInput`. `opensComputerTerminals` knows it.
    case openComputerTerminal(LinkComputerTerminal)
    /// Opens something of this user's own live, as `openSurface` does what a card shows, with no card and as the person
    /// rather than a bot. `hasLibrary` knows it and the requests for the noodlets a card did not bring.
    case openOwn(LinkItem)
    /// The noodlets this user's bots made, as far as a bot presented them or a person opened them, and those a bot shared
    /// with them posted to them.
    case noodlets
    /// A piece of the preview video of one of this user's noodlets, from `offset`. Answers with a chunk.
    case noodletClip(id: UUID, offset: Int)
    /// This user's browsers on the Hub.
    case browsers
    /// Makes a browser for this user. Answers with it; it reaches no bot until assigned.
    case createBrowser(LinkBrowserDraft)
    /// Changes one of this user's browsers. Answers with it.
    case updateBrowser(id: UUID, LinkBrowserDraft)
    /// Deletes one of this user's browsers, with its sign-ins and history.
    case deleteBrowser(id: UUID)
    /// Replaces which of this user's browsers one of their bots may use.
    case assignBrowsers(botID: UUID, browserIDs: [UUID])
    /// Opens a channel showing what a link in one of this user's conversations points at, live.
    /// See `LinkSurface` for what travels on it.
    case openSurface(conversationID: UUID, attachmentID: UUID)
    /// The sign-in fields of the page a browser opened with `openSurface` shows, found once as the person
    /// watching asks, for their device to offer its own fields and passwords. Answered with `signInForm`.
    /// Only a Hub whose status says `signsInToBrowsers` knows it.
    case signInForm(conversationID: UUID, attachmentID: UUID)
    /// The same of one of this user's browsers opened with `openOwn`.
    case ownSignInForm(browserID: UUID)
    /// Fills the form `signInForm` found with what the person typed or picked, once. Answered with `done`.
    case fillSignIn(LinkSignInFill)
    /// Opens a channel for a voice call with the bot of one of this user's conversations. See
    /// `LinkCallEvent` for what comes down it; closing it hangs up.
    case startCall(LinkCallStart)
    /// The latest picture of what a link a bot shared points at, for its card, when the link
    /// itself carries none, as a noodlet's does not. Answered with `picture`.
    case linkPreview(conversationID: UUID, attachmentID: UUID)
    /// A small picture of a conversation's file, at most `pixels` on its long side, so a device shows
    /// it without downloading the file: a picture scaled down, a video's first frame, a PDF's first
    /// page. Answered with `picture`, empty for other files.
    case attachmentPreview(conversationID: UUID, attachmentID: UUID, pixels: Int)
    /// A live attachment’s title and preview, without opening it.
    case linkCard(conversationID: UUID, attachmentID: UUID)
    case linkCardClip(conversationID: UUID, attachmentID: UUID, previewRevision: String, offset: Int)
    /// A picture a list left out, answered with `picture`.
    case picture(LinkPictureOwner)
    /// A one-time invitation for another device of this user, when the Hub lets them pair
    /// their own devices. Answered with `invitation`.
    case invite
    /// For admins: the Hub's users with their devices, and the plans to put them on. Answered with `users`.
    case users
    /// For admins: adds a user who is not an admin. Answered with `user`.
    case addUser(LinkUserDraft)
    /// For admins: renames, moves or stops pairing a user who is not an admin. Answered with `user`.
    case updateUser(id: UUID, LinkUserDraft)
    /// For admins: removes a user who is not an admin, with their devices and everything they keep on the Hub.
    case removeUser(id: UUID)
    /// For admins: unpairs a device of a user who is not an admin.
    case removeDevice(id: UUID)
    /// For admins: a one-time invitation for a device of a user who is not an admin. Answered with `invitation`.
    case inviteUser(id: UUID)
    /// Unpairs this device from the Hub. Answered with `done`.
    case leave
    /// Readies a noodlet a bot shared in one of this user's conversations to run on this device.
    /// Answered with `noodlet`.
    case noodlet(conversationID: UUID, attachmentID: UUID)
    /// Readies one of this user's own noodlets to run on this device, as `noodlet` does the one a card shows. Answered
    /// with `noodlet`.
    case ownNoodlet(id: UUID)
    /// An ordered upload, acknowledged with done. The final piece publishes the copy.
    case shareNoodlet(LinkNoodletUpload)
    case setNoodletPeople(id: UUID, people: [UUID]?)
    case withdrawNoodlet(id: UUID)
    /// Lists copies for removal, without granting access to open them.
    case adminNoodlets
    /// A piece of the noodlet a `noodlet` answer readied, starting at `offset`. Answered with `chunk`,
    /// empty and with no total while the Hub is still packing it.
    case noodletArchive(grant: UUID, offset: Int)
    /// A page of the exact index bytes named on opening. Answered with chunk.
    case noodletIndex(LinkNoodletIndexRequest)
    /// Ordered ranges of this revision’s files or parts. Answered with noodletSlices.
    case noodletParts(LinkNoodletPartsRequest)
    /// A piece of one call a noodlet running on this device makes on its data and secrets, which
    /// stay on the Hub. Answered with `done` until the last piece, then with `noodletAnswer`.
    case noodletCall(LinkNoodletCall)
    /// Sets a conversation's background to a gradient, or to none. Answers `background`.
    case setBackground(LinkBackgroundChoice)
    /// One piece of a picture or video for a conversation's background, starting at `offset`. Pieces
    /// go in order; the last one sets it and answers `background`, the others `done`.
    case uploadBackground(LinkBackgroundPiece)
    /// One piece of a conversation's background file. Answered with `chunk`.
    case backgroundMedia(LinkBackgroundFetch)
    /// For a bot that runs on this device, which the people its owner shares it with talk to through the Hub.
    case host(LinkHostRequest)
    /// On the owner's own Mac: the Noodle Hubs it joined that one of its bots can be shared on, with who is on
    /// each. Answered with `hubSharing`.
    case hubSharing(botID: UUID)
    /// On the owner's own Mac: shares one of its bots with exactly `people` on one of those Hubs, by its ID
    /// there. Answered with `hubSharing`.
    case shareOnHub(botID: UUID, hub: String, people: [UUID])
    /// Takes the chat effect waiting in one of this user's conversations, now that this device shows it; it
    /// plays on no other device. Answered with `effect`, empty when none waits.
    case takeEffect(conversationID: UUID)
    /// Declines a call one of this user's bots placed, which rings on every device of theirs until
    /// one answers or declines it, or it expires. Answered with `done`. Answering is `startCall` with
    /// `answering`.
    case declineCall(id: UUID)
    /// The user's own bots that one of their devices runs and keeps on this Hub, which may join their groups here
    /// beside the Hub's bots. Answered with `hostedMembers`.
    case hostedMembers
    /// What bots used over a period: the user's own bots', or for an admin, everyone's or one person's. Answered
    /// with `usage`.
    case usage(LinkUsageQuery)
    /// What one of this user's own bots has been doing since the Hub started, as Show Activity shows it: the lines new or
    /// changed since a revision. Never for a bot shared with them. Answered with `activity`. Only a Hub whose status says
    /// `showsActivity` knows it.
    case activity(LinkActivityQuery)
    /// The same as it happens, while a window shows it: opens a channel the Hub sends a `LinkActivity` frame down at once,
    /// then each time the bot's activity changes, until the device closes it.
    case watchActivity(LinkActivityQuery)
}

/// One line of a bot's activity: what happened, and any output under it, which grows while a harness streams it.
public struct HubActivityLine: Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var title: String
    public var detail: String

    public init(id: UUID, date: Date, title: String, detail: String) {
        self.id = id; self.date = date; self.title = title; self.detail = detail
    }
}

/// Which bot's activity a device asks for, and how much of it it has.
public struct LinkActivityQuery: Codable, Equatable, Sendable {
    public var botID: UUID
    /// The `revision` of the last `LinkActivity` the device has; nil for every line the Hub keeps.
    public var after: Int?

    public init(botID: UUID, after: Int? = nil) {
        self.botID = botID
        self.after = after
    }
}

/// A bot's activity since a revision: each line added or changed since, whole, so one the device has replaces its copy,
/// and the revision that brings it up to now. The Hub keeps only the latest lines, and forgets them when it restarts; a
/// revision ahead of its own gets every line it keeps.
public struct LinkActivity: Codable, Equatable, Sendable {
    public var lines: [HubActivityLine]
    public var revision: Int

    /// The complete header at this revision, even on frames with no lines. An older Hub sends none.
    public var activityTitle: String?
    public var modelID: String?
    public var fallbackLogin: String?

    public init(lines: [HubActivityLine], revision: Int, activityTitle: String? = nil,
                modelID: String? = nil, fallbackLogin: String? = nil) {
        self.lines = lines
        self.revision = revision
        self.activityTitle = activityTitle
        self.modelID = modelID
        self.fallbackLogin = fallbackLogin
    }

    /// As it travels down a `watchActivity` channel, one to a frame.
    public var frame: Data { (try? LinkProtocol.encoder.encode(self)) ?? Data() }

    public init?(frame: Data) {
        guard let activity = try? LinkProtocol.decoder.decode(Self.self, from: frame) else { return nil }
        self = activity
    }
}

/// A chat effect a bot sent, waiting for its conversation to be seen. Its kind is a name; one an app does
/// not know is no effect there.
public struct LinkEffect: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: String

    public init(id: UUID, kind: String) {
        self.id = id
        self.kind = kind
    }
}

/// A Noodle Hub the owner's Mac joined, whose people one of the Mac's bots can be shared with.
public struct LinkHubSharing: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Everyone else on that Hub.
    public var people: [LinkPerson]
    public var sharedWith: [UUID]
    public var unavailable: Bool?

    public init(id: String, name: String, people: [LinkPerson], sharedWith: [UUID]) {
        self.id = id
        self.name = name
        self.people = people
        self.sharedWith = sharedWith
    }
}

/// What a device asks of the Hub for the bots it runs itself. The Hub keeps their conversations with
/// the people they are shared with, and the groups of their owner's they are in, and only the device that
/// published a bot may ask about it.
public enum LinkHostRequest: Codable, Equatable, Sendable {
    /// Keeps a bot of this device on the Hub, or changes it: its name, description and picture, nothing
    /// of how it runs. Its ID is the device's own for it. Answered with `hostedBot`; share it with `shareBot`,
    /// archive it with `archive` and take it off the Hub with `deleteBot`.
    case publish(id: UUID, LinkBotDraft)
    /// The bots this device hosts, with their conversations. Answered with `hostedBots`.
    case bots
    /// Part of one of their conversations, as `messagePage` reads one.
    case messagePage(LinkMessagePage)
    /// One piece of a file someone sent in one of their conversations. Answered with `chunk`.
    case download(conversationID: UUID, attachmentID: UUID, offset: Int)
    /// One piece of a file for the bot's next reply in one of their conversations. Answered with `done`.
    case upload(conversationID: UUID, attachment: LinkAttachment, offset: Int, data: Data)
    /// A reply from the bot, kept once however often it is sent. In a group, the Hub's bots there hear it.
    /// Answered with `message`.
    case reply(LinkHostedReply)
    /// The person's messages the bot has taken. Answered with `done`.
    case delivered(conversationID: UUID, messageIDs: [UUID])
    /// What the bot is doing, shown to the people it is shared with while this device is connected. Answered with `done`.
    case phase(botID: UUID, phase: LinkBotPhase)
    /// The bot's reaction to a message in one of its conversations, or taking it back. Answered with `message`.
    case react(LinkReactionChange)
    /// A chat effect the bot sent in one of its conversations, which waits on the Hub to be seen. `botID` names which
    /// of the device's bots sent it, in a group that may hold several. Answered with `done`.
    case effect(conversationID: UUID, id: UUID, kind: String, botID: UUID? = nil)
    /// Every permission question this device's bots have open now, replacing what it last sent; the Hub shows them to
    /// their owner alone, and only while this device follows it. Answered with `done`. Only for a Hub whose status
    /// says `takesHostedQuestions`.
    case questions([LinkHostedQuestion])
    /// Every call this device's bots hold for approval now, the same way: for their owner alone, kept by the Hub nowhere but
    /// in memory. Answered with `done`. Only for a Hub whose status says `takesHostedApprovals`.
    case approvals([LinkHostedApproval])
    /// Takes up the owner's answer named in `hostedDecision` or `hostedApprovalDecision`, right before carrying it out. Answered with `done` while
    /// the owner still waits for it, and refused after, so an answer that came too late is never carried out.
    case claimDecision(id: UUID)
    /// How that answer went. Answered with `done`.
    case decided(id: UUID, outcome: LinkDecisionOutcome)
}

/// How the owner's answer to a hosted bot's question went.
public enum LinkDecisionOutcome: Codable, Equatable, Sendable {
    case done
    /// The question was answered or closed before, such as on the device itself.
    case alreadyAnswered
    /// Nothing was allowed, and why.
    case failed(String)
}

/// A permission question one of a device's own bots has open.
public struct LinkHostedQuestion: Codable, Equatable, Sendable {
    public var botID: UUID
    public var question: LinkNoodletPermission

    public init(botID: UUID, question: LinkNoodletPermission) {
        self.botID = botID
        self.question = question
    }
}

/// The owner's answer, from another of their devices, to a question a bot has open on the device that runs it.
public struct LinkHostedDecision: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var botID: UUID
    /// The question as the owner saw it, which must be the one still open.
    public var question: LinkNoodletPermission
    public var allow: Bool
    /// How long the owner still waits when this is sent, so no clock has to agree. The device carries nothing out after.
    public var secondsLeft: Double

    public init(id: UUID = UUID(), botID: UUID, question: LinkNoodletPermission, allow: Bool, secondsLeft: Double) {
        self.id = id
        self.botID = botID
        self.question = question
        self.allow = allow
        self.secondsLeft = secondsLeft
    }
}

/// A call one of a device's own bots holds for approval, as the device tells a Hub. Whoever runs the Hub can read what is
/// in it, so the device sends nothing of a call the owner could not decide elsewhere anyway.
public struct LinkHostedApproval: Codable, Equatable, Identifiable, Sendable {
    /// The most characters of input and reason that are passed on. A longer call is decided on the device, as nobody should
    /// approve what was cut short.
    public static let longest = 4_000
    /// The most calls passed on at once, and how many bytes they may be together as they are sent: a character may take many.
    /// So what a device tells a Hub always fits into one message, of which it reads `LinkLimits.request`.
    public static let most = 50
    static let mostBytes = LinkLimits.request / 2
    static let longestDescription = 500

    public var botID: UUID
    public var id: UUID
    /// The call exactly as it will run; nil for one that only the device itself shows for now.
    public var approval: LinkApproval?

    /// Decides here, before anything is sent, whether the call may pass.
    public init(botID: UUID, _ approval: LinkApproval) {
        self.botID = botID
        id = approval.id
        guard approval.input.count + approval.reason.count <= Self.longest else { return }
        var passed = approval
        // The device's own conversations mean nothing to the Hub.
        passed.conversationID = botID
        // What the tool says of itself only explains, and may be a page.
        if passed.toolDescription.count > Self.longestDescription {
            passed.toolDescription = passed.toolDescription.prefix(Self.longestDescription) + "…"
        }
        self.approval = passed
    }

    /// What a device tells a Hub of the calls its bots hold: the oldest as they are, and of those beyond `most` only that they
    /// wait. They move up as others are decided.
    public static func list(_ held: [(bot: UUID, approval: LinkApproval)]) -> [LinkHostedApproval] {
        var calls = 0, bytes = 0
        return held.sorted { ($0.approval.createdAt, $0.approval.id.uuidString) < ($1.approval.createdAt, $1.approval.id.uuidString) }.map { call in
            var listed = LinkHostedApproval(botID: call.bot, call.approval)
            guard listed.approval != nil else { return listed }
            let size = (try? LinkProtocol.encode(LinkRequest.host(.approvals([listed]))).count) ?? .max
            if calls < most, size <= mostBytes - bytes { (calls, bytes) = (calls + 1, bytes + size) } else { listed.approval = nil }
            return listed
        }
    }
}

/// The owner's decision, from another of their devices, on a call a bot holds on the device that runs it.
public struct LinkHostedApprovalDecision: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var botID: UUID
    /// The call as the owner saw it, which must be the one still held.
    public var approval: LinkApproval
    public var approve: Bool
    /// As in `LinkHostedDecision`.
    public var secondsLeft: Double

    public init(id: UUID = UUID(), botID: UUID, approval: LinkApproval, approve: Bool, secondsLeft: Double) {
        self.id = id
        self.botID = botID
        self.approval = approval
        self.approve = approve
        self.secondsLeft = secondsLeft
    }
}

/// A bot a device hosts, with its conversation with each person it is shared with.
public struct LinkHostedBot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var conversations: [LinkGuestConversation]

    public init(id: UUID, conversations: [LinkGuestConversation]) {
        self.id = id
        self.conversations = conversations
    }
}

/// Someone a hosted bot is shared with, and their conversation with it.
public struct LinkGuestConversation: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var person: UUID
    public var name: String

    public init(id: UUID, person: UUID, name: String) {
        self.id = id
        self.person = person
        self.name = name
    }
}

/// A hosted bot's reply: its files uploaded first, its links sent along as their addresses.
public struct LinkHostedReply: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var id: UUID
    public var body: String
    public var attachmentIDs: [UUID]
    /// Links to web pages; links that open live on the device are not sent.
    public var links: [LinkAttachment]
    /// Which of the device's bots wrote it, in a group that may hold several. Nil for the conversation's only one,
    /// as from a device from before groups.
    public var botID: UUID?
    /// When the bot wrote it, for a reply written while the device could not reach the Hub; nil for now. The Hub takes
    /// no time later than its own now, nor one before the conversation began.
    public var writtenAt: Date?

    public init(conversationID: UUID, id: UUID, body: String, attachmentIDs: [UUID] = [], links: [LinkAttachment] = [],
                botID: UUID? = nil, writtenAt: Date? = nil) {
        self.conversationID = conversationID
        self.id = id
        self.body = body
        self.attachmentIDs = attachmentIDs
        self.links = links
        self.botID = botID
        self.writtenAt = writtenAt
    }

    private enum CodingKeys: String, CodingKey { case conversationID, id, body, attachmentIDs, links, botID, writtenAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationID = try c.decode(UUID.self, forKey: .conversationID)
        id = try c.decode(UUID.self, forKey: .id)
        body = try c.decode(.body, or: "")
        attachmentIDs = try c.decode(.attachmentIDs, or: [])
        links = try c.decode(.links, or: [])
        botID = try c.decodeIfPresent(UUID.self, forKey: .botID)
        writtenAt = try c.decodeIfPresent(Date.self, forKey: .writtenAt)
    }
}

/// A bot in its owner's groups on the Hub that one of their devices runs: as the group's devices show it, and
/// whether it can answer now. The Hub keeps nothing of how it works.
public struct LinkHostedMember: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Its name, description and picture; its picture itself comes with `picture`.
    public var draft: LinkBotDraft
    /// Whether the device that runs it is connected to the Hub. While it is not, the bot does not answer and the
    /// Hub's bots carry on without it.
    public var available: Bool
    /// The device that runs it, by its name.
    public var deviceName: String
    /// The permission questions it has open there, answered with `decideNoodletPermission`. Only in its owner's own
    /// `hostedMembers`, never in a group; nil without any, and from a Hub from before them.
    public var permissionQuestions: [LinkNoodletPermission]?
    /// The calls it holds there for its owner's approval, oldest first, decided one at a time with `decideApproval`. For
    /// its owner alone, as the questions; none has a conversation on this Hub.
    public var approvals: [LinkApproval]?
    /// How many more it holds that only that device shows, as they are too long to decide elsewhere or too many.
    public var approvalsOnDevice: Int?

    public init(id: UUID, draft: LinkBotDraft, available: Bool, deviceName: String,
                permissionQuestions: [LinkNoodletPermission]? = nil) {
        self.id = id
        self.draft = draft
        self.available = available
        self.deviceName = deviceName
        self.permissionQuestions = permissionQuestions
    }

    private enum CodingKeys: String, CodingKey { case id, draft, available, deviceName, permissionQuestions, approvals, approvalsOnDevice }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        draft = try c.decode(LinkBotDraft.self, forKey: .draft)
        available = try c.decode(.available, or: false)
        deviceName = try c.decode(.deviceName, or: "")
        permissionQuestions = try c.decodeIfPresent([LinkNoodletPermission].self, forKey: .permissionQuestions)
        approvals = try c.decodeIfPresent([LinkApproval].self, forKey: .approvals)
        approvalsOnDevice = try c.decodeIfPresent(Int.self, forKey: .approvalsOnDevice)
    }
}

/// A conversation's background, kept on the Hub so every device shows the same one.
public struct LinkBackground: Codable, Equatable, Sendable {
    /// One of Noodle's gradients, by name.
    public var preset: String?
    /// The picture or video, by a name that changes whenever it does, so a device fetches each once.
    public var media: String?
    /// `image`, `video`, `dynamicImage` or `shader`, as Noodle names them.
    public var mediaKind: String?

    public init(preset: String? = nil, media: String? = nil, mediaKind: String? = nil) {
        self.preset = preset
        self.media = media
        self.mediaKind = mediaKind
    }

    /// `media` when it is a name a Hub gives, a UUID with a known extension, so a device can keep
    /// the file under it: never a path, nor anything else a Hub could send.
    public var mediaFilename: String? {
        guard let media else { return nil }
        let parts = media.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil,
              ["jpg", "heic", "heif", "mov", "mp4", "m4v", "metal"].contains(parts[1]) else { return nil }
        return media
    }

    /// The name a device keeps the small copy under: a video plays as MP4, a shader stays Metal source,
    /// anything else is a JPEG.
    public var compactFilename: String? {
        let suffix = mediaKind == "video" ? "mp4" : mediaKind == "shader" ? "metal" : "jpg"
        return mediaFilename.map { "\($0.prefix { $0 != "." }).\(suffix)" }
    }
}

/// A gradient for a conversation's background, or nil for none.
public struct LinkBackgroundChoice: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var preset: String?

    public init(conversationID: UUID, preset: String?) {
        self.conversationID = conversationID
        self.preset = preset
    }
}

/// A piece of a picture or video for a conversation's background. Every piece of one file has its `upload`.
public struct LinkBackgroundPiece: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var upload: UUID
    /// Its extension says what it is.
    public var filename: String
    public var byteCount: Int
    public var offset: Int
    public var data: Data

    public init(conversationID: UUID, upload: UUID, filename: String, byteCount: Int, offset: Int, data: Data) {
        self.conversationID = conversationID
        self.upload = upload
        self.filename = filename
        self.byteCount = byteCount
        self.offset = offset
        self.data = data
    }
}

/// A piece of a conversation's background file, as the Hub keeps it, or `compact`: a small copy for a phone.
public struct LinkBackgroundFetch: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var media: String
    public var compact: Bool
    public var offset: Int

    public init(conversationID: UUID, media: String, compact: Bool, offset: Int) {
        self.conversationID = conversationID
        self.media = media
        self.compact = compact
        self.offset = offset
    }
}

/// A noodlet readied to run on a device.
public struct LinkNoodlet: Codable, Equatable, Sendable {
    /// Names this opening in `noodletArchive` and `noodletCall`, for this user only, for a while.
    public var grant: UUID
    /// The noodlet, the same whichever conversation shared it: its files are cached under it.
    public var noodletID: UUID
    /// Changes whenever its files do.
    public var revision: String
    /// The size of its files, unpacked.
    public var byteCount: Int
    /// Its noodlet.json, which says how it wants to run before its files are fetched.
    public var manifest: Data

    /// Missing on old Hubs, or while the Applet service needs an update.
    public var personalStore: Bool?
    public var replaySafeWrites: Bool?

    /// Assigned by the Hub to a direct copy. Absent for ordinary openings and on older Hubs.
    public var shareOwnerID: UUID?

    /// SHA-256 of the paged JSON index, absent while preparing it or on older Hubs.
    public var indexDigest: String?
    /// True only while an index is being built. Reopen the same source for a fresh grant.
    public var indexPending: Bool?
    public var archiveBytes: Int?

    public init(grant: UUID, noodletID: UUID, revision: String, byteCount: Int, manifest: Data,
                indexDigest: String? = nil, archiveBytes: Int? = nil, indexPending: Bool? = nil) {
        self.indexDigest = indexDigest
        self.indexPending = indexPending
        self.archiveBytes = archiveBytes
        self.grant = grant
        self.noodletID = noodletID
        self.revision = revision
        self.byteCount = byteCount
        self.manifest = manifest
    }
}

/// A piece of a call a noodlet's page makes on its data and secrets. A call that does not fit one
/// request goes in pieces of the same `id`, in order.
public struct LinkNoodletCall: Codable, Equatable, Sendable {
    public var pageID: UUID?
    public var grant: UUID
    public var id: UUID
    public var offset: Int
    public var total: Int
    /// This piece of the call, as its app encodes it.
    public var data: Data

    public init(grant: UUID, id: UUID, offset: Int, total: Int, data: Data, pageID: UUID? = nil) {
        self.pageID = pageID
        self.grant = grant
        self.id = id
        self.offset = offset
        self.total = total
        self.data = data
    }
}

extension LinkPublicKey {
    /// How devices name the Hub with this key among their spaces and lists.
    public var spaceKey: String { x963.base64EncodedString() }
}

/// Something of a person's own on their Hub, as the Hub's lists name it.
public enum LinkItem: Codable, Hashable, Sendable {
    case computer(UUID), browser(UUID), noodlet(UUID)
}

/// How a device reaches something to open: through a card a bot shared, or as the person's own.
public enum LinkSource: Hashable, Sendable {
    case card(conversationID: UUID, attachmentID: UUID)
    case own(LinkItem)

    /// What opens it live.
    public var surface: LinkRequest {
        switch self {
        case .card(let conversation, let attachment): .openSurface(conversationID: conversation, attachmentID: attachment)
        case .own(let item): .openOwn(item)
        }
    }

    /// What readies it to run on this device; nil for what is not a noodlet.
    public var noodlet: LinkRequest? {
        switch self {
        case .card(let conversation, let attachment): .noodlet(conversationID: conversation, attachmentID: attachment)
        case .own(.noodlet(let id)): .ownNoodlet(id: id)
        case .own: nil
        }
    }

    /// What finds the sign-in fields of its page; nil for what is not a browser.
    public var signInForm: LinkRequest? {
        switch self {
        case .card(let conversation, let attachment): .signInForm(conversationID: conversation, attachmentID: attachment)
        case .own(.browser(let id)): .ownSignInForm(browserID: id)
        case .own: nil
        }
    }
}

/// A noodlet one of a person's bots made, or a bot shared with them posted to them, as their Hub lists it.
public struct LinkKeptNoodlet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var share: LinkNoodletSharing?
    /// Controller support, distinct from a games category. Older Hubs omit it.
    public var hasControls: Bool?
    /// Runs only on the host. Open a live view without downloading the applet or its previews.
    public var streamOnly: Bool?
    /// Its noodlet.json, which says its title, category and icon.
    public var manifest: Data
    /// The bot that made it; nil on a person's own Mac for one no bot did.
    public var botID: UUID?
    /// When a person last opened it, on any device; nil for one of a bot shared with them.
    public var openedAt: Date?
    /// What changes whenever its preview picture does, which `picture` gives; nil without one.
    public var pictureRevision: String?
    /// The same of its preview video, which `noodletClip` gives.
    public var clipRevision: String?
    /// When its user pinned it in this Hub's space, which orders their pins; nil when they have not.
    public var pinnedAt: Date?

    public init(id: UUID, manifest: Data, botID: UUID? = nil, openedAt: Date? = nil, pictureRevision: String? = nil, clipRevision: String? = nil,
                pinnedAt: Date? = nil, hasControls: Bool? = nil, streamOnly: Bool? = nil) {
        self.id = id
        self.hasControls = hasControls
        self.streamOnly = streamOnly
        self.manifest = manifest
        self.botID = botID
        self.openedAt = openedAt
        self.pictureRevision = pictureRevision
        self.clipRevision = clipRevision
        self.pinnedAt = pinnedAt
    }
}

/// Whose picture: a bot's or a person's, the icon of a connection, computer or browser, or a noodlet's preview.
public enum LinkPictureOwner: Codable, Hashable, Sendable {
    case bot(UUID), connection(UUID), computer(UUID), browser(UUID), person(UUID), noodlet(UUID)
    /// What was last on a computer's screen; nil where nothing was seen yet, or it has none.
    case computerScreen(UUID)
}

/// Pictures travel apart from the lists that show them: a list carries each one's digest, and
/// a device fetches only those it does not keep yet.
public enum LinkPicture {
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether any of `pictured` shows a picture: listed with it, or with only its digest, as a Hub lists them.
    public static func shown(by pictured: [some LinkPictured]) -> (Data) -> Bool {
        let digests = Set(pictured.compactMap { $0.pictureDigest ?? $0.picture.map(digest) })
        return { digests.contains(digest($0)) }
    }

    package static func isDigest(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

/// Something a list shows with a picture that may travel apart from it.
public protocol LinkPictured: Sendable {
    static var pictureFolder: String { get }
    var pictureOwner: LinkPictureOwner { get }
    var picture: Data? { get set }
    var pictureDigest: String? { get set }
}

extension LinkPictured {
    /// As a list sends it to a device that fetches pictures itself.
    public var withoutPicture: Self {
        guard let picture else { return self }
        var copy = self
        copy.pictureDigest = LinkPicture.digest(picture)
        copy.picture = nil
        return copy
    }
}

extension LinkBot: LinkPictured {
    public static let pictureFolder = "Bots"
    public var pictureOwner: LinkPictureOwner { .bot(id) }
    public var picture: Data? {
        get { draft.avatarImageData }
        set { draft.avatarImageData = newValue }
    }
    public var pictureDigest: String? {
        get { draft.avatarImageDigest }
        set { draft.avatarImageDigest = newValue }
    }
}

/// In a folder of its own: fetching the Hub's bots' pictures forgets those that list no longer shows.
extension LinkHostedMember: LinkPictured {
    public static let pictureFolder = "HostedBots"
    public var pictureOwner: LinkPictureOwner { .bot(id) }
    public var picture: Data? {
        get { draft.avatarImageData }
        set { draft.avatarImageData = newValue }
    }
    public var pictureDigest: String? {
        get { draft.avatarImageDigest }
        set { draft.avatarImageDigest = newValue }
    }
}

extension LinkPerson: LinkPictured {
    public static let pictureFolder = "People"
    public var pictureOwner: LinkPictureOwner { .person(id) }
    public var picture: Data? {
        get { avatar?.image }
        set { avatar?.image = newValue }
    }
    public var pictureDigest: String? {
        get { avatar?.imageDigest }
        set { avatar?.imageDigest = newValue }
    }
}

extension LinkUser: LinkPictured {
    public static let pictureFolder = "Users"
    public var pictureOwner: LinkPictureOwner { .person(id) }
    public var picture: Data? {
        get { avatar?.image }
        set { avatar?.image = newValue }
    }
    public var pictureDigest: String? {
        get { avatar?.imageDigest }
        set { avatar?.imageDigest = newValue }
    }
}

extension LinkConnection: LinkPictured {
    public static let pictureFolder = "Connections"
    public var pictureOwner: LinkPictureOwner { .connection(id) }
    public var picture: Data? {
        get { iconData }
        set { iconData = newValue }
    }
    public var pictureDigest: String? {
        get { iconDigest }
        set { iconDigest = newValue }
    }
}

extension LinkComputer: LinkPictured {
    public static let pictureFolder = "Computers"
    public var pictureOwner: LinkPictureOwner { .computer(id) }
    public var picture: Data? {
        get { icon }
        set { icon = newValue }
    }
    public var pictureDigest: String? {
        get { iconDigest }
        set { iconDigest = newValue }
    }
}

extension LinkBrowser: LinkPictured {
    public static let pictureFolder = "Browsers"
    public var pictureOwner: LinkPictureOwner { .browser(id) }
    public var picture: Data? {
        get { icon }
        set { icon = newValue }
    }
    public var pictureDigest: String? {
        get { iconDigest }
        set { iconDigest = newValue }
    }
}

public struct LinkOwnerAway: Codable, Equatable, Sendable {
    public let until: Date
    public let note: String

    /// How many hours away a person is offered, as the Mac's Set Away offers them.
    public static let hours = [1, 4, 8, 12]

    public init(until: Date, note: String) {
        self.until = until
        self.note = note
    }
}

public enum LinkResponse: Codable, Equatable, Sendable {
    case addressReader(LinkAddressReader)
    case ownerAway(LinkOwnerAway?)
    case status(LinkStatus)
    case bots([LinkBot])
    case widgetBots([LinkWidgetBot])
    case bot(LinkBot)
    case groups([LinkGroup])
    case group(LinkGroup)
    case messages(LinkMessages)
    case reactionPage(LinkReactionPage)
    case messageMatches([LinkMessageMatch])
    case message(LinkMessage)
    case toolRequestOptions(LinkToolRequestOptions)
    case connections([LinkConnection])
    case connection(LinkConnection)
    case toolCatalog([LinkToolPreset])
    case computers([LinkComputer])
    case computer(LinkComputer)
    case computerTemplates([LinkComputerTemplate])
    case computerFiles(LinkComputerFolder)
    /// The computer is still copying. Only devices that sent a copyID understand this answer.
    case copyingComputerFile
    case browsers([LinkBrowser])
    case browser(LinkBrowser)
    case noodlets([LinkKeptNoodlet], unavailable: Bool? = nil, disabled: Bool? = nil)
    /// A piece of a file, and the file's full size.
    case chunk(data: Data, total: Int)
    /// A picture, or none when there is nothing to show yet.
    case picture(Data?)
    case linkCard(LinkCardInfo?)
    case invitation(LinkInvitation)
    case users(LinkUsers)
    case user(LinkUser)
    case people([LinkPerson])
    case kickConfirmation(LinkKickConfirmation)
    case noodlet(LinkNoodlet)
    case noodletSlices([LinkNoodletSlice])
    /// What a noodlet's call answered, as its app encodes it.
    case noodletAnswer(Data)
    case background(LinkBackground)
    case hostedBots([LinkHostedBot])
    case hostedBot(LinkHostedBot)
    case hubSharing([LinkHubSharing])
    case effect(LinkEffect?)
    case signInForm(LinkSignInForm)
    case hostedMembers([LinkHostedMember])
    /// A hosted bot's question was answered or closed before this answer came, so nothing was done with it.
    case alreadyAnswered
    case usage(LinkUsageSummary)
    case activity(LinkActivity)
    case done
    case failure(String)
}

/// Pushed down a subscription. Devices fetch what changed with ordinary requests.
public enum LinkEvent: Codable, Equatable, Sendable {
    case conversationChanged(conversationID: UUID, count: Int)
    case botsChanged
    /// This user's groups changed: made, renamed, deleted, or their bots changed.
    case groupsChanged
    /// A message already sent changed, as when someone reacted to it.
    case messageChanged(LinkMessage)
    /// What a bot is doing now.
    case botPhase(botID: UUID, phase: LinkBotPhase)
    /// This user read a conversation further, on one of their devices: every message sent up to `upTo`.
    case readChanged(conversationID: UUID, upTo: Date)
    /// This user pinned a conversation, noodlet, computer or browser, on one of their devices, or unpinned it: nil.
    case pinChanged(conversationID: UUID, pinnedAt: Date?)
    /// This user changed how one of their groups notifies them, on one of their devices.
    case notificationsChanged(conversationID: UUID, notifications: LinkNotifications)
    /// This user changed how their groups that keep the default notify them, on one of their devices.
    case groupNotificationsChanged(notifications: LinkNotifications)
    /// This user's connections, their sign-in or their bots changed.
    case connectionsChanged
    /// Open this page in the browser to sign a connection in, then send `finishSignIn`.
    case signInPage(connectionID: UUID, url: URL)
    /// This user's computers or their bots changed.
    case computersChanged
    /// A computer asked for with `createComputer` was made, or why it was not.
    case computerCreated(requestID: UUID, computer: LinkComputer?, error: String?)
    /// This user's browsers or their bots changed.
    case browsersChanged
    /// This user's noodlets changed, or one was opened.
    case noodletsChanged
    case noodletDataChanged(noodletID: UUID, path: String, personal: Bool, pageID: UUID? = nil)
    /// A surface channel is ready; video follows as `LinkSurface` packets.
    case surfaceOpened(sessionID: UUID)
    /// What a surface channel was opened for could not be shown, and why; the channel ends.
    case surfaceFailed(reason: String)
    /// The keys a game on a surface channel declared, sent before its video, for a viewer
    /// without a keyboard to show as a controller.
    case surfaceControls(controls: Gamepad)
    /// A conversation's background changed, on any device or on the Hub.
    case backgroundChanged(conversationID: UUID, background: LinkBackground)
    /// Pushed to admins: the Hub's users, their devices or its plans changed.
    case usersChanged
    /// A chat effect waits in one of this user's conversations, to be taken by the device that shows it.
    case effectWaiting(conversationID: UUID)
    /// One of this user's bots is calling them: ring until `callStopped`, or until it expires. Pushed again
    /// to a device that subscribes while it rings. Hubs from before calls never send it.
    case callRinging(LinkIncomingCall)
    /// A call that rang was answered on some device, declined, or not answered in time: stop ringing.
    case callStopped(id: UUID)
    /// Pushed to the device that runs `botID`: a note from the Hub to wake that bot with, such as an admin's notice
    /// to a group it is in. One given while the device was away comes once it subscribes again.
    case hostedNote(botID: UUID, note: String)
    /// Pushed to the device that runs the bot: its owner answered a question the bot has open there. The device takes it
    /// up with `claimDecision`, carries it out and says how it went with `decided`.
    case hostedDecision(LinkHostedDecision)
    /// The same for a call one of its bots holds.
    case hostedApprovalDecision(LinkHostedApprovalDecision)
}

/// Someone else on the Hub, as anyone sharing a bot sees them.
public struct LinkPerson: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Nil until they choose one: they show their initials. Its image travels apart, as `picture`.
    public var avatar: LinkAvatar?

    public init(id: UUID, name: String, avatar: LinkAvatar? = nil) {
        self.id = id
        self.name = name
        self.avatar = avatar
    }

    /// Who can talk to a bot shared with `people`, named, as Sharing says it.
    public static func sharingSummary(bot: String, people: [String]) -> String {
        let trimmed = bot.trimmingCharacters(in: .whitespacesAndNewlines)
        let bot = trimmed.isEmpty ? "this bot" : trimmed
        guard !people.isEmpty else { return "Only you can talk to \(bot)." }
        return "\(people.formatted(.list(type: .and))) can talk to \(bot) too."
    }
}

/// How a person shows on the Hub: a photo, or a symbol or their initials on a colour.
public struct LinkAvatar: Codable, Hashable, Sendable {
    /// Nil shows their initials.
    public var symbol: String?
    /// An index into the same colours as bots'.
    public var colour: Int
    public var image: Data?
    /// The image's digest. Sent without `image`, it keeps the one the Hub has.
    public var imageDigest: String?

    public init(symbol: String? = nil, colour: Int = 0, image: Data? = nil, imageDigest: String? = nil) {
        self.symbol = symbol
        self.colour = colour
        self.image = image
        self.imageDigest = imageDigest
    }

    private enum CodingKeys: String, CodingKey { case symbol, colour, image, imageDigest }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        colour = try c.decode(.colour, or: 0)
        image = try c.decodeIfPresent(Data.self, forKey: .image)
        imageDigest = try c.decodeIfPresent(String.self, forKey: .imageDigest)
    }

    /// What someone shows until they choose: their initials, on a colour of their own.
    public static func standard(for id: UUID?) -> LinkAvatar { LinkAvatar(colour: Int(id?.uuid.0 ?? 0)) }

    /// The first letters of the first two words of their name.
    public static func initials(of name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)).uppercased()
    }

    /// Whether it shows a photo, fetched yet or not.
    public var hasImage: Bool { image != nil || imageDigest != nil }

    public mutating func removeImage() {
        image = nil
        imageDigest = nil
    }

    /// As a change sends it: without the image when it is the one the Hub has.
    public var leavingOutKnownImage: LinkAvatar {
        var avatar = self
        if let image {
            if imageDigest == LinkPicture.digest(image) { avatar.image = nil } else { avatar.imageDigest = nil }
        }
        return avatar
    }
}

/// The Hub's users as its admins see them, and the plans they can be put on.
public struct LinkUsers: Codable, Equatable, Sendable {
    public var users: [LinkUser]
    public var plans: [LinkPlanChoice]

    public init(users: [LinkUser], plans: [LinkPlanChoice]) {
        self.users = users
        self.plans = plans
    }
}

public struct LinkUser: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var plan: UUID
    public var canPairDevices: Bool
    /// Admins are managed only on the Hub itself, so a device shows them without changing them.
    public var isAdmin: Bool
    public var isSuspended: Bool
    public var devices: [LinkUserDevice]
    /// Nil until they choose one: they show their initials. Its image travels apart, as `picture`.
    public var avatar: LinkAvatar?

    public init(id: UUID, name: String, plan: UUID, canPairDevices: Bool, isAdmin: Bool, devices: [LinkUserDevice],
                avatar: LinkAvatar? = nil, isSuspended: Bool = false) {
        self.id = id
        self.name = name
        self.plan = plan
        self.canPairDevices = canPairDevices
        self.isAdmin = isAdmin
        self.devices = devices
        self.avatar = avatar
        self.isSuspended = isSuspended
    }
    private enum CodingKeys: String, CodingKey {
        case id, name, plan, canPairDevices, isAdmin, devices, avatar, isSuspended
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        plan = try c.decode(UUID.self, forKey: .plan)
        canPairDevices = try c.decode(Bool.self, forKey: .canPairDevices)
        isAdmin = try c.decode(Bool.self, forKey: .isAdmin)
        devices = try c.decode([LinkUserDevice].self, forKey: .devices)
        avatar = try c.decodeIfPresent(LinkAvatar.self, forKey: .avatar)
        isSuspended = try c.decodeIfPresent(Bool.self, forKey: .isSuspended) ?? false
    }
}

public struct LinkUserDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var paired: Date
    public var lastSeen: Date?
    public var isConnected: Bool

    public init(id: UUID, name: String, paired: Date, lastSeen: Date?, isConnected: Bool) {
        self.id = id
        self.name = name
        self.paired = paired
        self.lastSeen = lastSeen
        self.isConnected = isConnected
    }
}

/// A plan a user can be put on. What it lends is set on the Hub.
public struct LinkPlanChoice: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// True for a plan that lends no harness, so bots can't run on the Hub for the people on it. Nil otherwise, and from an
    /// older Hub.
    public var noHarness: Bool?
    /// How many bots of each person would stop if they moved to it, without those none would. Nil from an older Hub.
    public var stopsBots: [UUID: Int]?

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// What an admin sets on a user they add or change. Nil fields stay as they are, or take the
/// Hub's defaults for a new user. There is no admin field: only the Hub itself makes admins.
public struct LinkUserDraft: Codable, Equatable, Sendable {
    public var name: String?
    public var plan: UUID?
    public var canPairDevices: Bool?
    public var isSuspended: Bool?

    public init(name: String? = nil, plan: UUID? = nil, canPairDevices: Bool? = nil, isSuspended: Bool? = nil) {
        self.name = name
        self.plan = plan
        self.canPairDevices = canPairDevices
        self.isSuspended = isSuspended
    }
}

/// What a device sets on a browser it makes or edits on the Hub. Nil fields stay as they are.
public struct LinkBrowserDraft: Codable, Equatable, Sendable {
    public var name: String
    public var description: String?
    public var symbol: String?
    public var colour: Int?

    public init(name: String, description: String? = nil, symbol: String? = nil, colour: Int? = nil) {
        self.name = name
        self.description = description
        self.symbol = symbol
        self.colour = colour
    }
}

/// A browser one user keeps on the Hub.
public struct LinkBrowser: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var description: String?
    public var symbol: String
    public var colour: Int
    public var icon: Data?
    /// The icon's digest, sent in its place when a list leaves it out.
    public var iconDigest: String?
    /// Bots may not use it while its owner has paused them.
    public var paused: Bool
    /// The bots it is assigned to.
    public var botIDs: [UUID]
    /// When its user pinned it in this Hub's space, which orders their pins; nil when they have not.
    public var pinnedAt: Date?

    public init(id: UUID, name: String, description: String? = nil, symbol: String = "globe", colour: Int = 0,
                icon: Data? = nil, paused: Bool = false, botIDs: [UUID] = [], pinnedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.symbol = symbol
        self.colour = colour
        self.icon = icon
        self.paused = paused
        self.botIDs = botIDs
        self.pinnedAt = pinnedAt
    }
}

/// What a device sets on a computer it makes or edits on the Hub. Nil fields stay as they are.
public struct LinkComputerDraft: Codable, Equatable, Sendable {
    /// The template a new computer is made from; ignored when editing.
    public var template: String?
    public var name: String
    public var description: String?
    public var symbol: String?
    public var colour: Int?

    public init(template: String? = nil, name: String, description: String? = nil, symbol: String? = nil, colour: Int? = nil) {
        self.template = template
        self.name = name
        self.description = description
        self.symbol = symbol
        self.colour = colour
    }
}

/// A computer one user keeps on the Hub.
/// A folder to list in one of the user's computers: a full path, or `~` for its home and what is under it.
public struct LinkComputerFiles: Codable, Equatable, Sendable {
    public var computerID: UUID
    public var path: String

    public init(computerID: UUID, path: String) {
        self.computerID = computerID
        self.path = path
    }
}

/// A folder's entries, folders first, and its full path, as the computer resolved it.
public struct LinkComputerFolder: Codable, Equatable, Sendable {
    public var path: String
    public var files: [LinkComputerFile]

    public init(path: String, files: [LinkComputerFile]) {
        self.path = path
        self.files = files
    }
}

/// An entry in a computer's folder. `kind` is file, directory or symlink; `version` changes whenever the file does,
/// so a copy of what someone saw is refused once it changed.
public struct LinkComputerFile: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    public var size: Int64
    public var modified: Date
    public var version: String

    public init(name: String, kind: String, size: Int64, modified: Date, version: String) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
        self.version = version
    }
}

/// A change in one of the user's computers: `change` is mkdir, rename, remove or copy. Rename and copy name the
/// `destination`, and a copy the `version` of the file as listed. A folder is removed only when it is empty.
public struct LinkComputerFileChange: Codable, Equatable, Sendable {
    public var computerID: UUID
    public var path: String
    public var change: String
    public var destination: String?
    public var version: String?

    public init(computerID: UUID, path: String, change: String, destination: String? = nil, version: String? = nil) {
        self.computerID = computerID
        self.path = path
        self.change = change
        self.destination = destination
        self.version = version
    }
}

/// One of the user's computers to open a shell in, at the size the device's terminal shows: 1–500 columns, 1–200 rows.
public struct LinkComputerTerminal: Codable, Equatable, Sendable {
    public var computerID: UUID
    public var columns: Int
    public var rows: Int

    public init(computerID: UUID, columns: Int, rows: Int) {
        self.computerID = computerID
        self.columns = columns
        self.rows = rows
    }
}

/// Which piece of a file in one of the user's computers to send.
public struct LinkComputerFileFetch: Codable, Equatable, Sendable {
    public var computerID: UUID
    public var path: String
    public var offset: Int

    /// Older devices omit this and wait for the copy in the original request.
    public var copyID: UUID?

    public init(computerID: UUID, path: String, offset: Int, copyID: UUID? = nil) {
        self.copyID = copyID
        self.computerID = computerID
        self.path = path
        self.offset = offset
    }
}

/// A piece of a file of `size` bytes for `path` in one of the user's computers, at `offset`. Pieces come in order.
public struct LinkComputerFilePiece: Codable, Equatable, Sendable {
    public var computerID: UUID
    public var path: String
    public var size: Int64
    public var offset: Int64
    public var data: Data

    /// Older devices omit this and wait for the copy in the original request.
    public var copyID: UUID?

    public init(computerID: UUID, path: String, size: Int64, offset: Int64, data: Data, copyID: UUID? = nil) {
        self.copyID = copyID
        self.computerID = computerID
        self.path = path
        self.size = size
        self.offset = offset
        self.data = data
    }
}

public struct LinkComputer: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var description: String?
    public var kind: String
    public var state: String
    public var symbol: String
    public var colour: Int
    public var icon: Data?
    /// The icon's digest, sent in its place when a list leaves it out.
    public var iconDigest: String?
    /// The bots it is assigned to.
    public var botIDs: [UUID]
    /// Whether it has a screen to watch, rather than terminals alone; nil from a Hub that does not say.
    public var hasDesktop: Bool?
    /// The release of its system it runs, as Ubuntu 24.04; nil for a kind without releases or from a Hub that does not say.
    public var release: String?
    /// When its user pinned it in this Hub's space, which orders their pins; nil when they have not.
    public var pinnedAt: Date?

    public init(id: UUID, name: String, description: String? = nil, kind: String, state: String, symbol: String,
                colour: Int = 0, icon: Data? = nil, botIDs: [UUID] = [], hasDesktop: Bool? = nil, release: String? = nil,
                pinnedAt: Date? = nil) {
        self.hasDesktop = hasDesktop
        self.release = release
        self.pinnedAt = pinnedAt
        self.id = id
        self.name = name
        self.description = description
        self.kind = kind
        self.state = state
        self.symbol = symbol
        self.colour = colour
        self.icon = icon
        self.botIDs = botIDs
    }

    /// What deleting one does, as its confirmation says, naming the bots that lose it.
    public static func deletionSummary(bots: [String]) -> String {
        LinkDeletion.summary("It moves to the Trash on the Hub", bots: bots)
    }
}

extension LinkBrowser {
    /// What deleting one does, as its confirmation says, naming the bots that lose it.
    public static func deletionSummary(bots: [String]) -> String {
        LinkDeletion.summary("Its sign-ins and history are erased for good", bots: bots)
    }
}

extension LinkConnection {
    /// What deleting one does, as its confirmation says, naming the bots that lose it.
    public static func deletionSummary(bots: [String]) -> String {
        LinkDeletion.summary("Its sign-in is deleted", bots: bots)
    }
}

private enum LinkDeletion {
    static func summary(_ effect: String, bots: [String]) -> String {
        let bots = bots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !bots.isEmpty else { return "\(effect)." }
        return "\(effect), and \(bots.formatted(.list(type: .and))) \(bots.count == 1 ? "loses" : "lose") it."
    }
}

/// A kind of computer the Hub can make, in one release of its system. A kind with several releases has a template for
/// each, with the same `kind`, so a device offers the kind once with a choice of its releases.
public struct LinkComputerTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var symbol: String
    /// Its system's family, as Linux; nil for a kind without releases or from a Hub that does not say.
    public var kind: String?
    /// The release of the system it installs, as Ubuntu 24.04.
    public var release: String?

    public init(id: String, name: String, description: String, symbol: String, kind: String? = nil, release: String? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.symbol = symbol
        self.kind = kind
        self.release = release
    }
}

/// What a device sets on a tool connection it keeps on the Hub.
public struct LinkConnectionDraft: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var endpoint: URL
    public var description: String
    public var instructions: String

    public init(id: UUID = UUID(), name: String, endpoint: URL, description: String = "", instructions: String = "") {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.description = description
        self.instructions = instructions
    }
}

/// A service the Hub offers ready to connect. Saving it takes `name` and `endpoint`, with
/// `summary` as the description and `instructions` as they are.
public struct LinkToolPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var instructions: String
    public var endpoint: URL
    /// Shown beside the name, as "Experimental".
    public var badge: String?
    public var icon: Data?

    public init(id: String, name: String, summary: String, instructions: String, endpoint: URL, badge: String? = nil, icon: Data? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
        self.instructions = instructions
        self.endpoint = endpoint
        self.badge = badge
        self.icon = icon
    }
}

extension LinkConnectionDraft {
    /// A new connection to a service the Hub offers: its name and address, its summary as the description and its
    /// instructions as they are.
    public init(preset: LinkToolPreset) {
        self.init(name: preset.name, endpoint: preset.endpoint, description: preset.summary, instructions: preset.instructions)
    }
}

/// A tool connection one user keeps on the Hub.
public struct LinkConnection: Codable, Equatable, Identifiable, Sendable {
    public var draft: LinkConnectionDraft
    public var iconData: Data?
    /// The icon's digest, sent in its place when a list leaves it out.
    public var iconDigest: String?
    /// The bots it is assigned to.
    public var botIDs: [UUID]
    public var signedIn: Bool
    /// Why it last failed, safe to show.
    public var problem: String?
    public var id: UUID { draft.id }

    public init(draft: LinkConnectionDraft, iconData: Data? = nil, botIDs: [UUID] = [], signedIn: Bool = false, problem: String? = nil) {
        self.draft = draft
        self.iconData = iconData
        self.botIDs = botIDs
        self.signedIn = signedIn
        self.problem = problem
    }
}

public struct LinkStatus: Codable, Equatable, Sendable {
    public var hubName: String
    public var userName: String
    public var planName: String
    public var harnesses: [LinkHarness]
    /// The Hub's current addresses, so a device keeps up when they change.
    public var endpoints: [LinkEndpoint]
    /// The newest request version this Hub serves.
    public var protocolVersion: Int
    /// Whether the user may ask for an invitation for another of their devices with `invite`.
    public var canPairDevices: Bool
    /// Whether the user may manage the Hub's other users with `users` and the requests after it.
    public var isAdmin: Bool
    /// Whether the user may share their bots with other people on the Hub with `shareBot`.
    public var canShareBots: Bool
    /// Who the user is, to fetch their own picture with `picture`. Nil from a Hub without pictures of people.
    public var userID: UUID?
    /// The user's picture, its image left out. Nil while they show their initials.
    public var avatar: LinkAvatar?
    /// The image model bots with Image Generation use. Nil while the Hub has none downloaded.
    public var imageModel: String?
    /// Whether the Hub keeps the `annotation` of the files it is sent, so a device may offer to comment on one.
    public var keepsAnnotations: Bool
    /// Whether the Hub finds and fills the sign-in fields of a browser someone watches live, with
    /// `signInForm` and `fillSignIn`, so a device may offer to sign in.
    public var signsInToBrowsers: Bool
    /// Whether the Hub rings this device through Noodle Push while it is away, once it has a grant from `callPush`.
    public var ringsThroughPush: Bool
    /// When the grant the Hub keeps for this device runs out. Nil while it keeps none, as before the first or
    /// after Push said the phone must register again; the device sends a new one then, or once this nears.
    public var callPushExpiresAt: Date?
    /// Whether the Hub tells this device of replies, held calls and questions through Noodle Push while it is away, once
    /// it has a grant from `replyPush`. Nil where it does not, as from a Hub that uses iCloud.
    public var repliesThroughPush: Bool?
    /// When the grant the Hub keeps for that runs out. Nil while it keeps none.
    public var replyPushExpiresAt: Date?
    public var supportsWidgets: Bool { widgetAccess == true }
    /// Older Hubs offered widget refresh whenever they could wake a phone for a call.
    public var supportsWidgetPush: Bool { supportsWidgets && (widgetPush ?? ringsThroughPush) }
    public var widgetPush: Bool?
    public var widgetAccess: Bool?
    /// A dedicated request retrieves the key. It must never be part of status or diagnostics.
    public var addressLookup: Bool?
    public var widgetPushExpiresAt: Date?
    /// Whether the Hub says why a bot does not answer for now, as each `LinkBot.pause`, so a bot it lists without one runs.
    public var explainsPauses: Bool
    /// Whether the Hub keeps how each group notifies its user, as `LinkGroup.notifications`, and takes
    /// `setNotifications`, so a device may offer to mute a group.
    public var mutesGroups: Bool
    /// Whether the Hub knows Mentions only, for a group and for all of them, and takes `setGroupNotifications`.
    public var notifiesMentions: Bool
    /// How this user's groups that keep the default notify them. Nil for every reply.
    public var groupNotifications: LinkNotifications?
    /// Whether the Hub takes `suspend` and lists each bot's `suspendedUntil`, so a device may offer to suspend one.
    public var suspendsBots: Bool
    /// Whether the Hub takes `stop`, so a device may offer to stop a working bot.
    public var stopsBots: Bool
    /// Whether the user's groups here may hold bots their devices run, as `hostedMembers` lists them, so a Mac may
    /// offer its own bots for a group here.
    public var hostsGroupMembers: Bool
    /// True when the user's plan lends no harness, as a choice: bots can't run on the Hub for them, and `harnesses` is empty.
    /// Nil when it lends some, even if those are off for now, and from an older Hub.
    public var noHarness: Bool?
    /// Whether the Hub shows its user the permission questions of bots their devices run, so a Mac may send `questions`.
    public var takesHostedQuestions: Bool?
    /// Whether a device may also show its bots' held calls to their owner here. Nil from an older Hub.
    public var takesHostedApprovals: Bool?
    /// Only true authorizes a device to send group archive commands. Older Hubs omit this.
    public var schedulesGroupArchive: Bool?
    /// Whether the Hub shows its user their own bots' activity, with `activity` and `watchActivity`, so a device may offer
    /// Show Activity for them.
    public var showsActivity: Bool
    /// Whether the Hub takes `computerFiles` and the requests after it, so a device may offer to browse a computer's files.
    public var browsesComputerFiles: Bool
    /// Whether the Hub takes `openComputerTerminal`, so a device may offer a computer's terminal.
    public var opensComputerTerminals: Bool
    /// Whether the Hub lists its user's noodlets and opens their own things with no card, so a device may show them in
    /// its Library.
    public var hasLibrary: Bool
    /// Absent on older Hubs. False means an administrator has not enabled sharing.
    public var acceptsNoodlets: Bool?
    /// Whether the user may run noodlets on the Hub and watch them live, so a device may offer Run on Hub. A Hub from
    /// before it could say lets everyone.
    public var streamsNoodlets: Bool
    /// Whether the user's plan includes computers, so a device may offer to make one. A Hub from before it could say
    /// includes them for everyone.
    public var offersComputers: Bool
    /// Whether the user's plan includes browsers, so a device may offer to make one. A Hub from before it could say
    /// includes them for everyone.
    public var offersBrowsers: Bool
    /// Whether the user's plan includes noodlets. A Hub from before it could say includes them for everyone.
    public var offersNoodlets: Bool

    public init(hubName: String, userName: String, planName: String, harnesses: [LinkHarness], endpoints: [LinkEndpoint],
                protocolVersion: Int = LinkProtocol.version, canPairDevices: Bool = false, isAdmin: Bool = false,
                canShareBots: Bool = false, userID: UUID? = nil, avatar: LinkAvatar? = nil, imageModel: String? = nil,
                keepsAnnotations: Bool = false, signsInToBrowsers: Bool = false, ringsThroughPush: Bool = false,
                callPushExpiresAt: Date? = nil, explainsPauses: Bool = false, mutesGroups: Bool = false,
                notifiesMentions: Bool = false, groupNotifications: LinkNotifications? = nil, suspendsBots: Bool = false,
                stopsBots: Bool = false, hostsGroupMembers: Bool = false, showsActivity: Bool = false,
                browsesComputerFiles: Bool = false, opensComputerTerminals: Bool = false,
                hasLibrary: Bool = false, streamsNoodlets: Bool = true, offersComputers: Bool = true,
                offersBrowsers: Bool = true, offersNoodlets: Bool = true, schedulesGroupArchive: Bool? = nil) {
        self.hubName = hubName
        self.userName = userName
        self.planName = planName
        self.harnesses = harnesses
        self.endpoints = endpoints
        self.protocolVersion = protocolVersion
        self.canPairDevices = canPairDevices
        self.isAdmin = isAdmin
        self.canShareBots = canShareBots
        self.userID = userID
        self.avatar = avatar
        self.imageModel = imageModel
        self.keepsAnnotations = keepsAnnotations
        self.signsInToBrowsers = signsInToBrowsers
        self.ringsThroughPush = ringsThroughPush
        self.callPushExpiresAt = callPushExpiresAt
        self.explainsPauses = explainsPauses
        self.mutesGroups = mutesGroups
        self.notifiesMentions = notifiesMentions
        self.groupNotifications = groupNotifications
        self.suspendsBots = suspendsBots
        self.stopsBots = stopsBots
        self.hostsGroupMembers = hostsGroupMembers
        self.schedulesGroupArchive = schedulesGroupArchive
        self.showsActivity = showsActivity
        self.browsesComputerFiles = browsesComputerFiles
        self.opensComputerTerminals = opensComputerTerminals
        self.hasLibrary = hasLibrary
        self.streamsNoodlets = streamsNoodlets
        self.offersComputers = offersComputers
        self.offersBrowsers = offersBrowsers
        self.offersNoodlets = offersNoodlets
    }

    private enum CodingKeys: String, CodingKey {
        case hubName, userName, planName, harnesses, endpoints, protocolVersion, canPairDevices, isAdmin, canShareBots, userID, avatar, imageModel,
             keepsAnnotations, signsInToBrowsers, ringsThroughPush, callPushExpiresAt, repliesThroughPush, replyPushExpiresAt, addressLookup, widgetAccess, widgetPush, widgetPushExpiresAt, explainsPauses, mutesGroups,
             notifiesMentions, groupNotifications, suspendsBots, stopsBots, hostsGroupMembers, noHarness, takesHostedQuestions, takesHostedApprovals, schedulesGroupArchive, showsActivity, browsesComputerFiles,
             opensComputerTerminals, hasLibrary, acceptsNoodlets, streamsNoodlets, offersComputers, offersBrowsers, offersNoodlets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hubName = try c.decode(String.self, forKey: .hubName)
        userName = try c.decode(.userName, or: "")
        planName = try c.decode(.planName, or: "")
        harnesses = try c.decode(.harnesses, or: [])
        endpoints = try c.decode(.endpoints, or: [])
        protocolVersion = try c.decode(.protocolVersion, or: 1)
        canPairDevices = try c.decode(.canPairDevices, or: false)
        isAdmin = try c.decode(.isAdmin, or: false)
        canShareBots = try c.decode(.canShareBots, or: false)
        userID = try c.decodeIfPresent(UUID.self, forKey: .userID)
        avatar = try c.decodeIfPresent(LinkAvatar.self, forKey: .avatar)
        imageModel = try c.decodeIfPresent(String.self, forKey: .imageModel)
        keepsAnnotations = try c.decode(.keepsAnnotations, or: false)
        signsInToBrowsers = try c.decode(.signsInToBrowsers, or: false)
        ringsThroughPush = try c.decode(.ringsThroughPush, or: false)
        repliesThroughPush = try c.decodeIfPresent(Bool.self, forKey: .repliesThroughPush)
        replyPushExpiresAt = try c.decodeIfPresent(Date.self, forKey: .replyPushExpiresAt)
        addressLookup = try c.decodeIfPresent(Bool.self, forKey: .addressLookup)
        widgetAccess = try c.decodeIfPresent(Bool.self, forKey: .widgetAccess)
        widgetPush = try c.decodeIfPresent(Bool.self, forKey: .widgetPush)
        widgetPushExpiresAt = try c.decodeIfPresent(Date.self, forKey: .widgetPushExpiresAt)
        callPushExpiresAt = try c.decodeIfPresent(Date.self, forKey: .callPushExpiresAt)
        explainsPauses = try c.decode(.explainsPauses, or: false)
        mutesGroups = try c.decode(.mutesGroups, or: false)
        notifiesMentions = try c.decode(.notifiesMentions, or: false)
        groupNotifications = try c.decodeIfPresent(LinkNotifications.self, forKey: .groupNotifications)
        suspendsBots = try c.decode(.suspendsBots, or: false)
        stopsBots = try c.decode(.stopsBots, or: false)
        hostsGroupMembers = try c.decode(.hostsGroupMembers, or: false)
        noHarness = try c.decodeIfPresent(Bool.self, forKey: .noHarness)
        takesHostedQuestions = try c.decodeIfPresent(Bool.self, forKey: .takesHostedQuestions)
        takesHostedApprovals = try c.decodeIfPresent(Bool.self, forKey: .takesHostedApprovals)
        schedulesGroupArchive = try c.decodeIfPresent(Bool.self, forKey: .schedulesGroupArchive)
        showsActivity = try c.decode(.showsActivity, or: false)
        browsesComputerFiles = try c.decode(.browsesComputerFiles, or: false)
        opensComputerTerminals = try c.decode(.opensComputerTerminals, or: false)
        acceptsNoodlets = try c.decodeIfPresent(Bool.self, forKey: .acceptsNoodlets)
        hasLibrary = try c.decode(.hasLibrary, or: false)
        streamsNoodlets = try c.decode(.streamsNoodlets, or: true)
        offersComputers = try c.decode(.offersComputers, or: true)
        offersBrowsers = try c.decode(.offersBrowsers, or: true)
        offersNoodlets = try c.decode(.offersNoodlets, or: true)
    }
}

/// A harness login the Hub lends. `profile` and `profileName` are nil for the harness's own login.
public struct LinkHarness: Codable, Hashable, Sendable {
    public var provider: String
    public var providerName: String
    public var profile: UUID?
    public var profileName: String?
    /// The models a bot on it may use, as far as the Hub knows them; empty from a Hub that does not say.
    public var models: [LinkModel]
    /// Only `models` may be used, so a bot cannot be left on the harness default.
    public var restrictsModels: Bool
    /// The voices a bot on it can speak with on calls; empty when it takes no calls.
    public var voices: [LinkCallVoice]

    public init(provider: String, providerName: String, profile: UUID? = nil, profileName: String?,
                models: [LinkModel] = [], restrictsModels: Bool = false, voices: [LinkCallVoice] = []) {
        self.provider = provider
        self.providerName = providerName
        self.profile = profile
        self.profileName = profileName
        self.models = models
        self.restrictsModels = restrictsModels
        self.voices = voices
    }

    private enum CodingKeys: String, CodingKey { case provider, providerName, profile, profileName, models, restrictsModels, voices }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        providerName = try c.decode(.providerName, or: provider)
        profile = try c.decodeIfPresent(UUID.self, forKey: .profile)
        profileName = try c.decodeIfPresent(String.self, forKey: .profileName)
        models = try c.decode(.models, or: [])
        restrictsModels = try c.decode(.restrictsModels, or: false)
        voices = try c.decode(.voices, or: [])
    }

    /// What a new bot starts on: the first model when the plan leaves no harness default.
    public var initialModel: String? { restrictsModels ? models.first?.id : nil }
}

/// A model a lent harness offers.
public struct LinkModel: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// The reasoning efforts a bot on it may choose; empty when it has none, or from a Hub that does not say.
    public var efforts: [LinkEffort]
    /// The effort the model uses when the bot leaves it on Default.
    public var defaultEffort: String?

    public init(id: String, name: String, efforts: [LinkEffort] = [], defaultEffort: String? = nil) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.defaultEffort = defaultEffort
    }

    private enum CodingKeys: String, CodingKey { case id, name, efforts, defaultEffort }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        efforts = try c.decode(.efforts, or: [])
        defaultEffort = try c.decodeIfPresent(String.self, forKey: .defaultEffort)
    }
}

/// A reasoning effort a model offers.
public struct LinkEffort: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What a device sets on a bot it keeps on the Hub.
public struct LinkBotDraft: Codable, Equatable, Sendable {
    public var name: String
    public var provider: String
    public var profile: UUID?
    public var model: String?
    public var reasoningEffort: String?
    public var publicDescription: String
    public var backstory: String
    public var avatarSymbolName: String?
    public var avatarColorIndex: Int
    public var avatarImageData: Data?
    /// The picture the Hub has. Sent without `avatarImageData`, it keeps that picture.
    public var avatarImageDigest: String?
    /// The voice it speaks with on calls. Nil leaves it to the Hub, which picks one for its name.
    public var voice: String?
    /// Whether it may make images with the Hub's image models.
    public var imageGeneration = false
    /// Sent when making a bot without asking the person for its icon, which the Hub then picks where it can. Nil, as from a
    /// device that asks or one from before this, keeps the icon as it is here. Read only when the bot is made.
    public var hubPicksFace: Bool?

    public init(name: String, provider: String, profile: UUID? = nil, model: String? = nil, reasoningEffort: String? = nil,
                publicDescription: String = "", backstory: String = "", avatarSymbolName: String? = nil,
                avatarColorIndex: Int = 0, avatarImageData: Data? = nil) {
        self.name = name
        self.provider = provider
        self.profile = profile
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.publicDescription = publicDescription
        self.backstory = backstory
        self.avatarSymbolName = avatarSymbolName
        self.avatarColorIndex = avatarColorIndex
        self.avatarImageData = avatarImageData
    }

    private enum CodingKeys: String, CodingKey {
        case name, provider, profile, model, reasoningEffort, publicDescription, backstory, avatarSymbolName, avatarColorIndex, avatarImageData,
             avatarImageDigest, voice, imageGeneration, hubPicksFace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        provider = try c.decode(String.self, forKey: .provider)
        profile = try c.decodeIfPresent(UUID.self, forKey: .profile)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort)
        publicDescription = try c.decode(.publicDescription, or: "")
        backstory = try c.decode(.backstory, or: "")
        avatarSymbolName = try c.decodeIfPresent(String.self, forKey: .avatarSymbolName)
        avatarColorIndex = try c.decode(.avatarColorIndex, or: 0)
        avatarImageData = try c.decodeIfPresent(Data.self, forKey: .avatarImageData)
        avatarImageDigest = try c.decodeIfPresent(String.self, forKey: .avatarImageDigest)
        voice = try c.decodeIfPresent(String.self, forKey: .voice)
        imageGeneration = try c.decode(.imageGeneration, or: false)
        hubPicksFace = try c.decodeIfPresent(Bool.self, forKey: .hubPicksFace)
    }

    /// Puts the bot on `model` of `harness`. Its effort stays while that model offers it; otherwise it
    /// becomes the model's default, or Default when the model offers none, as in the Mac's bot editor.
    public mutating func setModel(_ model: String?, on harness: LinkHarness?) {
        self.model = model
        guard let reasoningEffort else { return }
        let chosen = harness?.models.first { $0.id == model }
        if chosen?.efforts.contains(where: { $0.id == reasoningEffort }) != true {
            self.reasoningEffort = chosen?.defaultEffort
        }
    }

    /// The symbols a bot's icon is offered with, in the order the Mac's bot editor shows them.
    public static let symbols = [
        "sparkles", "bolt.fill", "brain.head.profile", "hammer.fill", "terminal.fill", "magnifyingglass",
        "shippingbox.fill", "paintbrush.fill", "checkmark.seal.fill", "ladybug.fill", "wand.and.stars", "gearshape.2.fill",
    ]

    /// Whether the bot shows a picture, fetched yet or not.
    public var hasPicture: Bool { avatarImageData != nil || avatarImageDigest != nil }

    public mutating func removePicture() {
        avatarImageData = nil
        avatarImageDigest = nil
    }

    /// As an edit sends it: without the picture when it is the one the Hub has.
    public var leavingOutKnownPicture: LinkBotDraft {
        var draft = self
        if let data = avatarImageData {
            if avatarImageDigest == LinkPicture.digest(data) { draft.avatarImageData = nil } else { draft.avatarImageDigest = nil }
        }
        return draft
    }
}

/// A bot on the Hub and its conversation with whoever it is listed for: its owner, or someone it is shared with.
public struct LinkBot: Codable, Equatable, Identifiable, Sendable {
    /// Nil on older Hubs and while the first transcript check is still in progress.
    public var reactionCursor: LinkReactionCursor?
    public var id: UUID
    public var conversationID: UUID
    public var draft: LinkBotDraft
    public var createdAt: Date
    /// What it was doing when listed. Nil from a Hub that does not say, or in a way this app does not know.
    public var phase: LinkBotPhase?
    /// When the latest message its owner has read was sent. Nil when they have read none, or from
    /// a Hub that does not keep it.
    public var readUpTo: Date?
    /// The one line the bot set itself, such as what it is busy with. Not part of the draft: devices never set it.
    public var status: String?
    /// When it set that. Nil without a status, or from a Hub that does not say.
    public var statusSetAt: Date?
    /// When that status is too old to rely on, by the Hub's own heartbeat. Nil when `statusSetAt` is.
    public var statusStaleAt: Date?
    /// When it was archived: it keeps everything but does not run or take messages. Set with `archive`.
    public var archivedAt: Date?
    /// Its conversation's background. Nil from a Hub that does not keep backgrounds.
    public var background: LinkBackground?
    /// For its owner: the people it is shared with.
    public var sharedWith: [UUID]
    /// For someone it is shared with: whose it is. They talk with it and nothing else, so its
    /// draft carries only its name, description and picture, and it comes without its status.
    public var owner: String?
    /// Whether this person can call it: its harness speaks. False from a Hub without calls.
    public var canCall: Bool
    /// When its user pinned its conversation, which orders pins. Nil when not pinned, or from a Hub without pins.
    public var pinnedAt: Date?
    /// Why it does not answer for now, while a limit holds it or it waits for Kick. Nil while it runs, and always
    /// from a Hub whose status does not say `explainsPauses`.
    public var pause: LinkBotPause?
    /// Until when it is suspended: listed, but taking no new turn. Set with `suspend`; nil while it is not.
    public var suspendedUntil: Date?
    /// For its owner: the tasks it has open or waiting, oldest first. Empty for someone it is shared with.
    public var tasks: [LinkTask]
    /// For its owner: the calls it is holding for their approval, oldest first. Empty for someone it is shared with,
    /// and from a Hub without approvals.
    public var approvals: [LinkApproval]
    /// For its owner: the tools they approved for a while, the first to end first. Nil where that can't be done, as for a
    /// bot the Hub itself runs, for someone it is shared with, and from a Hub from before it.
    public var approvalGrants: [LinkApprovalGrant]?
    /// Only on the owner's current bot list. Older Hubs and guest copies omit these.
    public var permissionQuestions: [LinkNoodletPermission]?
    /// For its owner: what they share with it privately and what it asks for, oldest first, with what ended lately.
    public var shares: [LinkShare]

    public init(id: UUID, conversationID: UUID, draft: LinkBotDraft, createdAt: Date, phase: LinkBotPhase? = nil,
                readUpTo: Date? = nil, status: String? = nil, archivedAt: Date? = nil, background: LinkBackground? = nil,
                sharedWith: [UUID] = [], owner: String? = nil, canCall: Bool = false, pinnedAt: Date? = nil, pause: LinkBotPause? = nil,
                suspendedUntil: Date? = nil, tasks: [LinkTask] = [], approvals: [LinkApproval] = [],
                approvalGrants: [LinkApprovalGrant]? = nil, shares: [LinkShare] = [], statusSetAt: Date? = nil, statusStaleAt: Date? = nil) {
        self.id = id
        self.conversationID = conversationID
        self.draft = draft
        self.createdAt = createdAt
        self.phase = phase
        self.readUpTo = readUpTo
        self.status = status
        self.archivedAt = archivedAt
        self.background = background
        self.sharedWith = sharedWith
        self.owner = owner
        self.canCall = canCall
        self.pinnedAt = pinnedAt
        self.pause = pause
        self.suspendedUntil = suspendedUntil
        self.tasks = tasks
        self.approvals = approvals
        self.approvalGrants = approvalGrants
        self.shares = shares
        self.statusSetAt = statusSetAt
        self.statusStaleAt = statusStaleAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, conversationID, draft, createdAt, phase, readUpTo, status, statusSetAt, statusStaleAt, archivedAt, background, sharedWith, owner, canCall, pinnedAt, pause,
             suspendedUntil, tasks, approvals, approvalGrants, shares, permissionQuestions, reactionCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        conversationID = try c.decode(UUID.self, forKey: .conversationID)
        draft = try c.decode(LinkBotDraft.self, forKey: .draft)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        phase = try c.decodeIfPresent(String.self, forKey: .phase).flatMap(LinkBotPhase.init(rawValue:))
        readUpTo = try c.decodeIfPresent(Date.self, forKey: .readUpTo)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        statusSetAt = try c.decodeIfPresent(Date.self, forKey: .statusSetAt)
        statusStaleAt = try c.decodeIfPresent(Date.self, forKey: .statusStaleAt)
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
        background = try c.decodeIfPresent(LinkBackground.self, forKey: .background)
        sharedWith = try c.decodeIfPresent([UUID].self, forKey: .sharedWith) ?? []
        owner = try c.decodeIfPresent(String.self, forKey: .owner)
        canCall = try c.decode(.canCall, or: false)
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        pause = (try? c.decodeIfPresent(LinkBotPause.self, forKey: .pause)) ?? nil
        suspendedUntil = try c.decodeIfPresent(Date.self, forKey: .suspendedUntil)
        tasks = try c.decode(.tasks, or: [])
        approvals = try c.decode(.approvals, or: [])
        approvalGrants = try c.decodeIfPresent([LinkApprovalGrant].self, forKey: .approvalGrants)
        reactionCursor = try c.decodeIfPresent(LinkReactionCursor.self, forKey: .reactionCursor)
        permissionQuestions = try c.decodeIfPresent([LinkNoodletPermission].self, forKey: .permissionQuestions)
        shares = try c.decode(.shares, or: [])
    }

    /// Whether its status is so old that it may no longer hold.
    public func isStatusStale(at now: Date = Date()) -> Bool { statusStaleAt.map { now > $0 } ?? false }

    /// Whether it waits for someone to unsuspend it, rather than for a time: suspended until
    /// `LinkSuspensionChoice.indefinitely`, the distant future. As `AgentRecord.isSuspendedIndefinitely` in NoodleCore,
    /// which this module cannot use.
    public var isSuspendedIndefinitely: Bool { suspendedUntil.map { $0 >= .distantFuture } ?? false }

    /// Whether task lists show its tasks: not while it is archived or suspended until someone unsuspends it, and
    /// again once it is back. A bot suspended until a time keeps showing them. As `AgentRecord.showsTasks`.
    public var showsTasks: Bool { archivedAt == nil && !isSuspendedIndefinitely }
}

/// A call a bot holds for its owner's approval, as their devices show it: exactly what will run, from the call
/// itself, and the bot's reason, which is its own words. The owner decides with `decideApproval`.
public struct LinkApproval: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Where the bot asked: the conversation it named, or its own.
    public var conversationID: UUID
    /// The tool's connection, such as Google Workspace Containment, the tool and its own description.
    public var providerTitle: String
    public var tool: String
    public var toolDescription: String
    /// The call's input exactly as it will be sent, as JSON.
    public var input: String
    public var reason: String
    public var createdAt: Date

    public init(id: UUID, conversationID: UUID, providerTitle: String, tool: String, toolDescription: String = "", input: String,
                reason: String, createdAt: Date) {
        self.id = id; self.conversationID = conversationID; self.providerTitle = providerTitle; self.tool = tool
        self.toolDescription = toolDescription; self.input = input; self.reason = reason; self.createdAt = createdAt
    }

    /// What the call does in a few words, as a list shows it: the tool and its first value.
    public var action: String {
        guard let first = inputLines.first?.value, !first.isEmpty else { return tool }
        return "\(tool) \(first)"
    }

    /// The line that ends a space's held calls when more wait outside it.
    public static func elsewhere(_ count: Int) -> String {
        count == 1 ? "1 more in another space" : "\(count) more in other spaces"
    }

    /// The input as one line per value, for the person to read before deciding.
    public var inputLines: [(name: String, value: String)] { CallText.lines(of: input) }

    /// The whole call on its row in a list, after the tool; nil when it does not fit.
    public var wholeRow: String? { CallText.row(tool: tool, providerTitle: providerTitle, input: input) }

    /// What a notification says of it, and whether it may be approved there.
    public func notice(from botName: String) -> ApprovalNotice {
        ApprovalNotice(tool: tool, providerTitle: providerTitle, input: input, reason: reason, botName: botName)
    }
}

public struct LinkNoodletPermission: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let text: String
    public let macOnly: Bool

    public init(id: UUID, title: String, text: String, macOnly: Bool) {
        self.id = id
        self.title = title
        self.text = text
        self.macOnly = macOnly
    }
}

extension LinkApproval {
    /// What a device tells its person as a list of held calls comes, against the IDs it knew pending: the new ones,
    /// oldest first, to announce once; the IDs decided or gone since, to take back; and the IDs pending now, to keep.
    public static func changes(listed: [LinkApproval], known: Set<UUID>, questions: [LinkNoodletPermission] = []) -> (new: [LinkApproval], gone: Set<UUID>, pending: Set<UUID>) {
        let pending = Set(listed.map(\.id)).union(questions.filter { !$0.macOnly }.map(\.id))
        return (listed.filter { !known.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }, known.subtracting(pending), pending)
    }

    /// One notification per held call, so deciding it anywhere takes back just that one.
    public static func notificationIdentifier(_ id: UUID) -> String { "approval-\(id.uuidString)" }
    public var notificationIdentifier: String { Self.notificationIdentifier(id) }
}

/// Files and secrets shared with a bot privately, or that it asks for, as its owner's devices show them on the message
/// that carries its ID. What was shared never comes back over the link.
public struct LinkShare: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, shared, used, expired, declined, removed, withdrawn }
    public enum Kind: String, Codable, Sendable { case file, secret }
    public enum Expiry: String, Codable, CaseIterable, Sendable {
        case once, hour, day

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            // Version 1 devices can still ask for a share without an end.
            if value == "untilRemoved" { self = .day; return }
            guard let expiry = Self(rawValue: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown share expiry")
            }
            self = expiry
        }
    }

    public struct Item: Codable, Equatable, Sendable {
        public var name: String
        public var kind: Kind
        public var filename: String?
        public init(name: String, kind: Kind, filename: String? = nil) { self.name = name; self.kind = kind; self.filename = filename }
    }

    public var id: UUID
    /// Whether the bot asked for it.
    public var requested: Bool
    public var items: [Item]
    public var note: String?
    public var state: State
    public var once: Bool
    public var expiresAt: Date?
    public var createdAt: Date
    /// A single-use file the bot opened to read: until when its copy stays. Nil from an older Hub.
    public var openedUntil: Date?

    public init(id: UUID, requested: Bool, items: [Item], note: String? = nil, state: State, once: Bool = false, expiresAt: Date? = nil, createdAt: Date, openedUntil: Date? = nil) {
        self.id = id; self.requested = requested; self.items = items; self.note = note; self.state = state
        self.once = once; self.expiresAt = expiresAt; self.createdAt = createdAt; self.openedUntil = openedUntil
    }
}

/// How every app words a share.
extension LinkShare {
    public var needsAnswer: Bool { state == .waiting }

    public var title: String {
        switch state {
        case .waiting: "Wants You to Share Privately"
        case .shared: "Shared Privately"
        case .used: isOpen ? "Used, Still Open" : "Used"
        case .expired: "Expired"
        case .declined: "Declined"
        case .removed: "Removed"
        case .withdrawn: "No Longer Needed"
        }
    }

    /// Used up, with a copy of its file still open for the bot to read.
    public var isOpen: Bool { state == .used && openedUntil.map { $0 > Date() } == true }

    /// For the card of one no longer listed.
    public static let endedTitle = "No Longer Shared"

    /// When what is shared goes; nil for one that holds nothing.
    public var expiryText: String? {
        if isOpen, let openedUntil { return "The bot’s copy goes at \(openedUntil.formatted(.dateTime.hour().minute()))" }
        guard state == .shared else { return nil }
        if once { return "Can be used once" }
        // Only an older Hub can still hold one without a deadline. It decides when that share ends.
        guard let expiresAt else { return "Until you remove it" }
        return "Expires \(expiresAt.formatted(Calendar.current.isDateInToday(expiresAt) ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute()))"
    }

    public static let messageAction = "Share Privately…"
    /// Everything in one share.
    public static let byteLimit = 25 * 1_048_576
}

extension LinkShare.Expiry {
    public var title: String {
        switch self {
        case .once: "After One Use"
        case .hour: "After 1 Hour"
        case .day: "After 1 Day"
        }
    }
}

/// What a person shares with one of their bots.
public struct LinkShareDraft: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var name: String
        /// The secret itself, or nil for a file.
        public var secret: String?
        /// The file sent with `uploadShareFile`, and its name.
        public var upload: UUID?
        public var filename: String?
        public init(name: String, secret: String) { self.name = name; self.secret = secret }
        public init(name: String, upload: UUID, filename: String) { self.name = name; self.upload = upload; self.filename = filename }
    }

    public var botID: UUID
    /// The bot's request this answers, or nil for one the person starts.
    public var answering: UUID?
    /// The message to post for one the person starts, so sending again posts it once.
    public var messageID: UUID
    public var items: [Item]
    public var note: String?
    public var expiry: LinkShare.Expiry

    public init(botID: UUID, answering: UUID? = nil, messageID: UUID = UUID(), items: [Item], note: String? = nil, expiry: LinkShare.Expiry) {
        self.botID = botID; self.answering = answering; self.messageID = messageID; self.items = items; self.note = note; self.expiry = expiry
    }
}

public struct LinkSharePiece: Codable, Equatable, Sendable {
    public var upload: UUID
    public var offset: Int
    public var data: Data
    public init(upload: UUID, offset: Int, data: Data) { self.upload = upload; self.offset = offset; self.data = data }
}

/// The owner's decision on a call one of their bots holds.
public struct LinkApprovalDecision: Codable, Equatable, Sendable {
    public var botID: UUID
    public var approvalID: UUID
    public var approve: Bool

    public init(botID: UUID, approvalID: UUID, approve: Bool) { self.botID = botID; self.approvalID = approvalID; self.approve = approve }
}

/// The owner's approval of a bot's calls to one tool for a while. It names a call that waits, which says the tool, so a
/// device can approve none the bot did not ask for.
public struct LinkApprovalAllowance: Codable, Equatable, Sendable {
    public var botID: UUID
    public var approvalID: UUID
    /// How long for, from when the Hub hears it, so the device's clock does not matter. The Hub allows a day at most.
    public var seconds: TimeInterval

    public init(botID: UUID, approvalID: UUID, seconds: TimeInterval) {
        self.botID = botID; self.approvalID = approvalID; self.seconds = seconds
    }
}

/// One of a bot's `approvalGrants` to stop.
public struct LinkApprovalStop: Codable, Equatable, Sendable {
    public var botID: UUID
    public var grantID: UUID

    public init(botID: UUID, grantID: UUID) { self.botID = botID; self.grantID = grantID }
}

/// A tool whose calls by one bot its owner approved until a time.
public struct LinkApprovalGrant: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The tool's connection, as `LinkApproval.providerTitle`.
    public var providerTitle: String
    public var tool: String
    public var until: Date

    public init(id: UUID, providerTitle: String, tool: String, until: Date) {
        self.id = id; self.providerTitle = providerTitle; self.tool = tool; self.until = until
    }

    /// Whole minutes left, never less than one while it runs.
    public func minutesLeft(at now: Date = Date()) -> Int { max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up))) }
}

/// How long a bot's calls to a tool may be approved for from a device: the Mac's own choices, as `AgentApprovalGrantLength`
/// in NoodleCore, which this module cannot use.
public enum LinkApprovalLength: CaseIterable, Sendable {
    case quarterHour, hour, fourHours, restOfToday

    public var title: String {
        switch self {
        case .quarterHour: "Approve for 15 Minutes"
        case .hour: "Approve for 1 Hour"
        case .fourHours: "Approve for 4 Hours"
        case .restOfToday: "Approve for Rest of Today"
        }
    }

    /// Worked out on the device, so the rest of today ends at its person's midnight.
    public func seconds(from now: Date = Date(), calendar: Calendar = .current) -> TimeInterval {
        switch self {
        case .quarterHour: 15 * 60
        case .hour: 60 * 60
        case .fourHours: 4 * 60 * 60
        case .restOfToday:
            calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))?.timeIntervalSince(now) ?? 24 * 60 * 60
        }
    }
}

/// A piece of work a bot keeps, as its owner's devices show it. Only the bot changes it; a device
/// writes about it with `LinkOutgoingMessage.taskID`.
public struct LinkTask: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case open, waiting }
    public enum Waiting: Codable, Hashable, Sendable { case you, bot(UUID) }

    /// How much a task matters next to the bot's others, as `AgentTask.Priority` in NoodleCore, which this module
    /// cannot use.
    public enum Priority: String, Codable, Sendable {
        case high, normal, low

        /// A value from a newer Hub reads as normal rather than losing the bot's tasks.
        public init(from decoder: any Decoder) throws {
            self = (try? decoder.singleValueContainer().decode(String.self)).flatMap(Self.init(rawValue:)) ?? .normal
        }

        /// Where it sorts in a list: high first, low last.
        var order: Int {
            switch self {
            case .high: 0
            case .normal: 1
            case .low: 2
            }
        }
    }

    public var id: UUID
    public var title: String
    public var state: State
    /// Who a waiting task waits on; nil while it waits on something outside Noodle, or is open.
    public var waitingOn: Waiting?
    public var note: String?
    /// Where to write about it: the conversation it came from, or the bot's own.
    public var conversationID: UUID
    public var updatedAt: Date
    /// Nil for normal, so a task the bot never ranked goes out as before priorities; also nil from a Hub without them.
    public var priority: Priority?
    /// When the bot took it on; nil from a Hub that does not send it.
    public var createdAt: Date?
    /// The message in `conversationID` the task is about, where opening it lands; nil when the bot points to none, or
    /// from a Hub that does not send it.
    public var messageID: UUID?

    public init(id: UUID, title: String, state: State, waitingOn: Waiting? = nil, note: String? = nil,
                conversationID: UUID, updatedAt: Date, priority: Priority? = nil, createdAt: Date? = nil, messageID: UUID? = nil) {
        self.id = id; self.title = title; self.state = state; self.waitingOn = waitingOn; self.note = note
        self.conversationID = conversationID; self.updatedAt = updatedAt
        self.priority = priority == .normal ? nil : priority; self.createdAt = createdAt; self.messageID = messageID
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, state, waitingOn, note, conversationID, updatedAt, priority, createdAt, messageID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        state = try container.decode(State.self, forKey: .state)
        waitingOn = try container.decodeIfPresent(Waiting.self, forKey: .waitingOn)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        conversationID = try container.decode(UUID.self, forKey: .conversationID)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        priority = try container.decodeIfPresent(Priority.self, forKey: .priority)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        // One a newer Hub writes some other way opens the task at its conversation's end rather than losing the bot's tasks.
        messageID = try? container.decodeIfPresent(UUID.self, forKey: .messageID)
    }

    /// Normal when the bot never ranked it, or the Hub does not send priorities.
    public var rank: Priority { priority ?? .normal }

    /// The order lists keep among tasks that wait the same way: higher priority first, then the most recently
    /// changed. From a Hub without priorities every task is normal, so they keep their order by change.
    public static func precedes(_ a: LinkTask, _ b: LinkTask) -> Bool {
        a.rank != b.rank ? a.rank.order < b.rank.order : a.updatedAt > b.updatedAt
    }
}

/// The task a message was written about, for its label.
public struct LinkTaskReference: Codable, Equatable, Sendable {
    public var id: UUID
    /// The bot whose task it is.
    public var botID: UUID
    public var title: String

    public init(id: UUID, botID: UUID, title: String) { self.id = id; self.botID = botID; self.title = title }
}

/// A one-time instruction to the keeper. Relative durations start when the keeper applies the change.
public enum LinkGroupArchiveSchedule: Codable, Equatable, Sendable {
    case never
    case oneDay
    case oneWeek
    case at(Date)
}

/// What a device sets on a group it makes or edits on the Hub.
public struct LinkGroupDraft: Codable, Equatable, Sendable {
    public var name: String
    public var publicDescription: String
    /// Bots of the same user, at least one: the Hub's, and any of theirs a device of theirs runs and keeps there.
    public var botIDs: [UUID]
    /// The bot that leads the group, one of `botIDs`: it hears its user's messages a moment before the others, and
    /// may add and remove bots. Nil when the group has no lead.
    public var leadID: UUID?
    /// For a group a device keeps itself, its ID on that device: the Hub keeps a copy for its bots in it, which only
    /// that device lists, changes and writes in for the person. Nil for a group kept on the Hub.
    public var keptAs: UUID?
    /// Hub-kept groups only. Omission preserves the deadline on edits. Send .never to clear it.
    /// Omit this command in returned drafts so an unrelated edit cannot restart the clock.
    public var archiveSchedule: LinkGroupArchiveSchedule?
    /// A device keeping the group supplies its resolved deadline on the copy for the Hub's bots.
    /// The device alone runs the timer. Returned copies keep this date.
    public var keptArchiveAt: Date?
    /// Send true without a date to clear a copy's deadline. Omitting both preserves it.
    /// Like archiveSchedule, this command is absent from returned drafts.
    public var keptArchiveCleared: Bool?

    public init(name: String, publicDescription: String = "", botIDs: [UUID], leadID: UUID? = nil, keptAs: UUID? = nil,
                archiveSchedule: LinkGroupArchiveSchedule? = nil, keptArchiveAt: Date? = nil, keptArchiveCleared: Bool? = nil) {
        self.name = name
        self.publicDescription = publicDescription
        self.botIDs = botIDs
        self.leadID = leadID
        self.keptAs = keptAs
        self.archiveSchedule = archiveSchedule
        self.keptArchiveAt = keptArchiveAt
        self.keptArchiveCleared = keptArchiveCleared
    }
}

/// A conversation between a user and several of their bots on the Hub. Its ID is the
/// conversation's, which messages name as for a bot's own conversation.
public struct LinkGroup: Codable, Equatable, Identifiable, Sendable {
    /// Nil on older Hubs and while the first transcript check is still in progress.
    public var reactionCursor: LinkReactionCursor?
    public var id: UUID
    public var draft: LinkGroupDraft
    public var createdAt: Date
    /// When the latest message its user has read was sent. Nil when they have read none.
    public var readUpTo: Date?
    /// When it was archived: it keeps its messages but takes no new ones. Its bots keep running.
    public var archivedAt: Date?
    /// The resolved deadline. Work in progress can defer the actual archive.
    public var archiveAt: Date?
    /// Only this reminder offers Keep Longer. Earlier reminders remain in the transcript.
    public var archiveWarningID: UUID?
    /// Its background. Nil from a Hub that does not keep backgrounds.
    public var background: LinkBackground?
    /// When its user pinned it, which orders pins. Nil when not pinned, or from a Hub without pins.
    public var pinnedAt: Date?
    /// How it notifies its user. Nil keeps the user's level for all groups: every reply from a Hub without
    /// Mentions only.
    public var notifications: LinkNotifications?
    /// Its bots that one of its user's devices runs, which devices do not list among the Hub's bots. Nil when it
    /// has none, and from a Hub from before they could join groups.
    public var hostedMembers: [LinkHostedMember]?

    public init(id: UUID, draft: LinkGroupDraft, createdAt: Date, readUpTo: Date? = nil, archivedAt: Date? = nil,
                background: LinkBackground? = nil, pinnedAt: Date? = nil, notifications: LinkNotifications? = nil,
                hostedMembers: [LinkHostedMember]? = nil, archiveAt: Date? = nil, archiveWarningID: UUID? = nil) {
        self.id = id
        self.draft = draft
        self.createdAt = createdAt
        self.readUpTo = readUpTo
        self.archivedAt = archivedAt
        self.background = background
        self.pinnedAt = pinnedAt
        self.notifications = notifications
        self.hostedMembers = hostedMembers
        self.archiveAt = archiveAt
        self.archiveWarningID = archiveWarningID
    }

    /// Whether its replies notify nothing and count as nothing unread.
    public var isMuted: Bool { notifications == .muted }
}

/// How a group tells its user of new replies. A level from a newer app still reads, and counts as
/// every reply where it is not known.
public struct LinkNotifications: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// Every reply notifies and counts as unread.
    public static let all = LinkNotifications(rawValue: "all")
    /// Only replies naming the user notify and count towards the unread badge; others still show unread in the list.
    public static let mentions = LinkNotifications(rawValue: "mentions")
    /// No reply notifies or counts towards the unread badge, not even one naming the user; new replies still show in the list.
    public static let muted = LinkNotifications(rawValue: "muted")
    /// Sent in `setNotifications` for a group to keep the user's level for all groups again. Never kept.
    public static let `default` = LinkNotifications(rawValue: "default")

    /// How a group with `level`, nil keeping the default, notifies a user whose groups notify `inGroups`.
    /// A level this app does not know notifies every reply.
    public static func effective(_ level: LinkNotifications?, inGroups: LinkNotifications?) -> LinkNotifications {
        if let level, level != .default { return [.mentions, .muted].contains(level) ? level : .all }
        return inGroups == .mentions ? .mentions : .all
    }

    /// Whether an unread conversation at this level counts for the Dock: a muted one never, one in Mentions only once
    /// a reply named the user.
    public func countsUnread(mentioned: Bool) -> Bool {
        switch self {
        case .muted: false
        case .mentions: mentioned
        default: true
        }
    }

    /// Whether a reply saying `text` notifies the user called `name` at this level.
    public func notifies(_ text: String, name: String) -> Bool {
        switch self {
        case .muted: false
        case .mentions: LinkMention.mentions(text, name: name)
        default: true
        }
    }
}

/// A group, by its conversation's ID, and how it should notify its user.
public struct LinkNotificationsChange: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var notifications: LinkNotifications

    public init(conversationID: UUID, notifications: LinkNotifications) {
        self.conversationID = conversationID
        self.notifications = notifications
    }
}

/// One of a user's bots to suspend until a moment, or to unsuspend when `until` is nil.
public struct LinkSuspension: Codable, Equatable, Sendable {
    public var id: UUID
    public var until: Date?

    public init(id: UUID, until: Date?) {
        self.id = id
        self.until = until
    }
}

/// How long a bot may be suspended for, as Noodle and Noodle Mobile offer it.
public enum LinkSuspensionChoice: CaseIterable, Sendable {
    case hour, fourHours, tomorrow, week, indefinitely

    public var title: String {
        switch self {
        case .hour: "For 1 Hour"
        case .fourHours: "For 4 Hours"
        case .tomorrow: "Until Tomorrow"
        case .week: "For a Week"
        case .indefinitely: "Until Unsuspended"
        }
    }

    /// When the bot continues, worked out on the device so "tomorrow" is its person's: 9:00 the next day.
    public func until(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .hour: now.addingTimeInterval(3600)
        case .fourHours: now.addingTimeInterval(4 * 3600)
        case .tomorrow:
            calendar.date(bySettingHour: 9, minute: 0, second: 0,
                          of: calendar.date(byAdding: .day, value: 1, to: now) ?? now) ?? now.addingTimeInterval(86_400)
        case .week: now.addingTimeInterval(7 * 86_400)
        case .indefinitely: .distantFuture
        }
    }
}

/// A bot or group, by its ID, to archive or bring back.
public struct LinkArchiveChange: Codable, Equatable, Sendable {
    public var id: UUID
    public var archived: Bool

    public init(id: UUID, archived: Bool) {
        self.id = id
        self.archived = archived
    }
}

/// The order of pins, which the person changes by dragging.
public enum PinOrder {
    /// `pins` with the `shown` ones in the order given, in the places those held: a list may show only some of them,
    /// such as those one space holds.
    public static func arranged<ID: Hashable>(_ pins: [ID], as shown: [ID]) -> [ID] {
        var seen = Set<ID>()
        let held = Set(pins)
        let moving = shown.filter { held.contains($0) && seen.insert($0).inserted }
        var next = moving.makeIterator()
        return pins.map { seen.contains($0) ? next.next() ?? $0 : $0 }
    }

    /// The dates that put `order` first to last: the ones its pins had, each later than the one before.
    public static func dates<ID: Hashable>(_ pins: [ID: Date], as order: [ID]) -> [ID: Date] {
        var last = Date.distantPast
        return Dictionary(uniqueKeysWithValues: zip(order, pins.values.sorted()).map { id, date in
            // A millisecond apart, since dates cross the link rounded.
            last = max(date, last.addingTimeInterval(0.001))
            return (id, last)
        })
    }
}

/// A conversation, or a noodlet, computer or browser by its ID, to pin or unpin for its user.
public struct LinkPin: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var pinned: Bool

    public init(conversationID: UUID, pinned: Bool) {
        self.conversationID = conversationID
        self.pinned = pinned
    }
}

/// What a device away from the Hub listens on for unread replies. Only the Hub and the device know it.
public struct LinkPushTopic: Codable, Equatable, Sendable {
    public var topic: String?
    /// Whether the device shows questions listed in `hostedMembers`. The Hub wakes no other device for one, as it
    /// could not say what the ping is about.
    public var showsHostedQuestions: Bool?
    /// The same for held calls listed there.
    public var showsHostedApprovals: Bool?

    public init(topic: String?, showsHostedQuestions: Bool? = nil, showsHostedApprovals: Bool? = nil) {
        self.topic = topic
        self.showsHostedQuestions = showsHostedQuestions
        self.showsHostedApprovals = showsHostedApprovals
    }
}

/// Where a Hub leaves word of unread replies for devices that are away: records in CloudKit's
/// public database, one per device and conversation, which a device subscribes to by its topic.
public enum LinkPush {
    public static let container = "iCloud.com.pdparchitect.noodle"
    public static let recordType = "Ping"
    public static let topicField = "topic"
    public static let conversationField = "conversation"
    public static let unreadField = "unread"

    /// The record's name for one device and conversation: the same for every write, so each
    /// replaces the last, and hashed, so the public name gives neither away. A device works out
    /// from it which conversation a deleted record was about.
    public static func recordName(topic: String, conversation: UUID) -> String {
        let digest = SHA256.hash(data: Data("\(topic)\n\(conversation.uuidString)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// How far a device has read a conversation: up to and including a message. It names the message
/// rather than its date, since a date that crossed the link may no longer match the Hub's exactly.
public struct LinkReadMark: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var messageID: UUID

    public init(conversationID: UUID, messageID: UUID) {
        self.conversationID = conversationID
        self.messageID = messageID
    }
}

/// What a bot's harness is doing, as Noodle's runtime reports it.
/// What Kick asks before restarting a bot whose failure needs the person to agree, in the
/// Hub's words, so every device asks the same as Noodle does.
public struct LinkKickConfirmation: Codable, Equatable, Sendable {
    /// Named in `confirmKick`; it works once, and only while the bot fails the same way.
    public var id: UUID
    public var title: String
    public var message: String
    /// The button that agrees.
    public var confirmTitle: String
    /// Whether New Session is offered beside it.
    public var offersNewSession: Bool

    public init(id: UUID, title: String, message: String, confirmTitle: String, offersNewSession: Bool) {
        self.id = id
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.offersNewSession = offersNewSession
    }
}

public enum LinkBotPhase: String, Codable, Sendable {
    case offline, starting, ready, working, failed
}

/// Why a bot does not answer for now: a limit holds it, or it waits for Kick.
public struct LinkBotPause: Codable, Equatable, Sendable {
    /// In a few words, such as "Paused: plan limit" or "Paused: recovery interrupted".
    public var summary: String
    /// When it continues by itself. Nil when it waits for Kick, or nobody can tell.
    public var until: Date?
    /// The full message, for its owner.
    public var detail: String?
    /// Whether Kick may start it again; not while a limit holds it.
    public var kickable: Bool

    public init(summary: String, until: Date? = nil, detail: String? = nil, kickable: Bool = false) {
        self.summary = summary
        self.until = until
        self.detail = detail
        self.kickable = kickable
    }

    private enum CodingKeys: String, CodingKey { case summary, until, detail, kickable }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decode(.summary, or: "Paused")
        until = try c.decodeIfPresent(Date.self, forKey: .until)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        kickable = try c.decode(.kickable, or: false)
    }

    /// The summary and when it continues, in the device's time zone: "Paused: plan limit, resumes at 14:20",
    /// or with the day when that is not today.
    public func shown(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let until, until > now else { return summary }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(until, inSameDayAs: now) {
            return "\(summary), resumes at \(until.formatted(style.hour().minute()))"
        }
        return "\(summary), resumes \(until.formatted(style.day().month(.abbreviated).hour().minute()))"
    }
}

/// One person's or bot's reaction to a message.
public struct LinkReaction: Codable, Hashable, Sendable {
    public var author: LinkMessage.Author
    public var emoji: String
    /// Absent on older messages and reactions to the whole message.
    public var part: ReactionPart?

    public init(author: LinkMessage.Author, emoji: String, part: ReactionPart? = nil) {
        self.author = author
        self.emoji = emoji
        self.part = part
    }
}

/// Adds or removes the sender's reaction.
public struct LinkReactionChange: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var messageID: UUID
    public var emoji: String
    public var present: Bool
    /// Which of a device's bots reacted, in a group that may hold several. Nil for the person, or for the
    /// conversation's only bot the device runs.
    public var botID: UUID?
    public var part: ReactionPart?

    public init(conversationID: UUID, messageID: UUID, emoji: String, present: Bool, botID: UUID? = nil,
                part: ReactionPart? = nil) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.emoji = emoji
        self.present = present
        self.botID = botID
        self.part = part
    }
}

public struct LinkMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Author: Codable, Hashable, Sendable {
        case you, bot(UUID), system
    }

    public var id: UUID
    public var conversationID: UUID
    public var author: Author
    public var body: String
    public var createdAt: Date
    /// Whether the bot has taken the message yet.
    public var delivered: Bool
    public var attachments: [LinkAttachment]
    public var reactions: [LinkReaction]
    /// Set on the message that marks where a voice call started.
    public var call: LinkCallRecord?
    /// Set when its user wrote it from one of a bot's tasks.
    public var task: LinkTaskReference?
    /// The private share its card shows, one of its bot's `shares`; one no longer there has ended.
    public var share: UUID?
    public var toolRequest: LinkToolRequest?
    public var quietArchiveNotice: Bool?

    public init(id: UUID, conversationID: UUID, author: Author, body: String, createdAt: Date, delivered: Bool,
                attachments: [LinkAttachment] = [], reactions: [LinkReaction] = [], call: LinkCallRecord? = nil,
                task: LinkTaskReference? = nil, share: UUID? = nil, toolRequest: LinkToolRequest? = nil) {
        self.task = task
        self.share = share
        self.toolRequest = toolRequest
        self.attachments = attachments
        self.reactions = reactions
        self.call = call
        self.id = id
        self.conversationID = conversationID
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.delivered = delivered
    }

    private enum CodingKeys: String, CodingKey { case id, conversationID, author, body, createdAt, delivered, attachments, reactions, call, task, share, toolRequest, quietArchiveNotice }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        conversationID = try c.decode(UUID.self, forKey: .conversationID)
        author = try c.decode(Author.self, forKey: .author)
        body = try c.decode(.body, or: "")
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        delivered = try c.decode(.delivered, or: false)
        attachments = try c.decode(.attachments, or: [])
        reactions = try c.decode(.reactions, or: [])
        call = try c.decodeIfPresent(LinkCallRecord.self, forKey: .call)
        task = try c.decodeIfPresent(LinkTaskReference.self, forKey: .task)
        share = try c.decodeIfPresent(UUID.self, forKey: .share)
        toolRequest = try c.decodeIfPresent(LinkToolRequest.self, forKey: .toolRequest)
        quietArchiveNotice = try c.decodeIfPresent(Bool.self, forKey: .quietArchiveNotice)
    }
}

extension LinkMessage {
    /// How the Hub's own line for a notice from its admin starts, as `noodlectl notify` sends it.
    public static let adminNoticePrefix = "From this Hub's admin: "

    /// A notice from the Hub's admin, addressed to the person whatever the conversation.
    public var isAdminNotice: Bool { author == .system && body.hasPrefix(Self.adminNoticePrefix) }
}

/// A file in a conversation.
public struct LinkAttachment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var filename: String
    public var mediaType: String
    public var byteCount: Int
    /// Set when the file is a voice message.
    public var voice: LinkVoice?
    /// Set when the file is a comment on another file of the conversation.
    public var annotation: LinkAnnotation?
    /// Set for a link, which travels as its address rather than as a file: a web page, or a
    /// browser tab, computer or noodlet, which opens live.
    public var url: URL?
    /// What a link to a browser tab, computer or noodlet shows.
    public var card: LinkCardInfo?
    /// Set for a picture, so a device holds its place before the file arrives.
    public var pixelSize: LinkPixelSize?

    public init(id: UUID, filename: String, mediaType: String, byteCount: Int, voice: LinkVoice? = nil,
                annotation: LinkAnnotation? = nil, url: URL? = nil, card: LinkCardInfo? = nil, pixelSize: LinkPixelSize? = nil) {
        self.id = id
        self.filename = filename
        self.mediaType = mediaType
        self.byteCount = byteCount
        self.voice = voice
        self.annotation = annotation
        self.url = url
        self.card = card
        self.pixelSize = pixelSize
    }

    private enum CodingKeys: String, CodingKey { case id, filename, mediaType, byteCount, voice, annotation, url, card, pixelSize }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        filename = try c.decode(.filename, or: "Attachment")
        mediaType = try c.decode(.mediaType, or: "application/octet-stream")
        byteCount = try c.decode(Int.self, forKey: .byteCount)
        voice = try c.decodeIfPresent(LinkVoice.self, forKey: .voice)
        // A comment that does not read leaves the file a plain file rather than failing the message.
        annotation = try? c.decodeIfPresent(LinkAnnotation.self, forKey: .annotation)
        url = try c.decodeIfPresent(URL.self, forKey: .url)
        card = try c.decodeIfPresent(LinkCardInfo.self, forKey: .card)
        // Only a hint: a size that makes no sense is left out rather than failing the message.
        pixelSize = try? c.decodeIfPresent(LinkPixelSize.self, forKey: .pixelSize)
    }
}

/// A picture's size in pixels, as it is shown once turned upright.
public struct LinkPixelSize: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int

    /// Larger than any picture a conversation holds.
    private static let limit = 100_000

    public init?(width: Int, height: Int) {
        guard (1...Self.limit).contains(width), (1...Self.limit).contains(height) else { return nil }
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey { case width, height }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let size = Self(width: try c.decode(Int.self, forKey: .width), height: try c.decode(Int.self, forKey: .height)) else {
            throw DecodingError.dataCorruptedError(forKey: .width, in: c, debugDescription: "Not a picture's size")
        }
        self = size
    }
}

/// The label and last picture of a link to something live, as shared in the conversation.
public struct LinkCardInfo: Codable, Equatable, Sendable {
    public var previewRevision: String?
    public var title: String
    public var detail: String?
    public var image: Data?
    public var symbol: String?
    public var colour: Int?
    public var icon: Data?
    public var capturedAt: Date?
    /// Whether a noodlet is a game, as its manifest says; absent from Hubs that do not tell.
    public var isGame: Bool?
    /// Whether this noodlet declares controller support. Older Hubs and other kinds of cards omit it.
    public var hasControls: Bool?
    /// Runs only on the host. Open a live view without downloading the applet or its previews.
    public var streamOnly: Bool?
    /// Unlike Library listings, live cards have no manifest. Older cards only report whether this is a game.
    public var supportsController: Bool { hasControls ?? (isGame == true) }

    public init(title: String, detail: String? = nil, image: Data? = nil, symbol: String? = nil, colour: Int? = nil,
                icon: Data? = nil, capturedAt: Date? = nil, isGame: Bool? = nil, hasControls: Bool? = nil,
                previewRevision: String? = nil, streamOnly: Bool? = nil) {
        self.previewRevision = previewRevision
        self.title = title
        self.isGame = isGame
        self.hasControls = hasControls
        self.streamOnly = streamOnly
        self.detail = detail
        self.image = image
        self.symbol = symbol
        self.colour = colour
        self.icon = icon
        self.capturedAt = capturedAt
    }
}

/// What a voice message said and how it sounded, so bots read the words and devices draw the waveform.
public struct LinkVoice: Codable, Equatable, Sendable {
    public var transcript: String?
    public var duration: Double
    /// Levels from 0 to 1 across the recording.
    public var waveform: [Float]
    public var localeIdentifier: String?

    public init(transcript: String?, duration: Double, waveform: [Float], localeIdentifier: String?) {
        self.transcript = transcript
        self.duration = duration
        self.waveform = waveform
        self.localeIdentifier = localeIdentifier
    }
}

/// A comment on a file of the conversation, so a bot reads what it refers to: the selected text, or the
/// part of a picture marked in the file this travels with. The apps check it when it arrives.
public struct LinkAnnotation: Codable, Equatable, Sendable {
    /// Fractions of the marked picture, from its bottom-left corner.
    public struct Region: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public var version: Int
    /// The file commented on, by the ID it keeps across the link. It may not have travelled.
    public var sourceAttachmentID: UUID
    public var sourceFilename: String
    /// The message commented on, when the file is a copy of one.
    public var sourceMessageID: UUID?
    public var quote: String?
    public var comment: String
    /// A screen note's origin, kept apart from the person's words until a bot reads the note.
    public var pointContext: String?
    public var region: Region?

    public init(version: Int, sourceAttachmentID: UUID, sourceFilename: String, sourceMessageID: UUID? = nil,
                quote: String? = nil, comment: String, region: Region? = nil, pointContext: String? = nil) {
        self.pointContext = pointContext
        self.version = version
        self.sourceAttachmentID = sourceAttachmentID
        self.sourceFilename = sourceFilename
        self.sourceMessageID = sourceMessageID
        self.quote = quote
        self.comment = comment
        self.region = region
    }
}

/// A message a device sends. `id` is chosen by the device, so a retried send is not doubled.
public struct LinkOutgoingMessage: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var id: UUID
    public var body: String
    public var attachmentIDs: [UUID]
    /// One of a bot's tasks the message is about; the Hub carries it to the bot.
    public var taskID: UUID?
    public var interrupt: Bool?
    /// When it was written, for one written while the device could not reach the Hub; nil for now. The Hub takes no
    /// time later than its own now, nor one before the conversation began.
    public var writtenAt: Date?

    public init(conversationID: UUID, id: UUID, body: String, attachmentIDs: [UUID] = [],
                taskID: UUID? = nil, interrupt: Bool? = nil, writtenAt: Date? = nil) {
        self.conversationID = conversationID
        self.id = id
        self.body = body
        self.attachmentIDs = attachmentIDs
        self.taskID = taskID
        self.interrupt = interrupt
        self.writtenAt = writtenAt
    }

    private enum CodingKeys: String, CodingKey { case conversationID, id, body, attachmentIDs, taskID, interrupt, writtenAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationID = try c.decode(UUID.self, forKey: .conversationID)
        id = try c.decode(UUID.self, forKey: .id)
        body = try c.decode(String.self, forKey: .body)
        attachmentIDs = try c.decode(.attachmentIDs, or: [])
        taskID = try c.decodeIfPresent(UUID.self, forKey: .taskID)
        interrupt = try c.decodeIfPresent(Bool.self, forKey: .interrupt)
        writtenAt = try c.decodeIfPresent(Date.self, forKey: .writtenAt)
    }
}

/// A message of a group a device keeps, written there before the Hub's copy of it began, for the copy to start with.
public struct LinkImportedMessage: Codable, Equatable, Sendable {
    public var id: UUID
    public var author: LinkMessage.Author
    public var body: String
    public var createdAt: Date
    /// Its files, uploaded to the copy first.
    public var attachmentIDs: [UUID]

    /// How many a copy takes at most; a device sends its latest that many.
    public static let limit = 50

    public init(id: UUID, author: LinkMessage.Author, body: String, createdAt: Date, attachmentIDs: [UUID] = []) {
        self.id = id
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.attachmentIDs = attachmentIDs
    }
}

/// Messages from a position on, and how many the conversation holds in all.
public struct LinkMessages: Codable, Equatable, Sendable {
    public var messages: [LinkMessage]
    public var count: Int
    /// Where the first of `messages` sits in the conversation, for a page.
    public var start: Int?

    public init(messages: [LinkMessage], count: Int, start: Int? = nil) {
        self.messages = messages
        self.count = count
        self.start = start
    }
}

/// Which part of a conversation a device wants: up to `limit` messages before position `before`,
/// the newest when it is nil, or from `after` on when it is set. A page may hold fewer, to stay small.
public struct LinkMessagePage: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var before: Int?
    public var after: Int?
    public var limit: Int

    public init(conversationID: UUID, before: Int? = nil, after: Int? = nil, limit: Int = 50) {
        self.conversationID = conversationID
        self.before = before
        self.after = after
        self.limit = limit
    }
}

/// Everything a device needs to find a Hub, trust it and pair once.
public struct LinkInvitation: Codable, Equatable, Sendable {
    public static let lifetime: TimeInterval = 15 * 60
    public static let urlHost = "join-hub"

    public var hubName: String
    public var hubKey: LinkPublicKey
    public var endpoints: [LinkEndpoint]
    public var userName: String
    /// The private half of a key made for this invitation alone. A joining device presents it in
    /// the handshake; the Hub lets no other unpaired key connect.
    public var joinKey: Data
    public var expires: Date
    /// The request version the inviting Hub speaks.
    public var version: Int

    private enum CodingKeys: String, CodingKey { case hubName, hubKey, endpoints, userName, joinKey, expires, version }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hubName = try c.decode(.hubName, or: "Noodle Hub")
        hubKey = try c.decode(LinkPublicKey.self, forKey: .hubKey)
        endpoints = try c.decode(.endpoints, or: [])
        userName = try c.decode(.userName, or: "")
        joinKey = try c.decode(Data.self, forKey: .joinKey)
        expires = try c.decode(Date.self, forKey: .expires)
        version = try c.decode(.version, or: 1)
    }

    public init(hubName: String, hubKey: LinkPublicKey, endpoints: [LinkEndpoint], userName: String, joinKey: Data, expires: Date,
                version: Int = LinkProtocol.version) {
        self.version = version
        self.hubName = hubName
        self.hubKey = hubKey
        self.endpoints = endpoints
        self.userName = userName
        self.joinKey = joinKey
        self.expires = expires
    }

    /// What the joining device connects as, until it has paired its own key.
    public func joinIdentity(peerTrust: LinkPeerTrust = LinkPeerTrust()) throws -> LinkIdentity {
        LinkIdentity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: joinKey), peerTrust: peerTrust)
    }

    /// A link Noodle opens, which is also what the QR code holds.
    public func url(scheme: String = "noodle") -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = Self.urlHost
        components.queryItems = [URLQueryItem(name: "i", value: encoded)]
        return components.url!
    }

    /// Reads a link from any Noodle build, or the bare code inside it. Neither ever holds a space or a line
    /// break, so any a long link picked up on its way, copied from a terminal or a message, are left out.
    public init(text: String) throws {
        let text = String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        let code = URLComponents(string: text).flatMap { components in
            components.host == Self.urlHost ? components.queryItems?.first { $0.name == "i" }?.value : nil
        } ?? text
        guard let data = Data(base64URL: code), let invitation = try? Self.decoder.decode(Self.self, from: data),
              (try? invitation.joinIdentity()) != nil else {
            throw LinkError("This is not a Noodle Hub invitation.")
        }
        guard LinkProtocol.supportedVersions.contains(invitation.version) else {
            throw LinkError(invitation.version > LinkProtocol.version
                            ? "This invitation needs a newer Noodle. Update Noodle." : "This invitation is from an older Noodle Hub. Update Noodle Hub.")
        }
        self = invitation
    }

    private var encoded: String { (try! Self.encoder.encode(self)).base64URL }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        var text = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        self.init(base64Encoded: text)
    }
}

extension KeyedDecodingContainer {
    /// A field that may be missing, as when it was added after the sender was built.
    func decode<T: Decodable>(_ key: Key, or fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

extension LinkPixelSize {
    /// Reads only the file's header; nil for anything that is not a picture, and wherever ImageIO is missing.
    public init?(pictureAt url: URL) {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        // Orientations 5 to 8 turn the picture a quarter.
        let turned = (5...8).contains((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        self.init(width: turned ? height : width, height: turned ? width : height)
        #else
        return nil
        #endif
    }
}

/// A conversation's last reaction change. The ID distinguishes histories after restoring a backup.
public struct LinkReactionCursor: Codable, Equatable, Sendable {
    public let sequence: Int
    public let changeID: UUID?

    public init(sequence: Int, changeID: UUID?) {
        self.sequence = sequence
        self.changeID = changeID
    }
}

public struct LinkReactionSync: Codable, Equatable, Sendable {
    public let conversationID: UUID
    /// A missing cursor requests a complete comparison. Keep this value unchanged while paging.
    public let after: LinkReactionCursor?
    public let continuation: String?

    public init(conversationID: UUID, after: LinkReactionCursor?, continuation: String? = nil) {
        self.conversationID = conversationID
        self.after = after
        self.continuation = continuation
    }
}

public struct LinkReactionState: Codable, Equatable, Sendable {
    public let messageID: UUID
    /// Empty after removing the last reaction. Concatenate consecutive entries for the same message.
    public let reactions: [LinkReaction]

    public init(messageID: UUID, reactions: [LinkReaction]) {
        self.messageID = messageID
        self.reactions = reactions
    }
}

public struct LinkReactionPage: Codable, Equatable, Sendable {
    /// Save only after applying the complete result. Restart if the cursor or reset flag changes.
    public let cursor: LinkReactionCursor
    /// Replace remote reactions, including clearing absent messages, after staging the last page.
    public let reset: Bool
    public let items: [LinkReactionState]
    public let continuation: String?

    public init(cursor: LinkReactionCursor, reset: Bool, items: [LinkReactionState], continuation: String? = nil) {
        self.cursor = cursor
        self.reset = reset
        self.items = items
        self.continuation = continuation
    }
}
