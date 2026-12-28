// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// Which of the bots' tasks the conversation list shows above the conversations, if any.
public enum TaskListFilter: String, CaseIterable, Identifiable, Sendable {
    case hidden, waitingOnMe, allOpen

    public static let key = "sidebarTasks"
    public static let standard = Self.waitingOnMe
    /// How many tasks the conversation list shows before Show All.
    public static let collapsedCount = 5
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .hidden: "Hidden"
        case .waitingOnMe: "Waiting on Me"
        case .allOpen: "All Open"
        }
    }

    /// As a menu item that switches to it.
    public var menuName: String {
        switch self {
        case .hidden: "Hide Tasks"
        case .waitingOnMe: "Show Tasks Waiting on Me"
        case .allOpen: "Show All Open Tasks"
        }
    }

    /// The rows whose tasks it shows, of any app's tasks: those waiting on the person first, then by priority, then the
    /// most recently changed.
    public func list<Row>(_ rows: [Row], task: (Row) -> LinkTask) -> [Row] {
        func waitsOnYou(_ row: Row) -> Bool { task(row).state == .waiting && task(row).waitingOn == .you }
        guard self != .hidden else { return [] }
        let shown = self == .waitingOnMe ? rows.filter(waitsOnYou) : rows
        return shown.sorted { lhs, rhs in
            let left = waitsOnYou(lhs), right = waitsOnYou(rhs)
            return left != right ? left : LinkTask.precedes(task(lhs), task(rhs))
        }
    }
}

/// The messages shown with a task, in every app: a few on each side of the one its bot pointed it to, which opening it
/// lands on, or else of the latest one written about it, or the conversation's last few when there is neither.
public enum TaskExcerpt {
    public static let before = 2, after = 3, latest = 4

    /// `messages` leaves out the app's own notices first. `pinned` is the message the task is about, shown set apart
    /// from the others; nil when the conversation has none.
    public static func around<Message>(_ messages: [Message], task: UUID, message: UUID?, id: (Message) -> UUID,
                                       about: (Message) -> UUID?) -> (messages: [Message], pinned: UUID?) {
        guard let index = messages.lastIndex(where: { id($0) == message }) ?? messages.lastIndex(where: { about($0) == task }) else {
            return (Array(messages.suffix(latest)), nil)
        }
        return (Array(messages[max(0, index - before)...min(messages.count - 1, index + after)]), id(messages[index]))
    }
}
