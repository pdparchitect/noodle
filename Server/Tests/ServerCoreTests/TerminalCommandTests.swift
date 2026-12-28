// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import ServerCore
import XCTest

/// `noodlectl harness login` and `noodled setup` run harnesses' sign-ins in the person's terminal.
final class TerminalCommandTests: XCTestCase {
    #if os(Linux)
    /// A terminal lets only its foreground process group read and write; a program in a group of its own
    /// is stopped the moment it asks the person anything, and noodled waits on it for ever.
    func testTheProgramSharesNoodledsProcessGroupSoItCanUseTheTerminal() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-command-\(UUID())")
        defer { try? FileManager.default.removeItem(at: file) }
        // The fifth field of /proc/PID/stat is the process's group.
        let status = try TerminalCommand.run("/bin/sh", arguments: ["-c", #"cut -d" " -f5 /proc/$$/stat > "$1""#, "sh", file.path])
        XCTAssertEqual(status, 0)
        let group = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(group, String(getpgrp()))
    }
    #endif

    #if !os(Windows)
    func testItReturnsTheProgramsExitStatus() throws {
        XCTAssertEqual(try TerminalCommand.run("/bin/sh", arguments: ["-c", "exit 3"]), 3)
    }

    func testItRunsWithTheEnvironmentGiven() throws {
        let status = try TerminalCommand.run("/bin/sh", arguments: ["-c", #"[ "$NOODLE_TEST" = yes ] && [ -z "$HOME" ]"#],
                                             environment: ["NOODLE_TEST": "yes"])
        XCTAssertEqual(status, 0)
    }
    #endif
}
