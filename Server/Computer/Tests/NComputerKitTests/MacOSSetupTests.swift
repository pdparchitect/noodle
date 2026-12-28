// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import Foundation
import XCTest
@testable import NComputerKit

/// macOS's Setup Assistant gone through with nobody at the screen: each step waits for its screen, known by a
/// fingerprint of part of it, then clicks and types as a person would; a screen that does not come is named.
@MainActor final class MacOSSetupTests: XCTestCase {
    /// A picture whose pixels follow their place, as BGRX: red x*4, green y*5, blue (x+y)*2.
    private func gradient(width: Int = 64, height: Int = 48) -> DesktopSurfaceConnection.Frame {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let at = (y * width + x) * 4
                pixels[at] = UInt8((x + y) * 2 % 256)
                pixels[at + 1] = UInt8(y * 5 % 256)
                pixels[at + 2] = UInt8(x * 4 % 256)
            }
        }
        return DesktopSurfaceConnection.Frame(width: width, height: height, pixels: pixels, changed: true)
    }

    private func plain(_ value: UInt8, width: Int = 64, height: Int = 48) -> DesktopSurfaceConnection.Frame {
        DesktopSurfaceConnection.Frame(width: width, height: height, pixels: [UInt8](repeating: value, count: width * height * 4), changed: true)
    }

    /// The fingerprint is the one the steps were recorded with: these are what the recording's own code made of the
    /// same picture.
    func testAFingerprintIsTheRecordingsOwn() {
        let whole = MacOSSetup.fingerprint(of: gradient(), in: .init(x: 0, y: 0, width: 64, height: 48))
        XCTAssertEqual(Data(whole).base64EncodedString(), "BggLDhEUFhkcHyIkJyotMDI1ODs+QENGSUxOUVRXWlwZHB4hJCcqLC8yNTg6PUBDRkhLTlFUVllcX2JkZ2ptcCwvMjQ3Oj1AQkVIS05QU1ZZXF5hZGdqbG9ydXh6fYCDP0JFSEpNUFNWWFteYWRmaWxvcnR3en2AgoWIi46Qk5ZSVVhbXmBjZmlsbnF0d3p8f4KFiIqNkJOWmJueoaSmqWZoa25xdHZ5fH+ChIeKjZCSlZibnqCjpqmsrrG0t7q8eXx+gYSHioyPkpWYmp2go6aoq66xtLa5vL/CxMfKzdCMj5KUl5qdoKKlqKuusLO2uby+wcTHyszP0tXY2t3g4w==")
        let part = MacOSSetup.fingerprint(of: gradient(), in: .init(x: 10, y: 6, width: 40, height: 30))
        XCTAssertEqual(Data(part).base64EncodedString(), "JCUnKCssLi8yMzU2OTo8PUBBQ0RHSEpLTk9RUlVWWFktLzAyNDY3OTs9PkBCREVHSUtMTlBSU1VXWVpcXmBhYzo8PT5BQ0RFSEpLTE9RUlNWWFlaXV9gYWRmZ2hrbW5vR0hKS05PUVJVVlhZXF1fYGNkZmdqa21ucXJ0dXh5e3xUVVdYW1xeX2JjZWZpamxtcHFzdHd4ent+f4GChYaIiV1fYGJkZmdpa21ucHJ0dXd5e3x+gIKDhYeJioyOkJGTamxtbnFzdHV4ent8f4GCg4aIiYqNj5CRlJaXmJudnp93eHp7fn+BgoWGiImMjY+Qk5SWl5qbnZ6hoqSlqKmrrA==")
    }

    /// Each step acts only once its screen shows, and a step's typing carries the account's password and the setup
    /// command where it asks for them.
    func testEachStepWaitsForItsScreenThenActs() async throws {
        let first = gradient(), second = plain(200)
        let region = MacOSSetup.Region(x: 0, y: 0, width: 64, height: 48)
        let steps = [
            MacOSSetup.Step("First", region, MacOSSetup.fingerprint(of: first, in: region), [.click(10, 20), .type("Agent")]),
            MacOSSetup.Step("Second", region, MacOSSetup.fingerprint(of: second, in: region), [.password, .keys(["meta_l", "q"]), .command], once: true),
        ]
        let screen = StandInSetupScreen(frames: [plain(0), plain(0), first])
        screen.after = { events in if screen.clicks == 1 { screen.frames = [second] } }
        var said: [String] = []
        try await MacOSSetup(steps: steps, timeScale: 0).run(on: screen, password: "Pw1", command: "ls") { said.append($0) }
        XCTAssertEqual(said, ["Setting up macOS: First", "Setting up macOS: Second"])
        XCTAssertEqual(screen.clicks, 1)
        XCTAssertEqual(screen.clicked, ["\(10 * 32767 / 64),\(20 * 32767 / 48)"], "At the point, on the screen's own scale")
        XCTAssertEqual(screen.typed, "AgentPw1ls")
        XCTAssertEqual(screen.chords, [["meta_l", "q"]])
        XCTAssertGreaterThanOrEqual(screen.captures, 4, "It looked until the first screen came")
    }

    /// A click that did not take, as on a screen not yet ready for it, is made again while its screen stays and no
    /// later one shows; a step that types is done once, as typing again would double what it typed.
    func testAStepWhoseScreenStaysIsDoneAgainUnlessItTypes() async throws {
        let first = gradient(), next = plain(10), region = MacOSSetup.Region(x: 0, y: 0, width: 64, height: 48)
        let steps = [MacOSSetup.Step("Clicking", region, MacOSSetup.fingerprint(of: first, in: region), [.click(10, 20)]),
                     MacOSSetup.Step("Next", region, MacOSSetup.fingerprint(of: next, in: region), [.click(1, 1)])]
        let screen = StandInSetupScreen(frames: [first])
        screen.after = { _ in if screen.clicks == 2 { screen.frames = [next] } else if screen.clicks == 3 { screen.frames = [self.plain(250)] } }
        try await MacOSSetup(steps: steps, timeScale: 0).run(on: screen, password: "", command: "") { _ in }
        XCTAssertEqual(screen.clicks, 3, "Clicked again once the screen stayed, then went on to the next")

        let typing = [MacOSSetup.Step("Typing", region, MacOSSetup.fingerprint(of: first, in: region), [.type("ab")], once: true),
                      MacOSSetup.Step("Next", region, MacOSSetup.fingerprint(of: next, in: region), [], within: .seconds(0))]
        let still = StandInSetupScreen(frames: [first])
        do {
            try await MacOSSetup(steps: typing, timeScale: 0).run(on: still, password: "", command: "") { _ in }
            XCTFail("Went on past a screen that never came")
        } catch {}
        XCTAssertEqual(still.typed, "ab")
    }

    /// A screen macOS does not show, or that one click too many went past, is left out when one of the next shows;
    /// a step that must be done is never left out.
    func testAScreenThatIsNotShownIsLeftOutUnlessItMustBeDone() async throws {
        let a = gradient(), b = plain(80), c = plain(160), region = MacOSSetup.Region(x: 0, y: 0, width: 64, height: 48)
        func step(_ name: String, _ frame: DesktopSurfaceConnection.Frame, required: Bool = false) -> MacOSSetup.Step {
            MacOSSetup.Step(name, region, MacOSSetup.fingerprint(of: frame, in: region), [.click(1, 1)], within: .seconds(0), required: required)
        }
        let screen = StandInSetupScreen(frames: [a])
        screen.after = { _ in screen.frames = [c] }
        var said: [String] = []
        try await MacOSSetup(steps: [step("A", a), step("B", b), step("C", c)], timeScale: 0).run(on: screen, password: "", command: "") { said.append($0) }
        XCTAssertEqual(said, ["Setting up macOS: A", "Setting up macOS: C"])

        let must = StandInSetupScreen(frames: [a])
        must.after = { _ in must.frames = [c] }
        do {
            try await MacOSSetup(steps: [step("A", a), step("B", b, required: true), step("C", c)], timeScale: 0).run(on: must, password: "", command: "") { _ in }
            XCTFail("Left out a step that must be done")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Setup Assistant did not show B; macOS could not be set up.")
        }
    }

    /// The recorded steps that type are each done once.
    func testTheRecordedStepsThatTypeAreDoneOnce() {
        for step in MacOSSetup.steps where step.actions.contains(where: {
            switch $0 { case .type, .password, .command: true; default: false }
        }) {
            XCTAssertTrue(step.once, step.name)
        }
        let required = MacOSSetup.steps.filter(\.required).map(\.name)
        XCTAssertEqual(required, ["Create a Mac Account", "Terms and Conditions", "Keyboard Setup Assistant", "the desktop", "Terminal", "Local Network access",
                                  "Terminal, with setup done", "Privacy & Security", "Full Disk Access", "Choose Folders", "Bypass System Protections",
                                  "Modify Settings", "Full Disk Access for Noodle's agent"])
    }

    /// A screen that never comes stops setting up, naming the step, rather than clicking at whatever shows.
    func testAScreenThatDoesNotComeIsNamed() async throws {
        let region = MacOSSetup.Region(x: 0, y: 0, width: 64, height: 48)
        let steps = [MacOSSetup.Step("Terms and Conditions", region, MacOSSetup.fingerprint(of: gradient(), in: region), [.click(1, 1)], within: .seconds(0))]
        let screen = StandInSetupScreen(frames: [plain(90)])
        do {
            try await MacOSSetup(steps: steps, timeScale: 0).run(on: screen, password: "", command: "") { _ in }
            XCTFail("Went on past a screen that never came")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Setup Assistant did not show Terms and Conditions; macOS could not be set up.")
        }
        XCTAssertEqual(screen.clicks, 0)
    }

    /// Setup leaves none of its windows open: the base shuts down with them, and Finder opens its own again in every
    /// computer made from it. Once the agent has Full Disk Access, System Settings and Terminal are quitted, and
    /// Finder's windows closed with Finder in front, which a click on the desktop puts it.
    func testSetupClosesTheWindowsItOpened() throws {
        let last = try XCTUnwrap(MacOSSetup.steps.last)
        XCTAssertEqual(last.name, "Full Disk Access for Noodle's agent")
        let keys = last.actions.compactMap { if case .keys(let keys) = $0 { keys } else { nil } }
        XCTAssertEqual(keys, [["meta_l", "q"], ["meta_l", "q"], ["meta_l", "alt", "w"]])
        let closing = try XCTUnwrap(last.actions.firstIndex(of: .keys(["meta_l", "alt", "w"])))
        XCTAssertTrue(last.actions[..<closing].contains(.click(1500, 700)), "Finder is put in front before its windows are closed")
        // Finder keeps which windows it has open a while after they close: a base shut down sooner opens them in every copy.
        XCTAssertEqual(last.actions.last, .wait(30))
    }

    /// Noodle's agent gets Full Disk Access in the base, so nothing it or a bot's shell reads, in Desktop, Documents,
    /// Downloads or other apps' data, waits on a person answering macOS. Once the agent is let on the local network,
    /// Terminal opens Full Disk Access's settings, where the agent is added and macOS's warnings are accepted.
    func testSetupGivesTheAgentFullDiskAccess() throws {
        let network = try XCTUnwrap(MacOSSetup.steps.first { $0.name == "Local Network access" })
        XCTAssertEqual(network.actions.first, .click(1020, 408), "the agent is allowed first, while Terminal is in front")
        XCTAssertFalse(network.once, "a click on Allow that did not take is done again")
        let terminal = try XCTUnwrap(MacOSSetup.steps.first { $0.name == "Terminal, with setup done" })
        XCTAssertTrue(terminal.actions.contains(.type("open \"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles\"")))
        let adding = try XCTUnwrap(MacOSSetup.steps.first { $0.name == "Full Disk Access" })
        XCTAssertTrue(adding.actions.contains(.type("/usr/local/libexec/noodle/noodle-agent")), "the path setup.sh puts the agent at")
        XCTAssertTrue(MacOSSetup.steps.first { $0.name == "Modify Settings" }?.actions.contains(.password) == true)
    }

    /// The recorded steps for the macOS ncomputerd installs: Setup Assistant's screens in order, ending with the
    /// setup script run in Terminal, the agent let on the local network and given Full Disk Access.
    func testTheRecordedStepsCoverSetupAssistantAndTheAgent() {
        let names = MacOSSetup.steps.map(\.name)
        XCTAssertEqual(names.first, "Hello")
        XCTAssertTrue(names.contains("Create a Mac Account"))
        XCTAssertTrue(names.contains("Terms and Conditions"))
        XCTAssertEqual(names.suffix(10), ["the desktop", "Terminal", "Local Network access", "Terminal, with setup done", "Privacy & Security", "Full Disk Access",
                                         "Choose Folders", "Bypass System Protections", "Modify Settings", "Full Disk Access for Noodle's agent"])
        for step in MacOSSetup.steps {
            XCTAssertEqual(step.fingerprint.count, 32 * 8, step.name)
            XCTAssertLessThanOrEqual(step.region.x + step.region.width, 1920, step.name)
            XCTAssertLessThanOrEqual(step.region.y + step.region.height, 1080, step.name)
        }
        let account = MacOSSetup.steps.first { $0.name == "Create a Mac Account" }
        XCTAssertTrue(account?.actions.contains(.password) == true)
        XCTAssertTrue(MacOSSetup.steps.first { $0.name == "Terminal" }?.actions.contains(.command) == true)
    }
}

/// A machine's screen in a test: shows its frames in turn, the last for good, and keeps what was sent to it.
@MainActor private final class StandInSetupScreen: SetupScreen {
    var frames: [DesktopSurfaceConnection.Frame]
    var after: ([QEMUScreen.Event]) -> Void = { _ in }
    private(set) var captures = 0, clicks = 0
    private(set) var clicked: [String] = []
    private(set) var typed = ""
    private(set) var chords: [[String]] = []
    private var pointer = (x: 0, y: 0)

    init(frames: [DesktopSurfaceConnection.Frame]) { self.frames = frames }

    func capture() async throws -> DesktopSurfaceConnection.Frame? {
        captures += 1
        return frames.count > 1 ? frames.removeFirst() : frames.first
    }

    func send(_ events: [QEMUScreen.Event]) async throws {
        var held: [String] = []
        for event in events {
            switch event {
            case .abs(let axis, let value):
                if axis == "x" { pointer.x = value } else { pointer.y = value }
            case .button(_, let down) where !down:
                clicks += 1
                clicked.append("\(pointer.x),\(pointer.y)")
            case .key(let qcode, let down) where down:
                held.append(qcode)
            default: break
            }
        }
        if held.count > 1, !held.contains("shift") { chords.append(held) }
        else if let key = held.last { typed += key.count == 1 ? (held.contains("shift") ? key.uppercased() : key) : (key == "dot" ? "." : "") }
        after(events)
    }
}
