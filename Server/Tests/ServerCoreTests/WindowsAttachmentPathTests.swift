// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Windows)
import Foundation
import NoodleCore
import XCTest

/// A bot on Windows attaches files by Windows paths, often with forward slashes, as Claude Code and Codex write them.
final class WindowsAttachmentPathTests: XCTestCase {
    func testADrivePathIsAFileNotAURLScheme() throws {
        let directory = URL(fileURLWithPath: #"C:\Users\agent\workspace"#, isDirectory: true)
        for spelling in [#"C:/Users/agent/workspace/report.txt"#, #"C:\Users\agent\workspace\report.txt"#,
                         #"C:/Users/agent/workspace\report.txt"#] {
            let url = try AttachmentSource.resolve(spelling, relativeTo: directory)
            XCTAssertTrue(url.isFileURL, spelling)
            XCTAssertEqual(url.lastPathComponent, "report.txt", spelling)
        }
    }

    func testAWorkspaceFileIsFoundWhateverItsSpelling() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("out"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
        let file = workspace.appendingPathComponent("out/report.txt")
        try Data("done".utf8).write(to: file)
        let resolved = try AttachmentSource.resolve(file.path, relativeTo: workspace)
        let spellings = "workspace \(workspace.path), resolved \(workspace.resolvingSymlinksInPath().path), file \(resolved.path)"
        XCTAssertEqual(try ComputerWorkspaceFiles.relativePath(resolved.path, currentDirectory: workspace, workspace: workspace), "out/report.txt",
                       spellings)
        let backslashed = workspace.path.replacingOccurrences(of: "/", with: #"\"#) + #"\out\report.txt"#
        XCTAssertEqual(try ComputerWorkspaceFiles.relativePath(backslashed, currentDirectory: workspace, workspace: workspace), "out/report.txt",
                       spellings)
        XCTAssertEqual(try ComputerWorkspaceFiles.relativePath("out/report.txt", currentDirectory: workspace, workspace: workspace), "out/report.txt")
        XCTAssertThrowsError(try ComputerWorkspaceFiles.relativePath(#"C:\Windows\win.ini"#, currentDirectory: workspace, workspace: workspace))
        let staged = workspace.appendingPathComponent("staged.txt")
        XCTAssertEqual(try ComputerWorkspaceFiles.upload(workspace: workspace, path: "out/report.txt", to: staged), 4)
    }
}
#endif
