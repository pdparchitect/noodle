// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class AgentTaskTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("noodle-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func messenger(_ agent: AgentRecord, _ arguments: String...) -> MessengerCommandResult {
        let command = repository.directory(for: agent).appendingPathComponent(".agents/skills/messenger/messenger")
        return MessengerCLI.runDirect(arguments: [command.path] + arguments)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from result: MessengerCommandResult) throws -> Value {
        XCTAssertEqual(result.exitCode, 0, result.standardError)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(result.standardOutput.utf8))
    }

    func testBotAddsMovesAndListsItsOwnTasks() throws {
        let created = try repository.createAgent(named: "Alfred"); let bot = created.agent, direct = created.conversation
        let task = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Find offsite venue", "--conversation", direct.id.uuidString))
        XCTAssertEqual(task.title, "Find offsite venue")
        XCTAssertEqual(task.state, .open)
        XCTAssertEqual(task.conversationID, direct.id)

        let waiting = try decode(AgentTask.self, from: messenger(bot, "--update-task", task.id.uuidString,
            "--state", "waiting", "--on", "user", "--note", "Pick one of three venues"))
        XCTAssertEqual(waiting.state, .waiting)
        XCTAssertEqual(waiting.waitingOn, .user)
        XCTAssertEqual(waiting.note, "Pick one of three venues")

        // Leaving waiting forgets who it waited on.
        let done = try decode(AgentTask.self, from: messenger(bot, "--update-task", task.id.uuidString, "--state", "done"))
        XCTAssertEqual(done.state, .done)
        XCTAssertNil(done.waitingOn)

        let list = try decode(AgentTaskList.self, from: messenger(bot, "--list-tasks"))
        XCTAssertEqual(list.mine.map(\.id), [task.id])
        XCTAssertTrue(list.waitingOnMe.isEmpty)
        XCTAssertEqual(try repository.loadTasks(agentID: bot.id).map(\.state), [.done])
    }

    /// A note too long is refused with how long it was and how to shorten it, so a bot writes less rather
    /// than squeezing the spaces out of what it has.
    func testATooLongNoteSaysHowToShortenIt() throws {
        let bot = try repository.createAgent(named: "Alfred").agent
        let task = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Tidy the notes"))
        let refused = messenger(bot, "--update-task", task.id.uuidString, "--note", String(repeating: "word ", count: 70))
        XCTAssertNotEqual(refused.exitCode, 0)
        XCTAssertEqual(refused.standardError.trimmingCharacters(in: .whitespacesAndNewlines),
            "messenger: This note is 349 characters; a task note is at most 300. Say where the task stands in a sentence or two of plain words, and keep details in a file or the conversation.")
    }

    func testBotRanksItsTasksWithPriority() throws {
        let bot = try repository.createAgent(named: "Alfred").agent
        let plain = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Tidy the notes"))
        XCTAssertNil(plain.priority, "Without --priority a task is normal, stored as before priorities.")
        XCTAssertEqual(plain.rank, .normal)

        let urgent = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Renew the passport", "--priority", "high"))
        XCTAssertEqual(urgent.priority, .high)

        // --priority on its own is a change; other fields stay.
        let lowered = try decode(AgentTask.self, from: messenger(bot, "--update-task", urgent.id.uuidString, "--priority", "low"))
        XCTAssertEqual(lowered.priority, .low)
        XCTAssertEqual(lowered.state, .open)
        XCTAssertEqual(lowered.title, "Renew the passport")

        // Another change leaves the priority as it was.
        let noted = try decode(AgentTask.self, from: messenger(bot, "--update-task", urgent.id.uuidString, "--note", "Forms printed"))
        XCTAssertEqual(noted.priority, .low)

        // Normal is the absence of a priority.
        let normal = try decode(AgentTask.self, from: messenger(bot, "--update-task", urgent.id.uuidString, "--priority", "normal"))
        XCTAssertNil(normal.priority)
        XCTAssertEqual(try repository.loadTasks(agentID: bot.id).map(\.priority), [nil, nil])

        XCTAssertNotEqual(messenger(bot, "--add-task", "Something", "--priority", "urgent").exitCode, 0)
        XCTAssertNotEqual(messenger(bot, "--update-task", urgent.id.uuidString, "--priority").exitCode, 0)
        XCTAssertEqual(try repository.loadTasks(agentID: bot.id).count, 2)
        for command in [MessengerCommandKind.addTask, .updateTask] {
            XCTAssertTrue(command.usage.contains("--priority high|normal|low"), command.rawValue)
        }
    }

    /// Tasks saved before priorities read as normal, and a priority from a newer version does not lose the list.
    func testTasksDecodeWithAndWithoutPriority() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let id = UUID()
        func task(_ extra: String) throws -> AgentTask {
            try decoder.decode(AgentTask.self, from: Data("""
                {"id":"\(id.uuidString)","title":"Venue","state":"open","createdAt":"2026-11-30T10:00:00Z","updatedAt":"2026-11-30T10:00:00Z"\(extra)}
                """.utf8))
        }
        let old = try task("")
        XCTAssertNil(old.priority)
        XCTAssertEqual(old.rank, .normal)
        XCTAssertEqual(try task(#","priority":"high""#).priority, .high)
        XCTAssertEqual(try task(#","priority":"low""#).rank, .low)
        XCTAssertEqual(try task(#","priority":"urgent""#).rank, .normal)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        XCTAssertFalse(String(decoding: try encoder.encode(old), as: UTF8.self).contains("priority"))
        var high = old
        high.priority = .high
        XCTAssertEqual(try decoder.decode(AgentTask.self, from: encoder.encode(high)), high)
    }

    /// A task points to the message in its conversation that it is about, and moves to another as the work goes on.
    /// Other changes keep it, and a task the bot pointed nowhere stays as before.
    func testTaskPointsToAMessageInItsConversation() throws {
        let created = try repository.createAgent(named: "Alfred"); let bot = created.agent, direct = created.conversation
        let request = try repository.sendUserMessage(conversationID: direct.id, body: "Find us a venue for the offsite")
        let question = try repository.sendUserMessage(conversationID: direct.id, body: "Which of the three?")

        let task = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Find offsite venue", "--conversation", direct.id.uuidString,
                                                              "--message", request.id.uuidString))
        XCTAssertEqual(task.messageID, request.id)

        let noted = try decode(AgentTask.self, from: messenger(bot, "--update-task", task.id.uuidString, "--note", "Three venues found"))
        XCTAssertEqual(noted.messageID, request.id, "Another change keeps the message.")

        // --message on its own is a change.
        let moved = try decode(AgentTask.self, from: messenger(bot, "--update-task", task.id.uuidString, "--message", question.id.uuidString))
        XCTAssertEqual(moved.messageID, question.id)
        XCTAssertEqual(try decode(AgentTaskList.self, from: messenger(bot, "--list-tasks")).mine.first?.messageID, question.id)

        let plain = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Tidy the notes", "--conversation", direct.id.uuidString))
        XCTAssertNil(plain.messageID)
        for command in [MessengerCommandKind.addTask, .updateTask] {
            XCTAssertTrue(command.usage.contains("--message <message-uuid>"), command.rawValue)
        }
    }

    /// The message must be in the task's own conversation, so a task without one points to none.
    func testATaskPointsOnlyToAMessageInItsOwnConversation() throws {
        let created = try repository.createAgent(named: "Alfred"); let bot = created.agent, direct = created.conversation
        let elsewhere = try repository.createAgent(named: "Oscar").conversation
        let other = try repository.sendUserMessage(conversationID: elsewhere.id, body: "Not for Alfred")

        let refused = messenger(bot, "--add-task", "Find offsite venue", "--conversation", direct.id.uuidString, "--message", other.id.uuidString)
        XCTAssertNotEqual(refused.exitCode, 0)
        XCTAssertTrue(refused.standardError.contains("That message is not in this task's conversation."), refused.standardError)
        let unthreaded = messenger(bot, "--add-task", "Tidy the notes", "--message", other.id.uuidString)
        XCTAssertNotEqual(unthreaded.exitCode, 0)
        XCTAssertTrue(unthreaded.standardError.contains("this task has none"), unthreaded.standardError)
        XCTAssertNotEqual(messenger(bot, "--add-task", "Tidy the notes", "--message", "not-a-uuid").exitCode, 0)
        XCTAssertEqual(try repository.loadTasks(agentID: bot.id), [])

        let task = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Find offsite venue", "--conversation", direct.id.uuidString))
        XCTAssertNotEqual(messenger(bot, "--update-task", task.id.uuidString, "--message", other.id.uuidString).exitCode, 0)
        XCTAssertNil(try repository.loadTasks(agentID: bot.id).first?.messageID)
    }

    /// Tasks saved before they could point to a message read without one, and one that does keeps it when saved again.
    func testTasksDecodeWithAndWithoutAMessage() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(AgentTask.self, from: Data("""
            {"id":"\(UUID().uuidString)","title":"Venue","state":"open","createdAt":"2026-11-30T10:00:00Z","updatedAt":"2026-11-30T10:00:00Z"}
            """.utf8))
        XCTAssertNil(old.messageID)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        XCTAssertFalse(String(decoding: try encoder.encode(old), as: UTF8.self).contains("messageID"))
        var pointed = old
        pointed.messageID = UUID()
        XCTAssertEqual(try decoder.decode(AgentTask.self, from: encoder.encode(pointed)), pointed)
    }

    func testTaskWithoutThreadIsAllowed() throws {
        let bot = try repository.createAgent(named: "Alfred").agent
        let task = try decode(AgentTask.self, from: messenger(bot, "--add-task", "Tidy the notes"))
        XCTAssertNil(task.conversationID)
    }

    func testOnlyTheOwnerChangesATaskAndOthersSeeWhatWaitsOnThem() throws {
        let alfred = try repository.createAgent(named: "Alfred").agent
        let oscar = try repository.createAgent(named: "Oscar").agent
        let group = try repository.createGroup(named: "Offsite", participantIDs: [alfred.id, oscar.id],
                                               existingAgents: [alfred, oscar])
        let task = try decode(AgentTask.self, from: messenger(alfred, "--add-task", "Book the venue", "--conversation", group.id.uuidString))
        _ = try decode(AgentTask.self, from: messenger(alfred, "--update-task", task.id.uuidString,
            "--state", "waiting", "--on", oscar.id.uuidString, "--note", "Budget sign-off"))

        let oscars = try decode(AgentTaskList.self, from: messenger(oscar, "--list-tasks"))
        XCTAssertTrue(oscars.mine.isEmpty)
        XCTAssertEqual(oscars.waitingOnMe.map(\.task.id), [task.id])
        XCTAssertEqual(oscars.waitingOnMe.first?.ownerID, alfred.id)

        XCTAssertNotEqual(messenger(oscar, "--update-task", task.id.uuidString, "--state", "done").exitCode, 0)
        XCTAssertEqual(try repository.loadTasks(agentID: alfred.id).first?.state, .waiting)
    }

    func testWaitingOnSomeoneOutsideTheThreadIsRefused() throws {
        let alfred = try repository.createAgent(named: "Alfred")
        let oscar = try repository.createAgent(named: "Oscar").agent
        let task = try decode(AgentTask.self, from: messenger(alfred.agent, "--add-task", "Venue", "--conversation", alfred.conversation.id.uuidString))
        XCTAssertNotEqual(messenger(alfred.agent, "--update-task", task.id.uuidString, "--state", "waiting", "--on", oscar.id.uuidString).exitCode, 0)
        XCTAssertNotEqual(messenger(alfred.agent, "--update-task", task.id.uuidString, "--state", "waiting", "--on", alfred.agent.id.uuidString).exitCode, 0)
        XCTAssertNotEqual(messenger(alfred.agent, "--update-task", task.id.uuidString, "--on", "user").exitCode, 0,
                          "--on goes with waiting.")
    }

    func testTaskInAConversationTheBotIsNotInIsRefused() throws {
        let alfred = try repository.createAgent(named: "Alfred").agent
        let oscar = try repository.createAgent(named: "Oscar")
        XCTAssertNotEqual(messenger(alfred, "--add-task", "Snoop", "--conversation", oscar.conversation.id.uuidString).exitCode, 0)
    }

    func testOpenTasksAreCapped() throws {
        let bot = try repository.createAgent(named: "Alfred").agent
        for index in 0..<AgentTaskLimits.open { _ = try repository.addTask(agentID: bot.id, title: "Task \(index)") }
        XCTAssertThrowsError(try repository.addTask(agentID: bot.id, title: "One too many"))
        let first = try XCTUnwrap(repository.loadTasks(agentID: bot.id).first)
        _ = try repository.updateTask(agentID: bot.id, id: first.id, state: .dropped)
        XCTAssertNoThrow(try repository.addTask(agentID: bot.id, title: "Room again"))
    }

    func testFinishedTasksAreClearedAfterAWeekAndOpenOnesStay() throws {
        let bot = try repository.createAgent(named: "Alfred").agent
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let done = try repository.addTask(agentID: bot.id, title: "Done", now: start)
        _ = try repository.updateTask(agentID: bot.id, id: done.id, state: .done, now: start)
        let open = try repository.addTask(agentID: bot.id, title: "Still open", now: start)

        XCTAssertEqual(try repository.listTasks(agentID: bot.id, now: start.addingTimeInterval(6 * 86_400)).mine.count, 2)
        let later = try repository.listTasks(agentID: bot.id, now: start.addingTimeInterval(8 * 86_400))
        XCTAssertEqual(later.mine.map(\.id), [open.id])
    }

    func testTasksOfADeletedThreadAreCleared() throws {
        let alfred = try repository.createAgent(named: "Alfred").agent
        let oscar = try repository.createAgent(named: "Oscar").agent
        let group = try repository.createGroup(named: "Offsite", participantIDs: [alfred.id, oscar.id], existingAgents: [alfred, oscar])
        _ = try repository.addTask(agentID: alfred.id, title: "Venue", conversationID: group.id)
        try repository.deleteConversation(id: group.id)
        XCTAssertTrue(try repository.listTasks(agentID: alfred.id).mine.isEmpty)
    }

    func testFeedbackOnATaskReachesTheBotWithTheTask() throws {
        let created = try repository.createAgent(named: "Alfred"); let bot = created.agent, direct = created.conversation
        let task = try repository.addTask(agentID: bot.id, title: "Find offsite venue", conversationID: direct.id)
        _ = try repository.sendUserMessage(conversationID: direct.id, body: "The second one, under 2k",
                                           task: TaskReference(task, agentID: bot.id))
        let deliveries = try decode([MessengerDelivery].self, from: messenger(bot, "--get-latest"))
        XCTAssertEqual(deliveries.last?.message.task, TaskReference(id: task.id, agentID: bot.id, title: "Find offsite venue"))
    }
}
