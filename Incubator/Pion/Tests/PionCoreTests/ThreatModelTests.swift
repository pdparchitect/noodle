import Foundation
import PionCore
import XCTest

/// The threat model: links between assets that Investigations record, controls that block them, and the open paths
/// from the champion's entry points to the targets as the threats.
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
        let verified = try record.record(link: "e-1", to: "e-2", how: "", evidence: [config.id], by: agent, at: day(-4))
        XCTAssertEqual(verified.id, "L-1", "The same two ends are the same link")
        XCTAssertEqual(verified.evidence, ["V-1"])
        XCTAssertEqual(verified.verifiedAt, day(-4))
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

        let scope = ThreatScope(entryPoints: ["identity:staff account"], targets: ["service:production postgres": .critical])
        var model = ThreatModel(cases: [(inventory, first), (gcp, second)], scope: scope)
        XCTAssertEqual(model.threats.count, 1)
        var threat = try XCTUnwrap(model.threats.first)
        XCTAssertTrue(threat.isOpen)
        XCTAssertFalse(threat.isVerified, "One link on the way is only assumed")
        XCTAssertEqual(threat.path.map(\.to), ["service:google workspace", "service:google cloud", "service:production postgres"])
        XCTAssertEqual(threat.impact, .critical)

        // A third Investigation blocks the sign-in with 2-step verification.
        let hardening = investigation(3, status: .closed)
        var third = CaseRecord()
        let c = entities([(.identity, "Staff Account"), (.service, "Google Workspace")], in: &third, at: day(-10))
        let report = third.record(evidenceFrom: "Workspace", method: "2SV report", result: "enforced for all", by: agent, at: day(-10))
        _ = try third.record(link: c[0], to: c[1], how: "", evidence: [], by: agent, at: day(-10))
        _ = try third.record(control: "Security keys enforced", on: "L-1", evidence: [report.id], by: agent, at: day(-10))
        model = ThreatModel(cases: [(inventory, first), (gcp, second), (hardening, third)], scope: scope)
        threat = try XCTUnwrap(model.threats.first)
        XCTAssertFalse(threat.isOpen, "Mitigated: the only way in is blocked")
        let blocked = try XCTUnwrap(model.connections.first { $0.from == "identity:staff account" })
        XCTAssertTrue(blocked.isBlocked)
        XCTAssertEqual(blocked.appearances.map(\.investigation.number), [1, 3])
        XCTAssertEqual(blocked.blockingControl?.investigation.number, 3)

        // Saying the link is there again, without evidence, does not undo a control.
        let assumption = investigation(4)
        var fourth = CaseRecord()
        let d = entities([(.identity, "Staff account"), (.service, "Google Workspace")], in: &fourth, at: day(-5))
        _ = try fourth.record(link: d[0], to: d[1], how: "", evidence: [], by: agent, at: day(-5))
        model = ThreatModel(cases: [(inventory, first), (gcp, second), (hardening, third), (assumption, fourth)], scope: scope)
        XCTAssertFalse(try XCTUnwrap(model.threats.first).isOpen)

        // Evidence after the control that it works again reopens it.
        let sign = fourth.record(evidenceFrom: "Workspace", method: "login audit", result: "contractor signed in without 2SV", by: agent, at: day(-2))
        _ = try fourth.record(link: d[0], to: d[1], how: "", evidence: [sign.id], by: agent, at: day(-2))
        model = ThreatModel(cases: [(inventory, first), (gcp, second), (hardening, third), (assumption, fourth)], scope: scope)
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

        let model = ThreatModel(cases: [(inv, record)], scope: ThreatScope(entryPoints: ["other:pull request"], targets: ["service:database": .high]))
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
        let model = ThreatModel(cases: [(investigation(1), record)],
                                scope: ThreatScope(entryPoints: ["identity:staff"], targets: ["service:database": .high]))
        XCTAssertEqual(model.columns.map { $0.map(\.name) }, [["Staff"], ["Workspace"], ["GitHub"], ["Database"]])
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
