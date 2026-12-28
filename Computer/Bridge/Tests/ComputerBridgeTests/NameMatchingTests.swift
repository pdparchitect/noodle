// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import XCTest

/// A computer named however it was typed: any case, typographic or plain apostrophes and quotes, or its ID. One
/// rule, for Noodle Computer's tools on every system and for the Hub.
final class NameMatchingTests: XCTestCase {
    private struct Named { let id: UUID; let name: String }

    func testNamesMatchWhateverCaseApostrophesAndQuotesTheyWereTypedWith() {
        XCTAssertTrue(NameMatching.same("James’s Computer", "james's computer"))
        XCTAssertTrue(NameMatching.same("The “Lab”", "the \"lab\""))
        XCTAssertTrue(NameMatching.same("Ada`s", "ada's"))
        XCTAssertFalse(NameMatching.same("Lab", "Lab 2"))
    }

    func testAComputerIsFoundByItsIDOrItsName() {
        let lab = Named(id: UUID(), name: "Lab"), james = Named(id: UUID(), name: "James’s Computer"),
            again = Named(id: UUID(), name: "james's computer")
        let all = [lab, james, again]
        XCTAssertEqual(NameMatching.matches(all, named: "lab", id: \.id, name: \.name).map(\.id), [lab.id])
        XCTAssertEqual(NameMatching.matches(all, named: james.id.uuidString, id: \.id, name: \.name).map(\.id), [james.id],
                       "By its ID, whatever its name shares")
        XCTAssertEqual(NameMatching.matches(all, named: "James's Computer", id: \.id, name: \.name).count, 2, "Both, for the caller to say so")
        XCTAssertEqual(NameMatching.matches(all, named: "Den", id: \.id, name: \.name).count, 0)
    }
}
