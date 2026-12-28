// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

final class PionCoreTests: XCTestCase {
    private var root: URL!
    private var store: PionStore!
    private let agent = UUID()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PionCoreTests-\(UUID().uuidString)", isDirectory: true)
        store = PionStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func open() throws -> Investigation {
        try store.open(id: UUID(), title: "Beaconing laptop", objective: "Find out why LT-0423 beacons",
                       champion: "Avery")
    }

    // MARK: Status

    func testOnlyTheChampionClosesAndClosingNeedsAnOutcome() throws {
        let investigation = try open()
        XCTAssertThrowsError(try store.setStatus(.closed, of: investigation.id, by: .agent(agent), outcome: .resolved))
        XCTAssertThrowsError(try store.setStatus(.closed, of: investigation.id, by: .champion("Avery")))
        let closed = try store.setStatus(.closed, of: investigation.id, by: .champion("Avery"), outcome: .falsePositive, note: "Backup job")
        XCTAssertEqual(closed.outcome, .falsePositive)
        XCTAssertNotNil(closed.closedAt)
    }

    func testInvestigationsAreNumberedInOrder() throws {
        let first = try open(), second = try open()
        XCTAssertEqual(first.reference, "INV-0001")
        XCTAssertEqual(second.reference, "INV-0002")
        XCTAssertEqual(store.investigations().map(\.number), [2, 1])
    }

    // MARK: Case record

    func testAFindingMustCiteRecordedEvidence() throws {
        var record = CaseRecord()
        XCTAssertThrowsError(try record.record(finding: "Bad", evidence: ["V-1"], confidence: .high, entities: [], by: .champion("Avery"), at: Date()))
        let evidence = record.record(evidenceFrom: "EDR", method: "query", result: "hit", by: .champion("Avery"), at: Date())
        XCTAssertEqual(evidence.id, "V-1")
        XCTAssertEqual(try record.record(finding: "Bad", evidence: ["v-1"], confidence: .high, entities: [], by: .champion("Avery"), at: Date()).evidence, ["V-1"])
    }

    func testRecordingAnEntityAgainRefreshesItInsteadOfAddingAnother() {
        var record = CaseRecord()
        let first = record.record(entity: .host, name: "LT-0423", detail: nil, by: .champion("Avery"), at: Date(timeIntervalSince1970: 0))
        let again = record.record(entity: .host, name: "lt-0423", detail: "Finance laptop", by: .champion("Avery"), at: Date(timeIntervalSince1970: 60))
        XCTAssertEqual(record.entities.count, 1)
        XCTAssertEqual(first.id, again.id)
        XCTAssertEqual(again.lastSeen, Date(timeIntervalSince1970: 60))
        XCTAssertEqual(again.detail, "Finance laptop")
    }

    func testTheAuditLogOnlyGrows() throws {
        let investigation = try open()
        let before = store.audit(investigation.id).count
        _ = try store.updateCase(investigation.id, by: .agent(agent)) { record, _ in
            let item = record.record(evidenceFrom: "EDR", method: "query", result: "hit", by: .agent(self.agent), at: Date())
            return ((), "evidence", item.id)
        }
        let after = store.audit(investigation.id)
        XCTAssertEqual(after.count, before + 1)
        XCTAssertEqual(after.first?.event, "opened")
        XCTAssertEqual(after.last?.event, "evidence")
    }

    /// A call held for the champion, and their decision, go into the Investigation's audit log, even once it is closed.
    func testAHeldCallAndItsDecisionAreLoggedInTheInvestigation() throws {
        let investigation = try open()
        var approval = AgentApproval(conversationID: investigation.id, provider: "workspace", providerTitle: "Google Workspace Containment",
                                     tool: "suspend", input: #"{"user":"m.okafor@kestrel.example"}"#, reason: "Signed in from a known-bad IP",
                                     createdAt: Date())
        XCTAssertTrue(store.logApproval(approval, agent: agent, agentName: "Rafe"))
        approval.state = .done; approval.decidedBy = "Avery"; approval.result = "Suspended."
        XCTAssertTrue(store.logApproval(approval, agent: agent, agentName: "Rafe"))
        let logged = store.audit(investigation.id).suffix(2)
        XCTAssertEqual(logged.map(\.event), ["approval", "approval"])
        XCTAssertEqual(logged.first?.actor, .agent(agent))
        XCTAssertEqual(logged.last?.actor, .champion("Avery"))
        XCTAssertTrue(logged.first?.detail.contains("suspend user: m.okafor@kestrel.example") == true, logged.first?.detail ?? "")
        XCTAssertTrue(logged.first?.detail.contains("Signed in from a known-bad IP") == true, logged.first?.detail ?? "")
        XCTAssertTrue(logged.last?.detail.contains("Approved by Avery") == true, logged.last?.detail ?? "")
        XCTAssertTrue(logged.last?.detail.contains("Suspended.") == true, logged.last?.detail ?? "")
        // A direct conversation is no Investigation, so there is nothing to log in.
        XCTAssertFalse(store.logApproval(AgentApproval(conversationID: UUID(), provider: "p", providerTitle: "P", tool: "t", input: "{}",
                                                       reason: "r", createdAt: Date()), agent: agent, agentName: "Rafe"))
    }

    /// A call the agent took back while it waited is logged as its own doing.
    func testAWithdrawnCallIsLoggedAsTheAgents() throws {
        let investigation = try open()
        var approval = AgentApproval(conversationID: investigation.id, provider: "workspace", providerTitle: "Google Workspace Containment",
                                     tool: "suspend", input: #"{"user":"m.okafor@kestrel.example"}"#, reason: "r", createdAt: Date())
        approval.state = .withdrawn
        XCTAssertTrue(store.logApproval(approval, agent: agent, agentName: "Rafe"))
        let logged = try XCTUnwrap(store.audit(investigation.id).last)
        XCTAssertEqual(logged.actor, .agent(agent))
        XCTAssertTrue(logged.detail.hasPrefix("Withdrawn by Rafe: suspend user: m.okafor@kestrel.example"), logged.detail)
    }

    /// A call the champion approved the tool for, for a while, ran without waiting, so it is logged once it ran, with
    /// until when and the agent's reason.
    func testACallApprovedForAWhileIsLoggedWithItsReason() throws {
        let investigation = try open()
        let approval = AgentApproval(conversationID: investigation.id, provider: "workspace", providerTitle: "Google Workspace Containment",
                                     tool: "suspend", input: #"{"user":"m.okafor@kestrel.example"}"#, reason: "Signed in from a known-bad IP",
                                     state: .done, result: "Suspended.", decidedBy: "Avery", createdAt: Date(),
                                     grantedUntil: Date().addingTimeInterval(15 * 60))
        XCTAssertTrue(store.logApproval(approval, agent: agent, agentName: "Rafe"))
        let logged = try XCTUnwrap(store.audit(investigation.id).last)
        XCTAssertEqual(logged.event, "approval")
        XCTAssertEqual(logged.actor, .champion("Avery"))
        XCTAssertTrue(logged.detail.hasPrefix("Approved by Avery until "), logged.detail)
        XCTAssertTrue(logged.detail.contains("; it ran: suspend user: m.okafor@kestrel.example on Google Workspace Containment"), logged.detail)
        XCTAssertTrue(logged.detail.contains("Rafe asked: Signed in from a known-bad IP"), logged.detail)
        XCTAssertTrue(logged.detail.hasSuffix("Suspended."), logged.detail)
    }

    // MARK: Case tool

    /// The lead of every Investigation in these tests; nil leaves them without one.
    private var lead: UUID?

    private func call(_ tool: String, _ arguments: [String: Any], as caller: UUID? = nil) async throws -> String {
        let lead = self.lead
        let provider = CaseToolProvider(store: store, leadOf: { _ in lead }) { _ in "Rafe" }
        let data = try await provider.call(tool, arguments: JSONSerialization.data(withJSONObject: arguments), files: [],
                                           context: ToolCallContext(agentID: caller ?? agent, workspace: root))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((object?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }

    private func structured(_ tool: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        let lead = self.lead
        let provider = CaseToolProvider(store: store, leadOf: { _ in lead }) { _ in "Rafe" }
        let data = try await provider.call(tool, arguments: JSONSerialization.data(withJSONObject: arguments), files: [],
                                           context: ToolCallContext(agentID: agent, workspace: root))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(object["structuredContent"] as? [String: Any], "every case tool result carries JSON")
    }

    func testEveryCaseToolResultCarriesJSONForScripts() async throws {
        lead = agent
        let investigation = try open()
        let id = investigation.id.uuidString
        let entity = try await structured("entity", ["conversation": id, "kind": "host", "name": "LT-0423"])
        XCTAssertEqual(entity["name"] as? String, "LT-0423")
        let evidence = try await structured("evidence", ["conversation": id, "source": "Defender", "method": "q", "result": "Beacon"])
        let evidenceID = try XCTUnwrap(evidence["id"] as? String)
        let finding = try await structured("finding", ["conversation": id, "claim": "Beaconing", "evidence": [evidenceID], "confidence": "high"])
        XCTAssertEqual(finding["evidence"] as? [String], [evidenceID])
        let severity = try await structured("severity", ["conversation": id, "severity": "high", "note": "n"])
        XCTAssertEqual(severity["severity"] as? String, "high")
        let read = try await structured("read", ["conversation": id])
        XCTAssertEqual(read["reference"] as? String, investigation.reference)
        XCTAssertEqual(read["severity"] as? String, "high")
        XCTAssertEqual(read["leadName"] as? String, "Rafe")
        XCTAssertEqual((read["evidence"] as? [[String: Any]])?.first?["id"] as? String, evidenceID)
    }

    func testAnAgentOpensAnInvestigationThroughTheCaseToolWhereThePionAllowsIt() async throws {
        let opener = UUID()
        final class Asked: @unchecked Sendable { var agent: UUID?; var opening: CaseToolProvider.Opening? }
        let asked = Asked(), store = self.store!
        let provider = CaseToolProvider(store: store, leadOf: { _ in nil }, open: { agent, opening in
            asked.agent = agent; asked.opening = opening
            return try store.open(id: UUID(), title: opening.title, objective: opening.objective, champion: "Avery", openedBy: .agent(agent))
        }) { _ in "Rafe" }
        let listed = try JSONSerialization.jsonObject(with: try await provider.tools(context: ToolCallContext(agentID: opener, workspace: root))) as? [String: Any]
        let open = try XCTUnwrap((listed?["tools"] as? [[String: Any]])?.first { $0["name"] as? String == "open" })
        XCTAssertEqual((open["inputSchema"] as? [String: Any])?["required"] as? [String], ["title", "objective"], "opening one needs no Investigation")

        let data = try await provider.call("open", arguments: JSONSerialization.data(withJSONObject: [
            "title": "Domain-wide project creation", "objective": "Restrict it."]), files: [],
            context: ToolCallContext(agentID: opener, workspace: root))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let text = ((object["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(text.contains("You lead it"), text)
        let conversation = try XCTUnwrap((object["structuredContent"] as? [String: Any])?["conversation"] as? String)
        XCTAssertEqual(store.audit(try XCTUnwrap(UUID(uuidString: conversation))).first?.actor, .agent(opener))
        XCTAssertEqual(asked.agent, opener)
        XCTAssertEqual(asked.opening?.title, "Domain-wide project creation")
        XCTAssertNil((open["inputSchema"] as? [String: Any]).flatMap { ($0["properties"] as? [String: Any])?["team"] },
                     "an opener could name any agent to join")

        // Without the Pion's say, agents may not.
        let closed = CaseToolProvider(store: store, leadOf: { _ in nil }) { _ in "Rafe" }
        let none = try JSONSerialization.jsonObject(with: try await closed.tools(context: ToolCallContext(agentID: opener, workspace: root))) as? [String: Any]
        XCTAssertFalse((none?["tools"] as? [[String: Any]])?.contains { $0["name"] as? String == "open" } ?? true)
    }

    /// A closed Investigation is read-only to agents: they read it, but record nothing more until the champion reopens it.
    func testAClosedInvestigationTakesNoMoreFromAgents() async throws {
        lead = agent
        let investigation = try open()
        let id = investigation.id.uuidString
        try store.setStatus(.closed, of: investigation.id, by: .champion("Avery"), outcome: .resolved, note: "Fixed.")
        for (tool, arguments) in [("entity", ["kind": "host", "name": "LT-0423"]),
                                  ("evidence", ["source": "Defender", "method": "q", "result": "r"]),
                                  ("finding", ["claim": "c", "evidence": ["V-1"], "confidence": "high"])] {
            do {
                _ = try await call(tool, arguments.merging(["conversation": id]) { $1 })
                XCTFail("\(tool) was recorded in a closed Investigation")
            } catch { XCTAssertTrue("\(error)".contains("closed"), "\(error)") }
        }
        XCTAssertTrue(store.caseRecord(investigation.id).entities.isEmpty)
        let read = try await call("read", ["conversation": id])
        XCTAssertTrue(read.contains(investigation.reference), read)
        try store.setStatus(.triaging, of: investigation.id, by: .champion("Avery"))
        _ = try await call("entity", ["conversation": id, "kind": "host", "name": "LT-0423"])
        XCTAssertEqual(store.caseRecord(investigation.id).entities.count, 1, "a reopened Investigation took nothing")
    }

    func testTheCaseToolRefusesAConversationThatIsNotAnInvestigation() async throws {
        do {
            _ = try await call("read", ["conversation": UUID().uuidString])
            XCTFail("expected a refusal")
        } catch {}
    }

    func testTheCaseToolRecordsWhatAgentsFind() async throws {
        let investigation = try open()
        let id = investigation.id.uuidString
        _ = try await call("entity", ["conversation": id, "kind": "host", "name": "LT-0423"])
        let evidence = try await call("evidence", ["conversation": id, "source": "Defender", "method": "DeviceNetworkEvents", "result": "Beacon every 60 s"])
        XCTAssertTrue(evidence.contains("V-1"))
        _ = try await call("finding", ["conversation": id, "claim": "Beaconing", "evidence": ["V-1"], "confidence": "high"])
        let read = try await call("read", ["conversation": id])
        XCTAssertTrue(read.contains("V-1 from Defender"))
        XCTAssertTrue(read.contains("F-1 (high) Beaconing"))
    }

    func testOnlyTheLeadChangesStatusAndNobodyClosesThroughTheTool() async throws {
        lead = agent
        let investigation = try open()
        let id = investigation.id.uuidString
        do { _ = try await call("status", ["conversation": id, "status": "contained", "note": "n"], as: UUID()); XCTFail("expected a refusal") } catch {}
        do { _ = try await call("status", ["conversation": id, "status": "closed", "note": "n"]); XCTFail("expected a refusal") } catch {}
        _ = try await call("status", ["conversation": id, "status": "contained", "note": "Host isolated"])
        XCTAssertEqual(store.investigation(investigation.id)?.status, .contained)
    }

    func testAnInvestigationStartsUnassessedAndOnlyItsLeadSetsSeverity() async throws {
        lead = agent
        let investigation = try open()
        XCTAssertNil(investigation.severity)
        let id = investigation.id.uuidString
        do { _ = try await call("severity", ["conversation": id, "severity": "high", "note": "n"], as: UUID()); XCTFail("expected a refusal") } catch {}
        do { _ = try await call("severity", ["conversation": id, "severity": "severe", "note": "n"]); XCTFail("expected a refusal") } catch {}
        _ = try await call("severity", ["conversation": id, "severity": "high", "note": "Credentials were used"])
        XCTAssertEqual(store.investigation(investigation.id)?.severity, .high)
        XCTAssertEqual(store.audit(investigation.id).last?.event, "severity")
    }

    func testWithoutALeadNobodyChangesSeverityOrStatus() async throws {
        let investigation = try open()
        let id = investigation.id.uuidString
        do { _ = try await call("severity", ["conversation": id, "severity": "high", "note": "n"]); XCTFail("expected a refusal") }
        catch { XCTAssertTrue(error.localizedDescription.contains("no lead"), error.localizedDescription) }
        do { _ = try await call("status", ["conversation": id, "status": "contained", "note": "n"]); XCTFail("expected a refusal") } catch {}
        XCTAssertNil(store.investigation(investigation.id)?.severity)
        let read = try await call("read", ["conversation": id])
        XCTAssertTrue(read.contains("Lead: none"), read)
    }

    /// The champion can leave a case out of Assets, Threats or both. The case keeps everything, its own threats too, and
    /// what agents list says what is missing, so a shorter list is not taken for a safer one.
    func testAnInvestigationLeftOutOfAnOverviewKeepsItsCase() async throws {
        let kept = try open(), review = try open(), actor = CaseActor.agent(agent), ada = CaseActor.champion("Ada")
        for (id, name) in [(kept.id, "Payroll"), (review.id, "Default Blueprint")] {
            try store.updateCase(id, by: actor) { record, _ in
                let start = record.record(entity: .service, name: "VPN", detail: nil, by: actor, at: Date())
                let end = record.record(entity: .service, name: name, detail: nil, by: actor, at: Date())
                try record.record(mark: start.id, entryPoint: true, exposure: .credentials, target: nil, why: "Staff", by: actor, at: Date())
                try record.record(mark: end.id, entryPoint: nil, exposure: nil, target: .high, why: "Loss", by: actor, at: Date())
                try record.record(link: start.id, to: end.id, how: "Grant", evidence: [], by: actor, at: Date())
                return ((), "setup", "")
            }
        }
        func targets(_ cases: [(Investigation, CaseRecord)]) -> Set<String> { Set(ThreatModel(cases: cases).threats.map(\.target.name)) }
        XCTAssertThrowsError(try store.setIncluded(false, in: .threats, of: review.id, by: actor), "an agent may not")
        XCTAssertEqual(targets(store.cases(in: .threats)), ["Payroll", "Default Blueprint"])
        let everything = try await call("assets", [:])
        XCTAssertFalse(everything.contains("Left out"), everything)

        try store.setIncluded(false, in: .assets, of: review.id, by: ada)
        XCTAssertEqual(store.cases(in: .assets).map(\.0.id), [kept.id])
        XCTAssertEqual(store.cases(in: .threats).count, 2, "each window by itself")
        let assets = try await call("assets", [:])
        XCTAssertFalse(assets.contains("Default Blueprint"), assets)
        XCTAssertTrue(assets.contains("Left out by the champion: \(review.reference)"), assets)

        try store.setIncluded(false, in: .threats, of: review.id, by: ada)
        XCTAssertEqual(targets(store.cases(in: .threats)), ["Payroll"])
        XCTAssertEqual(targets(store.cases(in: .threats, with: review.id)), ["Payroll", "Default Blueprint"], "its own threats, over its conversation")
        let threats = try await structured("threats", [:])
        XCTAssertEqual(threats["leftOut"] as? [String], [review.reference])
        XCTAssertEqual(store.caseRecord(review.id).activeEntities.count, 2)
        XCTAssertEqual(store.audit(review.id).suffix(2).map(\.detail), ["Left out of Assets.", "Left out of Threats."])

        // Agents still hear of a name recorded there, or its record would not join up once it is back.
        let again = try await call("entity", ["conversation": kept.id.uuidString, "kind": "service", "name": "Default-Blueprint"])
        XCTAssertTrue(again.contains("Not recorded") && again.contains("Default Blueprint"), again)

        let count = store.audit(review.id).count
        try store.setIncluded(false, in: .threats, of: review.id, by: ada)
        XCTAssertEqual(store.audit(review.id).count, count, "nothing changed, so nothing is logged")
        for overview in Investigation.Overview.allCases { try store.setIncluded(true, in: overview, of: review.id, by: ada) }
        XCTAssertNil(store.investigation(review.id)?.leftOutOf)
        XCTAssertEqual(targets(store.cases(in: .threats)), ["Payroll", "Default Blueprint"])
    }

    func testPartialAccessReviewCannotLookLikeMitigation() async throws {
        lead = agent
        let inv = try open(), id = inv.id.uuidString, actor = CaseActor.agent(agent)
        try store.updateCase(inv.id, by: actor) { record, _ in
            let a = record.record(entity: .service, name: "Desk", detail: nil, by: actor, at: Date())
            let b = record.record(entity: .service, name: "Orders", detail: nil, by: actor, at: Date())
            try record.record(mark: a.id, entryPoint: true, exposure: .credentials, target: nil, why: "Staff", by: actor, at: Date())
            try record.record(mark: b.id, entryPoint: nil, exposure: nil, target: .high, why: "Loss of orders", by: actor, at: Date())
            try record.record(link: a.id, to: b.id, how: "Old grant", evidence: [], by: actor, at: Date())
            return ((), "setup", "")
        }
        let before = try await structured("threats", [:])
        XCTAssertEqual(before["accessReview"] as? [String], ["INV-0001 L-1", "INV-0001 M-1", "INV-0001 M-2"])
        _ = try await call("link", ["conversation": id, "from": "E-1", "to": "E-2", "how": "View orders",
                                    "requires": "use", "grants": "read", "likelihood": "possible",
                                    "confidence": "assumed", "assumptions": "Membership unknown"])
        let partial = try await structured("threats", [:])
        XCTAssertEqual((partial["threats"] as? [Any])?.count, 0)
        XCTAssertEqual(partial["accessReview"] as? [String], ["INV-0001 M-1", "INV-0001 M-2"])
        _ = try await call("mark", ["conversation": id, "entity": "E-1", "entry": true, "access": "use",
                                    "exposure": "credentials", "why": "Staff"])
        _ = try await call("mark", ["conversation": id, "entity": "E-2", "target": "medium", "access": "read",
                                    "why": "Limited data"])
        let after = try await structured("threats", [:])
        XCTAssertEqual(after["accessReview"] as? [String], [])
        XCTAssertEqual((after["threats"] as? [[String: Any]])?.first?["status"] as? String, "open")
    }

    func testThreatsMatchAccessAtEntryBetweenStepsAndAtImpact() async throws {
        lead = agent
        let first = try open().id.uuidString, second = try open().id.uuidString
        for (id, names) in [(first, ["Portal", "Orders"]), (second, ["Orders", "Records"])] {
            for name in names {
                _ = try await call("entity", ["conversation": id, "kind": "service", "name": name])
            }
        }
        func step(_ id: String, _ requires: String, _ grants: String) async throws {
            _ = try await call("link", ["conversation": id, "from": "E-1", "to": "E-2", "how": "Conditional grant",
                                       "requires": requires, "grants": grants, "likelihood": "likely",
                                       "confidence": "assumed", "assumptions": "Policy unconfirmed"])
        }
        func rows() async throws -> [[String: Any]] {
            let result = try await structured("threats", [:])
            return try XCTUnwrap(result["threats"] as? [[String: Any]])
        }
        _ = try await call("mark", ["conversation": first, "entity": "E-1", "entry": true, "access": "use",
                                    "exposure": "credentials", "why": "Signed in"])
        _ = try await call("mark", ["conversation": second, "entity": "E-1", "target": "critical", "access": "admin",
                                    "why": "All operations stop"])
        _ = try await call("mark", ["conversation": second, "entity": "E-2", "target": "high", "access": "read",
                                    "why": "Order details disclosed"])
        try await step(first, "use", "use")
        try await step(second, "admin", "read")
        let unmatched = try await rows()
        XCTAssertTrue(unmatched.isEmpty, "Using Orders neither administers it nor grants the next prerequisite")
        let empty = try await structured("threats", [:])
        XCTAssertNil(empty["blockFirst"])

        _ = try await call("mark", ["conversation": second, "entity": "E-1", "target": "low", "access": "use",
                                    "why": "One order delayed"])
        let limited = try await rows()
        XCTAssertEqual(limited.count, 1)
        XCTAssertEqual(limited.first?["impact"] as? String, "low")
        XCTAssertEqual(limited.first?["target"] as? String, "service:orders")
        XCTAssertEqual(limited.first?["targetAccess"] as? String, "use")
        XCTAssertEqual(limited.first?["needsReview"] as? Bool, false)
        try await step(first, "admin", "admin")
        let wrongEntry = try await rows()
        XCTAssertTrue(wrongEntry.isEmpty, "Ordinary entry access cannot start an admin step")
        try await step(first, "use", "admin")
        let matched = try await rows()
        XCTAssertEqual(matched.compactMap { $0["impact"] as? String }, ["critical", "high"])
        let path = try XCTUnwrap(matched.last?["path"] as? [[String: Any]])
        XCTAssertEqual(path.compactMap { $0["requires"] as? String }, ["use", "admin"])
        XCTAssertEqual(path.compactMap { $0["grants"] as? String }, ["admin", "read"])
        let summary = try await structured("threats", [:])
        XCTAssertEqual((summary["blockFirst"] as? [String: Any])?["closed"] as? Int, 2)

        do {
            try await step(first, "use", "unknown")
            XCTFail("Invalid access accepted")
        } catch { XCTAssertTrue(error.localizedDescription.contains("grants")) }
    }

    func testCombinedViewsKeepAssetMatchesAndThreatRatingsTogetherWithoutChangingCases() async throws {
        let first = try open(), second = try open()
        let actor = CaseActor.agent(agent)
        try store.updateCase(first.id, by: actor) { record, _ in
            let start = record.record(entity: .service, name: "Form", detail: nil, by: actor, at: Date())
            let end = record.record(entity: .host, name: "Orders", detail: "Private detail", identifiers: ["orders.example", "192.0.2.9"], by: actor, at: Date())
            try record.record(mark: start.id, entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: actor, at: Date())
            try record.record(link: start.id, to: end.id, how: "Private explanation", evidence: [], by: actor, at: Date())
            return ((), "setup", "")
        }
        try store.updateCase(second.id, by: actor) { record, _ in
            let orders = record.record(entity: .service, name: "Shop", detail: nil, identifiers: ["orders.example"], by: actor, at: Date())
            record.record(entity: .service, name: "News", detail: nil, identifiers: ["192.0.2.9"], by: actor, at: Date())
            try record.record(mark: orders.id, entryPoint: nil, exposure: nil, target: .critical, why: "Private reason", by: actor, at: Date())
            return ((), "setup", "")
        }
        let before = [first, second].map { store.audit($0.id) }
        let assets = try await structured("assets", ["search": "192.0.2.9"])
        let rows = try XCTUnwrap(assets["assets"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 2, "Shared addresses stay on separate assets")
        let joined = try XCTUnwrap(rows.first { ($0["identifiers"] as? [String])?.contains("orders.example") == true })
        let sources = try XCTUnwrap(joined["appearances"] as? [[String: Any]])
        XCTAssertEqual(Set(sources.compactMap { $0["investigation"] as? String }), [first.reference, second.reference])
        XCTAssertFalse(String(describing: assets).contains("Private"))

        let threats = try await structured("threats", ["search": "form"])
        let threat = try XCTUnwrap((threats["threats"] as? [[String: Any]])?.first)
        XCTAssertEqual(threat["target"] as? String, joined["id"] as? String)
        XCTAssertEqual(threat["impact"] as? String, "critical")
        XCTAssertEqual(threat["risk"] as? String, "high")
        XCTAssertEqual(threat["likelihood"] as? String, "possible")
        XCTAssertEqual(threat["confidence"] as? String, "assumed")
        XCTAssertEqual(threat["needsReview"] as? Bool, true)
        XCTAssertEqual(threat["status"] as? String, "open")
        XCTAssertFalse(String(describing: threats).contains("Private"))
        let summary = try await call("threats", [:])
        XCTAssertTrue(summary.contains("INV-0001") && summary.contains("L-1") && summary.contains("Form"), summary)
        XCTAssertFalse(summary.contains("Private"))
        let none = try await structured("threats", ["status": "mitigated"])
        XCTAssertEqual((none["threats"] as? [Any])?.count, 0)
        let privateSearch = try await structured("threats", ["search": "Beaconing laptop"])
        XCTAssertEqual((privateSearch["threats"] as? [Any])?.count, 0, "Case titles must not influence the shared search")
        XCTAssertEqual([first, second].map { store.audit($0.id) }, before)

        let all = try await structured("threats", [:])
        let priority = all["blockFirst"] as? [String: Any]
        XCTAssertEqual(priority?["closed"] as? Int, 1)
        XCTAssertEqual(priority?["rerouted"] as? Int, 0)
        try store.updateCase(first.id, by: actor) { record, _ in
            let evidence = record.record(evidenceFrom: "Private source", method: "Audit", result: "Private result", by: actor, at: Date())
            try record.record(control: "Private control", on: "L-1", evidence: [evidence.id], by: actor, at: Date())
            return ((), "control", "")
        }
        let updated = try await structured("threats", [:])
        XCTAssertNil(updated["blockFirst"])
        XCTAssertEqual((updated["threats"] as? [[String: Any]])?.first?["status"] as? String, "mitigated")
        XCTAssertFalse(String(describing: updated).contains("Private"))
    }

    func testTheToolListDeclaresTheConversationForTheBroker() async throws {
        let provider = CaseToolProvider(store: store, leadOf: { _ in nil }) { _ in nil }
        let tools = try ToolDescriptor.list(mcp: try await provider.tools(context: ToolCallContext(agentID: agent, workspace: root)))
        XCTAssertEqual(Set(tools.map(\.name)), ["assets", "threats", "read", "entity", "remove", "evidence", "finding", "link", "control", "mark", "status", "severity"])
        XCTAssertEqual(Set(tools.filter(\.destructive).map(\.name)), ["remove", "control"], "only removing and controls wait for the champion")
        for tool in tools {
            if ["assets", "threats"].contains(tool.name) {
                XCTAssertNil(tool.conversationParameter)
                XCTAssertTrue(tool.retryable)
            } else {
                XCTAssertEqual(tool.conversationParameter, "conversation")
            }
        }
    }
}
