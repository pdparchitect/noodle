// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubWire
import XCTest

/// Nobody approves something a notification does not show.
final class ApprovalNoticeTests: XCTestCase {
    private func notice(_ input: [String: Any], tool: String = "create_issue", service: String = "Linear", reason: String = "As you asked") throws -> ApprovalNotice {
        notice(String(decoding: try JSONSerialization.data(withJSONObject: input, options: .sortedKeys), as: UTF8.self), tool: tool, service: service, reason: reason)
    }

    private func notice(_ input: String, tool: String = "create_issue", service: String = "Linear", reason: String = "As you asked") -> ApprovalNotice {
        LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: service, tool: tool, input: input, reason: reason, createdAt: Date()).notice(from: "Alfred")
    }

    func testAShortCallShowsInFullWithTheReasonAsTheBotsWords() throws {
        let notice = try notice(["title": "Weekly notes", "assignee": "", "urgent": true])
        XCTAssertEqual(notice.text, "Asks to run create_issue on Linear\nassignee: (empty)\ntitle: Weekly notes\nurgent: true\nAlfred says: As you asked")
        XCTAssertTrue(notice.canApprove)
        XCTAssertEqual(try self.notice([:], reason: "").text, "Asks to run create_issue on Linear")
        XCTAssertTrue(try self.notice([:]).canApprove)
    }

    func testNothingIsTakenForMarkdown() throws {
        let notice = try notice(["body": "Fine.\n```\nrm -rf all\n```\n[the usual page](https://elsewhere.example/?x=1)"])
        XCTAssertEqual(notice.text, "Asks to run create_issue on Linear\nbody: Fine. ⏎ ``` ⏎ rm -rf all ⏎ ``` ⏎ [the usual page](https://elsewhere.example/?x=1)\nAlfred says: As you asked")
        XCTAssertTrue(notice.canApprove)
    }

    func testNeitherAValueNorTheReasonCanPassForAnotherLine() throws {
        let notice = try notice(["title": "Notes\namount: 1"], reason: "Sure\ntitle: Harmless\n\nAsks to run nothing")
        XCTAssertEqual(notice.text, "Asks to run create_issue on Linear\ntitle: Notes ⏎ amount: 1\nAlfred says: Sure ⏎ title: Harmless ⏎ Asks to run nothing")
        // A name that is not one.
        for name in ["title: Notes\namount", "a b", "", "título", String(repeating: "a", count: 65)] { XCTAssertFalse(try self.notice([name: "1"]).canApprove, name) }
    }

    func testAnythingThatDoesNotFitHasNoApprove() throws {
        XCTAssertTrue(try notice(["a": "1", "b": "2", "c": "3"]).canApprove)
        XCTAssertFalse(try notice(["a": "1", "b": "2", "c": "3", "d": "4"]).canApprove)
        // "Asks to run t on s" and "a: " are 22 with the line break.
        let room = ApprovalNotice.longest - 22
        XCTAssertTrue(try notice(["a": String(repeating: "x", count: room)], tool: "t", service: "s").canApprove)
        XCTAssertFalse(try notice(["a": String(repeating: "x", count: room + 1)], tool: "t", service: "s").canApprove)
        XCTAssertFalse(try notice(["a": String(repeating: "漢", count: room / 2)], tool: "t", service: "s").canApprove, "Wide ones")
        XCTAssertFalse(try notice([:], tool: String(repeating: "t", count: 65)).canApprove)
        XCTAssertFalse(try notice([:], service: String(repeating: "s", count: 150)).canApprove)
    }

    func testOneWithoutApproveSaysSoBeforeItsInput() throws {
        let long = try notice(["a": String(repeating: "x", count: 1_000)], reason: String(repeating: "y", count: 1_000))
        XCTAssertFalse(long.canApprove)
        XCTAssertEqual(long.text, "Asks to run create_issue on Linear\nOpen to see the whole call.\na: " + String(repeating: "x", count: 296) + "…\nAlfred says: "
            + String(repeating: "y", count: 199) + "…")
        // In the first four lines of 28 characters, however long the names are: "Asks to run", the tool, "on" and the service.
        let names = try notice([:], tool: String(repeating: "t", count: 64), service: String(repeating: "s", count: 100))
        XCTAssertEqual(names.text.split(separator: "\n").map(\.count), [12 + 28 + 4 + 24, 27, 25])
        // A device that shows less than this call needs has the same words for it.
        let short = try notice(["title": "Weekly notes"])
        XCTAssertTrue(short.canApprove)
        XCTAssertEqual(short.call, "Asks to run create_issue on Linear\ntitle: Weekly notes")
        XCTAssertEqual(short.text, short.call + "\nAlfred says: As you asked")
        XCTAssertEqual(short.openText, "Asks to run create_issue on Linear\nOpen to see the whole call.\ntitle: Weekly notes\nAlfred says: As you asked")
    }

    func testCharactersOneCannotSeeShowAsTheirNumbers() throws {
        for (hidden, number) in [("\u{202E}", "202E"), ("\u{2066}", "2066"), ("\u{200B}", "200B"), ("\u{200D}", "200D"), ("\u{FEFF}", "FEFF"), ("\u{AD}", "00AD"),
                                 ("\u{0}", "0000"), ("\u{7}", "0007"), ("\u{1B}", "001B"), ("\r", "000D"), ("\u{85}", "0085"), ("\u{2028}", "2028"),
                                 ("\u{3164}", "3164"), ("\u{2800}", "2800"), ("\u{FE0F}", "FE0F"), ("\u{E0061}", "E0061"), ("\u{E000}", "E000")] {
            let notice = try notice(["a": "x\(hidden)y"])
            XCTAssertTrue(notice.text.contains("a: x<U+\(number)>y\n"), number)
            XCTAssertFalse(notice.canApprove, number)
            XCTAssertFalse(try self.notice(["a": "1"], service: "x\(hidden)y").canApprove, number)
            XCTAssertFalse(try self.notice(["x\(hidden)y": "1"]).canApprove, number)
            XCTAssertTrue(try self.notice([:], reason: "x\(hidden)y").text.contains("says: x<U+\(number)>y"), number)
        }
        // Letters that run from right to left are shown as they are, but leave Approve to the app.
        let hebrew = try notice(["a": "שלום"])
        XCTAssertTrue(hebrew.text.contains("a: שלום"))
        XCTAssertFalse(hebrew.canApprove)
        for plain in ["Grüße, 漢字", "👍🏽 ❤️ 👨‍👩‍👧 1️⃣", "one\r\ntwo\tthree"] {
            XCTAssertEqual(CallText.visible(plain), plain.replacingOccurrences(of: "\r\n", with: "\n"))
        }
        XCTAssertTrue(try notice(["a": "Grüße 👍🏽 ❤️ 👨‍👩‍👧"]).canApprove)
    }

    func testARowIsTheWholeCallOnlyWithOneShortValue() {
        func row(_ input: String, tool: String = "delete_comment") -> String? {
            LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Linear", tool: tool, input: input, reason: "r", createdAt: Date()).wholeRow
        }
        XCTAssertEqual(row(#"{"id":"NOO-412"}"#), "id: NOO-412")
        XCTAssertEqual(row(#"{"id":""}"#), "id: (empty)")
        XCTAssertEqual(row("{}"), "")
        XCTAssertEqual(row(#"{"body":"**All**\nof it"}"#), "body: **All** ⏎ of it")
        for more in [#"{"a":"1","b":"2"}"#, #"{"id":"\#(String(repeating: "x", count: 60))"}"#, #"{"id":"x\u202ey"}"#, "no JSON"] { XCTAssertNil(row(more), more) }
        XCTAssertNil(CallText.count(of: 1))
        XCTAssertEqual(CallText.count(of: 5), "5 values")
    }

    func testAnInputThatSaysMoreThanItsValuesHasNoApprove() {
        XCTAssertTrue(notice(#"{"a":"1"}"#).canApprove)
        XCTAssertTrue(notice(#"{"a":"https:\/\/a.example"}"#).canApprove)
        XCTAssertTrue(notice(#"{"a":"https://a.example"}"#).canApprove)
        XCTAssertFalse(notice(#"{"a":"1","a":"2"}"#).canApprove, "A name given twice")
        for (input, line) in [("[1,2]", "input: [1,2]"), ("no JSON", "input: no JSON"), ("", "input: (empty)")] {
            XCTAssertFalse(notice(input).canApprove, input)
            XCTAssertTrue(notice(input).text.contains("\n\(line)\n"), input)
        }
    }

    func testTheWholeCallInTheAppLeavesNothingOutEither() {
        let approval = LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Linear", tool: "t",
                                    input: #"{"b":"two\nlines\u202e","a":{"x":[1,"\/"]},"c":""}"#, reason: "", createdAt: Date())
        XCTAssertEqual(approval.inputLines.map(\.name), ["a", "b", "c"])
        XCTAssertEqual(approval.inputLines.map(\.value), [#"{"x":[1,"/"]}"#, "two\nlines<U+202E>", ""])
        XCTAssertEqual(CallText.lines(of: "no JSON").map(\.value), ["no JSON"])
    }
}
