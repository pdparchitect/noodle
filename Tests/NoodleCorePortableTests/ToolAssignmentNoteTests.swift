// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import ComputerBridge
import NoodleCore
import XCTest

/// What a bot is told when computers or browsers are given to it or taken away.
final class ToolAssignmentNoteTests: XCTestCase {
    private let build = RemoteComputer(id: UUID(), name: "Build box", kind: "SSH", state: "Running", symbol: "server.rack")
    private let windows = RemoteComputer(id: UUID(), name: "James’s Computer", kind: "Windows", state: "Stopped", symbol: "pc")

    func testAGivenComputerIsNamedWithItsKindAndWhereToReadHowToUseIt() throws {
        let note = try XCTUnwrap(ToolAssignmentNote.computers(had: [], has: [build.id], listed: [build, windows]))
        XCTAssertTrue(note.contains("You were given the computer Build box (SSH)."), note)
        XCTAssertTrue(note.contains(".agents/skills/computer/SKILL.md"), note)
    }

    func testSeveralGivenAndOneTakenAreAllSaid() throws {
        let lab = RemoteComputer(id: UUID(), name: "Lab", kind: "Linux", state: "Stopped", symbol: "pc")
        let note = try XCTUnwrap(ToolAssignmentNote.computers(had: [build.id], has: [windows.id, lab.id], listed: [windows, lab, build]))
        XCTAssertTrue(note.contains("You were given the computers James’s Computer (Windows) and Lab (Linux)."), note)
        XCTAssertTrue(note.contains("You no longer have the computer Build box"), note)
    }

    func testTakingAwayAloneSaysSoWithoutPointingAtTheSkill() throws {
        let note = try XCTUnwrap(ToolAssignmentNote.computers(had: [build.id, windows.id], has: [windows.id], listed: [build, windows]))
        XCTAssertTrue(note.contains("You no longer have the computer Build box"), note)
        XCTAssertFalse(note.contains("given"), note)
    }

    // One Noodle Computer no longer lists is still the bot's until it is taken away, and then it is told, by the ID
    // it already knows and nothing more.
    func testTakingAwayOneNoLongerListedNamesItByItsID() throws {
        let gone = UUID()
        let note = try XCTUnwrap(ToolAssignmentNote.computers(had: [gone, build.id, windows.id], has: [windows.id], listed: [windows, build]))
        XCTAssertTrue(note.contains("You no longer have the computers Build box and \(gone.uuidString); stop using them."), note)
        let browser = try XCTUnwrap(ToolAssignmentNote.browsers(had: [gone], has: [], listed: []))
        XCTAssertTrue(browser.contains("You no longer have the browser \(gone.uuidString); stop using it."), browser)
    }

    func testNothingChangedSaysNothing() {
        XCTAssertNil(ToolAssignmentNote.computers(had: [build.id, windows.id], has: [windows.id, build.id], listed: [build, windows]))
        XCTAssertNil(ToolAssignmentNote.browsers(had: [], has: [], listed: []))
    }

    func testAGivenBrowserPointsAtTheBrowserSkill() throws {
        let research = RemoteBrowser(id: UUID(), name: "Research", symbol: "globe", colour: 0, muted: false, paused: false, tabCount: 0)
        let note = try XCTUnwrap(ToolAssignmentNote.browsers(had: [], has: [research.id], listed: [research, research]))
        XCTAssertTrue(note.contains("You were given the browser Research."), note)
        XCTAssertTrue(note.contains(".agents/skills/browser/SKILL.md"), note)
    }
}
