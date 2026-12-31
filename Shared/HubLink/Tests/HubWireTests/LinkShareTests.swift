// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class LinkShareTests: XCTestCase {
    func testOnlyAWaitingShareNeedsAnAnswer() {
        var share = used(openedUntil: nil)
        share.requested = true
        share.state = .waiting
        XCTAssertTrue(share.needsAnswer)
        for state in [LinkShare.State.shared, .used, .expired, .declined, .removed, .withdrawn] {
            share.state = state
            XCTAssertFalse(share.needsAnswer, state.rawValue)
        }
        XCTAssertFalse(used(openedUntil: Date().addingTimeInterval(600)).needsAnswer)
    }

    private func used(openedUntil: Date?) -> LinkShare {
        LinkShare(id: UUID(), requested: false, items: [.init(name: "Notes", kind: .file)], state: .used, once: true, createdAt: Date(), openedUntil: openedUntil)
    }

    func testOnlyTheThreeFiniteChoicesAreOfferedAndAnUnknownChoiceFails() throws {
        XCTAssertEqual(LinkShare.Expiry.allCases.map(\.title), ["After One Use", "After 1 Hour", "After 1 Day"])
        XCTAssertThrowsError(try JSONDecoder().decode(LinkShare.Expiry.self, from: Data(#""unknown""#.utf8)))
    }

    func testAnOlderHubCanStillReportAShareWithoutAnEnd() throws {
        let data = Data("""
        {"id":"\(UUID())","requested":false,"items":[{"name":"Notes","kind":"file"}],"state":"shared","once":false,"createdAt":0}
        """.utf8)
        let share = try JSONDecoder().decode(LinkShare.self, from: data)
        XCTAssertEqual(share.expiryText, "Until you remove it")
    }

    /// A single-use file the bot has open is still there to remove, and its card says so.
    func testAUsedFileStillOpenSaysSo() {
        let open = used(openedUntil: Date().addingTimeInterval(600))
        XCTAssertTrue(open.isOpen)
        XCTAssertEqual(open.title, "Used, Still Open")
        XCTAssertNotNil(open.expiryText)
        for closed in [used(openedUntil: nil), used(openedUntil: Date().addingTimeInterval(-1))] {
            XCTAssertFalse(closed.isOpen)
            XCTAssertEqual(closed.title, "Used")
            XCTAssertNil(closed.expiryText)
        }
    }
}
