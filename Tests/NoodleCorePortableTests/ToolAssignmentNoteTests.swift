import BrowserBridge
import ComputerBridge
import NoodleCore
import XCTest

/// What a bot is told when computers or browsers are given to it or taken away.
final class ToolAssignmentNoteTests: XCTestCase {
    private let build = RemoteComputer(id: UUID(), name: "Build box", kind: "SSH", state: "Running", symbol: "server.rack")
    private let windows = RemoteComputer(id: UUID(), name: "James’s Computer", kind: "Windows", state: "Stopped", symbol: "pc")

    func testAGivenComputerIsNamedWithItsKindAndWhereToReadHowToUseIt() throws {
        let note = try XCTUnwrap(ToolAssignmentNote.computers(before: [], after: [build]))
        XCTAssertTrue(note.contains("You were given the computer Build box (SSH)."), note)
        XCTAssertTrue(note.contains(".agents/skills/computer/SKILL.md"), note)
    }

    func testSeveralGivenAndOneTakenAreAllSaid() throws {
        let note = try XCTUnwrap(ToolAssignmentNote.computers(before: [build], after: [windows, RemoteComputer(id: UUID(), name: "Lab", kind: "Linux", state: "Stopped", symbol: "pc")]))
        XCTAssertTrue(note.contains("You were given the computers James’s Computer (Windows) and Lab (Linux)."), note)
        XCTAssertTrue(note.contains("You no longer have the computer Build box"), note)
    }

    func testTakingAwayAloneSaysSoWithoutPointingAtTheSkill() throws {
        let note = try XCTUnwrap(ToolAssignmentNote.computers(before: [build, windows], after: [windows]))
        XCTAssertTrue(note.contains("You no longer have the computer Build box"), note)
        XCTAssertFalse(note.contains("given"), note)
    }

    func testNothingChangedSaysNothing() {
        XCTAssertNil(ToolAssignmentNote.computers(before: [build, windows], after: [windows, build]))
        XCTAssertNil(ToolAssignmentNote.browsers(before: [], after: []))
    }

    func testAGivenBrowserPointsAtTheBrowserSkill() throws {
        let research = RemoteBrowser(id: UUID(), name: "Research", symbol: "globe", colour: 0, muted: false, paused: false, tabCount: 0)
        let note = try XCTUnwrap(ToolAssignmentNote.browsers(before: [], after: [research]))
        XCTAssertTrue(note.contains("You were given the browser Research."), note)
        XCTAssertTrue(note.contains(".agents/skills/browser/SKILL.md"), note)
    }
}
