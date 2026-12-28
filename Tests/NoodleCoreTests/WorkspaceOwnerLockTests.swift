// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NoodleCore

/// One process owns a workspace; a second opening is refused and told which process owns it.
final class WorkspaceOwnerLockTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testASecondOwnerIsRefusedWithTheFirstOwnersProcess() throws {
        let first = try WorkspaceOwnerLock(root: root)
        XCTAssertThrowsError(try WorkspaceOwnerLock(root: root)) { error in
            XCTAssertEqual((error as? WorkspaceOwnerLock.Held)?.owner, ProcessInfo.processInfo.processIdentifier)
        }
        first.release()
        let next = try WorkspaceOwnerLock(root: root)
        next.release()
    }

    func testReleasingOnDeinitLetsTheNextOwnerIn() throws {
        do { _ = try WorkspaceOwnerLock(root: root) }
        XCTAssertNoThrow(try WorkspaceOwnerLock(root: root))
    }
}
