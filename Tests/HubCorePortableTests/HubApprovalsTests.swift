// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import NoodleCore
import NoodleRuntime
import NoodleToolConnections
import XCTest

/// Held calls of the bots an app runs through HubCore itself, as Noodle for Windows does: the person's grants reach the
/// tool broker only when the app gives them, and the person at the machine and their phone decide through one desk.
@MainActor final class HubApprovalsTests: XCTestCase {
    /// A tool built into the app that marks itself destructive, and counts what it removed.
    private final class Remover: ToolProvider, @unchecked Sendable {
        let kind = ToolProviderKind.builtIn
        let manifest = ToolProviderManifest(id: "record", title: "Record", summary: "")
        let lock = NSLock()
        var removed: [String] = []
        func tools(context: ToolCallContext) async throws -> Data {
            Data(#"{"tools":[{"name":"remove","annotations":{"readOnlyHint":false,"destructiveHint":true},"inputSchema":{"type":"object","properties":{"item":{"type":"string"}}}}]}"#.utf8)
        }
        func call(_ tool: String, arguments: Data, files: [ToolFile], context: ToolCallContext) async throws -> Data {
            let item = (try JSONSerialization.jsonObject(with: arguments) as? [String: Any])?["item"] as? String ?? ""
            lock.withLock { removed.append(item) }
            return Data(#"{"content":[{"type":"text","text":"Removed."}],"isError":false}"#.utf8)
        }
        var count: Int { lock.withLock { removed.count } }
    }

    private struct Fixture {
        let root: URL
        let repository: WorkspaceRepository
        let bots: HubBots
        let owner: HubUser
        let agent: AgentRecord
        let remover: Remover
    }

    /// One person's own bots, run here, as on a PC; `grants` given before the tools start.
    private func fixture(grants: AgentApprovalGrants? = nil) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-approvals-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let access = HubAccess(url: root.appendingPathComponent("access.json"), personal: true)
        let owner = try XCTUnwrap(access.users.first)
        let agent = try repository.createAgent(named: "Oscar").agent
        access.setOwner(owner, ofBot: agent.id)
        let tools = ToolProviderRegistry(), remover = Remover()
        try tools.register(remover)
        let bots = HubBots(repository: repository, runtime: AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [:]), harnesses: HarnessSelection()),
                           access: access, connections: HubConnections(root: root, access: access, service: ToolConnectionService(namespace: "test"),
                                                                       tools: tools, assignments: ToolAssignmentStore()),
                           computers: nil, browsers: nil, applets: nil, uploads: root.appendingPathComponent("Uploads"),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        bots.approvalGrants = grants
        try bots.startTools()
        return Fixture(root: root, repository: repository, bots: bots, owner: owner, agent: agent, remover: remover)
    }

    /// The bot's own call to the tool, through the broker's mailbox as its harness makes it.
    private func call(_ f: Fixture, item: String) async throws -> [String: Any] {
        let workspace = f.repository.directory(for: f.agent)
        let arguments = Data(#"{"item":"\#(item)","\#(AgentApproval.reasonParameter)":"Superseded"}"#.utf8)
        let data = try await Task.detached {
            try ToolBridgeClient.request(.call, provider: "record", tool: "remove", arguments: arguments, workspace: workspace,
                                         currentDirectory: workspace)
        }.value
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func isHeld(_ result: [String: Any]) -> Bool {
        (result["_meta"] as? [String: Any])?[AgentApproval.heldMarker] != nil
    }

    /// Without the app's grants, as on a Hub server, every destructive call waits for its owner.
    func testWithoutGrantsADestructiveCallWaits() async throws {
        let f = try fixture()
        let result = try await call(f, item: "E-8")
        XCTAssertTrue(isHeld(result))
        XCTAssertEqual(f.remover.count, 0)
        XCTAssertEqual(try f.repository.currentApprovals(agentID: f.agent.id).map(\.state), [.pending])
        f.bots.stop()
    }

    /// With them, a call to a tool the person approved for a while runs at once; another tool still waits.
    func testTheAppsGrantsLetACoveredCallRunAtOnce() async throws {
        let grants = AgentApprovalGrants()
        let f = try fixture(grants: grants)
        grants.grant(agent: f.agent.id, provider: "record", tool: "remove", by: "Ada", until: Date().addingTimeInterval(3600))
        let result = try await call(f, item: "E-8")
        XCTAssertFalse(isHeld(result))
        XCTAssertEqual(f.remover.removed, ["E-8"])
        let approval = try XCTUnwrap(try f.repository.currentApprovals(agentID: f.agent.id).first)
        XCTAssertEqual(approval.state, .done)
        XCTAssertEqual(approval.decidedBy, "Ada")
        grants.revokeAll(agent: f.agent.id)
        let after = try await call(f, item: "E-9")
        XCTAssertTrue(isHeld(after))
        XCTAssertEqual(f.remover.count, 1)
        f.bots.stop()
    }

    /// The person at the machine and their phone decide the same call at the same moment: it runs once, and the other
    /// is told it is being decided or was already.
    func testThePhoneAndTheMachineDecidingAtOnceRunItOnce() async throws {
        let f = try fixture()
        let desk = AgentApprovalDesk()
        desk.agent = { [agent = f.agent] id in id == agent.id ? agent : nil }
        desk.load = { [repository = f.repository] id in (try? repository.currentApprovals(agentID: id)) ?? [] }
        desk.decide = { [bots = f.bots] approval, agent, approve in
            try await bots.decideHere(approval: approval.id, of: agent.id, approve: approve, by: "Ada")
        }
        f.bots.decideElsewhere = { id, agent, approve in try await desk.settle(id, of: agent, approve: approve) }
        _ = try await call(f, item: "E-8")
        desk.reload(agent: f.agent.id)
        let held = try XCTUnwrap(desk.pending([f.agent]).first?.approval)

        async let phone: Void = f.bots.decideApproval(LinkApprovalDecision(botID: f.agent.id, approvalID: held.id, approve: true), for: f.owner)
        async let here = desk.settle(held.id, of: f.agent.id, approve: true)
        let outcomes = await [(try? phone) != nil, (try? here) != nil]
        XCTAssertEqual(outcomes.filter { $0 }.count, 1, "one decision wins")
        XCTAssertEqual(f.remover.removed, ["E-8"], "and the call runs once")
        XCTAssertEqual(try f.repository.currentApprovals(agentID: f.agent.id).first?.state, .done)
        XCTAssertTrue(desk.pending([f.agent]).isEmpty)
        f.bots.stop()
    }
}
