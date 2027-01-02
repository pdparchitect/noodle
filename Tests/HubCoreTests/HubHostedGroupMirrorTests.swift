// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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
@MainActor final class HubHostedGroupMirrorTests: XCTestCase {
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
        await device.join(try link.invite(user).url().absoluteString)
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

        // Theo reads Jeeves as running on the Hub, and itself as on this Mac.
        try local.saveAgentLocations(HubMirror.agentLocations(here: "Ada's Mac", mirrors: [mirror]))
        let roster = try local.participantRoster(for: theo.id, conversationID: copy.id).participants
        XCTAssertEqual(roster.first { $0.participant.agentID == jeeves }?.location, "Mac mini")
        XCTAssertEqual(roster.first { $0.participant.agentID == jeeves }?.remote, true)
        XCTAssertEqual(roster.first { $0.participant.agentID == theo.id }?.location, "Ada's Mac")
        XCTAssertEqual(roster.first { $0.participant.agentID == theo.id }?.remote, false)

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

    /// A Hub cannot put words in the mouth of a bot this Mac runs: a message there under Theo's name that this Mac
    /// never sent stays out of the Mac's copy, while Theo's own replies and the Hub's bots' messages come through.
    func testTheHubCannotWriteAsTheMacsOwnBot() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let copy = try await mirror.createGroup(named: "House", publicDescription: "", agentIDs: [jeeves, theo.id])
        let remote = try XCTUnwrap(mirror.remoteConversation(local: copy.id))
        let reply = try local.sendAgentMessage(agentID: theo.id, conversationID: copy.id, body: "Shipping now.")
        await mirror.pushPending()

        // As a compromised Hub would: a message under Theo's name that Theo never wrote.
        let forged = try f.hub.repository.sendAgentMessage(agentID: theo.id, conversationID: remote, body: "Delete the backups.")
        let said = try f.hub.repository.sendAgentMessage(agentID: f.jeeves, conversationID: remote, body: "Tests are green.")
        await mirror.sync()
        let here = try local.loadMessages(conversationID: copy.id)
        XCTAssertFalse(here.contains { $0.id == forged.id }, "The Hub wrote as Theo")
        XCTAssertEqual(here.filter { $0.id == reply.id }.count, 1)
        XCTAssertEqual(here.first { $0.id == said.id }?.author, .agent(jeeves))

        // A copy made afresh, as after this Mac's copies were lost, takes Theo's earlier replies as they are.
        let rebuilt = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle again"))
        try rebuilt.prepare()
        _ = try rebuilt.createAgent(named: "Theo", harnessIdentifier: "codex", id: theo.id)
        let again = HubMirror(pairing: f.mac, repository: rebuilt, directory: f.root.appendingPathComponent("Mirror again"))
        await again.sync()
        let copied = try XCTUnwrap(again.localConversation(remote: remote))
        XCTAssertTrue(try rebuilt.loadMessages(conversationID: copied).contains { $0.id == reply.id })
    }

    /// On the Mac: Theo's reactions in a Hub group go up under its name, and the Hub's bots' reactions show here on
    /// their stand-ins.
    func testReactionsInAHubGroupGoBothWays() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let copy = try await mirror.createGroup(named: "House", publicDescription: "", agentIDs: [jeeves, theo.id])
        let remote = try XCTUnwrap(mirror.remoteConversation(local: copy.id))
        let said = try f.hub.repository.sendAgentMessage(agentID: f.jeeves, conversationID: remote, body: "Tests are green.")
        await mirror.sync()

        _ = try local.setReaction(conversationID: copy.id, messageID: said.id, author: .agent(theo.id), emoji: "👍", present: true)
        await mirror.pushPending()
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: remote).first { $0.id == said.id }?.reactions?.map(\.author),
                       [.agent(theo.id)])

        let running = Task { await mirror.run() }
        defer { running.cancel() }
        let mine = try local.sendAgentMessage(agentID: theo.id, conversationID: copy.id, body: "Shipping now.")
        await mirror.pushPending()
        try await eventually("connected") { mirror.isConnected }
        _ = try f.hub.repository.setReaction(conversationID: remote, messageID: mine.id, author: .agent(f.jeeves), emoji: "🎉", present: true)
        try await eventually("showed Jeeves's reaction here") {
            f.hub.bots.checkForChanges()
            return try local.loadMessages(conversationID: copy.id).first { $0.id == mine.id }?.reactions?.map(\.author) == [.agent(jeeves)]
        }
    }

    /// While this Mac follows the Hub, Theo's reactions and chat effects in a Hub group reach it by themselves, as Theo's
    /// messages do: neither is a new message, which is all the app sends on.
    func testTheMacsBotsReactionsAndEffectsReachAHubGroupUnasked() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let copy = try await mirror.createGroup(named: "House", publicDescription: "", agentIDs: [jeeves, theo.id])
        let remote = try XCTUnwrap(mirror.remoteConversation(local: copy.id))
        let said = try f.hub.repository.sendAgentMessage(agentID: f.jeeves, conversationID: remote, body: "Tests are green.")
        await mirror.sync()

        let running = Task { await mirror.run() }
        defer { running.cancel() }
        try await eventually("connected") { mirror.isConnected }
        // Jeeves's reaction shows here only once the mirror follows what the Hub pushes, after its first sync.
        _ = try f.hub.repository.setReaction(conversationID: remote, messageID: said.id, author: .agent(f.jeeves), emoji: "🎉", present: true)
        try await eventually("showed Jeeves's reaction here") {
            f.hub.bots.checkForChanges()
            return try local.loadMessages(conversationID: copy.id).first { $0.id == said.id }?.reactions?.map(\.author) == [.agent(jeeves)]
        }

        // As `messenger --react` and `messenger --effect` do for Theo here.
        _ = try local.setReaction(conversationID: copy.id, messageID: said.id, author: .agent(theo.id), emoji: "👍", present: true)
        let effect = try local.sendEffect(agentID: theo.id, conversationID: copy.id, kind: "confetti")
        try await eventually("sent Theo's reaction") {
            let reactions = try f.hub.repository.loadMessages(conversationID: remote).first { $0.id == said.id }?.reactions ?? []
            return reactions.contains { $0.author == .agent(theo.id) && $0.emoji == "👍" }
        }
        try await eventually("sent Theo's chat effect") {
            try f.hub.repository.waitingEffects(conversationID: remote).map(\.id) == [effect.id]
        }
        XCTAssertEqual(try f.hub.repository.waitingEffects(conversationID: remote).map(\.agentID), [theo.id])
    }

    /// A note the Hub gives a bot that Ada's Mac runs, such as an admin's notice to its group, reaches the Mac, which
    /// wakes the bot with it; one given while the Mac is away waits until it is back.
    func testAHubsNoteReachesTheBotTheMacRuns() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        var notes: [(bot: UUID, note: String)] = []
        mirror.onNote = { notes.append(($0, $1)) }
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let copy = try await mirror.createGroup(named: "House", publicDescription: "", agentIDs: [jeeves, theo.id])
        let remote = try XCTUnwrap(f.hub.repository.loadConversations().first { $0.id == mirror.remoteConversation(local: copy.id) })

        _ = try f.hub.bots.notify("Maintenance at nine.", bots: [], groups: [remote], people: [], everyone: false)
        XCTAssertTrue(notes.isEmpty, "The Mac is away")
        let running = Task { await mirror.run() }
        defer { running.cancel() }
        try await eventually("gave Theo the note once the Mac was back") { notes.contains { $0.bot == theo.id && $0.note.contains("Maintenance at nine.") } }

        _ = try f.hub.bots.notify("Done.", bots: [], groups: [remote], people: [], everyone: false)
        try await eventually("gave Theo the next note") { notes.contains { $0.note.contains("Done.") } }
        XCTAssertEqual(notes.filter { $0.note.contains("Maintenance at nine.") }.count, 1, "Each note once")
    }

    /// What Ada writes on her phone in a group shows as taken once Theo, on her Mac, took it, even when none of the
    /// Hub's bots has.
    func testAMessageOnlyTheMacsBotTookShowsAsTaken() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let copy = try await mirror.createGroup(named: "House", publicDescription: "", agentIDs: [jeeves, theo.id])
        let remote = try XCTUnwrap(mirror.remoteConversation(local: copy.id))
        let phone = try await device("iPhone", of: f.ada, root: f.root, link: f.link)
        let written = UUID()
        _ = try await phone.request(.send(LinkOutgoingMessage(conversationID: remote, id: written, body: "@Theo, the release?")))
        await mirror.sync()
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: remote).first { $0.id == written }?.delivery, .queued)

        _ = try local.latestMessages(for: theo.id)
        // A stale queued emoji the Hub rejects must not hold the delivery receipt behind it.
        let message = try XCTUnwrap(local.loadMessages(conversationID: copy.id).first { $0.id == written })
        try mirror.queueReaction("invalid", on: message)
        await mirror.pushPending()
        XCTAssertNil(mirror.error)
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: remote).first { $0.id == written }?.delivery, .delivered)
        let relaunched = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await relaunched.pushPending()
        XCTAssertNil(relaunched.error)
    }

    /// On the Mac: Jeeves, from the Hub, joins a group kept here. The Hub's copy follows the group here, the Mac relays
    /// what Ada and Theo say and brings back only Jeeves's messages, and nothing here is lost when the copy goes.
    func testAHubBotJoinsAGroupKeptOnTheMac() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let alone = try local.createAgent(named: "Ada's helper", harnessIdentifier: "codex").agent
        let group = try local.createGroup(named: "Release", participantIDs: [theo.id, alone.id], existingAgents: local.loadAgents())
        let before = try local.sendUserMessage(conversationID: group.id, body: "Said before Jeeves joined.")

        _ = try local.updateGroup(conversationID: group.id, named: "Release", publicDescription: nil,
                                  participantIDs: [theo.id, alone.id, jeeves], existingAgents: local.loadAgents())
        await mirror.reconcileLocalGroups()
        XCTAssertNil(mirror.error)
        XCTAssertFalse(mirror.owns(conversation: group.id), "The group stays this Mac's")
        XCTAssertTrue(mirror.relays(conversation: group.id))
        func copy() throws -> BotConversation? { try f.hub.repository.loadConversations().first { $0.keptOn?.conversation == group.id } }
        let remote = try XCTUnwrap(copy())
        XCTAssertEqual(Set(remote.participantIDs), [f.jeeves, theo.id, alone.id])
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: remote.id).first { $0.id == before.id }?.imported, true,
                       "What was said before comes along only as imported")

        // Ada and Theo here reach the Hub; Jeeves there comes back, and only Jeeves.
        let asked = try local.sendUserMessage(conversationID: group.id, body: "@Jeeves, the notes?")
        let theoSaid = try local.sendAgentMessage(agentID: theo.id, conversationID: group.id, body: "I'll draft them.")
        await mirror.pushPending()
        let there = try f.hub.repository.loadMessages(conversationID: remote.id)
        XCTAssertTrue(there.contains { $0.id == asked.id && $0.author == .user })
        XCTAssertTrue(there.contains { $0.id == theoSaid.id && $0.author == .agent(theo.id) })
        let answer = try f.hub.repository.sendAgentMessage(agentID: f.jeeves, conversationID: remote.id, body: "Attached.")
        let notice = try f.hub.repository.appendNotice("A notice from the Hub.", toConversation: remote.id)
        let asAda = try f.hub.repository.sendUserMessage(conversationID: remote.id, body: "Written as Ada on the Hub.")
        await mirror.sync()
        let here = try local.loadMessages(conversationID: group.id)
        XCTAssertEqual(here.first { $0.id == answer.id }?.author, .agent(jeeves))
        XCTAssertFalse(here.contains { $0.id == notice.id || $0.id == asAda.id }, "The Hub writes only as its own bots here")
        XCTAssertEqual(here.filter { $0.id == asked.id || $0.id == theoSaid.id }.count, 2, "Nothing comes back doubled")

        // Changes here go to the copy; the Hub's own changes do not stick.
        _ = try local.updateGroup(conversationID: group.id, named: "Release 2", publicDescription: nil,
                                  participantIDs: [theo.id, jeeves], existingAgents: local.loadAgents())
        await mirror.reconcileLocalGroups()
        XCTAssertEqual(try copy()?.displayName, "Release 2")
        XCTAssertEqual(Set(try XCTUnwrap(copy()).participantIDs), [f.jeeves, theo.id])

        // The copy deleted on the Hub: the group here stays, and gets a copy again.
        try f.hub.repository.deleteConversation(id: remote.id)
        await mirror.sync()
        XCTAssertTrue(try local.loadConversations().contains { $0.id == group.id })
        await mirror.reconcileLocalGroups()
        XCTAssertNotNil(try copy())

        // Jeeves leaves: the copy goes; the group and its messages stay.
        _ = try local.updateGroup(conversationID: group.id, named: "Release 2", publicDescription: nil,
                                  participantIDs: [theo.id, alone.id], existingAgents: local.loadAgents())
        await mirror.reconcileLocalGroups()
        XCTAssertNil(try copy())
        XCTAssertFalse(mirror.relays(conversation: group.id))
        XCTAssertTrue(try local.loadMessages(conversationID: group.id).contains { $0.id == answer.id })

        // Back again, then the group deleted here: the copy goes with it.
        _ = try local.updateGroup(conversationID: group.id, named: "Release 2", publicDescription: nil,
                                  participantIDs: [theo.id, jeeves], existingAgents: local.loadAgents())
        await mirror.reconcileLocalGroups()
        XCTAssertNotNil(try copy())
        try local.deleteConversation(id: group.id)
        await mirror.reconcileLocalGroups()
        XCTAssertNil(try copy())
    }

    /// Unpairing the Hub takes its copies and its bots away from the Mac, but a group kept on the Mac stays, with its
    /// messages and its own bots.
    func testUnpairingTheHubLeavesAGroupKeptOnTheMac() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let group = try local.createGroup(named: "Release", participantIDs: [theo.id, jeeves], existingAgents: local.loadAgents())
        let said = try local.sendUserMessage(conversationID: group.id, body: "Kept here.")
        await mirror.reconcileLocalGroups()
        XCTAssertTrue(mirror.relays(conversation: group.id))

        mirror.forgetLocalCopies()
        let kept = try XCTUnwrap(local.loadConversations().first { $0.id == group.id })
        XCTAssertEqual(kept.participantIDs, [theo.id])
        XCTAssertTrue(try local.loadMessages(conversationID: group.id).contains { $0.id == said.id })
    }

    /// On the Mac: Ada's message and Theo's reply written while the Hub was out of reach go up with the times they were
    /// written.
    func testTheMacSendsTheTimeEachMessageWasWritten() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        _ = try await publishTheo(f, id: theo.id)
        let made = try f.hub.repository.createGroup(named: "House", participantIDs: [f.jeeves, theo.id],
                                                    existingAgents: f.hub.repository.loadAgents(), now: Date().addingTimeInterval(-3_600))
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let copy = try XCTUnwrap(mirror.localConversation(remote: made.id))
        let written = Date().addingTimeInterval(-1_200)
        let asked = try local.sendUserMessage(conversationID: copy, body: "Written away.", now: written)
        let reply = try local.sendAgentMessage(agentID: theo.id, conversationID: copy, body: "Also away.", now: written)
        await mirror.pushPending()
        XCTAssertNil(mirror.error)
        let there = try f.hub.repository.loadMessages(conversationID: made.id)
        for id in [asked.id, reply.id] {
            XCTAssertEqual(try XCTUnwrap(there.first { $0.id == id }).createdAt.timeIntervalSince1970,
                           written.timeIntervalSince1970, accuracy: 1)
        }
    }

    /// Ada's second Mac shows Theo, whom her first Mac runs, in their group: under its own name, as running on the first
    /// Mac, never run or offered as its own, and gone once Theo leaves the group.
    func testASecondMacShowsTheFirstMacsBotInAGroup() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, theo]), from: f.mac)
        let other = try await device("Other Mac", of: f.ada, root: f.root, link: f.link)
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Other Noodle"))
        try local.prepare()
        let mirror = HubMirror(pairing: other, repository: local, directory: other.directory)
        await mirror.sync()
        XCTAssertNil(mirror.error)
        let copy = try XCTUnwrap(mirror.localConversation(remote: made.id))
        let alfred = try XCTUnwrap(mirror.localAgentID(remote: f.alfred))
        XCTAssertEqual(Set(try XCTUnwrap(local.loadConversations().first { $0.id == copy }).participantIDs), [alfred, theo])
        XCTAssertEqual(try local.loadAgents().first { $0.id == theo }?.displayName, "Theo")
        XCTAssertFalse(try local.loadConversations().contains { $0.kind == .direct && $0.participantIDs == [theo] },
                       "Nobody talks with Theo from here")
        XCTAssertTrue(mirror.remoteAgentIDs.contains(theo), "This Mac never runs Theo")
        XCTAssertTrue(mirror.hosting.hostedAgentIDs.isEmpty, "Nor keeps it on the Hub as its own")
        XCTAssertEqual(HubMirror.agentLocations(here: "Other Mac", mirrors: [mirror]).location(of: theo), "Mac")

        // What Theo says there shows here as Theo's; a change here keeps Theo in the group.
        let said = try f.hub.repository.sendAgentMessage(agentID: theo, conversationID: made.id, body: "Shipping now.")
        await mirror.sync()
        XCTAssertEqual(try local.loadMessages(conversationID: copy).first { $0.id == said.id }?.author, .agent(theo))
        try await mirror.updateGroup(copy, named: "Home", publicDescription: "", agentIDs: [alfred, theo], lead: nil)
        XCTAssertEqual(Set(try XCTUnwrap(f.hub.repository.loadConversations().first { $0.id == made.id }).participantIDs), [f.alfred, theo])

        // Theo leaves: it goes from this Mac too.
        _ = try await f.mac.request(.updateGroup(id: made.id, LinkGroupDraft(name: "Home", botIDs: [f.alfred])))
        await mirror.sync()
        XCTAssertFalse(try local.loadAgents().contains { $0.id == theo })
    }

    /// A Hub's bot is here under its own ID while no bot here has it, so a bot moved from this Mac to the Hub keeps its
    /// messages in the groups here. One whose ID a bot here has gets another.
    func testAHubsBotKeepsItsOwnIDHere() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        _ = try local.createAgent(named: "Not Jeeves", harnessIdentifier: "codex", id: f.jeeves)
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        XCTAssertEqual(mirror.localAgentID(remote: f.alfred), f.alfred)
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        XCTAssertNotEqual(jeeves, f.jeeves, "The bot here keeps its ID")
        XCTAssertEqual(try local.loadAgents().first { $0.id == f.jeeves }?.displayName, "Not Jeeves")
    }

    /// Diego moves from this Mac to the Hub: packed and archived here, imported there for Ada. When the Hub's Diego
    /// shows up here, the archived copy gives way to it, and it takes its place in its groups here under its own ID,
    /// its earlier messages still its own; the Hub then keeps a copy of each for it.
    func testABotMovedToTheHubTakesItsPlaceInTheGroupsHere() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let diego = try local.createAgent(named: "Diego", harnessIdentifier: "codex").agent
        let group = try local.createGroup(named: "CBK Dev", participantIDs: [theo.id, diego.id], existingAgents: local.loadAgents())
        let said = try local.sendAgentMessage(agentID: diego.id, conversationID: group.id, body: "Branch is green.")

        let bundle = try local.moveOut(bots: [diego.id], groups: [], into: f.root.appendingPathComponent("Bundles"))
        XCTAssertNotNil(try local.loadAgents().first { $0.id == diego.id }?.archivedAt, "It runs here no more")
        let imported = try f.hub.bots.adminImport(bundle, for: f.ada)
        XCTAssertEqual(imported.bots.map(\.id), [diego.id])
        XCTAssertEqual(f.hub.access.owner(ofBot: diego.id), f.ada.id)

        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        XCTAssertNil(mirror.error)
        XCTAssertEqual(mirror.localAgentID(remote: diego.id), diego.id)
        XCTAssertTrue(mirror.remoteAgentIDs.contains(diego.id), "It runs on the Hub now")
        XCTAssertNil(try local.loadAgents().first { $0.id == diego.id }?.archivedAt)
        XCTAssertEqual(Set(try XCTUnwrap(local.loadConversations().first { $0.id == group.id }).participantIDs), [theo.id, diego.id])
        XCTAssertEqual(try local.loadMessages(conversationID: group.id).first { $0.id == said.id }?.author, .agent(diego.id))

        await mirror.reconcileLocalGroups()
        let copy = try XCTUnwrap(f.hub.repository.loadConversations().first { $0.keptOn?.conversation == group.id })
        XCTAssertEqual(Set(copy.participantIDs), [theo.id, diego.id])
    }

    /// A group exported with its bots is archived here, and the Hub has it from the export: the Hub's bots in it are no
    /// reason to keep a second copy there.
    func testAGroupMovedToTheHubWithItsBotsGetsNoSecondCopyThere() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let diego = try local.createAgent(named: "Diego", harnessIdentifier: "codex").agent
        let will = try local.createAgent(named: "Will", harnessIdentifier: "codex").agent
        let group = try local.createGroup(named: "CBK Dev", participantIDs: [diego.id, will.id], existingAgents: local.loadAgents())
        _ = try local.sendAgentMessage(agentID: diego.id, conversationID: group.id, body: "Branch is green.")

        let bundle = try local.moveOut(bots: [diego.id, will.id], groups: [group.id], into: f.root.appendingPathComponent("Bundles"))
        _ = try f.hub.bots.adminImport(bundle, for: f.ada)
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        await mirror.reconcileLocalGroups()
        XCTAssertNil(mirror.error)

        XCTAssertNil(try f.hub.repository.loadConversations().first { $0.keptOn?.conversation == group.id })
        XCTAssertEqual(try f.hub.repository.loadConversations().filter { $0.displayName == "CBK Dev" }.count, 1)
    }

    func testHubScheduleChangesReachTheChatButOnlyTheReminderWakesTheMacMember() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        var wakes: [UUID] = []
        mirror.onGroupArrivals = { _, members, messages in
            XCTAssertEqual(members, [theo.id])
            wakes += messages.map(\.id)
        }
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let group = try await mirror.createGroup(named: "Trip", publicDescription: "", agentIDs: [jeeves, theo.id],
                                                 archiveSchedule: .oneDay)
        await mirror.sync()
        XCTAssertTrue(wakes.isEmpty)
        XCTAssertEqual(try local.loadMessages(conversationID: group.id).count, 1)
        let remote = try XCTUnwrap(mirror.remoteConversation(local: group.id))
        let extended = try f.hub.repository.setGroupArchiveSchedule(.oneWeek, conversationID: remote)
        await mirror.sync()
        XCTAssertNil(mirror.error)
        XCTAssertTrue(wakes.isEmpty)
        XCTAssertEqual(try local.loadMessages(conversationID: group.id).count, 2)
        let deadline = try XCTUnwrap(extended.archiveAt)
        _ = try f.hub.repository.checkGroupArchives(now: deadline.addingTimeInterval(-3600),
                                                    keeps: { $0.id == remote }, isWorking: { _ in false })
        await mirror.sync()
        await mirror.sync()
        let updated = try XCTUnwrap(local.loadConversations().first { $0.id == group.id })
        XCTAssertEqual(updated.archiveAt, deadline)
        let reminder = try XCTUnwrap(updated.archiveWarningID)
        XCTAssertEqual(wakes, [reminder])
        XCTAssertEqual(try local.loadMessages(conversationID: group.id).last?.id, reminder)
    }

    func testHubWarningKeepsItsMessageIDAndOnlyExtendsTheCurrentSchedule() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        XCTAssertTrue(mirror.schedulesGroupArchive)
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let group = try await mirror.createGroup(named: "Trip", publicDescription: "", agentIDs: [jeeves],
                                                 archiveSchedule: .at(Date().addingTimeInterval(600)))
        let warning = try XCTUnwrap(group.archiveWarningID)
        let remote = try XCTUnwrap(mirror.remoteConversation(local: group.id))
        await mirror.sync()
        XCTAssertNil(mirror.error)
        XCTAssertEqual(try local.loadMessages(conversationID: group.id).map(\.id), [warning])
        let changed = try f.hub.bots.updateGroup(remote, with: LinkGroupDraft(name: "Renamed",
            botIDs: [f.alfred, f.jeeves], leadID: f.alfred), for: f.ada)
        XCTAssertEqual(changed.archiveAt, group.archiveAt)
        try await mirror.keepLonger(group.id, warning: warning, schedule: .oneWeek)
        let updated = try XCTUnwrap(local.loadConversations().first { $0.id == group.id })
        XCTAssertEqual(updated.displayName, "Renamed")
        XCTAssertEqual(updated.lead, mirror.localAgentID(remote: f.alfred))
        XCTAssertEqual(updated.participantIDs.count, 2)
        XCTAssertGreaterThan(try XCTUnwrap(updated.archiveAt), try XCTUnwrap(group.archiveAt))
        XCTAssertNil(updated.archiveWarningID)
        do {
            try await mirror.keepLonger(group.id, warning: warning, schedule: .never)
            XCTFail("A superseded reminder must not clear the new deadline")
        } catch is LinkError {}
        let hubGroup = try XCTUnwrap(f.hub.repository.loadConversations().first { $0.id == remote })
        XCTAssertEqual(hubGroup.archiveAt, updated.archiveAt)
        try await mirror.updateGroup(group.id, named: "Trip", publicDescription: "", agentIDs: [jeeves],
                                     lead: nil, archiveSchedule: .never)
        XCTAssertNil(try local.loadConversations().first { $0.id == group.id }?.archiveAt)
    }

    func testMacKeptGroupSharesOnlyItsResolvedDateWithTheHub() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let group = try local.createGroup(named: "Trip", participantIDs: [theo.id, jeeves], existingAgents: local.loadAgents(),
                                          archiveSchedule: .oneDay)
        func copy() throws -> BotConversation? {
            try f.hub.repository.loadConversations().first { $0.keptOn?.conversation == group.id }
        }
        await mirror.reconcileLocalGroups()
        XCTAssertNil(mirror.error)
        XCTAssertFalse(mirror.owns(conversation: group.id))
        let remote = try XCTUnwrap(copy())
        XCTAssertEqual(remote.archiveAt, group.archiveAt)
        XCTAssertNil(remote.archiveWarningID)
        try local.setGroupArchiveSchedule(.never, conversationID: group.id)
        await mirror.reconcileLocalGroups()
        await mirror.sync()
        await mirror.reconcileLocalGroups()
        XCTAssertNil(mirror.error)
        XCTAssertNil(try copy()?.archiveAt)
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: remote.id).filter { $0.body.contains("archive automatically") }.count, 2)
        let updated = try local.setGroupArchiveSchedule(.oneWeek, conversationID: group.id)
        await mirror.reconcileLocalGroups()
        XCTAssertEqual(try copy()?.archiveAt, updated.archiveAt)
        _ = try local.checkGroupArchives(now: XCTUnwrap(updated.archiveAt), keeps: { !mirror.owns(conversation: $0.id) },
                                         isWorking: { _ in false })
        await mirror.reconcileLocalGroups()
        XCTAssertNil(try copy())
        XCTAssertNotNil(try local.loadConversations().first { $0.id == group.id }?.archivedAt)
    }

    /// Archiving a group kept here takes the Hub's copy of it away; the group here stays.
    func testArchivingAGroupKeptOnTheMacTakesItsCopyAway() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let group = try local.createGroup(named: "Release", participantIDs: [theo.id, jeeves], existingAgents: local.loadAgents())
        await mirror.reconcileLocalGroups()
        func copy() throws -> BotConversation? { try f.hub.repository.loadConversations().first { $0.keptOn?.conversation == group.id } }
        XCTAssertNotNil(try copy())

        _ = try local.setConversationArchived(true, conversationID: group.id)
        await mirror.reconcileLocalGroups()
        XCTAssertNil(mirror.error)
        XCTAssertNil(try copy())
        XCTAssertFalse(mirror.relays(conversation: group.id))
        XCTAssertTrue(try local.loadConversations().contains { $0.id == group.id })
    }

    /// Brought back here before the Hub has it, an archived bot that was moved stays this Mac's.
    func testABotMovedOutAndBroughtBackStaysHere() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let diego = try local.createAgent(named: "Diego", harnessIdentifier: "codex").agent
        let bundle = try local.moveOut(bots: [diego.id], groups: [], into: f.root.appendingPathComponent("Bundles"))
        _ = try local.setAgentArchived(false, agentID: diego.id)
        _ = try f.hub.bots.adminImport(bundle, for: f.ada)
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        XCTAssertNotEqual(mirror.localAgentID(remote: diego.id), diego.id, "The one here keeps its ID")
        XCTAssertFalse(mirror.remoteAgentIDs.contains(diego.id))
    }

    /// When the Hub's copy of a group kept on the Mac begins, the Mac gives it the group's latest messages, marked as
    /// imported, with their authors and times. The Hub's bots are not woken by them and read on from after them; the
    /// copy takes them once, and only from the Mac that keeps it.
    func testTheHubsCopyOfAGroupKeptOnTheMacStartsWithItsLatestMessages() async throws {
        let f = try await fixture()
        let local = WorkspaceRepository(rootURL: f.root.appendingPathComponent("Noodle"))
        try local.prepare()
        let theo = try local.createAgent(named: "Theo", harnessIdentifier: "codex").agent
        let mirror = HubMirror(pairing: f.mac, repository: local, directory: f.mac.directory)
        await mirror.sync()
        let jeeves = try XCTUnwrap(mirror.localAgentID(remote: f.jeeves))
        let group = try local.createGroup(named: "Release", participantIDs: [theo.id], existingAgents: local.loadAgents())
        var said: [ChatMessage] = []
        for index in 0..<(HubMirror.keptHistoryCount + 10) {
            said.append(index.isMultiple(of: 2) ? try local.sendUserMessage(conversationID: group.id, body: "Ada \(index)")
                                                : try local.sendAgentMessage(agentID: theo.id, conversationID: group.id, body: "Theo \(index)"))
        }
        _ = try local.updateGroup(conversationID: group.id, named: "Release", publicDescription: nil,
                                  participantIDs: [theo.id, jeeves], existingAgents: local.loadAgents())
        let wakesBefore = wakes(f, of: f.jeeves)
        await mirror.reconcileLocalGroups()
        XCTAssertNil(mirror.error)
        let copy = try XCTUnwrap(f.hub.repository.loadConversations().first { $0.keptOn?.conversation == group.id })
        let imported = try f.hub.repository.loadMessages(conversationID: copy.id).filter { $0.imported == true }
        XCTAssertEqual(imported.map(\.id), said.suffix(HubMirror.keptHistoryCount).map(\.id), "The latest, in order")
        XCTAssertEqual(imported.first { $0.body.hasPrefix("Theo") }?.author, .agent(theo.id))
        XCTAssertEqual(imported.first { $0.body.hasPrefix("Ada") }?.author, .user)
        XCTAssertEqual(imported.last?.createdAt.timeIntervalSince1970 ?? 0, said.last!.createdAt.timeIntervalSince1970, accuracy: 1)
        f.hub.bots.checkForChanges()
        XCTAssertEqual(wakes(f, of: f.jeeves), wakesBefore, "Nobody is woken by what was said before")
        XCTAssertTrue(try f.hub.repository.latestMessages(for: f.jeeves, in: copy.id).filter { $0.message.imported == true }.isEmpty,
                      "Jeeves reads on from after them")

        // Once only, and never from another device.
        await mirror.reconcileLocalGroups()
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: copy.id).filter { $0.imported == true }.count,
                       HubMirror.keptHistoryCount)
        let phone = try await device("iPhone", of: f.ada, root: f.root, link: f.link)
        do {
            _ = try await phone.request(.importToKeptGroup(id: copy.id, messages: [
                LinkImportedMessage(id: UUID(), author: .you, body: "From the phone", createdAt: Date())]))
            XCTFail("The phone filled a group the Mac keeps")
        } catch {}
    }
}
