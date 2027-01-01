// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodletRuntime

final class CardClipTests: XCTestCase {
    @MainActor func testStillUntilActiveAndNoResultAfterLeaving() async {
        var loads = 0
        for (active, reduced, revision) in [(false, false, "1"), (true, true, "1"), (true, false, nil)] {
            let result = await CardClip.afterRest(active: active, reduced: reduced, revision: revision) { _ in
                loads += 1
                return nil
            }
            XCTAssertNil(result)
        }
        XCTAssertEqual(loads, 0)
        let left = Task {
            await CardClip.afterRest(active: true, reduced: false, revision: "1") { _ in
                loads += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return URL(filePath: "/preview.mp4")
            }
        }
        let result = await left.value
        XCTAssertNil(result)
        XCTAssertEqual(loads, 1)
    }
}
