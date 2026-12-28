// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class TaskListFilterTests: XCTestCase {
    func testSidebarDefaultsToTasksWaitingOnMe() {
        XCTAssertEqual(TaskListFilter.standard, .waitingOnMe)
    }

    /// Any app's rows of tasks, such as a Windows PC's own bots with a Hub's, list as a Hub's do: those waiting on the
    /// person first, then by priority, then the most recently changed; Waiting on Me keeps only the first, Hidden none.
    func testListsAnyRowsOfTasksWaitingOnThePersonFirst() {
        func task(_ title: String, waiting: LinkTask.Waiting? = nil, priority: LinkTask.Priority? = nil, _ updated: TimeInterval) -> LinkTask {
            LinkTask(id: UUID(), title: title, state: waiting == nil ? .open : .waiting, waitingOn: waiting, conversationID: UUID(),
                     updatedAt: Date(timeIntervalSince1970: updated), priority: priority)
        }
        let rows = [("PC", task("Tidy up", priority: .low, 6)), ("Hub", task("Approve the plan", waiting: .you, 4)),
                    ("PC", task("Ask Bram", waiting: .bot(UUID()), 7)), ("Hub", task("Fix the build", priority: .high, 1)),
                    ("PC", task("Sign the form", waiting: .you, priority: .high, 2))]

        XCTAssertEqual(TaskListFilter.allOpen.list(rows) { $0.1 }.map(\.1.title),
                       ["Sign the form", "Approve the plan", "Fix the build", "Ask Bram", "Tidy up"])
        XCTAssertEqual(TaskListFilter.waitingOnMe.list(rows) { $0.1 }.map(\.0), ["PC", "Hub"])
        XCTAssertTrue(TaskListFilter.hidden.list(rows) { $0.1 }.isEmpty)
        XCTAssertEqual(TaskListFilter.collapsedCount, 5)
    }
}
