// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import XCTest

final class LibraryTests: XCTestCase {
    private let ada = UUID(), eli = UUID()

    private func noodlet(_ title: String, _ category: String? = nil, hub: String? = nil, bots: Set<UUID> = [], opened: TimeInterval? = nil) -> LibraryListing {
        LibraryListing(id: UUID(), kind: .noodlet, title: title, category: category, hub: hub, bots: bots, openedAt: opened.map(Date.init(timeIntervalSince1970:)))
    }

    func testRowsHoldWhatThereIsInOrder() {
        let items = [
            LibraryListing(id: UUID(), kind: .browser, title: "Work"), LibraryListing(id: UUID(), kind: .computer, title: "Linux"),
            noodlet("Plain"), noodlet("Odd", "astrology"), noodlet("Notes", "productivity"),
            noodlet("Snake", "games", opened: 99), noodlet("Chess", "games", opened: 100),
        ]
        let shelves = LibrarySection.shelves(items, categories: ["games", "productivity", "data"])
        XCTAssertEqual(shelves.map(\.section), [.recent, .category("games"), .category("productivity"), .category("other"), .computers, .browsers])
        XCTAssertEqual(shelves.map { $0.items.map(\.title) },
                       [["Chess", "Snake"], ["Chess", "Snake"], ["Notes"], ["Odd", "Plain"], ["Linux"], ["Work"]])
        XCTAssertTrue(LibrarySection.shelves([], categories: ["games"]).isEmpty)
    }

    func testASpaceHoldsItsOwn() {
        let items = [noodlet("Installed"), noodlet("Ada's", bots: [ada]), noodlet("Hub's", hub: "studio", bots: [eli])]
        let own = CustomSpace(id: UUID(), name: "Work", members: [], pins: [], position: 1)
        func titles(_ stored: String?, _ bots: Set<UUID> = []) -> [String] {
            Spaces(stored: stored, here: (stored: "here", title: "This Mac", key: nil), hubs: [(key: "studio", name: "Studio")], custom: [own])
                .library(items, bots: bots).map(\.title)
        }
        XCTAssertEqual(titles(nil), ["Installed", "Ada's", "Hub's"])
        XCTAssertEqual(titles("here"), ["Installed", "Ada's"])
        XCTAssertEqual(titles("studio"), ["Hub's"])
        XCTAssertEqual(titles(own.id.uuidString, [ada]), ["Ada's"])
        XCTAssertEqual(titles(own.id.uuidString), [])
    }

    func testASearchFindsEachKindByName() {
        let items = [noodlet("Snake"), noodlet("Notes"), LibraryListing(id: UUID(), kind: .browser, title: "Snake Shop"),
                     LibraryListing(id: UUID(), kind: .computer, title: "Linux")]
        let found = LibrarySection.found(ConversationSearch("snake")!, in: items)
        XCTAssertEqual(found.map(\.title), ["Noodlets", "Browsers"])
        XCTAssertEqual(found.map { $0.items.map(\.title) }, [["Snake"], ["Snake Shop"]])
    }

    /// A row names what was opened last first, then the rest in the order it lists them, and says how much it holds.
    func testARowSaysWhatIsInIt() {
        let items = [noodlet("Chess", opened: 5), noodlet("Dice"), noodlet("Go", opened: 9), noodlet("Hex")]
        XCTAssertEqual(LibrarySection.names(of: items), "Go, Chess, Dice, Hex")
        XCTAssertEqual(LibrarySection.names(of: items, limit: 2), "Go, Chess")
        XCTAssertEqual(LibrarySection.category("games").counted(59), "59 noodlets")
        XCTAssertEqual(LibrarySection.computers.counted(1), "1 computer")
    }

    /// Private noodlets have a row of their own and stay in their category; without any the row is gone.
    func testPrivateNoodletsHaveARow() {
        let diary = LibraryListing(id: UUID(), kind: .noodlet, title: "Diary", category: "writing", isPrivate: true)
        let shelves = LibrarySection.shelves([noodlet("Snake", "games"), diary], categories: ["games", "writing"])
        XCTAssertEqual(shelves.map(\.section), [.category("games"), .category("writing"), .privates])
        XCTAssertEqual(shelves.last?.items, [diary])
        XCTAssertEqual(LibrarySection.privates.counted(1), "1 noodlet")
        XCTAssertFalse(LibrarySection.shelves([noodlet("Snake", "games")], categories: ["games"]).contains { $0.section == .privates })
    }
}
