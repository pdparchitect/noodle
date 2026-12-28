// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import PionCore
import XCTest

/// The threat model: links between assets that Investigations record, controls that block them, the entry points and
/// targets they mark, and the open paths from one to the other as the threats.
final class ThreatModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let agent = CaseActor.agent(UUID())

    private func day(_ offset: Double) -> Date { now.addingTimeInterval(offset * 86_400) }

    private func investigation(_ number: Int, status: Investigation.Status = .open) -> Investigation {
        Investigation(id: UUID(), number: number, title: "Case \(number)", objective: "", severity: .medium, champion: "Ada",
                      status: status, openedAt: day(-30))
    }

    /// Records entities by name and returns their IDs, in the order given.
    private func entities(_ names: [(CaseRecord.Entity.Kind, String)], in record: inout CaseRecord, at: Date) -> [String] {
        names.map { record.record(entity: $0.0, name: $0.1, detail: nil, by: agent, at: at).id }
    }

    func testAccessReviewAddressesOnlyTheInvestigationThatOwnsEachRecord() throws {
        var first = CaseRecord(), second = CaseRecord()
        let a = entities([(.service, "Orders"), (.service, "Portal")], in: &first, at: now)
        let b = entities([(.service, "Portal"), (.service, "Orders")], in: &second, at: now)
        try first.record(link: a[1], to: a[0], how: "Old", evidence: [], by: agent, at: day(-2))
        try second.record(link: b[0], to: b[1], how: "New", evidence: [], by: agent, at: now)
        try first.record(mark: a[0], entryPoint: true, exposure: .credentials, target: .medium, why: "Private", by: agent, at: now)
        try second.record(mark: b[0], entryPoint: true, exposure: .anyone, target: nil, why: "Private", by: agent, at: now)
        let one = investigation(1), two = investigation(2)
        let model = ThreatModel(cases: [(two, second), (one, first)])
        XCTAssertEqual(model.accessReview, ["INV-0001 M-1", "INV-0002 L-1", "INV-0002 M-1"])
        XCTAssertEqual(model.reviewRequests.map(\.id), [one.id, two.id])
        let request = try XCTUnwrap(model.reviewRequests.first)
        XCTAssertEqual(request.recordIDs, ["M-1"])
        XCTAssertTrue(request.message.contains("INV-0001") && request.message.contains("M-1"))
        XCTAssertFalse(request.message.contains("L-1") || request.message.contains("Private"))
        XCTAssertTrue(try XCTUnwrap(model.reviewRequests.last).message.contains("L-1"))
    }

    /// Ask… in Threats offers each record on the threat that an agent wrote, once, to ask that agent about it.
    func testAskingAboutAThreatOffersEachAgentRecordOnItOnce() throws {
        let scout = UUID(), warden = UUID()
        var first = CaseRecord(), second = CaseRecord()
        let portal = first.record(entity: .service, name: "Portal", detail: nil, by: .agent(scout), at: day(-3)).id
        let orders = first.record(entity: .service, name: "Orders", detail: nil, by: .agent(scout), at: day(-3)).id
        _ = try first.record(mark: portal, entryPoint: true, exposure: .anyone, target: nil, why: "Public login", by: .agent(scout), at: day(-3))
        let link = try first.record(link: portal, to: orders, how: "Shared admin token", evidence: [], by: .agent(scout), at: day(-2))
        let rotation = first.record(evidenceFrom: "Vault", method: "policy", result: "rotates weekly", by: .champion("Ada"), at: day(-3))
        _ = try first.record(control: "Token rotated", on: link.id, evidence: [rotation.id], by: .champion("Ada"), at: day(-3))
        let kept = second.record(entity: .service, name: "Orders", detail: nil, by: .agent(warden), at: day(-1)).id
        _ = try second.record(mark: kept, entryPoint: nil, exposure: nil, target: .high, why: "Customer data", by: .agent(warden), at: day(-1))
        let one = investigation(1), two = investigation(2)
        let model = ThreatModel(cases: [(one, first), (two, second)])
        let questions = model.questions(about: try XCTUnwrap(model.threats.first))
        XCTAssertEqual(questions.map { "\($0.investigation.reference) \($0.recordID)" }, ["INV-0001 M-1", "INV-0001 L-1", "INV-0002 M-1"],
                       "the champion's control is theirs, so there is no agent to ask")
        XCTAssertEqual(questions.map(\.agentID), [scout, scout, warden])
        XCTAssertEqual(Set(questions.map(\.id)).count, questions.count)
        let record = questions[1].record
        XCTAssertTrue(record.contains("L-1") && record.contains("INV-0001") && record.contains(one.id.uuidString), record)
        XCTAssertTrue(record.contains("Shared admin token"), record)
    }

    /// The flow view: a band for each link on a shown threat's way, as wide as the threats through it, coloured by the
    /// worst open one; a link on no threat's way is left out.
    func testFlowBandsCountTheThreatsThroughEachLink() throws {
        var record = CaseRecord()
        let e = entities([(.service, "Portal"), (.service, "Gateway"), (.service, "Orders"), (.service, "Billing"), (.service, "Kiosk"),
                          (.service, "Wiki")], in: &record, at: day(-9))
        let seen = record.record(evidenceFrom: "Console", method: "settings", result: "seen", by: agent, at: day(-9))
        _ = try record.record(link: e[0], to: e[1], how: "Calls", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(link: e[1], to: e[2], how: "Writes", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(link: e[1], to: e[3], how: "Charges", evidence: [seen.id], by: agent, at: day(-9))
        let kiosk = try record.record(link: e[4], to: e[3], how: "Refunds", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(control: "Refunds need a second person", on: kiosk.id, evidence: [seen.id], by: agent, at: day(-8))
        _ = try record.record(link: e[0], to: e[5], how: "Links to", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(mark: e[0], entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: day(-9))
        _ = try record.record(mark: e[4], entryPoint: true, exposure: .anyone, target: nil, why: "In the shop", by: agent, at: day(-9))
        _ = try record.record(mark: e[2], entryPoint: nil, exposure: nil, target: .high, why: "Orders", by: agent, at: day(-9))
        _ = try record.record(mark: e[3], entryPoint: nil, exposure: nil, target: .critical, why: "Money", by: agent, at: day(-9))
        let model = ThreatModel(cases: [(investigation(1), record)])
        let flow = ThreatModel.Flow(model.threats, in: model)
        func band(_ from: String, _ to: String) -> ThreatModel.Flow.Band? { flow.bands.first { $0.id == "service:\(from)→service:\(to)" } }
        XCTAssertEqual(band("portal", "gateway")?.threats.count, 2)
        XCTAssertEqual(band("portal", "gateway")?.risk, model.threats.filter(\.isOpen).map(\.risk).max())
        XCTAssertNil(band("kiosk", "billing")?.risk, "only a mitigated threat uses it")
        XCTAssertEqual(band("kiosk", "billing")?.connection.isBlocked, true)
        XCTAssertFalse(flow.bands.contains { $0.id.contains("wiki") }, "no threat goes that way")
        XCTAssertFalse(flow.columns.joined().contains { $0.name == "Wiki" })
        XCTAssertEqual(flow.load("service:gateway"), 2)
        XCTAssertEqual(flow.load("service:billing"), 2)
        XCTAssertEqual(flow.columns.first.map { Set($0.map(\.name)) }, ["Portal", "Kiosk"])
        XCTAssertEqual(flow.columns.last.map { Set($0.map(\.name)) }, ["Orders", "Billing"])
        let open = ThreatModel.Flow(model.threats.filter(\.isOpen), in: model)
        XCTAssertFalse(open.bands.contains { $0.id.contains("kiosk") }, "the flow shows only the threats the list shows")
    }

    /// An Investigation's own threats: those it marked an end of, or recorded a link or control on the way of.
    func testAnInvestigationsThreatsAreThoseItRecordedAPartOf() throws {
        var first = CaseRecord(), second = CaseRecord(), third = CaseRecord()
        let a = entities([(.service, "Portal"), (.service, "Orders")], in: &first, at: day(-2))
        _ = try first.record(link: a[0], to: a[1], how: "Writes", evidence: [], by: agent, at: day(-2))
        let b = entities([(.service, "Portal"), (.service, "Orders"), (.service, "Wiki")], in: &second, at: day(-1))
        _ = try second.record(mark: b[0], entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: day(-1))
        _ = try second.record(mark: b[1], entryPoint: nil, exposure: nil, target: .high, why: "Orders", by: agent, at: day(-1))
        _ = try second.record(mark: b[2], entryPoint: nil, exposure: nil, target: .low, why: "Docs", by: agent, at: day(-1))
        let c = entities([(.service, "Portal"), (.service, "Wiki")], in: &third, at: day(-1))
        _ = try third.record(link: c[0], to: c[1], how: "Edits", evidence: [], by: agent, at: day(-1))
        let one = investigation(1), two = investigation(2), three = investigation(3), four = investigation(4)
        let model = ThreatModel(cases: [(one, first), (two, second), (three, third), (four, CaseRecord())])
        XCTAssertEqual(model.threats(of: one.id).map(\.target.name), ["Orders"], "its link is on the way")
        XCTAssertEqual(Set(model.threats(of: two.id).map(\.target.name)), ["Orders", "Wiki"], "it marked both ends")
        XCTAssertEqual(model.threats(of: three.id).map(\.target.name), ["Wiki"])
        XCTAssertTrue(model.threats(of: four.id).isEmpty)
    }

    /// Each column is ordered so that bands cross as little as they can, not by name.
    func testFlowOrdersColumnsToAvoidCrossings() throws {
        var record = CaseRecord()
        let e = entities([(.service, "Alpha"), (.service, "Beta"), (.service, "Yard"), (.service, "Zinc")], in: &record, at: day(-2))
        _ = try record.record(link: e[0], to: e[3], how: "Ships", evidence: [], by: agent, at: day(-2))
        _ = try record.record(link: e[1], to: e[2], how: "Ships", evidence: [], by: agent, at: day(-2))
        for entry in [e[0], e[1]] {
            _ = try record.record(mark: entry, entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: day(-2))
        }
        for target in [e[2], e[3]] {
            _ = try record.record(mark: target, entryPoint: nil, exposure: nil, target: .high, why: "Stock", by: agent, at: day(-2))
        }
        let model = ThreatModel(cases: [(investigation(1), record)])
        let flow = ThreatModel.Flow(model.threats, in: model)
        XCTAssertEqual(flow.columns.map { $0.map(\.name) }, [["Alpha", "Beta"], ["Zinc", "Yard"]])
        XCTAssertEqual(flow.outgoing("service:alpha").map(\.id), ["service:alpha→service:zinc"])
        XCTAssertEqual(flow.incoming("service:yard").map(\.id), ["service:beta→service:yard"])
    }

    func testOldCitationAloneDoesNotVerifyAClaimOrReopenAControl() throws {
        var record = CaseRecord()
        let e = entities([(.service, "Portal"), (.service, "Orders")], in: &record, at: day(-5))
        let evidence = record.record(evidenceFrom: "Portal", method: "report", result: "public", by: agent, at: day(-5))
        let link = try record.record(link: e[0], to: e[1], how: "Needs an extra grant", evidence: [evidence.id], by: agent, at: day(-4))
        try record.record(control: "Grant revoked", on: link.id, evidence: [evidence.id], by: agent, at: day(-3))
        try record.record(link: e[0], to: e[1], how: "", evidence: [evidence.id], by: agent, at: day(-1))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        var links = try XCTUnwrap(json["links"] as? [[String: Any]])
        links[0]["confidence"] = nil
        links[0]["verifiedAt"] = day(-1).timeIntervalSinceReferenceDate
        json["links"] = links
        let old = try JSONDecoder().decode(CaseRecord.self, from: JSONSerialization.data(withJSONObject: json))
        let connection = try XCTUnwrap(ThreatModel(cases: [(investigation(1), old)]).connections.first)
        XCTAssertFalse(connection.isVerified)
        XCTAssertTrue(connection.isBlocked)
        XCTAssertEqual(old.links.first?.evidence, [evidence.id])
    }

    func testVerificationMustBeStrictlyNewerThanControl() throws {
        var record = CaseRecord()
        let e = entities([(.service, "Portal"), (.service, "Orders")], in: &record, at: day(-1))
        let observation = record.record(evidenceFrom: "Portal", method: "report", result: "read", by: agent, at: now)
        let link = try record.record(link: e[0], to: e[1], how: "Access", evidence: [observation.id],
                                     confidence: .verified, likelihood: .likely, by: agent, at: now)
        try record.record(control: "Access revoked", on: link.id, evidence: [observation.id], by: agent, at: now)
        XCTAssertTrue(try XCTUnwrap(ThreatModel(cases: [(investigation(1), record)]).connections.first).isBlocked)
    }

    func testReviewPreservesControlHistoryAndSeparatesCurrentCitations() throws {
        var record = CaseRecord()
        let e = entities([(.service, "Portal"), (.service, "Orders")], in: &record, at: day(-7))
        let old = record.record(evidenceFrom: "Portal", method: "report", result: "public", by: agent, at: day(-6))
        let link = try record.record(link: e[0], to: e[1], how: "Reads", evidence: [old.id], confidence: .verified,
                                     likelihood: .likely, by: agent, at: day(-6))
        try record.record(control: "Grant revoked", on: link.id, evidence: [old.id], by: agent, at: day(-5))
        let inv = investigation(1)
        func connection() throws -> ThreatModel.Connection {
            try XCTUnwrap(ThreatModel(cases: [(inv, record)]).connections.first)
        }
        try record.record(link: e[0], to: e[1], how: "Reads", evidence: [old.id], confidence: .verified,
                          likelihood: .likely, by: agent, at: day(-4))
        XCTAssertTrue(try connection().isBlocked, "Reusing old evidence cannot lift an approved control")
        let fresh = record.record(evidenceFrom: "Portal", method: "audit", result: "read succeeded", by: agent, at: day(-3))
        try record.record(link: e[0], to: e[1], how: "Reads", evidence: [fresh.id], confidence: .inferred,
                          likelihood: .likely, by: agent, at: day(-3))
        XCTAssertTrue(try connection().isBlocked)
        try record.record(link: e[0], to: e[1], how: "Reads", evidence: [fresh.id], confidence: .verified,
                          likelihood: .likely, by: agent, at: day(-2))
        XCTAssertFalse(try connection().isBlocked)
        XCTAssertEqual(try connection().appearances.first?.evidence.map(\.id), [fresh.id])
        XCTAssertEqual(record.links.first?.evidence, [old.id, fresh.id])
        try record.record(link: e[0], to: e[1], how: "Needs a grant", evidence: [], confidence: .assumed,
                          likelihood: .possible, assumptions: "Access still available", by: agent, at: day(-1))
        XCTAssertFalse(try connection().isVerified)
        XCTAssertFalse(try connection().isBlocked, "An assumption cannot reinstate a disproven control")
        XCTAssertTrue(try connection().appearances[0].evidence.isEmpty)
    }

    func testBlockFirstCountsOnlyThreatsThatWouldClose() throws {
        var record = CaseRecord()
        let e = entities(["Start", "Branch", "End", "Only"].map { (.service, $0) }, in: &record, at: now)
        for (a,b) in [(0,2),(0,1),(1,2),(0,3)] {
            try record.record(link: e[a], to: e[b], how: "Feeds", evidence: [], by: agent, at: now)
        }
        try record.record(mark: e[0], entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: now)
        for i in [2,3] {
            try record.record(mark: e[i], entryPoint: nil, exposure: nil, target: i == 2 ? .critical : .high, why: "Lost orders", by: agent, at: now)
        }
        let model = ThreatModel(cases: [(investigation(1),record)])
        XCTAssertEqual(model.keyConnections.first?.connection.to, "service:only")
        XCTAssertEqual(model.keyConnections.first?.threats, 1)
    }

    func testLikelihoodMatrixAndEvidenceAreIndependent() throws {
        let expected: [[Investigation.Severity]] = [
            [.low, .low, .medium, .medium], [.low, .medium, .high, .high],
            [.medium, .medium, .high, .critical], [.medium, .high, .critical, .critical]
        ]
        for (i, likelihood) in CaseRecord.Link.Likelihood.allCases.enumerated() {
            XCTAssertEqual(Investigation.Severity.allCases.map { likelihood.risk(impact: $0) }, expected[i])
        }
        var record = CaseRecord()
        let e = entities(["Portal", "Orders", "Account"].map { (.service, $0) }, in: &record, at: now)
        let v = record.record(evidenceFrom: "Portal", method: "Report", result: "Available", by: agent, at: day(-1))
        try record.record(mark: e[0], entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: now)
        try record.record(mark: e[1], entryPoint: nil, exposure: nil, target: .critical, why: "Loss of orders", by: agent, at: now)
        XCTAssertThrowsError(try record.record(link: e[0], to: e[1], how: "Conditional", evidence: [v.id],
                                              confidence: .verified, likelihood: .possible, assumptions: "Grant", by: agent, at: now))
        XCTAssertThrowsError(try record.record(link: e[0], to: e[1], how: "Access", evidence: [],
                                              confidence: .verified, likelihood: .possible, by: agent, at: now))
        try record.record(link: e[0], to: e[1], how: "Conditional", evidence: [v.id], confidence: .assumed,
                          likelihood: .possible, assumptions: "Grant", by: agent, at: now)
        let inv = investigation(1)
        func threat() throws -> ThreatModel.Threat { try XCTUnwrap(ThreatModel(cases: [(inv,record)]).threats.first) }
        XCTAssertEqual(try threat().risk, .high)
        XCTAssertEqual(try threat().confidence, .assumed)
        for (a,b) in [(0,2),(2,1)] {
            try record.record(link: e[a], to: e[b], how: "Observed", evidence: [v.id], confidence: .verified,
                              likelihood: .possible, by: agent, at: now)
        }
        XCTAssertEqual(try threat().path.count, 2, "The better supported path wins at equal likelihood")
        XCTAssertEqual(try threat().confidence, .verified)
        XCTAssertTrue(try threat().needsReview, "Older assessments lack access requirements even with evidence")
        XCTAssertFalse(try threat().isVerified, "The individual steps were verified, their access match was not")
        XCTAssertEqual(try threat().risk, .high)
        try record.record(link: e[0], to: e[1], how: "Indirect", evidence: [v.id], confidence: .inferred,
                          likelihood: .likely, by: agent, at: day(1))
        XCTAssertEqual(try threat().risk, .critical)
        XCTAssertEqual(try threat().confidence, .inferred)
        XCTAssertEqual(try threat().strongestPath?.count, 2)
        let key = try XCTUnwrap(ThreatModel(cases: [(inv,record)]).keyConnections.first)
        XCTAssertEqual(key.threats, 0)
        XCTAssertEqual(key.remaining, 1)
        XCTAssertEqual(key.reduction, 1)
    }

    func testALinkJoinsTwoEntitiesOfItsCaseAndRecordingItAgainAddsToIt() throws {
        var record = CaseRecord()
        let ids = entities([(.service, "GitHub"), (.service, "Atlantis")], in: &record, at: day(-5))
        let config = record.record(evidenceFrom: "GitHub", method: "read atlantis.yaml", result: "apply on comment", by: agent, at: day(-5))

        XCTAssertThrowsError(try record.record(link: ids[0], to: "E-9", how: "x", evidence: [], by: agent, at: day(-5)))
        XCTAssertThrowsError(try record.record(link: ids[0], to: ids[0], how: "x", evidence: [], by: agent, at: day(-5)))
        XCTAssertThrowsError(try record.record(link: ids[0], to: ids[1], how: "x", evidence: ["V-7"], by: agent, at: day(-5)))

        let assumed = try record.record(link: ids[0], to: ids[1], how: "A pull request comment runs apply", evidence: [], by: agent, at: day(-5))
        XCTAssertEqual(assumed.id, "L-1")
        XCTAssertNil(assumed.verifiedAt, "Without evidence it is assumed")
        let verified = try record.record(link: "e-1", to: "e-2", how: "", evidence: [config.id], confidence: .verified, likelihood: .likely, by: agent, at: day(-4))
        XCTAssertEqual(verified.id, "L-1", "The same two ends are the same link")
        XCTAssertEqual(verified.evidence, ["V-1"])
        XCTAssertEqual(verified.verifiedAt, day(-5))
        XCTAssertEqual(verified.how, "A pull request comment runs apply")

        XCTAssertThrowsError(try record.record(control: "Reviews required", on: "L-1", evidence: [], by: agent, at: day(-3)),
                             "A control stands on evidence")
        XCTAssertThrowsError(try record.record(control: "Reviews required", on: "L-4", evidence: ["V-1"], by: agent, at: day(-3)))
        let control = try record.record(control: "Apply needs an approved review", on: "L-1", evidence: ["V-1"], by: agent, at: day(-3))
        XCTAssertEqual(control.id, "C-1")
        XCTAssertEqual(record.links[0].controls.map(\.id), ["C-1"])

        _ = try record.remove(entity: ids[1], at: day(-2))
        XCTAssertTrue(record.activeLinks.isEmpty, "A link goes with either of its ends")
    }

    /// A case written before links were recorded still reads.
    func testACaseWithoutLinksStillReads() throws {
        let record = try JSONDecoder().decode(CaseRecord.self, from: Data(#"{"entities":[],"evidence":[],"findings":[]}"#.utf8))
        XCTAssertTrue(record.links.isEmpty)
    }

    /// Phished account → Workspace → Google Cloud → production, recorded across two Investigations by name: one threat,
    /// open; a control another Investigation records blocks it; evidence after the control that the link works again
    /// reopens it, and an assumption does not.
    func testLinksJoinAcrossInvestigationsAndTheNewestObservationDecides() throws {
        let inventory = investigation(1)
        var first = CaseRecord()
        let a = entities([(.identity, "Staff account"), (.service, "Google Workspace"), (.service, "Google Cloud")], in: &first, at: day(-20))
        let admin = first.record(evidenceFrom: "Workspace", method: "admin report", result: "SSO", by: agent, at: day(-20))
        _ = try first.record(link: a[0], to: a[1], how: "Signs in", evidence: [admin.id], by: agent, at: day(-20))
        _ = try first.record(link: a[1], to: a[2], how: "Cloud users are Workspace accounts", evidence: [admin.id], by: agent, at: day(-20))

        let gcp = investigation(2)
        var second = CaseRecord()
        let b = entities([(.service, "google cloud"), (.service, "Production Postgres")], in: &second, at: day(-15))
        _ = try second.record(link: b[0], to: b[1], how: "Owner on the project", evidence: [], by: agent, at: day(-15))
        _ = try first.record(mark: a[0], entryPoint: true, exposure: .credentials, target: nil, why: "Anyone could phish one", by: agent, at: day(-20))
        _ = try second.record(mark: b[1], entryPoint: nil, exposure: nil, target: .critical, why: "Customer orders", by: agent, at: day(-15))

        var model = ThreatModel(cases: [(inventory, first), (gcp, second)])
        XCTAssertEqual(model.threats.count, 1)
        var threat = try XCTUnwrap(model.threats.first)
        XCTAssertTrue(threat.isOpen)
        XCTAssertFalse(threat.isVerified, "One link on the way is only assumed")
        XCTAssertEqual(threat.path.map(\.to), ["service:google workspace", "service:google cloud", "service:production postgres"])
        XCTAssertEqual(threat.impact, .critical)
        XCTAssertEqual(model.shown(search: "workspace INV-0002").map(\.id), [threat.id])
        XCTAssertTrue(model.shown(search: "Case 3").isEmpty)

        // A third Investigation blocks the sign-in with 2-step verification.
        let hardening = investigation(3, status: .closed)
        var third = CaseRecord()
        let c = entities([(.identity, "Staff Account"), (.service, "Google Workspace")], in: &third, at: day(-10))
        let report = third.record(evidenceFrom: "Workspace", method: "2SV report", result: "enforced for all", by: agent, at: day(-10))
        _ = try third.record(link: c[0], to: c[1], how: "", evidence: [], by: agent, at: day(-10))
        _ = try third.record(control: "Security keys enforced", on: "L-1", evidence: [report.id], by: agent, at: day(-10))
        model = ThreatModel(cases: [(inventory, first), (gcp, second), (hardening, third)])
        threat = try XCTUnwrap(model.threats.first)
        XCTAssertFalse(threat.isOpen, "Mitigated: the only way in is blocked")
        XCTAssertTrue(model.shown(status: .open).isEmpty)
        XCTAssertEqual(model.shown(status: .mitigated, search: "Case 3").map(\.id), [threat.id])
        let blocked = try XCTUnwrap(model.connections.first { $0.from == "identity:staff account" })
        XCTAssertTrue(blocked.isBlocked)
        XCTAssertEqual(blocked.appearances.map(\.investigation.number), [1, 3])
        XCTAssertEqual(blocked.blockingControl?.investigation.number, 3)

        // Saying the link is there again, without evidence, does not undo a control.
        let assumption = investigation(4)
        var fourth = CaseRecord()
        let d = entities([(.identity, "Staff account"), (.service, "Google Workspace")], in: &fourth, at: day(-5))
        _ = try fourth.record(link: d[0], to: d[1], how: "", evidence: [], by: agent, at: day(-5))
        model = ThreatModel(cases: [(inventory, first), (gcp, second), (hardening, third), (assumption, fourth)])
        XCTAssertFalse(try XCTUnwrap(model.threats.first).isOpen)

        // Evidence after the control that it works again reopens it.
        let sign = fourth.record(evidenceFrom: "Workspace", method: "login audit", result: "contractor signed in without 2SV", by: agent, at: day(-2))
        _ = try fourth.record(link: d[0], to: d[1], how: "", evidence: [sign.id], confidence: .verified, likelihood: .likely, by: agent, at: day(-2))
        model = ThreatModel(cases: [(inventory, first), (gcp, second), (hardening, third), (assumption, fourth)])
        XCTAssertTrue(try XCTUnwrap(model.threats.first).isOpen)
        XCTAssertNil(try XCTUnwrap(model.connections.first { $0.from == "identity:staff account" }).blockingControl)
    }

    /// Blocking one way leaves the threat open while another way is open, and its path then shows the way still open.
    func testAThreatStaysOpenWhileAnyWayIsOpen() throws {
        let inv = investigation(1)
        var record = CaseRecord()
        let e = entities([(.other, "Pull request"), (.service, "GitHub"), (.service, "Atlantis"), (.service, "Vercel"), (.service, "Database")],
                         in: &record, at: day(-9))
        let seen = record.record(evidenceFrom: "GitHub", method: "settings", result: "seen", by: agent, at: day(-9))
        _ = try record.record(link: e[0], to: e[1], how: "Opens", evidence: [seen.id], by: agent, at: day(-9))
        let atlantis = try record.record(link: e[1], to: e[2], how: "Comment applies", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(link: e[2], to: e[4], how: "Owner", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(link: e[1], to: e[3], how: "Builds previews", evidence: [seen.id], by: agent, at: day(-9))
        _ = try record.record(link: e[3], to: e[4], how: "Preview has the URL", evidence: [], by: agent, at: day(-9))
        _ = try record.record(control: "Approved reviews only", on: atlantis.id, evidence: [seen.id], by: agent, at: day(-8))

        _ = try record.record(mark: e[0], entryPoint: true, exposure: .credentials, target: nil, why: "Public repository", by: agent, at: day(-9))
        _ = try record.record(mark: e[4], entryPoint: nil, exposure: nil, target: .high, why: "Customer data", by: agent, at: day(-9))
        let model = ThreatModel(cases: [(inv, record)])
        let threat = try XCTUnwrap(model.threats.first)
        XCTAssertTrue(threat.isOpen)
        XCTAssertEqual(threat.path.map(\.to), ["service:github", "service:vercel", "service:database"])
        XCTAssertFalse(threat.isVerified)
        // Every asset on a way from an entry point to a target is drawn, in columns by how far it is from an entry point.
        XCTAssertEqual(model.columns.map { $0.map(\.name) }, [["Pull request"], ["GitHub"], ["Atlantis", "Vercel"], ["Database"]])
        XCTAssertEqual(model.keyConnections.first?.connection.id, "other:pull request→service:github")
    }

    /// An asset reached both directly and through another sits right of both, so that every link on the graph points right.
    func testTheGraphPutsAnAssetRightOfEverythingThatReachesIt() throws {
        var record = CaseRecord()
        let e = entities([(.identity, "Staff"), (.service, "Workspace"), (.service, "GitHub"), (.service, "Database")], in: &record, at: day(-2))
        _ = try record.record(link: e[0], to: e[1], how: "Signs in", evidence: [], by: agent, at: day(-2))
        _ = try record.record(link: e[1], to: e[2], how: "Single sign-on", evidence: [], by: agent, at: day(-2))
        _ = try record.record(link: e[0], to: e[2], how: "Personal token", evidence: [], by: agent, at: day(-2))
        _ = try record.record(link: e[2], to: e[3], how: "Deploy key", evidence: [], by: agent, at: day(-2))
        _ = try record.record(mark: e[0], entryPoint: true, exposure: .credentials, target: nil, why: "Phishable", by: agent, at: day(-2))
        _ = try record.record(mark: e[3], entryPoint: nil, exposure: nil, target: .high, why: "Customer data", by: agent, at: day(-2))
        let model = ThreatModel(cases: [(investigation(1), record)])
        XCTAssertEqual(model.columns.map { $0.map(\.name) }, [["Staff"], ["Workspace"], ["GitHub"], ["Database"]])
    }

    /// An asset no drawn link touches is left off the graph, even one marked both an entry point and a target.
    func testTheGraphLeavesOutAssetsNoLinkTouches() throws {
        var record = CaseRecord()
        let e = entities([(.identity, "Staff"), (.service, "Database"), (.host, "www.kestrel.example")], in: &record, at: day(-2))
        _ = try record.record(link: e[0], to: e[1], how: "Signs in", evidence: [], by: agent, at: day(-2))
        _ = try record.record(mark: e[0], entryPoint: true, exposure: .credentials, target: nil, why: "Phishable", by: agent, at: day(-2))
        _ = try record.record(mark: e[1], entryPoint: nil, exposure: nil, target: .high, why: "Customer data", by: agent, at: day(-2))
        _ = try record.record(mark: e[2], entryPoint: true, exposure: .anyone, target: .medium, why: "Public site", by: agent, at: day(-2))
        let model = ThreatModel(cases: [(investigation(1), record)])
        XCTAssertEqual(model.columns.map { $0.map(\.name) }, [["Staff"], ["Database"]])
    }

    /// Investigations mark entry points and targets on their own entities; for each asset the newest mark of each decides,
    /// so a later Investigation can say an asset is no longer an entry point or matters more as a target.
    func testTheNewestMarkAcrossInvestigationsDecidesEntryPointsAndTargets() throws {
        var first = CaseRecord(), second = CaseRecord()
        let a = entities([(.service, "GitHub"), (.service, "Database")], in: &first, at: day(-9))
        let seen = first.record(evidenceFrom: "GitHub", method: "deploy.yml", result: "deploys", by: agent, at: day(-9))
        _ = try first.record(link: a[0], to: a[1], how: "Deploy key", evidence: [seen.id], by: agent, at: day(-9))
        XCTAssertThrowsError(try first.record(mark: "E-9", entryPoint: true, exposure: .credentials, target: nil, why: "x", by: agent, at: day(-9)))
        XCTAssertThrowsError(try first.record(mark: a[0], entryPoint: nil, exposure: nil, target: nil, why: "x", by: agent, at: day(-9)), "A mark says something")
        XCTAssertThrowsError(try first.record(mark: a[0], entryPoint: true, exposure: .credentials, target: nil, why: " ", by: agent, at: day(-9)), "A mark says why")
        let mark = try first.record(mark: "e-1", entryPoint: true, exposure: .credentials, target: nil, why: "Anyone with a token pushes", by: agent, at: day(-9))
        XCTAssertEqual(mark.id, "M-1")
        _ = try first.record(mark: a[1], entryPoint: nil, exposure: nil, target: .medium, why: "Staging copy", by: agent, at: day(-9))

        let b = entities([(.service, "github"), (.service, "database")], in: &second, at: day(-3))
        _ = try second.record(mark: b[1], entryPoint: nil, exposure: nil, target: .critical, why: "It is production", by: agent, at: day(-3))
        var model = ThreatModel(cases: [(investigation(1), first), (investigation(2), second)])
        let threat = try XCTUnwrap(model.threats.first)
        XCTAssertEqual(threat.impact, .critical, "the newer impact")
        XCTAssertEqual(threat.target.target?.investigation.number, 2)
        XCTAssertEqual(threat.entry.entry?.mark.why, "Anyone with a token pushes")

        _ = try second.record(mark: b[0], entryPoint: false, exposure: nil, target: nil, why: "Pushes need SSO now", by: agent, at: day(-2))
        model = ThreatModel(cases: [(investigation(1), first), (investigation(2), second)])
        XCTAssertTrue(model.threats.isEmpty, "no longer an entry point")
        XCTAssertNil(model.nodes["service:github"]?.entry)

        _ = try second.record(mark: b[0], entryPoint: true, exposure: .credentials, target: nil, why: "SSO exempts bots", by: agent, at: day(-1))
        _ = try second.record(mark: b[1], entryPoint: nil, exposure: nil, target: CaseRecord.Mark.Target.none, why: "Decommissioned", by: agent, at: day(-1))
        model = ThreatModel(cases: [(investigation(1), first), (investigation(2), second)])
        XCTAssertTrue(model.threats.isEmpty, "no longer a target")
        XCTAssertNil(model.nodes["service:database"]?.impact)
        XCTAssertNotNil(model.nodes["service:github"]?.entry)
    }

    func testSharedAddressesDoNotJoinServicesOrCreateThreats() throws {
        for ip in ["192.0.2.10", "2001:db8::10"] {
            var first = CaseRecord(), second = CaseRecord()
            let entry = first.record(entity: .service, name: "Form", detail: nil, by: agent, at: now)
            let api = first.record(entity: .host, name: "API", detail: nil, identifiers: ["api.example", ip], by: agent, at: now)
            try first.record(mark: entry.id, entryPoint: true, exposure: .anyone, target: nil, why: "Public", by: agent, at: now)
            try first.record(link: entry.id, to: api.id, how: "Submits orders", evidence: [], by: agent, at: now)

            let orders = second.record(entity: .service, name: "Orders", detail: nil, identifiers: ["API.example"], by: agent, at: now)
            let payroll = second.record(entity: .service, name: "Payroll", detail: nil, identifiers: ["payroll.example", ip], by: agent, at: now)
            try second.record(mark: orders.id, entryPoint: nil, exposure: nil, target: .medium, why: "Order delays", by: agent, at: day(-1))
            try second.record(mark: payroll.id, entryPoint: nil, exposure: nil, target: .critical, why: "Salary records", by: agent, at: now)

            let cases = [(investigation(1), first), (investigation(2), second)]
            let assets = AssetBoard.assets(from: cases)
            XCTAssertEqual(assets.count, 3)
            XCTAssertEqual(assets.filter { $0.identifiers.contains(ip) }.count, 2, "Keep both observations")
            let model = ThreatModel(cases: cases)
            XCTAssertEqual(model.threats.map(\.impact), [.medium], "Only the matching hostname connects to the form")
        }
    }

    /// Links and marks recorded under different names for one asset meet when its entities share an identifier.
    func testAnIdentifierJoinsLinksAndMarksRecordedUnderDifferentNames() throws {
        var first = CaseRecord(), second = CaseRecord()
        let a = entities([(.service, "SSO portal")], in: &first, at: day(-4))
        let aws = first.record(entity: .service, name: "AWS 762074681397", detail: nil, identifiers: ["762074681397"], by: agent, at: day(-4))
        _ = try first.record(link: a[0], to: aws.id, how: "PowerUserAccess", evidence: [], by: agent, at: day(-4))
        _ = try first.record(mark: a[0], entryPoint: true, exposure: .credentialsAndMFA, target: nil, why: "Internet facing", by: agent, at: day(-4))
        let account = second.record(entity: .other, name: "AWS account 762074681397", detail: nil, identifiers: ["762074681397"], by: agent, at: day(-2))
        _ = try second.record(mark: account.id, entryPoint: nil, exposure: nil, target: .critical, why: "Admin key", by: agent, at: day(-2))

        let model = ThreatModel(cases: [(investigation(1), first), (investigation(2), second)])
        let threat = try XCTUnwrap(model.threats.first)
        XCTAssertEqual(threat.target.name, "AWS account 762074681397")
        XCTAssertEqual(threat.impact, .critical)
        XCTAssertEqual(threat.exposure, .credentialsAndMFA)
    }

    /// An entry point says how exposed it is, and threats rank by that and their impact together: a high target anyone can
    /// reach before a critical one only an attacker with credentials and a second factor can.
    func testExposureRanksThreatsWithImpact() throws {
        var record = CaseRecord()
        let e = entities([(.other, "Public form"), (.service, "SSO portal"), (.service, "Wiki"), (.service, "AWS")], in: &record, at: day(-2))
        XCTAssertThrowsError(try record.record(mark: e[0], entryPoint: true, exposure: nil, target: nil, why: "Public", by: agent, at: day(-2)),
                             "an entry point says how exposed it is")
        _ = try record.record(mark: e[0], entryPoint: true, exposure: .anyone, target: nil, why: "No sign-in", by: agent, at: day(-2))
        _ = try record.record(mark: e[1], entryPoint: true, exposure: .credentialsAndMFA, target: nil, why: "Passkeys", by: agent, at: day(-2))
        _ = try record.record(mark: e[2], entryPoint: nil, exposure: nil, target: .high, why: "Runbooks", by: agent, at: day(-2))
        _ = try record.record(mark: e[3], entryPoint: nil, exposure: nil, target: .critical, why: "Production", by: agent, at: day(-2))
        _ = try record.record(link: e[0], to: e[2], how: "Posts to it", evidence: [], confidence: .assumed, likelihood: .veryLikely, assumptions: "Posting enabled", by: agent, at: day(-2))
        _ = try record.record(link: e[1], to: e[3], how: "Signs in", evidence: [], by: agent, at: day(-2))

        let model = ThreatModel(cases: [(investigation(1), record)])
        XCTAssertEqual(model.threats.map(\.id), ["other:public form→service:wiki", "service:sso portal→service:aws"])
        let link = try XCTUnwrap(model.keyConnections.first { $0.connection.to == "service:wiki" })
        XCTAssertEqual(link.affected.map(\.target.name), ["Wiki"], "Block First should show only threats using the recommended link")
        XCTAssertEqual(model.shown(search: "   "), model.threats)
        XCTAssertEqual(model.shown(search: "WIKI form").map(\.target.name), ["Wiki"])
        XCTAssertTrue(model.shown(search: "Wiki portal").isEmpty)
        XCTAssertEqual(model.shown(status: .open, minimumImpact: .critical).map(\.target.name), ["AWS"])
        XCTAssertTrue(model.shown(minimumImpact: .critical, search: "form").isEmpty)
    }

    /// Recording an entity under a name close to one already in Assets is pointed at that name, so links join up.
    func testANearNameIsPointedAtTheAssetAlreadyRecorded() throws {
        var record = CaseRecord()
        record.record(entity: .service, name: "Google Kubernetes Engine (GKE)", detail: nil, by: agent, at: day(-3))
        record.record(entity: .service, name: "Google Cloud", detail: nil, by: agent, at: day(-3))
        let assets = AssetBoard.assets(from: [(investigation(1), record)])

        XCTAssertEqual(ThreatModel.similarAsset(kind: .service, name: "GKE", in: assets)?.name, "Google Kubernetes Engine (GKE)")
        XCTAssertEqual(ThreatModel.similarAsset(kind: .other, name: "google  cloud", in: assets)?.name, "Google Cloud")
        XCTAssertNil(ThreatModel.similarAsset(kind: .service, name: "Google Cloud", in: assets), "The same asset needs no pointing")
        XCTAssertNil(ThreatModel.similarAsset(kind: .service, name: "Vercel", in: assets))
    }
}
