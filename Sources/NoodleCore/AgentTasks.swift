// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation

/// A piece of work a bot keeps through Messenger, so its person can see what it is doing and
/// what it waits on. Only the bot that owns a task changes it; anyone else answers in its thread.
public struct AgentTask: Codable, Hashable, Identifiable, Sendable {
    public enum State: String, Codable, CaseIterable, Sendable {
        case open, waiting, done, dropped

        public var isFinished: Bool { self == .done || self == .dropped }
    }

    /// How much a task matters next to the bot's others. Tasks from before priorities, and those the bot
    /// never ranked, are normal.
    public enum Priority: String, Codable, CaseIterable, Sendable {
        case high, normal, low

        /// A value from a newer version reads as normal rather than losing the whole task list.
        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .normal
        }
    }

    public let id: UUID
    public var title: String
    public var state: State
    /// The thread the work came from; nil for work of the bot's own, such as a standing assignment.
    public let conversationID: UUID?
    /// Who a waiting task waits on: the person, or another bot in its thread. Nil while waiting
    /// on something outside Noodle, and whenever the task is not waiting.
    public var waitingOn: MessageAuthor?
    public var note: String?
    public let createdAt: Date
    public var updatedAt: Date
    /// Nil for normal, so a task the bot never ranked is stored as before priorities.
    public var priority: Priority?
    /// The message in its conversation the task is about, such as the request it came from or the question it waits
    /// on, where opening the task lands. Nil when the bot points to none, as before tasks could.
    public var messageID: UUID?

    public init(id: UUID = UUID(), title: String, state: State = .open, conversationID: UUID? = nil,
                waitingOn: MessageAuthor? = nil, note: String? = nil, createdAt: Date, updatedAt: Date? = nil,
                priority: Priority? = nil, messageID: UUID? = nil) {
        self.id = id; self.title = title; self.state = state; self.conversationID = conversationID
        self.waitingOn = waitingOn; self.note = note; self.createdAt = createdAt; self.updatedAt = updatedAt ?? createdAt
        self.priority = priority == .normal ? nil : priority; self.messageID = messageID
    }

    /// Normal when the bot never ranked it.
    public var rank: Priority { priority ?? .normal }
}

/// Which task a person's message is about, so the bot that owns it knows what to move on.
public struct TaskReference: Codable, Hashable, Sendable {
    public let id: UUID
    public let agentID: UUID
    public let title: String

    public init(id: UUID, agentID: UUID, title: String) { self.id = id; self.agentID = agentID; self.title = title }
    public init(_ task: AgentTask, agentID: UUID) { self.init(id: task.id, agentID: agentID, title: task.title) }
}

/// What `--list-tasks` returns: the bot's own tasks, and other bots' tasks waiting on it.
public struct AgentTaskList: Codable, Hashable, Sendable {
    public struct Waiting: Codable, Hashable, Sendable {
        public let ownerID: UUID
        public let ownerName: String
        public let task: AgentTask
    }

    public let mine: [AgentTask]
    public let waitingOnMe: [Waiting]
}

public enum AgentTaskLimits {
    /// Open and waiting tasks one bot can have, so a runaway bot cannot flood the list.
    public static let open = 50
    public static let titleLength = 120
    public static let noteLength = 300
    /// How long a done or dropped task stays visible.
    public static let finishedKept: TimeInterval = 7 * 86_400
}

/// A bot's old tasks, handed to it while it is idle so it finishes or drops those that no longer hold.
public struct AgentTaskReview: Equatable, Sendable {
    public let agentID: UUID
    /// The tasks it was given; one it keeps comes up again only after another `oldAfter`.
    public let taskIDs: [UUID]
    /// Left for the bot as a wake's note.
    public let note: String

    /// How long a task goes without a change, or since its last review, before it counts as old.
    public static let oldAfter: TimeInterval = 2 * 86_400
    /// At once, the oldest first; the rest wait for the next review.
    static let most = 20

    /// How many days apart a bot's reviews are, as Settings offers them, with the one chosen; 0 is off.
    public static func dayOptions(with chosen: Int) -> [Int] { Set([0, 1, 2, 3, 7, chosen]).sorted() }

    public static func dayName(_ days: Int) -> String {
        switch days {
        case 0: "Off"
        case 1: "Every day"
        case 7: "Every week"
        default: "Every \(days) days"
        }
    }
}

struct AgentTaskError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

extension WorkspaceRepository {
    public func addTask(agentID: UUID, title rawTitle: String, conversationID: UUID? = nil, messageID: UUID? = nil,
                        note rawNote: String? = nil, priority: AgentTask.Priority? = nil, now: Date = Date()) throws -> AgentTask {
        let title = try Self.taskTitle(rawTitle)
        let note = try Self.taskNote(rawNote)
        // Also checks the bot is in the thread.
        if let conversationID { _ = try participantRoster(for: agentID, conversationID: conversationID) }
        try checkMessage(messageID, in: conversationID)
        return try updateTasks(agentID: agentID, now: now) { tasks in
            guard tasks.filter({ !$0.state.isFinished }).count < AgentTaskLimits.open else {
                throw AgentTaskError("You already have \(AgentTaskLimits.open) open tasks. Mark finished ones done or dropped with --update-task first.")
            }
            let task = AgentTask(title: title, conversationID: conversationID, note: note, createdAt: Self.wholeSeconds(now),
                                 priority: priority, messageID: messageID)
            tasks.append(task)
            return task
        }
    }

    /// Giving a state or `waitingOn` sets who the task waits on afresh: `waitingOn` goes only with
    /// `.waiting`, and leaving waiting forgets it. A nil `note` keeps the note, an empty one removes it; a nil
    /// `priority` or `messageID` keeps the one the task has.
    public func updateTask(agentID: UUID, id: UUID, state: AgentTask.State? = nil, waitingOn: MessageAuthor? = nil,
                           title rawTitle: String? = nil, note rawNote: String? = nil, priority: AgentTask.Priority? = nil,
                           messageID: UUID? = nil, now: Date = Date()) throws -> AgentTask {
        let title = try rawTitle.map(Self.taskTitle)
        let note = try rawNote.map { try Self.taskNote($0) ?? "" }
        let current = try loadTasks(agentID: agentID).first { $0.id == id }
        guard let current else { throw AgentTaskError("You have no task with that ID. Use --list-tasks to see your tasks.") }
        let newState = state ?? current.state
        if waitingOn != nil {
            guard newState == .waiting else { throw AgentTaskError("--on names who a waiting task waits on; use it with --state waiting.") }
            try checkWaitingOn(waitingOn, agentID: agentID, conversationID: current.conversationID)
        }
        try checkMessage(messageID, in: current.conversationID)
        return try updateTasks(agentID: agentID, now: now) { tasks in
            guard let index = tasks.firstIndex(where: { $0.id == id }) else {
                throw AgentTaskError("You have no task with that ID. Use --list-tasks to see your tasks.")
            }
            var task = tasks[index]
            if let title { task.title = title }
            if let note { task.note = note.isEmpty ? nil : note }
            if let priority { task.priority = priority == .normal ? nil : priority }
            if let messageID { task.messageID = messageID }
            if state != nil || waitingOn != nil { task.waitingOn = newState == .waiting ? waitingOn : nil }
            task.state = newState
            task.updatedAt = Self.wholeSeconds(now)
            tasks[index] = task
            return task
        }
    }

    public func listTasks(agentID: UUID, now: Date = Date()) throws -> AgentTaskList {
        let mine = try currentTasks(agentID: agentID, now: now)
        let waiting = try loadAgents().filter { $0.id != agentID }.flatMap { owner in
            ((try? loadTasks(agentID: owner.id)) ?? [])
                .filter { $0.state == .waiting && $0.waitingOn == .agent(agentID) }
                .map { AgentTaskList.Waiting(ownerID: owner.id, ownerName: owner.displayName, task: $0) }
        }
        return AgentTaskList(mine: mine, waitingOnMe: waiting)
    }

    /// The bot's tasks, oldest first, once finished ones past their week are cleared.
    public func currentTasks(agentID: UUID, now: Date = Date()) throws -> [AgentTask] {
        // Every listing asks for every bot, so the lock is taken only once there is something to clear.
        if let tasks = try? loadTasks(agentID: agentID), tasks.allSatisfy({ isKept($0, now: now) }) { return tasks }
        return try updateTasks(agentID: agentID, now: now) { $0 }
    }

    private func isKept(_ task: AgentTask, now: Date) -> Bool {
        (task.conversationID.map(hasConversation) ?? true)
            && !(task.state.isFinished && now.timeIntervalSince(task.updatedAt) > AgentTaskLimits.finishedKept)
    }

    /// Puts a copy of a bot's tasks in place, as a Hub lists them for a bot it runs. Returns whether they changed.
    @discardableResult
    public func replaceTasks(agentID: UUID, with tasks: [AgentTask], now: Date = Date()) throws -> Bool {
        try updateTasks(agentID: agentID, now: now) { current in
            defer { current = tasks }
            return current != tasks
        }
    }

    /// The bot's tasks as stored, oldest first, without clearing anything.
    public func loadTasks(agentID: UUID) throws -> [AgentTask] {
        try taskRecords.value(ofFile: tasksURL(agentID: agentID).path) { try readTasks(agentID: agentID) } ?? []
    }

    /// From the file itself, never what is remembered: a change builds on it, so one missed here would be lost for good.
    private func readTasks(agentID: UUID) throws -> [AgentTask] {
        let url = tasksURL(agentID: agentID)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([AgentTask].self, from: Data(contentsOf: url))
    }

    /// The review for the first of these bots that has old tasks. `reviewed` says when a task was last looked at.
    public func taskReview(of agentIDs: [UUID], reviewed: [UUID: Date], now: Date) -> AgentTaskReview? {
        func lastLook(_ task: AgentTask) -> Date { max(task.updatedAt, reviewed[task.id] ?? .distantPast) }
        for id in agentIDs {
            let old = ((try? loadTasks(agentID: id)) ?? [])
                .filter { !$0.state.isFinished && now.timeIntervalSince(lastLook($0)) >= AgentTaskReview.oldAfter }
                .sorted { $0.updatedAt < $1.updatedAt }.prefix(AgentTaskReview.most)
            guard !old.isEmpty, let agents = try? loadAgents(), agents.first(where: { $0.id == id })?.showsTasks == true else { continue }
            let lines = old.map { task in
                let waits: String
                switch task.waitingOn {
                case .user?: waits = "waiting on your user"
                case .agent(let other)?:
                    let agent = agents.first { $0.id == other }
                    waits = "waiting on " + (agent.map { $0.archivedAt == nil ? $0.displayName : "\($0.displayName), who is archived" } ?? "a bot that is gone")
                default: waits = task.state.rawValue
                }
                return "- \(task.id): \(task.title) (\(waits), unchanged for \(Int(now.timeIntervalSince(task.updatedAt) / 86_400)) days)"
            }
            return AgentTaskReview(agentID: id, taskIDs: old.map(\.id), note: """
                Review these tasks of yours, which have not changed for a while. See --list-tasks for the rest of each:
                \(lines.joined(separator: "\n"))
                Decide for each whether it still holds. Mark it done or dropped, or correct its state or note; leave it unchanged if it is right as it is. \
                If it waits on your user, first look in its conversation for an answer. Only if it still matters and they have not been reminded lately, mention it again, with all such tasks in one message. \
                If it waits on another bot, ask that bot once in its conversation; drop the task if that bot is archived or gone. \
                This starts no new work. Do not report the review itself: if nothing changed, finish silently.
                """)
        }
        return nil
    }

    private func checkWaitingOn(_ author: MessageAuthor?, agentID: UUID, conversationID: UUID?) throws {
        guard case .agent(let other) = author else { return }
        guard other != agentID else { throw AgentTaskError("A task cannot wait on yourself.") }
        if let conversationID {
            guard try loadConversations().first(where: { $0.id == conversationID })?.participantIDs.contains(other) == true else {
                throw AgentTaskError("That bot is not in this task's conversation. Use --list-participants to see who is.")
            }
        } else {
            guard try loadAgents().contains(where: { $0.id == other }) else { throw WorkspaceError.missingAgent(other) }
        }
    }

    /// A task points only to a message in its own conversation.
    private func checkMessage(_ messageID: UUID?, in conversationID: UUID?) throws {
        guard let messageID else { return }
        guard let conversationID else {
            throw AgentTaskError("--message points to a message in the task's conversation; this task has none. Add the task with --conversation.")
        }
        guard try loadMessages(conversationID: conversationID).contains(where: { $0.id == messageID }) else {
            throw AgentTaskError("That message is not in this task's conversation. Use --list-messages to find it.")
        }
    }

    private static func taskTitle(_ raw: String) throws -> String {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= AgentTaskLimits.titleLength, !title.contains(where: \.isNewline) else {
            throw AgentTaskError("A task title is one line of at most \(AgentTaskLimits.titleLength) characters.")
        }
        return title
    }

    private static func taskNote(_ raw: String?) throws -> String? {
        guard let note = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
        guard note.count <= AgentTaskLimits.noteLength else {
            // How to shorten it too: told only the limit, a bot squeezes the spaces out instead.
            throw AgentTaskError("This note is \(note.count) characters; a task note is at most \(AgentTaskLimits.noteLength). "
                + "Say where the task stands in a sentence or two of plain words, and keep details in a file or the conversation.")
        }
        return note
    }

    /// As stored, so a task returned now equals the one listed later.
    private static func wholeSeconds(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }

    private func tasksURL(agentID: UUID) -> URL { storage(for: agentID).package.appendingPathComponent("tasks.json") }

    /// Messenger and the app change the file from different threads, so changes take a lock. Every
    /// change also clears finished tasks past their week and tasks whose thread is gone.
    private func updateTasks<Value>(agentID: UUID, now: Date, _ change: (inout [AgentTask]) throws -> Value) throws -> Value {
        let package = storage(for: agentID).package
        guard FileManager.default.fileExists(atPath: package.path) else { throw WorkspaceError.missingAgent(agentID) }
        let descriptor = systemOpen(package.appendingPathComponent(".tasks.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { systemClose(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(descriptor, LOCK_UN) }
        let original = try readTasks(agentID: agentID)
        var tasks = original.filter { isKept($0, now: now) }
        let value = try change(&tasks)
        if tasks != original {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try AtomicFile.write(encoder.encode(tasks), to: tasksURL(agentID: agentID))
        }
        return value
    }
}

extension AgentTask {
    /// Open tasks as every app lists them: those waiting on the person first, then the ones in progress, then those
    /// waiting on someone else, the most recently changed first within each. Bots that don't show their tasks, such
    /// as archived ones, are left out.
    public static func openList(_ tasks: [(agent: AgentRecord, tasks: [AgentTask])],
                                waitingOnMeOnly: Bool) -> [(agent: AgentRecord, task: AgentTask)] {
        func rank(_ task: AgentTask) -> Int { task.waitingOn == .user ? 0 : task.state == .open ? 1 : 2 }
        return tasks.filter { $0.agent.showsTasks }.flatMap { entry in
            entry.tasks.filter { waitingOnMeOnly ? $0.state == .waiting && $0.waitingOn == .user : !$0.state.isFinished }
                .map { (agent: entry.agent, task: $0) }
        }.sorted { (rank($0.task), $1.task.updatedAt) < (rank($1.task), $0.task.updatedAt) }
    }

    /// Where a task's conversation is: its own, or else the person's direct one with its bot.
    public func conversationID(in conversations: [BotConversation], agentID: UUID) -> UUID? {
        BotConversation.home(of: conversationID, agentID: agentID, in: conversations)
    }
}

extension BotConversation {
    /// Where something of a bot's is, such as a task or a held call: the conversation it names, or else the person's
    /// direct one with the bot.
    static func home(of id: UUID?, agentID: UUID, in conversations: [BotConversation]) -> UUID? {
        if let id, conversations.contains(where: { $0.id == id }) { return id }
        return conversations.first { $0.kind == .direct && $0.participantIDs == [agentID] }?.id
    }
}
