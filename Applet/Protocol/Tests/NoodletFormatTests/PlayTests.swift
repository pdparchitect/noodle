// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat
import XCTest

final class PlayTests: XCTestCase {
    func testPlayUsesDeclaredControlsEvenOutsideGames() throws {
        let json = #"{"title":"Player","runtime":"html","entry":"index.html","controls":{"buttons":[{"key":"space"}]}}"#
        var item = try JSONDecoder().decode(NoodletManifest.self, from: Data(json.utf8))
        XCTAssertEqual(item.playCategory, "games")
        XCTAssertTrue(item.isGame)
        XCTAssertTrue(item.pausesWhenSmall)
        for category in NoodletManifest.knownCategories {
            item.category = category
            XCTAssertEqual(item.playCategory, category)
            XCTAssertEqual(item.isGame, category == "games")
            XCTAssertEqual(item.pausesWhenSmall, item.isGame)
            XCTAssertTrue(item.legacyIsGame)
        }
        item.category = "games"
        item.controls = nil
        XCTAssertTrue(item.isGame)
        XCTAssertNil(item.playCategory)
    }
}
