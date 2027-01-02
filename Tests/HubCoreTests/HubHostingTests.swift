// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import HubMac
@testable import NoodleCore
import NoodleHubClient
import XCTest

/// A bot that runs on this Mac, shared through a Hub with people who talk to it there, against a
/// real Hub over QUIC on this Mac.
@MainActor final class HubHostingTests: XCTestCase {
    private struct Fixture {
        let hub: Hub
        let link: HubLinkService
        let mac: HubPairing
        let local: WorkspaceRepository
        let folder: URL
        let alfred: AgentRecord
        let grace: HubUser
        let gracesPhone: HubPairing
        @MainActor func hosting() -> HubHosting { HubHosting(pairing: mac, repository: local, directory: folder) }
    }

    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-hosting-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil)
        try hub.repository.prepare()
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let ada = try hub.access.addUser(named: "Ada")
        let folder = root.appendingPathComponent("Noodle/Hubs/one")
        let mac = HubPairing(directory: folder, deviceName: "Mac")
        await mac.join(try link.invite(ada).url().absoluteString)
        XCTAssertNil(mac.error)
        let local = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        try local.prepare()
        let alfred = try local.createAgent(named: "Alfred", harnessIdentifier: "codex", publicDescription: "A butler.").agent
        let grace = try hub.access.addUser(named: "Grace")
        let phone = HubPairing(directory: root.appendingPathComponent("Grace"), deviceName: "Grace")
        await phone.join(try link.invite(grace).url().absoluteString)
        XCTAssertNil(phone.error)
        return Fixture(hub: hub, link: link, mac: mac, local: local, folder: folder, alfred: alfred, grace: grace, gracesPhone: phone)
    }

    private func bots(of device: HubPairing) async throws -> [LinkBot] {
        guard case .bots(let bots) = try await device.request(.bots) else { throw XCTSkip("unexpected answer") }
        return bots
    }

    private func messages(in conversation: UUID, of device: HubPairing) async throws -> [LinkMessage] {
        guard case .messages(let page) = try await device.request(.messagePage(LinkMessagePage(conversationID: conversation, after: 0))) else {
            throw XCTSkip("unexpected answer")
        }
        return page.messages
    }

    private func send(_ body: String, to conversation: UUID, from device: HubPairing, attachments: [UUID] = []) async throws -> UUID {
        let id = UUID()
        _ = try await device.request(.send(LinkOutgoingMessage(conversationID: conversation, id: id, body: body, attachmentIDs: attachments)))
        return id
    }

    /// Grace's conversation with the bot, as this Mac keeps it.
    private func guestConversation(_ f: Fixture) throws -> BotConversation {
        try XCTUnwrap(f.local.loadConversations().first { $0.guest != nil && $0.participantIDs == [f.alfred.id] })
    }

    /// Grace talks with the bot on this Mac through the Hub: it hears her by name, its reply reaches her, and
    /// her message shows taken once the bot has read it.
    func testPeopleTalkWithABotOnThisMacThroughTheHub() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        var woken: [[UUID]] = []
        hosting.onMessages = { woken.append($0) }
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        XCTAssertNil(hosting.error)
        XCTAssertEqual(hosting.sharedWith(agent: f.alfred.id), [f.grace.id])
        XCTAssertEqual(hosting.hostedAgentIDs, [f.alfred.id])

        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        XCTAssertEqual(graces.id, f.alfred.id)
        XCTAssertEqual(graces.draft.name, "Alfred")
        XCTAssertEqual(graces.draft.publicDescription, "A butler.")
        let local = try guestConversation(f)
        XCTAssertEqual(local.id, graces.conversationID)
        XCTAssertEqual(local.guest?.name, "Grace")

        _ = try await send("Hello", to: graces.conversationID, from: f.gracesPhone)
        await hosting.sync()
        XCTAssertEqual(try f.local.loadMessages(conversationID: local.id).map(\.body), ["Hello"])
        XCTAssertEqual(woken, [[f.alfred.id]])
        let read = try f.local.latestMessages(for: f.alfred.id)
        XCTAssertEqual(read.map { "\($0.message.body): \($0.sender.handle.rawValue) \($0.sender.displayName)" }, ["Hello: guest Grace"])

        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: local.id, body: "Good evening, Grace.")
        await hosting.step()
        await hosting.sync()
        let seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.map(\.body), ["Hello", "Good evening, Grace."], "Each message is on the Hub once")
        XCTAssertEqual(seen.first?.delivered, true)
        XCTAssertEqual(seen.last?.author, .bot(f.alfred.id))
        XCTAssertEqual(try f.local.loadMessages(conversationID: local.id).count, 2, "Nothing comes back doubled")
        XCTAssertEqual(woken.count, 1)
    }

    /// The Mac a bot runs on gives it its face; the Hub it is shared through gives it none and shows that one.
    func testABotSharedFromThisMacShowsTheFaceItGotHere() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        f.hub.bots.chooseFaces = { names, _ in names.map { _ in Data("hub".utf8) } }
        await f.hub.bots.giveFaces()?.value
        XCTAssertNil(try f.hub.repository.loadAgents().first { $0.id == f.alfred.id }?.avatarImageData)

        let given = await f.local.giveFaces(where: { _ in true }, choosing: { names, _ in names.map { _ in Data("mac".utf8) } })
        XCTAssertEqual(given.map(\.id), [f.alfred.id])
        await hosting.step()
        XCTAssertNil(hosting.error)
        let graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces.first?.draft.avatarImageDigest, LinkPicture.digest(Data("mac".utf8)))
    }

    /// Messages that arrive while this Mac is away, or after Noodle quit, are picked up once, and
    /// what the bot already said is not sent again.
    func testWhatArrivedMeanwhileIsPickedUpOnce() async throws {
        let f = try await fixture()
        let first = f.hosting()
        try await first.share(f.alfred, with: [f.grace.id])
        await first.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        _ = try await send("Hello", to: graces.conversationID, from: f.gracesPhone)
        await first.sync()
        let local = try guestConversation(f)
        _ = try f.local.latestMessages(for: f.alfred.id)
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: local.id, body: "Hello, Grace.")
        await first.step()

        _ = try await send("Are you there?", to: graces.conversationID, from: f.gracesPhone)
        _ = try await send("Tea, please.", to: graces.conversationID, from: f.gracesPhone)
        let relaunched = f.hosting()
        await relaunched.sync()
        await relaunched.sync()
        XCTAssertNil(relaunched.error)
        XCTAssertEqual(try f.local.loadMessages(conversationID: local.id).map(\.body),
                       ["Hello", "Hello, Grace.", "Are you there?", "Tea, please."])
        let seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.map(\.body), ["Hello", "Hello, Grace.", "Are you there?", "Tea, please."])
    }

    /// The bot's reactions reach Grace, taken back too, and hers reach the bot, which is woken for them;
    /// those made while this Mac was away are picked up when it is back.
    func testReactionsTravelBothWays() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        var woken = 0
        hosting.onMessages = { _ in woken += 1 }
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let hello = try await send("Hello", to: graces.conversationID, from: f.gracesPhone)
        await hosting.sync()
        _ = try f.local.setReaction(conversationID: graces.conversationID, messageID: hello, author: .agent(f.alfred.id),
                                    emoji: "👍", present: true)
        await hosting.step()
        var seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.first?.reactions, [LinkReaction(author: .bot(f.alfred.id), emoji: "👍")])
        _ = try f.local.setReaction(conversationID: graces.conversationID, messageID: hello, author: .agent(f.alfred.id),
                                    emoji: "👍", present: false)
        await hosting.step()
        seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.first?.reactions, [])

        let reply = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: graces.conversationID, body: "Good evening.")
        await hosting.step()
        woken = 0
        _ = try await f.gracesPhone.request(.react(LinkReactionChange(conversationID: graces.conversationID, messageID: reply.id,
                                                                      emoji: "❤️", present: true)))
        // As after a while away: picked up when this Mac follows the Hub again.
        let relaunched = f.hosting()
        relaunched.onMessages = { _ in woken += 1 }
        await relaunched.sync()
        let local = try XCTUnwrap(f.local.loadMessages(conversationID: graces.conversationID).first { $0.id == reply.id })
        XCTAssertEqual(local.reactions?.map(\.emoji), ["❤️"])
        XCTAssertEqual(local.reactions?.map(\.author), [.user])
        XCTAssertEqual(woken, 1, "The bot is woken for it")
        let delivered = try f.local.latestMessages(for: f.alfred.id)
        XCTAssertTrue(delivered.contains { $0.reactionChange?.emoji == "❤️" && $0.reactionChange?.sender.displayName == "Grace" })

        // Nothing comes back doubled, and the bot's own reaction is not sent again.
        await relaunched.sync()
        seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.first?.reactions, [])
        XCTAssertEqual(try f.local.loadMessages(conversationID: graces.conversationID).first { $0.id == reply.id }?.reactions?.count, 1)
    }

    func testTwoIdenticalReactionsReachTheHostedBotWithTheWordsTheyAnswered() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let id = try await bots(of: f.gracesPhone).first?.conversationID else { return XCTFail("not shared") }
        let reply = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: id, body: "Tea?\n\nCoffee?")
        await hosting.step()
        let tea = ReactionPart(text: "Tea?"), coffee = ReactionPart(text: "Coffee?")
        for part in [tea, coffee] {
            _ = try await f.gracesPhone.request(.react(LinkReactionChange(conversationID: id, messageID: reply.id,
                                                                          emoji: "👍", present: true, part: part)))
        }
        await hosting.sync()
        let changes = try f.local.latestMessages(for: f.alfred.id).compactMap(\.reactionChange)
        XCTAssertEqual(Set(changes.compactMap(\.part)), [tea, coffee])
        _ = try await f.gracesPhone.request(.react(LinkReactionChange(conversationID: id, messageID: reply.id,
                                                                      emoji: "👍", present: false, part: tea)))
        await hosting.sync()
        let local = try XCTUnwrap(f.local.loadMessages(conversationID: id).first { $0.id == reply.id })
        XCTAssertEqual(local.reactions?.compactMap(\.part), [coffee])
        let removal = try f.local.latestMessages(for: f.alfred.id).compactMap(\.reactionChange)
        XCTAssertEqual(removal.count, 1)
        XCTAssertEqual(removal.first?.part, tea)
        XCTAssertEqual(removal.first?.removed, true)
    }

    /// A step runs each second; with nothing new here or on the Hub it reads no transcript, also while a message waits for the bot.
    func testAStepWithNothingNewReadsNoTranscript() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        _ = try await send("Hello", to: graces.conversationID, from: f.gracesPhone)
        await hosting.sync()
        await hosting.step()
        let reads = f.local.transcriptReads.all
        for _ in 0..<3 { await hosting.step() }
        XCTAssertEqual(f.local.transcriptReads.all, reads)

        // What the bot does next still goes, and that it took the message.
        _ = try f.local.latestMessages(for: f.alfred.id)
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: graces.conversationID, body: "Good evening.")
        await hosting.step()
        let seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.map(\.body), ["Hello", "Good evening."])
        XCTAssertEqual(seen.first?.delivered, true)
    }

    /// Each read is the whole transcript, so a page of messages takes as many reads as one message, none on the main thread.
    func testAPageOfMessagesIsReadOnceOffTheMainThread() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        func readsSyncing(_ count: Int) async throws -> Int {
            for index in 0..<count { _ = try await send("Message \(index)", to: graces.conversationID, from: f.gracesPhone) }
            let all = f.local.transcriptReads.all, main = f.local.transcriptReads.onMainThread
            await hosting.sync()
            XCTAssertEqual(f.local.transcriptReads.onMainThread, main)
            return f.local.transcriptReads.all - all
        }
        _ = try await readsSyncing(1)
        let one = try await readsSyncing(1)
        let many = try await readsSyncing(12)
        XCTAssertLessThanOrEqual(many, one)
        XCTAssertEqual(try f.local.loadMessages(conversationID: graces.conversationID).count, 14)
    }

    /// A chat effect the bot sends in Grace's conversation here waits on the Hub until she sees it, once.
    func testChatEffectsGoToTheHubToWaitForThePerson() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let sent = try f.local.sendEffect(agentID: f.alfred.id, conversationID: graces.conversationID, kind: "confetti")
        await hosting.step()
        XCTAssertNil(hosting.error)
        let relaunched = f.hosting()
        await relaunched.sync()
        let taken = try await f.gracesPhone.request(.takeEffect(conversationID: graces.conversationID))
        XCTAssertEqual(taken, .effect(LinkEffect(id: sent.id, kind: "confetti")))
        let again = try await f.gracesPhone.request(.takeEffect(conversationID: graces.conversationID))
        XCTAssertEqual(again, .effect(nil), "Sent once, and played once")
    }

    /// Files travel both ways; links to web pages go along, and those that open live on this Mac stay here.
    func testFilesAndLinksTravelBothWays() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let note = LinkAttachment(id: UUID(), filename: "Note.txt", mediaType: "text/plain", byteCount: 3)
        _ = try await f.gracesPhone.request(.upload(conversationID: graces.conversationID, attachment: note, offset: 0, data: Data("cat".utf8)))
        _ = try await send("Look", to: graces.conversationID, from: f.gracesPhone, attachments: [note.id])
        await hosting.sync()
        let local = try guestConversation(f)
        let received = try XCTUnwrap(f.local.loadAttachments(conversationID: local.id).first { $0.id == note.id })
        XCTAssertEqual(try Data(contentsOf: f.local.attachmentFileURL(received)), Data("cat".utf8))
        XCTAssertEqual(try f.local.loadMessages(conversationID: local.id).first?.attachmentIDs, [note.id])

        let drawing = try f.local.importAttachment(data: Data("dog".utf8), originalFilename: "Dog.txt", into: local.id, mediaType: "text/plain")
        let page = try f.local.importLinkAttachment(URL(string: "https://example.com/tea")!, into: local.id)
        let live = try f.local.importLinkAttachment(CompanionLink.computer(UUID(), terminal: nil, view: nil).url, into: local.id,
                                                    card: LinkCard(title: "Build box"))
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: local.id, body: "Here",
                                         attachmentIDs: [drawing.id, page.id, live.id])
        await hosting.step()
        XCTAssertNil(hosting.error)
        let reply = try await messages(in: graces.conversationID, of: f.gracesPhone).last
        // What opens live stays here, and the reply says so.
        XCTAssertEqual(reply?.body, "Here\n\nBuild box opens only on Ada's Mac.")
        XCTAssertEqual(reply?.attachments.map(\.id), [drawing.id, page.id])
        XCTAssertEqual(reply?.attachments.last?.url, URL(string: "https://example.com/tea"))
        guard case .chunk(let data, _) = try await f.gracesPhone.request(.download(conversationID: graces.conversationID,
                                                                                   attachmentID: drawing.id, offset: 0)) else {
            return XCTFail("not downloaded")
        }
        XCTAssertEqual(data, Data("dog".utf8))
    }

    /// A comment on a file keeps what it refers to, from the person to the bot here and back.
    func testCommentsOnFilesTravelBothWays() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        let menu = LinkAttachment(id: UUID(), filename: "Menu.txt", mediaType: "text/plain", byteCount: 3)
        let comment = LinkAnnotation(version: 2, sourceAttachmentID: menu.id, sourceFilename: "Menu.txt", quote: "tea", comment: "Make it two")
        let note = LinkAttachment(id: UUID(), filename: "Annotation — Menu.txt", mediaType: "text/plain", byteCount: 4, annotation: comment)
        for (file, data) in [(menu, Data("tea".utf8)), (note, Data("note".utf8))] {
            _ = try await f.gracesPhone.request(.upload(conversationID: graces.conversationID, attachment: file, offset: 0, data: data))
        }
        _ = try await send("Look", to: graces.conversationID, from: f.gracesPhone, attachments: [menu.id, note.id])
        await hosting.sync()
        let local = try guestConversation(f)
        let files = try f.local.loadAttachments(conversationID: local.id)
        let received = try XCTUnwrap(files.first { $0.id == note.id }?.annotation)
        XCTAssertEqual(received.comment, "Make it two")
        XCTAssertEqual(received.quote, "tea")
        XCTAssertEqual(received.sourceAttachmentID, menu.id)

        let answer = AttachmentAnnotation(source: try XCTUnwrap(files.first { $0.id == menu.id }), quote: "tea", comment: "Two it is")
        let reply = try f.local.importAttachment(data: Data(answer.textRepresentation.utf8), originalFilename: "Annotation — Menu.txt",
                                                 into: local.id, mediaType: "text/plain", annotation: answer)
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: local.id, body: "Done", attachmentIDs: [reply.id])
        await hosting.step()
        XCTAssertNil(hosting.error)
        let last = try await messages(in: graces.conversationID, of: f.gracesPhone).last
        XCTAssertEqual(last?.attachments.first?.annotation,
                       LinkAnnotation(version: 2, sourceAttachmentID: menu.id, sourceFilename: "Menu.txt", quote: "tea", comment: "Two it is"))
    }

    /// Grace sees what the bot is doing while this Mac is connected.
    func testPeopleSeeWhatTheBotIsDoing() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        var phase = AgentRuntimePhase.ready
        hosting.phase = { _ in phase }
        try await hosting.share(f.alfred, with: [f.grace.id])
        let following = try await f.mac.subscribe()
        let task = Task { for try await _ in following {} }
        defer { task.cancel() }
        await hosting.sync()
        var graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces.first?.phase, .ready)
        phase = .working
        await hosting.step()
        graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces.first?.phase, .working)
    }

    /// Who it is shared with, its name and whether it is archived follow this Mac; nobody keeps
    /// it once it is shared with nobody, or deleted here.
    func testTheBotOnTheHubFollowsThisMac() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        let bea = try f.hub.access.addUser(named: "Bea")
        try await hosting.share(f.alfred, with: [f.grace.id, bea.id])
        await hosting.sync()
        XCTAssertEqual(Set(try f.local.loadConversations().compactMap(\.guest?.id)), [f.grace.id, bea.id])
        try await hosting.share(f.alfred, with: [bea.id])
        await hosting.sync()
        XCTAssertEqual(try f.local.loadConversations().compactMap(\.guest?.id), [bea.id])
        XCTAssertEqual(hosting.sharedWith(agent: f.alfred.id), [bea.id])
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()

        XCTAssertEqual(hosting.sharedNames(agent: f.alfred.id), ["Grace"])

        // Grace's new name reaches the bot, and the names offered here.
        try f.hub.access.rename(f.grace, to: "Grace Hopper")
        await hosting.sync()
        XCTAssertEqual(try guestConversation(f).guest?.name, "Grace Hopper")
        XCTAssertEqual(hosting.sharedNames(agent: f.alfred.id), ["Grace Hopper"])

        _ = try f.local.updateAgent(f.alfred, displayName: "Jeeves", harnessIdentifier: "codex", modelIdentifier: nil,
                                    reasoningEffort: nil, publicDescription: "A valet.", avatarSymbolName: nil,
                                    avatarColorIndex: nil, avatarImageData: nil)
        await hosting.step()
        var graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces.first?.draft.name, "Jeeves")
        XCTAssertEqual(graces.first?.draft.publicDescription, "A valet.")

        _ = try f.local.setAgentArchived(true, agentID: f.alfred.id)
        await hosting.step()
        graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces, [])
        _ = try f.local.setAgentArchived(false, agentID: f.alfred.id)
        await hosting.step()
        graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces.count, 1)

        try await hosting.share(f.alfred, with: [])
        graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces, [])
        XCTAssertTrue(try f.local.loadConversations().allSatisfy { $0.guest == nil })
        XCTAssertEqual(hosting.hostedAgentIDs, [])

        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        let agent = try XCTUnwrap(f.local.loadAgents().first)
        try f.local.deleteAgent(agent)
        await hosting.step()
        graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(graces, [])
        XCTAssertFalse(try f.hub.repository.loadAgents().contains { $0.id == f.alfred.id })
        XCTAssertEqual(hosting.hostedAgentIDs, [])
    }

    /// A reply the bot wrote as it was archived waits, without failing, until the bot is back.
    func testRepliesOfAnArchivedBotWaitUntilItIsBack() async throws {
        let f = try await fixture()
        let hosting = f.hosting()
        try await hosting.share(f.alfred, with: [f.grace.id])
        await hosting.sync()
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: graces.conversationID, body: "One moment.")
        _ = try f.local.setAgentArchived(true, agentID: f.alfred.id)
        await hosting.step()
        XCTAssertNil(hosting.error)
        _ = try f.local.setAgentArchived(false, agentID: f.alfred.id)
        await hosting.step()
        XCTAssertNil(hosting.error)
        let seen = try await messages(in: graces.conversationID, of: f.gracesPhone)
        XCTAssertEqual(seen.map(\.body), ["One moment."])
    }

    /// While Noodle follows the Hub, Grace's message reaches the bot, the bot shows online, and its reply goes back, by themselves.
    func testWhileFollowingTheHubMessagesAndRepliesFlowByThemselves() async throws {
        let f = try await fixture()
        let mirror = HubMirror(pairing: f.mac, repository: f.local, directory: f.folder)
        mirror.hosting.phase = { _ in .ready }
        var woken: [UUID] = []
        mirror.hosting.onMessages = { woken += $0 }
        try await mirror.hosting.share(f.alfred, with: [f.grace.id])
        let following = Task { await mirror.run() }
        defer { following.cancel() }
        func until(_ what: String, _ done: () async throws -> Bool) async throws {
            for _ in 0..<100 { if try await done() { return }; try await Task.sleep(for: .milliseconds(100)) }
            XCTFail("Never \(what)")
        }
        guard let graces = try await bots(of: f.gracesPhone).first else { return XCTFail("not shared") }
        try await until("online") { try await self.bots(of: f.gracesPhone).first?.phase == .ready }

        _ = try await send("Hello", to: graces.conversationID, from: f.gracesPhone)
        try await until("woke the bot") { woken == [f.alfred.id] }
        _ = try f.local.latestMessages(for: f.alfred.id)
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: graces.conversationID, body: "Hello, Grace.")
        try await until("replied") {
            try await self.messages(in: graces.conversationID, of: f.gracesPhone).map(\.body) == ["Hello", "Hello, Grace."]
        }
        try await until("showed it taken") { try await self.messages(in: graces.conversationID, of: f.gracesPhone).first?.delivered == true }

        // Her reaction reaches the bot as it is made, and wakes it.
        let thread = try await messages(in: graces.conversationID, of: f.gracesPhone)
        let reply = try XCTUnwrap(thread.last)
        woken = []
        _ = try await f.gracesPhone.request(.react(LinkReactionChange(conversationID: graces.conversationID, messageID: reply.id,
                                                                      emoji: "❤️", present: true)))
        try await until("passed on her reaction") {
            try f.local.loadMessages(conversationID: graces.conversationID).first { $0.id == reply.id }?.reactions?.map(\.emoji) == ["❤️"]
        }
        XCTAssertEqual(woken, [f.alfred.id])

        following.cancel()
        try await until("offline") { try await self.bots(of: f.gracesPhone).first?.phase == .offline }
    }

    /// A second Hub, Studio, that this Mac joined too, with Bea on it.
    private struct SecondHub {
        let hub: Hub
        let link: HubLinkService
        let mac: HubPairing
        let folder: URL
        let bea: HubUser
        let beasPhone: HubPairing
    }

    private func secondHub(_ f: Fixture) async throws -> SecondHub {
        let root = f.folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let other = Hub(root: root.appendingPathComponent("Other"), messenger: nil)
        try other.repository.prepare()
        let link = HubLinkService(hubName: "Studio", directory: root.appendingPathComponent("Other/Link"),
                                  access: other.access, profiles: other.harnessProfiles, bots: other.bots, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] })
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let folder = root.appendingPathComponent("Noodle/Hubs/two")
        let mac = HubPairing(directory: folder, deviceName: "Mac")
        await mac.join(try link.invite(other.access.addUser(named: "Ada")).url().absoluteString)
        let bea = try other.access.addUser(named: "Bea")
        let beasPhone = HubPairing(directory: root.appendingPathComponent("Bea"), deviceName: "Bea")
        await beasPhone.join(try link.invite(bea).url().absoluteString)
        XCTAssertNil(beasPhone.error)
        return SecondHub(hub: other, link: link, mac: mac, folder: folder, bea: bea, beasPhone: beasPhone)
    }

    /// One bot is shared through every Hub this Mac joined, with people on each, who each reach it
    /// through their own Hub; stopping on one leaves the others.
    func testOneBotIsSharedThroughSeveralHubs() async throws {
        let f = try await fixture()
        let studio = try await secondHub(f)
        let bea = studio.bea, beasPhone = studio.beasPhone
        let one = f.hosting(), two = HubHosting(pairing: studio.mac, repository: f.local, directory: studio.folder)
        try await one.share(f.alfred, with: [f.grace.id])
        try await two.share(f.alfred, with: [bea.id])
        await one.sync()
        await two.sync()
        guard let graces = try await bots(of: f.gracesPhone).first, let beas = try await bots(of: beasPhone).first else {
            return XCTFail("not shared")
        }
        _ = try await send("From Grace", to: graces.conversationID, from: f.gracesPhone)
        _ = try await send("From Bea", to: beas.conversationID, from: beasPhone)
        await one.sync()
        await two.sync()
        let read = try f.local.latestMessages(for: f.alfred.id)
        XCTAssertEqual(Set(read.map { "\($0.message.body): \($0.sender.displayName)" }), ["From Grace: Grace", "From Bea: Bea"])

        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: graces.conversationID, body: "Hello, Grace.")
        _ = try f.local.sendAgentMessage(agentID: f.alfred.id, conversationID: beas.conversationID, body: "Hello, Bea.")
        await one.step()
        await two.step()
        let toGrace = try await messages(in: graces.conversationID, of: f.gracesPhone)
        let toBea = try await messages(in: beas.conversationID, of: beasPhone)
        XCTAssertEqual(toGrace.map(\.body), ["From Grace", "Hello, Grace."])
        XCTAssertEqual(toBea.map(\.body), ["From Bea", "Hello, Bea."])

        try await one.share(f.alfred, with: [])
        await two.step()
        let gracesAfter = try await bots(of: f.gracesPhone)
        let beasAfter = try await bots(of: beasPhone)
        XCTAssertEqual(gracesAfter, [])
        XCTAssertEqual(beasAfter.map(\.id), [f.alfred.id])
        XCTAssertEqual(try f.local.loadConversations().compactMap(\.guest?.name), ["Bea"])
        XCTAssertNil(two.error)
    }

    /// What the owner's phone is shown of a bot's sharing on a Hub the Mac joined: the Hub, everyone on it, and whom it is shared with.
    func testAHubDescribesABotsSharingForTheOwnersPhone() async throws {
        let f = try await fixture()
        let mirror = HubMirror(pairing: f.mac, repository: f.local, directory: f.folder)
        let before = try await mirror.sharing(of: f.alfred.id)
        XCTAssertEqual(before.name, "Mac mini")
        XCTAssertEqual(before.id, f.mac.hub?.key.x963.base64EncodedString())
        XCTAssertEqual(before.people.map(\.name), ["Grace"])
        XCTAssertEqual(before.sharedWith, [])
        try await mirror.hosting.share(f.alfred, with: [f.grace.id])
        let after = try await mirror.sharing(of: f.alfred.id)
        XCTAssertEqual(after.sharedWith, [f.grace.id])
    }

    /// What the owner's phone asks the Mac reaches every Hub the Mac joined, each by its own ID: listed
    /// together, and a change goes to that Hub alone.
    func testThePhonesSharingReachesTheRightHub() async throws {
        let f = try await fixture()
        let studio = try await secondHub(f)
        let hubs = [HubMirror(pairing: f.mac, repository: f.local, directory: f.folder),
                    HubMirror(pairing: studio.mac, repository: f.local, directory: studio.folder)]
        let listed = await hubs.sharing(of: f.alfred.id)
        XCTAssertEqual(listed.map(\.name), ["Mac mini", "Studio"], "In the order the Mac lists its Hubs")
        XCTAssertEqual(listed.map { $0.people.map(\.name) }, [["Grace"], ["Bea"]])
        XCTAssertEqual(listed.map(\.id), hubs.map(\.sharingID))

        try await hubs.share(f.alfred, onHub: hubs[1].sharingID, with: [studio.bea.id])
        let beas = try await bots(of: studio.beasPhone)
        let graces = try await bots(of: f.gracesPhone)
        XCTAssertEqual(beas.map(\.id), [f.alfred.id])
        XCTAssertEqual(graces, [], "The other Hub is left alone")
        let after = await hubs.sharing(of: f.alfred.id)
        XCTAssertEqual(after.map(\.sharedWith), [[], [studio.bea.id]])
        do {
            try await hubs.share(f.alfred, onHub: "not one of them", with: [studio.bea.id])
            XCTFail("Shared on a Hub this Mac did not join")
        } catch {}
    }

    func testAHubOutOfReachStaysListedWithoutBlockingOtherHubs() async throws {
        let f = try await fixture()
        let studio = try await secondHub(f)
        let hubs = [HubMirror(pairing: f.mac, repository: f.local, directory: f.folder),
                    HubMirror(pairing: studio.mac, repository: f.local, directory: studio.folder)]
        studio.link.stop()
        let asked = ContinuousClock.now
        let listed = await hubs.sharing(of: f.alfred.id)
        XCTAssertEqual(listed.map(\.name), ["Mac mini", "Studio"])
        XCTAssertEqual(listed.map(\.unavailable), [nil, true])
        // Generous for CI: a Hub that does not answer holds the list only briefly, not until its connection gives up.
        XCTAssertLessThan(ContinuousClock.now - asked, .seconds(10))

        _ = try await hubs[0].sharing(of: f.alfred.id)
        f.link.stop()
        let known = await hubs.sharing(of: f.alfred.id)
        XCTAssertEqual(known.map(\.name), ["Mac mini", "Studio"])
        XCTAssertNil(known.first?.unavailable)
        XCTAssertEqual(known.first?.people.map(\.name), ["Grace"])
    }

    /// People are fetched once and kept: asked again they come at once, and once they are a while old,
    /// still at once while newer ones are fetched for next time.
    func testPeopleAreKeptAndRefreshedInTheBackground() async throws {
        let f = try await fixture()
        let mirror = HubMirror(pairing: f.mac, repository: f.local, directory: f.folder)
        var now = Date(timeIntervalSince1970: 1_000_000)
        mirror.now = { now }
        let first = try await mirror.sharing(of: f.alfred.id)
        XCTAssertEqual(first.people.map(\.name), ["Grace"])
        _ = try f.hub.access.addUser(named: "Bea")
        let kept = try await mirror.sharing(of: f.alfred.id)
        XCTAssertEqual(kept.people.map(\.name), ["Grace"], "Kept, not fetched again")

        now += HubMirror.peopleKeptFor + 1
        let stale = try await mirror.sharing(of: f.alfred.id)
        XCTAssertEqual(stale.people.map(\.name), ["Grace"], "What is kept comes at once")
        for _ in 0..<100 {
            if try await mirror.sharing(of: f.alfred.id).people.count == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let fresh = try await mirror.sharing(of: f.alfred.id)
        XCTAssertEqual(Set(fresh.people.map(\.name)), ["Grace", "Bea"], "Fetched again for next time")
    }

    /// The Mac's copy of its Hub never takes a bot it hosts for one of the Hub's own.
    func testAHostedBotIsNotCopiedAsAHubBot() async throws {
        let f = try await fixture()
        let mirror = HubMirror(pairing: f.mac, repository: f.local, directory: f.folder)
        try await mirror.hosting.share(f.alfred, with: [f.grace.id])
        await mirror.sync()
        await mirror.hosting.sync()
        XCTAssertEqual(mirror.localAgentIDs, [])
        XCTAssertEqual(try f.local.loadAgents().map(\.id), [f.alfred.id])
    }

    /// A question one of this Mac's bots asks reaches its owner's phone through the Hub, and the answer there is carried
    /// out here once, while the question is open.
    func testTheOwnerAnswersAQuestionFromThisMacOnAPhone() async throws {
        let f = try await fixture()
        let ada = try XCTUnwrap(f.hub.access.users.first { $0.name == "Ada" })
        let phone = HubPairing(directory: f.folder.appendingPathComponent("Phone"), deviceName: "Phone")
        await phone.join(try f.link.invite(ada).url().absoluteString)
        let hosting = f.hosting(), camera = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "Camera", macOnly: false)
        var open = [LinkHostedQuestion(botID: f.alfred.id, question: camera), LinkHostedQuestion(botID: UUID(), question: camera)]
        var carriedOut: [Bool] = []
        hosting.questions = { open }
        hosting.answerQuestion = { decision in carriedOut.append(decision.allow); open = [] }
        try await hosting.share(f.alfred, with: [f.grace.id])
        let events = try await f.mac.subscribe()
        let following = Task { for try await event in events { if case .hostedDecision(let decision) = event { await hosting.decide(decision) } } }
        addTeardownBlock { following.cancel() }
        guard case .status = try await f.mac.request(.status) else { return XCTFail("no status") }
        hosting.isConnected = true
        try hosting.setPassesQuestions(true)
        await hosting.step()
        XCTAssertNil(hosting.error)
        guard case .hostedMembers(let members) = try await phone.request(.hostedMembers) else { return XCTFail("no members") }
        XCTAssertEqual(members.map(\.permissionQuestions), [[camera]], "Only of bots kept on the Hub")
        let allow = LinkRequest.decideNoodletPermission(botID: f.alfred.id, questionID: camera.id, allow: true)
        let answer = try await phone.request(allow)
        XCTAssertEqual(answer, .done)
        let again = try await phone.request(allow)
        XCTAssertEqual(again, .alreadyAnswered)
        XCTAssertEqual(carriedOut, [true])

        // What the person saw must be what is still asked, and in time.
        open = [LinkHostedQuestion(botID: f.alfred.id, question: camera)]
        let other = LinkNoodletPermission(id: camera.id, title: "Clouds", text: "Microphone", macOnly: false)
        await hosting.decide(LinkHostedDecision(botID: f.alfred.id, question: other, allow: true, secondsLeft: 15))
        await hosting.decide(LinkHostedDecision(botID: f.alfred.id, question: camera, allow: true, secondsLeft: 0))
        XCTAssertEqual(carriedOut, [true])

        // Turned off, it takes back what the Hub shows.
        await hosting.step()
        try hosting.setPassesQuestions(false)
        await hosting.step()
        guard case .hostedMembers(let after) = try await phone.request(.hostedMembers) else { return XCTFail("no members") }
        XCTAssertEqual(after.map(\.permissionQuestions), [nil])
    }

    /// Whoever runs a Hub could answer for the owner, so until they allow it on this Mac the Hub hears of no question, and
    /// an answer it sends anyway changes nothing.
    func testAHubAnswersNoQuestionUntilTheUserAllowsIt() async throws {
        let f = try await fixture(), hosting = f.hosting()
        let camera = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "Camera", macOnly: false)
        var carriedOut = 0
        hosting.questions = { [LinkHostedQuestion(botID: f.alfred.id, question: camera)] }
        hosting.answerQuestion = { _ in carriedOut += 1 }
        try await hosting.share(f.alfred, with: [f.grace.id])
        let events = try await f.mac.subscribe()
        let following = Task { for try await _ in events {} }
        addTeardownBlock { following.cancel() }
        guard case .status = try await f.mac.request(.status) else { return XCTFail("no status") }
        hosting.isConnected = true
        XCTAssertFalse(hosting.passesQuestions)
        await hosting.step()
        guard case .hostedMembers(let members) = try await f.mac.request(.hostedMembers) else { return XCTFail("no members") }
        XCTAssertEqual(members.map(\.permissionQuestions), [nil])
        await hosting.decide(LinkHostedDecision(botID: f.alfred.id, question: camera, allow: true, secondsLeft: 15))
        XCTAssertEqual(carriedOut, 0)

        // Kept for this Hub alone.
        try hosting.setPassesQuestions(true)
        XCTAssertTrue(f.hosting().passesQuestions)
        let kept = f.folder.appendingPathComponent("answers-questions.json")
        try JSONEncoder().encode(LinkIdentity().publicKey).write(to: kept)
        XCTAssertFalse(f.hosting().passesQuestions, "Turned on for another Hub")
    }

    private func held(_ input: String = #"{"to":"bob@example.com"}"#) -> LinkApproval {
        LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: "Mail", tool: "send", input: input, reason: "Bob asked",
                     createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// A call one of this Mac's bots holds reaches its owner's phone through the Hub, and the decision there is taken here once,
    /// for the very call the phone showed. A call too long to read there is not sent.
    func testTheOwnerDecidesACallFromThisMacOnAPhone() async throws {
        let f = try await fixture()
        let ada = try XCTUnwrap(f.hub.access.users.first { $0.name == "Ada" })
        let phone = HubPairing(directory: f.folder.appendingPathComponent("Phone"), deviceName: "Phone")
        await phone.join(try f.link.invite(ada).url().absoluteString)
        let hosting = f.hosting(), call = held(), long = held(String(repeating: "x", count: 5_000))
        var open = [(bot: f.alfred.id, approval: call), (bot: f.alfred.id, approval: long), (bot: UUID(), approval: held())]
        var decided: [Bool] = []
        hosting.approvals = { open }
        hosting.answerApproval = { decision in decided.append(decision.approve); open = [] }
        try await hosting.share(f.alfred, with: [f.grace.id])
        let events = try await f.mac.subscribe()
        let following = Task { for try await event in events { if case .hostedApprovalDecision(let decision) = event { await hosting.decide(decision) } } }
        addTeardownBlock { following.cancel() }
        guard case .status = try await f.mac.request(.status) else { return XCTFail("no status") }
        hosting.isConnected = true
        try hosting.setPassesApprovals(true)
        await hosting.step()
        XCTAssertNil(hosting.error)
        guard case .hostedMembers(let members) = try await phone.request(.hostedMembers) else { return XCTFail("no members") }
        XCTAssertEqual(members.map { $0.approvals?.map(\.input) }, [[call.input]], "Only of bots kept on the Hub")
        XCTAssertEqual(members.map(\.approvalsOnDevice), [1])
        let approve = LinkRequest.decideApproval(LinkApprovalDecision(botID: f.alfred.id, approvalID: call.id, approve: true))
        let answer = try await phone.request(approve), again = try await phone.request(approve)
        XCTAssertEqual(answer, .done)
        XCTAssertEqual(again, .alreadyAnswered)
        XCTAssertEqual(decided, [true])

        // The same call with another input, one in time no longer, and one that never waited here.
        open = [(bot: f.alfred.id, approval: call)]
        let shown = try XCTUnwrap(LinkHostedApproval(botID: f.alfred.id, call).approval)
        var other = shown
        other.input = "{}"
        await hosting.decide(LinkHostedApprovalDecision(botID: f.alfred.id, approval: other, approve: true, secondsLeft: 15))
        await hosting.decide(LinkHostedApprovalDecision(botID: f.alfred.id, approval: shown, approve: true, secondsLeft: 0))
        await hosting.decide(LinkHostedApprovalDecision(botID: UUID(), approval: shown, approve: true, secondsLeft: 15))
        XCTAssertEqual(decided, [true])

        // Turned off, it takes back what the Hub shows.
        await hosting.step()
        try hosting.setPassesApprovals(false)
        await hosting.step()
        guard case .hostedMembers(let after) = try await phone.request(.hostedMembers) else { return XCTFail("no members") }
        XCTAssertEqual(after.map(\.approvals), [nil])
        XCTAssertEqual(after.map(\.approvalsOnDevice), [nil])
    }

    /// Calls and questions each have their own switch, off at first and kept for this Hub alone. While calls do not pass, the
    /// Hub hears of none, and a decision it sends anyway changes nothing.
    func testAHubDecidesNoCallUntilTheUserAllowsIt() async throws {
        let f = try await fixture(), hosting = f.hosting(), call = held()
        var decided = 0
        hosting.approvals = { [(bot: f.alfred.id, approval: call)] }
        hosting.answerApproval = { _ in decided += 1 }
        try await hosting.share(f.alfred, with: [f.grace.id])
        let events = try await f.mac.subscribe()
        let following = Task { for try await _ in events {} }
        addTeardownBlock { following.cancel() }
        guard case .status = try await f.mac.request(.status) else { return XCTFail("no status") }
        hosting.isConnected = true
        try hosting.setPassesQuestions(true)
        XCTAssertFalse(hosting.passesApprovals, "Questions alone")
        await hosting.step()
        guard case .hostedMembers(let members) = try await f.mac.request(.hostedMembers) else { return XCTFail("no members") }
        XCTAssertEqual(members.map(\.approvals), [nil])
        let shown = try XCTUnwrap(LinkHostedApproval(botID: f.alfred.id, call).approval)
        await hosting.decide(LinkHostedApprovalDecision(botID: f.alfred.id, approval: shown, approve: true, secondsLeft: 15))
        XCTAssertEqual(decided, 0)

        try hosting.setPassesApprovals(true)
        try hosting.setPassesQuestions(false)
        XCTAssertTrue(f.hosting().passesApprovals)
        XCTAssertFalse(f.hosting().passesQuestions)
        try JSONEncoder().encode(LinkIdentity().publicKey).write(to: f.folder.appendingPathComponent("answers-approvals.json"))
        XCTAssertFalse(f.hosting().passesApprovals, "Turned on for another Hub")
    }
}
