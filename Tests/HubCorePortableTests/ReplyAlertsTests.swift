// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubLink
import NoodleCore
import XCTest

/// Telling phones that are away through Noodle Push, here a stand-in that keeps what the Hub posted. Devices pair over
/// loopback QUIC.
@MainActor final class ReplyAlertsTests: XCTestCase {
    private actor FakePush: CallPushTransport {
        private(set) var posts: [(url: URL, body: Data)] = []
        private var reply = (status: 200, body: Data(#"{"outcome":"sent","apnsStatus":200}"#.utf8))

        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            posts.append((url, body))
            return reply
        }

        func answer(_ status: Int, _ json: String) { reply = (status, Data(json.utf8)) }
        var alerts: [PushAlertRequest] { posts.compactMap { try? JSONDecoder().decode(PushAlertRequest.self, from: $0.body) } }
    }

    private struct Fixture {
        let hub: TestHub, push: FakePush, ada: HubUser, phone: HubPairing, kai: LinkBot
    }

    private let key = Data(repeating: 9, count: 32)

    /// Ada's phone, away, and her bot; alerts are on and the phone allowed them unless `on` says otherwise.
    private func fixture(on: Bool = true) async throws -> Fixture {
        let push = FakePush(), hub = try TestHub(self, alerts: push)
        try await hub.start()
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: plan)
        let phone = try await hub.device("iPhone", of: ada)
        let kai = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: ada)
        hub.bots.checkForChanges()
        if on {
            try hub.link.setAlertsThroughPush(true)
            _ = try await phone.request(.replyPush(allow(phone)))
        }
        return Fixture(hub: hub, push: push, ada: ada, phone: phone, kai: kai)
    }

    private func allow(_ device: HubPairing, alerts: Bool = true) throws -> LinkCallPush {
        LinkCallPush(grant: try device.callGrant(sealed: Data("sealed".utf8), expiresAt: Date().addingTimeInterval(14 * 86_400), alerts: alerts), callKey: key)
    }

    private func status(_ device: HubPairing) async throws -> LinkStatus {
        guard case .status(let status) = try await device.request(.status) else { throw LinkError("no status") }
        return status
    }

    @discardableResult private func reply(_ body: String, by bot: UUID, in conversation: UUID, _ f: Fixture) throws -> UUID {
        let message = try f.hub.repository.sendAgentMessage(agentID: bot, conversationID: conversation, body: body)
        f.hub.bots.checkForChanges()
        return message.id
    }

    /// The alerts sent once `count` are there, or after a while whatever came.
    private func alerts(_ f: Fixture, reaching count: Int) async throws -> [PushAlertRequest] {
        for _ in 0..<150 where await f.push.alerts.count < count { try await Task.sleep(for: .milliseconds(20)) }
        // One too many would follow at once.
        try await Task.sleep(for: .milliseconds(120))
        return await f.push.alerts
    }

    /// Every alert so far, once the Hub had time for one it should not send.
    private func settled(_ f: Fixture) async throws -> [PushAlertRequest] {
        try await Task.sleep(for: .milliseconds(400))
        return await f.push.alerts
    }

    private func opened(_ alert: PushAlertRequest) throws -> LinkAlert {
        try XCTUnwrap(LinkAlert.open(alert.blob, id: alert.id, with: key))
    }

    /// A reply alerts the phone that is away with what only it can read, and no device that follows the Hub.
    func testAReplyAlertsAPhoneThatIsAway() async throws {
        let f = try await fixture(), mac = try await f.hub.device("Mac", of: f.ada)
        _ = try await mac.request(.replyPush(allow(mac)))
        let events = try await mac.subscribe()
        let following = Task { for try await _ in events {} }
        addTeardownBlock { following.cancel() }
        _ = try await mac.request(.status)
        let message = try reply("The bread is ready.", by: f.kai.id, in: f.kai.conversationID, f)
        let sent = try await alerts(f, reaching: 1)
        XCTAssertEqual(sent.count, 1)
        let alert = try XCTUnwrap(sent.first), about = try opened(alert)
        XCTAssertTrue(alert.hasValidSignature)
        XCTAssertTrue(alert.grant.hasValidSignature)
        XCTAssertEqual(alert.grant, f.hub.access.devices.first { $0.name == "iPhone" }?.replyPush?.grant)
        XCTAssertEqual([about.conversationID, about.messageID], [f.kai.conversationID, message])
        XCTAssertEqual(about.kind, .reply)
        XCTAssertEqual(alert.secondsLeft, 86_400)
        let post = try await XCTUnwrapAsync(f.push.posts.first)
        XCTAssertEqual(post.url.absoluteString, "https://push.usenoodle.app/v1/alert")
        let text = String(decoding: post.body, as: UTF8.self)
        for secret in ["bread", "Kai", "Ada", f.kai.conversationID.uuidString, message.uuidString] { XCTAssertFalse(text.contains(secret), secret) }
        XCTAssertNil(LinkAlert.open(alert.blob, id: UUID(), with: key), "Bound to its alert")

        // The next one of this chat replaces it; another chat's does not.
        let jeeves = try f.hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "codex"), for: f.ada)
        f.hub.bots.checkForChanges()
        try reply("And the butter.", by: f.kai.id, in: f.kai.conversationID, f)
        _ = try await alerts(f, reaching: 2)
        try reply("Good evening.", by: jeeves.id, in: jeeves.conversationID, f)
        let all = try await alerts(f, reaching: 3)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all[0].collapse, all[1].collapse)
        XCTAssertNotEqual(all[0].collapse, all[2].collapse)
        XCTAssertNotEqual(all[0].id, all[1].id)
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }

    /// Off until the Hub's admin turns it on: nothing is offered, taken or sent, and what waited before is not news after.
    func testNothingIsSentUntilItIsTurnedOn() async throws {
        let f = try await fixture(on: false)
        let before = try await status(f.phone)
        XCTAssertNil(before.repliesThroughPush)
        do { _ = try await f.phone.request(.replyPush(allow(f.phone))); XCTFail("Taken while off") } catch {}
        try reply("One", by: f.kai.id, in: f.kai.conversationID, f)
        try f.hub.link.setAlertsThroughPush(true)
        let offered = try await status(f.phone)
        XCTAssertEqual(offered.repliesThroughPush, true)
        XCTAssertNil(offered.replyPushExpiresAt)
        do { _ = try await f.phone.request(.replyPush(allow(f.phone, alerts: false))); XCTFail("A grant for calls") } catch {}
        _ = try await f.phone.request(.replyPush(allow(f.phone)))
        let allowed = try await status(f.phone)
        XCTAssertNotNil(allowed.replyPushExpiresAt)
        f.hub.bots.checkForChanges()
        let quiet = try await settled(f)
        XCTAssertEqual(quiet.count, 0, "The old reply is not news")
        let two = try reply("Two", by: f.kai.id, in: f.kai.conversationID, f)
        let sent = try await alerts(f, reaching: 1)
        XCTAssertEqual(try sent.map { try opened($0).messageID }, [two], "The first after it was turned on is")
        let kept = try String(contentsOf: f.hub.root.appendingPathComponent("Link/link.json"), encoding: .utf8)
        XCTAssertTrue(kept.contains("\"alerts\":true"), "It stays on when the Hub starts again")

        try f.hub.link.setAlertsThroughPush(false)
        XCTAssertNil(f.hub.access.devices.first?.replyPush, "Off, it forgets what the phone allowed")
        try reply("Three", by: f.kai.id, in: f.kai.conversationID, f)
        let after = try await settled(f)
        XCTAssertEqual(after.count, 1)
    }

    /// A server that starts again tells of the first reply in every chat after that, and of nothing that waited.
    func testTheFirstReplyAfterAStartAlerts() async throws {
        let push = FakePush(), hub = try TestHub(self, alerts: push), ada = try hub.access.addUser(named: "Ada")
        try hub.link.setAlertsThroughPush(true)
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        hub.access.move(ada, to: plan)
        let kai = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: ada)
        // There before the server looked for the first time: nothing seen is remembered from before it started.
        _ = try hub.repository.sendAgentMessage(agentID: kai.id, conversationID: kai.conversationID, body: "From before")
        XCTAssertFalse(hub.bots.hasChecked)
        try await hub.start()
        let phone = try await hub.device("iPhone", of: ada)
        _ = try await phone.request(.replyPush(allow(phone)))
        let f = Fixture(hub: hub, push: push, ada: ada, phone: phone, kai: kai)
        hub.bots.checkForChanges()
        let quiet = try await settled(f)
        XCTAssertEqual(quiet.count, 0)
        let first = try reply("After", by: kai.id, in: kai.conversationID, f)
        let sent = try await alerts(f, reaching: 1)
        XCTAssertEqual(try sent.map { try opened($0).messageID }, [first])
    }

    /// In a chat made while the server runs, a bot that speaks first is heard too, but not what an imported one brings.
    func testTheFirstReplyInANewChatAlerts() async throws {
        let f = try await fixture(), jeeves = try f.hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "codex"), for: f.ada)
        let hello = try reply("Good evening, I am new here.", by: jeeves.id, in: jeeves.conversationID, f)
        let sent = try await alerts(f, reaching: 1)
        XCTAssertEqual(try sent.map { try opened($0).messageID }, [hello])

        let old = try f.hub.bots.create(LinkBotDraft(name: "Alfred", provider: "codex"), for: f.ada)
        _ = try f.hub.repository.sendAgentMessage(agentID: old.id, conversationID: old.conversationID, body: "Long ago", now: Date().addingTimeInterval(-3_600))
        f.hub.bots.checkForChanges()
        let quiet = try await settled(f)
        XCTAssertEqual(quiet.count, 1)
    }

    /// Muted groups stay silent, and Mentions Only alerts about the reply that names the person, not the last one.
    func testGroupsNotifyAsTheirPersonChose() async throws {
        let f = try await fixture(), phone = f.phone
        guard case .group(let group) = try await phone.request(.createGroup(LinkGroupDraft(name: "Work", botIDs: [f.kai.id]))) else { return XCTFail("no group") }
        f.hub.bots.checkForChanges()
        _ = try await phone.request(.setNotifications(LinkNotificationsChange(conversationID: group.id, notifications: .mentions)))
        try reply("Nothing for you.", by: f.kai.id, in: group.id, f)
        let quiet = try await settled(f)
        XCTAssertEqual(quiet.count, 0)
        let named = try f.hub.repository.sendAgentMessage(agentID: f.kai.id, conversationID: group.id, body: "@Ada, look.").id
        try reply("Nothing again.", by: f.kai.id, in: group.id, f)
        let sent = try await alerts(f, reaching: 1)
        XCTAssertEqual(try sent.map { try opened($0).messageID }, [named])
        _ = try await phone.request(.setNotifications(LinkNotificationsChange(conversationID: group.id, notifications: .muted)))
        try reply("@Ada, again.", by: f.kai.id, in: group.id, f)
        let muted = try await settled(f)
        XCTAssertEqual(muted.count, 1)
    }

    /// Read on another device before the alert goes, a reply alerts nobody.
    func testAReplyReadElsewhereAlertsNobody() async throws {
        let f = try await fixture(), mac = try await f.hub.device("Mac", of: f.ada)
        let message = try f.hub.repository.sendAgentMessage(agentID: f.kai.id, conversationID: f.kai.conversationID, body: "Hello").id
        _ = try await mac.request(.markRead(LinkReadMark(conversationID: f.kai.conversationID, messageID: message)))
        f.hub.bots.checkForChanges()
        let sent = try await settled(f)
        XCTAssertEqual(sent.count, 0)
    }

    /// Someone a bot is shared with hears of replies to them alone, and never of what waits for its owner.
    func testAlertsGoToWhomTheyAreFor() async throws {
        let f = try await fixture(), grace = try f.hub.access.addUser(named: "Grace")
        let gracesPhone = try await f.hub.device("Grace", of: grace)
        _ = try await gracesPhone.request(.replyPush(allow(gracesPhone)))
        _ = try f.hub.bots.share(f.kai.id, with: [grace.id], for: f.ada)
        f.hub.bots.checkForChanges()
        let hers = try XCTUnwrap(f.hub.bots.bots(for: grace).first)
        try reply("For Grace.", by: f.kai.id, in: hers.conversationID, f)
        let sent = try await alerts(f, reaching: 1)
        XCTAssertEqual(sent.map(\.grant.deviceKey), [try XCTUnwrap(f.hub.access.devices.first { $0.name == "Grace" }).key.x963])

        // A question from a bot on Ada's Mac is hers.
        let mac = try await f.hub.device("Mac", of: f.ada), bot = UUID()
        _ = try await mac.request(.host(.publish(id: bot, LinkBotDraft(name: "Alfred", provider: ""))))
        _ = try await mac.request(.shareBot(id: bot, people: [grace.id]))
        let events = try await mac.subscribe()
        let following = Task { for try await _ in events {} }
        addTeardownBlock { following.cancel() }
        _ = try await mac.request(.status)
        let camera = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "Camera", macOnly: false)
        _ = try await mac.request(.host(.questions([LinkHostedQuestion(botID: bot, question: camera)])))
        let both = try await alerts(f, reaching: 2)
        XCTAssertEqual(both.count, 2)
        let held = try opened(try XCTUnwrap(both.last))
        XCTAssertEqual(held.kind, .held)
        XCTAssertEqual(held.conversationID, camera.id)
        XCTAssertEqual(both.last?.grant.deviceKey, f.hub.access.devices.first { $0.name == "iPhone" }?.key.x963)

        f.hub.access.setSuspended(true, for: grace)
        try reply("Still there?", by: f.kai.id, in: hers.conversationID, f)
        let suspended = try await settled(f)
        XCTAssertEqual(suspended.count, 2)
    }

    /// A bot that stands still until someone signs in alerts its owner alone, once, however many stop with it.
    func testAMissingSignInAlertsTheOwnerOnce() async throws {
        let f = try await fixture(), grace = try f.hub.access.addUser(named: "Grace")
        let gracesPhone = try await f.hub.device("Grace", of: grace)
        _ = try await gracesPhone.request(.replyPush(allow(gracesPhone)))
        _ = try f.hub.bots.share(f.kai.id, with: [grace.id], for: f.ada)
        _ = try f.hub.bots.create(LinkBotDraft(name: "Jeeves", provider: "codex"), for: f.ada)
        try f.hub.bots.start()
        defer { f.hub.bots.stop() }
        let processes = f.hub.processes()
        XCTAssertEqual(Set(processes.map(\.configuration.displayName)), ["Kai", "Jeeves"])
        func signOut(_ name: String) throws {
            let process = try XCTUnwrap(processes.last { $0.configuration.displayName == name })
            process.snapshot.phase = .failed
            process.snapshot.failure = .authenticationRequired
            process.launch.onSnapshot(process.snapshot)
        }
        try signOut("Kai")
        try signOut("Kai")
        _ = try await alerts(f, reaching: 1)
        try signOut("Jeeves")
        let sent = try await settled(f)
        XCTAssertEqual(sent.count, 1)
        let about = try opened(try XCTUnwrap(sent.first))
        XCTAssertEqual(about.kind, .signIn)
        XCTAssertEqual(about.conversationID, f.kai.conversationID)
        XCTAssertNil(about.messageID)
        XCTAssertEqual(sent.first?.grant.deviceKey, f.hub.access.devices.first { $0.name == "iPhone" }?.key.x963)
    }

    /// A grant Push says ended, as when the phone left the Hub, is forgotten; a passing failure keeps it.
    func testAGrantThatEndedIsForgotten() async throws {
        let f = try await fixture()
        await f.push.answer(503, #"{"outcome":"failed","reason":"apnsUnreachable"}"#)
        try reply("One", by: f.kai.id, in: f.kai.conversationID, f)
        _ = try await alerts(f, reaching: 1)
        XCTAssertNotNil(f.hub.access.devices.first?.replyPush)
        await f.push.answer(403, #"{"outcome":"grantExpired","reason":"revoked"}"#)
        try reply("Two", by: f.kai.id, in: f.kai.conversationID, f)
        _ = try await alerts(f, reaching: 2)
        XCTAssertNil(f.hub.access.devices.first?.replyPush)
        try reply("Three", by: f.kai.id, in: f.kai.conversationID, f)
        let sent = try await settled(f)
        XCTAssertEqual(sent.count, 2)
    }

    /// A Hub with iCloud tells its devices through that, and a phone never hears of one reply twice.
    func testAHubWithICloudDoesNotUseNoodlePush() throws {
        struct ICloud: HubPushPublisher {
            func publish(topic: String, conversation: UUID, unread: Int) async throws {}
            func withdraw(topic: String, conversation: UUID) async throws {}
        }
        let hub = try TestHub(self, pushes: ICloud(), alerts: FakePush())
        XCTAssertFalse(hub.link.canAlertThroughPush)
        XCTAssertThrowsError(try hub.link.setAlertsThroughPush(true))
    }

    /// Only the Hub's own admin turns it on, and it says what Noodle Push gets to see.
    func testTheAdminTurnsItOnAndHearsHowItIs() async throws {
        let f = try await fixture(on: false)
        let admin = try HubAdministration(f.hub.link, as: .hub)
        let off = try await admin.perform(.alerts(nil)).message
        XCTAssertEqual(off, "Alerts for sleeping phones are off. Turn them on with: noodlectl alerts on")
        let on = try await admin.perform(.alerts(true)).message
        XCTAssertTrue(on?.hasPrefix("Alerts for sleeping phones are on. Each phone joins") == true && on?.contains("not who wrote or what") == true, on ?? "")
        _ = try await f.phone.request(.replyPush(allow(f.phone)))
        let one = try await admin.perform(.alerts(nil)).message
        XCTAssertEqual(one, "Alerts for sleeping phones are on. 1 phone takes them.")
        f.hub.access.setAdmin(true, for: f.ada)
        do { _ = try await HubAdministration(f.hub.link, as: .admin(f.ada.id)).perform(.alerts(false)); XCTFail("An admin's device") } catch {}
    }

    /// A phone keeps the words the alert came with when a newer Hub tells of something it does not know.
    func testAKindThePhoneDoesNotKnowReadsAsNone() throws {
        let json = #"{"kind":"parade","conversationID":"\#(UUID().uuidString)","expiresAt":9}"#
        XCTAssertNil(try JSONDecoder().decode(LinkAlert.self, from: Data(json.utf8)).kind)
    }
}
