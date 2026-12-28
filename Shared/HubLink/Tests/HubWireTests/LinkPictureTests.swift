// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class LinkPictureTests: XCTestCase {
    /// A Hub lists its bots' pictures by digest, a device's own bots with the picture: either says it is worn.
    func testAPictureIsShownByABotListedWithItOrItsDigest() {
        let listed = Data([1, 2, 3]), kept = Data([4, 5, 6])
        var hubBot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Leo", provider: "codex"), createdAt: Date())
        hubBot.draft.avatarImageDigest = LinkPicture.digest(listed)
        let ownBot = LinkBot(id: UUID(), conversationID: UUID(),
                             draft: LinkBotDraft(name: "Ada", provider: "codex", avatarImageData: kept), createdAt: Date())
        let shown = LinkPicture.shown(by: [hubBot, ownBot])
        XCTAssertTrue(shown(listed))
        XCTAssertTrue(shown(kept))
        XCTAssertFalse(shown(Data([7, 8, 9])))
    }
}
