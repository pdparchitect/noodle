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
        XCTAssertTrue(hasControl("Go, noodlet", in: window))
        XCTAssertTrue(hasControl("2 noodlets", in: window))
        press(try await control("2 noodlets", in: window))
        // The page has no titles of rows.
        try await wait { window.layoutSubtreeIfNeeded(); return !self.hasControl("2 noodlets", in: window) && self.hasControl("Chess", in: window) }
        XCTAssertNil(f.store.libraryShown, "The main window stays as it was.")
    }

    func testUnsupportedGameAnnouncesItsNoteAndOffersItsMakersChatOnlyWhileAvailable() async throws {
        let f = try fixture()
        var game = noodlet("Chess")
        game.manifest = .init(title: "Chess")
        game.manifest?.category = "games"
        game.bot = f.a.id.uuidString
        f.store.applets.noodlets = [game]
        let item = try XCTUnwrap(f.store.library.first)
        let card = host(LibraryCard(item: item).environment(f.store))
        _ = try await control("No controller support", in: card)
        let action = "Ask for Controller Support"
        let menu = host(VStack { LibraryMenu(item: item) }.environment(f.store))
        _ = try await control("Open", in: menu)
        XCTAssertFalse(hasControl(action, in: menu))
        try f.runtime.start(f.a)
        _ = try await control(action, in: menu)
        f.store.setSuspended(until: .distantFuture, agentID: f.a.id)
        try await wait { menu.layoutSubtreeIfNeeded(); return !self.hasControl(action, in: menu) }
        XCTAssertTrue(hasControl("Open", in: menu))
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
        let shelves = LibraryWindow.rows([(.section(.category("games")), games), (.section(.computers), [computer])], columns: nil)
        func at(_ section: LibrarySection, _ item: LibraryListing) -> LibraryWindow.Place { .init(group: .section(section), item: item.pin) }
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

    func testSubtitleCountsVisibleItemsOnceAcrossShelvesPagesAndSearch() {
        let game = LibraryListing(id: UUID(), kind: .noodlet, title: "Chess", category: "games",
                                  isPrivate: true, openedAt: Date())
        let other = LibraryListing(id: game.id, kind: .noodlet, title: "Go", hub: "work")
        let shelves = LibrarySection.shelves([game, other], categories: ["games"])
        XCTAssertEqual(LibraryWindow.subtitle(shelves.map { (.section($0.section), $0.items) }), "2 items")
        XCTAssertEqual(LibraryWindow.subtitle([(.section(.privates), [game])]), "1 item")
        XCTAssertEqual(LibraryWindow.subtitle([(.results("Noodlets"), [other])]), "1 item")
        XCTAssertEqual(LibraryWindow.subtitle([]), "0 items")
    }

    func testSpacePickerAndCountFollowTheVisibleLibrary() async throws {
        let saved = UserDefaults.standard.string(forKey: NoodleStore.spaceKey)
        defer { UserDefaults.standard.set(saved, forKey: NoodleStore.spaceKey) }
        let f = try fixture()
        var chess = noodlet("Chess")
        chess.bot = f.a.id.uuidString
        f.store.applets.noodlets = [chess, noodlet("Go")]
        let host = host(LibraryWindow().environment(f.store))
        let window = try XCTUnwrap(host.window)
        func hasSpacePicker() -> Bool {
            window.toolbar?.items.contains { $0.label == "Space" } == true
        }
        try await wait { window.subtitle == "2 items" && window.toolbar != nil }
        XCTAssertFalse(hasSpacePicker())
        let space = try XCTUnwrap(f.store.addSpace(named: "Games"))
        f.store.setMember(true, of: space.id, conversationID: f.directA.id)
        try await wait { window.subtitle == "1 item" && hasSpacePicker() }
        press(try await control("1 noodlet", in: host))
        try await wait { !self.hasControl("1 noodlet", in: host) && self.hasControl("Chess", in: host) }
        XCTAssertEqual(window.title, "Library")
        XCTAssertEqual(window.subtitle, "1 item")
        XCTAssertTrue(hasSpacePicker())
        let search = try XCTUnwrap(window.toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first)
        edit(search.searchField, text: "Go")
        try await wait { window.subtitle == "0 items" }
        XCTAssertEqual(window.title, "Library")
        XCTAssertTrue(hasSpacePicker())
    }

    func testGridArrowsFollowTheWidthAndEachKindStartsANewRow() {
        let games = (0..<5).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let browser = LibraryListing(id: UUID(), kind: .browser, title: "Work")
        XCTAssertEqual(LibraryGridLayout.columns(in: 417), 1)
        XCTAssertEqual(LibraryGridLayout.columns(in: 418), 2)
        let page = LibraryWindow.rows([(.section(.category("games")), games)], columns: 3)
        XCTAssertEqual(page.map(\.count), [3, 2])
        XCTAssertNil(LibraryWindow.step(from: page[0][2], .right, in: page))
        XCTAssertEqual(LibraryWindow.step(from: page[0][2], .down, in: page), page[1][1])
        let search = LibraryWindow.rows([(.results("Noodlets"), games), (.results("Browsers"), [browser])], columns: 2)
        XCTAssertEqual(search.map(\.count), [2, 2, 1, 1])
        XCTAssertEqual(LibraryWindow.step(from: search[2][0], .down, in: search)?.item, browser.pin)
        XCTAssertEqual(LibraryWindow.step(from: search[3][0], .up, in: search)?.item, games[4].pin)
    }

    func testFocusRecoveryKeepsTheSlotOnlyWhenTheFocusedCardDisappears() {
        let games = (0..<5).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let old = LibraryWindow.rows([(.section(.recent), games)], columns: 2)
        let new = LibraryWindow.rows([(.section(.recent), [games[0], games[2], games[3]])], columns: 2)
        XCTAssertNil(LibraryWindow.replacement(for: nil, from: old, to: new))
        XCTAssertNil(LibraryWindow.replacement(for: old[1][0], from: old, to: new), "The card moved but still exists")
        XCTAssertEqual(LibraryWindow.replacement(for: old[0][1], from: old, to: new)?.item, games[2].pin)
        XCTAssertEqual(LibraryWindow.replacement(for: old[2][0], from: old, to: new)?.item, games[3].pin)
        XCTAssertNil(LibraryWindow.replacement(for: old[0][0], from: old, to: []))
    }

    func testFocusRecoveryPrefersTheNearestRemainingRowAndDistinguishesDuplicateCards() {
        let games = (0..<3).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let old = LibraryWindow.rows([(.section(.recent), games), (.section(.category("games")), games),
                                      (.section(.privates), [games[1]])], columns: nil)
        let new = [old[0], old[2]]
        XCTAssertEqual(LibraryWindow.replacement(for: old[1][2], from: old, to: new), old[2][0])
        XCTAssertEqual(LibraryWindow.replacement(for: old[1][1], from: old, to: [old[0]]), old[0][1])
        XCTAssertEqual(LibraryWindow.replacement(for: old[0][2], from: old, to: [old[1]]), old[1][2])
    }

    func testVoiceOverNamesTheKindEvenWithoutADetail() {
        XCTAssertEqual(LibraryCard.label(for: .init(id: UUID(), kind: .noodlet, title: "Go", detail: "Ada")), "Go, noodlet, Ada")
        XCTAssertEqual(LibraryCard.label(for: .init(id: UUID(), kind: .computer, title: "Mac", detail: "Running")), "Mac, computer, Running")
        XCTAssertEqual(LibraryCard.label(for: .init(id: UUID(), kind: .browser, title: "Work")), "Work, browser")
    }
}
