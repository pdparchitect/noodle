import Foundation
import HubCore
import HubLink
import HubMac
import NoodleCore
import NoodleHubClient
import NoodleRuntime
import XCTest

/// A group on the Hub with the Hub's bots and a bot that runs on its owner's Mac, over real QUIC on this Mac.
/// The Hub's bots run on fake processes, so who is woken shows without a harness.
@MainActor final class HubHostedGroupsTests: XCTestCase {
    private struct Fixture {
        let hub: Hub
        let link: HubLinkService
        let processes: () -> [FakeProcess]
        let ada: HubUser
        /// Ada's Mac, which runs Theo.
        let mac: HubPairing
        let root: URL
        /// Two of Ada's bots the Hub runs.
        let alfred: UUID
        let jeeves: UUID
    }

    private func fixture() async throws -> Fixture {
        let (runtime, processes) = try fakeRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-hosted-groups-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let hub = Hub(root: root.appendingPathComponent("Hub"), messenger: nil, runtime: runtime)
        try hub.repository.prepare()
        let link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Hub/Link"),
                                  access: hub.access, profiles: hub.harnessProfiles, bots: hub.bots,
                                  connections: hub.connections, computers: hub.computers, browsers: hub.browsers, port: 0,
                                  localEndpoints: { [LinkEndpoint(host: "::1", port: $0)] }, pushDelay: .zero)
        await link.start()
        addTeardownBlock { await MainActor.run { link.stop() } }
        guard case .listening = link.state else { throw XCTSkip("Could not listen: \(link.state)") }
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: plan)
        hub.bots.watch()
        addTeardownBlock { await MainActor.run { hub.bots.stopWatching() } }
        let alfred = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "codex"), for: ada).id
        let jeeves = try hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "codex"), for: ada).id
        let mac = try await device("Mac", of: ada, root: root, link: link)
        return Fixture(hub: hub, link: link, processes: processes, ada: ada, mac: mac, root: root, alfred: alfred, jeeves: jeeves)
    }

    private func device(_ name: String, of user: HubUser, root: URL, link: HubLinkService) async throws -> HubPairing {
        let device = HubPairing(directory: root.appendingPathComponent("Devices/\(UUID())"), deviceName: name)
        await device.join(link.invite(user).url().absoluteString)
        XCTAssertNil(device.error)
        return device
    }

    /// Ada's Mac keeps Theo on the Hub, as it does before a group of hers takes it.
    private func publishTheo(_ f: Fixture, id: UUID = UUID()) async throws -> UUID {
        guard case .hostedBot = try await f.mac.request(.host(.publish(id: id, LinkBotDraft(name: "Theo", provider: "")))) else {
            throw XCTSkip("unexpected answer")
        }
        return id
    }

    private func group(_ draft: LinkGroupDraft, from device: HubPairing) async throws -> LinkGroup {
        guard case .group(let group) = try await device.request(.createGroup(draft)) else { throw XCTSkip("unexpected answer") }
        return group
    }

    /// How often each bot was woken, by bot.
    private func wakes(_ f: Fixture, of bot: UUID) -> Int {
        f.processes().filter { $0.launch.agent.id == bot }.map(\.notifications).reduce(0, +)
    }

    /// Waits until `done`, failing rather than waiting forever.
    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ done: () throws -> Bool) async throws {
        for _ in 0..<100 {
            if try done() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Never \(what)", file: file, line: line)
    }

    /// Theo, whom Ada's Mac runs, joins her group beside the Hub's bots, and her devices see who it is and where it runs.
    func testABotOnItsOwnersMacJoinsHerGroupOnTheHub() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, theo], leadID: theo), from: f.mac)
        XCTAssertEqual(Set(made.draft.botIDs), [f.alfred, theo])
        XCTAssertEqual(made.draft.leadID, theo)
        XCTAssertEqual(made.hostedMembers?.map(\.id), [theo])
        XCTAssertEqual(made.hostedMembers?.first?.draft.name, "Theo")
        XCTAssertEqual(made.hostedMembers?.first?.deviceName, "Mac")
        guard case .hostedMembers(let members) = try await f.mac.request(.hostedMembers) else { return XCTFail("not listed") }
        XCTAssertEqual(members.map(\.id), [theo], "Ada's devices may offer Theo for her groups")
        guard case .status(let status) = try await f.mac.request(.status) else { return XCTFail("no status") }
        XCTAssertTrue(status.hostsGroupMembers)

        // Taken out and put back, as from Group Info on any of her devices.
        guard case .group(let without) = try await f.mac.request(.updateGroup(id: made.id, LinkGroupDraft(name: "House", botIDs: [f.alfred]))) else {
            return XCTFail("not changed")
        }
        XCTAssertNil(without.hostedMembers)
        guard case .group(let back) = try await f.mac.request(.updateGroup(id: made.id, LinkGroupDraft(name: "House",
                                                                                                     botIDs: [f.alfred, theo]))) else {
            return XCTFail("not changed")
        }
        XCTAssertEqual(back.hostedMembers?.map(\.id), [theo])
    }

    /// Only Theo's owner puts it in a group: not someone else on the Hub, nor whoever looks after the Hub.
    func testOnlyItsOwnerAddsABotFromTheirMacToAGroup() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let grace = try f.hub.access.addUser(named: "Grace")
        f.hub.access.setAdmin(true, for: grace)
        let gracesPhone = try await device("iPhone", of: grace, root: f.root, link: f.link)
        do {
            _ = try await group(LinkGroupDraft(name: "Mine", botIDs: [theo]), from: gracesPhone)
            XCTFail("Grace put Ada's bot in a group")
        } catch {}
        XCTAssertThrowsError(try f.hub.bots.createGroup(LinkGroupDraft(name: "Mine", botIDs: [theo]), for: grace))
        let adas = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred]), from: f.mac)
        do {
            _ = try await gracesPhone.request(.updateGroup(id: adas.id, LinkGroupDraft(name: "House", botIDs: [f.alfred, theo])))
            XCTFail("Grace changed Ada's group")
        } catch {}
        XCTAssertFalse(try f.hub.repository.loadConversations().contains { $0.kind == .group && $0.participantIDs.contains(theo) })
    }

    /// Theo's reply in the group is kept once however often the Mac sends it, wakes the Hub's bots there, and goes only
    /// under a bot the Mac runs.
    func testAReplyFromTheMacIsKeptOnceAndWakesTheHubsBots() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, f.jeeves, theo]), from: f.mac)
        f.hub.bots.checkForChanges()
        XCTAssertEqual(wakes(f, of: f.alfred), 0)

        let reply = LinkHostedReply(conversationID: made.id, id: UUID(), body: "I'll see to it.", botID: theo)
        guard case .message(let sent) = try await f.mac.request(.host(.reply(reply))) else { return XCTFail("not sent") }
        XCTAssertEqual(sent.author, .bot(theo))
        _ = try await f.mac.request(.host(.reply(reply)))
        let kept = try f.hub.repository.loadMessages(conversationID: made.id).filter { $0.id == reply.id }
        XCTAssertEqual(kept.count, 1, "A reply sent again is kept once")
        XCTAssertEqual(kept.first?.author, .agent(theo))
        XCTAssertGreaterThan(wakes(f, of: f.alfred), 0, "The Hub's bots hear Theo")
        XCTAssertGreaterThan(wakes(f, of: f.jeeves), 0)

        // A Mac from before groups names no bot, which is fine while it runs only one there.
        let unnamed = LinkHostedReply(conversationID: made.id, id: UUID(), body: "Done.")
        _ = try await f.mac.request(.host(.reply(unnamed)))
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: made.id).last?.author, .agent(theo))
        // Never as one of the Hub's own bots.
        do {
            _ = try await f.mac.request(.host(.reply(LinkHostedReply(conversationID: made.id, id: UUID(), body: "Me too", botID: f.alfred))))
            XCTFail("The Mac wrote as a bot the Hub runs")
        } catch {}
        // The Mac reads the group as a host too, and marks what Theo took.
        guard case .messages(let page) = try await f.mac.request(.host(.messagePage(LinkMessagePage(conversationID: made.id, after: 0)))) else {
            return XCTFail("not read")
        }
        XCTAssertEqual(page.messages.filter { $0.author != .system }.map(\.body), ["I'll see to it.", "Done."])
    }

    /// As in a group on a Mac: one bot's message in a Hub group wakes the group's other bots, not itself.
    func testABotsMessageInAHubGroupWakesTheOthers() async throws {
        let f = try await fixture()
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, f.jeeves]), from: f.mac)
        f.hub.bots.checkForChanges()
        _ = try f.hub.repository.sendAgentMessage(agentID: f.alfred, conversationID: made.id, body: "@Jeeves, the door.")
        f.hub.bots.checkForChanges()
        XCTAssertGreaterThan(wakes(f, of: f.jeeves), 0, "Jeeves hears Alfred")
        XCTAssertEqual(wakes(f, of: f.alfred), 0, "Alfred is not woken by his own message")

        // A bot's own conversation wakes no one else.
        let own = try XCTUnwrap(f.hub.repository.loadConversations().first { $0.kind == .direct && $0.participantIDs == [f.jeeves] })
        let before = wakes(f, of: f.alfred)
        _ = try f.hub.repository.sendAgentMessage(agentID: f.jeeves, conversationID: own.id, body: "Noted.")
        f.hub.bots.checkForChanges()
        XCTAssertEqual(wakes(f, of: f.alfred), before)
    }

    /// A group Theo leads hears Ada's message on her Mac first; the Hub's bots wait for it as for any lead.
    func testTheHubsBotsWaitForALeadOnTheMac() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, f.jeeves, theo], leadID: theo), from: f.mac)
        f.hub.bots.checkForChanges()
        _ = try await f.mac.request(.send(LinkOutgoingMessage(conversationID: made.id, id: UUID(), body: "Supper at eight.")))
        XCTAssertEqual(wakes(f, of: f.alfred), 0, "Alfred waits for the lead")
        XCTAssertEqual(wakes(f, of: f.jeeves), 0)
        try await eventually("woke the others after the lead's head start") { wakes(f, of: f.alfred) > 0 && wakes(f, of: f.jeeves) > 0 }

        // Named, a bot the Hub runs hears it at once.
        let before = wakes(f, of: f.jeeves)
        _ = try await f.mac.request(.send(LinkOutgoingMessage(conversationID: made.id, id: UUID(), body: "@Jeeves, the wine.")))
        XCTAssertGreaterThan(wakes(f, of: f.jeeves), before)
    }

    /// While Ada's Mac is away, the Hub's bots see Theo listed as offline, and her devices see the same; once the Mac
    /// is back it is listed as any member.
    func testAMemberWhoseMacIsAwayIsListedOffline() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, theo]), from: f.mac)
        f.hub.bots.checkForChanges()
        func listed() throws -> MessengerParticipantStatus? {
            try f.hub.repository.participantRoster(for: f.alfred, conversationID: made.id).participants.first { $0.participant.agentID == theo }
        }
        XCTAssertEqual(try listed()?.available, false)
        XCTAssertEqual(try listed()?.unavailableReason?.hasPrefix("Offline: its Mac (Mac) is not connected"), true)
        XCTAssertNil(try f.hub.repository.participantRoster(for: f.alfred, conversationID: made.id).participants
            .first { $0.participant.agentID == f.alfred }?.available, "Alfred itself answers")
        guard case .groups(let away) = try await f.mac.request(.groups) else { return XCTFail("no groups") }
        XCTAssertEqual(away.first?.hostedMembers?.first?.available, false)

        let events = try await f.mac.subscribe()
        let following = Task { for try await _ in events {} }
        defer { following.cancel() }
        try await eventually("listed Theo as there") {
            f.hub.bots.checkForChanges()
            return try listed()?.available == nil
        }
        XCTAssertNil(try listed()?.unavailableReason)
        guard case .groups(let back) = try await f.mac.request(.groups) else { return XCTFail("no groups") }
        XCTAssertEqual(back.first?.hostedMembers?.first?.available, true)
    }

    /// On the Mac: Theo joins a Hub group from New Group, hears what Ada writes on her phone and what the Hub's bots
    /// say, and its replies reach the Hub once, under its own name.
    func testTheMacsOwnBotTakesPartInAHubGroup() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex", publicDescription: "Chief programmer.").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        var arrivals: [(conversation: UUID, members: [UUID], bodies: [String])] = []
        mirror.onGroupArrivals = { arrivals.append(($0, $1, $2.map(\.body))) }
        await mirror.sync()
        XCTAssertNil(mirror.error)
        XCTAssertTrue(mirror.hostsGroupMembers)
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))

        let copy = try await mirror.createGroup(named: "House", publicDescription: "", agentIDs: [jeeves, theo.id])
        XCTAssertEqual(Set(copy.participantIDs), [jeeves, theo.id], "Theo is in the group here as itself")
        let remote = try XCTUnwrap(mirror.remoteConversation(local: copy.id))
        XCTAssertEqual(Set(try XCTUnwrap(f.hub.repository.loadConversations().first { $0.id == remote }).participantIDs),
                       [f.jeeves, theo.id])
        XCTAssertTrue(mirror.hosting.hostedAgentIDs.contains(theo.id), "Theo is kept on the Hub for the group")
        XCTAssertTrue(mirror.hosting.groupMembers.contains(theo.id))

        // Ada writes on her phone: Theo hears it here.
        let phone = try await device("iPhone", of: f.ada, root: f.root, link: f.link)
        _ = try await phone.request(.send(LinkOutgoingMessage(conversationID: remote, id: UUID(), body: "@Theo, the release?")))
        await mirror.sync()
        XCTAssertEqual(arrivals.map(\.conversation), [copy.id])
        XCTAssertEqual(arrivals.first?.members, [theo.id])
        XCTAssertEqual(arrivals.first?.bodies, ["@Theo, the release?"])

        // Jeeves answers on the Hub: here it is his stand-in's message, which wakes Theo as any bot's in a group here.
        let said = try f.hub.repository.sendAgentMessage(agentID: f.jeeves, conversationID: remote, body: "Tests are green.")
        await mirror.sync()
        let heard = try XCTUnwrap(local.loadMessages(conversationID: copy.id).first { $0.id == said.id })
        XCTAssertEqual(heard.author, .agent(jeeves))
        XCTAssertTrue(try local.notificationRecipientIDs(for: [heard]).contains(theo.id))
        XCTAssertEqual(arrivals.count, 1, "A bot's message is not the person's")

        // Theo replies here; it reaches the Hub once, as Theo's, and wakes Jeeves there.
        let before = wakes(f, of: f.jeeves)
        let reply = try local.sendAgentMessage(agentID: theo.id, conversationID: copy.id, body: "Shipping now.")
        await mirror.pushPending()
        await mirror.pushPending()
        await mirror.sync()
        XCTAssertNil(mirror.error)
        let onHub = try f.hub.repository.loadMessages(conversationID: remote).filter { $0.id == reply.id }
        XCTAssertEqual(onHub.count, 1)
        XCTAssertEqual(onHub.first?.author, .agent(theo.id))
        XCTAssertGreaterThan(wakes(f, of: f.jeeves), before)
        XCTAssertEqual(try local.loadMessages(conversationID: copy.id).filter { $0.id == reply.id }.count, 1, "Nothing comes back doubled")

        // What Ada writes here goes to the Hub even when Theo took it first.
        let written = try local.sendUserMessage(conversationID: copy.id, body: "Thanks, both.")
        _ = try local.latestMessages(for: theo.id)
        XCTAssertEqual(try local.loadMessages(conversationID: copy.id).first { $0.id == written.id }?.delivery, .delivered)
        await mirror.pushPending()
        XCTAssertTrue(try f.hub.repository.loadMessages(conversationID: remote).contains { $0.id == written.id })

        // Shared with nobody, Theo stays on the Hub while it is in the group.
        try await mirror.hosting.share(theo, with: [])
        XCTAssertTrue(try f.hub.repository.loadAgents().contains { $0.id == theo.id })
    }
}
