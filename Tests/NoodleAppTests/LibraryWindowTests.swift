// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import HubLink
@testable import NoodleRuntime
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class LibraryWindowTests: HiddenViewTests {
    private func noodlet(_ title: String) -> AppletItem {
        var item = AppletItem(path: "/\(title).noodlet", title: title, runtime: "html")
        item.noodletID = UUID()
        return item
    }

    /// The window shows every row with its cards though the sidebar shows no Library, and a row's title opens its page.
    func testTheWindowShowsEveryRowAndARowsTitleOpensItsPage() async throws {
        let f = try fixture()
        f.store.applets.noodlets = ["Chess", "Go"].map(noodlet)
        let window = host(LibraryWindow().frame(width: 700, height: 600).environment(f.store))
        try await wait { window.layoutSubtreeIfNeeded(); return self.hasControl("Chess", in: window) }
        XCTAssertTrue(hasControl("Go", in: window))
        XCTAssertTrue(hasControl("2 noodlets", in: window))
        press(try await control("2 noodlets", in: window))
        // The page has no titles of rows.
        try await wait { window.layoutSubtreeIfNeeded(); return !self.hasControl("2 noodlets", in: window) && self.hasControl("Chess", in: window) }
        XCTAssertNil(f.store.libraryShown, "The main window stays as it was.")
    }

    func testAnEmptyLibrarySaysSo() async throws {
        let f = try fixture()
        let window = host(LibraryWindow().frame(width: 700, height: 600).environment(f.store))
        try await wait { window.layoutSubtreeIfNeeded(); return self.hasControl("No Noodlets, Computers or Browsers", in: window) }
    }

    /// Arrow keys go along a row and between rows, to the last card of a shorter one, and stop at the edges.
    func testArrowKeysMoveBetweenCards() throws {
        let games = (0..<3).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let computer = LibraryListing(id: UUID(), kind: .computer, title: "Desktop")
        let shelves: [(section: LibrarySection, items: [LibraryListing])] = [(.category("games"), games), (.computers, [computer])]
        func at(_ section: LibrarySection, _ item: LibraryListing) -> LibraryWindow.Place { .init(section: section, item: item.pin) }
        let first = at(.category("games"), games[0]), last = at(.category("games"), games[2]), desktop = at(.computers, computer)
        XCTAssertEqual(LibraryWindow.step(from: first, .right, in: shelves), at(.category("games"), games[1]))
        XCTAssertNil(LibraryWindow.step(from: first, .left, in: shelves))
        XCTAssertNil(LibraryWindow.step(from: first, .up, in: shelves))
        XCTAssertNil(LibraryWindow.step(from: last, .right, in: shelves))
        XCTAssertEqual(LibraryWindow.step(from: last, .down, in: shelves), desktop)
        XCTAssertEqual(LibraryWindow.step(from: desktop, .up, in: shelves), first)
        XCTAssertNil(LibraryWindow.step(from: desktop, .down, in: shelves))
        XCTAssertNil(LibraryWindow.step(from: at(.browsers, computer), .up, in: shelves), "A card that has gone")
    }
}
