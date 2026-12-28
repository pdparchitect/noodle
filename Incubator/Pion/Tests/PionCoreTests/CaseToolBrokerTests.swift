// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// The case tool as agents reach it: through Noodle's tool broker, from an agent's own workspace.
final class CaseToolBrokerTests: XCTestCase {
    private var root: URL!
    private var broker: ToolBridgeBroker?

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CaseToolBrokerTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        broker?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func call(_ tool: String, _ arguments: [String: Any], as workspace: URL) async throws -> String {
        let data = try JSONSerialization.data(withJSONObject: arguments)
        let result = try await Task.detached {
            try ToolBridgeClient.request(.call, provider: "case", tool: tool, arguments: data, workspace: workspace, currentDirectory: workspace)
        }.value
        let object = try JSONSerialization.jsonObject(with: result) as? [String: Any]
        return ((object?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }

    func testAnUnrelatedSignalGetsItsOwnInvestigationRatherThanOneTheAgentIsIn() async throws {
        let provider = CaseToolProvider(store: PionStore(root: root), leadOf: { _ in nil }, open: { _, _ in
            throw CaseError("Not opened in this test.")
        }, agentName: { _ in nil })
        let instructions = provider.manifest.instructions
        XCTAssertTrue(instructions.contains("Never add an unrelated alert or report to an Investigation"))
        let context = ToolCallContext(agentID: UUID(), workspace: root)
        let data = try await provider.tools(context: context)
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])["tools"] as? [[String: Any]]
        let open = try XCTUnwrap(tools?.first { $0["name"] as? String == "open" })
        XCTAssertTrue((open["description"] as? String ?? "").contains("unrelated to every Investigation you are in"))
    }

    func testAnAgentRecordsInItsInvestigationAndIsRefusedAnyOther() async throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Pion", isDirectory: true))
        let store = PionStore(root: root.appendingPathComponent("Store", isDirectory: true))
        let member = try repository.createAgent(named: "Margot").agent
        let outsider = try repository.createAgent(named: "Theo").agent
        let agents = try repository.loadAgents()
        let group = try repository.createGroup(named: "INV-0001 Beacon", participantIDs: [member.id], existingAgents: agents,
                                               leadID: member.id)
        let investigation = try store.open(id: group.id, title: "Beacon", objective: "", champion: "Avery")
        let registry = ToolProviderRegistry()
        try registry.register(CaseToolProvider(store: store, leadOf: { id in
            (try? repository.loadConversations())?.first { $0.id == id }?.lead
        }) { id in agents.first { $0.id == id }?.displayName })
        let broker = ToolBridgeBroker(registry: registry, host: .repository(repository) { _ in .none }) { _ in .none }
        self.broker = broker
        try broker.start(agents: agents.map { ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0)) })

        let id = investigation.id.uuidString
        let evidence = try await call("evidence", ["conversation": id, "source": "Defender", "method": "q", "result": "beacon"],
                                      as: repository.directory(for: member))
        XCTAssertTrue(evidence.contains("V-1"), evidence)
        XCTAssertEqual(store.audit(investigation.id).last?.actor, .agent(member.id))

        do {
            _ = try await call("read", ["conversation": id], as: repository.directory(for: outsider))
            XCTFail("An agent outside the Investigation read it.")
        } catch {}
        XCTAssertEqual(store.caseRecord(investigation.id).evidence.count, 1)

        _ = try await call("entity", ["conversation": id, "kind": "host", "name": "Billing", "detail": "Restricted description"],
                           as: repository.directory(for: member))
        let workspace = repository.directory(for: outsider)
        let assets = try await call("assets", [:], as: workspace)
        XCTAssertTrue(assets.contains("Billing") && assets.contains(investigation.reference), assets)
        XCTAssertFalse(assets.contains("Restricted description"))
        let hidden = try await call("assets", ["search": "Restricted description"], as: workspace)
        XCTAssertFalse(hidden.contains("Billing"))
        let threats = try await call("threats", [:], as: workspace)
        XCTAssertFalse(threats.contains("beacon"))
        do {
            _ = try await call("entity", ["conversation": id, "kind": "host", "name": "Changed"], as: workspace)
            XCTFail("Viewing a summary must not grant write access.")
        } catch {}
        XCTAssertEqual(store.caseRecord(investigation.id).activeEntities.map(\.name), ["Billing"])
    }

    /// Removing an entity waits for the champion, and then only marks it removed: the audit log keeps it.
    func testRemovingAnEntityIsHeldForApprovalAndOnlyMarksItRemoved() async throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Pion", isDirectory: true))
        let store = PionStore(root: root.appendingPathComponent("Store", isDirectory: true))
        let member = try repository.createAgent(named: "Margot").agent
        let agents = try repository.loadAgents()
        let group = try repository.createGroup(named: "INV-0001 Apps", participantIDs: [member.id], existingAgents: agents, leadID: member.id)
        let investigation = try store.open(id: group.id, title: "Apps", objective: "", champion: "Avery")
        let registry = ToolProviderRegistry()
        try registry.register(CaseToolProvider(store: store, leadOf: { _ in member.id }) { id in agents.first { $0.id == id }?.displayName })
        let host = ToolHostServices.repository(repository) { _ in .none }
        let broker = ToolBridgeBroker(registry: registry, host: host) { _ in .none }
        self.broker = broker
        try broker.start(agents: agents.map { ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0)) })
        let workspace = repository.directory(for: member), id = investigation.id.uuidString

        _ = try await call("entity", ["conversation": id, "kind": "service", "name": "Unspecified MDM"], as: workspace)
        let held = try await call("remove", ["conversation": id, "entity": "E-1", AgentApproval.reasonParameter: "Kanji (E-2) supersedes it."],
                                  as: workspace)
        XCTAssertTrue(held.contains("Held for the person's approval"), held)
        XCTAssertEqual(store.caseRecord(investigation.id).activeEntities.count, 1, "nothing changes before the champion decides")

        let approval = try XCTUnwrap(try repository.currentApprovals(agentID: member.id).first)
        XCTAssertEqual(approval.conversationID, investigation.id)
        let decided = try await ToolBroker.decide(approval: approval.id, of: member.id, approve: true, by: "Avery", repository: repository,
                                                  registry: registry, assignments: { .none }, workspace: workspace, host: host)
        XCTAssertEqual(decided.state, .done, decided.result ?? "")
        let record = store.caseRecord(investigation.id)
        XCTAssertTrue(record.activeEntities.isEmpty)
        XCTAssertNotNil(record.entities.first?.removedAt, "it is marked removed, not erased")
        XCTAssertTrue(store.audit(investigation.id).contains { $0.detail.contains("E-1") && $0.event == "entity removed" })
        let read = try await call("read", ["conversation": id], as: workspace)
        XCTAssertFalse(read.contains("Unspecified MDM"), read)

        _ = try await call("entity", ["conversation": id, "kind": "service", "name": "Unspecified MDM"], as: workspace)
        XCTAssertEqual(store.caseRecord(investigation.id).activeEntities.map(\.id), ["E-1"], "recording it again brings it back")
        do {
            _ = try await call("remove", ["conversation": id, "entity": "E-9", AgentApproval.reasonParameter: "No such entity."], as: workspace)
            let unknown = try XCTUnwrap(try repository.currentApprovals(agentID: member.id).first { $0.state == .pending })
            let refused = try await ToolBroker.decide(approval: unknown.id, of: member.id, approve: true, by: "Avery", repository: repository,
                                                      registry: registry, assignments: { .none }, workspace: workspace, host: host)
            XCTAssertEqual(refused.state, .failed)
        }
    }

    func testEvidenceDoesNotResolveAnAssumptionAndOnlyLeadApprovesImpact() async throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Pion"))
        let store = PionStore(root: root.appendingPathComponent("Store"))
        let lead = try repository.createAgent(named: "Lead").agent
        let member = try repository.createAgent(named: "Member").agent
        let agents = try repository.loadAgents()
        let group = try repository.createGroup(named: "INV-0001 Orders", participantIDs: [lead.id, member.id], existingAgents: agents, leadID: lead.id)
        let inv = try store.open(id: group.id, title: "Orders", objective: "", champion: "Ada")
        let registry = ToolProviderRegistry()
        try registry.register(CaseToolProvider(store: store, leadOf: { _ in lead.id }) { _ in nil })
        let broker = ToolBridgeBroker(registry: registry, host: .repository(repository) { _ in .none }) { _ in .none }
        self.broker = broker
        try broker.start(agents: agents.map { ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0)) })
        let id = group.id.uuidString, workspace = repository.directory(for: member)
        for name in ["Portal", "Orders"] {
            _ = try await call("entity", ["conversation": id, "kind": "service", "name": name], as: workspace)
        }
        _ = try await call("evidence", ["conversation": id, "source": "Portal", "method": "report", "result": "reachable"], as: workspace)
        _ = try await call("link", ["conversation": id, "from": "E-1", "to": "E-2", "how": "Access depends on a grant", "requires": "use", "grants": "write",
                                    "evidence": ["V-1"], "confidence": "assumed", "assumptions": "Grant unconfirmed", "likelihood": "possible"], as: workspace)
        _ = try await call("mark", ["conversation": id, "entity": "E-1", "entry": true, "access": "use", "exposure": "anyone", "why": "Public"], as: workspace)
        _ = try await call("mark", ["conversation": id, "entity": "E-2", "access": "write", "target": "medium", "why": "Limited outage"], as: repository.directory(for: lead))
        let reply = try await call("mark", ["conversation": id, "entity": "E-2", "access": "write", "target": "critical", "why": "All orders lost"], as: workspace)
        XCTAssertTrue(reply.lowercased().contains("propos"), reply)
        let read = try await call("read", ["conversation": id], as: workspace)
        XCTAssertTrue(read.contains("Grant unconfirmed"))
        XCTAssertTrue(read.contains("Requires use · Grants write"))
        let model = ThreatModel(cases: [(inv, store.caseRecord(group.id))])
        XCTAssertEqual(model.threats.first?.impact, .medium)
        XCTAssertEqual(model.threats.first?.isVerified, false)
        XCTAssertTrue(read.contains("proposed critical target"))
        _ = try await call("mark", ["conversation": id, "entity": "E-2", "access": "write", "target": "high", "why": "Orders delayed for a full region"],
                           as: repository.directory(for: lead))
        let resolved = ThreatModel(cases: [(inv, store.caseRecord(group.id))])
        XCTAssertEqual(resolved.threats.first?.impact, .high)
        XCTAssertEqual(store.audit(group.id).filter { $0.event == "mark" }.count, 4)
    }

    /// An agent links two entities of its case; a control on the link waits for the champion, and once approved blocks it.
    /// It marks entry points and targets itself.
    /// A name close to an asset already recorded is pointed at that asset rather than recorded beside it.
    func testLinksAreRecordedAndControlsAreHeldForApproval() async throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Pion", isDirectory: true))
        let store = PionStore(root: root.appendingPathComponent("Store", isDirectory: true))
        let member = try repository.createAgent(named: "Margot").agent
        let agents = try repository.loadAgents()
        let group = try repository.createGroup(named: "INV-0001 Apps", participantIDs: [member.id], existingAgents: agents, leadID: member.id)
        let investigation = try store.open(id: group.id, title: "Apps", objective: "", champion: "Avery")
        let registry = ToolProviderRegistry()
        try registry.register(CaseToolProvider(store: store, leadOf: { _ in member.id }) { id in agents.first { $0.id == id }?.displayName })
        let host = ToolHostServices.repository(repository) { _ in .none }
        let broker = ToolBridgeBroker(registry: registry, host: host) { _ in .none }
        self.broker = broker
        try broker.start(agents: agents.map { ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0)) })
        let workspace = repository.directory(for: member), id = investigation.id.uuidString

        _ = try await call("entity", ["conversation": id, "kind": "service", "name": "GitHub", "identifiers": ["github.com/kestrel"]], as: workspace)
        _ = try await call("entity", ["conversation": id, "kind": "service", "name": "Google Kubernetes Engine (GKE)",
                                      "identifiers": ["192.0.2.10"]], as: workspace)
        // A shared address cannot bypass the check for similar names.
        let near = try await call("entity", ["conversation": id, "kind": "service", "name": "GKE",
                                             "identifiers": ["192.0.2.10"]], as: workspace)
        XCTAssertTrue(near.contains("Google Kubernetes Engine (GKE)"), near)
        XCTAssertEqual(store.caseRecord(investigation.id).activeEntities.count, 2, "pointed at the asset, not recorded beside it")
        _ = try await call("entity", ["conversation": id, "kind": "service", "name": "GKE", "distinct": true], as: workspace)
        XCTAssertEqual(store.caseRecord(investigation.id).activeEntities.count, 3, "recorded once the agent says it is another asset")

        _ = try await call("evidence", ["conversation": id, "source": "GitHub", "method": "read deploy.yml", "result": "kubectl apply"],
                           as: workspace)
        let linked = try await call("link", ["conversation": id, "from": "E-1", "to": "E-2", "requires": "write", "grants": "admin", "how": "Deploys with a cluster admin key", "confidence": "inferred", "likelihood": "likely",
                                             "evidence": ["V-1"]], as: workspace)
        XCTAssertTrue(linked.contains("L-1"), linked)

        let held = try await call("control", ["conversation": id, "link": "L-1", "control": "Deploys need an approved environment",
                                              "evidence": ["V-1"], AgentApproval.reasonParameter: "Environment protection is on."], as: workspace)
        XCTAssertTrue(held.contains("Held for the person's approval"), held)
        XCTAssertTrue(store.caseRecord(investigation.id).links[0].controls.isEmpty, "nothing changes before the champion decides")
        let approval = try XCTUnwrap(try repository.currentApprovals(agentID: member.id).first)
        let decided = try await ToolBroker.decide(approval: approval.id, of: member.id, approve: true, by: "Avery", repository: repository,
                                                  registry: registry, assignments: { .none }, workspace: workspace, host: host)
        XCTAssertEqual(decided.state, .done, decided.result ?? "")
        XCTAssertEqual(store.caseRecord(investigation.id).links[0].controls.map(\.id), ["C-1"])

        // Entry points and targets are the agents' to mark, as they are told, without waiting for the champion.
        let marked = try await call("mark", ["conversation": id, "entity": "E-1", "access": "write", "entry": true, "exposure": "credentials", "why": "Anyone in the org can push"],
                                    as: workspace)
        XCTAssertTrue(marked.contains("M-1"), marked)
        _ = try await call("mark", ["conversation": id, "entity": "E-2", "access": "admin", "target": "critical", "why": "Runs production"], as: workspace)
        do {
            _ = try await call("mark", ["conversation": id, "entity": "E-2", "access": "admin", "target": "severe", "why": "x"], as: workspace)
            XCTFail("An impact that does not exist was taken.")
        } catch {}
        XCTAssertEqual(store.caseRecord(investigation.id).marks.map(\.target), [nil, .critical])

        let read = try await call("read", ["conversation": id], as: workspace)
        XCTAssertTrue(read.contains("L-1 E-1 GitHub → E-2 Google Kubernetes Engine (GKE)"), read)
        XCTAssertTrue(read.contains("C-1"), read)
        XCTAssertTrue(read.contains("M-1 E-1 GitHub: entry point with credentials, access write. Anyone in the org can push"), read)
        XCTAssertTrue(read.contains("identifiers: github.com/kestrel"), read)
        do {
            _ = try await call("mark", ["conversation": id, "entity": "E-1", "access": "write", "entry": true, "why": "No exposure"], as: workspace)
            XCTFail("An entry point without its exposure was taken.")
        } catch {}
        XCTAssertTrue(read.contains("M-2 E-2 Google Kubernetes Engine (GKE): critical target, access admin. Runs production"), read)
    }
}
