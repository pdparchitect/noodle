// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import NoodleRuntime
import Observation
import XCTest
@testable import Noodle

/// A row is worked out again only when it is told that something it shows changed. One that is not told keeps an old
/// name or a missing dot until something else happens to it, so each part is held to it here.
@MainActor final class SidebarRowTests: XCTestCase {
    private final class Told: @unchecked Sendable { var isTold = false }

    /// A row as SwiftUI keeps it: worked out once, and again only after it was told.
    @MainActor private final class Row {
        let conversation: BotConversation, store: NoodleStore, detail: ConversationRowDetail
        private(set) var content: ConversationRowContent
        private var told = Told()
        var isTold: Bool { told.isTold }
        /// What it would show, worked out now.
        var fresh: ConversationRowContent { ConversationRowContent(conversation, store: store, detail: detail) }

        init(_ conversation: BotConversation, _ store: NoodleStore, detail: ConversationRowDetail = .latestMessage) {
            (self.conversation, self.store, self.detail) = (conversation, store, detail)
            content = ConversationRowContent(conversation, store: store, detail: detail)
            update()
        }

        func update() {
            let told = Told()
            self.told = told
            content = withObservationTracking { fresh } onChange: { told.isTold = true }
        }
    }

    private func fixture() throws -> StoreFixture {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        return f
    }

    /// The change reaches the row and changes `part` of it, and leaves the other row alone.
    private func check<Part: Equatable>(_ part: KeyPath<ConversationRowContent, Part>, of row: Row, leaving other: Row? = nil,
                                        _ change: () throws -> Void, line: UInt = #line) rethrows {
        row.update()
        other?.update()
        let before = row.content[keyPath: part]
        try change()
        XCTAssertTrue(row.isTold, "The row was not told", line: line)
        row.update()
        XCTAssertNotEqual(row.content[keyPath: part], before, "The row shows the same", line: line)
        if let other { XCTAssertFalse(other.isTold, "Another row was told too", line: line) }
    }

    private func say(_ body: String, by author: MessageAuthor, in conversation: BotConversation, at date: Date = Date(),
                     _ f: StoreFixture) throws {
        try f.repository.append(ChatMessage(conversationID: conversation.id, author: author, body: body, createdAt: date, delivery: .delivered))
        f.store.refreshTranscripts()
    }

    func testAMessageReachesItsOwnRow() throws {
        let f = try fixture(), a = Row(f.directA, f.store), b = Row(f.directB, f.store)
        try check(\.detail, of: a, leaving: b) { try say("Hello", by: .user, in: f.directA, f) }
        try check(\.timestamp, of: a, leaving: b) {
            try say("Later", by: .user, in: f.directA, at: Date().addingTimeInterval(400 * 86_400), f)
        }
    }

    func testUnreadComesAndGoesInItsOwnRow() throws {
        let f = try fixture(), a = Row(f.directA, f.store), b = Row(f.directB, f.store)
        f.store.selectedConversationID = nil
        try check(\.isUnread, of: a, leaving: b) { try say("Hello", by: .agent(f.a.id), in: f.directA, f) }
        XCTAssertTrue(a.content.isUnread)
        check(\.isUnread, of: a, leaving: b) { f.store.markConversationRead(f.directA.id) }
    }

    func testABotsNameAndPictureReachItsRowAndItsGroups() throws {
        let f = try fixture(), group = try f.group(), a = Row(f.directA, f.store), b = Row(f.directB, f.store), both = Row(group, f.store)
        func save(name: String, symbol: String) {
            XCTAssertTrue(f.store.updateAgent(f.a, name: name, harnessIdentifier: HarnessProvider.codex.rawValue, modelIdentifier: nil,
                                              reasoningEffort: nil, avatarSymbolName: symbol, avatarColorIndex: 3, avatarImageData: nil,
                                              publicDescription: "", backstory: ""), f.store.errorMessage ?? "")
        }
        check(\.title, of: a, leaving: b) { save(name: "Ada Lovelace", symbol: "star") }
        check(\.participants, of: a, leaving: b) { save(name: "Ada Lovelace", symbol: "moon") }
        check(\.participants, of: both, leaving: b) { save(name: "Ada", symbol: "moon") }
    }

    func testTheStatusABotSetsReachesItsRow() throws {
        let f = try fixture()
        let a = Row(f.directA, f.store, detail: .status), b = Row(f.directB, f.store, detail: .status)
        try check(\.detail, of: a, leaving: b) {
            _ = try f.repository.setAgentStatus("Drafting the release notes", agentID: f.a.id)
            f.store.reload()
        }
    }

    func testWhatABotDoesReachesItsRowAndItsGroups() throws {
        let f = try fixture(), group = try f.group(), a = Row(f.directA, f.store), b = Row(f.directB, f.store), both = Row(group, f.store)
        let ada = try f.runtime.start(f.a)
        check(\.runtimeStatus, of: a, leaving: b) { ada.transition(.working) }
        XCTAssertEqual(a.content.runtimeStatus, .working)
        check(\.runtimeHelp, of: a, leaving: b) { ada.transition(.working, detail: "Reading") }
        check(\.runtimeStatus, of: both, leaving: b) { ada.transition(.ready) }
        check(\.pause, of: a, leaving: b) { ada.transition(.failed, failure: .usageLimit) }
        XCTAssertEqual(a.content.pauseTone, .passing)
        check(\.pauseTone, of: a, leaving: b) { ada.transition(.failed, failure: .authenticationRequired) }
        check(\.pause, of: both, leaving: b) { ada.transition(.ready) }
    }

    func testSuspendingReachesTheRow() throws {
        let f = try fixture(), a = Row(f.directA, f.store), b = Row(f.directB, f.store)
        check(\.pause, of: a, leaving: b) { f.store.setSuspended(until: .distantFuture, agentID: f.a.id) }
        XCTAssertEqual(a.content.pauseTone, .suspended)
        check(\.pause, of: a, leaving: b) { f.store.setSuspended(until: nil, agentID: f.a.id) }
    }

    func testMutingReachesTheGroupsRow() throws {
        let f = try fixture(), group = try f.group(), row = Row(group, f.store)
        check(\.isMuted, of: row) { f.store.setMuted(true, conversationID: group.id) }
        check(\.isMuted, of: row) { f.store.setMuted(false, conversationID: group.id) }
    }

    /// The row still holds the group as it was, so it has to look up who is in it now.
    func testAGroupsNameAndBotsReachItsRow() throws {
        // An edited group wakes its bots, so the other row is that of a bot outside it.
        let f = try fixture(), outside = try f.runtime.agent("Linus")
        f.store.reload()
        let group = try f.group(), row = Row(group, f.store)
        let other = Row(try XCTUnwrap(f.store.conversations.first { $0.participantIDs == [outside.id] }), f.store)
        check(\.title, of: row, leaving: other) {
            XCTAssertTrue(f.store.updateGroup(group, named: "Launch", publicDescription: "", participantIDs: [f.a.id, f.b.id]))
        }
        check(\.participants, of: row, leaving: other) {
            XCTAssertTrue(f.store.updateGroup(group, named: "Launch", publicDescription: "", participantIDs: [f.a.id]))
        }
        XCTAssertEqual(row.content.participants.map(\.id), [f.a.id])
    }

    /// Pinned is where the row is, which the list decides.
    func testPinningReachesTheList() throws {
        let f = try fixture(), told = Told()
        withObservationTracking { _ = f.store.sidebarSections(.standard) } onChange: { told.isTold = true }
        f.store.setPinned(true, conversationID: f.directB.id)
        XCTAssertTrue(told.isTold)
        XCTAssertEqual(f.store.pinnedConversations.map(\.id), [f.directB.id])
    }

    /// At midnight a time becomes a date, and a suspension ends at its minute, though nothing else happens.
    func testTheTimePassingReachesEveryRowOnceAMinute() throws {
        let f = try fixture(), now = Date(timeIntervalSince1970: 1_800_000_000)
        f.store.noteTime(now)
        let rows = [Row(f.directA, f.store), Row(f.directB, f.store)]
        f.store.noteTime(now.addingTimeInterval(1))
        XCTAssertFalse(rows.contains { $0.isTold })
        f.store.noteTime(now.addingTimeInterval(60))
        XCTAssertTrue(rows.allSatisfy { $0.isTold })
    }

    /// Whatever happens, in any order, a row that waited to be told shows what one worked out now does.
    func testRowsThatWaitedToBeToldAreNeverBehind() throws {
        let f = try fixture(), group = try f.group()
        f.store.selectedConversationID = nil
        let ada = try f.runtime.start(f.a), grace = try f.runtime.start(f.b)
        let rows = [f.directA, f.directB, group].flatMap { conversation in
            ConversationRowDetail.allCases.map { Row(conversation, f.store, detail: $0) }
        }
        var random = SystemRandomNumberGenerator(), steps: [String] = []
        let phases: [AgentRuntimePhase] = [.ready, .working, .starting, .failed]
        for step in 0..<150 {
            let isAda = Bool.random(using: &random), bot = isAda ? f.a : f.b, kind = Int.random(in: 0..<9, using: &random)
            let chat = [f.directA, f.directB, group].randomElement(using: &random)!
            steps.append("\(kind) \(bot.displayName)")
            switch kind {
            case 0: try say("Message \(step)", by: .user, in: chat, f)
            case 1: try say("Reply \(step)", by: .agent(bot.id), in: chat == group ? group : isAda ? f.directA : f.directB, f)
            case 2: f.store.markConversationRead(chat.id)
            case 3: (isAda ? ada : grace).transition(phases.randomElement(using: &random)!, detail: "Step \(step)")
            case 4: f.store.setMuted(Bool.random(using: &random), conversationID: group.id)
            case 5: f.store.setSuspended(until: Bool.random(using: &random) ? .distantFuture : nil, agentID: bot.id)
            case 6:
                _ = try f.repository.setAgentStatus("Status \(step)", agentID: bot.id)
                f.store.reload()
            case 7:
                _ = f.store.updateGroup(group, named: "Group \(step)", publicDescription: "About \(step)",
                                        participantIDs: Bool.random(using: &random) ? [f.a.id, f.b.id] : [bot.id])
            default: f.store.setPinned(Bool.random(using: &random), conversationID: chat.id)
            }
            for row in rows {
                if row.isTold { row.update() }
                XCTAssertEqual(row.content, row.fresh, "Behind after \(steps.suffix(4))")
            }
        }
    }
}
