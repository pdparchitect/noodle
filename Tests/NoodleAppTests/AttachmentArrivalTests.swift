// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import SwiftUI
import XCTest
@testable import Noodle

/// A bubble whose file is only on its Hub, once the file comes down.
@MainActor final class AttachmentArrivalTests: HiddenViewTests {
    private final class Asked { var count = 0 }

    /// A Hub that could not be asked for the picture is asked again when the row shows again; one that has none is not.
    func testAPictureThatFailedIsAskedForAgainButNotOneTheHubLacks() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arrival-\(UUID()).png")
        let picture = ConversationAttachment(conversationID: UUID(), originalFilename: "Red.png", storedFilename: "Red.png",
                                             mediaType: "image/png", byteCount: 1)
        let asked = Asked()
        func bubble(isShown: Bool) -> AttachmentInlinePreview {
            AttachmentInlinePreview(attachment: picture, fileURL: file, hubPreview: {
                asked.count += 1
                if asked.count == 1 { throw URLError(.networkConnectionLost) }
                return nil
            }, shouldLoad: isShown, isSelected: false, select: {}, preview: {})
        }
        let view = host(bubble(isShown: true))
        try await wait { asked.count == 1 }
        for expected in [2, 2] {
            view.rootView = bubble(isShown: false)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            view.rootView = bubble(isShown: true)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            try await wait { asked.count >= expected }
            XCTAssertEqual(asked.count, expected)
        }
    }

    /// #680: with no picture from the Hub, the bubble stayed a placeholder after its file was opened, until
    /// its row was scrolled away and back.
    func testAPictureShowsOnceItsFileComesDownWithoutScrolling() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arrival-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let picture = ConversationAttachment(conversationID: UUID(), originalFilename: "Red.png", storedFilename: "Red.png",
                                             mediaType: "image/png", byteCount: 1)
        let asked = Asked()
        func bubble(isHere: Bool) -> AttachmentInlinePreview {
            let hubPreview: (() async -> URL?)? = isHere ? nil : { asked.count += 1; return nil }
            return AttachmentInlinePreview(attachment: picture, fileURL: file, hubPreview: hubPreview, shouldLoad: true,
                                           isSelected: false, select: {}, preview: {})
        }
        let view = host(bubble(isHere: false))
        try await wait { asked.count == 1 }
        XCTAssertNil(AttachmentThumbnailCache.shared.object(forKey: file as NSURL))

        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
        view.rootView = bubble(isHere: true)
        try await wait { AttachmentThumbnailCache.shared.object(forKey: file as NSURL) != nil }
    }
}
