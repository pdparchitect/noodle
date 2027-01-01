// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import XCTest

final class LibraryTests: XCTestCase {
    private let ada = UUID(), eli = UUID()

    private func noodlet(_ title: String, _ category: String? = nil, hub: String? = nil, bots: Set<UUID> = [], opened: TimeInterval? = nil) -> LibraryListing {
        LibraryListing(id: UUID(), kind: .noodlet, title: title, category: category, hub: hub, bots: bots, openedAt: opened.map(Date.init(timeIntervalSince1970:)))
    }

    @MainActor func testPlayReadsCurrentAndOlderHubListings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hub = HubPairing.Hub(name: "Studio", key: LinkIdentity().publicKey, endpoints: [], userName: "Ada")
        try JSONEncoder().encode(hub).write(to: folder.appendingPathComponent("hub.json"))
        let chess = Data(#"{"title":"Chess","category":"games"}"#.utf8)
        let media = Data(#"{"title":"Player","category":"media","controls":{}}"#.utf8)
        let items = [
            // An older Hub sent the whole manifest but no separate flag.
            LinkKeptNoodlet(id: UUID(), manifest: chess),
            LinkKeptNoodlet(id: UUID(), manifest: media),
            // An explicit flag wins in both directions.
            LinkKeptNoodlet(id: UUID(), manifest: chess, hasControls: true),
            LinkKeptNoodlet(id: UUID(), manifest: media, hasControls: false),
            LinkKeptNoodlet(id: UUID(), manifest: Data(#"{"title":"Notes","category":"writing"}"#.utf8))
        ]
        try JSONEncoder().encode(items).write(to: folder.appendingPathComponent("noodlets.json"))
        let library = HubLibrary(pairing: HubPairing(directory: folder, deviceName: "Laptop"))
        let listings = library.listings(computers: [], browsers: []) { $0 }
        XCTAssertEqual(listings.map(\.isGame), [true, true, true, true, false])
        XCTAssertEqual(listings.map(\.hasControls), [false, true, true, false, false])
        XCTAssertEqual(listings.map(\.playCategory), [nil, "media", "games", nil, nil])
        XCTAssertNil(LibraryListing(id: UUID(), kind: .noodlet, title: "Chess", category: "games", isGame: true).playCategory)
        let tabs = PlayCategories(listings.map(\.playCategory)).tabs
        XCTAssertEqual(tabs, ["games", "media"])
        XCTAssertEqual(tabs.map(PlayCategories.title), tabs.map { LibrarySection.category($0).title })
    }

    @MainActor func testInternetChoiceFollowsWhoOwnsTheActualCopy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hub = HubPairing.Hub(name: "Studio", key: LinkIdentity().publicKey, endpoints: [], userName: "Ada")
        try JSONEncoder().encode(hub).write(to: folder.appendingPathComponent("hub.json"))
        var status = LinkStatus(hubName: "Studio", userName: "Ada", planName: "", harnesses: [], endpoints: [], userID: ada)
        status.acceptsNoodlets = false // Existing shares remain available.
        try LinkProtocol.encoder.encode(status).write(to: folder.appendingPathComponent("status.json"))
        let source = LinkKeptNoodlet(id: UUID(), manifest: Data())
        var mine = LinkKeptNoodlet(id: UUID(), manifest: Data())
        mine.share = .init(ownerID: ada, ownerName: "Ada", sourceID: source.id, isOwner: true)
        var received = LinkKeptNoodlet(id: UUID(), manifest: Data())
        received.share = .init(ownerID: eli, ownerName: "Eli", sourceID: source.id, isOwner: false)
        try JSONEncoder().encode([source, mine, received]).write(to: folder.appendingPathComponent("noodlets.json"))
        func library() -> HubLibrary { HubLibrary(pairing: HubPairing(directory: folder, deviceName: "Laptop")) }
        let list = library()
        for item in [source, mine] {
            XCTAssertEqual(list.internetProvenance(for: item.id, source: .own(.noodlet(item.id))), .unrestricted)
        }
        let id = received.id, item = LinkSource.own(.noodlet(id))
        let expected = NoodletInternetProvenance.received(hub: hub.key.x963, person: ada)
        XCTAssertEqual(list.internetProvenance(for: id, source: item), expected)
        let card = LinkSource.card(conversationID: UUID(), attachmentID: UUID())
        XCTAssertEqual(list.internetProvenance(for: id, source: card), expected)
        var grant = LinkNoodlet(grant: UUID(), noodletID: id, revision: "r", byteCount: 0, manifest: Data())
        XCTAssertEqual(list.internetProvenance(for: id, source: item, grant: grant), expected)
        XCTAssertEqual(list.internetProvenance(for: source.id, source: .own(.noodlet(source.id)), grant: grant), .unresolved)
        grant.shareOwnerID = ada
        XCTAssertEqual(list.internetProvenance(for: id, source: item, grant: grant), .unresolved)
        list.forgetShares()
        XCTAssertEqual(list.internetProvenance(for: id, source: item), .unresolved)
        grant.shareOwnerID = nil
        XCTAssertEqual(list.internetProvenance(for: id, source: item, grant: grant), .unresolved)
        XCTAssertEqual(list.internetProvenance(for: id, source: card, grant: grant), .unrestricted)
        status.acceptsNoodlets = nil
        try LinkProtocol.encoder.encode(status).write(to: folder.appendingPathComponent("status.json"))
        XCTAssertEqual(library().internetProvenance(for: id, source: item, grant: grant), .unrestricted)
        grant.shareOwnerID = eli
        XCTAssertEqual(list.internetProvenance(for: id, source: item, grant: grant), expected)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("status.json"))
        XCTAssertEqual(library().internetProvenance(for: id, source: item, grant: grant), .unresolved)
    }

    @MainActor func testSharedCopiesHaveAnOwnerLabelAndLoseAccessOnLeave() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hub = HubPairing.Hub(name: "Studio", key: LinkIdentity().publicKey, endpoints: [], userName: "Ada")
        try JSONEncoder().encode(hub).write(to: folder.appendingPathComponent("hub.json"))
        let original = LinkKeptNoodlet(id: UUID(), manifest: Data(#"{"title":"Books"}"#.utf8))
        var copy = LinkKeptNoodlet(id: UUID(), manifest: original.manifest)
        copy.share = .init(ownerID: UUID(), ownerName: "Sam", sourceID: original.id, isOwner: false)
        try JSONEncoder().encode([original, copy]).write(to: folder.appendingPathComponent("noodlets.json"))
        let pairing = HubPairing(directory: folder, deviceName: "Phone")
        let library = HubLibrary(pairing: pairing)
        var ended = [UUID]()
        library.onShareRevoked = { ended.append($0) }
        XCTAssertEqual(library.listings(computers: [], browsers: []) { $0 }.map(\.detail), [nil, "Shared by Sam"])
        library.setPinnedAt(.now, of: copy.id)
        XCTAssertTrue(ended.isEmpty)
        library.forgetShares()
        library.forgetShares()
        XCTAssertEqual(ended, [copy.id])
        XCTAssertEqual(HubLibrary(pairing: pairing).noodlets, [original])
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
