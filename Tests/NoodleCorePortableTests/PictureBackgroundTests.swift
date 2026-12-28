// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

/// A JPEG becomes a conversation's background wherever NoodleCore runs. Without ImageIO nothing is redrawn: the app
/// made the JPEG, as Noodle for Windows does, so it is kept as it came, and any other picture is refused.
final class PictureBackgroundTests: XCTestCase {
    func testAJPEGBecomesTheBackground() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-picture-background-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let conversation = try repository.createAgent(named: "Ada").conversation.id

        let background = try repository.setBackground(conversationID: conversation, imageData: PicturesTests.jpeg)

        let url = try XCTUnwrap(repository.backgroundImageURL(background, conversationID: conversation))
        XCTAssertEqual(Pictures.mediaType(at: url), "image/jpeg")
        XCTAssertEqual(try repository.loadBackground(conversationID: conversation), background)
        #if !canImport(ImageIO)
        XCTAssertEqual(try Data(contentsOf: url), PicturesTests.jpeg)
        XCTAssertThrowsError(try repository.setBackground(conversationID: conversation, imageData: PicturesTests.png))
        XCTAssertEqual(try repository.loadBackground(conversationID: conversation), background,
                       "A picture refused leaves the background as it was")
        #endif
    }
}
