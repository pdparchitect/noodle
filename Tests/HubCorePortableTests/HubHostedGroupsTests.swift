// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
@testable import NoodleRuntime
import XCTest

/// A group on the Hub with the Hub's bots and a bot that runs on its owner's Mac, over loopback QUIC.
/// The Hub's bots run on fake processes, so who is woken shows without a harness.
@MainActor final class HubHostedGroupsTests: XCTestCase {
    private struct Fixture {
        let hub: TestHub
        let ada: HubUser
        /// Ada's Mac, which runs Theo.
        let mac: HubPairing
        /// Two of Ada's bots the Hub runs.
        let alfred: UUID
        let jeeves: UUID
    }

    private func fixture() async throws -> Fixture {
        let hub = try TestHub(self)
        try await hub.start()
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: plan)
        hub.bots.watch()
        addTeardownBlock { await MainActor.run { hub.bots.stopWatching() } }
        let alfred = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "codex"), for: ada).id
        let jeeves = try hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "codex"), for: ada).id
        let mac = try await hub.device("Mac", of: ada)
        return Fixture(hub: hub, ada: ada, mac: mac, alfred: alfred, jeeves: jeeves)
    }

    /// Ada's Mac keeps Theo on the Hub, as it does before a group of hers takes it.
    private func publishTheo(_ f: Fixture, id: UUID = UUID()) async throws -> UUID {
        guard case .hostedBot = try await f.mac.request(.host(.publish(id: id, LinkBotDraft(name: "Theo", provider: "")))) else {
            throw LinkError("Unexpected Hub reply")
        }
        return id
    }

    private func group(_ draft: LinkGroupDraft, from device: HubPairing) async throws -> LinkGroup {
        guard case .group(let group) = try await device.request(.createGroup(draft)) else { throw LinkError("Unexpected Hub reply") }
        return group
    }

    /// How often each bot was woken, by bot.
    private func wakes(_ f: Fixture, of bot: UUID) -> Int {
        f.hub.processes().filter { $0.launch.agent.id == bot }.map(\.notifications).reduce(0, +)
    }

    /// Waits until `done`, failing rather than waiting forever.
    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ done: () throws -> Bool) async throws {
        for _ in 0..<100 {
            if try done() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Never \(what)", file: file, line: line)
    }

    func testSendPublishesOnlyItsChatAndThePollStillFindsOtherChanges() async throws {
        let f = try await fixture()
        let bots = f.hub.bots, repository = f.hub.repository
        let first = try bots.createGroup(LinkGroupDraft(name: "First", botIDs: [f.alfred]), for: f.ada)
        let second = try bots.createGroup(LinkGroupDraft(name: "Second", botIDs: [f.jeeves]), for: f.ada)
        bots.checkForChanges()
        var changed: [UUID] = []
        let previous = bots.onChange
        bots.onChange = { owner, event in
            if case .conversationChanged(let id, _) = event { changed.append(id) }
            previous?(owner, event)
        }
        defer { bots.onChange = previous }
        _ = try repository.sendUserMessage(conversationID: second.id, body: "On disk")
        let id = UUID()
        _ = try bots.send("First message", id: id, in: first.id, for: f.ada)
        _ = try bots.send("Retry", id: id, in: first.id, for: f.ada)
        XCTAssertEqual(changed, [first.id])
        _ = try bots.send("Next message", id: UUID(), in: first.id, for: f.ada)
        XCTAssertEqual(try repository.loadMessages(conversationID: first.id).map(\.body), ["First message", "Next message"])
        bots.checkForChanges()
        bots.checkForChanges()
        XCTAssertEqual(changed, [first.id, first.id, second.id])
    }

    func testSendAndPageRecheckMembershipAfterOwnershipChanges() async throws {
        let f = try await fixture()
        let bots = f.hub.bots
        let room = try bots.createGroup(LinkGroupDraft(name: "Room", botIDs: [f.alfred, f.jeeves]), for: f.ada)
        _ = try bots.send("Before", id: UUID(), in: room.id, for: f.ada)
        let other = try f.hub.access.addUser(named: "Lin")
        f.hub.access.setOwner(other, ofBot: f.jeeves)
        for user in [f.ada, other] {
            XCTAssertThrowsError(try bots.send("After", id: UUID(), in: room.id, for: user))
            do {
                _ = try await bots.page(LinkMessagePage(conversationID: room.id), for: user)
                XCTFail("Mixed ownership exposed the group")
            } catch {}
        }
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: room.id).map(\.body), ["Before"])
    }

    func testHubResolvesArchiveCommandsOnlyForTheOwnerAndDoesNotEchoThem() async throws {
        let f = try await fixture()
        guard case .status(let status) = try await f.mac.request(.status) else { return XCTFail("no status") }
        XCTAssertEqual(status.schedulesGroupArchive, true)
        let began = Date()
        let made = try await group(LinkGroupDraft(name: "Day", botIDs: [f.alfred], archiveSchedule: .oneDay), from: f.mac)
        let deadline = try XCTUnwrap(made.archiveAt)
        XCTAssertGreaterThan(deadline, began.addingTimeInterval(86_398))
        XCTAssertLessThanOrEqual(deadline, Date().addingTimeInterval(86_400))
        XCTAssertNil(made.draft.archiveSchedule)
        XCTAssertNil(made.draft.keptArchiveAt)
        XCTAssertNil(made.archiveWarningID)
        var draft = made.draft
        draft.name = "Renamed"
        guard case .group(let renamed) = try await f.mac.request(.updateGroup(id: made.id, draft)) else {
            return XCTFail("no group")
        }
        XCTAssertEqual(renamed.archiveAt, deadline)
        draft.keptArchiveAt = deadline
        XCTAssertThrowsError(try f.hub.bots.updateGroup(made.id, with: draft, for: f.ada))
        draft.keptArchiveAt = nil
        draft.archiveSchedule = .never
        let other = try f.hub.access.addUser(named: "Lin")
        XCTAssertThrowsError(try f.hub.bots.updateGroup(made.id, with: draft, for: other))
        XCTAssertThrowsError(try f.hub.bots.updateGroup(made.id, with: draft, for: f.ada, byAdmin: true))
        guard case .group(let cancelled) = try await f.mac.request(.updateGroup(id: made.id, draft)) else {
            return XCTFail("no group")
        }
        XCTAssertNil(cancelled.archiveAt)
        XCTAssertNil(cancelled.draft.archiveSchedule)
        XCTAssertEqual(wakes(f, of: f.alfred), 0, "Setting and cancelling a limit are quiet")
        draft.botIDs.append(f.jeeves)
        draft.archiveSchedule = .oneWeek
        _ = try await f.mac.request(.updateGroup(id: made.id, draft))
        XCTAssertGreaterThan(wakes(f, of: f.alfred), 0, "Adding a member still wakes the group")
    }

    func testMacDeadlineIsMirroredOnceWithoutAClockAndClearedExplicitly() async throws {
        let f = try await fixture()
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        let draft = LinkGroupDraft(name: "Kept", botIDs: [f.alfred], keptAs: UUID(), keptArchiveAt: past)
        let made = try await group(draft, from: f.mac)
        XCTAssertEqual(made.draft, draft)
        XCTAssertEqual(made.archiveAt, past)
        XCTAssertNil(made.archiveWarningID)
        _ = try await f.mac.request(.importToKeptGroup(id: made.id, messages: []))
        f.hub.bots.stopWatching()
        f.hub.bots.watch()
        f.hub.bots.checkForChanges()
        var changes = 0
        let prior = f.hub.bots.onChange
        f.hub.bots.onChange = { user, event in
            if case .groupsChanged = event { changes += 1 }
            prior?(user, event)
        }
        defer { f.hub.bots.onChange = prior }
        let again = try await group(draft, from: f.mac)
        XCTAssertEqual(again.id, made.id)
        XCTAssertNil(again.archivedAt)
        var edit = draft
        edit.keptArchiveAt = nil
        guard case .group(let preserved) = try await f.mac.request(.updateGroup(id: made.id, edit)) else {
            return XCTFail("no group")
        }
        XCTAssertEqual(preserved.draft, draft)
        XCTAssertEqual(changes, 0)
        edit.archiveSchedule = .oneWeek
        do {
            _ = try await f.mac.request(.updateGroup(id: made.id, edit))
            XCTFail("A mirror accepted a schedule")
        } catch {}
        edit.archiveSchedule = nil
        edit.keptArchiveCleared = true
        let phone = try await f.hub.device("Phone", of: f.ada)
        do {
            _ = try await phone.request(.updateGroup(id: made.id, edit))
            XCTFail("Another device cleared the keeper's deadline")
        } catch {}
        XCTAssertEqual(wakes(f, of: f.alfred), 0)
        guard case .group(let cleared) = try await f.mac.request(.updateGroup(id: made.id, edit)) else {
            return XCTFail("no group")
        }
        XCTAssertNil(cleared.archiveAt)
        XCTAssertNil(cleared.draft.keptArchiveAt)
        XCTAssertNil(cleared.draft.keptArchiveCleared)
        _ = try await f.mac.request(.updateGroup(id: made.id, edit))
        XCTAssertEqual(changes, 1)
        let notices = try f.hub.repository.loadMessages(conversationID: made.id).filter { $0.author == .system }
        XCTAssertEqual(notices.filter { $0.body.contains("archive automatically") }.count, 2)
        XCTAssertEqual(wakes(f, of: f.alfred), 0, "Mirroring a cancellation is quiet")
    }

    func testStartWarnsOnceAndRechecksAtTheEndOfWork() async throws {
        let f = try await fixture()
        let made = try await group(LinkGroupDraft(name: "Day", botIDs: [f.alfred]), from: f.mac)
        let repository = f.hub.repository
        f.hub.bots.stopWatching()
        try repository.setGroupArchiveSchedule(.oneDay, conversationID: made.id, now: Date().addingTimeInterval(-85_000))
        f.hub.bots.watch()
        let listing = try XCTUnwrap(f.hub.bots.groups(for: f.ada).first)
        let warning = try XCTUnwrap(listing.archiveWarningID)
        XCTAssertEqual(wakes(f, of: f.alfred), 1, "The reminder wakes members")
        XCTAssertEqual(try repository.loadMessages(conversationID: made.id).last?.id, warning)
        f.hub.bots.checkForChanges()
        XCTAssertEqual(try repository.loadMessages(conversationID: made.id).last?.id, warning)
        let process = try XCTUnwrap(f.hub.processes().last { $0.launch.agent.id == f.alfred })
        process.snapshot.phase = .working
        process.launch.onSnapshot(process.snapshot)
        try repository.setGroupArchiveSchedule(.oneDay, conversationID: made.id, now: Date().addingTimeInterval(-86_460))
        f.hub.bots.checkForChanges()
        XCTAssertNil(try f.hub.bots.groups(for: f.ada).first?.archivedAt)
        process.snapshot.phase = .ready
        process.launch.onSnapshot(process.snapshot)
        f.hub.bots.checkForChanges()
        let archived = try XCTUnwrap(f.hub.bots.groups(for: f.ada).first)
        XCTAssertNotNil(archived.archivedAt)
        XCTAssertNil(archived.archiveAt)
        XCTAssertNil(archived.archiveWarningID)
        try f.hub.bots.setArchived(false, id: made.id, for: f.ada)
        f.hub.bots.checkForChanges()
        XCTAssertNil(try f.hub.bots.groups(for: f.ada).first?.archivedAt)
    }

    func testArchiveReadFailureBacksOffEvenWhenWorkFinishesOrTheListChanges() async throws {
        let f = try await fixture()
        let made = try await group(LinkGroupDraft(name: "Day", botIDs: [f.alfred]), from: f.mac)
        let repository = f.hub.repository
        let agent = try XCTUnwrap(repository.loadAgents().first { $0.id == f.alfred })
        f.hub.runtime.start(agent: agent, repository: repository)
        let process = try XCTUnwrap(f.hub.processes().last { $0.launch.agent.id == f.alfred })
        process.snapshot.phase = .working
        process.launch.onSnapshot(process.snapshot)
        try repository.setGroupArchiveSchedule(.oneDay, conversationID: made.id, now: Date().addingTimeInterval(-85_000))
        let file = repository.conversationDirectory(id: made.id).appendingPathComponent("messages.json")
        let saved = try Data(contentsOf: file)
        try Data("broken".utf8).write(to: file, options: .atomic)
        f.hub.bots.checkForChanges()
        try saved.write(to: file, options: .atomic)
        process.snapshot.phase = .ready
        process.launch.onSnapshot(process.snapshot)
        f.hub.bots.checkForChanges()
        XCTAssertNil(try f.hub.bots.groups(for: f.ada).first?.archiveWarningID)
        try repository.setGroupArchiveSchedule(.oneDay, conversationID: made.id, now: Date().addingTimeInterval(-85_100))
        f.hub.bots.checkForChanges()
        XCTAssertNil(try f.hub.bots.groups(for: f.ada).first?.archiveWarningID)
        XCTAssertEqual(wakes(f, of: f.alfred), 0)
    }

    func testQuietOnlyRecoveryLeavesNoticesUnreadButRecoversMessagesAndReactions() async throws {
        let f = try await fixture()
        let repository = f.hub.repository
        let group = try await group(LinkGroupDraft(name: "Day", botIDs: [f.alfred], archiveSchedule: .oneDay), from: f.mac)
        func needsRecovery() -> Bool {
            AgentRuntimeCoordinator.needsUnreadRecovery(for: f.alfred, repository: repository)
        }
        XCTAssertFalse(needsRecovery())
        let notice = try XCTUnwrap(repository.latestMessages(for: f.alfred, consuming: false).first)
        XCTAssertEqual(notice.message.quietArchiveNotice, true)
        _ = try repository.setReaction(conversationID: group.id, messageID: notice.message.id,
                                       author: .user, emoji: "👍", present: true)
        XCTAssertTrue(needsRecovery(), "A reaction to a quiet line still counts")
        XCTAssertEqual(try repository.latestMessages(for: f.alfred).count, 2)
        XCTAssertFalse(needsRecovery())
        try repository.setGroupArchiveSchedule(.never, conversationID: group.id)
        XCTAssertFalse(needsRecovery())
        _ = try repository.sendUserMessage(conversationID: group.id, body: "Still there?")
        XCTAssertTrue(needsRecovery(), "A quiet line cannot hide the next message")
        let unread = try repository.latestMessages(for: f.alfred)
        XCTAssertEqual(unread.count, 2)
        XCTAssertEqual(unread.last?.message.body, "Still there?")
        XCTAssertFalse(needsRecovery())
    }

    func testQuietKeptCopyDoesNotTriggerRecovery() async throws {
        let f = try await fixture()
        let draft = LinkGroupDraft(name: "Kept", botIDs: [f.alfred], keptAs: UUID(), keptArchiveAt: Date().addingTimeInterval(7200))
        let made = try await group(draft, from: f.mac)
        var edit = made.draft
        edit.keptArchiveAt = nil
        edit.keptArchiveCleared = true
        _ = try await f.mac.request(.updateGroup(id: made.id, edit))
        XCTAssertFalse(AgentRuntimeCoordinator.needsUnreadRecovery(for: f.alfred, repository: f.hub.repository))
        let unread = try f.hub.repository.latestMessages(for: f.alfred)
        XCTAssertEqual(unread.map { $0.message.quietArchiveNotice }, [true, true])
    }

    func testOverdueHubGroupWaitsForHostedMember() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "Day", botIDs: [f.alfred, theo]), from: f.mac)
        let events = try await f.mac.subscribe()
        let following = Task { for try await _ in events {} }
        defer { following.cancel() }
        _ = try await f.mac.request(.host(.phase(botID: theo, phase: .working)))
        try f.hub.repository.setGroupArchiveSchedule(.oneDay, conversationID: made.id, now: Date().addingTimeInterval(-86_460))
        f.hub.bots.checkForChanges()
        XCTAssertNil(try f.hub.bots.groups(for: f.ada).first?.archivedAt)
        _ = try await f.mac.request(.host(.phase(botID: theo, phase: .ready)))
        XCTAssertNotNil(try f.hub.bots.groups(for: f.ada).first?.archivedAt)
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
        let gracesPhone = try await f.hub.device("iPhone", of: grace)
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
        // Where each runs, as the Hub's bots read it: Theo on Ada's Mac, Alfred on the Hub itself.
        XCTAssertEqual(try listed()?.location, "Mac")
        XCTAssertEqual(try listed()?.remote, true)
        let alfredHimself = try f.hub.repository.participantRoster(for: f.alfred, conversationID: made.id).participants
            .first { $0.participant.agentID == f.alfred }
        XCTAssertEqual(alfredHimself?.location, "Mac mini")
        XCTAssertEqual(alfredHimself?.remote, false)
        f.hub.link.customName = "Home Hub"
        XCTAssertEqual(try f.hub.repository.participantRoster(for: f.alfred, conversationID: made.id).participants
            .first { $0.participant.agentID == f.alfred }?.location, "Home Hub", "Renaming the Hub renames where its bots run")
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

    /// In a group, the Mac names which of its bots reacted or sent a chat effect, and the Hub keeps it under that bot;
    /// it never takes one under a bot the Hub runs.
    func testTheMacsBotReactsAndSendsEffectsInAHubGroup() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, theo]), from: f.mac)
        let said = try f.hub.repository.sendAgentMessage(agentID: f.alfred, conversationID: made.id, body: "Tests are green.")
        _ = try await f.mac.request(.host(.react(LinkReactionChange(conversationID: made.id, messageID: said.id, emoji: "👍",
                                                                     present: true, botID: theo))))
        let reacted = try XCTUnwrap(f.hub.repository.loadMessages(conversationID: made.id).first { $0.id == said.id })
        XCTAssertEqual(reacted.reactions?.map(\.author), [.agent(theo)])
        do {
            _ = try await f.mac.request(.host(.react(LinkReactionChange(conversationID: made.id, messageID: said.id, emoji: "🎉",
                                                                         present: true, botID: f.alfred))))
            XCTFail("The Mac reacted as a bot the Hub runs")
        } catch {}

        let effect = UUID()
        _ = try await f.mac.request(.host(.effect(conversationID: made.id, id: effect, kind: "confetti", botID: theo)))
        XCTAssertEqual(try f.hub.repository.waitingEffects(conversationID: made.id).map(\.agentID), [theo])
    }

    /// A group Ada's Mac keeps has a copy on the Hub for the Hub's bots in it. Only that Mac lists it, changes it and
    /// writes in it for Ada; her phone does not see it, and its lead on the Hub cannot change who is in it.
    func testTheHubKeepsACopyOfAGroupKeptOnTheMac() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let kept = UUID()
        let made = try await group(LinkGroupDraft(name: "Kept", botIDs: [f.alfred, theo], leadID: f.alfred, keptAs: kept), from: f.mac)
        XCTAssertEqual(made.draft.keptAs, kept)
        let again = try await group(LinkGroupDraft(name: "Kept", botIDs: [f.alfred, theo], keptAs: kept), from: f.mac)
        XCTAssertEqual(again.id, made.id, "The Mac asking twice gets the one copy")
        guard case .groups(let onMac) = try await f.mac.request(.groups) else { return XCTFail("no groups") }
        XCTAssertEqual(onMac.map(\.id), [made.id])

        let phone = try await f.hub.device("iPhone", of: f.ada)
        guard case .groups(let onPhone) = try await phone.request(.groups) else { return XCTFail("no groups") }
        XCTAssertTrue(onPhone.isEmpty, "Her phone does not see the Mac's copy")
        do {
            _ = try await phone.request(.send(LinkOutgoingMessage(conversationID: made.id, id: UUID(), body: "From the phone")))
            XCTFail("The phone wrote in a group the Mac keeps")
        } catch {}
        do {
            _ = try await phone.request(.updateGroup(id: made.id, LinkGroupDraft(name: "Mine", botIDs: [f.alfred])))
            XCTFail("The phone changed a group the Mac keeps")
        } catch {}
        do {
            _ = try await phone.request(.deleteGroup(id: made.id))
            XCTFail("The phone deleted a group the Mac keeps")
        } catch {}
        XCTAssertThrowsError(try f.hub.repository.changeGroupMembers(conversationID: made.id, by: f.alfred, adding: f.jeeves)) {
            XCTAssertEqual($0 as? LeadMembershipError, .keptElsewhere)
        }
        _ = try await f.mac.request(.send(LinkOutgoingMessage(conversationID: made.id, id: UUID(), body: "From the Mac")))
        guard case .group(let renamed) = try await f.mac.request(.updateGroup(id: made.id, LinkGroupDraft(
            name: "Renamed", botIDs: [f.alfred, theo], keptAs: kept))) else { return XCTFail("not changed") }
        XCTAssertEqual(renamed.draft.name, "Renamed")
    }

    /// What the Mac wrote while away keeps the time it was written, as Ada's message and Theo's reply; the Hub takes no
    /// time later than its own now, nor one before the group began. Each still goes after what is there already.
    func testAMessageWrittenWhileAwayKeepsTheTimeItWasWritten() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let began = Date().addingTimeInterval(-3_600)
        let made = try f.hub.repository.createGroup(named: "House", participantIDs: [f.alfred, theo],
                                                    existingAgents: f.hub.repository.loadAgents(), now: began)
        let said = try f.hub.repository.sendAgentMessage(agentID: f.alfred, conversationID: made.id, body: "Tests are green.")
        let written = Date().addingTimeInterval(-1_200)
        func kept(_ id: UUID) throws -> ChatMessage? { try f.hub.repository.loadMessages(conversationID: made.id).first { $0.id == id } }

        let asked = UUID()
        _ = try await f.mac.request(.send(LinkOutgoingMessage(conversationID: made.id, id: asked, body: "Written away.", writtenAt: written)))
        XCTAssertEqual(try XCTUnwrap(kept(asked)).createdAt.timeIntervalSince1970, written.timeIntervalSince1970, accuracy: 1)
        let reply = LinkHostedReply(conversationID: made.id, id: UUID(), body: "Also away.", botID: theo, writtenAt: written)
        _ = try await f.mac.request(.host(.reply(reply)))
        XCTAssertEqual(try XCTUnwrap(kept(reply.id)).createdAt.timeIntervalSince1970, written.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: made.id).suffix(2).map(\.id), [asked, reply.id],
                       "They go after what was there, in the order they came")
        XCTAssertGreaterThan(try XCTUnwrap(f.hub.repository.loadConversations().first { $0.id == made.id }).updatedAt, written,
                             "The group does not go back in time")
        _ = said

        let early = LinkHostedReply(conversationID: made.id, id: UUID(), body: "Before it began.", botID: theo,
                                    writtenAt: began.addingTimeInterval(-86_400))
        _ = try await f.mac.request(.host(.reply(early)))
        XCTAssertEqual(try XCTUnwrap(kept(early.id)).createdAt.timeIntervalSince1970, began.timeIntervalSince1970, accuracy: 1)
        let late = UUID()
        _ = try await f.mac.request(.send(LinkOutgoingMessage(conversationID: made.id, id: late, body: "From the future.",
                                                              writtenAt: Date().addingTimeInterval(86_400))))
        XCTAssertEqual(try XCTUnwrap(kept(late)).createdAt.timeIntervalSince1970, Date().timeIntervalSince1970, accuracy: 5)
    }

    /// Unpairing Ada's Mac leaves Theo, whom it runs, in her group as offline, with the reason, and its messages there.
    /// Her Mac pairing again keeps Theo on the Hub under the same ID, and Theo answers again.
    func testAnUnpairedMacsBotStaysOfflineUntilItPairsAgain() async throws {
        let f = try await fixture()
        let theo = try await publishTheo(f)
        let made = try await group(LinkGroupDraft(name: "House", botIDs: [f.alfred, theo]), from: f.mac)
        let reply = LinkHostedReply(conversationID: made.id, id: UUID(), body: "Shipping now.", botID: theo)
        _ = try await f.mac.request(.host(.reply(reply)))
        let paired = try XCTUnwrap(f.hub.access.devices.first { $0.name == "Mac" })

        f.hub.access.remove(paired)
        f.hub.bots.devicesChanged()
        f.hub.bots.checkForChanges()
        let kept = try XCTUnwrap(f.hub.repository.loadConversations().first { $0.id == made.id })
        XCTAssertEqual(Set(kept.participantIDs), [f.alfred, theo], "Theo stays in the group")
        XCTAssertTrue(try f.hub.repository.loadMessages(conversationID: made.id).contains { $0.id == reply.id })
        let listed = try f.hub.repository.participantRoster(for: f.alfred, conversationID: made.id).participants
            .first { $0.participant.agentID == theo }
        XCTAssertEqual(listed?.available, false)
        XCTAssertEqual(listed?.unavailableReason?.contains("no longer paired"), true, listed?.unavailableReason ?? "")

        // Paired again, Ada's Mac keeps Theo on the Hub as before.
        let again = try await f.hub.device("Mac", of: f.ada)
        guard case .hostedBot = try await again.request(.host(.publish(id: theo, LinkBotDraft(name: "Theo", provider: "")))) else {
            return XCTFail("Theo was not taken back")
        }
        let newDevice = try XCTUnwrap(f.hub.access.devices.first { $0.name == "Mac" })
        XCTAssertEqual(f.hub.access.host(ofBot: theo), newDevice.id)
        _ = try await again.request(.host(.reply(LinkHostedReply(conversationID: made.id, id: UUID(), body: "Back.", botID: theo))))
        XCTAssertEqual(try f.hub.repository.loadMessages(conversationID: made.id).last?.body, "Back.")

        // Someone else's device never takes it.
        let grace = try f.hub.access.addUser(named: "Grace")
        let gracesMac = try await f.hub.device("Grace's Mac", of: grace)
        f.hub.access.remove(newDevice)
        do {
            _ = try await gracesMac.request(.host(.publish(id: theo, LinkBotDraft(name: "Theo", provider: ""))))
            XCTFail("Grace's Mac took Ada's bot")
        } catch {}
    }

    func testLiveGroupMessageStillReachesTheBotWhenItsDeviceImportsOverlappingHistory() async throws {
        let f = try await fixture()
        let copy = try await group(LinkGroupDraft(name: "Build", botIDs: [f.jeeves], keptAs: UUID()), from: f.mac)
        let live = UUID(), earlier = UUID()
        _ = try await f.mac.request(.send(LinkOutgoingMessage(conversationID: copy.id, id: live, body: "Check staging")))
        _ = try await f.mac.request(.importToKeptGroup(id: copy.id, messages: [
            LinkImportedMessage(id: earlier, author: .you, body: "Yesterday", createdAt: Date(timeIntervalSince1970: 1_000)),
            LinkImportedMessage(id: live, author: .you, body: "Earlier copy", createdAt: Date(timeIntervalSince1970: 2_000))
        ]))
        let stored = try f.hub.repository.loadMessages(conversationID: copy.id)
        XCTAssertEqual(stored.filter { $0.id == live }.map(\.body), ["Check staging"])
        XCTAssertEqual(stored.filter { $0.imported == true }.map(\.id), [earlier])
        let unread = try f.hub.repository.latestMessages(for: f.jeeves, in: copy.id)
        XCTAssertEqual(unread.filter { $0.message.author == .user }.map(\.message.id), [live])
    }
}
