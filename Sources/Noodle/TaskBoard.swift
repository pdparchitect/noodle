import Foundation
import NoodleCore

/// Where a bot runs, as the Tasks window groups by it: this Mac, or a joined Noodle Hub or Server.
enum TaskPlace: Hashable, Sendable {
    case thisMac
    /// `id` tells two Hubs with the same name apart.
    case hub(id: String, name: String)

    var name: String {
        switch self {
        case .thisMac: "This Mac"
        case .hub(_, let name): name
        }
    }
}

/// One task as the Tasks window lists it, with what it is shown and grouped by.
struct TaskBoardEntry: Identifiable, Hashable {
    let agent: AgentRecord
    let task: AgentTask
    /// Its own conversation, or else the bot's direct one; nil when neither is here.
    let conversationID: UUID?
    let conversationTitle: String
    let place: TaskPlace

    var id: UUID { task.id }
    var isWaitingOnMe: Bool { task.state == .waiting && task.waitingOn == .user }

    /// Opens its conversation at the message the task is about; that message is only in the task's own conversation.
    func open(with openConversation: (_ conversationID: UUID, _ messageID: UUID?) -> Void) {
        guard let conversationID else { return }
        openConversation(conversationID, conversationID == task.conversationID ? task.messageID : nil)
    }
}

enum TaskGrouping: String, CaseIterable, Identifiable {
    case conversation = "Conversation", bot = "Bot", place = "Place", state = "State"

    static let key = "tasksWindowGrouping"
    var id: String { rawValue }
}

/// Which tasks the Tasks window lists by their state.
enum TaskStateFilter: String, CaseIterable, Identifiable {
    case allOpen, waitingOnMe, inProgress, waiting, done, dropped, all

    static let key = "tasksWindowState"
    var id: String { rawValue }

    var name: String {
        switch self {
        case .allOpen: "All Open"
        case .waitingOnMe: "Waiting on Me"
        case .inProgress: "In Progress"
        case .waiting: "Waiting"
        case .done: "Done"
        case .dropped: "Dropped"
        case .all: "All Tasks"
        }
    }

    func includes(_ task: AgentTask) -> Bool {
        switch self {
        case .allOpen: !task.state.isFinished
        case .waitingOnMe: task.state == .waiting && task.waitingOn == .user
        case .inProgress: task.state == .open
        case .waiting: task.state == .waiting
        case .done: task.state == .done
        case .dropped: task.state == .dropped
        case .all: true
        }
    }
}

/// What the Tasks window shows of every bot's tasks: the counts at the top, and the tasks the
/// toolbar's choices leave, in sections, the most important first.
struct TaskBoard: Equatable {
    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let entries: [TaskBoardEntry]
    }

    struct Summary: Equatable {
        var open = 0, waitingOnMe = 0, waitingOnOthers = 0, doneThisWeek = 0
    }

    var grouping = TaskGrouping.conversation
    var state = TaskStateFilter.allOpen
    /// Only this bot's tasks; nil for every bot.
    var agentID: UUID?
    /// Words in a task's title or note.
    var search = ""

    /// The tasks of the chosen bot that match the search, whatever their state.
    func matching(_ entries: [TaskBoardEntry]) -> [TaskBoardEntry] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            (agentID == nil || entry.agent.id == agentID)
                && (term.isEmpty || entry.task.title.localizedStandardContains(term)
                    || entry.task.note?.localizedStandardContains(term) == true)
        }
    }

    /// Counts over the matching tasks, so they follow the bot and search but not the state shown.
    func summary(of entries: [TaskBoardEntry], now: Date = Date()) -> Summary {
        var summary = Summary()
        for entry in matching(entries) {
            let task = entry.task
            if !task.state.isFinished { summary.open += 1 }
            if task.state == .waiting {
                if entry.isWaitingOnMe { summary.waitingOnMe += 1 } else { summary.waitingOnOthers += 1 }
            }
            if task.state == .done, now.timeIntervalSince(task.updatedAt) < 7 * 86_400 { summary.doneThisWeek += 1 }
        }
        return summary
    }

    /// The matching tasks in the chosen state, grouped. Within a section the higher priority comes first, then
    /// the more recently changed. Sections by state keep a fixed order, This Mac comes before the Hubs, and
    /// other sections follow their first task.
    func sections(_ entries: [TaskBoardEntry]) -> [Section] {
        let shown = matching(entries).filter { state.includes($0.task) }.sorted(by: Self.precedes)
        var order: [String] = []
        var grouped: [String: (title: String, rank: Int, entries: [TaskBoardEntry])] = [:]
        for entry in shown {
            let key = self.key(of: entry)
            if grouped[key.id] == nil {
                order.append(key.id)
                grouped[key.id] = (key.title, key.rank, [])
            }
            grouped[key.id]?.entries.append(entry)
        }
        let sections = order.map { id in Section(id: id, title: grouped[id]!.title, entries: grouped[id]!.entries) }
        guard grouping == .state || grouping == .place else { return sections }
        return sections.enumerated().sorted { a, b in
            let (rankA, rankB) = (grouped[a.element.id]!.rank, grouped[b.element.id]!.rank)
            if rankA != rankB { return rankA < rankB }
            if grouping == .place, a.element.title != b.element.title {
                return a.element.title.localizedStandardCompare(b.element.title) == .orderedAscending
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// High before normal before low, then the most recently changed, then by title so the order is stable.
    static func precedes(_ a: TaskBoardEntry, _ b: TaskBoardEntry) -> Bool {
        let (rankA, rankB) = (rank(a.task.rank), rank(b.task.rank))
        if rankA != rankB { return rankA < rankB }
        if a.task.updatedAt != b.task.updatedAt { return a.task.updatedAt > b.task.updatedAt }
        if a.task.title != b.task.title { return a.task.title.localizedStandardCompare(b.task.title) == .orderedAscending }
        return a.task.id.uuidString < b.task.id.uuidString
    }

    private static func rank(_ priority: AgentTask.Priority) -> Int {
        switch priority {
        case .high: 0
        case .normal: 1
        case .low: 2
        }
    }

    /// The section a task goes in, and where that section sorts when the grouping has a fixed order.
    private func key(of entry: TaskBoardEntry) -> (id: String, title: String, rank: Int) {
        switch grouping {
        case .conversation:
            return (entry.conversationID?.uuidString ?? "bot-\(entry.agent.id.uuidString)", entry.conversationTitle, 0)
        case .bot:
            return (entry.agent.id.uuidString, entry.agent.displayName, 0)
        case .place:
            switch entry.place {
            case .thisMac: return ("this-mac", entry.place.name, 0)
            case .hub(let id, let name): return ("hub-\(id)", name, 1)
            }
        case .state:
            let task = entry.task
            switch task.state {
            case .waiting where entry.isWaitingOnMe: return ("waiting-on-me", "Waiting on Me", 0)
            case .open: return ("in-progress", "In Progress", 1)
            case .waiting: return ("waiting-on-others", "Waiting on Others", 2)
            case .done: return ("done", "Done", 3)
            case .dropped: return ("dropped", "Dropped", 4)
            }
        }
    }
}

/// The messages the Tasks window shows with a task: a few on each side of the one its bot pointed it to, which opening
/// it lands on, or else of the latest one written about it, or the conversation's last few when there is neither.
struct TaskMessageExcerpt: Equatable {
    static let before = 2, after = 3, latest = 4

    let messages: [ChatMessage]
    /// The message the task is about, shown set apart from the others; nil when the conversation has none.
    let pinnedID: UUID?

    init(task: AgentTask, in conversation: [ChatMessage]) {
        let shown = conversation.filter { $0.author != .system }
        if let index = shown.lastIndex(where: { $0.id == task.messageID }) ?? shown.lastIndex(where: { $0.task?.id == task.id }) {
            messages = Array(shown[max(0, index - Self.before)...min(shown.count - 1, index + Self.after)])
            pinnedID = shown[index].id
        } else {
            messages = Array(shown.suffix(Self.latest))
            pinnedID = nil
        }
    }

    /// A message's text with its Markdown drawn, as its conversation shows it.
    static func text(of message: ChatMessage) -> AttributedString { MessageMarkdownCache.shared.render(message) }
}

/// How wide the Tasks window's list is: the width the person last dragged it to, whatever the list shows, within
/// what leaves the selected task room beside it.
enum TaskListWidth {
    static let key = "tasksWindowListWidth"
    static let ideal = 420.0, minimum = 320.0, detailMinimum = 340.0

    /// `stored` fitted to a split `total` points wide; the stored width itself stays for when the window widens again.
    static func shown(_ stored: Double, in total: Double) -> Double {
        max(minimum, min(stored, total - detailMinimum))
    }
}
