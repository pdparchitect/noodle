// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import Noodle
import NoodleCore

final class TaskBoardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let alfred = AgentRecord(displayName: "Alfred")
    private let oscar = AgentRecord(displayName: "Oscar")
    private let offsite = UUID()
    /// Each bot's direct conversation, by its name.
    private let directs = ["Alfred": UUID(), "Oscar": UUID()]

    private func entry(_ title: String, _ agent: AgentRecord, state: AgentTask.State = .open, waitingOn: MessageAuthor? = nil,
                       note: String? = nil, priority: AgentTask.Priority? = nil, hoursAgo: Double,
                       conversation: UUID? = nil, place: TaskPlace = .thisMac) -> TaskBoardEntry {
        let updated = now.addingTimeInterval(-hoursAgo * 3600)
        let task = AgentTask(title: title, state: state, conversationID: conversation, waitingOn: waitingOn, note: note,
                             createdAt: updated, priority: priority)
        let conversationID = conversation ?? directs[agent.displayName]!
        return TaskBoardEntry(agent: agent, task: task, conversationID: conversationID,
                              conversationTitle: conversationID == offsite ? "Offsite" : agent.displayName, place: place)
    }

    private var entries: [TaskBoardEntry] {
        [
            entry("Book the venue", alfred, state: .waiting, waitingOn: .user, note: "Pick one of three", hoursAgo: 5, conversation: offsite),
            entry("Find a caterer", oscar, priority: .high, hoursAgo: 30, conversation: offsite),
            entry("Tidy the notes", alfred, priority: .low, hoursAgo: 1),
            entry("Ask Oscar for the budget", alfred, state: .waiting, waitingOn: .agent(oscar.id), hoursAgo: 2, conversation: offsite),
            entry("Send the invites", alfred, state: .done, hoursAgo: 3 * 24),
            entry("Old report", alfred, state: .done, hoursAgo: 8 * 24),
            entry("Print badges", oscar, state: .dropped, hoursAgo: 4),
            entry("Check the Hub", oscar, hoursAgo: 6, place: .hub(id: "a", name: "Studio")),
        ]
    }

    private func titles(_ sections: [TaskBoard.Section]) -> [[String]] { sections.map { $0.entries.map(\.task.title) } }

    func testOpenTasksComeByPriorityThenLastUpdate() {
        let sections = TaskBoard(grouping: .bot).sections(entries)
        // Oscar's high-priority task puts his section first.
        XCTAssertEqual(sections.map(\.title), ["Oscar", "Alfred"])
        XCTAssertEqual(titles(sections), [["Find a caterer", "Check the Hub"],
                                          ["Ask Oscar for the budget", "Book the venue", "Tidy the notes"]])
    }

    func testGroupsByConversationPlaceAndState() {
        var board = TaskBoard(grouping: .conversation, state: .all)
        XCTAssertEqual(board.sections(entries).map(\.title), ["Offsite", "Oscar", "Alfred"])

        board.grouping = .place
        let places = board.sections(entries)
        XCTAssertEqual(places.map(\.title), ["This Mac", "Studio"])
        XCTAssertEqual(places.last?.entries.map(\.task.title), ["Check the Hub"])

        board.grouping = .state
        let states = board.sections(entries)
        XCTAssertEqual(states.map(\.title), ["Waiting on Me", "In Progress", "Waiting on Others", "Done", "Dropped"])
        XCTAssertEqual(titles(states)[1], ["Find a caterer", "Check the Hub", "Tidy the notes"])
        XCTAssertEqual(titles(states)[3], ["Send the invites", "Old report"])
    }

    func testFiltersByStateBotAndSearch() {
        var board = TaskBoard(grouping: .bot, state: .waitingOnMe)
        XCTAssertEqual(titles(board.sections(entries)), [["Book the venue"]])

        board.state = .done
        XCTAssertEqual(titles(board.sections(entries)), [["Send the invites", "Old report"]])
        board.state = .dropped
        XCTAssertEqual(titles(board.sections(entries)), [["Print badges"]])
        board.state = .waiting
        XCTAssertEqual(titles(board.sections(entries)), [["Ask Oscar for the budget", "Book the venue"]])

        board.state = .allOpen
        board.agentID = oscar.id
        XCTAssertEqual(titles(board.sections(entries)), [["Find a caterer", "Check the Hub"]])

        // Search reads the title and the note, ignoring case.
        board.agentID = nil
        board.search = "PICK one"
        XCTAssertEqual(titles(board.sections(entries)), [["Book the venue"]])
        board.search = "  caterer "
        XCTAssertEqual(titles(board.sections(entries)), [["Find a caterer"]])
        board.search = "nothing like it"
        XCTAssertTrue(board.sections(entries).isEmpty)
    }

    func testSummaryFollowsBotAndSearchButNotState() {
        var board = TaskBoard(state: .done)
        XCTAssertEqual(board.summary(of: entries, now: now),
                       TaskBoard.Summary(open: 5, waitingOnMe: 1, waitingOnOthers: 1, doneThisWeek: 1))
        board.agentID = oscar.id
        XCTAssertEqual(board.summary(of: entries, now: now),
                       TaskBoard.Summary(open: 2, waitingOnMe: 0, waitingOnOthers: 0, doneThisWeek: 0))
        board.agentID = nil
        board.search = "venue"
        XCTAssertEqual(board.summary(of: entries, now: now),
                       TaskBoard.Summary(open: 1, waitingOnMe: 1, waitingOnOthers: 0, doneThisWeek: 0))
    }

    // MARK: Bots that are away

    /// A bot archived or suspended until someone unsuspends it keeps its tasks, but no list shows them until it is
    /// back; a bot suspended until a time keeps showing them.
    @MainActor
    func testTasksOfArchivedAndIndefinitelySuspendedBotsStayOutUntilTheyAreBack() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let linus = try f.runtime.agent("Linus")
        _ = try f.repository.addTask(agentID: f.a.id, title: "Ada's task", conversationID: f.directA.id)
        _ = try f.repository.addTask(agentID: f.b.id, title: "Grace's task", conversationID: f.directB.id)
        _ = try f.repository.addTask(agentID: linus.id, title: "Linus's task")
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        defer { store.stopMonitoring() }

        func assertShown(_ titles: Set<String>, bots: Set<String>, line: UInt = #line) {
            XCTAssertEqual(Set(store.taskBoardEntries.map(\.task.title)), titles, "Tasks window", line: line)
            XCTAssertEqual(TaskBoard().summary(of: store.taskBoardEntries).open, titles.count, "Open count", line: line)
            XCTAssertEqual(Set(store.taskBoardAgents.map(\.displayName)).intersection(["Ada", "Grace", "Linus"]), bots,
                           "Bot menu", line: line)
            XCTAssertEqual(Set(store.openTasks(waitingOnMeOnly: false).map(\.task.title)), titles, "Sidebar", line: line)
        }

        assertShown(["Ada's task", "Grace's task", "Linus's task"], bots: ["Ada", "Grace", "Linus"])

        XCTAssertTrue(store.setArchived(true, agentID: f.a.id))
        store.setSuspended(until: AgentRecord.indefinitely, agentID: f.b.id)
        store.setSuspended(until: Date().addingTimeInterval(3600), agentID: linus.id)
        assertShown(["Linus's task"], bots: ["Linus"])

        XCTAssertTrue(store.setArchived(false, agentID: f.a.id))
        store.setSuspended(until: nil, agentID: f.b.id)
        assertShown(["Ada's task", "Grace's task", "Linus's task"], bots: ["Ada", "Grace", "Linus"])
    }

    // MARK: Messages beside a task

    private func messages(_ count: Int, about task: AgentTask, at indices: Set<Int> = [], in conversation: UUID) -> [ChatMessage] {
        (0..<count).map { index in
            var message = ChatMessage(conversationID: conversation, author: index.isMultiple(of: 2) ? .user : .agent(alfred.id),
                                      body: "Message \(index)", createdAt: now.addingTimeInterval(Double(index) * 60),
                                      delivery: .delivered)
            if indices.contains(index) { message.task = TaskReference(task, agentID: alfred.id) }
            return message
        }
    }

    func testMessagesShowAroundTheLatestOneAboutTheTask() {
        let task = entry("Book the venue", alfred, hoursAgo: 1).task
        let conversation = directs["Alfred"]!
        var all = messages(10, about: task, at: [2, 6], in: conversation)
        // Notices are not messages anyone wrote, so they take no place.
        all.insert(ChatMessage(conversationID: conversation, author: .system, body: "Alfred joined", delivery: .delivered), at: 6)

        let excerpt = TaskMessageExcerpt(task: task, in: all)
        XCTAssertEqual(excerpt.messages.map(\.body), ["Message 4", "Message 5", "Message 6", "Message 7", "Message 8", "Message 9"])
        XCTAssertEqual(excerpt.pinnedID, all.first { $0.body == "Message 6" }?.id)
    }

    func testMessagesAroundTheTaskStopAtTheConversationsEnds() {
        let task = entry("Book the venue", alfred, hoursAgo: 1).task
        let all = messages(3, about: task, at: [0], in: directs["Alfred"]!)
        let excerpt = TaskMessageExcerpt(task: task, in: all)
        XCTAssertEqual(excerpt.messages.map(\.body), ["Message 0", "Message 1", "Message 2"])
        XCTAssertEqual(excerpt.pinnedID, all[0].id)
    }

    func testWithoutAMessageAboutTheTaskTheLatestShow() {
        let task = entry("Book the venue", alfred, hoursAgo: 1).task
        let other = entry("Tidy the notes", alfred, hoursAgo: 1).task
        // A message about another task does not count.
        let excerpt = TaskMessageExcerpt(task: task, in: messages(8, about: other, at: [7], in: directs["Alfred"]!))
        XCTAssertEqual(excerpt.messages.map(\.body), ["Message 4", "Message 5", "Message 6", "Message 7"])
        XCTAssertNil(excerpt.pinnedID)
    }

    /// The message the bot pointed the task to is the one set apart, over the latest written about it.
    func testMessagesShowAroundTheOneTheTaskIsAbout() {
        var task = entry("Book the venue", alfred, hoursAgo: 1).task
        let all = messages(12, about: task, at: [9], in: directs["Alfred"]!)
        task.messageID = all[3].id
        let excerpt = TaskMessageExcerpt(task: task, in: all)
        XCTAssertEqual(excerpt.messages.map(\.body), ["Message 1", "Message 2", "Message 3", "Message 4", "Message 5", "Message 6"])
        XCTAssertEqual(excerpt.pinnedID, all[3].id)

        // Once that message is gone, the latest about the task is.
        task.messageID = UUID()
        XCTAssertEqual(TaskMessageExcerpt(task: task, in: all).pinnedID, all[9].id)
    }

    func testMessageTextDrawsItsMarkdown() {
        let message = ChatMessage(conversationID: directs["Alfred"]!, author: .agent(alfred.id),
                                  body: "**Release 61 (#9745)** is ready", delivery: .delivered)
        let text = TaskMessageExcerpt.text(of: message)
        XCTAssertEqual(String(text.characters), "Release 61 (#9745) is ready")
        XCTAssertTrue(text.runs.contains { run in
            run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
                && String(text[run.range].characters) == "Release 61 (#9745)"
        })
    }

    // MARK: Opening a task

    /// Opening a task from the Tasks window lands on the message it is about, which is only in its own conversation.
    func testOpeningATaskLandsOnItsMessageInItsOwnConversation() {
        var opened: [(UUID, UUID?)] = []
        func open(_ entry: TaskBoardEntry) { entry.open { opened.append(($0, $1)) } }
        let message = UUID()
        var task = AgentTask(title: "Book the venue", conversationID: offsite, createdAt: now, messageID: message)
        open(TaskBoardEntry(agent: alfred, task: task, conversationID: offsite, conversationTitle: "Offsite", place: .thisMac))
        // A task whose own conversation is not here opens the bot's, where its message is not.
        open(TaskBoardEntry(agent: alfred, task: task, conversationID: directs["Alfred"]!, conversationTitle: "Alfred", place: .thisMac))
        task.messageID = nil
        open(TaskBoardEntry(agent: alfred, task: task, conversationID: offsite, conversationTitle: "Offsite", place: .thisMac))
        open(TaskBoardEntry(agent: alfred, task: task, conversationID: nil, conversationTitle: "Alfred", place: .thisMac))
        XCTAssertEqual(opened.map(\.0), [offsite, directs["Alfred"]!, offsite])
        XCTAssertEqual(opened.map(\.1), [message, nil, nil])
    }

    /// Opening a task from the sidebar or the Tasks window shows its conversation at the message the task is about, tinted
    /// for a moment; a task pointing to none, or to a message that is gone, opens where the conversation was.
    @MainActor
    func testOpeningATaskShowsTheMessageItIsAbout() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        let sent = try (0..<3).map { try f.repository.sendUserMessage(conversationID: f.directA.id, body: "Message \($0)") }
        f.store.refreshTranscripts()
        let task = try f.repository.addTask(agentID: f.a.id, title: "Book the venue", conversationID: f.directA.id, messageID: sent[1].id)

        f.store.openConversation(for: task, of: f.a.id)
        XCTAssertEqual(f.store.selectedConversationID, f.directA.id)
        XCTAssertEqual(f.store.transcriptViewport(for: f.directA), TranscriptViewport(isAtBottom: false, messageID: sent[1].id))
        XCTAssertEqual(f.store.highlightedMessageID, sent[1].id)

        // From the Tasks window.
        f.store.selectedConversationID = f.directB.id
        f.store.openNotification(conversationID: f.directA.id, messageID: sent[0].id, highlights: true)
        XCTAssertEqual(f.store.selectedConversationID, f.directA.id)
        XCTAssertEqual(f.store.transcriptViewport(for: f.directA), TranscriptViewport(isAtBottom: false, messageID: sent[0].id))
        XCTAssertEqual(f.store.highlightedMessageID, sent[0].id)

        // A notification shows its message without the tint.
        f.store.highlightedMessageID = nil
        f.store.openNotification(conversationID: f.directA.id, messageID: sent[1].id)
        XCTAssertNil(f.store.highlightedMessageID)

        f.store.saveTranscriptViewport(TranscriptViewport(), for: f.directA.id)
        let notes = try f.repository.addTask(agentID: f.a.id, title: "Tidy the notes", conversationID: f.directA.id)
        for other in [notes, AgentTask(title: "Gone", conversationID: f.directA.id, createdAt: now, messageID: UUID())] {
            f.store.openConversation(for: other, of: f.a.id)
            XCTAssertEqual(f.store.selectedConversationID, f.directA.id, other.title)
            XCTAssertEqual(f.store.transcriptViewport(for: f.directA), TranscriptViewport(), other.title)
            XCTAssertNil(f.store.highlightedMessageID, other.title)
        }
    }

    // MARK: The list's width

    func testListKeepsItsWidthWithinTheWindow() {
        // The width the person dragged to, whatever the list shows.
        XCTAssertEqual(TaskListWidth.shown(520, in: 1_100), 520)
        // A narrower window leaves the task its room, and never squeezes the list below its least.
        XCTAssertEqual(TaskListWidth.shown(520, in: 800), 460)
        XCTAssertEqual(TaskListWidth.shown(200, in: 1_100), TaskListWidth.minimum)
        XCTAssertEqual(TaskListWidth.shown(900, in: 600), TaskListWidth.minimum)
    }
}
