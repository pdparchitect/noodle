// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubLink
import NoodleCore
import NoodleRuntime
import XCTest

/// Whoever runs a Hub can leave computers, browsers or noodlets out, for everyone or for the people on a plan, and bring them
/// back, without losing what else they set for them.
@MainActor final class HubOffersTests: XCTestCase {
    func testAPlanOrTheWholeHubCanLeaveOutComputersBrowsersAndNoodlets() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-offers-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let access = HubAccess(url: url)
        let ada = try access.addUser(named: "Ada")
        let bot = UUID()
        access.setOwner(ada, ofBot: bot)
        for (offer, many) in [(HubOffer.computers, "computers"), (.browsers, "browsers"), (.noodlets, "noodlets")] {
            XCTAssertTrue(access.offers(offer, to: ada), "\(many): offered until someone decides otherwise")
            XCTAssertNoThrow(try access.checkOffers(offer, to: ada))
            access.setOffers(offer, false, in: access.plans[0])
            XCTAssertFalse(access.offers(offer, to: ada), many)
            XCTAssertFalse(access.offers(offer, toBot: bot), "\(many): nor to her bots")
            XCTAssertFalse(HubAccess(url: url).offers(offer, to: ada), "\(many): kept")
            XCTAssertThrowsError(try access.checkOffers(offer, to: ada)) {
                XCTAssertEqual($0.localizedDescription, "Your plan does not include \(many).")
            }
            access.setOffers(offer, true, in: access.plans[0])
            access.setOffers(offer, false)
            XCTAssertFalse(access.offers(offer, to: ada), "\(many): the plan includes them and the Hub does not")
            XCTAssertFalse(HubAccess(url: url).offers(offer, to: ada), "\(many): kept")
            XCTAssertThrowsError(try access.checkOffers(offer, to: ada)) {
                XCTAssertEqual($0.localizedDescription, "This Noodle Hub doesn’t offer \(many) right now.")
            }
            access.setOffers(offer, true)
            XCTAssertTrue(access.offers(offer, to: ada), many)
        }
        access.setOffers(.noodlets, false, in: access.plans[0])
        XCTAssertFalse(access.streamsNoodlets(for: ada), "Without noodlets there is nothing to run on the Hub")

        let family = try access.addPlan(named: "Family")
        access.setOffers(.computers, false, in: family)
        access.setOffers(.browsers, false, in: family)
        let copy = try access.duplicate(family)
        XCTAssertFalse(copy.offersComputers)
        XCTAssertFalse(copy.offersBrowsers)
        XCTAssertTrue(copy.offersNoodlets)
        let old = #"{"id":"00000000-0000-0000-0000-00000000000A","name":"Family","harnesses":[]}"#
        let plan = try JSONDecoder().decode(HubPlan.self, from: Data(old.utf8))
        XCTAssertTrue(plan.offersComputers && plan.offersBrowsers && plan.offersNoodlets, "Plans from before include them all")
    }

    func testThePersonalMacsOwnerKeepsEverything() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-offers-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let access = HubAccess(url: url, personal: true)
        access.setOffers(.computers, false, in: access.plans[0])
        access.setOffers(.noodlets, false)
        access.setOffers(.browsers, false)
        XCTAssertTrue(access.offers(.computers, to: access.users[0]))
        XCTAssertTrue(access.offers(.browsers, to: access.users[0]))
        XCTAssertTrue(access.offers(.noodlets, to: access.users[0]))
    }

    // MARK: Bots a plan no longer lends

    private struct Lending {
        let hub: TestHub, family: HubPlan, guests: HubPlan, kai: LinkBot
        @MainActor var ada: HubUser { hub.access.users[0] }
        @MainActor var process: StandInProcess? { hub.processes().last }
        /// What the Hub does each second, once what it first sees now has lasted.
        @MainActor func check() throws {
            let agents = try hub.repository.loadAgents(), now = Date()
            hub.bots.applyPlans(agents, now: now)
            hub.bots.applyPlans(agents, now: now.addingTimeInterval(HubBots.unlentGrace))
        }
    }

    /// Ada's bot on Codex, which Family lends and Guests does not, running unless `started` says otherwise.
    private func lending(started: Bool = true, clock: TestClock? = nil) throws -> Lending {
        let hub = try TestHub(self, clock: clock), family = try hub.access.addPlan(named: "Family"), guests = try hub.access.addPlan(named: "Guests")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: family)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: family)
        let kai = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: hub.access.users[0])
        if started {
            try hub.bots.start()
            addTeardownBlock { [bots = hub.bots] in await MainActor.run { bots.stop() } }
        }
        return Lending(hub: hub, family: family, guests: guests, kai: kai)
    }

    /// Moved to a plan without its harness, a bot finishes its turn and then takes no other, whatever would wake it. Back
    /// on one that lends it, it starts by itself and reads what came meanwhile.
    func testABotItsPlanDoesNotLendTakesNoTurn() async throws {
        let f = try lending(), process = try XCTUnwrap(f.process)
        process.snapshot.phase = .working
        process.launch.onSnapshot(process.snapshot)
        f.hub.access.move(f.ada, to: f.guests)
        try f.check()
        XCTAssertTrue(process.isAlive, "It finishes what it was doing")
        process.snapshot.phase = .ready
        process.launch.onSnapshot(process.snapshot)
        XCTAssertFalse(process.isAlive)

        let agent = try XCTUnwrap(f.hub.repository.loadAgents().first)
        XCTAssertEqual(f.hub.bots.pause(of: agent)?.summary, "Paused: not in plan")
        XCTAssertEqual(f.hub.bots.pause(of: agent, forOwner: false), LinkBotPause(summary: "Paused: not in plan"))
        _ = try f.hub.bots.send("Hello?", id: UUID(), in: f.kai.conversationID, for: f.ada)

        f.hub.access.move(f.ada, to: f.family)
        try f.check()
        let again = try XCTUnwrap(f.process)
        XCTAssertFalse(again === process)
        XCTAssertTrue(again.isAlive)
        for _ in 0..<100 where again.notifications == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(again.notifications, 0, "It reads what waited")
        XCTAssertNil(f.hub.bots.pause(of: agent))
    }

    /// Whatever can start a turn reaches a bot its plan lends, and none of it one that it does not.
    func testNothingStartsATurnOfABotItsPlanDoesNotLend() async throws {
        typealias Way = @MainActor (Lending, TestClock, StandInProcess) async throws -> Void
        let ways: [(String, Way)] = [
            ("a message", { f, _, _ in _ = try f.hub.bots.send("Hello?", id: UUID(), in: f.kai.conversationID, for: f.ada) }),
            ("a planned wake-up", { f, _, process in
                process.canReceiveHeartbeat = true
                f.hub.runtime.wake(f.kai.id, note: "Look again", repository: f.hub.repository)
                for _ in 0..<15 { try await Task.sleep(for: .milliseconds(20)); f.hub.runtime.checkWakes(repository: f.hub.repository) }
            }),
            ("a heartbeat", { f, clock, process in
                process.canReceiveHeartbeat = true
                clock.now.addTimeInterval(86_400)
                f.hub.runtime.checkHeartbeats()
            }),
            ("the daily review", { f, clock, process in
                process.canReceiveHeartbeat = true
                _ = try f.hub.repository.addTask(agentID: f.kai.id, title: "Old", now: clock.now.addingTimeInterval(-5 * 86_400))
                f.hub.runtime.checkTaskReviews(repository: f.hub.repository)
                clock.now.addTimeInterval(3_600)
                f.hub.runtime.checkTaskReviews(repository: f.hub.repository)
                for _ in 0..<15 { try await Task.sleep(for: .milliseconds(20)); f.hub.runtime.checkWakes(repository: f.hub.repository) }
            }),
            ("another bot in a group", { f, _, _ in
                let agents = try f.hub.repository.loadAgents(), other = try f.hub.repository.createAgent(named: "Jeeves", harnessIdentifier: "codex").agent
                f.hub.access.setOwner(f.ada, ofBot: other.id)
                let group = try f.hub.repository.createGroup(named: "House", participantIDs: [f.kai.id, other.id], existingAgents: agents + [other])
                f.hub.bots.checkForChanges()
                _ = try f.hub.repository.sendAgentMessage(agentID: other.id, conversationID: group.id, body: "Dinner?")
                f.hub.bots.checkForChanges()
            }),
        ]
        for (name, start) in ways {
            for lends in [true, false] {
                let clock = TestClock(), f = try lending(clock: clock), process = try XCTUnwrap(f.process)
                if !lends {
                    f.hub.access.move(f.ada, to: f.guests)
                    try f.check()
                    XCTAssertFalse(process.isAlive)
                }
                let before = f.hub.processes().filter { $0.configuration.id == f.kai.id }.count
                try await start(f, clock, process)
                func reached() -> Bool {
                    let own = f.hub.processes().filter { $0.configuration.id == f.kai.id }
                    return own.count > before || own.contains { $0.woken + $0.notifications > 0 }
                }
                for _ in 0..<(lends ? 50 : 15) where !reached() { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertEqual(reached(), lends, "\(name), \(lends ? "lent" : "not lent")")
                f.hub.bots.stop()
            }
        }
    }

    /// A message that already waited for a busy bot as its plan changed starts no turn either.
    func testWhatAlreadyWaitedStartsNoTurn() async throws {
        let f = try lending(), process = try XCTUnwrap(f.process)
        process.snapshot.phase = .working
        process.launch.onSnapshot(process.snapshot)
        _ = try f.hub.bots.send("When you have a moment", id: UUID(), in: f.kai.conversationID, for: f.ada)
        f.hub.access.move(f.ada, to: f.guests)
        try f.check()
        let before = process.notifications
        process.snapshot.phase = .ready
        process.launch.onSnapshot(process.snapshot)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(process.isAlive)
        XCTAssertEqual([process.notifications, f.hub.processes().count], [before, 1])
    }

    /// A harness taken out of a plan and put back within a moment stops nobody's bot.
    func testAQuickEditStopsNobody() throws {
        let codex = HubHarness(provider: .codex, profile: nil), f = try lending(), process = try XCTUnwrap(f.process), now = Date()
        func check(_ seconds: TimeInterval) throws { f.hub.bots.applyPlans(try f.hub.repository.loadAgents(), now: now.addingTimeInterval(seconds)) }
        f.hub.access.set(codex, included: false, in: f.family)
        try check(0); try check(4)
        f.hub.access.set(codex, included: true, in: f.family)
        try check(5)
        XCTAssertTrue(process.isAlive)
        f.hub.access.set(codex, included: false, in: f.family)
        try check(6); try check(10)
        XCTAssertTrue(process.isAlive, "The moment counts anew")
        try check(11)
        XCTAssertFalse(process.isAlive)
        XCTAssertEqual(f.hub.processes().count, 1)
    }

    /// The same when the plan itself drops the harness, or only the model the bot runs on.
    func testAPlanThatDropsAHarnessOrModelStopsItsBots() throws {
        let codex = HubHarness(provider: .codex, profile: nil), f = try lending()
        func alive() throws -> Bool { try f.check(); return f.process?.isAlive == true }
        XCTAssertTrue(try alive())
        f.hub.access.set(codex, included: false, in: f.family)
        XCTAssertFalse(try alive())
        f.hub.access.set(codex, included: true, in: f.family)
        XCTAssertTrue(try alive())
        let agent = try XCTUnwrap(f.hub.repository.loadAgents().first)
        f.hub.access.setModels(["gpt-5-codex", "gpt-5"], for: codex, in: f.family)
        try f.hub.bots.changeModel(of: agent.id, to: "gpt-5")
        XCTAssertTrue(try alive())
        f.hub.access.setModels(["gpt-5-codex"], for: codex, in: f.family)
        XCTAssertFalse(try alive())
        try f.hub.bots.changeModel(of: agent.id, to: "gpt-5-codex")
        XCTAssertTrue(try alive())
    }

    /// A Hub that starts again does not start them either, and leaves other people's bots alone.
    func testABotItsPlanDoesNotLendDoesNotStartWithTheHub() throws {
        let f = try lending(started: false), bea = try f.hub.access.addUser(named: "Bea")
        f.hub.access.move(bea, to: f.family)
        _ = try f.hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "codex"), for: f.hub.access.users[1])
        f.hub.access.move(f.ada, to: f.guests)
        try f.hub.bots.start()
        defer { f.hub.bots.stop() }
        XCTAssertEqual(f.hub.processes().map(\.configuration.displayName), ["Jeeves"])
    }

    // MARK: Plans that lend no harness

    /// A plan without a harness says so as a choice, to the person and to admins, with how many bots a move would stop.
    func testAPlanCanLendNoHarness() async throws {
        let f = try lending(started: false), access = f.hub.access
        try await f.hub.start()
        let phone = try await f.hub.device("iPhone", of: f.ada)
        func status() async throws -> LinkStatus {
            guard case .status(let status) = try await phone.request(.status) else { throw LinkError("no status") }
            return status
        }
        let before = try await status()
        XCTAssertNil(before.noHarness)
        XCTAssertEqual(before.harnesses.count, 1)
        func stopping(on plan: HubPlan) throws -> [String] {
            f.hub.bots.lentBots().stopping(of: f.ada.id, on: try XCTUnwrap(access.plans.first { $0.id == plan.id })).map(\.displayName)
        }
        XCTAssertEqual(try stopping(on: f.guests), ["Kai"])
        XCTAssertEqual(try stopping(on: f.family), [])

        access.setAdmin(true, for: f.ada)
        guard case .users(let users) = try await phone.request(.users) else { return XCTFail("no users") }
        let guests = try XCTUnwrap(users.plans.first { $0.id == f.guests.id }), family = try XCTUnwrap(users.plans.first { $0.id == f.family.id })
        XCTAssertEqual(guests.noHarness, true)
        XCTAssertEqual(guests.stopsBots, [f.ada.id: 1])
        XCTAssertNil(family.noHarness)
        XCTAssertEqual(family.stopsBots, [:])

        let admin = try HubAdministration(f.hub.link, as: .hub)
        let warning = try await admin.perform(.botsStopping("ada", plan: "Guests")).message
        XCTAssertEqual(warning, "Ada's bot Kai would stop on the Guests plan, as it does not lend what it runs on. Chats stay, and messages wait until a plan lends it again.")
        let none = try await admin.perform(.botsStopping("ada", plan: "Family")).message
        XCTAssertNil(none)
        XCTAssertEqual(f.ada.plan, f.family.id, "Asking moves nobody")

        access.move(f.ada, to: f.guests)
        let after = try await status()
        XCTAssertEqual(after.noHarness, true)
        XCTAssertEqual(after.harnesses, [])
        do {
            _ = try await phone.request(.createBot(LinkBotDraft(name: "Jeeves", provider: "codex")))
            XCTFail("Made a bot")
        } catch { XCTAssertEqual((error as? LinkError)?.message, "Your plan has no harness, so bots can’t run on this Hub for you.") }
        do {
            _ = try await admin.perform(.createBot(person: "Ada", HubBotSettings(name: "Jeeves", harness: "codex")))
            XCTFail("Made a bot")
        } catch { XCTAssertEqual((error as? LinkError)?.message, "Ada's plan has no harness, so bots can't run here for them.") }
    }

    /// Which bots would stop goes by each owner's own plan: not those it does not lend now, and not archived ones.
    func testLentBotsAreThoseTheirOwnersPlansLendNow() throws {
        let f = try lending(started: false), access = f.hub.access, bea = try access.addUser(named: "Bea")
        func bot(_ name: String, of owner: HubUser, on harness: String = "codex") throws -> AgentRecord {
            let agent = try f.hub.repository.createAgent(named: name, harnessIdentifier: harness).agent
            access.setOwner(owner, ofBot: agent.id)
            return agent
        }
        access.move(bea, to: f.guests)
        _ = try bot("Held", of: bea)
        _ = try bot("Claudia", of: f.ada, on: "claude-code")
        _ = try bot("Alfred", of: f.ada)
        try f.hub.repository.setAgentArchived(true, agentID: bot("Old", of: f.ada).id)
        let guests = try XCTUnwrap(access.plans.first { $0.id == f.guests.id }), lent = f.hub.bots.lentBots()
        XCTAssertEqual(lent.stopping(of: f.ada.id, on: guests).map(\.displayName), ["Alfred", "Kai"])
        XCTAssertEqual(lent.stopping(of: bea.id, on: guests), [])
    }

    /// Someone on such a plan still talks with a bot shared with them, and brings one from their own Mac into a group.
    func testWithoutAHarnessTheRestOfTheHubIsThere() async throws {
        let f = try lending(), bea = try f.hub.access.addUser(named: "Bea")
        try await f.hub.start()
        f.hub.access.move(bea, to: f.guests)
        _ = try f.hub.bots.share(f.kai.id, with: [bea.id], for: f.ada)
        let mac = try await f.hub.device("Mac", of: bea)
        guard case .bots(let bots) = try await mac.request(.bots), let shared = bots.first else { return XCTFail("nothing shared") }
        XCTAssertEqual(shared.draft.name, "Kai")
        _ = try await mac.request(.send(LinkOutgoingMessage(conversationID: shared.conversationID, id: UUID(), body: "Hello")))
        for _ in 0..<50 where f.process?.notifications == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(f.process?.notifications ?? 0, 0)

        let own = UUID()
        guard case .hostedBot = try await mac.request(.host(.publish(id: own, LinkBotDraft(name: "Alfred", provider: "")))) else { return XCTFail("not brought") }
        guard case .group(let group) = try await mac.request(.createGroup(LinkGroupDraft(name: "House", botIDs: [own]))) else { return XCTFail("no group") }
        XCTAssertEqual(group.hostedMembers?.map(\.id), [own])
    }
}
