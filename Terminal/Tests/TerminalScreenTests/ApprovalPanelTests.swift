// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import TerminalScreen
import XCTest

final class ApprovalPanelTests: XCTestCase {
    private typealias Row = ApprovalPanel.Row
    private var panel = ApprovalPanel()

    private func row(_ tool: String, input: String = #"{"id":"first","more":{"target":"a  b"}}"#) -> Row {
        let call = LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Service", tool: tool,
                                toolDescription: "Tool description", input: input, reason: "Please\n\u{1B}[2Jdo this", createdAt: Date())
        return Row(hub: ObjectIdentifier(self), hubName: "Studio", bot: UUID(), botName: "Blake", conversation: "Team", approval: call)
    }

    private func draw(_ rows: [Row], height: Int = 24) -> String {
        panel.lines(rows, width: 80, height: height).joined(separator: "\n")
    }

    func testListAnnouncesNewCallsOnceAndDisappearsWhenEmpty() {
        let a = row("First"), b = row("Second")
        XCTAssertEqual(panel.refresh([a]), [a])
        XCTAssertEqual(panel.refresh([a, b]), [b])
        let list = draw([a, b])
        XCTAssertTrue(list.contains("First first · Blake · Team"))
        XCTAssertTrue(list.contains("Second first"))
        XCTAssertFalse(list.contains("Please"))
        XCTAssertTrue(panel.refresh([]).isEmpty)
        XCTAssertTrue(draw([]).isEmpty)
        XCTAssertTrue(panel.refresh([b]).isEmpty)
    }

    func testReviewShowsEntireCallAndLabelsTheReason() {
        let call = row("Test")
        panel.open([call])
        let detail = draw([call])
        for text in ["Conversation: Team", "Service · Test", "Tool description", call.approval.input, "Bot’s reason", "│ Please"] {
            XCTAssertTrue(detail.contains(text))
        }
        XCTAssertFalse(detail.contains("\u{1B}[2J"))
    }

    func testAnotherDeviceDecidesWhileConfirming() {
        let a = row("First"), b = row("Second")
        panel.open([a, b])
        _ = draw([a, b])
        XCTAssertNil(panel.handle(.text("a"), rows: [a, b]))
        XCTAssertTrue(draw([a, b]).contains("Approve?"))
        XCTAssertNil(panel.handle(.text("y"), rows: [b]))
        XCTAssertFalse(panel.reviewing)
        panel.open([a, b])
        _ = panel.refresh([b])
        XCTAssertFalse(panel.reviewing)
    }

    func testConfirmationNeedsAVisiblePromptAndCancelsByDefault() {
        let rows = [row("Test")]
        panel.open(rows)
        _ = draw(rows)
        XCTAssertNil(panel.handle(.text("a"), rows: rows))
        XCTAssertNil(panel.handle(.text("y"), rows: rows))
        for key in [Key.escape, .enter, .paste("y")] {
            _ = draw(rows)
            XCTAssertNil(panel.handle(.text("d"), rows: rows))
            XCTAssertTrue(draw(rows).contains("Decline?"))
            XCTAssertNil(panel.handle(key, rows: rows))
            XCTAssertNil(panel.handle(.text("y"), rows: rows))
        }
        XCTAssertNil(panel.handle(.escape, rows: rows))
        XCTAssertFalse(panel.reviewing)
    }

    func testSelectionSurvivesReorderingAndCannotSendTwiceUntilFinished() {
        let a = row("First"), b = row("Second")
        panel.open([a, b])
        XCTAssertNil(panel.handle(.down, rows: [a, b]))
        _ = draw([b, a])
        XCTAssertNil(panel.handle(.text("a"), rows: [b, a]))
        XCTAssertTrue(draw([b, a]).contains("Approve?"))
        let choice = panel.handle(.text("y"), rows: [a, b])
        XCTAssertEqual(choice?.row, b)
        XCTAssertEqual(choice?.approve, true)
        panel.open([b])
        XCTAssertTrue(draw([b]).contains("Sending"))
        XCTAssertNil(panel.handle(.text("d"), rows: [b]))
        _ = draw([b])
        XCTAssertNil(panel.handle(.text("y"), rows: [b]))
        panel.finished(b.id)
        XCTAssertNil(panel.handle(.text("d"), rows: [b]))
        XCTAssertTrue(draw([b]).contains("Decline?"))
        XCTAssertEqual(panel.handle(.text("y"), rows: [b])?.approve, false)
    }

    func testEveryRowAndLongInputRemainReachable() {
        let rows = (1...20).map { row("Tool \($0)", input: String(repeating: "x", count: 800) + "last value") }
        panel.open(rows)
        for _ in rows.dropFirst() { _ = panel.handle(.down, rows: rows) }
        XCTAssertTrue(draw(rows, height: 9).contains("Tool 20"))
        for _ in 0..<20 { _ = panel.handle(.pageDown, rows: rows) }
        XCTAssertTrue(draw(rows, height: 9).contains("last value"))
    }
}
