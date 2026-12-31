// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreGraphics
@testable import NoodleMobile
import Testing

@MainActor @Suite struct LibraryPeekTests {
    /// Holding a card shows it as large as the window allows, in its picture's shape, and leaves room for the menu.
    @Test func aCardHeldIsShownLarge() {
        let phone = CGSize(width: 393, height: 852)
        #expect(LibraryPeek.size(of: CGSize(width: 1600, height: 1000), in: phone) == CGSize(width: 361, height: 361 * 0.625))
        #expect(LibraryPeek.size(of: nil, in: phone).width == 361)
        let tall = LibraryPeek.size(of: CGSize(width: 400, height: 1200), in: phone)
        #expect(tall.height <= 852 * 0.55 && tall.width == 361)
        #expect(LibraryPeek.size(of: nil, in: CGSize(width: 1024, height: 1366)).width == 640)
    }
}
