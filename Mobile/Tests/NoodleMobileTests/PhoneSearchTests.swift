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

    @Test func shortcutsKeepThePictureOfTheRequestedConversation() async throws {
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = hubs.appendingPathComponent("Home")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: hubs) }
        let agent = ShareTarget(bot: bot, hub: folder, hubName: "Home")
        let team = ShareTarget(group: group, members: [bot], hub: folder, hubName: "Home")
        ShareTargets.save([agent, team], in: folder)

        let all = await ShortcutConversations.all(in: hubs)
        let ada = try #require(all.first { !$0.isGroup })
        let chat = try #require(all.first { $0.isGroup })
        let picture = try #require(ada.picture)
        #expect(ada.displayRepresentation.image == DisplayRepresentation.Image(data: picture))
        let widget = WidgetBot(hub: "Home", conversationID: bot.conversationID, name: ada.name, hubName: "Home", image: picture)
        #expect(BotEntity(widget, in: WidgetShelf()).displayRepresentation.image == ada.displayRepresentation.image)
        let matches = await ShortcutConversations.all(in: hubs, matching: " team ")
        let groupPicture = try #require(chat.picture)
        #expect(matches.first?.picture == groupPicture)
        #expect(chat.displayRepresentation.image == DisplayRepresentation.Image(data: groupPicture))

        var changed = agent.faces[0]
        changed.colour += 1
        let edited = ShareTarget(key: agent.key, name: agent.name, hubName: agent.hubName, isGroup: false, faces: [changed])
        ShareTargets.save([edited, team], in: folder)
        let requested = await ShortcutConversations.all(in: hubs, identifiers: [ada.id])
        #expect(requested.map(\.id) == [ada.id])
        let updated = try #require(requested.first?.picture)
        #expect(updated != picture)

        ShareTargets.save([], in: folder)
        #expect(await ShortcutConversations.all(in: hubs).isEmpty)
    }

    @Test func missingPicturesUseTheRightSymbol() {
        let items = rows("a", "Home")
        let agent = ConversationEntity(items[0], picture: nil)
        let team = ConversationEntity(items[1], picture: nil)
        let widget = WidgetBot(hub: "a", conversationID: bot.conversationID, name: agent.name, hubName: "Home")
        #expect(agent.displayRepresentation.image == DisplayRepresentation.Image(systemName: "person.crop.circle"))
        #expect(team.displayRepresentation.image == DisplayRepresentation.Image(systemName: "person.3.fill"))
        #expect(BotEntity(widget, in: WidgetShelf()).displayRepresentation.image == agent.displayRepresentation.image)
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

@MainActor struct IntentRoutingTests {
    @Test func openingActionsRunInTheForeground() {
        #expect(OpenAgentChatIntent.supportedModes == .foreground(.immediate))
        #expect(CallAgentIntent.supportedModes == .foreground(.immediate))
        #expect(AgentControlAction.supportedModes == .foreground(.immediate))
    }

    @Test func usingAControlOnColdLaunchWaitsForTheHubsAndRespectsCallingSupport() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pairing = HubPairing(directory: url, deviceName: "iPhone")
        var bot = WidgetBot(hub: CurrentHub.space(of: pairing), conversationID: UUID(), name: "Ada", hubName: "Home")
        let opening = AgentOpening()
        for callable in [true, false] {
            bot.callable = callable
            for action in [AgentAction.chat, .call] {
                opening.open(bot, action: action)
                #expect(opening.pending(ready: false) == nil)
                let link = try #require(opening.pending(ready: true))
                let route = try #require(CurrentHub.route(to: link, in: [pairing]))
                #expect(route.conversation == bot.conversationID)
                #expect(route.call == (callable && action == .call))
                #expect(CurrentHub.route(to: link, in: []) == nil)
                opening.link = nil
                #expect(opening.pending(ready: true) == nil)
            }
        }
    }
}
