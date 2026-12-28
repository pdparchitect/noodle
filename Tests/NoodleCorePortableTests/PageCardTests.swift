// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

final class PageCardTests: XCTestCase {
    private let page = URL(string: "https://example.com/news/today")!

    func testAPagesOwnTagsMakeItsCard() {
        let card = PageCard(html: """
        <html><head><title>Fallback</title>
        <META content='Tom &amp; Ada&#8217;s  \n news &#x2014; today' property="og:title">
        <meta name=twitter:title content="Other"><meta property="og:image" content="/pictures/a.jpg?w=2&amp;h=1">
        </head></html>
        """, at: page)
        XCTAssertEqual(card.title, "Tom & Ada’s news — today")
        XCTAssertEqual(card.picture?.absoluteString, "https://example.com/pictures/a.jpg?w=2&h=1")
    }

    func testAPageWithoutTagsHasItsTitleAndNoPicture() {
        let card = PageCard(html: "<title lang=en>\nJust &lt;this&gt; &unknown; AT&T\n</title>", at: page)
        XCTAssertEqual(card.title, "Just <this> &unknown; AT&T")
        XCTAssertNil(card.picture)
        XCTAssertNil(PageCard(html: "not a page", at: page).title)
    }

    func testAPictureOnThisComputerOrItsNetworkIsNeverFetched() {
        for picture in ["http://localhost/a.png", "http://192.168.1.4/a.png", "http://router/a.png", "http://2130706433/a.png", "file:///etc/passwd", "http://user:secret@example.com/a.png"] {
            XCTAssertNil(PageCard(html: #"<meta property="og:image" content="\#(picture)">"#, at: page).picture, picture)
        }
    }

    /// A page made to be slow to read is still read in a moment: the time must not grow with the square of its size. Each
    /// of these took a busy computer many seconds or minutes, so the limit is far above what they need now.
    func testAHostilePageIsReadInAMoment() {
        let size = 1 << 16
        func filled(_ piece: String) -> String { String(repeating: piece, count: size / piece.utf8.count) }
        let pages = [
            "tags never closed": filled("<meta "), "titles never closed": filled("<title>"), "title tags never closed": filled("<title "),
            "a name that never ends": "<meta " + filled("a") + ">", "names without values": "<meta " + filled("a ") + ">",
            "a value never closed": "<meta " + filled("a='") + ">", "quotes in turn": filled("<meta \"'\"' "),
            "many whole tags": filled("<meta name=a content=b>"), "references never ended": "<title>" + filled("&") + "</title>",
        ]
        for (name, html) in pages {
            let start = ContinuousClock.now
            _ = PageCard(html: html, at: page)
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(5), name)
        }
        let card = PageCard(html: filled("<meta ") + #"<meta property="og:title" content="Found">"#, at: page)
        XCTAssertEqual(card.title, "Found")
    }
}
