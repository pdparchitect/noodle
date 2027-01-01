// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class ReactionPartTests: XCTestCase {
    func testRepeatedWordsSurviveDifferentLayouts() {
        let body = "Ready? Later.\n\nReady?\n\nReady?"
        let parts = MessageSegment.reactionParts(in: body, layout: .paragraphs)
        XCTAssertEqual(parts, [ReactionPart(text: "Ready? Later."), ReactionPart(text: "Ready?", occurrence: 2),
                               ReactionPart(text: "Ready?", occurrence: 3)])
        for (index, part) in parts.enumerated() {
            XCTAssertTrue(part.isValid(in: body, attachmentIDs: []))
            XCTAssertEqual(part.segmentIndex(in: body, layout: .paragraphs), index)
            XCTAssertEqual(part.segmentIndex(in: body, layout: .chunks), 0)
            XCTAssertEqual(part.segmentIndex(in: body, layout: .together), 0)
        }
    }

    func testChunkWhoseWordsAlsoSpanThePreviousBreak() throws {
        let body = String(repeating: "x", count: MessageTextLayout.chunkLength - 1) + "\n\nQ\n\nQ\n\nQ"
        let last = try XCTUnwrap(MessageSegment.reactionParts(in: body, layout: .chunks).last)
        XCTAssertEqual(last, ReactionPart(text: "Q\n\nQ", occurrence: 2))
        XCTAssertEqual(last.segmentIndex(in: body, layout: .chunks), 1)
        XCTAssertEqual(last.segmentIndex(in: body, layout: .paragraphs), 2)
    }

    func testQuotesUseOriginalWhitespaceAndTableMarkdown() {
        let table = "A | B\n---|---\n1 | 2 | 3"
        let body = "Intro:\n \n\nFirst.\n\n\(table)\n\nMore.\n\n\(table)"
        let chunks = MessageSegment.reactionParts(in: body, layout: .chunks)
        XCTAssertEqual(chunks, [ReactionPart(text: "Intro:\n \n\nFirst."), ReactionPart(text: table),
                                ReactionPart(text: "More."), ReactionPart(text: table, occurrence: 2)])
        XCTAssertEqual(chunks.map { $0.segmentIndex(in: body, layout: .paragraphs) }, [0, 2, 3, 4])
        XCTAssertEqual(ReactionPart(text: "1 | 2").segmentIndex(in: body, layout: .paragraphs), 2)
        let code = "Start\n\n```\nA | B\n---|---\n\n1 | 2\n```\n\nDone"
        for layout in MessageTextLayout.allCases {
            let parts = MessageSegment.reactionParts(in: code, layout: layout)
            XCTAssertEqual(parts.count, MessageSegment.split(code, layout: layout).count)
            for (index, part) in parts.enumerated() {
                XCTAssertEqual(part.segmentIndex(in: code, layout: layout), index)
            }
        }
    }

    func testLongQuotesCountOccurrencesOfTheStoredPrefix() throws {
        let prefix = String(repeating: "a", count: 499) + "👩🏽‍💻"
        let body = "\(prefix) First.\n\n\(prefix) Second."
        let parts = MessageSegment.reactionParts(in: body, layout: .paragraphs)
        XCTAssertEqual(parts, [ReactionPart(text: prefix), ReactionPart(text: prefix, occurrence: 2)])
        for (index, part) in parts.enumerated() {
            XCTAssertTrue(part.isValid(in: body, attachmentIDs: []))
            XCTAssertEqual(part.segmentIndex(in: body, layout: .chunks), index)
            XCTAssertEqual(part.segmentIndex(in: body, layout: .together), 0)
        }
        let oversized = ReactionPart(text: prefix + " ")
        let decoded = try JSONDecoder().decode(ReactionPart.self, from: JSONEncoder().encode(oversized))
        XCTAssertFalse(decoded.isValid(in: body, attachmentIDs: []))
        XCTAssertNil(decoded.segmentIndex(in: body, layout: .paragraphs))
    }

    func testLongLeadingWhitespaceCannotHideTheQuote() {
        let body = "Only words\n\n" + String(repeating: " ", count: 501) + "Only words"
        let part = MessageSegment.reactionParts(in: body, layout: .paragraphs).last
        XCTAssertEqual(part, ReactionPart(text: "Only words", occurrence: 2))
        XCTAssertEqual(part?.segmentIndex(in: body, layout: .paragraphs), 1)
    }

    func testInvalidTargetsAndAttachments() {
        let file = UUID()
        let attachment = ReactionPart(attachmentID: file)
        XCTAssertTrue(attachment.isValid(in: "", attachmentIDs: [file]))
        XCTAssertFalse(attachment.isValid(in: "", attachmentIDs: [UUID()]))
        XCTAssertNil(attachment.segmentIndex(in: "file", layout: .paragraphs))
        for target in [ReactionPart(text: ""), ReactionPart(text: " "), ReactionPart(text: "gone"),
                       ReactionPart(text: "one", occurrence: 0), ReactionPart(text: "one", occurrence: Int.max)] {
            XCTAssertFalse(target.isValid(in: "one two", attachmentIDs: [file]))
            XCTAssertNil(target.segmentIndex(in: "one two", layout: .together))
        }
    }

    func testOptionalPartOnRequestsAndReactions() throws {
        struct OldReaction: Codable, Equatable {
            let author: LinkMessage.Author
            let emoji: String
        }
        struct OldChange: Codable, Equatable {
            let conversationID: UUID
            let messageID: UUID
            let emoji: String
            let present: Bool
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let old = OldReaction(author: .you, emoji: "👍")
        let change = OldChange(conversationID: UUID(), messageID: UUID(), emoji: old.emoji, present: true)
        let whole = try decoder.decode(LinkReaction.self, from: encoder.encode(old))
        XCTAssertNil(whole.part)
        var request = try decoder.decode(LinkReactionChange.self, from: encoder.encode(change))
        XCTAssertNil(request.part)
        for part in [ReactionPart(text: "Second?", occurrence: 2), ReactionPart(attachmentID: UUID())] {
            let reaction = LinkReaction(author: .you, emoji: old.emoji, part: part)
            XCTAssertNotEqual(reaction, whole)
            XCTAssertEqual(try decoder.decode(OldReaction.self, from: encoder.encode(reaction)), old)
            XCTAssertEqual(try decoder.decode(LinkReaction.self, from: encoder.encode(reaction)), reaction)
            request.part = part
            XCTAssertEqual(try decoder.decode(OldChange.self, from: encoder.encode(request)), change)
            let wire = try LinkProtocol.encode(LinkRequest.react(request))
            guard case .react(let received) = try LinkProtocol.decode(wire).get() else { return XCTFail() }
            XCTAssertEqual(received, request)
        }
    }
}
