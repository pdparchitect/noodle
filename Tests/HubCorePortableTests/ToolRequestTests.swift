// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import NoodleCore
import XCTest

@MainActor final class ToolRequestTests: XCTestCase {
    private struct Blocked: OrganisationPolicy {
        func allows(_ action: OrganisationAction) -> Bool {
            if case .toolConnection = action { return false }
            return true
        }
        func value(of setting: OrganisationSetting) -> Bool? { nil }
        var rules: [OrganisationRule] { [] }
    }

    func testCommandsExpiryWithdrawalAndCooldown() throws {
        let hub = try TestHub(self), repo = hub.repository
        let bot = try repo.createAgent(named: "Ada").agent
        let other = try repo.createAgent(named: "Grace").agent
        func run(_ args: [String]) -> MessengerCommandResult {
            MessengerCLI.runDirect(arguments: ["messenger", "--agent-directory", repo.directory(for: bot).path] + args)
        }
        let args = ["--request-tool", "Airtable", "--reason", "Read\nthe table"]
        XCTAssertEqual(run(args).exitCode, 0)
        let first = try XCTUnwrap(repo.toolRequests(agentID: bot.id).first)
        XCTAssertEqual(first.reason, "Read the table")
        XCTAssertEqual(run(args + ["--user-requested"]).exitCode, 0)
        XCTAssertEqual(try repo.toolRequests(agentID: bot.id).count, 1)
        XCTAssertTrue(run(["--list-tool-requests"]).standardOutput.contains(first.id.uuidString))
        XCTAssertTrue(try repo.toolRequests(agentID: other.id).isEmpty)
        XCTAssertThrowsError(try repo.withdrawToolRequest(agentID: other.id, requestID: first.id))
        let card = try XCTUnwrap(repo.loadMessages(conversationID: first.conversationID).first { $0.id == first.id })
        XCTAssertTrue(card.body.contains("Airtable"))
        XCTAssertTrue(card.body.contains(first.reason))
        try repo.answerToolRequest(agentID: bot.id, requestID: first.id, connectionID: nil) { _, _ in XCTFail() }
        XCTAssertTrue(run(args).standardError.contains("24 hours"))
        XCTAssertEqual(run(args + ["--user-requested"]).exitCode, 0)
        let next = try XCTUnwrap(repo.toolRequests(agentID: bot.id).last)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(run(["--withdraw-tool-request", next.id.uuidString]).exitCode, 0)
        XCTAssertEqual(try repo.toolRequests(agentID: bot.id).last?.state, .withdrawn)
        XCTAssertTrue(run(args).standardError.contains("Not Now"))
        let later = try repo.requestTool(agentID: bot.id, name: "Airtable", reason: "Read", now: Date().addingTimeInterval(86401))
        XCTAssertEqual(later.expiresAt.timeIntervalSince(later.createdAt), 86400)
        XCTAssertThrowsError(try repo.answerToolRequest(agentID: bot.id, requestID: later.id, connectionID: nil, now: later.expiresAt) { _, _ in XCTFail() })
        XCTAssertEqual(try repo.toolRequests(agentID: bot.id).last?.state, .expired)
        let prior = Organisation.policy
        defer { Organisation.enforce(prior) }
        Organisation.enforce(Blocked())
        XCTAssertTrue(run(args + ["--user-requested"]).standardError.contains("organisation"))
    }

    func testSharedCardOnlyOwnerMayChooseCurrentReadyConnection() async throws {
        let hub = try TestHub(self), repo = hub.repository
        let plan = try hub.access.addPlan(named: "Family")
        hub.access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let owner = try hub.access.addUser(named: "Ada"), guest = try hub.access.addUser(named: "Grace")
        hub.access.move(owner, to: plan)
        hub.access.move(guest, to: plan)
        let bot = try hub.bots.create(LinkBotDraft(name: "Kai", provider: "codex"), for: owner)
        _ = try hub.bots.share(bot.id, with: [guest.id], for: owner)
        let chat = try XCTUnwrap(repo.loadConversations().first { $0.guest?.id == guest.id })
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.name == "Airtable" })
        let request = try repo.requestTool(agentID: bot.id, name: tool.name, reason: "Check orders", conversationID: chat.id)
        func options() throws -> LinkToolRequestOptions {
            try hub.bots.toolRequestOptions(botID: bot.id, requestID: request.id, for: owner)
        }
        func add(_ name: String, _ person: HubUser, open: Bool = true) throws -> UUID {
            var connection = try tool.makeConnection(name: name)
            connection.open = open
            return try hub.connections.add(connection, for: person).id
        }
        func choose(_ id: UUID?, _ user: HubUser) throws {
            try hub.bots.answerToolRequest(botID: bot.id, requestID: request.id, connectionID: id, for: user)
        }
        XCTAssertTrue(try options().choices.isEmpty)
        XCTAssertEqual(try options().preset?.id, tool.id)
        XCTAssertThrowsError(try hub.bots.toolRequestOptions(botID: bot.id, requestID: request.id, for: guest))
        XCTAssertThrowsError(try choose(nil, guest))
        let personal = try add("Personal", owner), foreign = try add("Foreign", guest)
        let offline = try add("Offline", owner, open: false)
        await hub.connections.store.readSignIns()
        XCTAssertEqual(try options().choices.map(\.id), [personal])
        XCTAssertThrowsError(try choose(foreign, owner))
        XCTAssertThrowsError(try choose(offline, owner))
        let work = try add("Private Work", owner)
        await hub.connections.store.readSignIns()
        XCTAssertEqual(Set(try options().choices.map(\.id)), [personal, work])
        try hub.connections.remove(personal, for: owner)
        XCTAssertThrowsError(try choose(personal, owner))
        XCTAssertEqual(try repo.toolRequests(agentID: bot.id).first?.state, .waiting)
        try choose(work, owner)
        XCTAssertThrowsError(try choose(work, owner))
        XCTAssertEqual(hub.connections.assigned(to: bot.id, for: owner), [work])
        XCTAssertEqual(try options().connectionName, "Private Work")
        XCTAssertThrowsError(try hub.bots.toolRequestOptions(botID: bot.id, requestID: request.id, for: guest))
        for conversation in try repo.loadConversations().filter({ $0.participantIDs == [bot.id] }) {
            let card = try XCTUnwrap(repo.loadMessages(conversationID: conversation.id).first { $0.id == request.id })
            XCTAssertEqual(card.toolRequest?.state, .connected)
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(card), as: UTF8.self).contains("Private Work"))
        }
        let output = MessengerCLI.perform(.listToolRequests, repository: repo, agentID: bot.id).standardOutput
        XCTAssertFalse(output.contains("Private Work"))
        XCTAssertFalse(output.contains(work.uuidString))
    }

    func testSettingsGrantAndPolicyChangedWhileOpen() throws {
        let hub = try TestHub(self), repo = hub.repository
        let id = try repo.createAgent(named: "Ada").agent.id
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.name == "Airtable" })
        let connection = try tool.makeConnection(name: "Work")
        let request = try repo.requestTool(agentID: id, name: tool.name, reason: "Read")
        var registry = ToolConnectionRegistry()
        registry.connections = [connection]
        try registry.save(root: repo.rootURL)
        let prior = Organisation.policy
        Organisation.enforce(Blocked())
        XCTAssertThrowsError(try repo.answerToolRequest(agentID: id, requestID: request.id, connectionID: connection.id) { _, _ in XCTFail() })
        Organisation.enforce(prior)
        try registry.assign([connection.id], to: id)
        try registry.save(root: repo.rootURL)
        XCTAssertEqual(try repo.reconcileToolRequests(agentID: id).map(\.state), [.connected])
        XCTAssertEqual(try repo.reconcileToolRequests(agentID: id), [])
        let response = MessengerCLI.perform(.requestTool(tool.name, reason: "Read", conversationID: nil, userRequested: true),
                                            repository: repo, agentID: id)
        XCTAssertTrue(response.standardError.contains("already have"))
        XCTAssertEqual(try repo.toolRequests(agentID: id).count, 1)
    }
}
