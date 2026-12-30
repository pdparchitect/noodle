// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import Darwin
@testable import NoodleCore

final class WorkspaceMailboxTests: XCTestCase {
    func testExclusiveWritesPreserveExistingContentAndLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try WorkspaceMailbox(workspace: root, path: "own", create: true)
        try folder.writeNewData(Data(), named: "empty")
        XCTAssertThrowsError(try folder.writeNewData(Data("replacement".utf8), named: "empty"))
        try folder.writeData(Data("replacement".utf8), named: "empty", replaceExisting: false)
        XCTAssertEqual(try folder.read("empty", limit: 100), Data())

        let target = root.appendingPathComponent("private")
        try Data("private".utf8).write(to: target)
        try folder.symlink("link", destination: target.path)
        try folder.symlink("dangling", destination: "missing")
        for name in ["link", "dangling"] {
            try folder.writeData(Data("replacement".utf8), named: name, replaceExisting: false)
        }
        XCTAssertEqual(folder.linkDestination("link"), target.path)
        XCTAssertEqual(folder.linkDestination("dangling"), "missing")
        XCTAssertEqual(try Data(contentsOf: target), Data("private".utf8))
        XCTAssertEqual(Set(try folder.names()), ["empty", "link", "dangling"])
    }

    /// Every file a bot is sent is copied into its workspace, so a copy shares the original's blocks and writes none.
    func testACopiedFileSharesItsBlocksAndIsTheBotsOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("original"), contents = Data((0..<262_144).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try contents.write(to: source)
        XCTAssertEqual(chmod(source.path, 0o444), 0)
        let folder = try WorkspaceMailbox(workspace: root, path: "own", create: true)
        try folder.copyUnlessPresent(from: source, named: "copy")

        let copy = root.appendingPathComponent("own/copy")
        XCTAssertEqual(try firstBlock(copy), try firstBlock(source))
        var info = stat()
        XCTAssertEqual(lstat(copy.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o7777, 0o600)
        XCTAssertEqual(try folder.names(), ["copy"])

        // What the bot changes in its copy stays there.
        try Data("changed".utf8).write(to: copy)
        XCTAssertEqual(try Data(contentsOf: source), contents)
    }

    func testConcurrentExclusiveWritesPublishOneCompleteFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try WorkspaceMailbox(workspace: root, path: "")
        let candidates = (0..<16).map { Data(repeating: UInt8($0), count: 65_536) }
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            do { try folder.writeData(candidates[index], named: "preferences.md", replaceExisting: false) }
            catch { XCTFail("Exclusive publication failed: \(error)") }
        }
        XCTAssertTrue(candidates.contains(try folder.read("preferences.md", limit: 65_536)))
        XCTAssertEqual(try folder.names(), ["preferences.md"])
    }

    /// A message is claimed by one taker only, and a claim never replaces what is already there.
    func testOnlyOneClaimTakesAMessage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try WorkspaceMailbox(workspace: root, path: "")
        try folder.writeNewData(Data("message".utf8), named: "message.json")
        let claims = (0..<16).map { "claimed-\($0).json" }
        let taken = NSLock()
        nonisolated(unsafe) var winners: [String] = []
        DispatchQueue.concurrentPerform(iterations: claims.count) { index in
            if (try? folder.claim("message.json", as: claims[index])) != nil { taken.withLock { winners.append(claims[index]) } }
        }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(try folder.names(), winners)
        XCTAssertEqual(try folder.read(winners[0], limit: 100), Data("message".utf8))

        try folder.writeNewData(Data("next".utf8), named: "next.json")
        XCTAssertThrowsError(try folder.claim("next.json", as: winners[0]))
        XCTAssertEqual(try folder.read(winners[0], limit: 100), Data("message".utf8))
        XCTAssertEqual(try folder.read("next.json", limit: 100), Data("next".utf8))
    }

    func testPreferencesRefreshPreservesLinksAndLoadingRejectsRedirection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let first = try repository.createAgent(named: "First").agent
        let second = try repository.createAgent(named: "Second").agent
        let preferences = repository.directory(for: first).appendingPathComponent("preferences.md")
        let target = repository.directory(for: second).appendingPathComponent("preferences.md")
        let original = try Data(contentsOf: target)
        try FileManager.default.removeItem(at: preferences)
        try FileManager.default.createSymbolicLink(at: preferences, withDestinationURL: target)
        try repository.synchronizeAgentWorkspace(first)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: preferences.path), target.path)
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertThrowsError(try repository.loadAgentPreferences(first))
    }

    func testTraversalAndInvalidNamesCannotReachOutsideMailbox() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try WorkspaceMailbox(workspace: root, path: "own", create: true)
        try Data("private".utf8).write(to: root.appendingPathComponent("private"))
        for path in ["../outside", "/outside", "own/../outside", "own/./outside", "own/\0outside"] {
            XCTAssertThrowsError(try WorkspaceMailbox(workspace: root, path: path, create: true), path)
        }
        for name in ["", ".", "..", "../private", "/private", "nested/private", "private\0ignored", String(repeating: "x", count: 256)] {
            XCTAssertThrowsError(try folder.read(name, limit: 100), name)
            XCTAssertThrowsError(try folder.writeData(Data("overwrite".utf8), named: name), name)
            folder.remove(name)
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("private"), encoding: .utf8), "private")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside").path))
    }

    func testReadsRejectOversizedFilesDirectoriesAndNonblockingFIFOs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try WorkspaceMailbox(workspace: root, path: "")
        try folder.writeData(Data(repeating: 1, count: 8), named: "bounded")
        XCTAssertEqual(try folder.read("bounded", limit: 8).count, 8)
        XCTAssertThrowsError(try folder.read("bounded", limit: 7))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("directory"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try folder.read("directory", limit: 100))
        XCTAssertEqual(mkfifo(root.appendingPathComponent("pipe").path, 0o600), 0)
        // No writer: a blocking open would hang the suite instead of rejecting
        // the special file. O_NONBLOCK and the regular-file check are required.
        XCTAssertThrowsError(try folder.read("pipe", limit: 100))
    }

    func testRetainedDirectoryCannotBeRedirectedAfterOpen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let mailbox = try WorkspaceMailbox(workspace: root, path: "own", create: true)
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appendingPathComponent("own"), to: root.appendingPathComponent("retained"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("own"), withDestinationURL: outside)
        try mailbox.writeData(Data("safe".utf8), named: "result")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("result").path))
        XCTAssertEqual(try mailbox.read("result", limit: 10), Data("safe".utf8))
        XCTAssertThrowsError(try WorkspaceMailbox(workspace: root, path: "own"))
    }

    func testManagedInstructionsNeverReadOrWriteAnotherBotThroughLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let first = try repository.createAgent(named: "First").agent
        let second = try repository.createAgent(named: "Second", backstory: "private backstory").agent
        let workspace = repository.directory(for: first), outside = repository.directory(for: second)
        let original = try Data(contentsOf: outside.appendingPathComponent("AGENTS.md"))
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("AGENTS.md"))
        try FileManager.default.createSymbolicLink(at: workspace.appendingPathComponent("AGENTS.md"), withDestinationURL: outside.appendingPathComponent("AGENTS.md"))
        XCTAssertEqual(try repository.loadAgentBackstory(first), "")
        try repository.synchronizeAgentWorkspace(first)
        XCTAssertNil(try WorkspaceMailbox(workspace: workspace, path: "").linkDestination("AGENTS.md"))
        try repository.updateAgentBackstory(first, backstory: "own replacement")
        try repository.synchronizeAgentWorkspace(first)
        XCTAssertEqual(try repository.loadAgentBackstory(first), "own replacement")
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("AGENTS.md")), original)
        try FileManager.default.removeItem(at: workspace.appendingPathComponent(".agents"))
        try FileManager.default.createSymbolicLink(at: workspace.appendingPathComponent(".agents"), withDestinationURL: outside.appendingPathComponent(".agents"))
        XCTAssertThrowsError(try repository.synchronizeAgentWorkspace(first))
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("AGENTS.md")), original)
    }

    func testReadsRejectHardlinksAndWritesReplaceLinkWithoutChangingTarget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try WorkspaceMailbox(workspace: root, path: "own", create: true)
        let target = root.appendingPathComponent("private")
        try Data("private".utf8).write(to: target)
        let link = folder.url.appendingPathComponent("link")
        try FileManager.default.linkItem(at: target, to: link)
        XCTAssertThrowsError(try folder.read("link", limit: 100))
        try folder.writeData(Data("own".utf8), named: "link")
        XCTAssertEqual(try Data(contentsOf: target), Data("private".utf8))
    }
}

/// Where a file starts on the disk: files that share blocks start in the same place.
func firstBlock(_ url: URL) throws -> off_t {
    let file = open(url.path, O_RDONLY)
    defer { close(file) }
    XCTAssertEqual(fsync(file), 0)
    var place = log2phys(l2p_flags: 0, l2p_contigbytes: 4096, l2p_devoffset: 0)
    guard fcntl(file, F_LOG2PHYS_EXT, &place) != -1 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return place.l2p_devoffset
}
