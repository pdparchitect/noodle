// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubLink
@testable import NoodleCore
import XCTest

/// A bot that runs on its owner's Mac, which the Hub keeps the conversations of for the people it
/// is shared with, over loopback QUIC.
@MainActor final class HubHostedBotsTests: XCTestCase {
    private struct Fixture {
        let hub: TestHub
        let ada: HubUser
        /// Ada's Mac, which hosts the bot.
        let mac: HubPairing
        let grace: HubUser
        let gracesPhone: HubPairing
    }

    private func fixture(pushes: (any HubPushPublisher)? = nil) async throws -> Fixture {
        let hub = try TestHub(self, pushes: pushes)
        try await hub.start()
        let ada = try hub.access.addUser(named: "Ada")
        let mac = try await hub.device("Mac", of: ada)
        let grace = try hub.access.addUser(named: "Grace")
        let phone = try await hub.device("Grace", of: grace)
        return Fixture(hub: hub, ada: ada, mac: mac, grace: grace, gracesPhone: phone)
    }

    /// Ada's Mac publishes its bot and shares it with Grace.
    private func host(_ f: Fixture, id: UUID = UUID(), name: String = "Alfred") async throws -> UUID {
        guard case .hostedBot(let bot) = try await f.mac.request(.host(.publish(id: id, LinkBotDraft(name: name, provider: "")))) else {
            throw LinkError("Unexpected Hub reply")
        }
        XCTAssertEqual(bot.id, id)
        _ = try await f.mac.request(.shareBot(id: id, people: [f.grace.id]))
        return id
    }

    private func bots(of device: HubPairing) async throws -> [LinkBot] {
        guard case .bots(let bots) = try await device.request(.bots) else { throw LinkError("Unexpected Hub reply") }
        return bots
    }

    private func hosted(by device: HubPairing) async throws -> [LinkHostedBot] {
        guard case .hostedBots(let bots) = try await device.request(.host(.bots)) else { throw LinkError("Unexpected Hub reply") }
        return bots
    }

    private func messages(in conversation: UUID, of device: HubPairing) async throws -> [LinkMessage] {
        guard case .messages(let page) = try await device.request(.messagePage(LinkMessagePage(conversationID: conversation, after: 0))) else {
            throw LinkError("Unexpected Hub reply")
        }
        return page.messages
    }

    private func hostMessages(in conversation: UUID, of device: HubPairing) async throws -> [LinkMessage] {
        guard case .messages(let page) = try await device.request(.host(.messagePage(LinkMessagePage(conversationID: conversation, after: 0)))) else {
            throw LinkError("Unexpected Hub reply")
        }
        return page.messages
    }

    /// Waits for the first event `matches` accepts, failing rather than waiting forever when none comes.
    private func expect(_ what: String, in events: AsyncThrowingStream<LinkEvent, Error>, file: StaticString = #filePath,
                        line: UInt = #line, where matches: @escaping @Sendable (LinkEvent) -> Bool) async throws {
        let heard = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for try await event in events where matches(event) { return true }
                return false
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                return false
            }
            let first = try await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !heard { XCTFail("Never heard \(what)", file: file, line: line) }
    }

    /// Grace talks with Ada's bot in her own conversation on the Hub, as with any bot shared with her.
    /// Her messages are kept while the Mac is away; the Mac reads them, replies and marks them taken.
    func testPeopleTalkWithABotItsOwnersMacHosts() async throws {
        let f = try await fixture()
        let id = try await host(f)
        XCTAssertTrue(f.hub.runtime.remoteAgentIDs.contains(id), "The Hub never runs a bot its owner's Mac hosts")
        XCTAssertNil(try f.hub.repository.loadAgents().first { $0.id == id }?.harnessIdentifier)
        let adas = try await bots(of: f.mac)
        XCTAssertEqual(adas, [], "A hosted bot is not one of its owner's Hub bots")

        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        XCTAssertEqual(graces.id, id)
        XCTAssertEqual(graces.owner, "Ada")
        XCTAssertEqual(graces.draft.name, "Alfred")
        XCTAssertEqual(graces.phase, .offline, "Nothing reports it while the Mac is away")
        XCTAssertFalse(graces.canCall)
        let hostedHere = try await hosted(by: f.mac)
        XCTAssertEqual(hostedHere,
                       [LinkHostedBot(id: id, conversations: [LinkGuestConversation(id: graces.conversationID, person: f.grace.id, name: "Grace")])])

        let hello = UUID()
        _ = try await f.gracesPhone.request(.send(LinkOutgoingMessage(conversationID: graces.conversationID, id: hello, body: "Hello")))
        let waiting = try await hostMessages(in: graces.conversationID, of: f.mac)
        XCTAssertEqual(waiting.map(\.body), ["Hello"])
        XCTAssertEqual(waiting.first?.author, .you)
        XCTAssertEqual(waiting.first?.delivered, false)

        _ = try await f.mac.request(.host(.delivered(conversationID: graces.conversationID, messageIDs: [hello])))
        let reply = LinkHostedReply(conversationID: graces.conversationID, id: UUID(), body: "Good evening, Grace.")
        guard case .message(let sent) = try await f.mac.request(.host(.reply(reply))) else { return XCTFail("not sent") }
        XCTAssertEqual(sent.author, .bot(id))
        _ = try await f.mac.request(.host(.reply(reply)))
        let seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.map(\.body), ["Hello", "Good evening, Grace."], "A reply sent again is kept once")
        XCTAssertEqual(seen.first?.delivered, true)
        XCTAssertEqual(seen.last?.author, .bot(id))
    }

    /// Only the Mac that published a bot asks about it: not its owner's other devices, nor anyone else,
    /// and it reaches nothing else on the Hub that way.
    func testOnlyTheHostingDeviceReachesItsBot() async throws {
        let f = try await fixture()
        let id = try await host(f)
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let adasPhone = try await f.hub.device("iPhone", of: f.ada)
        let file = LinkAttachment(id: UUID(), filename: "a.txt", mediaType: "text/plain", byteCount: 1)
        let refused: [LinkHostRequest] = [
            .publish(id: id, LinkBotDraft(name: "Mine", provider: "")),
            .messagePage(LinkMessagePage(conversationID: graces.conversationID, after: 0)),
            .download(conversationID: graces.conversationID, attachmentID: UUID(), offset: 0),
            .upload(conversationID: graces.conversationID, attachment: file, offset: 0, data: Data([1])),
            .reply(LinkHostedReply(conversationID: graces.conversationID, id: UUID(), body: "Hi")),
            .delivered(conversationID: graces.conversationID, messageIDs: []),
            .phase(botID: id, phase: .ready),
            .react(LinkReactionChange(conversationID: graces.conversationID, messageID: UUID(), emoji: "👍", present: true)),
            .effect(conversationID: graces.conversationID, id: UUID(), kind: "confetti"),
        ]
        for (name, device) in [("Ada's phone", adasPhone), ("Grace", f.gracesPhone)] {
            for request in refused {
                do {
                    _ = try await device.request(.host(request))
                    XCTFail("\(name) reached a bot it does not host: \(request)")
                } catch {}
            }
            let theirs = try await hosted(by: device)
            XCTAssertEqual(theirs, [])
        }
        let untouched = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(untouched, [])

        // Publishing never takes over a bot the Hub runs, nor reads its conversations.
        let plan = try f.hub.access.addPlan(named: "Family")
        f.hub.access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan)
        f.hub.access.move(f.ada, to: plan)
        guard case .bot(let hubBot) = try await f.mac.request(.createBot(LinkBotDraft(name: "Jeeves", provider: "claude-code"))) else {
            return XCTFail("no bot")
        }
        for request in [LinkHostRequest.publish(id: hubBot.id, LinkBotDraft(name: "Mine", provider: "")),
                        .messagePage(LinkMessagePage(conversationID: hubBot.conversationID, after: 0)),
                        .reply(LinkHostedReply(conversationID: hubBot.conversationID, id: UUID(), body: "Hi"))] {
            do {
                _ = try await f.mac.request(.host(request))
                XCTFail("Reached a Hub bot as if hosting it: \(request)")
            } catch {}
        }
        XCTAssertEqual(try f.hub.repository.loadAgents().first { $0.id == hubBot.id }?.harnessIdentifier, "claude-code")
    }

    /// Sharing through other Hubs is for the owner's own Mac; a Noodle Hub shares its bots itself.
    func testANoodleHubSharesNothingThroughOtherHubs() async throws {
        let f = try await fixture()
        let id = try await host(f)
        for request in [LinkRequest.hubSharing(botID: id), .shareOnHub(botID: id, hub: "other", people: [])] {
            do {
                _ = try await f.mac.request(request)
                XCTFail("A Noodle Hub shared through other Hubs: \(request)")
            } catch {}
        }
    }

    /// The Hub runs nothing of a hosted bot and manages it only as far as sharing, archiving and deleting.
    func testAHostedBotIsNotRunOrEditedOnTheHub() async throws {
        let f = try await fixture()
        let id = try await host(f)
        let refused: [LinkRequest] = [
            .updateBot(id: id, LinkBotDraft(name: "Jeeves", provider: "claude-code")),
            .kick(botID: id), .newSession(botID: id), .organize(botID: id), .confirmKick(botID: id, confirmationID: UUID()),
        ]
        for request in refused {
            do {
                _ = try await f.mac.request(request)
                XCTFail("Ran or edited a hosted bot on the Hub: \(request)")
            } catch {}
        }

        // Archived, Grace no longer sees it; brought back, her conversation is there again.
        guard let before = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        _ = try await f.mac.request(.archive(LinkArchiveChange(id: id, archived: true)))
        let whileArchived = try await bots(of: f.gracesPhone)
        XCTAssertEqual(whileArchived, [])
        _ = try await f.mac.request(.archive(LinkArchiveChange(id: id, archived: false)))
        let back = try await bots(of: f.gracesPhone)
        XCTAssertEqual(back.first?.conversationID, before.conversationID)

        // A new name and picture reach Grace.
        guard case .hostedBot = try await f.mac.request(.host(.publish(id: id, LinkBotDraft(name: "Jeeves", provider: "",
                                                                                             avatarSymbolName: "cup.and.saucer")))) else {
            return XCTFail("not changed")
        }
        let renamed = try await bots(of: f.gracesPhone).first
        XCTAssertEqual(renamed?.draft.name, "Jeeves")
        XCTAssertEqual(renamed?.draft.avatarSymbolName, "cup.and.saucer")

        _ = try await f.mac.request(.deleteBot(id: id))
        let afterwards = try await bots(of: f.gracesPhone)
        XCTAssertEqual(afterwards, [])
        XCTAssertTrue(try f.hub.repository.loadConversations().isEmpty)
        let nothingHosted = try await hosted(by: f.mac)
        XCTAssertEqual(nothingHosted, [])
        XCTAssertFalse(f.hub.runtime.remoteAgentIDs.contains(id))
    }

    /// Grace sees the bot online, and what it is doing, only while Ada's Mac is connected.
    func testAHostedBotIsOnlineWhileItsMacIsConnected() async throws {
        let f = try await fixture()
        let id = try await host(f)
        let events = try await f.gracesPhone.subscribe()
        _ = try await f.gracesPhone.request(.bots)
        f.hub.bots.checkForChanges()

        let macEvents = try await f.mac.subscribe()
        let following = Task { for try await _ in macEvents {} }
        _ = try await f.mac.request(.host(.phase(botID: id, phase: .working)))
        try await expect("that it works", in: events) { if case .botPhase(id, .working) = $0 { true } else { false } }
        let working = try await bots(of: f.gracesPhone)
        XCTAssertEqual(working.first?.phase, .working)

        following.cancel()
        try await expect("that it went offline", in: events) { if case .botPhase(id, .offline) = $0 { true } else { false } }
        let offline = try await bots(of: f.gracesPhone)
        XCTAssertEqual(offline.first?.phase, .offline)
    }

    /// The Mac hears when Grace writes, and her conversation reaches none of Ada's other devices.
    func testTheHostingMacHearsOfNewMessages() async throws {
        let f = try await fixture()
        _ = try await host(f)
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let adasPhone = try await f.hub.device("iPhone", of: f.ada)
        let macEvents = try await f.mac.subscribe()
        let phoneEvents = try await adasPhone.subscribe()
        _ = try await f.mac.request(.status)
        f.hub.bots.checkForChanges()

        _ = try await f.gracesPhone.request(.send(LinkOutgoingMessage(conversationID: graces.conversationID, id: UUID(), body: "Hello")))
        f.hub.bots.checkForChanges()
        let conversation = graces.conversationID
        try await expect("Grace's message", in: macEvents) { if case .conversationChanged(conversation, 1) = $0 { true } else { false } }

        // Ada's phone hears of something of her own, and never of Grace's conversation before it.
        _ = try await adasPhone.request(.setAvatar(LinkAvatar(colour: 2)))
        let heard = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for try await event in phoneEvents {
                    if case .conversationChanged(conversation, _) = event { return true }
                    if case .usersChanged = event { return false }
                }
                return false
            }
            group.addTask { try await Task.sleep(for: .seconds(2)); return false }
            let first = try await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertFalse(heard, "Ada's phone heard of Grace's conversation")
    }

    /// Reactions travel both ways: the bot's, from the Mac, reach Grace, and the Mac hears of hers.
    func testReactionsTravelBothWays() async throws {
        let f = try await fixture()
        let id = try await host(f)
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let hello = UUID()
        _ = try await f.gracesPhone.request(.send(LinkOutgoingMessage(conversationID: graces.conversationID, id: hello, body: "Hello")))
        let thumbs = LinkReactionChange(conversationID: graces.conversationID, messageID: hello, emoji: "👍", present: true)
        guard case .message(let reacted) = try await f.mac.request(.host(.react(thumbs))) else { return XCTFail("not reacted") }
        XCTAssertEqual(reacted.reactions, [LinkReaction(author: .bot(id), emoji: "👍")])
        let seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.first?.reactions, [LinkReaction(author: .bot(id), emoji: "👍")])

        let reply = LinkHostedReply(conversationID: graces.conversationID, id: UUID(), body: "Good evening.")
        _ = try await f.mac.request(.host(.reply(reply)))
        let macEvents = try await f.mac.subscribe()
        _ = try await f.mac.request(.status)
        f.hub.bots.checkForChanges()
        _ = try await f.gracesPhone.request(.react(LinkReactionChange(conversationID: graces.conversationID, messageID: reply.id,
                                                                      emoji: "❤️", present: true)))
        let replyID = reply.id
        try await expect("Grace's reaction", in: macEvents) {
            if case .messageChanged(let message) = $0 { message.id == replyID && message.reactions == [LinkReaction(author: .you, emoji: "❤️")] }
            else { false }
        }
        do {
            _ = try await f.mac.request(.host(.react(LinkReactionChange(conversationID: graces.conversationID, messageID: hello,
                                                                        emoji: "not one", present: true))))
            XCTFail("Took a reaction that is not an emoji")
        } catch {}
    }

    func testColdChatListsRefreshOnceWithoutReadingTranscripts() async throws {
        let hub = try TestHub(self)
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let user = try hub.access.addUser(named: "Ada")
        hub.access.move(user, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "codex"), for: user)
        let group = try hub.bots.createGroup(.init(name: "House", botIDs: [bot.id]), for: user)
        let reply = try hub.repository.sendAgentMessage(agentID: bot.id, conversationID: group.id, body: "Tea?")
        let changed = try hub.repository.setReaction(conversationID: group.id, messageID: reply.id,
                                                     author: .user, emoji: "👍", present: true)
        let id = try XCTUnwrap(changed.reactionChanges?.last?.id)
        var bots = 0, groups = 0
        hub.bots.onChange = { _, event in
            switch event {
            case .botsChanged: bots += 1
            case .groupsChanged: groups += 1
            default: break
            }
        }
        let before = hub.repository.transcriptReads.all
        XCTAssertNil(try hub.bots.bots(for: user).first?.reactionCursor)
        XCTAssertNil(try hub.bots.groups(for: user).first?.reactionCursor)
        XCTAssertEqual(hub.repository.transcriptReads.all, before)
        await hub.bots.checkForChangesInBackground()
        let scanned = hub.repository.transcriptReads.all
        XCTAssertEqual(scanned - before, 2)
        XCTAssertEqual(try hub.bots.bots(for: user).first?.reactionCursor, .init(sequence: 0, changeID: nil))
        XCTAssertEqual(try hub.bots.groups(for: user).first?.reactionCursor, .init(sequence: 1, changeID: id))
        await hub.bots.checkForChangesInBackground()
        XCTAssertEqual(hub.repository.transcriptReads.all, scanned)
        XCTAssertEqual(bots, 1)
        XCTAssertEqual(groups, 1)
    }

    func testWarmListsRefreshAfterLowerEqualAndHigherRestores() async throws {
        let hub = try TestHub(self)
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let user = try hub.access.addUser(named: "Ada")
        hub.access.move(user, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "codex"), for: user)
        let group = try hub.bots.createGroup(.init(name: "House", botIDs: [bot.id]), for: user)
        for chat in [bot.conversationID, group.id] {
            let reply = try hub.repository.sendAgentMessage(agentID: bot.id, conversationID: chat, body: "Tea?")
            let url = hub.repository.conversationDirectory(id: chat).appendingPathComponent("messages.json")
            let backup = try Data(contentsOf: url)
            func react(_ emoji: String) throws {
                _ = try hub.repository.setReaction(conversationID: chat, messageID: reply.id, author: .user, emoji: emoji, present: true)
            }
            func listed() throws -> LinkReactionCursor? {
                if chat == group.id { return try hub.bots.groups(for: user).first?.reactionCursor }
                return try hub.bots.bots(for: user).first?.reactionCursor
            }
            for count in 1...3 {
                try backup.write(to: url, options: .atomic)
                try react("👍")
                try react("✅")
                hub.bots.checkForChanges()
                let before = try XCTUnwrap(listed())
                XCTAssertEqual(before.sequence, 2)
                var bots = 0, groups = 0
                hub.bots.onChange = { who, event in
                    XCTAssertEqual(who, user.id)
                    switch event {
                    case .botsChanged: bots += 1
                    case .groupsChanged: groups += 1
                    default: break
                    }
                }
                try backup.write(to: url, options: .atomic)
                for emoji in ["🎉", "🙌", "😀"].prefix(count) { try react(emoji) }
                let reads = hub.repository.transcriptReads.all
                XCTAssertEqual(try listed(), before)
                await hub.bots.checkForChangesInBackground()
                let after = try XCTUnwrap(listed())
                XCTAssertEqual(after.sequence, count)
                XCTAssertNotEqual(after.changeID, before.changeID)
                await hub.bots.checkForChangesInBackground()
                XCTAssertEqual(hub.repository.transcriptReads.all - reads, 1)
                try react("🍵")
                hub.bots.checkForChanges()
                XCTAssertEqual(try listed()?.sequence, count + 1)
                XCTAssertEqual(bots, chat == group.id ? 0 : 1)
                XCTAssertEqual(groups, chat == group.id ? 1 : 0)
                hub.bots.onChange = nil
            }
        }
    }

    func testReactionCatchUpAfterRestoringAndDivergingAtTheSameNumber() async throws {
        let f = try await fixture()
        _ = try await host(f)
        let listed = try await bots(of: f.gracesPhone)
        let chat = try XCTUnwrap(listed.first?.conversationID)
        let first = UUID(), second = UUID()
        for id in [first, second] {
            _ = try await f.gracesPhone.request(.send(LinkOutgoingMessage(conversationID: chat, id: id, body: "Tea?")))
        }
        let url = f.hub.repository.conversationDirectory(id: chat).appendingPathComponent("messages.json")
        let backup = try Data(contentsOf: url)
        let part = ReactionPart(text: "Tea?")
        func react(_ id: UUID, _ emoji: String, _ present: Bool) async throws {
            _ = try await f.gracesPhone.request(.react(.init(conversationID: chat, messageID: id, emoji: emoji,
                                                              present: present, part: part)))
        }
        func page(_ after: LinkReactionCursor?) async throws -> LinkReactionPage {
            let response = try await f.gracesPhone.request(.reactionSync(.init(conversationID: chat, after: after)))
            guard case .reactionPage(let page) = response else { throw LinkError("Expected a reaction page.") }
            return page
        }

        let initial = try await page(nil)
        XCTAssertEqual(initial.cursor, .init(sequence: 0, changeID: nil))
        try await react(first, "👍", true)
        try await react(second, "👍", true)
        let old = try await page(initial.cursor)
        XCTAssertFalse(old.reset)
        XCTAssertEqual(old.items.map(\.messageID), [first, second])
        XCTAssertEqual(old.cursor.sequence, 2)
        let after = try await bots(of: f.gracesPhone)
        XCTAssertEqual(after.first?.reactionCursor, old.cursor)
        let unchanged = try await page(old.cursor)
        XCTAssertTrue(unchanged.items.isEmpty)
        XCTAssertFalse(unchanged.reset)

        try backup.write(to: url, options: .atomic)
        let lower = try await page(old.cursor)
        XCTAssertTrue(lower.reset)
        XCTAssertTrue(lower.items.isEmpty)
        try await react(first, "🎉", true)
        try await react(first, "✅", true)
        let fork = try await page(old.cursor)
        XCTAssertTrue(fork.reset)
        XCTAssertEqual(fork.cursor.sequence, old.cursor.sequence)
        XCTAssertNotEqual(fork.cursor.changeID, old.cursor.changeID)
        XCTAssertEqual(fork.items.map(\.messageID), [first])
        XCTAssertEqual(fork.items.first?.reactions.map(\.part), [part, part])
        try await react(first, "🎉", false)
        let higher = try await page(old.cursor)
        XCTAssertTrue(higher.reset)
        XCTAssertEqual(higher.items.first?.reactions.map(\.emoji), ["✅"])
        try await react(first, "✅", false)
        let removal = try await page(fork.cursor)
        XCTAssertFalse(removal.reset)
        XCTAssertEqual(removal.items, [.init(messageID: first, reactions: [])])
        do {
            _ = try await f.mac.request(.reactionSync(.init(conversationID: chat, after: nil)))
            XCTFail("The bot host could read another person's catch-up page")
        } catch is LinkError {}
    }

    func testReactionPagesBoundBytesAndCountAndSplitOneMessage() async throws {
        let f = try await fixture()
        _ = try await host(f)
        let listed = try await bots(of: f.gracesPhone)
        let chat = try XCTUnwrap(listed.first?.conversationID)
        let text = String(repeating: "a", count: 500)
        var batch = (0..<258).map { _ in ChatMessage(conversationID: chat, author: .user, body: text, delivery: .delivered) }
        func badge(_ part: ReactionPart?) -> MessageReaction {
            .init(id: UUID(), author: .agent(UUID()), emoji: "👍", createdAt: Date(), part: part)
        }
        for i in batch.indices { batch[i].reactions = [badge(nil)] }
        batch[0].reactions = (0..<1000).map { _ in badge(ReactionPart(text: text)) }
        try f.hub.repository.append(contentsOf: batch)
        var token: String?, ids: [UUID] = [], firstCount = 0, pages = 0
        repeat {
            let response = try await f.gracesPhone.request(.reactionSync(.init(conversationID: chat, after: nil, continuation: token)))
            XCTAssertLessThanOrEqual(LinkProtocol.encode(response).count, 512 * 1024)
            guard case .reactionPage(let page) = response else { return XCTFail("Missing reaction page") }
            XCTAssertLessThanOrEqual(page.items.count, 256)
            for item in page.items {
                if ids.last != item.messageID { ids.append(item.messageID) }
                if item.messageID == batch[0].id { firstCount += item.reactions.count }
            }
            token = page.continuation
            pages += 1
        } while token != nil && pages < 8
        XCTAssertNil(token)
        XCTAssertEqual(ids, batch.map(\.id))
        XCTAssertEqual(firstCount, 1000)
        XCTAssertGreaterThanOrEqual(pages, 3)
    }

    func testAHostedBotsReactionsKeepRepeatedTextAndFilesSeparate() async throws {
        let f = try await fixture()
        let bot = try await host(f)
        let conversation = try await bots(of: f.gracesPhone).first?.conversationID
        let id = try XCTUnwrap(conversation)
        let file = LinkAttachment(id: UUID(), filename: "cat.txt", mediaType: "text/plain", byteCount: 3)
        _ = try await f.gracesPhone.request(.upload(conversationID: id, attachment: file, offset: 0, data: Data("cat".utf8)))
        let message = UUID()
        _ = try await f.gracesPhone.request(.send(LinkOutgoingMessage(conversationID: id, id: message, body: "Ready?\n\nReady?",
                                                                      attachmentIDs: [file.id])))
        let second = ReactionPart(text: "Ready?", occurrence: 2)
        let image = ReactionPart(attachmentID: file.id)
        let targets: [ReactionPart?] = [nil, .init(text: "Ready?"), second, image]
        for part in targets {
            let reaction = LinkReactionChange(conversationID: id, messageID: message, emoji: "👍", present: true, part: part)
            _ = try await f.mac.request(.host(.react(reaction)))
        }
        let reaction = LinkReactionChange(conversationID: id, messageID: message, emoji: "👍", present: false, part: second)
        _ = try await f.mac.request(.host(.react(reaction)))
        let seen = try await messages(in: id, of: f.gracesPhone)
        XCTAssertEqual(seen.first?.reactions, targets.filter { $0 != second }.map { LinkReaction(author: .bot(bot), emoji: "👍", part: $0) })
        for part in [ReactionPart(text: "Ready?", occurrence: 3), .init(attachmentID: UUID())] {
            let invalid = LinkReactionChange(conversationID: id, messageID: message, emoji: "👍", present: true, part: part)
            do {
                _ = try await f.gracesPhone.request(.react(invalid))
                XCTFail("Accepted a reaction outside this message")
            } catch let error as LinkError {
                XCTAssertEqual(error.message, WorkspaceError.invalidReactionPart.localizedDescription)
            }
        }
    }

    /// A chat effect the bot sends from the Mac waits on the Hub for Grace to see her conversation.
    func testAChatEffectFromTheMacWaitsForThePerson() async throws {
        let f = try await fixture()
        _ = try await host(f)
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let events = try await f.gracesPhone.subscribe()
        _ = try await f.gracesPhone.request(.status)
        f.hub.bots.checkForChanges()
        let id = UUID()
        _ = try await f.mac.request(.host(.effect(conversationID: graces.conversationID, id: id, kind: "fireworks")))
        _ = try await f.mac.request(.host(.effect(conversationID: graces.conversationID, id: id, kind: "fireworks")))
        let conversation = graces.conversationID
        try await expect("that an effect waits", in: events) { if case .effectWaiting(conversation) = $0 { true } else { false } }
        let taken = try await f.gracesPhone.request(.takeEffect(conversationID: graces.conversationID))
        XCTAssertEqual(taken, .effect(LinkEffect(id: id, kind: "fireworks")))
        do {
            _ = try await f.mac.request(.host(.effect(conversationID: graces.conversationID, id: UUID(), kind: "shell")))
            XCTFail("Took an effect no app draws")
        } catch {}
    }

    /// Files travel both ways, and links too, except those that open live on the Mac.
    func testFilesAndLinksTravelBothWays() async throws {
        let f = try await fixture()
        _ = try await host(f)
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let photo = LinkAttachment(id: UUID(), filename: "cat.txt", mediaType: "text/plain", byteCount: 3)
        _ = try await f.gracesPhone.request(.upload(conversationID: graces.conversationID, attachment: photo, offset: 0, data: Data("cat".utf8)))
        _ = try await f.gracesPhone.request(.send(LinkOutgoingMessage(conversationID: graces.conversationID, id: UUID(), body: "Look",
                                                                      attachmentIDs: [photo.id])))
        let waiting = try await hostMessages(in: graces.conversationID, of: f.mac)
        XCTAssertEqual(waiting.first?.attachments.map(\.id), [photo.id])
        guard case .chunk(let data, let total) = try await f.mac.request(.host(.download(conversationID: graces.conversationID,
                                                                                            attachmentID: photo.id, offset: 0))) else {
            return XCTFail("not downloaded")
        }
        XCTAssertEqual(data, Data("cat".utf8))
        XCTAssertEqual(total, 3)

        let drawing = LinkAttachment(id: UUID(), filename: "dog.txt", mediaType: "text/plain", byteCount: 3)
        _ = try await f.mac.request(.host(.upload(conversationID: graces.conversationID, attachment: drawing, offset: 0, data: Data("dog".utf8))))
        let page = LinkAttachment(id: UUID(), filename: "Example", mediaType: "application/x-webloc", byteCount: 0,
                                  url: URL(string: "https://example.com/tea")!)
        _ = try await f.mac.request(.host(.reply(LinkHostedReply(conversationID: graces.conversationID, id: UUID(), body: "Here",
                                                                 attachmentIDs: [drawing.id], links: [page]))))
        let reply = try await messages(in: graces.conversationID, of: f.gracesPhone).last
        XCTAssertEqual(reply?.body, "Here")
        XCTAssertEqual(reply?.attachments.map(\.id), [drawing.id, page.id])
        XCTAssertEqual(reply?.attachments.last?.url, URL(string: "https://example.com/tea"))
        guard case .chunk(let got, _) = try await f.gracesPhone.request(.download(conversationID: graces.conversationID,
                                                                                  attachmentID: drawing.id, offset: 0)) else {
            return XCTFail("not downloaded")
        }
        XCTAssertEqual(got, Data("dog".utf8))

        let live = LinkAttachment(id: UUID(), filename: "Noodlet", mediaType: "application/x-webloc", byteCount: 0,
                                  url: CompanionLink.noodlet(UUID()).url)
        do {
            _ = try await f.mac.request(.host(.reply(LinkHostedReply(conversationID: graces.conversationID, id: UUID(), body: "Play",
                                                                     links: [live]))))
            XCTFail("Sent a link that opens live on the Mac")
        } catch {}
    }

    /// Unpairing the Mac that hosts a bot leaves the bot on the Hub, with the conversation someone it is shared with
    /// has with it, offline until a Mac of its owner's pairs again.
    func testAHostedBotStaysWhenItsMacIsUnpaired() async throws {
        let f = try await fixture()
        let id = try await host(f)
        let before = try f.hub.repository.loadConversations().map(\.id)
        let mac = try XCTUnwrap(f.hub.access.devices.first { $0.user == f.ada.id })
        f.hub.access.remove(mac)
        f.hub.bots.devicesChanged()
        XCTAssertTrue(try f.hub.repository.loadAgents().contains { $0.id == id })
        XCTAssertEqual(try f.hub.repository.loadConversations().map(\.id), before)
        let shared = try await bots(of: f.gracesPhone)
        XCTAssertEqual(shared.map(\.id), [id], "Grace still has it")
    }

    // MARK: Permission questions

    private actor RecordedPushes: HubPushPublisher {
        private(set) var published: [String] = []
        func publish(topic: String, conversation: UUID, unread: Int) { published.append("\(topic) \(conversation)") }
        func withdraw(topic: String, conversation: UUID) {}
    }

    /// Ada's Mac as it follows the Hub, answering what the Hub passes on as `carryOut` says.
    private func follow(_ mac: HubPairing, carryOut: @escaping @Sendable (LinkHostedDecision) async throws -> Void) async throws -> Task<Void, Error> {
        let events = try await mac.subscribe()
        let following = Task { for try await event in events { if case .hostedDecision(let decision) = event { try? await carryOut(decision) } } }
        addTeardownBlock { following.cancel() }
        _ = try await mac.request(.status)
        return following
    }

    private func members(of device: HubPairing) async throws -> [LinkHostedMember] {
        guard case .hostedMembers(let members) = try await device.request(.hostedMembers) else { throw LinkError("Unexpected Hub reply") }
        return members
    }

    private func problem(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return error.localizedDescription }
    }

    private let camera = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "Clouds wants the camera.", macOnly: false)

    /// A question a noodlet asks on Ada's Mac reaches her phone here and nobody else, and her answer there closes it.
    func testAQuestionReachesItsOwnerAloneAndIsAnsweredOnce() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac, camera = camera
        let system = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "macOS asks.", macOnly: true)
        let asked = [LinkHostedQuestion(botID: id, question: camera), LinkHostedQuestion(botID: id, question: system)]
        let early = await problem { _ = try await mac.request(.host(.questions(asked))) }
        XCTAssertNotNil(early, "A Mac that does not follow the Hub could not hear an answer")
        _ = try await follow(mac) { decision in
            XCTAssertEqual(decision.botID, id)
            XCTAssertEqual(decision.question, camera)
            XCTAssertTrue(decision.allow)
            _ = try await mac.request(.host(.claimDecision(id: decision.id)))
            do {
                _ = try await mac.request(.host(.claimDecision(id: decision.id)))
                XCTFail("Taken up twice")
            } catch {}
            _ = try await mac.request(.host(.decided(id: decision.id, outcome: .done)))
        }
        guard case .status(let status) = try await mac.request(.status) else { return XCTFail("no status") }
        XCTAssertEqual(status.takesHostedQuestions, true)
        // Its owner's group shows the bot, without its questions.
        guard case .group = try await phone.request(.createGroup(LinkGroupDraft(name: "Work", botIDs: [id]))) else { return XCTFail("no group") }
        _ = try await mac.request(.host(.questions(asked)))

        let shown = try await members(of: phone)
        XCTAssertEqual(shown.first?.permissionQuestions, [camera, system])
        XCTAssertEqual(f.hub.bots.pendingApprovalIDs(of: f.ada.id), [camera.id], "Only the Mac answers macOS")
        guard case .groups(let groups) = try await phone.request(.groups) else { return XCTFail("no groups") }
        XCTAssertEqual(groups.first?.hostedMembers?.count, 1)
        XCTAssertNil(groups.first?.hostedMembers?.first?.permissionQuestions)
        let graces = try await members(of: f.gracesPhone), gracesBots = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces, [])
        XCTAssertEqual(gracesBots.map(\.id), [id])
        XCTAssertNil(gracesBots.first?.permissionQuestions)
        XCTAssertEqual(f.hub.bots.pendingApprovalIDs(of: f.grace.id), [])

        let allow = LinkRequest.decideNoodletPermission(botID: id, questionID: camera.id, allow: true), gracesPhone = f.gracesPhone
        let guest = await problem { _ = try await gracesPhone.request(allow) }
        XCTAssertNotNil(guest)
        let macOnly = await problem { _ = try await phone.request(.decideNoodletPermission(botID: id, questionID: system.id, allow: true)) }
        XCTAssertNotNil(macOnly)
        f.hub.access.setOffers(.noodlets, false)
        let withoutPlan = await problem { _ = try await phone.request(allow) }, hidden = try await members(of: phone)
        XCTAssertNotNil(withoutPlan)
        XCTAssertNil(hidden.first?.permissionQuestions)
        f.hub.access.setOffers(.noodlets, true)

        let answer = try await phone.request(allow)
        XCTAssertEqual(answer, .done)
        let left = try await members(of: phone)
        XCTAssertEqual(left.first?.permissionQuestions, [system])
        let again = try await phone.request(allow)
        XCTAssertEqual(again, .alreadyAnswered)
    }

    /// Only the device that runs a bot says what it asks, and only that device takes up an answer.
    func testAnotherDeviceNeitherAsksNorTakesUpAnswers() async throws {
        let f = try await fixture()
        let id = try await host(f), other = try await f.hub.device("iPad", of: f.ada), mac = f.mac, camera = camera
        _ = try await follow(other) { _ in XCTFail("Only the Mac hears the answer") }
        _ = try await other.request(.host(.questions([LinkHostedQuestion(botID: id, question: camera)])))
        let forged = try await members(of: other)
        XCTAssertNil(forged.first?.permissionQuestions)

        _ = try await follow(mac) { decision in
            do {
                _ = try await other.request(.host(.claimDecision(id: decision.id)))
                XCTFail("Another device took up the answer")
            } catch {}
            _ = try await other.request(.host(.decided(id: decision.id, outcome: .failed("No"))))
            _ = try await mac.request(.host(.decided(id: decision.id, outcome: .done)))
            _ = try await mac.request(.host(.claimDecision(id: decision.id)))
            _ = try await mac.request(.host(.decided(id: decision.id, outcome: .failed("The noodlet changed. Ask the bot to open it again."))))
        }
        _ = try await mac.request(.host(.questions([LinkHostedQuestion(botID: id, question: camera)])))
        let changed = await problem { _ = try await other.request(.decideNoodletPermission(botID: id, questionID: camera.id, allow: true)) }
        XCTAssertEqual(changed, "The noodlet changed. Ask the bot to open it again.")
    }

    /// An answer the Mac does not take up in time fails, and can never be carried out after.
    func testAnAnswerIsNeverCarriedOutLate() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac
        f.hub.bots.hostedDecisionWait = .milliseconds(200)
        let (heard, hear) = AsyncStream<LinkHostedDecision>.makeStream()
        _ = try await follow(mac) { hear.yield($0) }
        _ = try await mac.request(.host(.questions([LinkHostedQuestion(botID: id, question: camera)])))
        let allow = LinkRequest.decideNoodletPermission(botID: id, questionID: camera.id, allow: true)
        let failed = await problem { _ = try await phone.request(allow) }
        XCTAssertEqual(failed, "Your Mac could not be reached, so nothing was answered. Try again when it is connected.")
        var late: LinkHostedDecision?
        for await decision in heard { late = decision; break }
        let claimed = await problem { _ = try await mac.request(.host(.claimDecision(id: late!.id))) }
        XCTAssertEqual(claimed, "This permission question is no longer open.")
        let still = try await members(of: phone)
        XCTAssertEqual(still.first?.permissionQuestions, [camera], "It is still open on the Mac")
    }

    /// Two phones answer at once, or the Mac was first: one answer counts, and the card goes everywhere.
    func testOnlyTheFirstAnswerCounts() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), pad = try await f.hub.device("iPad", of: f.ada)
        let mac = f.mac, taken = Taken()
        _ = try await follow(mac) { decision in
            if let ignored = await taken.ignored { return ignored() }
            _ = try await mac.request(.host(.claimDecision(id: decision.id)))
            _ = try await mac.request(.host(.decided(id: decision.id, outcome: await taken.first() ? .done : .alreadyAnswered)))
        }
        let asked = LinkRequest.host(.questions([LinkHostedQuestion(botID: id, question: camera)]))
        _ = try await mac.request(asked)
        let allow = LinkRequest.decideNoodletPermission(botID: id, questionID: camera.id, allow: true)
        let refuse = LinkRequest.decideNoodletPermission(botID: id, questionID: camera.id, allow: false)
        async let one = phone.request(allow)
        async let other = pad.request(refuse)
        let answers = try await [one, other]
        XCTAssertEqual(answers.filter { $0 == .done }.count, 1)
        XCTAssertEqual(answers.filter { $0 == .alreadyAnswered }.count, 1)

        // Answered on the Mac while a phone's answer is on its way: the phone hears at once.
        f.hub.bots.hostedDecisionWait = .seconds(60)
        let (heard, hear) = AsyncStream<Void>.makeStream()
        await taken.ignore { hear.yield() }
        _ = try await mac.request(asked)
        let waiting = Task { try await phone.request(allow) }
        for await _ in heard { break }
        _ = try await mac.request(.host(.questions([])))
        let overtaken = try await waiting.value
        XCTAssertEqual(overtaken, .alreadyAnswered)

        // Answered on the Mac: it lists no question any more, and the phone hears.
        _ = try await mac.request(asked)
        let events = try await phone.subscribe()
        _ = try await phone.request(.status)
        _ = try await mac.request(.host(.questions([])))
        try await expect("that the question closed", in: events) { if case .botsChanged = $0 { true } else { false } }
        let late = try await phone.request(allow), left = try await members(of: phone)
        XCTAssertEqual(late, .alreadyAnswered)
        XCTAssertNil(left.first?.permissionQuestions)
    }

    private actor Taken {
        private var done = false
        private(set) var ignored: (@Sendable () -> Void)?
        func first() -> Bool { defer { done = true }; return !done }
        /// From now on the Mac takes no answer up.
        func ignore(_ heard: @escaping @Sendable () -> Void) { ignored = heard }
    }

    /// The Mac goes away with an answer on its way: the answer fails at once and the question goes.
    func testAQuestionGoesWithItsMac() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac
        let (heard, hear) = AsyncStream<Void>.makeStream()
        let following = try await follow(mac) { _ in hear.yield() }
        _ = try await mac.request(.host(.questions([LinkHostedQuestion(botID: id, question: camera)])))
        let phoneEvents = try await phone.subscribe()
        _ = try await phone.request(.status)
        let answering = Task { [camera] in
            await self.problem { _ = try await phone.request(.decideNoodletPermission(botID: id, questionID: camera.id, allow: true)) }
        }
        for await _ in heard { break }
        following.cancel()
        try await expect("that the question went", in: phoneEvents) { if case .botsChanged = $0 { true } else { false } }
        let failed = await answering.value
        XCTAssertEqual(failed, "Your Mac could not be reached, so nothing was answered. Try again when it is connected.")
        let gone = try await members(of: phone)
        XCTAssertEqual(gone.map(\.available), [false])
        XCTAssertNil(gone.first?.permissionQuestions)
        XCTAssertEqual(f.hub.bots.pendingApprovalIDs(of: f.ada.id), [])
    }

    /// A sleeping phone is woken for a question once, and only one that can show it.
    func testOnlyAPhoneThatShowsQuestionsIsWoken() async throws {
        let pushes = RecordedPushes()
        let f = try await fixture(pushes: pushes)
        let id = try await host(f), mac = f.mac
        let old = try await f.hub.device("Old iPhone", of: f.ada), new = try await f.hub.device("iPhone", of: f.ada)
        _ = try await old.request(.pushTopic(LinkPushTopic(topic: "old")))
        _ = try await new.request(.pushTopic(LinkPushTopic(topic: "new", showsHostedQuestions: true)))
        _ = try await f.gracesPhone.request(.pushTopic(LinkPushTopic(topic: "grace", showsHostedQuestions: true)))
        _ = try await follow(mac) { _ in }
        let asked = LinkRequest.host(.questions([LinkHostedQuestion(botID: id, question: camera)]))
        _ = try await mac.request(asked)
        _ = try await mac.request(asked)
        for _ in 0..<100 where await pushes.published.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        let published = await pushes.published
        XCTAssertEqual(published, ["new \(camera.id)"])
    }

    // MARK: Held calls

    private func held(_ input: String = #"{"to":"bob@example.com"}"#, reason: String = "Bob asked for it") -> LinkApproval {
        LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Mail", tool: "send", toolDescription: "Sends a mail.", input: input,
                     reason: reason, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// Ada's Mac as it follows the Hub, taking up each decision the Hub passes on and answering as `outcome` says.
    private func decideCalls(_ mac: HubPairing, _ outcome: @escaping @Sendable (LinkHostedApprovalDecision) async throws -> LinkDecisionOutcome?) async throws
        -> Task<Void, Error> {
        let events = try await mac.subscribe()
        let following = Task {
            for try await event in events {
                guard case .hostedApprovalDecision(let decision) = event, let outcome = try await outcome(decision) else { continue }
                if outcome == .done { _ = try await mac.request(.host(.claimDecision(id: decision.id))) }
                _ = try await mac.request(.host(.decided(id: decision.id, outcome: outcome)))
            }
        }
        addTeardownBlock { following.cancel() }
        _ = try await mac.request(.status)
        return following
    }

    /// What passes is the call exactly as it will run. One too long to read elsewhere is not sent at all, not even cut short.
    func testOnlyACallShortEnoughToReadIsPassedOn() throws {
        let bot = UUID(), call = held()
        let passed = LinkHostedApproval(botID: bot, call)
        XCTAssertEqual(passed.id, call.id)
        XCTAssertEqual(passed.approval?.input, call.input)
        XCTAssertEqual(passed.approval?.reason, call.reason)
        XCTAssertEqual(passed.approval?.conversationID, bot, "The Mac's own conversations are not named")
        let fits = String(repeating: "x", count: LinkHostedApproval.longest - 4)
        XCTAssertNotNil(LinkHostedApproval(botID: bot, held(fits, reason: "Four")).approval)
        let long = LinkHostedApproval(botID: bot, held(fits, reason: "Five."))
        XCTAssertNil(long.approval)
        let sent = String(decoding: try LinkProtocol.encode(LinkRequest.host(.approvals([long]))), as: UTF8.self)
        for secret in ["xxx", "Five", "Mail", "send", "Sends"] { XCTAssertFalse(sent.contains(secret), secret) }
        var wordy = held()
        wordy.toolDescription = String(repeating: "d", count: 5_000)
        XCTAssertEqual(LinkHostedApproval(botID: bot, wordy).approval?.toolDescription.count, 501)
    }

    /// However many calls wait, what the Mac tells the Hub stays one message: the 50 oldest whole, the rest only counted, and the
    /// next moves up once one is decided.
    func testOnlyTheOldestCallsArePassedOnAtOnce() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac
        _ = try await decideCalls(mac) { _ in .done }
        var held = (0..<60).map { place in
            var call = self.held(String(repeating: "x", count: 3_900))
            call.createdAt += TimeInterval(place)
            return (bot: id, approval: call)
        }
        let oldest = held.map(\.approval.id)
        _ = try await mac.request(.host(.approvals(LinkHostedApproval.list(held.shuffled()))))
        let shown = try await members(of: phone)
        XCTAssertEqual(shown.first?.approvals?.map(\.id), Array(oldest.prefix(50)))
        XCTAssertEqual(shown.first?.approvalsOnDevice, 10)
        let later = await problem { _ = try await phone.request(.decideApproval(LinkApprovalDecision(botID: id, approvalID: oldest[50], approve: true))) }
        XCTAssertNotNil(later)
        _ = try await phone.request(.decideApproval(LinkApprovalDecision(botID: id, approvalID: oldest[0], approve: true)))
        held.removeFirst()
        _ = try await mac.request(.host(.approvals(LinkHostedApproval.list(held))))
        let next = try await members(of: phone)
        XCTAssertEqual(next.first?.approvals?.map(\.id), Array(oldest[1...50]))
        XCTAssertEqual(next.first?.approvalsOnDevice, 9)

        // Each of these characters takes 25 bytes, and quotes are written as two.
        for character in ["👨‍👩‍👧‍👦", "\""] {
            let heavy = (0..<60).map { _ in (bot: id, approval: self.held(String(repeating: character, count: 3_900))) }
            let list = LinkRequest.host(.approvals(LinkHostedApproval.list(heavy)))
            XCTAssertLessThan(try LinkProtocol.encode(list).count, LinkLimits.request)
            _ = try await mac.request(list)
            let fits = try await members(of: phone), whole = fits.first?.approvals?.count ?? 0
            XCTAssertGreaterThan(whole, 0)
            XCTAssertEqual(whole + (fits.first?.approvalsOnDevice ?? 0), 60)
        }
    }

    /// A call a bot holds on Ada's Mac reaches her phone here and nobody else, nothing of it is written down, and her answer
    /// there closes it. Only one at a time: no answer here lets later calls run.
    func testAHeldCallReachesItsOwnerAloneAndIsDecidedOnce() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac
        let call = LinkHostedApproval(botID: id, held()), long = LinkHostedApproval(botID: id, held(String(repeating: "x", count: 9_000)))
        _ = try await decideCalls(mac) { decision in
            XCTAssertEqual(decision.botID, id)
            XCTAssertEqual(decision.approval, call.approval)
            XCTAssertTrue(decision.approve)
            return .done
        }
        guard case .status(let status) = try await mac.request(.status) else { return XCTFail("no status") }
        XCTAssertEqual(status.takesHostedApprovals, true)
        guard case .group = try await phone.request(.createGroup(LinkGroupDraft(name: "Work", botIDs: [id]))) else { return XCTFail("no group") }
        _ = try await mac.request(.host(.approvals([call, long])))

        let shown = try await members(of: phone)
        XCTAssertEqual(shown.first?.approvals, [call.approval!])
        XCTAssertEqual(shown.first?.approvalsOnDevice, 1, "One more waits on the Mac")
        XCTAssertEqual(f.hub.bots.pendingApprovalIDs(of: f.ada.id), [call.id])
        guard case .groups(let groups) = try await phone.request(.groups) else { return XCTFail("no groups") }
        XCTAssertNil(groups.first?.hostedMembers?.first?.approvals)
        let gracesPhone = f.gracesPhone, graces = try await members(of: gracesPhone), gracesBots = try await bots(of: gracesPhone)
        XCTAssertEqual(graces, [])
        XCTAssertEqual(gracesBots.first?.approvals, [])
        XCTAssertEqual(f.hub.bots.pendingApprovalIDs(of: f.grace.id), [])
        let files = try XCTUnwrap(FileManager.default.enumerator(at: f.hub.root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        XCTAssertFalse(files.contains { (try? Data(contentsOf: $0))?.range(of: Data("bob@example.com".utf8)) != nil }, "Kept in memory only")

        let approve = LinkRequest.decideApproval(LinkApprovalDecision(botID: id, approvalID: call.id, approve: true))
        let guest = await problem { _ = try await gracesPhone.request(approve) }
        XCTAssertNotNil(guest)
        let tooLong = await problem { _ = try await phone.request(.decideApproval(LinkApprovalDecision(botID: id, approvalID: long.id, approve: true))) }
        XCTAssertEqual(tooLong, "This call can’t be shown here. Decide it on your Mac.")
        let many = await problem { _ = try await phone.request(.allowApprovals(LinkApprovalAllowance(botID: id, approvalID: call.id, seconds: 900))) }
        XCTAssertEqual(many, "This bot runs on your Mac. From here, approve its calls one at a time.")

        let answer = try await phone.request(approve)
        XCTAssertEqual(answer, .done)
        let left = try await members(of: phone), again = try await phone.request(approve)
        XCTAssertNil(left.first?.approvals)
        XCTAssertEqual(left.first?.approvalsOnDevice, 1)
        XCTAssertEqual(again, .alreadyAnswered)
    }

    /// Two devices decide at once, or the Mac was first, or its owner turned the switch off: one answer counts at most, and the
    /// call goes everywhere. Another device of Ada's can neither list a call for the Mac's bot nor take a decision up.
    func testOnlyTheFirstDecisionOnACallCounts() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), pad = try await f.hub.device("iPad", of: f.ada)
        let mac = f.mac, taken = Taken(), call = LinkHostedApproval(botID: id, held())
        _ = try await decideCalls(pad) { _ in XCTFail("Only the Mac hears a decision"); return nil }
        _ = try await pad.request(.host(.approvals([call])))
        let forged = try await members(of: pad)
        XCTAssertNil(forged.first?.approvals)
        _ = try await decideCalls(mac) { decision in
            do {
                _ = try await pad.request(.host(.claimDecision(id: decision.id)))
                XCTFail("Another device took it up")
            } catch {}
            if let ignored = await taken.ignored { ignored(); return nil }
            return await taken.first() ? .done : .alreadyAnswered
        }
        let list = LinkRequest.host(.approvals([call]))
        func decide(_ approve: Bool) -> LinkRequest { .decideApproval(LinkApprovalDecision(botID: id, approvalID: call.id, approve: approve)) }
        _ = try await mac.request(list)
        async let one = phone.request(decide(true))
        async let other = pad.request(decide(false))
        let answers = try await [one, other]
        XCTAssertEqual(answers.filter { $0 == .done }.count, 1)
        XCTAssertEqual(answers.filter { $0 == .alreadyAnswered }.count, 1)

        // Decided on the Mac, or no longer passed on, while the phone's answer is on its way.
        f.hub.bots.hostedDecisionWait = .seconds(60)
        let (heard, hear) = AsyncStream<Void>.makeStream()
        await taken.ignore { hear.yield() }
        _ = try await mac.request(list)
        let waiting = Task { try await phone.request(decide(true)) }
        for await _ in heard { break }
        _ = try await mac.request(.host(.approvals([])))
        let overtaken = try await waiting.value, gone = try await members(of: phone), late = try await phone.request(decide(true))
        XCTAssertEqual(overtaken, .alreadyAnswered)
        XCTAssertNil(gone.first?.approvals)
        XCTAssertEqual(late, .alreadyAnswered)
    }

    /// The same call ID with another input is another call: an answer to what the phone showed never runs it.
    func testADecisionIsForTheCallAsItWasShown() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac
        f.hub.bots.hostedDecisionWait = .seconds(60)
        var changed = held()
        let shown = LinkHostedApproval(botID: id, changed)
        changed.input = #"{"to":"everyone@example.com"}"#
        let (heard, hear) = AsyncStream<LinkHostedApprovalDecision>.makeStream()
        _ = try await decideCalls(mac) { hear.yield($0); return nil }
        _ = try await mac.request(.host(.approvals([shown])))
        let answering = Task { try await phone.request(.decideApproval(LinkApprovalDecision(botID: id, approvalID: shown.id, approve: true))) }
        var passed: LinkHostedApprovalDecision?
        for await decision in heard { passed = decision; break }
        _ = try await mac.request(.host(.approvals([LinkHostedApproval(botID: id, changed)])))
        let answer = try await answering.value
        XCTAssertEqual(answer, .alreadyAnswered)
        let claimed = await problem { _ = try await mac.request(.host(.claimDecision(id: passed!.id))) }
        XCTAssertNotNil(claimed)
    }

    /// The Mac goes away with a decision on its way, or takes none up in time: it fails, and never runs later. Nothing is kept.
    func testAHeldCallGoesWithItsMac() async throws {
        let f = try await fixture()
        let id = try await host(f), phone = try await f.hub.device("iPhone", of: f.ada), mac = f.mac, call = LinkHostedApproval(botID: id, held())
        let approve = LinkRequest.decideApproval(LinkApprovalDecision(botID: id, approvalID: call.id, approve: true))
        let away = "Your Mac could not be reached, so nothing was answered. Try again when it is connected."
        let (heard, hear) = AsyncStream<LinkHostedApprovalDecision>.makeStream()
        var decisions = heard.makeAsyncIterator()
        let following = try await decideCalls(mac) { hear.yield($0); return nil }
        _ = try await mac.request(.host(.approvals([call])))

        f.hub.bots.hostedDecisionWait = .milliseconds(200)
        let slow = await problem { _ = try await phone.request(approve) }
        XCTAssertEqual(slow, away)
        let late = await decisions.next(), claimed = await problem { _ = try await mac.request(.host(.claimDecision(id: late!.id))) }
        XCTAssertNotNil(claimed)
        let still = try await members(of: phone)
        XCTAssertEqual(still.first?.approvals, [call.approval!], "It waits on the Mac as before")

        f.hub.bots.hostedDecisionWait = .seconds(60)
        let events = try await phone.subscribe()
        _ = try await phone.request(.status)
        let answering = Task { await self.problem { _ = try await phone.request(approve) } }
        _ = await decisions.next()
        following.cancel()
        try await expect("that the call went", in: events) { if case .botsChanged = $0 { true } else { false } }
        let failed = await answering.value, gone = try await members(of: phone)
        XCTAssertEqual(failed, away)
        XCTAssertNil(gone.first?.approvals)
        XCTAssertEqual(f.hub.bots.pendingApprovalIDs(of: f.ada.id), [])
        let off = await problem { _ = try await phone.request(approve) }
        XCTAssertEqual(off, away)
    }

    /// A sleeping phone is woken for a held call once, and only one that can show it.
    func testOnlyAPhoneThatShowsHeldCallsIsWoken() async throws {
        let pushes = RecordedPushes()
        let f = try await fixture(pushes: pushes)
        let id = try await host(f), mac = f.mac, call = LinkHostedApproval(botID: id, held())
        let old = try await f.hub.device("Old iPhone", of: f.ada), new = try await f.hub.device("iPhone", of: f.ada)
        _ = try await old.request(.pushTopic(LinkPushTopic(topic: "old", showsHostedQuestions: true)))
        _ = try await new.request(.pushTopic(LinkPushTopic(topic: "new", showsHostedQuestions: true, showsHostedApprovals: true)))
        _ = try await decideCalls(mac) { _ in nil }
        _ = try await mac.request(.host(.approvals([call, LinkHostedApproval(botID: id, held(String(repeating: "x", count: 9_000)))])))
        for _ in 0..<100 where await pushes.published.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        let published = await pushes.published
        XCTAssertEqual(published, ["new \(call.id)"])
    }
}
