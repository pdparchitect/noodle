// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import Foundation
import XCTest

/// Noodle's agent for macOS and Linux computers is one file no package builds: a Noodle Server release compiles it on the runner
/// this package is tested on, with that machine's own Swift, which can be older than the one Noodle Computer is built with.
final class MacAgentBuildTests: XCTestCase {
    func testTheAgentCompilesAsAReleaseBuildsIt() throws {
        let computer = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let compiler = Process(), output = Pipe()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compiler.arguments = ["-typecheck", "-target", "arm64-apple-macos26",
                              computer.appendingPathComponent("Resources/Agent/NoodleAgent.swift").path]
        compiler.standardError = output
        try compiler.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0, said)
    }
}
#endif
