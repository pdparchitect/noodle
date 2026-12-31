// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Foundation
import HubCore
import HubLink
import NoodleCore
import XCTest

@MainActor final class HubAccessPictureTests: XCTestCase {
    /// A photo is kept beside the file every check-in rewrites, not in it, and goes with its user.
    func testPicturesSurviveARelaunchAndLeaveWithTheirUser() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-access-\(UUID())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("access.json")
        let access = HubAccess(url: url)
        let user = try access.addUser(named: "Ada")
        let photo = try smallJPEG()
        try access.setAvatar(LinkAvatar(colour: 3, image: photo), for: user)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains(photo.base64EncodedString()))

        let reopened = HubAccess(url: url)
        XCTAssertEqual(reopened.avatar(of: user.id), LinkAvatar(colour: 3, imageDigest: LinkPicture.digest(photo)))
        XCTAssertEqual(reopened.picture(of: user.id), photo)

        reopened.remove(user)
        XCTAssertNil(reopened.picture(of: user.id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("People").path), [])
    }
}

/// A small JPEG, as devices send pictures.
func smallJPEG() throws -> Data {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                                samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
}
