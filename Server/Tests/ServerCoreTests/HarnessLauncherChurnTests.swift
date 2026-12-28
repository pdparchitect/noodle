// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux) || os(macOS)
import Foundation
@testable import NoodleHarnessExecution
@testable import ServerCore
import XCTest

/// Harnesses starting and ending in quick succession, as bots restart: each one's output is read to its end and
/// its pipes let go without disturbing the next one's, which on Linux may be given the same descriptors (#473).
@MainActor final class HarnessLauncherChurnTests: XCTestCase {
    func testManyHarnessesStartingAndEndingInARowEachDeliverAllTheirOutput() async throws {
        let rounds = 300
        for round in 0..<rounds {
            let launcher = ProcessHarnessLauncher()
            var output = Data(), closes = 0, status: Int32?
            let done = expectation(description: "round \(round)")
            done.expectedFulfillmentCount = 3
            let plan = HarnessLaunchPlan(name: "sh", executable: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: ["-c", "echo out \(round); echo err >&2"], environment: [:], directory: nil, endsGroup: false)
            _ = try launcher.run(plan, received: { data, isError in if !isError { output.append(data) } },
                                 closed: { closes += 1; done.fulfill() },
                                 exited: { status = $0; done.fulfill() })
            // Other descriptors opened and closed meanwhile take the numbers the harness lets go.
            for _ in 0..<4 { let pipe = Pipe(); try pipe.fileHandleForWriting.close(); try pipe.fileHandleForReading.close() }
            await fulfillment(of: [done], timeout: 10)
            XCTAssertEqual(String(decoding: output, as: UTF8.self), "out \(round)\n")
            XCTAssertEqual(closes, 2)
            XCTAssertEqual(status, 0)
        }
    }
}
#endif
