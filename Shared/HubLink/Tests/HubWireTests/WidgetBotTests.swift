// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubWire
import XCTest

final class WidgetBotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var bot: LinkBot {
        LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Ada", provider: "test"),
                createdAt: now, phase: .working, status: "Reviewing", statusSetAt: now)
    }

    func testFourExplicitRequestsOnlyAndRouting() throws {
        var b = bot
        let thread = UUID(), message = UUID()
        b.tasks = [.init(id: UUID(), title: "Pick a day", state: .waiting, waitingOn: .bot(UUID()),
                         conversationID: thread, updatedAt: now, messageID: message)]
        XCTAssertNil(b.waitingForYou)
        b.tasks[0].waitingOn = .you
        XCTAssertEqual(b.waitingForYou?.kind, .task)
        XCTAssertEqual(b.waitingForYou?.conversationID, thread)
        XCTAssertEqual(b.waitingForYou?.messageID, message)
        b.tasks = []
        b.approvals = [.init(id: UUID(), conversationID: thread, providerTitle: "", tool: "Send", input: "secret",
                             reason: "", createdAt: now)]
        XCTAssertEqual(b.waitingForYou?.kind, .approval)
        XCTAssertEqual(b.waitingForYou?.conversationID, thread)
        b.approvals = []
        b.shares = [.init(id: UUID(), requested: true, items: [.init(name: "secret", kind: .secret)], state: .waiting, createdAt: now)]
        XCTAssertEqual(b.waitingForYou?.kind, .share)
        b.shares[0].state = .used
        XCTAssertNil(b.waitingForYou)
        b.permissionQuestions = [.init(id: UUID(), title: "Camera", text: "secret", macOnly: true)]
        XCTAssertEqual(b.waitingForYou?.kind, .permission)
        let row = try XCTUnwrap(LinkWidgetBot(bot: b, latest: nil, unread: true))
        XCTAssertTrue(row.unread && row.working)
        let locked = row.shown(heardAt: now, now: now, privateDetails: false)
        XCTAssertNil(locked.status)
        XCTAssertNil(locked.waiting?.title)
        XCTAssertNotNil(locked.waiting)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains("secret"))
        b.owner = "Alex"
        XCTAssertNil(b.waitingForYou)
        XCTAssertNil(LinkWidgetBot(bot: b, latest: nil, unread: false)?.status)
        b.archivedAt = now
        XCTAssertNil(LinkWidgetBot(bot: b, latest: nil, unread: false))
    }

    func testOneHubStaleAndAnotherFreshAcrossSpace() throws {
        var b = bot
        b.statusStaleAt = now.addingTimeInterval(10)
        let row = try XCTUnwrap(LinkWidgetBot(bot: b, latest: now, unread: true))
        let later = now.addingTimeInterval(LinkWidgetBot.workingLifetime)
        let old = row.shown(heardAt: now, now: later, privateDetails: true)
        XCTAssertNil(old.status)
        XCTAssertFalse(old.working)
        XCTAssertTrue(old.unread)
        var fresh = row.shown(heardAt: later, now: later, privateDetails: true)
        fresh.latest = .distantPast
        var idle = old
        idle.latest = later
        b.shares = [.init(id: UUID(), requested: true, items: [], state: .waiting, createdAt: now)]
        let waiting = try XCTUnwrap(LinkWidgetBot(bot: b, latest: .distantPast, unread: false))
        XCTAssertNotNil(waiting.shown(heardAt: now, now: later, privateDetails: true).waiting)
        XCTAssertEqual([old, fresh, idle, waiting].sorted(by: LinkWidgetBot.latestFirst), [waiting, fresh, idle, old])
    }
}
