// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest

/// Long messages fold the same on every platform, the Windows app's included.
final class LongTextPolicyTests: XCTestCase {
    func testAMessageFoldsPastItsLengthOrItsLinesWithText() {
        let list = (1...4).map { section in "Section \(section):\n" + (1...3).map { "- item \($0)" }.joined(separator: "\n") }
            .joined(separator: "\n\n") + "\n\nEnd."
        XCTAssertFalse(LongTextPolicy.foldsMessage(list))
        XCTAssertFalse(LongTextPolicy.foldsMessage(Array(repeating: "line", count: 20).joined(separator: "\n\n")))
        XCTAssertTrue(LongTextPolicy.foldsMessage(Array(repeating: "line", count: 21).joined(separator: "\n")))
        XCTAssertTrue(LongTextPolicy.foldsMessage(String(repeating: "é", count: 1_201)))
        XCTAssertTrue(LongTextPolicy.requiresPreview(list))
    }
}
