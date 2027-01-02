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

    private func check(at date: Date, busy: Bool = false) throws -> GroupArchiveCheck {
        try repository.checkGroupArchives(now: date, keeps: { _ in true }, isWorking: { _ in busy })
    }

    func testGroupLimitSurvivesActivityAndRestartAndWaitsForWork() throws {
        let bot = try repository.createAgent(named: "Ada").agent
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = start.addingTimeInterval(86_400), warning = deadline.addingTimeInterval(-3600)
        let group = try repository.createGroup(named: "Meeting", participantIDs: [bot.id], existingAgents: [bot],
                                               archiveSchedule: .oneDay, now: start)
        XCTAssertEqual(group.archiveAt, deadline)
        let first = try XCTUnwrap(repository.latestMessages(for: bot.id, in: group.id).first)
        XCTAssertEqual(first.sender.handle, .system)
        XCTAssertEqual(first.message.quietArchiveNotice, true)
        XCTAssertTrue(first.message.body.contains(ToolDates.readable(deadline)))
        _ = try repository.sendUserMessage(conversationID: group.id, body: "Almost there", now: warning.addingTimeInterval(-5))
        XCTAssertEqual(try check(at: warning.addingTimeInterval(-1)).nextCheck, warning)
        let result = try check(at: warning)
        XCTAssertEqual(result.changedGroupIDs, [group.id])
        XCTAssertEqual(result.nextCheck, deadline)
        let notice = try XCTUnwrap(repository.loadMessages(conversationID: group.id).last)
        XCTAssertEqual(notice.author, .system)
        XCTAssertNil(notice.quietArchiveNotice)
        repository = WorkspaceRepository(rootURL: root)
        XCTAssertEqual(try repository.loadConversation(id: group.id).archiveWarningID, notice.id)
        XCTAssertTrue(try check(at: warning).changedGroupIDs.isEmpty)
        let deferred = try check(at: deadline, busy: true)
        XCTAssertEqual(deferred.nextCheck, deadline.addingTimeInterval(30))
        XCTAssertTrue(deferred.changedGroupIDs.isEmpty)
        XCTAssertNil(try repository.loadConversation(id: group.id).archivedAt)
        let finished = deadline.addingTimeInterval(20)
        let archived = try check(at: finished)
        XCTAssertEqual(archived.changedGroupIDs, [group.id])
        XCTAssertNil(archived.nextCheck)
        XCTAssertTrue(try check(at: finished).changedGroupIDs.isEmpty)
        XCTAssertEqual(try repository.loadConversation(id: group.id).archivedAt, finished)
        let messages = try repository.loadMessages(conversationID: group.id)
        XCTAssertEqual(messages.count, 4)
        XCTAssertEqual(messages.last?.author, .system)
        XCTAssertEqual(try repository.latestMessages(for: bot.id, in: group.id).last?.message.id, messages.last?.id)
        let restored = try repository.setConversationArchived(false, conversationID: group.id)
        XCTAssertNil(restored.archiveAt)
        XCTAssertNil(restored.archiveWarningID)
        XCTAssertTrue(try check(at: finished).changedGroupIDs.isEmpty)
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).count, 4)
    }

    func testOtherWorkCanDelayArchivingByAtMostOneHour() throws {
        let bot = try repository.createAgent(named: "Ada").agent
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let group = try repository.createGroup(named: "Meeting", participantIDs: [bot.id], existingAgents: [bot],
                                               archiveSchedule: .oneDay, now: start)
        let deadline = try XCTUnwrap(group.archiveAt)
        let cutoff = deadline.addingTimeInterval(3600)
        XCTAssertEqual(try check(at: deadline, busy: true).nextCheck, deadline.addingTimeInterval(30))
        XCTAssertEqual(try check(at: cutoff.addingTimeInterval(-1), busy: true).nextCheck, cutoff)
        XCTAssertNil(try repository.loadConversation(id: group.id).archivedAt)
        XCTAssertEqual(try check(at: cutoff, busy: true).changedGroupIDs, [group.id])
        XCTAssertEqual(try repository.loadConversation(id: group.id).archivedAt, cutoff)
        XCTAssertTrue(try check(at: cutoff, busy: true).changedGroupIDs.isEmpty)
    }

    func testConcurrentChecksLeaveOneWarningAndOneFinalLine() throws {
        let bot = try repository.createAgent(named: "Ada").agent
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let group = try repository.createGroup(named: "Meeting", participantIDs: [bot.id], existingAgents: [bot],
                                               archiveSchedule: .oneDay, now: start)
        let root = try XCTUnwrap(root)
        for offset in [82_800, 86_400] {
            let now = start.addingTimeInterval(TimeInterval(offset))
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                do {
                    _ = try WorkspaceRepository(rootURL: root).checkGroupArchives(now: now, keeps: { _ in true }, isWorking: { _ in false })
                } catch { XCTFail(error.localizedDescription) }
            }
        }
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).count, 3)
        XCTAssertEqual(try repository.loadConversation(id: group.id).archivedAt, start.addingTimeInterval(86_400))
    }

    func testKeepLongerWinsEvenAfterTheCheckReadTheOldDeadline() throws {
        let bot = try repository.createAgent(named: "Ada").agent
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let group = try repository.createGroup(named: "Team", participantIDs: [bot.id], existingAgents: [bot],
                                               archiveSchedule: .at(now.addingTimeInterval(600)), now: now)
        XCTAssertNotNil(group.archiveWarningID)
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).count, 1)
        var edited = false
        let due = now.addingTimeInterval(600)
        let check = try repository.checkGroupArchives(now: due, keeps: { candidate in
            if !edited {
                edited = true
                do { try self.repository.setGroupArchiveSchedule(.oneWeek, conversationID: candidate.id, now: due) }
                catch { XCTFail(error.localizedDescription) }
            }
            return true
        }, isWorking: { _ in XCTFail("The old deadline was replaced"); return false })
        XCTAssertTrue(check.changedGroupIDs.isEmpty)
        let extended = try repository.loadConversation(id: group.id)
        XCTAssertEqual(extended.archiveAt, due.addingTimeInterval(7 * 86_400))
        XCTAssertNil(extended.archiveWarningID)
        XCTAssertNil(extended.archivedAt)
        XCTAssertEqual(check.nextCheck, extended.archiveAt?.addingTimeInterval(-3600))
        XCTAssertFalse(BotConversation.editWakesMembers(from: group, to: extended))
        var joined = extended
        joined.participantIDs.append(UUID())
        XCTAssertTrue(BotConversation.editWakesMembers(from: group, to: joined))
        let renamed = try repository.updateGroup(conversationID: group.id, named: "New", publicDescription: nil,
                                                 participantIDs: [bot.id], existingAgents: [bot])
        XCTAssertEqual(renamed.archiveAt, extended.archiveAt)
        let cleared = try repository.setGroupArchiveSchedule(.never, conversationID: group.id)
        XCTAssertNil(cleared.archiveAt)
        try repository.setGroupArchiveSchedule(.never, conversationID: group.id)
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).count, 3)
    }

    func testOnlyTheKeeperArchivesAndAWakeAfterExpirySkipsTheWarning() throws {
        let bot = try repository.createAgent(named: "Ada").agent
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func make(_ name: String) throws -> BotConversation {
            try repository.createGroup(named: name, participantIDs: [bot.id], existingAgents: [bot],
                                       archiveSchedule: .oneDay, now: start)
        }
        let local = try make("Local"), mirror = try make("Mirror")
        var copy = try make("Copy")
        copy.keptOn = KeptGroup(device: UUID(), conversation: UUID())
        try repository.updateConversation(copy)
        let result = try repository.checkGroupArchives(now: start.addingTimeInterval(90_000),
                                                        keeps: { $0.id != mirror.id }, isWorking: { _ in false })
        XCTAssertEqual(result.changedGroupIDs, [local.id])
        XCTAssertNil(result.nextCheck)
        XCTAssertEqual(try repository.loadMessages(conversationID: local.id).count, 2)
        for other in [mirror, copy] {
            XCTAssertNil(try repository.loadConversation(id: other.id).archivedAt)
            XCTAssertEqual(try repository.loadMessages(conversationID: other.id).count, 1)
        }
    }

    func testInvalidDatesNeverCreateAGhostGroupAndManualRestoresStayOpen() throws {
        let bot = try repository.createAgent(named: "Ada")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertThrowsError(try repository.createGroup(named: "Expired", participantIDs: [bot.agent.id],
                                                        existingAgents: [bot.agent], archiveSchedule: .at(now), now: now))
        XCTAssertEqual(try repository.loadConversations().map(\.id), [bot.conversation.id])
        XCTAssertThrowsError(try repository.setGroupArchiveSchedule(.oneDay, conversationID: bot.conversation.id))
        let group = try repository.createGroup(named: "Team", participantIDs: [bot.agent.id], existingAgents: [bot.agent])
        XCTAssertTrue(try repository.loadMessages(conversationID: group.id).isEmpty)
        let updated = try repository.updateGroup(conversationID: group.id, named: "Team", publicDescription: "Plans",
                                                 participantIDs: [bot.agent.id], existingAgents: [bot.agent],
                                                 archiveSchedule: .oneDay, now: now)
        XCTAssertEqual(updated.archiveAt, now.addingTimeInterval(86_400))
        XCTAssertEqual(try repository.loadMessages(conversationID: group.id).count, 1)
        let closed = try repository.setConversationArchived(true, conversationID: group.id)
        XCTAssertNil(closed.archiveAt)
        XCTAssertThrowsError(try repository.setGroupArchiveSchedule(.oneDay, conversationID: group.id))
        try repository.setConversationArchived(false, conversationID: group.id)
        XCTAssertNil(try check(at: now.addingTimeInterval(90_000)).nextCheck)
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
