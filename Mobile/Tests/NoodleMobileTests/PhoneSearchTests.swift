// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import CoreSpotlight
import Foundation
import HubLink
@testable import NoodleMobile
import Testing

@MainActor struct PhoneSearchTests {
    private let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Ada", provider: "test"), createdAt: Date())
    private let group = LinkGroup(id: UUID(), draft: .init(name: "Team", botIDs: []), createdAt: Date())

    private func rows(_ hub: String, _ name: String) -> [HubSearchItem] {
        HubSearchItem.items(hub: hub, hubName: name, bots: [bot], groups: [group],
                            library: [.init(id: bot.conversationID, kind: .noodlet, title: "Tiles", isPrivate: true, hub: hub)])
    }

    @Test func sameNameAndIdentifierOnTwoHubs() throws {
        let entries = rows("a/b", "Home") + rows("b", "Work")
        let snapshot = HubSearchIndex(items: entries, enabled: true)
        let id = WidgetBot.id(hub: "a/b", conversationID: bot.conversationID)
        let item = try #require(snapshot[id])
        let chat = ConversationEntity(item, picture: Data([1]))
        #expect(chat.id == id)
        #expect(chat.attributeSet.displayName == "Ada")
        #expect(chat.attributeSet.contentDescription == "Bot, Home")
        #expect(chat.attributeSet.thumbnailData == Data([1]))
        #expect(ConversationEntity(entries[1], picture: nil).attributeSet.contentDescription == "Group, Home")
        let game = NoodletEntity(entries[5], picture: nil)
        #expect(game.attributeSet.contentDescription == "Noodlet, Work")
        #expect(snapshot[game.id]?.hub == "b")
        #expect(snapshot[game.id]?.kind == .noodlet)
        #expect(snapshot[game.id]?.route(topic: "work") == NotificationRoute(topic: "work", conversation: bot.conversationID, noodlet: bot.conversationID))
        #expect(item.route(topic: "home") == NotificationRoute(topic: "home", conversation: bot.conversationID))
        #expect(entries[1].route(topic: "home").conversation == group.id)
        #expect(HubSearchIndex(items: entries, enabled: false)[game.id] == nil)
    }

    @Test func publicationAndLeaving() async {
        var writes = [HubSearchIndex.Changes]()
        let publisher = PhoneSearch { changes, _ in writes.append(changes) }
        let home = rows("a/b", "Home")
        let work = rows("b", "Work")
        func publish(_ items: [HubSearchItem], enabled: Bool = true) async {
            publisher.publish(HubSearchIndex(items: items, enabled: enabled), chats: [])
            await publisher.updating?.value
        }
        await publish(home + work)
        await publish(home + work)
        await publish(home)
        await publish(home, enabled: false)
        #expect(writes.map(\.removeAll) == [true, false, true])
        #expect(writes.first?.updated.count == 6)
        #expect(writes.dropFirst().first?.removed == work.map(\.id).sorted())
        #expect(writes.last?.updated.isEmpty == true)
    }

    @Test func switchOffDuringWriteAndRecoverFromPartialFailure() async {
        var writes = [HubSearchIndex.Changes]()
        let on = HubSearchIndex(items: rows("a/b", "Home"), enabled: true)
        let off = HubSearchIndex(items: [], enabled: false)
        var queueDisable: (() -> Void)?
        let publisher = PhoneSearch { changes, _ in
            writes.append(changes)
            if writes.count == 1 {
                queueDisable?()
                throw CocoaError(.fileWriteUnknown)
            }
        }
        queueDisable = { [weak publisher] in publisher?.publish(off, chats: []) }
        publisher.publish(on, chats: [])
        await publisher.updating?.value
        publisher.publish(on, chats: [])
        await publisher.updating?.value
        #expect(writes.map(\.removeAll) == [true, true, false])
        #expect(writes.map { $0.updated.count } == [3, 0, 3])
    }
}
