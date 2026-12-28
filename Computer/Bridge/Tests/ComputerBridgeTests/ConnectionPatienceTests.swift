// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import ComputerBridge
import XCTest

final class ConnectionPatienceTests: XCTestCase {
    /// Making a computer may first download its image, which takes minutes: a client waits as long as the
    /// operation may take, instead of giving up while the provider is still making it.
    func testACallWaitsForAComputerToBeMade() {
        XCTAssertEqual(ComputerConnection.patience(for: .create), ComputerOperation.create.timeout)
        XCTAssertEqual(ComputerConnection.patience(for: .updateImage), ComputerOperation.updateImage.timeout, "An update may download too")
    }

    func testSlowOperationsGetTheirOwnTimeAndQuickOnesStayShort() {
        for operation in [ComputerOperation.start, .stop, .fileUpload, .fileDownload] {
            XCTAssertEqual(ComputerConnection.patience(for: operation), operation.timeout, operation.rawValue)
        }
        XCTAssertEqual(ComputerConnection.patience(for: .list), 30)
    }
}
