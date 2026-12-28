// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation
@testable import ComputerService
import XCTest

/// What both hosts do with Noodle Computer's agent in Windows: read the version they bring, send it to Windows when
/// Windows runs an older one, and let C: take the space after it.
final class WindowsGuestAgentTests: XCTestCase {
    private func guest(version: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("guest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let source = version.map { "class Agent { const string Version = \"\($0)\"; }" } ?? "class Agent {}"
        try Data(source.utf8).write(to: folder.appendingPathComponent("NoodleAgent.cs"))
        try Data("# update".utf8).write(to: folder.appendingPathComponent("update.ps1"))
        return folder
    }

    func testTheAgentsVersionIsReadFromItsSource() throws {
        XCTAssertEqual(WindowsGuestAgent.version(in: try guest(version: "42")), "42")
        XCTAssertNil(WindowsGuestAgent.version(in: try guest(version: nil)))
        XCTAssertNil(WindowsGuestAgent.version(in: URL(fileURLWithPath: "/nowhere")))
    }

    func testAnUpdateSendsTheAgentAndItsScriptThenStartsTheScript() async throws {
        let folder = try guest(version: "42")
        var sent: [String] = [], ran: [String] = []
        try await WindowsGuestAgent.update(from: folder, upload: { file, path in sent.append("\(file.lastPathComponent) -> \(path)") },
                                           run: { ran.append($0) })
        XCTAssertEqual(sent, [#"NoodleAgent.cs -> C:\noodle\NoodleAgent.cs"#, #"update.ps1 -> C:\noodle\update.ps1"#])
        XCTAssertEqual(ran, [#"start "" /b powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\noodle\update.ps1 <nul >nul 2>&1"#])
    }

    func testExtendingCSaysSoOnlyWhenItDidOrFailed() async {
        let grew = await WindowsGuestAgent.extendSystemDrive { _ in ("C: extended by 64 GB", 0) }
        XCTAssertEqual(grew, "extending C: ended with 0: C: extended by 64 GB")
        let nothing = await WindowsGuestAgent.extendSystemDrive { _ in ("", 0) }
        XCTAssertNil(nothing)
        let failed = await WindowsGuestAgent.extendSystemDrive { _ in throw ComputerError("gone") }
        XCTAssertEqual(failed, "extending C: failed: gone")
    }
}
