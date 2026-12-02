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
    /// The conversation on screen, which loads first and is marked read as it comes.
    func show(_ id: String?)
    func loadEarlier(_ id: String) async throws
    func send(_ text: String, to id: String) async throws
    /// The reactions offered on a message; none where they cannot be changed.
    var reactions: [String] { get }
    /// Adds the person's reaction, or takes it back.
    func toggleReaction(_ emoji: String, on message: UUID, in id: String) async throws
    /// A local copy of the attachment, fetched first if need be.
    func file(of attachment: ShownAttachment, in id: String) async throws -> URL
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
}

/// One emoji under a message, with everyone who chose it.
struct ShownReaction: Equatable {
    let emoji: String
    let count: Int
    let isMine: Bool
    let names: String
}
