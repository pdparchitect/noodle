// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletRuntime
import Testing
import UIKit
@testable import NoodleMobile

@MainActor @Suite struct BotWidgetsTests {
    /// A Hub's key as spaces name it, base64 with the characters a link has to escape.
    private static let hub = "BJx+Qm/9a7c="

    private static func bot(_ name: String, hub: String = hub) -> WidgetBot {
        WidgetBot(hub: hub, conversationID: UUID(), name: name, hubName: "Studio")
    }

    private static func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    /// The widgets read back what the app saved; saving the same again writes nothing, so widgets reload only on a change.
    @Test func theShelfKeepsTheBotsAndSpaces() throws {
        let shelf = BotWidgetShelf(rootURL: Self.folder())
        #expect(shelf.load() == WidgetShelf())
        var scout = Self.bot("Scout")
        scout.image = Data([1, 2, 3])
        let saved = WidgetShelf(bots: [scout, Self.bot("Atlas")], spaces: [WidgetSpace(id: Self.hub, name: "Studio", bots: [scout.id])])

        #expect(try shelf.save(saved))
        #expect(shelf.load() == saved)
        #expect(try !shelf.save(saved))
    }

    /// All holds every bot. A space holds its own in its order, leaving out bots no longer there, and a space gone holds none.
    @Test func aSpaceHoldsItsBotsInItsOrder() {
        let scout = Self.bot("Scout"), atlas = Self.bot("Atlas"), nova = Self.bot("Nova", hub: "other")
        let work = UUID().uuidString
        let shelf = WidgetShelf(bots: [scout, atlas, nova], spaces: [
            WidgetSpace(id: Self.hub, name: "Studio", bots: [atlas.id, scout.id]),
            WidgetSpace(id: work, name: "Work", bots: [nova.id, WidgetBot.id(hub: Self.hub, conversationID: UUID()), scout.id]),
        ])

        #expect(shelf.bots(in: WidgetSpace.allID) == [scout, atlas, nova])
        #expect(shelf.bots(in: Self.hub) == [atlas, scout])
        #expect(shelf.bots(in: work) == [nova, scout])
        #expect(shelf.bots(in: UUID().uuidString) == nil)
        #expect(shelf.bot(atlas.id) == atlas)
        #expect(shelf.namesHubs)
        #expect(!WidgetShelf(bots: [scout, atlas]).namesHubs)
    }

    /// A widget's link names the conversation as the Mac's widgets do, and its Hub by key, whatever characters that has.
    /// Any other link, such as an invitation, is not a widget's.
    @Test func aWidgetsLinkLeadsBackToItsBot() throws {
        let bot = Self.bot("Scout")
        let url = WidgetLink(bot).url

        #expect(url.scheme == "noodle")
        #expect(url.host == "conversation")
        #expect(url.lastPathComponent == bot.conversationID.uuidString.lowercased())
        #expect(WidgetLink(url: url) == WidgetLink(hub: Self.hub, conversationID: bot.conversationID))
        #expect(WidgetLink(url: try #require(URL(string: "noodle://join-hub?invitation=abc"))) == nil)
        #expect(WidgetLink(url: try #require(URL(string: "noodle://conversation/\(bot.conversationID.uuidString)"))) == nil)
        #expect(WidgetLink(url: try #require(URL(string: "noodle://conversation/not-a-uuid?hub=abc"))) == nil)
    }

    /// A widget's call button links to the same conversation by noodle://call, which opens the chat and calls the bot.
    @Test func aCallButtonsLinkCallsItsBot() throws {
        let bot = Self.bot("Scout")
        let url = WidgetLink(bot, call: true).url

        #expect(url.scheme == "noodle")
        #expect(url.host == "call")
        #expect(url.lastPathComponent == bot.conversationID.uuidString.lowercased())
        #expect(WidgetLink(url: url) == WidgetLink(hub: Self.hub, conversationID: bot.conversationID, call: true))
        #expect(WidgetLink(url: WidgetLink(bot).url)?.call == false)
        #expect(WidgetLink(url: try #require(URL(string: "noodle://call/\(bot.conversationID.uuidString)"))) == nil)
        #expect(WidgetLink(url: try #require(URL(string: "noodle://call/not-a-uuid?hub=abc"))) == nil)
    }

    /// Call Agent, from Shortcuts or the Action Button, calls a bot that takes calls and opens the chat of one that does not.
    @Test func callingABotThatTakesNoCallsOpensItsChat() {
        var scout = Self.bot("Scout")
        #expect(WidgetLink(calling: scout) == WidgetLink(scout))
        scout.callable = true
        #expect(WidgetLink(calling: scout) == WidgetLink(scout, call: true))
    }

    /// Bots saved before widgets knew about calls read back as not callable; the flag is kept once saved.
    @Test func botsSavedBeforeCallsAreNotCallable() throws {
        let conversationID = UUID()
        let old = Data(#"{"bots":[{"conversationID":"\#(conversationID.uuidString)","hub":"abc","hubName":"Studio","name":"Scout"}],"spaces":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(WidgetShelf.self, from: old)
        #expect(decoded.bots == [WidgetBot(hub: "abc", conversationID: conversationID, name: "Scout", hubName: "Studio")])
        #expect(decoded.bots.first?.callable == false)

        let shelf = BotWidgetShelf(rootURL: Self.folder())
        var scout = Self.bot("Scout")
        scout.callable = true
        try shelf.save(WidgetShelf(bots: [scout, Self.bot("Atlas")]))
        #expect(shelf.load().bots.map(\.callable) == [true, false])
    }

    /// The Bot widget shows its call button only for a bot that takes calls, and only while the widget's Show Call
    /// Button is on, as it is until the person turns it off.
    @Test func theCallButtonShowsForABotThatTakesCallsUnlessTurnedOff() {
        var scout = Self.bot("Scout")
        #expect(!scout.showsCallButton())
        #expect(!scout.showsCallButton(setting: true))

        scout.callable = true
        #expect(scout.showsCallButton())
        #expect(scout.showsCallButton(setting: true))
        #expect(!scout.showsCallButton(setting: false))
    }

    /// Publishing tells the widgets which bots take calls, as the chat's Call button does.
    @Test func publishingMarksBotsThatTakeCalls() async {
        let shelf = BotWidgetShelf(rootURL: Self.folder())
        let face = BotFace(LinkBotDraft(name: "Scout", provider: "claude"), id: UUID())
        let caller = BotWidgetPublisher.Source.Bot(hub: Self.hub, hubName: "Studio", conversationID: UUID(), face: face, canCall: true)
        let quiet = BotWidgetPublisher.Source.Bot(hub: Self.hub, hubName: "Studio", conversationID: UUID(), face: face)

        await BotWidgetPublisher(shelf: shelf).publish(BotWidgetPublisher.Source(bots: [caller, quiet]))

        #expect(shelf.load().bots.map(\.callable) == [true, false])
    }

    @Test func addingAWidgetPreparesTheSameShelfAndCachedPictures() async throws {
        let root = Self.folder()
        let shelf = BotWidgetShelf(rootURL: root)
        let publisher = BotWidgetPublisher(shelf: shelf)
        let library = HubLibrary(pairing: HubPairing(directory: root, deviceName: "iPhone"))
        let item = WidgetNoodlet(hub: Self.hub, uuid: UUID(), title: "Garden", isPrivate: false,
                                 spaces: [Self.hub], artwork: "garden")
        let manifest = try JSONEncoder().encode(NoodletManifest(title: item.title))
        let previews = NoodletPreview.folder.appendingPathComponent(root.lastPathComponent, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: previews)
            try? FileManager.default.removeItem(at: root)
        }
        let png = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320)).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        }
        let file = try await NoodletPreview.file(item.uuid, revision: "first", kind: "png", in: previews) { @Sendable _ in (png, true) }
        let source = BotWidgetPublisher.Source(pins: [Self.hub: [item.id]], artwork: [
            .init(item: item, library: library, manifest: manifest, cache: root,
                  pictureRevision: "first", previewFolder: root.lastPathComponent)
        ])
        await publisher.publish(source, hasWidgets: false)
        publisher.previewReady(try #require(file), in: library, id: item.uuid)
        #expect(shelf.load().pins == source.pins)
        #expect(shelf.load().games?.first?.spaces == item.spaces)
        #expect(!FileManager.default.fileExists(atPath: shelf.art.path))

        await publisher.publish(source, hasWidgets: true, background: true)
        let icon = shelf.art.appendingPathComponent("garden.png")
        let cover = shelf.art.appendingPathComponent("garden.jpg")
        #expect(UIImage(contentsOfFile: icon.path)?.cgImage?.width == 256)
        #expect(UIImage(contentsOfFile: cover.path) != nil)

        await publisher.publish(.init(), hasWidgets: false, background: true)
        #expect(shelf.load().games == [])
        #expect(!FileManager.default.fileExists(atPath: icon.path))
        #expect(!FileManager.default.fileExists(atPath: cover.path))
    }

    @Test func backgroundFlushSupersedesAnOlderList() async {
        let shelf = BotWidgetShelf(rootURL: Self.folder())
        let publisher = BotWidgetPublisher(shelf: shelf)
        let old = (0..<20).map { index in
            BotWidgetPublisher.Source.Bot(hub: Self.hub, hubName: "Studio", conversationID: UUID(),
                face: BotFace(LinkBotDraft(name: "Bot \(index)", provider: "claude"), id: UUID()))
        }
        let first = Task { await publisher.publish(.init(bots: old)) }
        await Task.yield()
        publisher.cancel()
        first.cancel()
        await publisher.publish(.init(bots: [old[0]]), background: true)
        await first.value
        #expect(shelf.load().bots.map(\.id) == [old[0].id])
    }

    /// Opening a widget's call link calls the bot only while it takes calls and is not on one already; any other
    /// opening, as a tapped notification's, only opens the chat.
    @Test func onlyACallButtonStartsACall() {
        func thread(canCall: Bool) -> HubThread {
            .bot(LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "claude"),
                         createdAt: Date(), canCall: canCall))
        }
        let caller = thread(canCall: true), quiet = thread(canCall: false)
        let call = NotificationRoute(topic: "topic", conversation: caller.conversationID, call: true)
        let open = NotificationRoute(topic: "topic", conversation: caller.conversationID)

        #expect(AgentsView.startsCall(call, to: caller, calling: nil, canCallNow: true))
        #expect(AgentsView.startsCall(call, to: caller, calling: UUID(), canCallNow: true))
        #expect(!AgentsView.startsCall(call, to: caller, calling: caller.id, canCallNow: true))
        #expect(!AgentsView.startsCall(call, to: quiet, calling: nil, canCallNow: true))
        #expect(!AgentsView.startsCall(open, to: caller, calling: nil, canCallNow: true))
        // A bot that is not running now only has its chat opened.
        #expect(!AgentsView.startsCall(call, to: caller, calling: nil, canCallNow: false))
    }

    /// The app draws each bot's picture for the widgets, which cannot draw its symbol and colours themselves.
    @Test func publishingDrawsEachBotsPicture() async throws {
        let shelf = BotWidgetShelf(rootURL: Self.folder())
        let face = BotFace(LinkBotDraft(name: "Scout", provider: "claude", avatarSymbolName: "star", avatarColorIndex: 2), id: UUID())
        let bot = BotWidgetPublisher.Source.Bot(hub: Self.hub, hubName: "Studio", conversationID: UUID(), face: face)
        let space = WidgetSpace(id: Self.hub, name: "Studio", bots: [bot.id])

        await BotWidgetPublisher(shelf: shelf).publish(BotWidgetPublisher.Source(bots: [bot], spaces: [space]))

        let saved = shelf.load()
        #expect(saved.bots.map(\.name) == ["Scout"])
        #expect(saved.bots.map(\.id) == [bot.id])
        #expect(saved.spaces == [space])
        let picture = try #require(saved.bots.first?.image.flatMap(UIImage.init(data:))?.cgImage)
        #expect(picture.width == Int(BotWidgetPublisher.pictureSize * 3))
    }
}

extension BotWidgetsTests {
    @Test func pinsAndPicksKeepOrderWithinTheSpaceAndPrivateNoodletsRequireAPick() {
        let id = UUID()
        func game(_ hub: String, secret: Bool = false) -> WidgetNoodlet {
            WidgetNoodlet(hub: hub, uuid: id, title: "Game", isPrivate: secret, spaces: ["all"], artwork: "sample")
        }
        let a = game("one/+"), b = game("two"), c = game("three", secret: true)
        let all = [a, b, c]
        func choose(_ mode: WidgetChoice, _ ids: [String]) -> [WidgetNoodlet] {
            mode.items(all, id: \.id, pins: ids, picks: mode == .picked ? ids : [], isPrivate: { $0.isPrivate })
        }
        #expect(choose(.latest, []) == [a, b])
        #expect(choose(.space, []) == [a, b])
        #expect(choose(.pinned, [b.id, c.id, a.id]) == [b, a])
        #expect(choose(.pinned, [a.id, b.id]) == [a, b])
        #expect(choose(.picked, [c.id, "gone", b.id, c.id]) == [c, b])
        #expect(WidgetNoodlet.target(a.url)?.hub == a.hub)
        #expect(WidgetNoodlet.target(a.url)?.id == a.uuid)
        #expect(WidgetLink(url: a.url) == nil)
    }

    @Test func picksComeFirstAndFiltersFillRemainingPlaces() throws {
        let a = Self.bot("Scout"), b = Self.bot("Nova", hub: "two")
        let first = WidgetNoodlet(hub: a.hub, uuid: UUID(), title: "A", category: "games",
                                  isPrivate: false, spaces: ["one"], artwork: "a")
        let second = WidgetNoodlet(hub: b.hub, uuid: first.uuid, title: "B", category: "tools",
                                   isPrivate: true, spaces: ["two"], artwork: "b")
        let shelf = WidgetShelf(bots: [a, b], spaces: [WidgetSpace(id: "one", name: "One", bots: [a.id])],
                                pins: ["one": [first.id, a.id]], games: [first, second])
        for mode in WidgetChoice.allCases {
            let picked = shelf.noodlets(in: "one", category: "Games", order: mode, picks: [second.id, "gone", first.id, second.id])
            #expect(picked == [second, first])
            let bots = shelf.selectedBots(in: "one", snapshots: [:], now: Date(), order: mode, picks: [b.id, a.id, b.id])
            #expect(bots?.map(\.bot.id) == [b.id, a.id])
            let games = shelf.noodlets(in: "one", category: "Games", order: mode, picks: [second.id])
            #expect(games == (mode == .picked ? [second] : [second, first]))
            let rows = shelf.selectedBots(in: "one", snapshots: [:], now: Date(), order: mode, picks: [b.id])
            #expect(rows?.map(\.bot.id) == (mode == .picked ? [b.id] : [b.id, a.id]))
            #expect(shelf.noodlets(in: "one", category: "Tools", order: mode, picks: [second.id]) == [second])
            if mode != .picked {
                #expect(shelf.noodlets(in: "one", category: "Games", order: mode, picks: []) == [first])
                #expect(shelf.selectedBots(in: "one", snapshots: [:], now: Date(), order: mode, picks: [])?.map(\.bot.id) == [a.id])
            }
        }
        #expect(shelf.noodlets(in: "one", category: "Tools", order: .latest, picks: []).isEmpty)
        #expect(shelf.noodlets(in: "two", category: "All", order: .space, picks: []).isEmpty)
        #expect(shelf.noodlets(in: "one", category: "All", order: .latest, picks: ["gone"]) == [first])
        #expect(shelf.selectedNoodlet(nil) == nil)
        #expect(shelf.selectedNoodlet("gone") == nil)
        #expect(shelf.selectedNoodlet(second.id) == second)
        #expect(WidgetNoodlet.target(second.url)?.hub == b.hub)
    }

    @Test func waitingIsOptInAfterSortingAndIndependentOfStatus() throws {
        let a = Self.bot("Scout"), b = Self.bot("Nova"), now = Date()
        let request = LinkTask(id: UUID(), title: "Review", state: .waiting, waitingOn: .you,
                               conversationID: a.conversationID, updatedAt: now)
        let agent = LinkBot(id: UUID(), conversationID: a.conversationID, draft: LinkBotDraft(name: a.name, provider: "claude"),
                            createdAt: now, phase: .working, status: "Drafting", tasks: [request])
        let row = try #require(LinkWidgetBot(bot: agent, latest: now, unread: true))
        var recent = row
        recent.conversationID = b.conversationID
        recent.waiting = nil
        recent.latest = now.addingTimeInterval(1)
        let shelf = WidgetShelf(bots: [b, a], spaces: [WidgetSpace(id: a.hub, name: "Studio", bots: [b.id, a.id])])
        let rows = try #require(shelf.activity(in: "all", snapshots: [a.hub: WidgetSnapshot(heardAt: now, rows: [recent, row])],
                                               now: now, latest: true))
        let first = try #require(rows.first)
        #expect(first.bot.id == a.id)
        let hidden = first.displayed()
        #expect(hidden.detail == "Drafting")
        #expect(hidden.summary == "Scout, Working, Unread")
        #expect(hidden.link.request == nil)
        #expect(first.displayed(showStatus: false).summary == "Scout")
        let visible = first.displayed(showWaitingForYou: true, showStatus: false)
        #expect(visible.summary == "Scout, Waiting for you")
        #expect(visible.detail.hasPrefix("Waiting for you"))
        #expect(visible.link.request == request.id)
        #expect(first.displayed(showWaitingForYou: true).summary == "Scout, Waiting for you, Working, Unread")
        #expect(rows.compactMap { $0.row?.waiting }.count == 1)
    }

    @Test func onlyWidgetFoldersAreReadAndOfflineRowsKeepTheirOwnTime() async throws {
        let store = BotWidgetShelf(rootURL: Self.folder())
        defer { try? FileManager.default.removeItem(at: store.keys) }
        let a = Self.bot("Scout"), b = Self.bot("Nova", hub: "two")
        let shelf = WidgetShelf(bots: [a, b], spaces: [
            WidgetSpace(id: a.hub, name: "One", bots: [a.id]), WidgetSpace(id: b.hub, name: "Two", bots: [b.id])
        ], folders: [a.hub: "first", b.hub: "second", "bad": "../Hubs"])
        let old = Date().addingTimeInterval(-LinkWidgetBot.workingLifetime)
        let task = LinkTask(id: UUID(), title: "Keep private", state: .waiting, waitingOn: .you,
                            conversationID: a.conversationID, updatedAt: old)
        let bot = LinkBot(id: UUID(), conversationID: a.conversationID, draft: LinkBotDraft(name: a.name, provider: "claude"),
                          createdAt: old, phase: .working, status: "Sensitive", tasks: [task])
        let row = try #require(LinkWidgetBot(bot: bot, latest: old, unread: true))
        try store.publish([row], in: #require(store.folder("first")), now: old)
        try store.publish([], in: #require(store.folder("second")), now: old)
        let snapshots = await store.snapshots(for: shelf, space: "all", refresh: true) { folder in
            #expect(folder == store.folder("first") || folder == store.folder("second"))
            if folder.lastPathComponent == "first" { throw CancellationError() }
            return []
        }
        #expect(snapshots[a.hub]?.heardAt == old)
        #expect(snapshots[b.hub]?.heardAt != old)
        let activities = try #require(shelf.activity(in: "all", snapshots: snapshots, now: Date(), latest: true, privateDetails: false))
        #expect(activities.map(\.bot.id) == [a.id])
        let first = try #require(activities.first)
        #expect(first.row?.working == false)
        #expect(first.row?.unread == true)
        #expect(first.row?.status == nil)
        #expect(first.row?.waiting?.title == nil)
        #expect(WidgetLink(url: first.link.url)?.request == task.id)
        store.prune(keeping: ["second"])
        #expect(store.snapshot(try #require(store.folder("first"))) == nil)
    }
}

extension BotWidgetsTests {
    @Test func missingNoodletWaitsOnlyUntilTheLibraryAnswersOrFails() {
        let id = UUID()
        for state in [WidgetLibraryState.loaded, .unreachable] {
            var route: NotificationRoute? = NotificationRoute(topic: "hub", conversation: id, noodlet: id)
            #expect(WidgetLibraryState.loading.discardMissingNoodlet(&route) == nil)
            #expect(route?.noodlet == id)
            #expect(state.discardMissingNoodlet(&route) != nil)
            #expect(route == nil)
            #expect(WidgetLibraryState.loaded.discardMissingNoodlet(&route) == nil)
        }
    }
}
