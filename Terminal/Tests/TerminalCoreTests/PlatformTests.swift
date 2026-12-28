// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
@testable import TerminalCore
import XCTest

/// What Noodle Terminal does the same on every system it runs on, whatever each system offers for it.
@MainActor final class PlatformTests: XCTestCase {
    /// Paired Hubs are kept where the system keeps an app's own data.
    func testHubsAreKeptWhereTheSystemKeepsAppData() {
        let path = HubList.terminalDirectory.path
        #if os(macOS)
        XCTAssertTrue(path.hasSuffix("Library/Application Support/Noodle Terminal/Hubs"), path)
        #elseif os(Windows)
        let data = ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppData/Local")
        XCTAssertEqual(path, data.appendingPathComponent("Noodle Terminal/Hubs").path)
        #else
        let data = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
        XCTAssertEqual(path, data.appendingPathComponent("noodle-terminal/Hubs").path)
        #endif
    }

    /// Where there is no Mac drawing, a bot's picture is its colours in a circle, clear around it, and paler
    /// while it is not running.
    func testABotsColoursAreDrawnInACircle() throws {
        let picture = AvatarDrawing.picture(colours: [0], dimmed: false, scale: 1)
        let png = AvatarDrawing.png(picture)
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(png[16..<24].map { $0 }, [0, 0, 0, 48, 0, 0, 0, 48])
        let centre = picture.pixel(x: 24, y: 24), corner = picture.pixel(x: 1, y: 1)
        XCTAssertEqual(centre.alpha, 255)
        XCTAssertGreaterThan(centre.blue, centre.red, "the first colours are blues")
        XCTAssertEqual(corner.alpha, 0)
        let idle = AvatarDrawing.picture(colours: [0], dimmed: true, scale: 1)
        XCTAssertLessThan(idle.pixel(x: 24, y: 24).alpha, 128)
        // A group's bots sit on a disc of their own.
        let group = AvatarDrawing.picture(colours: [0, 2, 3], dimmed: false, scale: 1)
        XCTAssertLessThan(group.pixel(x: 24, y: 3).alpha, picture.pixel(x: 24, y: 3).alpha)
    }
}
