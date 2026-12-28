// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubClient
import XCTest

/// What a client does the same on every system it runs on, whatever each system offers for it.
@MainActor final class PlatformTests: XCTestCase {
    /// A file sent to a conversation says what kind it is, as the Mac's own file types would.
    func testFilesAreSentWithTheirType() {
        let expected = [
            "photo.png": "image/png", "photo.JPG": "image/jpeg", "photo.jpeg": "image/jpeg", "anim.gif": "image/gif",
            "image.heic": "image/heic", "image.webp": "image/webp", "report.pdf": "application/pdf",
            "notes.txt": "text/plain", "data.json": "application/json", "page.html": "text/html",
            "sheet.csv": "text/csv", "archive.zip": "application/zip", "clip.mp4": "video/mp4",
            "voice.m4a": "audio/x-m4a", "song.mp3": "audio/mpeg", "unknown.qqq": "application/octet-stream",
            "no-extension": "application/octet-stream",
        ]
        for (name, type) in expected {
            XCTAssertEqual(HubChats.mediaType(of: URL(fileURLWithPath: "/tmp/\(name)")), type, name)
        }
    }
}
