// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest
@testable import Noodle

final class FolderSelectionTests: XCTestCase {
    func testFolderDrop() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? files.removeItem(at: root) }
        let storage = root.appendingPathComponent("Storage")
        let a = root.appendingPathComponent("First")
        let b = root.appendingPathComponent("Second")
        let c = root.appendingPathComponent("Third")
        for folder in [storage, a, b, c] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = root.appendingPathComponent("Only.txt")
        try Data().write(to: file)
        let link = root.appendingPathComponent("Link")
        try files.createSymbolicLink(at: link, withDestinationURL: b)
        let disk = URL(fileURLWithPath: "/")
        let diskLink = root.appendingPathComponent("Disk")
        try files.createSymbolicLink(at: diskLink, withDestinationURL: disk)
        let privateLink = root.appendingPathComponent("Private")
        try files.createSymbolicLink(at: privateLink, withDestinationURL: storage)

        var draft = [AgentFolder]()
        XCTAssertTrue(FolderSelection.add([a], to: &draft, root: storage).skipped.isEmpty)
        XCTAssertEqual(draft, [AgentFolder(path: a.path)])
        draft[0].writable = false
        let saved = draft
        let result = FolderSelection.add([a, file, link, b, disk, storage, c, diskLink, privateLink], to: &draft, root: storage)
        XCTAssertEqual(draft, saved + [AgentFolder(path: b.path), AgentFolder(path: c.path)])
        XCTAssertEqual(result.skipped.count, 7)
        XCTAssertEqual(result.parents.map(\.path), [root.path])
        XCTAssertEqual(saved.count, 1)
        draft = (0..<AgentFolder.limit).map { AgentFolder(path: "/Other/\($0)") }
        XCTAssertEqual(FolderSelection.add([a], to: &draft, root: storage).skipped.count, 1)
        XCTAssertEqual(draft.count, AgentFolder.limit)
    }
}
