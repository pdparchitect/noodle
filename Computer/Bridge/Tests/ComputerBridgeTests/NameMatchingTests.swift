import ComputerBridge
import Foundation
import XCTest

/// A computer named however it was typed: any case, typographic or plain apostrophes and quotes, or its ID. One
/// rule, for Noodle Computer's tools on every system and for the Hub.
final class ComputerNameTests: XCTestCase {
    private struct Named { let id: UUID; let name: String }

    func testNamesMatchWhateverCaseApostrophesAndQuotesTheyWereTypedWith() {
        XCTAssertTrue(ComputerName.same("James’s Computer", "james's computer"))
        XCTAssertTrue(ComputerName.same("The “Lab”", "the \"lab\""))
        XCTAssertTrue(ComputerName.same("Ada`s", "ada's"))
        XCTAssertFalse(ComputerName.same("Lab", "Lab 2"))
    }

    func testAComputerIsFoundByItsIDOrItsName() {
        let lab = Named(id: UUID(), name: "Lab"), james = Named(id: UUID(), name: "James’s Computer"),
            again = Named(id: UUID(), name: "james's computer")
        let all = [lab, james, again]
        XCTAssertEqual(ComputerName.matches(all, named: "lab", id: \.id, name: \.name).map(\.id), [lab.id])
        XCTAssertEqual(ComputerName.matches(all, named: james.id.uuidString, id: \.id, name: \.name).map(\.id), [james.id],
                       "By its ID, whatever its name shares")
        XCTAssertEqual(ComputerName.matches(all, named: "James's Computer", id: \.id, name: \.name).count, 2, "Both, for the caller to say so")
        XCTAssertEqual(ComputerName.matches(all, named: "Den", id: \.id, name: \.name).count, 0)
    }
}
