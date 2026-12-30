// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

final class LowDiskWarningTests: XCTestCase {
    func testItWarnsOnceUntilTheDiskHasRecovered() throws {
        let suite = "low-disk-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func isDue(_ gigabytes: Int64) -> Bool { LowDiskWarning(defaults: defaults).isDue(free: gigabytes * 1_000_000_000) }
        XCTAssertFalse(isDue(40))
        XCTAssertFalse(isDue(15))
        XCTAssertTrue(isDue(14), "It got low")
        XCTAssertFalse(isDue(9), "Told already, also by the app before it was opened again")
        XCTAssertFalse(isDue(17), "A little better is not recovered")
        XCTAssertFalse(isDue(14))
        XCTAssertFalse(isDue(20), "Recovered")
        XCTAssertTrue(isDue(14), "Low again")
    }
}
