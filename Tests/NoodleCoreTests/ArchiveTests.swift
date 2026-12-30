// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class ArchiveTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-archive-tests-\(UUID())")
        repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testArchivingABotIsKeptInItsAgentFileAndSurvivesEdits() throws {
        let bot = try repository.createAgent(named: "Ada", backstory: "Keeps notes.")
        XCTAssertNil(bot.agent.archivedAt)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let archived = try repository.setAgentArchived(true, agentID: bot.agent.id, now: date)
        XCTAssertEqual(archived.archivedAt, date)

        let file = repository.storage(for: bot.agent.id).configuration
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertNotNil(json["archivedAt"])

        // An edit made from a copy loaded before archiving keeps the bot archived.
        _ = try repository.renameAgent(bot.agent, to: "Ada Lovelace")
        let reloaded = try XCTUnwrap(WorkspaceRepository(rootURL: root).loadAgents().first)
        XCTAssertEqual(reloaded.displayName, "Ada Lovelace")
        XCTAssertEqual(reloaded.archivedAt, date)
        XCTAssertEqual(try repository.loadAgentBackstory(reloaded), "Keeps notes.")

        let restored = try repository.setAgentArchived(false, agentID: bot.agent.id)
        XCTAssertNil(restored.archivedAt)
        XCTAssertNil(try repository.loadAgents().first?.archivedAt)
    }

    func testArchivingAGroupIsKeptInItsConversationFileAndSurvivesEdits() throws {
        let first = try repository.createAgent(named: "Ada"), second = try repository.createAgent(named: "Grace")
        let agents = [first.agent, second.agent]
        let group = try repository.createGroup(named: "Team", participantIDs: agents.map(\.id), existingAgents: agents)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try repository.setConversationArchived(true, conversationID: group.id, now: date).archivedAt, date)

        _ = try repository.updateGroup(conversationID: group.id, named: "Renamed", publicDescription: nil,
                                       participantIDs: agents.map(\.id), existingAgents: agents)
        let reloaded = try XCTUnwrap(WorkspaceRepository(rootURL: root).loadConversations().first { $0.id == group.id })
        XCTAssertEqual(reloaded.displayName, "Renamed")
        XCTAssertEqual(reloaded.archivedAt, date)

        XCTAssertNil(try repository.setConversationArchived(false, conversationID: group.id).archivedAt)
    }

    /// A conversation's pin and a group's own Notifications level go only when it is deleted: not while it is archived,
    /// nor while whoever reads them has not loaded it yet, as a Hub's group that comes late (#524).
    func testGroupLevelsGoOnlyWithTheirConversation() throws {
        let first = try repository.createAgent(named: "Ada"), second = try repository.createAgent(named: "Grace")
        let agents = [first.agent, second.agent]
        let kept = try repository.createGroup(named: "Kept", participantIDs: agents.map(\.id), existingAgents: agents)
        let archived = try repository.createGroup(named: "Archived", participantIDs: agents.map(\.id), existingAgents: agents)
        let gone = try repository.createGroup(named: "Gone", participantIDs: agents.map(\.id), existingAgents: agents)
        _ = try repository.setConversationArchived(true, conversationID: archived.id)
        try repository.saveGroupNotifications(GroupNotificationSettings(
            levels: [kept.id: "muted", archived.id: "mentions", gone.id: "all"], inGroups: "mentions"))
        try repository.deleteConversation(id: gone.id)

        let settings = try repository.keptConversationSettings()
        XCTAssertEqual(settings.notifications.levels, [kept.id: "muted", archived.id: "mentions"])
        XCTAssertEqual(settings.notifications.inGroups, "mentions")
        XCTAssertTrue(settings.notificationsChanged)
        XCTAssertEqual(try repository.loadGroupNotifications().levels, [kept.id: "muted", archived.id: "mentions"])
    }

    /// A deleted conversation loses its pin, its bot's own with it; an archived one keeps it, as does anything pinned that
    /// is no conversation, such as a computer.
    func testDeletingAConversationTakesItsPinOnly() throws {
        let ada = try repository.createAgent(named: "Ada"), grace = try repository.createAgent(named: "Grace")
        let agents = [ada.agent, grace.agent], computer = UUID()
        let archived = try repository.createGroup(named: "Archived", participantIDs: agents.map(\.id), existingAgents: agents)
        let gone = try repository.createGroup(named: "Gone", participantIDs: agents.map(\.id), existingAgents: agents)
        _ = try repository.setConversationArchived(true, conversationID: archived.id)
        try repository.savePinnedConversationIDs([computer, gone.id, ada.conversation.id, archived.id])

        try repository.deleteConversation(id: gone.id)
        XCTAssertEqual(try repository.loadPinnedConversationIDs(), [computer, ada.conversation.id, archived.id])
        try repository.deleteAgent(ada.agent)
        XCTAssertEqual(try repository.loadPinnedConversationIDs(), [computer, archived.id])
    }

    func testFilesWrittenBeforeArchivingExistedLoadAsActive() throws {
        let bot = try repository.createAgent(named: "Ada")
        let file = repository.storage(for: bot.agent.id).configuration
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["archivedAt"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        XCTAssertNil(try repository.loadAgents().first?.archivedAt)
        XCTAssertNil(try repository.loadConversations().first?.archivedAt)
    }

    func testNoMessageReachesAnArchivedConversation() throws {
        let first = try repository.createAgent(named: "Ada"), second = try repository.createAgent(named: "Grace")
        let agents = [first.agent, second.agent]
        let group = try repository.createGroup(named: "Team", participantIDs: agents.map(\.id), existingAgents: agents)

        _ = try repository.setAgentArchived(true, agentID: first.agent.id)
        XCTAssertThrowsError(try repository.sendUserMessage(conversationID: first.conversation.id, body: "Hello"))
        XCTAssertThrowsError(try repository.sendAgentMessage(agentID: first.agent.id, conversationID: group.id, body: "Hi"))
        // The group still has Grace.
        _ = try repository.sendUserMessage(conversationID: group.id, body: "Hello team")
        _ = try repository.sendAgentMessage(agentID: second.agent.id, conversationID: group.id, body: "Hi")

        _ = try repository.setAgentArchived(true, agentID: second.agent.id)
        XCTAssertThrowsError(try repository.sendUserMessage(conversationID: group.id, body: "Anyone?")) {
            XCTAssertEqual($0.localizedDescription, "Every bot in this group is archived.")
        }
        _ = try repository.setAgentArchived(false, agentID: second.agent.id)

        _ = try repository.setConversationArchived(true, conversationID: group.id)
        XCTAssertThrowsError(try repository.sendUserMessage(conversationID: group.id, body: "Hello")) {
            XCTAssertEqual($0.localizedDescription, "This group is archived.")
        }
        XCTAssertThrowsError(try repository.sendAgentMessage(agentID: second.agent.id, conversationID: group.id, body: "Hi"))
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).filter { $0.author != .system }.map(\.body), ["Hello team", "Hi"])
        XCTAssertTrue(try repository.loadMessages(conversationID: first.conversation.id).filter { $0.author != .system }.isEmpty)
    }
}
