import Foundation
import HubClient
import HubLink
import NoodleCore

/// The bot and group editors use the same drafts for this PC and for a joined Hub.
@MainActor protocol ConversationEditing {
    var bots: [LinkBot] { get }
    var groups: [LinkGroup] { get }
    func harnesses(keeping draft: LinkBotDraft?) -> [LinkHarness]
    func create(_ draft: LinkBotDraft) async throws -> LinkBot
    func update(_ bot: LinkBot, to draft: LinkBotDraft) async throws
    func createGroup(_ draft: LinkGroupDraft) async throws -> LinkGroup
    func updateGroup(_ group: LinkGroup, to draft: LinkGroupDraft) async throws
}

extension HubChats: ConversationEditing {}

/// What a person does in a conversation on this PC, through the runtime the app runs, as the Mac's store does it.
@MainActor protocol ConversationActions {
    /// Keeps the files in the conversation, then sends the message with them, waking its bots.
    func send(_ text: String, files: [URL], to conversationID: UUID, interrupt: Bool) throws
    /// The conversations whose bot is working on a turn, which Stop can end.
    var working: Set<UUID> { get }
    /// Ends the turn the conversation's bot is working on, which says so in the conversation.
    func stop(_ conversationID: UUID) throws
    /// Adds or takes back the person's reaction to a message.
    func react(_ emoji: String, present: Bool, on messageID: UUID, in conversationID: UUID) throws
    /// How many of the bots' replies in the conversation the person has not read.
    func unread(in conversationID: UUID) -> Int
    /// Moves how far the person has read the conversation on, to the message, never back.
    func markRead(_ conversationID: UUID, upTo messageID: UUID) throws
    /// Whether a bot's reply should notify the person: every reply in a bot's own conversation, and in a group as the
    /// person set it, such as Mentions Only.
    func notifies(_ body: String, in conversation: BotConversation) -> Bool
}

/// What the Tools dialogs do with tool connections, on a joined Hub or on this PC.
@MainActor protocol ToolActions: AnyObject {
    var bots: [LinkBot] { get }
    var connections: [LinkConnection] { get }
    func loadConnections() async throws
    func toolCatalog() async throws -> [LinkToolPreset]
    @discardableResult func saveConnection(_ draft: LinkConnectionDraft) async throws -> LinkConnection
    func deleteConnection(_ connection: LinkConnection) async throws
    /// Opens the service's sign-in page in the browser, which comes back to `redirect`.
    func startSignIn(_ connectionID: UUID, redirect: URL) async throws
    func finishSignIn(_ connectionID: UUID, callback: URL) async throws
    func tools(_ kind: HubChats.Tool, for bot: LinkBot) -> [(id: UUID, name: String, detail: String?, assigned: Bool)]
    func setAssigned(_ assigned: Bool, _ kind: HubChats.Tool, _ id: UUID, for bot: LinkBot) async throws
}

extension HubChats: ToolActions {}
