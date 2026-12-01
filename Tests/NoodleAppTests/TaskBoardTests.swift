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
}
