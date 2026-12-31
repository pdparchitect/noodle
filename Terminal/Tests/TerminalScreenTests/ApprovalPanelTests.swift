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

    func testApprovalRequiresDrawingEndEvenIfScrollKeysArrived() {
        let rows = [row("Long", input: String(repeating: "x", count: 1200) + "final")]
        panel.open(rows)
        XCTAssertTrue(draw(rows, height: 9).contains("PgDn to end"))
        XCTAssertNil(panel.handle(.text("a"), rows: rows))
        XCTAssertFalse(draw(rows, height: 9).contains("Approve?"))
        for _ in 0..<40 { _ = panel.handle(.pageDown, rows: rows) }
        XCTAssertNil(panel.handle(.text("a"), rows: rows))
        let bottom = draw(rows, height: 9)
        XCTAssertTrue(bottom.contains("final"))
        XCTAssertTrue(bottom.contains("a Approve"))
        XCTAssertFalse(bottom.contains("Approve?"))
        for _ in 0..<40 { _ = panel.handle(.pageUp, rows: rows) }
        _ = draw(rows, height: 9)
        XCTAssertNil(panel.handle(.text("a"), rows: rows))
        XCTAssertTrue(draw(rows, height: 9).contains("Approve?"))
        XCTAssertEqual(panel.handle(.text("y"), rows: rows)?.approve, true)
    }

    func testReviewDoesNotCarryOverToAnotherCallOrChangedInput() {
        let first = row("First"), next = row("Next")
        let rows = [first, next]
        panel.open(rows)
        XCTAssertTrue(draw(rows).contains("a Approve"))
        _ = panel.handle(.down, rows: rows)
        XCTAssertFalse(draw(rows, height: 8).contains("a Approve"))
        _ = draw(rows)
        _ = panel.handle(.text("a"), rows: rows)
        XCTAssertTrue(draw(rows).contains("Approve?"))
        var call = next.approval
        call.input = #"{"changed":true}"#
        let replacement = Row(hub: next.id.hub, hubName: next.hubName, bot: next.id.bot, botName: next.botName,
                              conversation: next.conversation, approval: call)
        _ = panel.refresh([replacement])
        XCTAssertNil(panel.handle(.text("y"), rows: [replacement]))
        panel.open([replacement])
        XCTAssertFalse(draw([replacement], height: 8).contains("a Approve"))
    }

    func testDeclineAndCancelBeforeTheEnd() {
        let rows = [row("Test")]
        panel.open(rows)
        XCTAssertTrue(draw(rows, height: 8).contains("d Decline"))
        XCTAssertNil(panel.handle(.escape, rows: rows))
        XCTAssertFalse(panel.reviewing)
        panel.open(rows)
        _ = draw(rows, height: 8)
        XCTAssertNil(panel.handle(.text("d"), rows: rows))
        XCTAssertTrue(draw(rows, height: 8).contains("Decline?"))
        XCTAssertEqual(panel.handle(.text("y"), rows: rows)?.approve, false)
    }

    func testEveryFieldMakesInvisibleScalarsVisible() {
        var call = row("test").approval
        call.providerTitle = "Service\u{202E}"
        call.tool = "Tool\u{2067}"
        call.toolDescription = "Desc\u{FEFF}"
        call.reason = "Reason\u{0007}\n\u{1B}\u{2069}"
        call.input = "{\"name\":\"test\u{200B}\"}"
        let item = Row(hub: ObjectIdentifier(self), hubName: "Hub\u{2066}", bot: UUID(), botName: "Bot\u{200F}",
                       conversation: "Team\u{202C}", approval: call)
        let list = draw([item])
        for part in ["Tool<U+2067>", "test<U+200B>", "Bot<U+200F>", "Team<U+202C>"] {
            XCTAssertTrue(list.contains(part), part)
        }
        panel.open([item])
        let detail = draw([item])
        for part in ["Hub<U+2066>", "Service<U+202E>", "Desc<U+FEFF>", "Reason<U+0007><U+000A><U+001B><U+2069>",
                     #"{"name":"test<U+200B>"}"#, #""name": "test<U+200B>""#] {
            XCTAssertTrue(detail.contains(part), part)
        }
    }

    func testDecodedKeysAndNestedStringsExposeControlsInsideGraphemes() {
        let input = #"{"\u0061\u202E":[{"k\u2068":"x\u0000\u200C\u034F\uFE0F"},true,null,3]}"#
        let item = row("👩‍💻", input: input)
        panel.open([item])
        let text = draw([item])
        XCTAssertTrue(text.contains("👩<U+200D>💻"))
        XCTAssertTrue(text.contains(#""a<U+202E>": [{"k<U+2068>": "x<U+0000><U+200C><U+034F><U+FE0F>"}"#))
        XCTAssertTrue(text.contains(input))
        XCTAssertFalse(text.unicodeScalars.contains { $0.properties.isDefaultIgnorableCodePoint })
    }
}
