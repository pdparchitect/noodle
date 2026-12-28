// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import HubClient
import XCTest

/// What bots work with, as Noodle for Windows shows it: approvals, tasks, tool connections and being away.
extension ChatsTests {
    private func bot(approvals: [LinkApproval] = [], tasks: [LinkTask] = []) -> LinkBot {
        var bot = hub.bot()
        bot.approvals = approvals
        bot.tasks = tasks
        return bot
    }

    func testDecidingAnApprovalAsksTheHubAndTakesItOffTheList() async throws {
        let approval = LinkApproval(id: UUID(), conversationID: hub.conversationID, providerTitle: "Mail", tool: "send",
                                    input: "{}", reason: "To tell Grace", createdAt: Date())
        let listed = bot(approvals: [approval])
        hub.answering = { request in if case .bots = request { .bots([listed]) } else { nil } }
        let chats = try await joinedChats()
        try await chats.reload()
        XCTAssertEqual(chats.approvals.map(\.approval.id), [approval.id])

        try await chats.decide(approval, of: listed, approve: true)

        XCTAssertTrue(hub.requests.contains(.decideApproval(LinkApprovalDecision(botID: listed.id, approvalID: approval.id, approve: true))))
        XCTAssertEqual(chats.approvals.count, 0)
    }

    func testWritingAboutATaskSendsItsID() async throws {
        let chats = try await joinedChats()
        try await chats.reload()
        let thread = try XCTUnwrap(chats.listedThreads.first)
        let task = UUID()

        try await chats.send("How is it going?", to: thread, about: task)

        let sent = hub.requests.compactMap { request -> LinkOutgoingMessage? in if case .send(let message) = request { message } else { nil } }
        XCTAssertEqual(sent.map(\.taskID), [task])
    }

    func testTasksWaitingOnYouComeFirstAndTheFilterChoosesWhichShow() async throws {
        let waiting = LinkTask(id: UUID(), title: "Approve the plan", state: .waiting, waitingOn: .you, conversationID: hub.conversationID,
                               updatedAt: Date(timeIntervalSince1970: 1))
        let open = LinkTask(id: UUID(), title: "Write the notes", state: .open, conversationID: hub.conversationID,
                            updatedAt: Date(timeIntervalSince1970: 2))
        let listed = bot(tasks: [open, waiting])
        hub.answering = { request in if case .bots = request { .bots([listed]) } else { nil } }
        let hubs = try await joined()
        try await hubs.chats[0].reload()

        XCTAssertEqual(hubs.tasks(.allOpen).map(\.task.title), ["Approve the plan", "Write the notes"])
        XCTAssertEqual(hubs.tasks(.waitingOnMe).map(\.task.title), ["Approve the plan"])
        XCTAssertEqual(hubs.tasks(.hidden).count, 0)
    }

    func testTasksWaitingOnYouStayFirstAndEachGroupRanksByPriorityThenTheMostRecentChange() async throws {
        func task(_ title: String, waiting: Bool = false, _ priority: LinkTask.Priority?, _ updated: TimeInterval) -> LinkTask {
            LinkTask(id: UUID(), title: title, state: waiting ? .waiting : .open, waitingOn: waiting ? .you : nil,
                     conversationID: hub.conversationID, updatedAt: Date(timeIntervalSince1970: updated), priority: priority)
        }
        let listed = bot(tasks: [task("Tidy up", .low, 6), task("Write the notes", nil, 5), task("Fix the build", .high, 1),
                                 task("Approve the plan", waiting: true, nil, 4), task("Sign the form", waiting: true, .high, 2)])
        hub.answering = { request in if case .bots = request { .bots([listed]) } else { nil } }
        let hubs = try await joined()
        try await hubs.chats[0].reload()

        XCTAssertEqual(hubs.tasks(.allOpen).map(\.task.title),
                       ["Sign the form", "Approve the plan", "Fix the build", "Write the notes", "Tidy up"])
        XCTAssertEqual(hubs.tasks(.waitingOnMe).map(\.task.title), ["Sign the form", "Approve the plan"])
    }

    func testConnectionsAreAddedFromTheCatalogAndDeleted() async throws {
        let preset = LinkToolPreset(id: "mail", name: "Mail", summary: "Your mail", instructions: "Use it kindly",
                                    endpoint: URL(string: "https://mail.example.com/mcp")!)
        let saved = LinkConnection(draft: LinkConnectionDraft(name: "Mail", endpoint: preset.endpoint, description: preset.summary,
                                                              instructions: preset.instructions))
        nonisolated(unsafe) var listed: [LinkConnection] = []
        hub.answering = { request in
            switch request {
            case .toolCatalog: return .toolCatalog([preset])
            case .saveConnection: listed = [saved]; return .connection(saved)
            case .deleteConnection: listed = []; return .done
            case .connections: return .connections(listed)
            default: return nil
            }
        }
        let chats = try await joinedChats()

        let catalog = try await chats.toolCatalog()
        try await chats.saveConnection(LinkConnectionDraft(preset: try XCTUnwrap(catalog.first)))
        XCTAssertEqual(chats.connections.map(\.draft.name), ["Mail"])
        try await chats.deleteConnection(saved)
        XCTAssertEqual(chats.connections.count, 0)
    }

    func testASignInPageOpensOnlyForASignInThisDeviceStarted() async throws {
        let chats = try await joinedChats()
        var opened: [URL] = []
        chats.onSignInPage = { _, url in opened.append(url) }
        let connection = UUID(), page = URL(string: "https://auth.example.com/authorize")!

        try await chats.apply(.signInPage(connectionID: connection, url: page))
        XCTAssertEqual(opened, [], "A Hub cannot open pages on its own")

        try await chats.startSignIn(connection, redirect: URL(string: "http://127.0.0.1:5000/callback")!)
        try await chats.apply(.signInPage(connectionID: connection, url: page))
        XCTAssertEqual(opened, [page])
        try await chats.finishSignIn(connection, callback: URL(string: "http://127.0.0.1:5000/callback?code=1")!)
        XCTAssertTrue(hub.requests.contains(.finishSignIn(connectionID: connection, callback: URL(string: "http://127.0.0.1:5000/callback?code=1")!)))
    }

    func testBeingAwayIsTheHubs() async throws {
        nonisolated(unsafe) var away: LinkOwnerAway?
        hub.answering = { request in
            switch request {
            case .ownerAway: return .ownerAway(away)
            case .setOwnerAway(let set): away = set; return .ownerAway(set)
            default: return nil
            }
        }
        let chats = try await joinedChats()
        let until = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded())

        try await chats.setOwnerAway(LinkOwnerAway(until: until, note: "At the dentist"))
        XCTAssertEqual(chats.ownerAway?.note, "At the dentist")
        try await chats.loadOwnerAway()
        XCTAssertEqual(chats.ownerAway?.until, until)
        try await chats.setOwnerAway(nil)
        XCTAssertNil(chats.ownerAway)
        XCTAssertEqual(LinkOwnerAway.hours, [1, 4, 8, 12])
    }
}

extension ChatsTests {
    func testAnApprovalIsListedByItsToolAndFirstValue() {
        let approval = LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Mail", tool: "send",
                                    input: #"{"to":"grace@example.com"}"#, reason: "", createdAt: Date())
        XCTAssertEqual(approval.action, "send grace@example.com")
        let bare = LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Mail", tool: "list", input: "{}", reason: "",
                                createdAt: Date())
        XCTAssertEqual(bare.action, "list")
    }
}

/// Usage, as Noodle for Windows shows it.
extension ChatsTests {
    func testUsageIsAskedOfTheHubForThePeriodAndGrouping() async throws {
        let from = Date(timeIntervalSince1970: 0), to = Date(timeIntervalSince1970: 86_400)
        let summary = LinkUsageSummary(from: from, to: to, by: .bot,
                                       tokens: .init(input: 1, output: 2, cacheRead: 0, cacheWrite: 0, total: 3), cost: 0.5,
                                       rows: [.init(name: "Blake", tokens: .init(input: 1, output: 2, cacheRead: 0, cacheWrite: 0, total: 3),
                                                    cost: 0.5, share: 1)], limits: [])
        hub.answering = { request in if case .usage = request { .usage(summary) } else { nil } }
        let chats = try await joinedChats()

        let usage = try await chats.usage(from: from, to: to, by: .bot)

        XCTAssertEqual(usage, summary)
        XCTAssertTrue(hub.requests.contains(.usage(LinkUsageQuery(from: from, to: to, by: .bot))))
    }
}

extension ChatsTests {
    func testAnUnexpectedAnswerToDeletingOrFinishingASignInIsAnError() async throws {
        hub.answering = { request in
            switch request {
            case .deleteConnection, .finishSignIn: .connections([])
            default: nil
            }
        }
        let chats = try await joinedChats()
        let connection = LinkConnection(draft: LinkConnectionDraft(name: "Mail", endpoint: URL(string: "https://mail.example.com")!))
        do {
            try await chats.deleteConnection(connection)
            XCTFail("The Hub did not say it was done")
        } catch {}
        do {
            try await chats.finishSignIn(connection.id, callback: URL(string: "http://127.0.0.1:1/callback")!)
            XCTFail("The Hub did not say it was done")
        } catch {}
    }
}

/// What any app shows with a task.
final class TaskExcerptTests: XCTestCase {
    /// A task's messages, in any app: a few around the one its bot pointed it to, else around the latest written about
    /// it, else the conversation's last few.
    func testTaskExcerptShowsTheMessagesAroundTheOneItIsAbout() {
        let task = UUID()
        let ids = (0..<10).map { _ in UUID() }
        let rows = ids.enumerated().map { ($0.element, $0.offset == 6 ? task : nil as UUID?) }
        func around(_ message: UUID?) -> (messages: [UUID], pinned: UUID?) {
            let result = TaskExcerpt.around(rows, task: task, message: message, id: { $0.0 }, about: { $0.1 })
            return (result.messages.map(\.0), result.pinned)
        }
        XCTAssertEqual(around(ids[1]).messages, Array(ids[0...4]))
        XCTAssertEqual(around(ids[1]).pinned, ids[1])
        XCTAssertEqual(around(nil).messages, Array(ids[4...9]))
        XCTAssertEqual(around(nil).pinned, ids[6])
        let unrelated = TaskExcerpt.around(rows, task: UUID(), message: nil, id: { $0.0 }, about: { $0.1 })
        XCTAssertEqual(unrelated.messages.map(\.0), Array(ids[6...9]))
        XCTAssertNil(unrelated.pinned)
    }
}
