// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import Testing
@testable import NoodleWindowsApp

@MainActor struct LibraryTests {
    @Test func assignedBotsUseHubPicturesAndReadAllNames() throws {
        let bots = ["Ada", "Bob", "Cleo", "Dinah"].enumerated().map { index, name in
            LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: name, provider: "", avatarColorIndex: index),
                    createdAt: .distantPast)
        }
        let ids = bots.map(\.id)
        let indexed = Dictionary(uniqueKeysWithValues: zip(ids, bots))
        #expect(AssignedBots(ids: [], bots: indexed) == nil)
        for count in [1, 3, 4] {
            let row = try #require(AssignedBots(ids: Array(ids.prefix(count)), bots: indexed))
            #expect(row.pictures == bots.prefix(min(count, 3)).map(Picture.init))
            #expect(row.users.otherCount == max(0, count - 3))
            for bot in bots.prefix(count) { #expect(row.label("Studio").contains(bot.draft.name)) }
        }
        let editing = try #require(AssignedBots(ids: [UUID()] + ids, bots: indexed, editing: ids[3]))
        #expect(editing.pictures == [bots[3], bots[0], bots[1]].map(Picture.init))
        #expect(editing.users.otherCount == 2)
        #expect(editing.label("Studio").contains("one other bot"))
    }

    @Test func computerScreensKeepTheLastPictureWhileOffAndForgetItWhenWithdrawn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = LibraryScreens(directory: root)
        let user = UUID(), id = UUID()
        var status = LinkStatus(hubName: "Studio", userName: "Test", planName: "", harnesses: [], endpoints: [],
                                userID: user, hasLibrary: true)
        var pc = LinkComputer(id: id, name: "PC", kind: "Windows", state: "Running", symbol: "", hasDesktop: true)
        let initial = Data([1]), update = Data([2])
        var shown = [Data?]()
        func show(_ data: Data?) { shown.append(data) }
        cache.update(status: status, computers: [pc])
        await cache.load(id, current: { true }, request: { request in
            if case .picture(.computerScreen(let target)) = request { #expect(target == id) }
            else { Issue.record("Only a screen request is expected") }
            return .picture(initial)
        }, show: show)
        let first = try #require(cache.file(id))
        #expect(try Data(contentsOf: first) == initial)
        #expect(shown == [initial])
        pc.state = "Stopped"
        cache.update(status: status, computers: [pc])
        shown.removeAll()
        await cache.load(id, current: { true }, request: { _ in .picture(update) }, show: show)
        #expect(shown == [initial, update])
        #expect(try Data(contentsOf: first) == update)
        shown.removeAll()
        await cache.load(id, current: { true }, request: { _ in throw URLError(.notConnectedToInternet) }, show: show)
        #expect(shown == [update])
        shown.removeAll()
        await cache.load(id, current: { true }, request: { _ in .picture(nil) }, show: show)
        #expect(shown == [update, nil])
        #expect(!FileManager.default.fileExists(atPath: first.path))
        await cache.load(id, current: { true }, request: { _ in .picture(initial) }, show: show)
        let reopened = LibraryScreens(directory: root)
        reopened.update(status: status, computers: nil)
        #expect(FileManager.default.fileExists(atPath: first.path))
        await reopened.load(id, current: { true }, request: { _ in
            Issue.record("Wait for the signed-in person's list")
            return .picture(initial)
        }, show: { _ in Issue.record("No current list") })
        reopened.update(status: status, computers: [])
        #expect(!FileManager.default.fileExists(atPath: first.path))
        status.offersComputers = false
        cache.update(status: status, computers: [pc])
        await cache.load(id, current: { true }, request: { _ in
            Issue.record("A disabled plan must not request screens")
            return .picture(initial)
        }, show: { _ in Issue.record("A disabled plan must not show screens") })
    }

    @Test func computerScreenDisplaysTheReplyEvenWhenFirstWriteOrReplacementFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let status = LinkStatus(hubName: "Studio", userName: "Test", planName: "", harnesses: [], endpoints: [],
                                userID: UUID(), hasLibrary: true)
        let pc = LinkComputer(id: id, name: "PC", kind: "Windows", state: "Stopped", symbol: "", hasDesktop: true)
        var attempts = [Data]()
        let cache = LibraryScreens(directory: root) { data, _ in
            attempts.append(data)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        cache.update(status: status, computers: [pc])
        let file = try #require(cache.file(id))
        let initial = Data([1]), fresh = Data([2])
        var shown = [Data?]()
        await cache.load(id, current: { true }, request: { _ in .picture(initial) }) { shown.append($0) }
        #expect(shown == [initial])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try initial.write(to: file)
        shown.removeAll()
        await cache.load(id, current: { true }, request: { _ in .picture(fresh) }) { shown.append($0) }
        #expect(shown == [initial, fresh])
        #expect(attempts == [initial, fresh])
        #expect(try Data(contentsOf: file) == initial)
    }

    @Test func computerScreensRejectStaleRepliesAndSeparatePeopleAndHubs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = LibraryScreens(directory: root.appendingPathComponent("A"))
        let b = LibraryScreens(directory: root.appendingPathComponent("B"))
        let id = UUID()
        var status = LinkStatus(hubName: "Studio", userName: "Test", planName: "", harnesses: [], endpoints: [],
                                userID: UUID(), hasLibrary: true)
        var pc = LinkComputer(id: id, name: "PC", kind: "Linux", state: "Stopped", symbol: "", hasDesktop: true)
        let data = Data([1])
        var shown = [Data?]()
        func show(_ data: Data?) { shown.append(data) }
        for cache in [a, b] {
            cache.update(status: status, computers: [pc])
            await cache.load(id, current: { true }, request: { _ in .picture(data) }, show: show)
        }
        let first = try #require(a.file(id)), other = try #require(b.file(id))
        #expect(try Data(contentsOf: first) == data)
        #expect(try Data(contentsOf: other) == data)
        #expect(shown.count == 2 && first != other)
        status.userID = UUID()
        a.update(status: status, computers: [pc])
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        shown.removeAll()
        await a.load(id, current: { true }, request: { _ in
            a.update(status: status, computers: [])
            a.update(status: status, computers: [pc])
            return .picture(data)
        }, show: show)
        #expect(shown.isEmpty)
        var authorized = true
        await a.load(id, current: { authorized }, request: { _ in authorized = false; return .picture(data) }, show: show)
        #expect(shown.isEmpty)
        await a.load(id, current: { true }, request: { _ in .picture(data) }, show: show)
        let second = try #require(a.file(id))
        #expect(try Data(contentsOf: second) == data)
        #expect(shown.count == 1 && first != second)
        pc.hasDesktop = false
        a.update(status: status, computers: [pc])
        #expect(!FileManager.default.fileExists(atPath: second.path))
        pc.hasDesktop = true
        status.userID = nil
        a.update(status: status, computers: [pc])
        await a.load(id, current: { true }, request: { _ in
            Issue.record("No identifiable owner")
            return .picture(data)
        }, show: show)
        #expect(shown.count == 1)
    }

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
        #expect(JoinedLibrary(allowed).actions(for: item, kept: saved[0])?.sharing == nil)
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

    @Test func sharedCopiesNeverOfferALiveViewAndWorkWithoutStreaming() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = "BEhnsDZStQfLMoSoKK4ZQvb0rOhU49qIX51h+o1GRTuRTSdeWLgusF4zPaU7KyvfPYKhUFhsFaMUDl8p2MoP7s8="
        let hub = #"{"name":"Studio","key":"\#(key)","endpoints":[],"deviceEndpoints":[],"userName":"Ada"}"#
        try Data(hub.utf8).write(to: folder.appendingPathComponent("hub.json"))
        let manifest = Data(#"{"title":"Sketch","category":"creativity"}"#.utf8)
        let original = LinkKeptNoodlet(id: UUID(), manifest: manifest)
        let liveOnly = LinkKeptNoodlet(id: UUID(), manifest: manifest, streamOnly: true)
        let user = UUID()
        var mine = LinkKeptNoodlet(id: UUID(), manifest: manifest)
        mine.share = .init(ownerID: user, ownerName: "Ada", sourceID: original.id, isOwner: true)
        var theirs = LinkKeptNoodlet(id: UUID(), manifest: manifest)
        theirs.share = .init(ownerID: UUID(), ownerName: "Eve", sourceID: UUID(), isOwner: false)
        for streams in [false, true] {
            try JSONEncoder().encode([original, mine, theirs, liveOnly]).write(to: folder.appendingPathComponent("noodlets.json"))
            var status = LinkStatus(hubName: "Studio", userName: "Ada", planName: "", harnesses: [], endpoints: [],
                                    userID: user, hasLibrary: true, streamsNoodlets: streams)
            status.acceptsNoodlets = true
            try JSONEncoder().encode(status).write(to: folder.appendingPathComponent("status.json"))
            let library = JoinedLibrary(HubChats(pairing: HubPairing(directory: folder, deviceName: "Test")))
            let items = library.listings(computers: [])
            let source = try #require(items.first { $0.id == original.id })
            let actions = try #require(library.actions(for: source, kept: original))
            #expect(actions.opening == (streams ? .stream : nil))
            #expect(!library.permitsSharedCopy(original.id))
            #expect(actions.sharing == .share)
            #expect(actions.primary == (streams ? "Open" : "Share with People…"))
            #expect(!library.isShared(source.linkItem))
            #expect(items.contains { $0.id == liveOnly.id } == streams)
            for copy in [mine, theirs] {
                let listing = try #require(items.first { $0.id == copy.id })
                let actions = try #require(library.actions(for: listing, kept: copy))
                #expect(library.isShared(listing.linkItem))
                #expect(library.permitsSharedCopy(copy.id))
                #expect(actions.opening == .sharedCopy)
                #expect(actions.primary == "Open")
                #expect(actions.sharing == (copy.id == mine.id ? .manage : .details))
                var restricted = copy
                restricted.streamOnly = true
                #expect(library.actions(for: listing, kept: restricted)?.canOpen == false)
                let credit = copy.id == mine.id ? "Shared by Ada" : "Shared by Eve"
                #expect(listing.detail == credit)
                #expect(listing.row(pinned: true).detail == credit)
                #expect(PaletteItem.listing(listing, bots: [], open: { _ in }).detail == credit)
            }
            library.cache.forgetShares()
            #expect(!library.permitsSharedCopy(mine.id))
            #expect(!library.permitsSharedCopy(theirs.id))
            #expect(library.listings(computers: []).contains { $0.id == original.id })
        }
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
