// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import Noodle
import NoodleCore

@MainActor
final class StoreTaskTests: XCTestCase {
    func testTasksFollowTheShownSpace() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        _ = try f.repository.addTask(agentID: f.a.id, title: "A's task", conversationID: f.directA.id)
        _ = try f.repository.addTask(agentID: f.b.id, title: "B's task")
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        XCTAssertEqual(Set(store.openTasks(waitingOnMeOnly: false).map(\.task.title)), ["A's task", "B's task"])

        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        store.setMember(true, of: space.id, conversationID: f.directA.id)
        XCTAssertEqual(store.openTasks(waitingOnMeOnly: false).map(\.task.title), ["A's task"])

        // A task without a conversation goes with its bot's own.
        store.setMember(true, of: space.id, conversationID: f.directB.id)
        XCTAssertEqual(Set(store.openTasks(waitingOnMeOnly: false).map(\.task.title)), ["A's task", "B's task"])

        store.showSpace(nil)
        XCTAssertEqual(store.openTasks(waitingOnMeOnly: false).count, 2)
    }

    /// A space lists only the held calls whose conversation is in it, by the rule tasks go by, and counts the others;
    /// calls of bots outside the space used to show in it.
    func testHeldCallsFollowTheShownSpace() throws {
        let f = try StoreFixture()
        defer { f.cleanUp() }
        UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: NoodleStore.spaceKey) }
        let group = try f.group()
        func call(_ tool: String, in conversation: UUID?) -> AgentApproval {
            AgentApproval(conversationID: conversation, provider: "linear", providerTitle: "Linear", tool: tool, input: "{}",
                          reason: "r", createdAt: Date())
        }
        _ = try f.repository.replaceApprovals(agentID: f.a.id, with: [call("ada_direct", in: f.directA.id), call("ada_in_group", in: group.id)])
        _ = try f.repository.replaceApprovals(agentID: f.b.id, with: [call("grace_unnamed", in: nil)])
        let store = NoodleStore(repository: f.repository, runtime: f.runtime.runtime, connectsServices: false)
        func check(_ tools: Set<String>, elsewhere: Int, line: UInt = #line) {
            let listed = store.approvals.groups(store.agents, holds: { store.spaceHoldsCall($0, of: $1) })
            XCTAssertEqual(Set(listed.shown.map(\.tool)), tools, line: line)
            XCTAssertEqual(listed.elsewhere, elsewhere, line: line)
        }
        check(["ada_direct", "ada_in_group", "grace_unnamed"], elsewhere: 0)

        let space = try XCTUnwrap(store.addSpace(named: "Work"))
        check([], elsewhere: 3)
        store.setMember(true, of: space.id, conversationID: f.directA.id)
        check(["ada_direct"], elsewhere: 2)

        // A call that names no conversation goes with its bot's own.
        store.setMember(true, of: space.id, conversationID: f.directB.id)
        check(["ada_direct", "grace_unnamed"], elsewhere: 1)

        store.showSpace(nil)
        check(["ada_direct", "ada_in_group", "grace_unnamed"], elsewhere: 0)
    }
}
