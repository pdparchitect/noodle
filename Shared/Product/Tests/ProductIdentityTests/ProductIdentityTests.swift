// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ProductIdentity
import XCTest
#if os(Linux)
import Glibc
#endif

final class ProductIdentityTests: XCTestCase {
    func testEveryNoodleAppAndHelperIsNoodle() {
        for id in ["com.pdparchitect.noodle", "com.pdparchitect.noodle.local", "com.pdparchitect.noodle.integration",
                   "com.pdparchitect.noodle.agent-host", "com.pdparchitect.noodle.hub", "com.pdparchitect.noodle.hub.agent-host",
                   "com.pdparchitect.noodle.computer", "com.pdparchitect.noodle.computer.tests",
                   "com.pdparchitect.noodle.tools.computer"] {
            XCTAssertEqual(ProductIdentity.identify(id), .noodle, id)
        }
    }

    func testPionsAppsArePion() {
        for id in ["com.pdparchitect.pion", "com.pdparchitect.pion.local", "com.pdparchitect.pion.agent-host"] {
            XCTAssertEqual(ProductIdentity.identify(id), .pion, id)
        }
        XCTAssertEqual(ProductIdentity.pion.identifier("runtime"), "com.pdparchitect.pion.runtime")
    }

    func testAnInstanceCanDeclareItsProductIndependentlyOfItsBundleID() {
        XCTAssertEqual(ProductIdentity.identify("com.example.customer", productIdentifier: ProductIdentity.pion.identifier), .pion)
        XCTAssertEqual(ProductIdentity.identify("com.pdparchitect.pion.local", productIdentifier: "unknown"), .pion)
    }

    /// Only the whole identifier, or one followed by a dot, belongs to a product.
    func testALookalikeIsNotPion() {
        XCTAssertEqual(ProductIdentity.identify("com.pdparchitect.pionx"), .noodle)
        XCTAssertEqual(ProductIdentity.identify("com.example.pion"), .noodle)
    }

    func testWithoutABundleItIsNoodleAsBefore() {
        XCTAssertEqual(ProductIdentity.identify(nil), .noodle)
        XCTAssertEqual(ProductIdentity.identify("com.apple.dt.xctest.tool"), .noodle)
        XCTAssertEqual(ProductIdentity.noodle.identifier("runtime"), "com.pdparchitect.noodle.runtime")
    }

    #if os(Linux)
    func testLoggingSurvivesClosedStandardError() throws {
        let childMarker = "NOODLE_TEST_CLOSED_STDERR"
        if ProcessInfo.processInfo.environment[childMarker] == "1" {
            XCTAssertEqual(close(STDERR_FILENO), 0)
            ProductLog(.hub, .lifecycle).notice("Logging without stderr")
            return
        }

        // Close the descriptor in a child so the test runner keeps its standard error.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["ProductIdentityTests.ProductIdentityTests/testLoggingSurvivesClosedStandardError"]
        child.environment = ProcessInfo.processInfo.environment.merging([childMarker: "1"]) { _, child in child }
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .exit)
        XCTAssertEqual(child.terminationStatus, 0)
    }
    #endif
}
