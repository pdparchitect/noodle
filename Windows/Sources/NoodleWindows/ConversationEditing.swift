import Foundation
import HubClient
import HubLink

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
