// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

/// How long the person can approve a bot's calls to a tool for, and the grants the app keeps while it runs.
final class AgentApprovalGrantTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    func testEachLengthEndsAfterItsTimeAndTheRestOfTodayAtTheNextLocalMidnight() {
        let now = date(12, 11, 15, 30)
        XCTAssertEqual(AgentApprovalGrantLength.quarterHour.until(from: now, calendar: calendar), now.addingTimeInterval(15 * 60))
        XCTAssertEqual(AgentApprovalGrantLength.hour.until(from: now, calendar: calendar), now.addingTimeInterval(60 * 60))
        XCTAssertEqual(AgentApprovalGrantLength.fourHours.until(from: now, calendar: calendar), now.addingTimeInterval(4 * 60 * 60))
        XCTAssertEqual(AgentApprovalGrantLength.restOfToday.until(from: now, calendar: calendar), date(12, 12, 0))
        XCTAssertEqual(AgentApprovalGrantLength.restOfToday.until(from: date(12, 11, 23, 59), calendar: calendar), date(12, 12, 0))
        // The day the clocks go forward has 23 hours, and its rest still ends at midnight.
        XCTAssertEqual(date(3, 30, 0).timeIntervalSince(date(3, 29, 0)), 23 * 60 * 60)
        XCTAssertEqual(AgentApprovalGrantLength.restOfToday.until(from: date(3, 29, 10), calendar: calendar), date(3, 30, 0))
    }

    func testAGrantCoversItsBotProviderAndToolUntilItEnds() {
        let grants = AgentApprovalGrants()
        let oscar = UUID(), nora = UUID(), now = Date()
        let grant = grants.grant(agent: oscar, provider: "workspace", tool: "suspend", by: "Petko", until: now.addingTimeInterval(15 * 60))
        XCTAssertEqual(grant.grantedBy, "Petko")
        XCTAssertEqual(grants.matching(agent: oscar, provider: "workspace", tool: "suspend", now: now), grant)
        XCTAssertNil(grants.matching(agent: nora, provider: "workspace", tool: "suspend", now: now))
        XCTAssertNil(grants.matching(agent: oscar, provider: "okta", tool: "suspend", now: now))
        XCTAssertNil(grants.matching(agent: oscar, provider: "workspace", tool: "delete", now: now))
        XCTAssertNil(grants.matching(agent: oscar, provider: "workspace", tool: "suspend", now: now.addingTimeInterval(15 * 60)))
    }

    func testGrantingAgainReplacesItAndAnEndedOrRevokedOneIsGone() {
        let grants = AgentApprovalGrants()
        let oscar = UUID(), nora = UUID(), now = Date()
        grants.grant(agent: oscar, provider: "workspace", tool: "suspend", by: "Petko", until: now.addingTimeInterval(15 * 60))
        let longer = grants.grant(agent: oscar, provider: "workspace", tool: "suspend", by: "Petko", until: now.addingTimeInterval(60 * 60))
        XCTAssertEqual(grants.active(now: now), [longer])
        let delete = grants.grant(agent: oscar, provider: "workspace", tool: "delete", by: "Petko", until: now.addingTimeInterval(60 * 60))
        grants.grant(agent: nora, provider: "workspace", tool: "suspend", by: "Petko", until: now.addingTimeInterval(60))
        XCTAssertEqual(grants.active(now: now).count, 3)
        XCTAssertEqual(grants.active(now: now.addingTimeInterval(120)), [longer, delete])
        grants.revoke(delete.id)
        XCTAssertEqual(grants.active(now: now), [longer])
        grants.revokeAll(agent: oscar)
        XCTAssertTrue(grants.active(now: now).isEmpty)
    }
}
