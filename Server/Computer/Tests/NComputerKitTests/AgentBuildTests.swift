// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest

/// Noodle's agent for macOS and Linux computers is one file no package builds: a Noodle Server release compiles it
/// for Linux on the runner this package is tested on, with that machine's own Swift and its standard library built in,
/// as here, and for macOS on a Mac.
final class AgentBuildTests: XCTestCase {
    func testTheAgentBuildsForLinux() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin"
        let swiftc = try XCTUnwrap(path.split(separator: ":").map { "\($0)/swiftc" }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-agent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let compiler = Process(), said = Pipe()
        compiler.executableURL = URL(fileURLWithPath: swiftc)
        compiler.arguments = ["-O", "-static-stdlib", "-o", output.path, root.appendingPathComponent("Computer/Resources/Agent/NoodleAgent.swift").path]
        compiler.standardError = said
        compiler.standardOutput = said
        try compiler.run()
        let message = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0, message)
    }
}
