import Foundation
import HubWire
import XCTest

/// How every client and noodlectl write usage.
final class LinkUsageFormatTests: XCTestCase {
    func testTokensAreCountedAsNoodlectlCountsThem() {
        XCTAssertEqual(LinkUsageSummary.shown(tokens: 950), "950")
        XCTAssertEqual(LinkUsageSummary.shown(tokens: 12_345), "12k")
        XCTAssertEqual(LinkUsageSummary.shown(tokens: 4_500_000), "4.5M")
        XCTAssertEqual(LinkUsageSummary.shown(cost: 1.5), "$1.50")
    }
}
