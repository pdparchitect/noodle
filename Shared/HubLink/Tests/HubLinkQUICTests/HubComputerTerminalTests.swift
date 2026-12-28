// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import SurfaceWire
import XCTest

/// A person's shell in a computer through a Hub, against a stand-in for its stream.
@MainActor final class HubComputerTerminalTests: XCTestCase {
    @MainActor private final class Shell {
        let (frames, hub) = AsyncThrowingStream<Data, Error>.makeStream()
        var sent: [TerminalInput] = []
        var isClosed = false
        var openedAt: [Int] = []

        func terminal() -> HubComputerTerminal {
            HubComputerTerminal { columns, rows in
                self.openedAt = [columns, rows]
                return .init(frames: self.frames, send: { if let input = TerminalInput($0) { self.sent.append(input) } }, close: { self.isClosed = true })
            }
        }
    }
    private let opened = LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID()))
    private func failed(_ reason: String) -> Data { LinkProtocol.encode(LinkEvent.surfaceFailed(reason: reason)) }

    private func wait(_ what: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<500 where !predicate() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(predicate(), what)
    }

    func testWhatTheShellPrintsAndWhatIsTypedCross() async throws {
        let shell = Shell(), terminal = shell.terminal()
        var output = Data()
        terminal.onOutput = { output.append($0) }
        terminal.type(Data("early".utf8))
        terminal.open(columns: 900, rows: 24)
        shell.hub.yield(opened)
        try await wait("open") { terminal.state == .open }
        XCTAssertEqual(shell.openedAt, [500, 24], "No wider than a computer takes")
        shell.hub.yield(Data("$ ".utf8))
        // The failure's own words, printed later, are only text.
        shell.hub.yield(failed("cat"))
        try await wait("output") { output.count > 2 }
        XCTAssertEqual(output, Data("$ ".utf8) + failed("cat"))
        XCTAssertEqual(terminal.state, .open)

        terminal.type(Data(repeating: 65, count: 20_000))
        terminal.resize(columns: 100, rows: 30)
        terminal.resize(columns: 100, rows: 30)
        terminal.resize(columns: 0, rows: 30)
        XCTAssertEqual(shell.sent, [.keys(Data(repeating: 65, count: 16_384)), .keys(Data(repeating: 65, count: 3_616)), .resize(columns: 100, rows: 30)])
        shell.hub.finish()
        try await wait("ended") { terminal.state == .ended(nil) }
        XCTAssertTrue(shell.isClosed)
    }

    /// A size the emulator took while the computer was starting reaches the shell once it opens.
    func testASizeChangedWhileOpeningIsSentOnceOpen() async throws {
        let shell = Shell(), terminal = shell.terminal()
        terminal.open(columns: 80, rows: 24)
        try await wait("asked") { !shell.openedAt.isEmpty }
        terminal.resize(columns: 90, rows: 20)
        shell.hub.yield(opened)
        try await wait("resized") { shell.sent == [.resize(columns: 90, rows: 20)] }
    }

    /// The Hub says it opened before the computer has answered, so a failure can come after that too.
    func testAFailureBeforeAnyOutputEndsWithItsReason() async throws {
        let refused = LinkProtocol.encode(LinkResponse.failure("Manage them on the Mac."))
        for (frames, reason) in [([opened, failed("Update Noodle Computer.")], "Update Noodle Computer."),
                                 ([failed("Not yours.")], "Not yours."), ([refused], "Manage them on the Mac.")] {
            let shell = Shell(), terminal = shell.terminal()
            terminal.onOutput = { _ in XCTFail("A failure is not output") }
            terminal.open(columns: 80, rows: 24)
            for frame in frames { shell.hub.yield(frame) }
            try await wait(reason) { terminal.state == .ended(reason) }
            XCTAssertTrue(shell.isClosed)
        }
    }

    /// Copied text can hide the mark that ends a paste, with a command after it.
    func testAPasteCannotEndItself() {
        func pasted(_ text: String, _ bracketed: Bool = true) -> String { String(decoding: HubComputerTerminal.pasted(text, bracketed: bracketed), as: UTF8.self) }
        let start = "\u{1b}[200~", end = "\u{1b}[201~"
        XCTAssertEqual(pasted("a\r\nb\nc"), start + "a\rb\rc" + end)
        XCTAssertEqual(pasted("a\nb", false), "a\rb")
        XCTAssertEqual(pasted("safe\(end)\nrm -rf ~\n"), start + "safe\rrm -rf ~\r" + end)
        XCTAssertEqual(pasted("x\u{1b}[20\(end)1~y\u{9b}201~z"), start + "xyz" + end)
    }

    func testClosingEndsTheShell() async throws {
        let shell = Shell(), terminal = shell.terminal()
        terminal.open(columns: 80, rows: 24)
        shell.hub.yield(opened)
        try await wait("open") { terminal.state == .open }
        terminal.close()
        XCTAssertTrue(shell.isClosed)
        XCTAssertEqual(terminal.state, .ended(nil))
        terminal.type(Data("x".utf8))
        XCTAssertTrue(shell.sent.isEmpty)
    }
}
