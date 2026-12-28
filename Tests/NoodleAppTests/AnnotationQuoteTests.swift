// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest
@testable import Noodle

/// How a comment shows what it quotes, in the conversation and in its window.
final class AnnotationQuoteTests: XCTestCase {
    /// A quoted message shows without its Markdown, which comments made on a phone could carry, and so does the comment.
    /// Text quoted from a file is shown as it is.
    func testAQuotedMessageIsDrawnAndAFilesTextIsNot() throws {
        let source = ConversationAttachment(conversationID: UUID(), originalFilename: "a.txt", storedFilename: "a.txt",
                                            mediaType: "text/plain", byteCount: 1)
        let message = AttachmentAnnotation(source: source, quote: "**#669 is ready**", comment: "Merged *now*", sourceMessageID: UUID())
        let quote = try XCTUnwrap(message.shownQuote)
        XCTAssertEqual(String(quote.characters), "#669 is ready")
        XCTAssertEqual(quote.runs.first?.inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertEqual(String(message.shownComment.characters), "Merged now")

        let file = AttachmentAnnotation(source: source, quote: "**#669 is ready**", comment: "Why?")
        let text = try XCTUnwrap(file.shownQuote)
        XCTAssertEqual(String(text.characters), "**#669 is ready**")
    }
}
