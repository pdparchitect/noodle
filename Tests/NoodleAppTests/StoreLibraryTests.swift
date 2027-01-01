// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import BrowserBridge
import ComputerBridge
import Foundation
import HubLink
import NoodleCore
@testable import NoodleRuntime
import XCTest
@testable import Noodle

@MainActor final class StoreLibraryTests: XCTestCase {
    private func fixture() throws -> StoreFixture {
        let f = try StoreFixture(); addTeardownBlock { @MainActor in f.cleanUp() }; return f
    }

    private func noodlet(_ title: String, _ category: String, bot: UUID? = nil) throws -> AppletItem {
        var item = AppletItem(path: "/\(title).noodlet", title: title, runtime: "html")
        item.noodletID = UUID()
        item.manifest = try JSONDecoder().decode(NoodletManifest.self, from: Data(
            #"{"version":1,"title":"\#(title)","runtime":"html","entry":"index.html","category":"\#(category)"}"#.utf8))
        item.bot = bot?.uuidString
        return item
    }

    func testAskForControllerSupportOnlyDraftsInTheMakersDirectChat() throws {
        let f = try fixture()
        let game = try noodlet("Chess", "games", bot: f.a.id)
        f.store.applets.noodlets = [game]
        let item = try XCTUnwrap(f.store.library.first)
        let chat = f.directA.id
        XCTAssertTrue(LibraryCard.label(for: item).contains("No controller support"))
        XCTAssertNil(f.store.controllerSupportChat(for: item), "Offline")
        let process = try f.runtime.start(f.a)
        XCTAssertEqual(f.store.controllerSupportChat(for: item), chat)
        process.transition(.working)
        f.store.setDraft("My earlier question", for: chat)
        XCTAssertTrue(f.store.prepareControllerSupport(for: item, in: chat))
        let draft = f.store.draft(for: chat)
        XCTAssertTrue(draft.hasPrefix("My earlier question\n"))
        XCTAssertTrue(draft.contains("Chess") && draft.contains("controller support"))
        XCTAssertTrue(f.store.prepareControllerSupport(for: item, in: chat))
        XCTAssertEqual(f.store.draft(for: chat), draft)
        XCTAssertTrue(f.store.draft(for: f.directB.id).isEmpty)
        XCTAssertTrue(try f.repository.loadMessages(conversationID: chat).isEmpty)

        process.transition(.failed)
        XCTAssertNil(f.store.controllerSupportChat(for: item))
        XCTAssertFalse(f.store.prepareControllerSupport(for: item, in: chat))
    }

    func testAskForControllerSupportRechecksGameAndMakerWhenTheMenuIsUsed() throws {
        let f = try fixture()
        try f.runtime.start(f.a)
        try f.runtime.start(f.b)
        var game = try noodlet("Chess", "games", bot: f.a.id)
        f.store.applets.noodlets = [game]
        let original = try XCTUnwrap(f.store.library.first)
        let chat = try XCTUnwrap(f.store.controllerSupportChat(for: original))
        for authors: Set<UUID> in [[], [UUID()], [f.a.id, f.b.id]] {
            var item = original
            item.bots = authors
            XCTAssertNil(f.store.controllerSupportChat(for: item))
        }
        var other = original
        other.category = "media"
        XCTAssertNil(f.store.controllerSupportChat(for: other))
        other = original
        other.hub = "other"
        XCTAssertNil(f.store.controllerSupportChat(for: other))

        game.bot = f.b.id.uuidString
        f.store.applets.noodlets = [game]
        XCTAssertFalse(f.store.prepareControllerSupport(for: original, in: chat))
        game.bot = f.a.id.uuidString
        game.manifest?.controls = .init(buttons: [.init(key: "space")])
        f.store.applets.noodlets = [game]
        let supported = try XCTUnwrap(f.store.library.first)
        XCTAssertNil(f.store.controllerSupportChat(for: supported))
        XCTAssertFalse(LibraryCard.label(for: supported).contains("No controller support"))
        XCTAssertFalse(f.store.prepareControllerSupport(for: original, in: chat))
        f.store.applets.noodlets = []
        XCTAssertFalse(f.store.prepareControllerSupport(for: original, in: chat))
        XCTAssertTrue(f.store.draft(for: chat).isEmpty && f.store.draft(for: f.directB.id).isEmpty)
    }

    func testASpaceOfYourOwnHoldsWhatItsBotsMade() throws {
        let f = try fixture()
        f.store.applets.noodlets = [try noodlet("Chess", "games", bot: f.a.id), try noodlet("Notes", "writing", bot: f.b.id),
                                    try noodlet("Installed", "games")]
        XCTAssertEqual(f.store.library.map(\.title), ["Chess", "Notes", "Installed"])
        XCTAssertEqual(f.store.library.map(\.detail), ["Ada", "Grace", nil])

        let work = try XCTUnwrap(f.store.addSpace(named: "Work"))
        f.store.setMember(true, of: work.id, conversationID: f.directA.id)
        f.store.showSpace(custom: work.id)
        addTeardownBlock { @MainActor in f.store.showSpace(nil) }
        XCTAssertEqual(f.store.library.map(\.title), ["Chess"])
    }

    /// Noodlets, computers and browsers are pinned among the bots, in All and in a space holding their bot, in any order.
    func testTheLibraryIsPinnedAmongTheBots() throws {
        let f = try fixture()
        f.store.applets.noodlets = [try noodlet("Chess", "games", bot: f.a.id), try noodlet("Notes", "writing", bot: f.b.id)]
        var browsers = BrowserAssignments()
        browsers.browsers = [RemoteBrowser(id: UUID(), name: "Work")]
        try browsers.save(root: f.repository.rootURL)
        try f.store.browsers.reloadAssignments()
        func titles() -> [String] {
            f.store.pinned.map { switch $0.content { case .conversation(let one): f.store.title(for: one); case .library(let item): item.title } }
        }
        let chess = f.store.library[0], browser = f.store.library[2]
        XCTAssertFalse(f.store.pinsMayHoldNoodlets)

        f.store.setPinned(true, chess.pin)
        f.store.setPinned(true, conversationID: f.directB.id)
        f.store.setPinned(true, browser.pin)
        XCTAssertEqual(titles(), ["Chess", "Grace", "Work"])
        XCTAssertTrue(f.store.isPinned(chess.pin))
        XCTAssertEqual(f.store.directConversations.map(\.id), [f.directA.id])
        XCTAssertEqual(f.store.allPinnedConversationIDs, [f.directB.id])
        XCTAssertTrue(f.store.pinsMayHoldNoodlets)

        f.store.arrangePins([2, 0, 1].map { f.store.pinned[$0].id })
        XCTAssertEqual(titles(), ["Work", "Chess", "Grace"])

        let space = try XCTUnwrap(f.store.addSpace(named: "Work"))
        addTeardownBlock { @MainActor in f.store.showSpace(nil) }
        f.store.setMember(true, of: space.id, conversationID: f.directA.id)
        XCTAssertEqual(titles(), [], "Its pins are its own")
        f.store.setPinned(true, conversationID: f.directA.id)
        f.store.setPinned(true, chess.pin)
        XCTAssertEqual(titles(), ["Ada", "Chess"])
        // Not shown while Applet has yet to list it, and back in its place after.
        let listed = f.store.applets.noodlets
        f.store.applets.noodlets = []
        XCTAssertEqual(titles(), ["Ada"])
        f.store.applets.noodlets = listed
        XCTAssertEqual(titles(), ["Ada", "Chess"])

        f.store.showSpace(nil)
        f.store.setPinned(false, chess.pin)
        XCTAssertEqual(titles(), ["Work", "Grace"])
    }

    /// The sidebar's search finds what the shown space holds; the command palette finds everything.
    func testTheLibraryIsFoundBySearchAndInTheCommandPalette() throws {
        let f = try fixture()
        var notes = try noodlet("Violet Notes", "writing", bot: f.b.id)
        notes.openedAt = Date(timeIntervalSince1970: 1000)
        f.store.applets.noodlets = [try noodlet("Chess", "games", bot: f.a.id), notes]
        var browsers = BrowserAssignments()
        browsers.browsers = [RemoteBrowser(id: UUID(), name: "Ultraviolet")]
        try browsers.save(root: f.repository.rootURL)
        try f.store.browsers.reloadAssignments()

        f.store.searchText = "violet"
        let search = try XCTUnwrap(f.store.sidebarSearch)
        XCTAssertEqual(search.library.map(\.title), ["Noodlets", "Browsers"])
        XCTAssertEqual(search.library.flatMap(\.items).map(\.title), ["Violet Notes", "Ultraviolet"])
        XCTAssertFalse(search.isEmpty)

        let work = try XCTUnwrap(f.store.addSpace(named: "Work"))
        f.store.setMember(true, of: work.id, conversationID: f.directA.id)
        f.store.showSpace(custom: work.id)
        addTeardownBlock { @MainActor in f.store.showSpace(nil) }
        XCTAssertEqual(f.store.sidebarSearch?.library.count, 0)

        let palette = f.store.paletteLibrary
        XCTAssertEqual(palette.map(\.title), ["Violet Notes", "Chess", "Ultraviolet"], "The noodlet opened last comes first")
        XCTAssertEqual(palette.map(\.kind), [.noodlet, .noodlet, .browser])
        XCTAssertEqual(palette.map(\.detail), ["Grace", "Ada", ""])
    }

    /// A Hub on this Mac keeps its people's computers and browsers in the same apps; they are not this person's.
    func testWhatAHubHereKeepsIsLeftOut() throws {
        let f = try fixture()
        var computers = ComputerAssignments(), browsers = BrowserAssignments()
        var computer = RemoteComputer(id: UUID(), name: "Mine", kind: "Linux", state: "Stopped", symbol: "terminal")
        computers.computers = [computer]
        computer.id = UUID(); computer.name = "Eve's"; computer.hub = true; computer.owner = ComputerOwner(id: UUID(), name: "Eve")
        computers.computers.append(computer)
        computer.id = UUID(); computer.name = "Left behind"; computer.owner = nil
        computers.computers.append(computer)
        var browser = RemoteBrowser(id: UUID(), name: "Work")
        browsers.browsers = [browser]
        browser.id = UUID(); browser.name = "Left behind too"; browser.hub = true
        browsers.browsers.append(browser)
        try computers.save(root: f.repository.rootURL)
        try browsers.save(root: f.repository.rootURL)
        try f.store.computers.reloadAssignments()
        try f.store.browsers.reloadAssignments()
        XCTAssertEqual(f.store.library.map(\.title), ["Mine", "Work"])
    }

    func testTheLibraryTakesTheConversationsPlaceUntilOneIsChosen() throws {
        let f = try fixture()
        f.store.selectedConversationID = f.directB.id
        f.store.showLibrary(.recent)
        XCTAssertEqual(f.store.libraryShown, .recent)
        XCTAssertNil(f.store.selectedConversationID)
        f.store.reload()
        XCTAssertNil(f.store.selectedConversationID, "News from bots leaves the Library open")

        f.store.closeLibrary()
        XCTAssertNil(f.store.libraryShown)
        XCTAssertEqual(f.store.selectedConversationID, f.directB.id)

        f.store.showLibrary(.computers)
        f.store.selectedConversationID = f.directA.id
        XCTAssertNil(f.store.libraryShown)
    }
}
