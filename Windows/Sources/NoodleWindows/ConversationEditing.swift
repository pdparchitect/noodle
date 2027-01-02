// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import HubClient
import HubLink
import NoodleCore

/// The bot and group editors use the same drafts for this PC and for a joined Hub.
@MainActor protocol ConversationEditing {
    var bots: [LinkBot] { get }
    var groups: [LinkGroup] { get }
    var schedulesGroupArchive: Bool { get }
    func harnesses(keeping draft: LinkBotDraft?) -> [LinkHarness]
    func create(_ draft: LinkBotDraft) async throws -> LinkBot
    func update(_ bot: LinkBot, to draft: LinkBotDraft) async throws
    func createGroup(_ draft: LinkGroupDraft) async throws -> LinkGroup
    func updateGroup(_ group: LinkGroup, to draft: LinkGroupDraft) async throws
    /// One of Noodle's gradients by name, or none, as the conversation's background.
    func setBackground(preset: String?, for thread: HubThread) async throws
    /// A JPEG made on this PC as the conversation's background.
    func setBackground(file: URL, for thread: HubThread) async throws
    /// Where the conversation's background picture is on this PC, once it is here: nil for none, or a video or shader.
    func backgroundPicture(of thread: HubThread) -> URL?
}

extension ConversationEditing {
    func canSchedule(_ group: LinkGroup?) -> Bool {
        schedulesGroupArchive && group?.archivedAt == nil && group?.draft.keptAs == nil
    }
}

extension LinkGroup {
    func extending(warning: UUID, schedule: LinkGroupArchiveSchedule) throws -> LinkGroupDraft {
        guard draft.keptAs == nil, archivedAt == nil, archiveAt != nil, archiveWarningID == warning else {
            throw LinkError("This group’s time limit has changed. Check Group Info.")
        }
        var updated = draft
        updated.archiveSchedule = schedule
        return updated
    }
}

extension HubChats: ConversationEditing {
    var schedulesGroupArchive: Bool { pairing.status?.schedulesGroupArchive == true }

    /// The small copy of the picture, once HubSource fetched it: a still picture's, or a dynamic one's first.
    func backgroundPicture(of thread: HubThread) -> URL? {
        guard let name = thread.background?.compactFilename, name.hasSuffix(".jpg") else { return nil }
        let url = pairing.backgroundsFolder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// What a person does in a conversation on this PC, through the runtime the app runs, as the Mac's store does it.
@MainActor protocol ConversationActions {
    /// Keeps the files in the conversation, then sends the message with them, waking its bots.
    func send(_ text: String, files: [URL], recording: VoiceUpload?, to conversationID: UUID, interrupt: Bool) throws
    /// The conversations whose bot is working on a turn, which Stop can end.
    var working: Set<UUID> { get }
    /// Ends the turn the conversation's bot is working on, which says so in the conversation.
    func stop(_ conversationID: UUID) throws
    /// Adds or takes back the person's reaction to a message.
    func react(_ emoji: String, present: Bool, on messageID: UUID, in conversationID: UUID, part: ReactionPart?) throws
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
    /// Returns once the sign-in `startSignIn` began has ended, whether it worked or not; the connection's `problem` then
    /// says why one failed.
    func signInEnded(_ connectionID: UUID) async
    func tools(_ kind: HubChats.Tool, for bot: LinkBot) -> [(id: UUID, name: String, detail: String?, assigned: Bool)]
    func setAssigned(_ assigned: Bool, _ kind: HubChats.Tool, _ id: UUID, for bot: LinkBot) async throws
}

extension HubChats: ToolActions {
    /// A Hub says a sign-in ended by sending the connections again, so this waits for a list in which the connection is
    /// signed in or says why not. Problems are cleared as a sign-in starts; one signed in before can end this early.
    func signInEnded(_ connectionID: UUID) async {
        while connections.contains(where: { $0.id == connectionID }) {
            await withCheckedContinuation { (changed: CheckedContinuation<Void, Never>) in
                withObservationTracking { _ = connections } onChange: { changed.resume() }
            }
            // The change is announced before it is made, which happens on this actor before this resumes.
            guard let connection = connections.first(where: { $0.id == connectionID }) else { return }
            if connection.signedIn || connection.problem != nil { return }
        }
    }
}
