// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import HubLink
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

    func testOnlyOptedInHostsAdvertiseAndAcceptToolRequests() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = WorkspaceRepository(rootURL: root)
        let hub = WorkspaceRepository(rootURL: root, handlesToolRequests: true)
        let bot = try local.createAgent(named: "Ada").agent
        let workspace = local.directory(for: bot)
        let prefix = ["messenger", "--agent-directory", workspace.path]
        let commands = [["--request-tool", "Airtable", "--reason", "Read"], ["--list-tool-requests"],
                        ["--withdraw-tool-request", UUID().uuidString]]
        for repo in [local, hub, local] {
            _ = try repo.synchronizeAgentWorkspace(bot)
            let broker = MessengerBroker(repository: repo)
            broker.refusingPosts = { _ in "No posting in this conversation." }
            try broker.start(agents: [bot])
            defer { broker.stop() }
            let guide = try String(contentsOf: workspace.appendingPathComponent(".agents/skills/messenger/SKILL.md"), encoding: .utf8)
            let help = MessengerCLI.run(arguments: prefix + ["--help"]).standardOutput
            for text in [guide, help] {
                XCTAssertTrue(text.contains("--list-tool-catalogue"))
                XCTAssertEqual(text.contains("suggest the person turn it on if it is available or give it to you otherwise"), !repo.handlesToolRequests)
                XCTAssertEqual(text.contains("or use --request-tool"), repo.handlesToolRequests)
                for command in commands { XCTAssertEqual(text.contains(command[0]), repo.handlesToolRequests) }
            }
            if repo.handlesToolRequests {
                XCTAssertEqual(MessengerCLI.run(arguments: prefix + commands[1]).exitCode, 0)
            } else {
                for command in commands + [commands[0] + ["--conversation", UUID().uuidString]] {
                    let result = MessengerCLI.run(arguments: prefix + command)
                    XCTAssertEqual(result.exitCode, 2)
                    XCTAssertEqual(result.standardError, "messenger: Tool requests are not available here.\n")
                }
                XCTAssertTrue(try repo.toolRequests(agentID: bot.id).isEmpty)
            }
        }
    }

    func testCommandsExpiryWithdrawalAndCooldown() throws {
        let hub = try TestHub(self), repo = hub.repository
        let bot = try repo.createAgent(named: "Ada").agent
        let other = try repo.createAgent(named: "Grace").agent
        let broker = MessengerBroker(repository: repo)
        try broker.start(agents: [bot])
        defer { broker.stop() }
        func run(_ args: [String]) -> MessengerCommandResult {
            MessengerCLI.run(arguments: ["messenger", "--agent-directory", repo.directory(for: bot).path] + args)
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

    func testThreeWaitingPerBotEvenWhenUserRequestedAndExpiryFreesOneSlot() throws {
        let repo = try TestHub(self).repository
        let first = try repo.createAgent(named: "Ada").agent.id
        let second = try repo.createAgent(named: "Bea").agent.id
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func ask(_ name: String, bot: UUID, after seconds: TimeInterval, requested: Bool = false) throws -> ToolRequest {
            try repo.requestTool(agentID: bot, name: name, reason: "Read", userRequested: requested, now: start.addingTimeInterval(seconds))
        }
        let original = try ask("Airtable", bot: first, after: 0)
        _ = try ask("AgentMail", bot: first, after: 10)
        _ = try ask("Amplitude", bot: first, after: 20)
        XCTAssertEqual(try ask("airtable", bot: first, after: 25, requested: true).id, original.id)
        for requested in [false, true] {
            XCTAssertThrowsError(try ask("Apify", bot: first, after: 30, requested: requested)) {
                XCTAssertTrue($0.localizedDescription.contains("three waiting"))
            }
        }
        XCTAssertEqual(try repo.loadMessages(conversationID: original.conversationID).filter { $0.toolRequest != nil }.count, 3)
        XCTAssertEqual(try ask("Apify", bot: second, after: 30).state, .waiting)
        XCTAssertEqual(try ask("Apify", bot: first, after: 86400).state, .waiting)
        let states = try repo.toolRequests(agentID: first, now: original.expiresAt).map(\.state)
        XCTAssertEqual(states, [.expired, .waiting, .waiting, .waiting])
        XCTAssertThrowsError(try ask("Airtable", bot: first, after: 86401, requested: true))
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

    func testGroupRequestOverHubLinkAndDeclineWake() async throws {
        let hub = try TestHub(self), repo = hub.repository
        try await hub.start()
        let owner = try hub.access.addUser(named: "Owner"), other = try hub.access.addUser(named: "Other")
        let device = try await hub.device("Phone", of: owner), stranger = try await hub.device("Other", of: other)
        let bot = try repo.createAgent(named: "Ada").agent
        let second = try repo.createAgent(named: "Bea").agent
        hub.access.setOwner(owner, ofBot: bot.id)
        hub.access.setOwner(owner, ofBot: second.id)
        let group = try repo.createGroup(named: "Orders", participantIDs: [bot.id, second.id], existingAgents: [bot, second])
        let original = ToolCatalog.entries
        let tool = ToolDefinition(id: UUID().uuidString, name: "Orders", summary: "Stock", defaultInstructions: "",
                                  iconName: "orders", configuration: .connection(.init(endpoint: URL(string: "https://example.org/mcp")!,
                                                                                       tokenHeader: "Authorization")))
        ToolCatalog.use(original + [tool])
        defer { ToolCatalog.use(original) }
        let request = try repo.requestTool(agentID: bot.id, name: tool.name, reason: "Read", conversationID: group.id)
        let options = LinkRequest.toolRequestOptions(botID: bot.id, requestID: request.id)
        let decline = LinkRequest.answerToolRequest(botID: bot.id, requestID: request.id, connectionID: nil)
        for attempt in [options, decline] {
            do { _ = try await stranger.request(attempt); XCTFail("Only the owner may choose") }
            catch { XCTAssertTrue(error.localizedDescription.contains("your bots")) }
        }
        guard case .toolRequestOptions(let menu) = try await device.request(options) else { return XCTFail("No menu") }
        XCTAssertNil(menu.preset)
        XCTAssertNotNil(menu.setupHint)
        guard case .done = try await device.request(decline) else { return XCTFail("No answer") }
        guard case .messages(let page) = try await device.request(.messages(conversationID: group.id, after: 0))
        else { return XCTFail("No group") }
        XCTAssertEqual(page.messages.first { $0.id == request.id }?.toolRequest?.state, .declined)
        for _ in 0..<100 {
            if try repo.readWakeSchedule(agentID: bot.id).hasUnread { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let decision = try XCTUnwrap(repo.toolRequests(agentID: bot.id).first)
        XCTAssertEqual(try repo.listWakes(agentID: bot.id).due.map(\.note), [decision.outcomeNote])
        XCTAssertTrue(try repo.listWakes(agentID: second.id).due.isEmpty)
    }

    func testCancelledSignInLeavesCardOpenAndSettingsGrantsOnlyOneBot() async throws {
        let hub = try TestHub(self), repo = hub.repository
        let owner = try hub.access.addUser(named: "Owner")
        let id = try repo.createAgent(named: "Ada").agent.id
        let other = try repo.createAgent(named: "Bea").agent.id
        hub.access.setOwner(owner, ofBot: id)
        hub.access.setOwner(owner, ofBot: other)
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.name == "Airtable" })
        let request = try repo.requestTool(agentID: id, name: tool.name, reason: "Read")
        let another = try repo.requestTool(agentID: other, name: tool.name, reason: "Review")
        var connection = try tool.makeConnection(name: "Work")
        try hub.connections.add(connection, for: owner)
        hub.connections.signInFlow = { _, _, _ in throw CancellationError() }
        var ended = false
        hub.connections.onSignInEnded = { _ in ended = true }
        try hub.connections.signIn(connection.id, redirect: URL(string: "https://example.org/")!, for: owner) { _ in false }
        for _ in 0..<100 where !ended { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ended)
        XCTAssertEqual(try repo.toolRequests(agentID: id).first?.state, .waiting)
        XCTAssertTrue(hub.connections.assigned(to: id, for: owner).isEmpty)
        connection.open = true
        try hub.connections.store.signedIn(connection, icon: nil)
        try hub.connections.assign([connection.id], to: id, for: owner)
        for _ in 0..<100 {
            if try repo.readWakeSchedule(agentID: id).hasUnread { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let messages = try repo.loadMessages(conversationID: request.conversationID)
        let result = try XCTUnwrap(messages.first { $0.id == request.id }?.toolRequest)
        XCTAssertEqual(result.state, .connected)
        XCTAssertEqual(try repo.listWakes(agentID: id).due.map(\.note), [result.outcomeNote])
        XCTAssertEqual(try repo.toolRequests(agentID: other).first?.id, another.id)
        XCTAssertEqual(try repo.toolRequests(agentID: other).first?.state, .waiting)
        XCTAssertTrue(hub.connections.assigned(to: other, for: owner).isEmpty)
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
