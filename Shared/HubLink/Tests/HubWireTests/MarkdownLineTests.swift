// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubWire
import XCTest

final class MarkdownLineTests: XCTestCase {
    func testEachLineIsWhatItIs() {
        let body = "# Title\nSome **bold** text\n\n- one\n  - nested\n2) second\n> quoted\n---\n```swift\nlet x = 1\n```\nafter"
        XCTAssertEqual(MarkdownLine.lines(of: body), [
            .heading("Title"),
            .text("Some **bold** text"),
            .blank,
            .bullet(indent: "", text: "one"),
            .bullet(indent: "  ", text: "nested"),
            .numbered(indent: "", marker: "2)", text: "second"),
            .quote("quoted"),
            .rule,
            .code("let x = 1"),
            .text("after"),
        ])
    }

    func testCodeIsTakenAsWritten() {
        XCTAssertEqual(MarkdownLine.lines(of: "```\n# not a heading\n- not a bullet\n```"),
                       [.code("# not a heading"), .code("- not a bullet")])
    }

    func testAnyNewlineEndsALine() {
        XCTAssertEqual(MarkdownLine.lines(of: "# Title\r\n- one\rtwo\r\n\r\nend"),
                       [.heading("Title"), .bullet(indent: "", text: "one"), .text("two"), .blank, .text("end")])
    }

    func testMarkersNeedTheirSpace() {
        XCTAssertEqual(MarkdownLine.lines(of: "#hashtag\n-5 degrees\n1.5 litres"),
                       [.text("#hashtag"), .text("-5 degrees"), .text("1.5 litres")])
    }
}
