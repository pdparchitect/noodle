import Foundation

/// Where the window's bots, groups and messages come from: a Hub this PC joined, or for development a store folder
/// read directly. Each source maps its shared model onto the few values the window draws, so the views hold no
/// business logic and draw either the same way.
@MainActor protocol ChatSource: AnyObject {
    /// Called after anything the window shows changed.
    var changed: (() -> Void)? { get set }
    /// The sidebar's sections, top to bottom.
    var sections: [ChatSection] { get }
    func chat(_ id: String) -> ShownChat?
    /// What the window says while there is no bot or group to show.
    var emptyState: (title: String, detail: String) { get }
    /// The conversation on screen, which loads first and is marked read as it comes while `isOnScreen`.
    func show(_ id: String?)
    /// Whether the window is in the foreground, so what it shows is being read.
    var isOnScreen: Bool { get set }
    func loadEarlier(_ id: String) async throws
    /// Sends words and files; `interrupt` ends the bot's turn so it reads them at once.
    func send(_ text: String, files: [URL], to id: String, interrupt: Bool) async throws
    /// Tries a message that was not delivered again, or takes it back.
    func tryAgain(_ message: UUID, in id: String) async
    func discard(_ message: UUID, in id: String)
    /// Ends the turn the conversation's bot is working on.
    func stop(_ id: String) async throws
    /// The reactions offered on a message; none where they cannot be changed.
    var reactions: [String] { get }
    /// Adds the person's reaction, or takes it back.
    func toggleReaction(_ emoji: String, on message: UUID, in id: String) async throws
    /// A local copy of the attachment, fetched first if need be.
    func file(of attachment: ShownAttachment, in id: String) async throws -> URL
    /// Archived bots and groups, listed apart.
    var archived: [ChatRow] { get }
    /// Whether bots and groups can be pinned and archived here.
    var canOrganize: Bool { get }
    func setPinned(_ pinned: Bool, _ id: String) async throws
    func setArchived(_ archived: Bool, _ id: String) async throws
    /// How many bots and groups have unread replies.
    var unreadCount: Int { get }
    /// Marks the conversation read, as when a window showing it comes to the front.
    func markRead(_ id: String)
    /// Tries reaching the conversation's Hub again now.
    func retry(_ id: String)
    /// The names an @ in a conversation offers: its own bots first, then the Hub's others.
    func mentionNames(in id: String) -> (preferred: [String], others: [String])
    /// Called with each reply that should notify the person, as it arrives.
    var onReply: ((Reply) -> Void)? { get set }
}

/// A reply to tell the person about: where it is, who wrote it and what it says.
struct Reply {
    let chat: String
    let title: String
    let author: String
    let body: String
}

/// A picture beside a name: a bot's own image or symbol, a group's, or a person's initials.
enum Picture: Equatable {
    case bot(id: UUID, symbol: String?, colour: Int, image: Data?)
    case group(UUID)
    case person(String)
}

struct ChatSection: Equatable {
    let title: String
    let rows: [ChatRow]
}

/// A bot or group in the sidebar.
struct ChatRow: Equatable {
    let id: String
    let title: String
    let lastActivity: Date
    let picture: Picture
    let isUnread: Bool
    let isWorking: Bool
    let isPinned: Bool
    let isArchived: Bool
    /// The person's own, rather than a bot someone shared with them, which they only talk with.
    let isOwned: Bool
    /// What it is for and what it is doing, for its tooltip.
    let tip: String
}

/// A conversation as the pane shows it.
struct ShownChat: Equatable {
    struct Status: Equatable {
        let line: String
        /// Older than the bot's heartbeat, so it may no longer hold.
        let isStale: Bool
    }

    let id: String
    let title: String
    let detail: String
    let status: Status?
    /// Why nothing can be sent here, shown in place of the composer's prompt.
    let unavailable: String?
    let messages: [ShownMessage]
    /// Whether earlier messages wait to be loaded.
    let hasEarlier: Bool
    /// The bot is working on a turn; `canStop` when the Hub can end it.
    let isWorking: Bool
    let canStop: Bool
    /// Why the conversation's Hub cannot be reached, with what to try, while it cannot.
    var unreachable: Unreachable? = nil
    /// The gradient behind the conversation, by its name, if it has one.
    var background: String? = nil
    /// Whether it is the person's own bot, whose icon a picture can become.
    var isOwnBot: Bool = false
    /// Why its bot, or bots of the group, don't answer for now, while one does not.
    var pause: Pause? = nil

    struct Unreachable: Equatable {
        let title: String
        let advice: [String]
    }

    /// A bot paused, as the Mac's bar over a conversation says it: in a few words, why, and whether signing in to
    /// its harness brings it back.
    struct Pause: Equatable {
        let summary: String
        let detail: String?
        /// Waits for a harness sign-in: offered Sign in… and Retry.
        let needsSignIn: Bool
        /// It stopped on a problem, rather than being suspended.
        let isProblem: Bool
    }
}

struct ShownMessage: Equatable {
    let id: UUID
    let author: String
    let picture: Picture
    let createdAt: Date
    let body: String
    /// From Noodle itself, shown as a notice rather than a message.
    let isNotice: Bool
    let isMine: Bool
    let attachments: [ShownAttachment]
    let reactions: [ShownReaction]
    /// How far the person's own message got, if there is anything to say.
    let delivery: String?
    let canReact: Bool
    /// Not delivered: it can be tried again while it is the newest, and taken back.
    let canTryAgain: Bool
    let canDiscard: Bool
    /// The bot's task the message was written about, for its label.
    var task: String? = nil
}

struct ShownAttachment: Equatable {
    let id: UUID
    let message: UUID
    let filename: String
    let mediaType: String
    let byteCount: Int
    /// For a link, which travels as its address rather than as a file.
    let url: URL?
    let title: String?
    /// What a live link's card says under its title, and its picture, when the Hub has one.
    var detail: String? = nil
    var image: Data? = nil
    /// A comment on another file of the conversation, rather than a file of its own.
    var annotation: Annotation? = nil

    struct Annotation: Equatable {
        let source: String
        let quote: String?
        let comment: String
    }

    var isPicture: Bool { url == nil && annotation == nil && mediaType.hasPrefix("image/") }
    /// Files only: a link and a comment stay where they were made.
    var isFile: Bool { url == nil && annotation == nil }
}

/// One emoji under a message, with everyone who chose it.
struct ShownReaction: Equatable {
    let emoji: String
    let count: Int
    let isMine: Bool
    let names: String
}
