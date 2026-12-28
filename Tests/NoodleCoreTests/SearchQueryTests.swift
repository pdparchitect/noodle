// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

/// How the pickers and Add Tools search: every word of the query somewhere in what a row shows, in any order, whatever
/// the case or accents.
final class SearchQueryTests: XCTestCase {
    func testEveryWordMustBeInTheNameOrDescriptionInAnyOrder() {
        let badger = ["Calm Badger", "GitHub Security Architect"]
        XCTAssertTrue(SearchQuery.matches("", badger))
        XCTAssertTrue(SearchQuery.matches("badger", badger))
        XCTAssertTrue(SearchQuery.matches("architect", badger), "the description counts")
        XCTAssertTrue(SearchQuery.matches("security github", badger), "in any order")
        XCTAssertTrue(SearchQuery.matches("  calm   ARCH ", badger))
        XCTAssertFalse(SearchQuery.matches("github lynx", badger), "every word must be there")
        XCTAssertTrue(SearchQuery.matches("zoe", ["Zoë", nil]), "whatever the accents, with no description")
        XCTAssertFalse(SearchQuery.matches("rep", ["Lucky Starling", nil]))
    }
}
