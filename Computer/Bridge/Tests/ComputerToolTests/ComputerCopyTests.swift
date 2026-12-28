// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import ComputerTool
import ComputerBridge

/// `ncomputer cp` moves a file between this machine and a computer, which one side names as `computer:/path`.
final class ComputerCopyTests: XCTestCase {
    func testOneSideIsTheComputerNamedWithItsPath() throws {
        XCTAssertEqual(try ComputerCopy("keys/deploy.pem", "Build box:/home/agent/.ssh/deploy.pem"),
                       ComputerCopy(direction: .up, local: "keys/deploy.pem", computer: "Build box", path: "/home/agent/.ssh/deploy.pem"))
        XCTAssertEqual(try ComputerCopy("Tools:/workspace/report.txt", "./report.txt"),
                       ComputerCopy(direction: .down, local: "./report.txt", computer: "Tools", path: "/workspace/report.txt"))
        XCTAssertEqual(try ComputerCopy("Windows:/C/Users/agent/notes.txt", "notes.txt").path, "/C/Users/agent/notes.txt")
    }

    /// `~` is the computer's home, on any computer: the computer says where that is. As with scp, a path without a
    /// leading slash is in the home, and the computer's name alone is the home.
    func testTheComputersHome() throws {
        XCTAssertEqual(try ComputerCopy("key.pem", "96BF9C49-3D4C-4D5B-A314-791E6051A7C0:~/key.pem").path, "~/key.pem")
        XCTAssertEqual(try ComputerCopy("Tools:~", ".").path, "~")
        XCTAssertEqual(try ComputerCopy("key.pem", "Tools:key.pem").path, "~/key.pem")
        XCTAssertEqual(try ComputerCopy("key.pem", "Tools:.ssh/key.pem").path, "~/.ssh/key.pem")
        XCTAssertEqual(try ComputerCopy("key.pem", "Tools:").path, "~")
    }

    /// A Windows path as Windows writes it is taken too.
    func testAWindowsPathAsWindowsWritesIt() throws {
        XCTAssertEqual(try ComputerCopy("notes.txt", #"Windows:C:\Users\agent\notes.txt"#).path, "/C/Users/agent/notes.txt")
    }

    /// A local path with a colon in it is not a computer: a computer's side has a name, then a full path.
    func testALocalPathWithAColonStaysLocal() throws {
        XCTAssertEqual(try ComputerCopy("/tmp/a:b.txt", "Tools:/tmp/a.txt").local, "/tmp/a:b.txt")
        XCTAssertThrowsError(try ComputerCopy("a.txt", "b.txt")) {
            XCTAssertEqual($0.localizedDescription, "Name the computer on one side, as Build box:file, Build box:~/file or Build box:/full/path.")
        }
        XCTAssertThrowsError(try ComputerCopy("One:/a", "Two:/b")) {
            XCTAssertEqual($0.localizedDescription, "Copy between this machine and one computer.")
        }
        XCTAssertEqual(try ComputerCopy("./a:b.txt", "Tools:").local, "./a:b.txt", "A slash before the colon keeps it local, as with scp")
    }
}
