// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreGraphics
@testable import NoodleMobile
import Testing

struct GroupAvatarTests {
    /// A group with one bot shows it where the first of two sits, off the middle, so it doesn't read as the bot's own picture.
    @Test func oneBotSitsWhereTheFirstOfTwoDoes() {
        #expect(GroupAvatar.scale(1) == GroupAvatar.scale(2))
        let one = GroupAvatar.offset(0, of: 1, size: 40)
        #expect(one == GroupAvatar.offset(0, of: 2, size: 40))
        #expect(one.width < 0 && one.height < 0)
    }
}
