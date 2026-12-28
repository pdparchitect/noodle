// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
import ComputerBridge
import ComputerService
import Foundation
import XCTest

/// A person's own shell over a stream: what they type reaches the shell, its output comes back whole and in order,
/// a resize reaches it, and once it exits the stream ends with its last words and the shell is closed.
@MainActor final class TerminalStreamTests: XCTestCase {
    private final class Echo: ReplayedShell {
        let id = UUID()
        var replay = TerminalReplay()
        private(set) var exited = false
        private(set) var closed = false
        private(set) var sizes: [String] = []
        func write(_ data: Data) async throws {
            replay.append(data)
            if data == Data("exit\n".utf8) { replay.append(Data("bye".utf8)); exited = true }
        }
        func resize(columns: Int, rows: Int) async throws { sizes.append("\(columns)x\(rows)") }
        func runsCommand() async -> Bool? { nil }
        func close() async { closed = true }
    }

    func testAPersonTypesInTheirShellOverAStream() async throws {
        var fds: [Int32] = [0, 0]
        #if canImport(Darwin)
        let kind = SOCK_STREAM
        #else
        let kind = Int32(SOCK_STREAM.rawValue)
        #endif
        XCTAssertEqual(socketpair(AF_UNIX, kind, 0, &fds), 0)
        let companion = SurfaceSocket(fd: fds[0]), viewer = SurfaceSocket(fd: fds[1])
        let shell = Echo()
        shell.replay.append(Data("$ ".utf8))
        let relay = Task { await TerminalStream.relay(shell, over: companion, pause: .milliseconds(5)) }
        var output = Data()
        var frames = viewer.frames.makeAsyncIterator()
        func expect(_ text: String) async {
            while output.count < text.utf8.count, let frame = await frames.next() { output.append(frame) }
            XCTAssertEqual(String(decoding: output, as: UTF8.self), text)
        }
        await expect("$ ")
        viewer.send(TerminalInput.resize(columns: 120, rows: 40).encoded)
        viewer.send(TerminalInput.keys(Data("ls\n".utf8)).encoded)
        await expect("$ ls\n")
        XCTAssertEqual(shell.sizes, ["120x40"])

        viewer.send(TerminalInput.keys(Data("exit\n".utf8)).encoded)
        while let frame = await frames.next() { output.append(frame) }
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "$ ls\nexit\nbye", "Its last words come before the end")
        await relay.value
        XCTAssertTrue(shell.closed)
    }
}
