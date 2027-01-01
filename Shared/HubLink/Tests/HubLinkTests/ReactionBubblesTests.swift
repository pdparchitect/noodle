// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class ReactionBubblesTests: XCTestCase {
    func testSingleBubblesAndLegacyPositions() {
        let file = UUID()
        let text = ReactionBubbles(body: "Hi", layout: .paragraphs, segmentCount: 1, attachments: [])
        XCTAssertNil(text.target(at: .segment(0)))
        XCTAssertEqual(text.position(for: nil), .segment(0))
        let voice = ReactionBubbles(body: "Voice message", layout: .together, segmentCount: 0, attachments: [file])
        XCTAssertNil(voice.target(at: .attachment(file)))
        XCTAssertEqual(voice.position(for: nil), .files)
        XCTAssertEqual(voice.position(for: ReactionPart(text: "Voice message")), .files)
    }

    func testCaptionAndIndependentFiles() {
        let a = UUID(), b = UUID()
        let mixed = ReactionBubbles(body: "Read this", layout: .together, segmentCount: 1, attachments: [a, b])
        XCTAssertEqual(mixed.target(at: .segment(0)), ReactionPart(text: "Read this"))
        for id in [a, b] {
            let part = mixed.target(at: .attachment(id))
            XCTAssertEqual(part, ReactionPart(attachmentID: id))
            XCTAssertEqual(mixed.position(for: part), .attachment(id))
        }
        XCTAssertEqual(mixed.position(for: ReactionPart(attachmentID: UUID())), .segment(0))
        let files = ReactionBubbles(body: "Sent 2 attachments", layout: .chunks, segmentCount: 0, attachments: [a, b])
        XCTAssertEqual(files.position(for: nil), .files)
        XCTAssertEqual(files.target(at: .attachment(b)), ReactionPart(attachmentID: b))
        XCTAssertEqual(files.position(for: ReactionPart(attachmentID: b)), .attachment(b))
    }

    func testReflowPreservesEachOriginalTarget() throws {
        let prefix = String(repeating: "x", count: 500)
        let body = "\(prefix) one\n\n\(prefix) two"
        let split = ReactionBubbles(body: body, layout: .paragraphs, segmentCount: 2, attachments: [])
        let first = try XCTUnwrap(split.target(at: .segment(0)))
        let second = try XCTUnwrap(split.target(at: .segment(1)))
        XCTAssertEqual(second, ReactionPart(text: prefix, occurrence: 2))
        XCTAssertEqual(split.position(for: first), .segment(0))
        XCTAssertEqual(split.position(for: second), .segment(1))
        XCTAssertEqual(split.position(for: ReactionPart(text: "missing")), .segment(0))
        let merged = ReactionBubbles(body: body, layout: .together, segmentCount: 1, attachments: [])
        let groups = Dictionary(grouping: [first, second]) { merged.position(for: $0) }
        XCTAssertEqual(groups[.segment(0)], [first, second])
        XCTAssertNil(merged.target(at: .segment(0)))
    }

    func testTablesTargetTheirSourceMarkdown() {
        let table = "A | B\n---|---\n1 | 2"
        let body = "Intro\n\n\(table)\n\nEnd"
        let bubbles = ReactionBubbles(body: body, layout: .chunks, segmentCount: 3, attachments: [])
        XCTAssertEqual(bubbles.target(at: .segment(1)), ReactionPart(text: table))
        XCTAssertEqual(bubbles.position(for: ReactionPart(text: "1 | 2")), .segment(1))
        XCTAssertEqual(bubbles.position(for: ReactionPart(text: "End")), .segment(2))
    }
}
