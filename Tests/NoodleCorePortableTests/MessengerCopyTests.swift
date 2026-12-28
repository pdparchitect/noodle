// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NoodleCore

/// Windows gives each bot a copy of the app's messenger, which took most of a launch when made again each time.
final class MessengerCopyTests: XCTestCase {
    private var root: URL!
    private var program: URL!
    private var repository: WorkspaceRepository!
    private var bot: AgentRecord!
    private var files: WorkspaceMailbox!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NoodleMessengerCopy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        program = root.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("messenger 1".utf8).write(to: program)
        repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"), launcherExecutableURL: program)
        bot = try repository.createAgent(named: "Copy Bot").agent
        files = try WorkspaceMailbox(workspace: repository.storage(for: bot.id).workspace,
                                     path: ".agents/skills/messenger", create: true)
    }

    override func tearDownWithError() throws {
        files = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func copyMessenger() throws -> Bool {
        try repository.copyMessenger(from: program, into: files, of: bot.id)
    }

    private func copied() throws -> String {
        String(decoding: try files.read(MessengerCLI.executableName, limit: 1_024), as: UTF8.self)
    }

    private func age(_ path: String) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: path)
    }

    func testCopiesOnlyWhileNeitherTheProgramNorTheCopyChanged() throws {
        _ = try copyMessenger()
        XCTAssertEqual(try copied(), "messenger 1")
        XCTAssertFalse(try copyMessenger())
        XCTAssertFalse(try copyMessenger())
    }

    func testCopiesAgainWhenTheProgramChangesKeepingItsSize() throws {
        _ = try copyMessenger()
        try Data("messenger 2".utf8).write(to: program)
        try age(program.path)
        XCTAssertTrue(try copyMessenger())
        XCTAssertEqual(try copied(), "messenger 2")
        XCTAssertFalse(try copyMessenger())
    }

    func testCopiesAgainWhenOnlyTheProgramsDateChanges() throws {
        _ = try copyMessenger()
        try age(program.path)
        XCTAssertTrue(try copyMessenger())
        XCTAssertFalse(try copyMessenger())
    }

    func testCopiesAgainWhenTheProgramsSizeChanges() throws {
        _ = try copyMessenger()
        let date = try FileManager.default.attributesOfItem(atPath: program.path)[.modificationDate]
        try Data("messenger 10".utf8).write(to: program)
        try FileManager.default.setAttributes([.modificationDate: date as Any], ofItemAtPath: program.path)
        XCTAssertTrue(try copyMessenger())
        XCTAssertEqual(try copied(), "messenger 10")
    }

    func testRepairsACopyTheBotChanged() throws {
        _ = try copyMessenger()
        try files.writeData(Data("changed".utf8), named: MessengerCLI.executableName)
        XCTAssertTrue(try copyMessenger())
        XCTAssertEqual(try copied(), "messenger 1")
    }

    func testRepairsACopyWhoseDateChanged() throws {
        _ = try copyMessenger()
        let path = files.url.appendingPathComponent(MessengerCLI.executableName).path
        try age(path)
        XCTAssertTrue(try copyMessenger())
        XCTAssertEqual(try copied(), "messenger 1")
        XCTAssertFalse(try copyMessenger())
    }

    func testRepairsACopyTheBotDeleted() throws {
        _ = try copyMessenger()
        files.remove(MessengerCLI.executableName)
        XCTAssertTrue(try copyMessenger())
        XCTAssertEqual(try copied(), "messenger 1")
    }

    func testCopiesWhenNothingRecordsTheLastCopy() throws {
        _ = try copyMessenger()
        try FileManager.default.removeItem(at: repository.storage(for: bot.id).package.appendingPathComponent("messenger.stamp"))
        XCTAssertTrue(try copyMessenger())
        XCTAssertFalse(try copyMessenger())
    }
}
