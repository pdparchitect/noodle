// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubCore
import HubWire
@testable import NoodleCore
@testable import NoodleRuntime
import NoodleToolConnections
import XCTest

/// Sharing with a Hub's bot privately from a device.
@MainActor final class HubSharesTests: XCTestCase {
    private func fixture() throws -> (bots: HubBots, repository: WorkspaceRepository, owner: HubUser, agent: AgentRecord) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-shares-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let access = HubAccess(url: root.appendingPathComponent("access.json"), personal: true)
        let owner = try XCTUnwrap(access.users.first)
        let agent = try repository.createAgent(named: "Oscar").agent
        access.setOwner(owner, ofBot: agent.id)
        let bots = HubBots(repository: repository, runtime: AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [:]), harnesses: HarnessSelection()),
                           access: access, connections: HubConnections(root: root, access: access, service: ToolConnectionService(namespace: "test"),
                                                                       tools: ToolProviderRegistry(), assignments: ToolAssignmentStore()),
                           computers: nil, browsers: nil, applets: nil, uploads: root.appendingPathComponent("Uploads"),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        return (bots, repository, owner, agent)
    }

    /// A paired device shows a pause as the Hub words it, so the reason has to change there too. What to sign in to is its owner's.
    func testADeviceIsToldWhenABotPausedOnUsageIsSignedOut() async throws {
        let hub = try TestHub(self)
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let owner = try hub.access.addUser(named: "Ada")
        hub.access.move(owner, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: owner)
        try hub.bots.start()
        hub.runtime.checkSignIn = { _ in false }
        let process = try XCTUnwrap(hub.processes().last)
        process.snapshot.phase = .failed
        process.snapshot.failure = .usageLimit
        process.snapshot.usageResetsAt = Date().addingTimeInterval(86_400)
        process.launch.onSnapshot(process.snapshot)
        XCTAssertEqual(try hub.bots.bots(for: owner).first?.pause?.summary, "Paused: usage limit reached")
        let agents = try hub.repository.loadAgents()
        hub.runtime.reconcile(agents: agents, repository: hub.repository)
        for _ in 0..<20 { await Task.yield() }
        let pause = try XCTUnwrap(hub.bots.bots(for: owner).first?.pause)
        XCTAssertEqual(pause.summary, "Paused: sign-in needed")
        XCTAssertTrue(pause.detail?.contains("Codex") == true)
        XCTAssertTrue(pause.kickable)
        let agent = try XCTUnwrap(agents.first { $0.id == bot.id })
        XCTAssertEqual(hub.bots.pause(of: agent, forOwner: false), LinkBotPause(summary: "Paused"), "A guest learns nothing of the login")
    }

    /// The Hub leaves the time to the device, which may be in another time zone, so it is said once.
    func testASuspendedBotSaysItsTimeOnce() throws {
        let (bots, _, _, agent) = try fixture()
        var suspended = agent
        suspended.suspendedUntil = Date().addingTimeInterval(3600)
        let pause = try XCTUnwrap(bots.pause(of: suspended))
        XCTAssertEqual(pause, LinkBotPause(summary: "Suspended", until: suspended.suspendedUntil,
                                           detail: "Messages wait for it until then, or until you unsuspend it."))
        XCTAssertTrue(pause.shown().hasPrefix("Suspended, resumes "), pause.shown())
        suspended.suspendedUntil = AgentRecord.indefinitely
        XCTAssertEqual(bots.pause(of: suspended), LinkBotPause(summary: "Suspended", detail: "Messages wait for it until you unsuspend it."))
        XCTAssertEqual(bots.pause(of: suspended, forOwner: false)?.shown(), "Suspended")
    }

    func testHubAndOwnerSeeLoginAndOnlyOwnersChatGetsTheNotice() throws {
        let hub = try TestHub(self)
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let owner = try hub.access.addUser(named: "Ada"), guest = try hub.access.addUser(named: "Grace")
        hub.access.move(owner, to: plan)
        hub.access.move(guest, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: owner)
        _ = try hub.bots.share(bot.id, with: [guest.id], for: owner)
        try hub.bots.start()
        defer { hub.bots.stop() }
        let log = hub.runtime.activity.log(for: bot.id)
        let first = try hub.bots.activity(of: bot.id, after: nil, for: owner)
        XCTAssertEqual(first.activityTitle, "Codex")
        let process = try XCTUnwrap(hub.processes().last)
        process.launch.onModel("reported", nil)
        log.fallbackLogin = "Codex · Work"
        let notice = "Codex is out of usage, continuing on Codex · Work"
        try XCTUnwrap(hub.runtime.onHarnessSwitch)(bot.id, notice)
        let opened = try hub.bots.activity(of: bot.id, after: nil, for: owner)
        XCTAssertEqual(opened.modelID, "reported")
        XCTAssertEqual(opened.activityTitle, "Codex · reported · Work (temporary)")
        XCTAssertEqual(opened.fallbackLogin, "Codex · Work")
        XCTAssertEqual(log.activityTitle, opened.activityTitle)
        XCTAssertEqual(log.fallbackLogin, opened.fallbackLogin)
        XCTAssertEqual(log.header(forOwner: false).activityTitle, "Codex · reported")
        XCTAssertNil(log.header(forOwner: false).fallbackLogin)
        XCTAssertThrowsError(try hub.bots.activity(of: bot.id, after: nil, for: guest))
        let chats = try hub.repository.loadConversations().filter { $0.kind == .direct && $0.participantIDs == [bot.id] }
        XCTAssertEqual(chats.count, 2)
        for chat in chats {
            let notices = try hub.repository.loadMessages(conversationID: chat.id).filter { $0.body == notice }
            XCTAssertEqual(notices.count, chat.guest == nil ? 1 : 0)
        }
        log.fallbackLogin = nil
        let back = try hub.bots.activity(of: bot.id, after: opened.revision, for: owner)
        XCTAssertGreaterThan(back.revision, opened.revision)
        XCTAssertTrue(back.lines.isEmpty)
        XCTAssertNil(back.fallbackLogin)
        XCTAssertEqual(back.activityTitle, "Codex · reported")
    }

    func testADeviceSharesAFileInPiecesAndSeesItListedWithoutItsContent() throws {
        let f = try fixture(), upload = UUID()
        try f.bots.receive(LinkSharePiece(upload: upload, offset: 0, data: Data("first-".utf8)), for: f.owner)
        XCTAssertThrowsError(try f.bots.receive(LinkSharePiece(upload: upload, offset: 99, data: Data("x".utf8)), for: f.owner))
        try f.bots.receive(LinkSharePiece(upload: upload, offset: 6, data: Data("second".utf8)), for: f.owner)
        try f.bots.share(LinkShareDraft(botID: f.agent.id, items: [.init(name: "Notes", upload: upload, filename: "n.txt"), .init(name: "KEY", secret: "s3cret-77")],
                                        expiry: .day), for: f.owner)
        let bot = try XCTUnwrap(f.bots.bots(for: f.owner).first)
        let share = try XCTUnwrap(bot.shares.first)
        XCTAssertEqual(share.state, .shared)
        XCTAssertEqual(share.items.map(\.filename), ["n.txt", nil])
        XCTAssertEqual(try f.bots.messages(in: bot.conversationID, after: 0, for: f.owner).messages.last?.share, share.id)
        XCTAssertFalse(String(decoding: LinkProtocol.encode(.bot(bot)), as: UTF8.self).contains("s3cret-77"))
        try f.bots.endShare(share.id, of: f.agent.id, for: f.owner)
        XCTAssertEqual(try f.bots.bots(for: f.owner).first?.shares.first?.state, .removed)
    }

    func testAnswersABotsRequestAndRefusesSomeoneElse() throws {
        let f = try fixture()
        let request = try f.bots.shares.request([("KEY", .secret)], reason: "To deploy", by: f.agent.id)
        let draft = LinkShareDraft(botID: f.agent.id, answering: request.id, items: [.init(name: "KEY", secret: "v")], expiry: .once)
        XCTAssertThrowsError(try f.bots.share(draft, for: HubUser(name: "Eve")))
        try f.bots.share(draft, for: f.owner)
        XCTAssertEqual(f.bots.shares.shares(of: f.agent.id).first?.state, .shared)
    }

    func testOldDeviceSharingWithoutAnEndGetsADay() throws {
        let f = try fixture()
        let wire = """
        {"version":1,"request":{"sharePrivately":{"_0":{"botID":"\(f.agent.id)","messageID":"\(UUID())",
        "items":[{"name":"KEY","secret":"v"}],"expiry":"untilRemoved"}}}}
        """
        guard case .sharePrivately(let draft) = try LinkProtocol.decode(Data(wire.utf8)).get() else { return XCTFail("Wrong request") }
        XCTAssertEqual(draft.expiry, .day)
        try f.bots.share(draft, for: f.owner)
        let share = try XCTUnwrap(f.bots.bots(for: f.owner).first?.shares.first)
        XCTAssertEqual(share.expiresAt, share.createdAt.addingTimeInterval(86_400))
        XCTAssertTrue(share.expiryText?.hasPrefix("Expires ") == true)
    }

    /// A device that got no answer sends the same again; the bot has it once.
    func testAShareSentAgainIsSharedOnce() throws {
        let f = try fixture()
        let draft = LinkShareDraft(botID: f.agent.id, items: [.init(name: "KEY", secret: "v")], expiry: .day)
        try f.bots.share(draft, for: f.owner)
        try f.bots.share(draft, for: f.owner)
        XCTAssertEqual(f.bots.shares.shares(of: f.agent.id).count, 1)
        try f.bots.share(LinkShareDraft(botID: f.agent.id, items: [.init(name: "KEY", secret: "v")], expiry: .day), for: f.owner)
        XCTAssertEqual(f.bots.shares.shares(of: f.agent.id).count, 2)
    }

    /// The new owner never gets what the old one shared, nor a request meant for them.
    func testABotGivenToSomeoneElseLeavesItsSharesBehind() throws {
        let f = try fixture(), bea = HubUser(name: "Bea")
        try f.bots.share(LinkShareDraft(botID: f.agent.id, items: [.init(name: "KEY", secret: "s3cret-88")], expiry: .day), for: f.owner)
        _ = try f.bots.shares.request([("Token", .secret)], reason: "To deploy", by: f.agent.id)
        _ = try f.bots.adminTransfer(f.agent, to: bea, with: try f.bots.adminDraft(of: f.agent))
        XCTAssertTrue(f.bots.shares.shares(of: f.agent.id).isEmpty)
    }

    func testFilesTooLargeAreRefusedAndForgotten() throws {
        let f = try fixture(), upload = UUID()
        let piece = Data(count: PrivateShareLimits.bytes)
        try f.bots.receive(LinkSharePiece(upload: upload, offset: 0, data: piece), for: f.owner)
        XCTAssertThrowsError(try f.bots.receive(LinkSharePiece(upload: upload, offset: piece.count, data: Data([1])), for: f.owner))
        XCTAssertThrowsError(try f.bots.share(LinkShareDraft(botID: f.agent.id, items: [.init(name: "Big", upload: upload, filename: "b")], expiry: .hour), for: f.owner))
    }
}
