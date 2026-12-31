// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import Testing
@testable import NoodleWindowsApp

@MainActor struct LibraryTests {
    @Test func shelvesUseManifestOrderAndIncludeEachPrivateNoodletTwice() throws {
        let game = LibraryListing(id: UUID(), kind: .noodlet, title: "Dice", category: "games", isPrivate: true,
                                  hub: "a", openedAt: Date())
        let note = LibraryListing(id: UUID(), kind: .noodlet, title: "Ink", category: "writing", hub: "b")
        let unknown = LibraryListing(id: UUID(), kind: .noodlet, title: "Chart", category: "new", hub: "b")
        let pc = LibraryListing(id: UUID(), kind: .computer, title: "PC", hub: "b")
        let web = LibraryListing(id: UUID(), kind: .browser, title: "Web", hub: "b")
        let items = [web, pc, note, unknown, game]
        let section = try #require(LibrarySection.sidebar(items))
        #expect(section.rows.compactMap { $0.shelf?.section } == [.recent, .category("games"), .category("writing"), .category("other"),
                                                    .privates, .computers, .browsers])
        #expect(section.rows.map(\.detail) == ["Dice", "Dice", "Ink", "Chart", "Dice", "PC", "Web"])
        #expect(PaletteItem.conversations(in: [section], open: { _ in }).isEmpty)
        #expect(LibrarySection.sidebar([]) == nil)
    }

    @Test func cachedLibraryRespectsPlanAndLiveViewing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = "BEhnsDZStQfLMoSoKK4ZQvb0rOhU49qIX51h+o1GRTuRTSdeWLgusF4zPaU7KyvfPYKhUFhsFaMUDl8p2MoP7s8="
        let hub = #"{"name":"Studio","key":"\#(key)","endpoints":[],"deviceEndpoints":[],"userName":"Test"}"#
        try Data(hub.utf8).write(to: folder.appendingPathComponent("hub.json"))
        let id = UUID()
        let manifest = Data(#"{"title":"Dice","category":"games","private":true}"#.utf8)
        let saved = [LinkKeptNoodlet(id: id, manifest: manifest)]
        try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent("noodlets.json"))
        func chats(_ flags: String) throws -> HubChats {
            let status = #"{"hubName":"Studio",\#(flags)}"#
            try Data(status.utf8).write(to: folder.appendingPathComponent("status.json"))
            return HubChats(pairing: HubPairing(directory: folder, deviceName: "Test"))
        }
        let allowed = try chats(#""hasLibrary":true"#)
        let item = try #require(JoinedLibrary(allowed).listings(computers: []).first)
        #expect(item.title == "Dice")
        #expect(item.isPrivate)
        #expect(item.linkItem == .noodlet(id))
        #expect(allowed.offers(.browser(id)))
        for flags in [#""hasLibrary":false"#, #""hasLibrary":true,"offersNoodlets":false"#,
                      #""hasLibrary":true,"streamsNoodlets":false"#] {
            let limited = try chats(flags)
            #expect(JoinedLibrary(limited).listings(computers: []).isEmpty)
        }
        let noBrowser = try chats(#""hasLibrary":true,"offersBrowsers":false"#)
        #expect(!noBrowser.offers(.browser(id)))
        #expect(noBrowser.offers(.noodlet(id)))
    }

    @Test func paletteAndWindowKeysDistinguishKindsAndHubs() {
        let id = UUID()
        let a = LibraryListing(id: id, kind: .noodlet, title: "Sketch", category: "creativity", hub: "studio")
        let b = LibraryListing(id: id, kind: .browser, title: "Research", hub: "work")
        var opened: String?
        let entries = [a, b].map { item in PaletteItem.listing(item, bots: []) { opened = $0 } }
        PaletteItem.results(entries, for: "!creativity").first?.run()
        #expect(opened == a.sidebarID)
        PaletteItem.results(entries, for: "!research").first?.run()
        #expect(opened == b.sidebarID)
        #expect(b.linkItem == .browser(id))
        let hub = ObjectIdentifier(HubChats.self)
        #expect(ComputerWindow.Key(hub: hub, item: a.linkItem) != ComputerWindow.Key(hub: hub, item: b.linkItem))
    }

    @Test func sidebarKeepsFullTitlesWithoutRepeatingTheKind() {
        let title = String(repeating: "Research & writing ", count: 16)
        let note = LibraryListing(id: UUID(), kind: .noodlet, title: title, hub: "a")
        let web = LibraryListing(id: UUID(), kind: .browser, title: title, detail: "Studio", hub: "b")
        #expect(note.sidebarLabel == title + ", noodlet")
        #expect(web.sidebarLabel == title + ", browser, Studio")
        #expect(note.row(pinned: true).tip == title + "\nNoodlet")
        #expect(web.row(pinned: false).tip == title + "\nStudio")
    }

    @Test func hundredsOfPinsKeepTheirHubAndOrderWhenSomeAreOffline() {
        let ids = (0..<160).map { _ in UUID() }
        let notes = ids.map { LibraryListing(id: $0, kind: .noodlet, title: "Note", hub: "a") }
        let browsers = ids.map { LibraryListing(id: $0, kind: .browser, title: "Web", hub: "b") }
        let entries = zip(notes, browsers).flatMap { [$0.1, $0.0] }
        let all = CustomSpace(id: CustomSpace.allID, name: "", pins: entries.map(\.pin))
        let a = SpaceHub(key: "a", name: "Studio", rows: [:], library: notes)
        let b = SpaceHub(key: "b", name: "Work", rows: [:], library: browsers)
        let space = DesktopSpace(stored: nil, order: HubSpaceOrder(), custom: [], hubs: [a, b], local: [], all: all)
        #expect(space.pins == entries.map(\.sidebarID))
        #expect(space.pins?.compactMap(space.member) == all.pins)
        let offline = DesktopSpace(stored: nil, order: HubSpaceOrder(), custom: [], hubs: [a], local: [], all: all)
        #expect(offline.pins == notes.map(\.sidebarID))
        #expect(offline.member(browsers[0].sidebarID) == nil)
    }

    @Test func largeShelvesLoadCompleteRowsAndKeepFocusWhenReflowed() {
        let first = LibraryPage.batchEnd(start: 0, count: 324, columns: 4, height: 720, through: 0)
        #expect(first == 32)
        #expect(LibraryPage.step(0x28, from: first - 1, count: 324, columns: 4) == 35)
        #expect(LibraryPage.batchEnd(start: first, count: 324, columns: 4, height: 720, through: 35) == 64)
        #expect(LibraryPage.batchEnd(start: 0, count: 324, columns: 3, height: 720, through: 300) == 303)
        #expect(LibraryPage.batchEnd(start: 320, count: 323, columns: 4, height: 720, through: 322) == 323)
    }

    @Test func keyboardStopsAtEdgesAndFindsTheShortLastRow() {
        func step(_ key: Int, _ index: Int) -> Int? { LibraryPage.step(key, from: index, count: 5, columns: 3) }
        #expect(step(0x25, 3) == nil)
        #expect(step(0x26, 0) == nil)
        #expect(step(0x27, 2) == nil)
        #expect(step(0x28, 2) == 4)
        #expect(step(0x26, 4) == 1)
        #expect(step(0x28, 4) == nil)
        #expect(step(0x27, 3) == 4)
    }
}
