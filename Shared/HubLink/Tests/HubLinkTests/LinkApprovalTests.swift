// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

/// What a device tells its person of a bot's held calls as each list of them comes: every new one once, and those
/// decided anywhere taken back.
final class LinkApprovalTests: XCTestCase {
    private func approval(_ id: UUID = UUID(), at seconds: TimeInterval = 0) -> LinkApproval {
        LinkApproval(id: id, conversationID: UUID(), providerTitle: "Google Workspace Containment", tool: "suspend",
                     input: #"{"user":"m.okafor@kestrel.example"}"#, reason: "Phished", createdAt: Date(timeIntervalSince1970: seconds))
    }

    func testOnlyNewOnesAreAnnouncedAndDecidedOnesAreTakenBack() {
        let kept = approval(at: 1), arrived = approval(at: 2), decided = UUID()
        let changes = LinkApproval.changes(listed: [arrived, kept], known: [kept.id, decided])
        XCTAssertEqual(changes.new.map(\.id), [arrived.id])
        XCTAssertEqual(changes.gone, [decided])
        XCTAssertEqual(changes.pending, [kept.id, arrived.id])
        let again = LinkApproval.changes(listed: [arrived, kept], known: changes.pending)
        XCTAssertTrue(again.new.isEmpty)
        XCTAssertTrue(again.gone.isEmpty)
    }

    /// The rest of today ends at midnight where the person is, however far their Mac or its clock is.
    func testEachLengthIsCountedOnTheDevice() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 21, minute: 30))!
        // A quarter of an hour, one hour, four, and the two and a half left of the day.
        let expected: [TimeInterval] = [900, 3_600, 14_400, 9_000]
        let seconds: [TimeInterval] = LinkApprovalLength.allCases.map { $0.seconds(from: now, calendar: calendar) }
        XCTAssertEqual(seconds, expected)
        XCTAssertEqual(LinkApprovalLength.allCases.map(\.title),
                       ["Approve for 15 Minutes", "Approve for 1 Hour", "Approve for 4 Hours", "Approve for Rest of Today"])
    }

    /// A bot from a Hub that cannot approve for a while, or from before it could, offers no such thing; one that can says so
    /// with an empty list.
    func testABotSaysWhetherItsCallsCanBeApprovedForAWhile() throws {
        func bot(_ more: String) throws -> LinkBot {
            try LinkProtocol.decoder.decode(LinkBot.self, from: Data(#"""
                {"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000B",
                 "draft":{"name":"Ada","provider":"claude"},"createdAt":1700000000\#(more)}
                """#.utf8))
        }
        XCTAssertNil(try bot("").approvalGrants)
        XCTAssertEqual(try bot(#","approvalGrants":[]"#).approvalGrants, [])
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func left(_ seconds: TimeInterval) -> Int {
            LinkApprovalGrant(id: UUID(), providerTitle: "Linear", tool: "save_issue", until: now.addingTimeInterval(seconds)).minutesLeft(at: now)
        }
        XCTAssertEqual([left(3600), left(61), left(5)], [60, 2, 1])
    }

    func testNewOnesAreAnnouncedOldestFirstAndEachHasItsOwnNotification() {
        let older = approval(at: 1), newer = approval(at: 2)
        XCTAssertEqual(LinkApproval.changes(listed: [newer, older], known: []).new.map(\.id), [older.id, newer.id])
        XCTAssertEqual(older.notificationIdentifier, "approval-\(older.id.uuidString)")
        XCTAssertEqual(LinkApproval.notificationIdentifier(older.id), older.notificationIdentifier)
    }
}
