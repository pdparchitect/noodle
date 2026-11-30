import Foundation
import XCTest
@testable import ComputerBridge

/// `ncomputer cp` moves a file between this machine and a computer, which one side names as `computer:/path`.
final class ComputerCopyTests: XCTestCase {
    func testOneSideIsTheComputerNamedWithItsPath() throws {
        XCTAssertEqual(try ComputerCopy("keys/deploy.pem", "Build box:/home/agent/.ssh/deploy.pem"),
                       ComputerCopy(direction: .up, local: "keys/deploy.pem", computer: "Build box", path: "/home/agent/.ssh/deploy.pem"))
        XCTAssertEqual(try ComputerCopy("Tools:/workspace/report.txt", "./report.txt"),
                       ComputerCopy(direction: .down, local: "./report.txt", computer: "Tools", path: "/workspace/report.txt"))
        XCTAssertEqual(try ComputerCopy("Windows:/C/Users/agent/notes.txt", "notes.txt").path, "/C/Users/agent/notes.txt")
    }

    /// A Windows path as Windows writes it is taken too.
    func testAWindowsPathAsWindowsWritesIt() throws {
        XCTAssertEqual(try ComputerCopy("notes.txt", #"Windows:C:\Users\agent\notes.txt"#).path, "/C/Users/agent/notes.txt")
    }

    /// A local path with a colon in it is not a computer: a computer's side has a name, then a full path.
    func testALocalPathWithAColonStaysLocal() throws {
        XCTAssertEqual(try ComputerCopy("/tmp/a:b.txt", "Tools:/tmp/a.txt").local, "/tmp/a:b.txt")
        XCTAssertThrowsError(try ComputerCopy("a.txt", "b.txt")) {
            XCTAssertEqual($0.localizedDescription, "Name the computer on one side, as Build box:/home/agent/file.")
        }
        XCTAssertThrowsError(try ComputerCopy("One:/a", "Two:/b")) {
            XCTAssertEqual($0.localizedDescription, "Copy between this machine and one computer.")
        }
        XCTAssertThrowsError(try ComputerCopy("a.txt", "Tools:relative/path")) {
            XCTAssertEqual($0.localizedDescription, "Name the computer on one side, as Build box:/home/agent/file.")
        }
    }
}
