// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NComputerKit

/// swtpm and QEMU start themselves in the background and keep running: ncomputerd waits only for the one that
/// launched them, and what they say goes to a log rather than a pipe they would hold open for ever.
final class DaemonLaunchTests: XCTestCase {
    func testStartingAProgramThatStaysRunningReturnsOnceItsLauncherIsDone() async throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("daemon-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let started = Date()
        // As swtpm --daemon does: a copy stays running with what it inherited, and the first one exits.
        try await QEMUWindows.startInBackground("sh", ["-c", "echo starting; sleep 20 & exit 0"], log: log)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "starting\n")
    }

    func testOneThatFailsSaysWhatItSaid() async throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("daemon-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        do {
            try await QEMUWindows.startInBackground("sh", ["-c", "echo 'qemu: no KVM here' >&2; exit 1"], log: log)
            XCTFail("A launch that failed went unnoticed")
        } catch { XCTAssertEqual(error.localizedDescription, "sh failed: qemu: no KVM here") }
    }
}
