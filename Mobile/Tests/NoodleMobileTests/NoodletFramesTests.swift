// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import JavaScriptCore
import XCTest

@testable import NoodleMobile

@MainActor final class NoodletFramesTests: XCTestCase {
    func testStillPageAndSlowAnimation() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript("""
        var window = this, document = this, queue = [], batches = [];
        function addEventListener() {}
        function removeEventListener() {}
        function setTimeout() { return 1; }
        function clearTimeout() {}
        var webkit = {messageHandlers: {noodleFrameTimes: {postMessage: b => batches.push(b)}}};
        function requestAnimationFrame(f) { return queue.push(f); }
        function frame(t) { queue.splice(0).forEach(f => f(t)); }
        function animate() { requestAnimationFrame(animate); }
        """)
        js.evaluateScript(NoodletFrames.script)
        js.evaluateScript("requestAnimationFrame(() => {}); frame(0); frame(5000);")
        XCTAssertEqual(js.evaluateScript("queue.length + batches.length")?.toInt32(), 0)
        js.evaluateScript("""
        animate(); animate();
        frame(7000); frame(7100); frame(7200); frame(7300); frame(9300);
        __noodleStopFrameTimes();
        """)
        XCTAssertNil(js.exception)
        var rates = NoodletFrameRates()
        rates.page(try XCTUnwrap(js.evaluateScript("batches.flat()")?.toArray()))
        XCTAssertEqual(rates.late, 4)
        XCTAssertEqual(rates.typical, 10)
        XCTAssertEqual(rates.slowest, 0.5)
    }

    func testDisplayGapsDeduplicateAndExcludeIdleAndPausedTime() {
        var rates = NoodletFrameRates()
        rates.displayed(sequence: 1, time: 0)
        rates.displayed(sequence: 1, time: 1)
        rates.displayed(sequence: 2, time: 10)
        XCTAssertNil(rates.typical)
        rates.displayed(sequence: 3, time: 10.033)
        rates.pause()
        rates.displayed(sequence: 4, time: 11)
        rates.displayed(sequence: 5, time: 11.033)
        rates.displayed(sequence: 6, time: 11.133)
        XCTAssertEqual(rates.late, 1)
        XCTAssertEqual(rates.typical, 30)
        XCTAssertEqual(rates.slowest ?? 0, 10, accuracy: 0.001)
        rates.displayed(sequence: 7, time: 13.133)
        rates.displayed(sequence: 8, time: 15.133)
        XCTAssertEqual(rates.late, 3)
    }

    func testCardTitlesSynthesizedFromFilenamesAreOmitted() {
        var attachment = LinkAttachment(id: UUID(), filename: "Private.webloc", mediaType: "application/x-webloc",
                                        byteCount: 1, card: LinkCardInfo(title: "Private.webloc", streamOnly: true))
        XCTAssertNil(attachment.performanceCardTitle)
        attachment.card?.title = "Private"
        XCTAssertNil(attachment.performanceCardTitle)
        attachment.filename = "Private"
        XCTAssertNil(attachment.performanceCardTitle)
        attachment.card?.title = "Puzzle"
        XCTAssertEqual(attachment.performanceCardTitle, "Puzzle")
    }

    func testOnlyBoundedNumericSamplesAndExplicitTitles() {
        var rates = NoodletFrameRates()
        rates.page(["100", "secret", true, Double.nan, Double.infinity, 100000] as [Any])
        rates.page(Array(repeating: 100, count: 65))
        XCTAssertNil(rates.typical)
        XCTAssertEqual(rates.late, 0)
        var item = LiveItem(source: .card(conversationID: UUID(), attachmentID: UUID()),
                            kind: .noodlet, title: "secret-filename", symbol: "gamecontroller")
        XCTAssertEqual(item.performanceTitle, "")
        item.cardTitle = "Puzzle"
        XCTAssertEqual(item.performanceTitle, "Puzzle")
    }
}
