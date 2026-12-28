// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Glibc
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

    /// A machine that stops as its monitor is spoken to fails the command, rather than the write ending ncomputerd.
    func testAMonitorThatClosesFailsTheCommand() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock")
        defer { try? FileManager.default.removeItem(at: path) }
        let listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.path.utf8)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        Thread {
            let peer = accept(listener, nil, nil)
            // Closed to what comes before it greets, so the answer always meets a closed socket.
            shutdown(peer, Int32(SHUT_RD))
            _ = write(peer, "{}\n", 3)
            close(peer)
        }.start()
        do {
            try await QEMUMonitor.send(path, "quit")
            XCTFail("A command to a stopped machine succeeded")
        } catch {}
    }
}
