// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import PionCore
import XCTest

/// The Assets window: what Investigations recorded about each host, identity and service, gathered across them.
final class AssetBoardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let agent = CaseActor.agent(UUID())

    private func day(_ offset: Double) -> Date { now.addingTimeInterval(offset * 86_400) }

    private func investigation(_ number: Int, _ title: String, severity: Investigation.Severity?, status: Investigation.Status = .open) -> Investigation {
        Investigation(id: UUID(), number: number, title: title, objective: "", severity: severity, champion: "Ada",
                      status: status, openedAt: day(-30))
    }

    /// Two Investigations that both name the laptop lt-0423, one closed; the first also names an account and an IP.
    private func cases() throws -> [(Investigation, CaseRecord)] {
        let phishing = investigation(1, "Phishing at finance", severity: .high)
        var first = CaseRecord()
        first.record(entity: .host, name: "LT-0423", detail: "Finance laptop", by: agent, at: day(-10))
        first.record(entity: .identity, name: "j.doe@kestrel.example", detail: nil, by: agent, at: day(-11))
        first.record(entity: .indicator, name: "203.0.113.7", detail: nil, by: agent, at: day(-9))
        first.record(evidenceFrom: "Okta", method: "system-log", result: "sign-in from 203.0.113.7", by: agent, at: day(-9))
        try first.record(finding: "j.doe signed in from a known bad address on lt-0423", evidence: ["V-1"], confidence: .high,
                         entities: ["lt-0423", "E-2"], by: agent, at: day(-8))
        try first.record(finding: "Nothing reached the file server", evidence: ["V-1"], confidence: .low,
                         entities: ["fs-01"], by: agent, at: day(-8))

        let malware = investigation(2, "Malware alert", severity: .critical, status: .closed)
        var second = CaseRecord()
        second.record(entity: .host, name: "lt-0423", detail: "Reimaged", by: agent, at: day(-40))
        second.record(entity: .service, name: "payroll", detail: nil, by: agent, at: day(-2))
        second.record(evidenceFrom: "Falcon", method: "detections", result: "quarantined", by: agent, at: day(-40))
        try second.record(finding: "Malware ran on LT-0423", evidence: ["V-1"], confidence: .medium, entities: ["LT-0423"], by: agent, at: day(-40))
        return [(phishing, first), (malware, second)]
    }

    func testAnAssetGathersEveryInvestigationThatNamesItWithTheFindingsThatNameIt() throws {
        let assets = AssetBoard.assets(from: try cases())
        let laptop = try XCTUnwrap(assets.first { $0.name.lowercased() == "lt-0423" })
        XCTAssertEqual(assets.filter { $0.kind == .host }.count, 1, "the same name in another case is the same asset")
        XCTAssertEqual(laptop.appearances.map(\.investigation.number), [1, 2], "most recently seen first")
        XCTAssertEqual(laptop.name, "LT-0423", "named as most recently recorded")
        XCTAssertEqual(laptop.detail, "Finance laptop")
        XCTAssertEqual(laptop.firstSeen, day(-40))
        XCTAssertEqual(laptop.lastSeen, day(-10))
        XCTAssertEqual(laptop.appearances[0].findings.map(\.claim), ["j.doe signed in from a known bad address on lt-0423"],
                       "a finding names it by name, its case ignored, and not one naming something else")
        XCTAssertEqual(laptop.appearances[0].evidence.map(\.source), ["Okta"], "with the evidence those findings cite")
        XCTAssertEqual(laptop.findingCount, 2)
        XCTAssertEqual(laptop.highConfidenceFindings, 1)
        XCTAssertEqual(laptop.openSeverity, .high, "the closed critical case no longer counts towards its open severity")
        XCTAssertEqual(laptop.worstSeverity, .critical)

        let account = try XCTUnwrap(assets.first { $0.kind == .identity })
        XCTAssertEqual(account.findingCount, 1, "a finding may name an entity by its ID in that case")
        XCTAssertNil(assets.first { $0.kind == .service }?.openSeverity, "only in a closed case")
    }

    /// Ask… in Assets offers what agents recorded about the asset: the entity, and the findings and evidence naming it.
    func testAskingAboutAnAssetOffersOnlyWhatAgentsRecorded() throws {
        let scout = UUID()
        var record = CaseRecord()
        record.record(entity: .host, name: "LT-0423", detail: "Finance laptop", by: .agent(scout), at: day(-3))
        record.record(evidenceFrom: "Okta", method: "system-log", result: "sign-in from 203.0.113.7", by: .champion("Ada"), at: day(-2))
        try record.record(finding: "Signed in from a bad address", evidence: ["V-1"], confidence: .high, entities: ["LT-0423"],
                          by: .agent(scout), at: day(-1))
        let asset = try XCTUnwrap(AssetBoard.assets(from: [(investigation(1, "Phishing", severity: .high), record)]).first)
        let questions = asset.questions
        XCTAssertEqual(questions.map(\.recordID), ["E-1", "F-1"], "the champion collected V-1")
        XCTAssertEqual(Set(questions.map(\.agentID)), [scout])
        XCTAssertTrue(questions[1].record.contains("Signed in from a bad address"), questions[1].record)
    }

    func testFiltersNarrowAndOrderTheAssets() throws {
        let assets = AssetBoard.assets(from: try cases())
        func names(_ board: AssetBoard) -> [String] { board.shown(assets, now: now).map(\.name) }

        XCTAssertEqual(names(AssetBoard(kinds: .all)), ["LT-0423", "j.doe@kestrel.example"],
                       "hosts, identities and services in open cases, the worst open severity first, then the latest seen")
        XCTAssertEqual(names(AssetBoard(kinds: .all, scope: .all)), ["payroll", "LT-0423", "j.doe@kestrel.example"],
                       "across closed cases too, ranked by their worst severity")
        XCTAssertEqual(names(AssetBoard(kinds: .indicators)), ["203.0.113.7"])
        XCTAssertEqual(names(AssetBoard(kinds: .everything)).count, 3)
        XCTAssertEqual(names(AssetBoard(kinds: .all, scope: .all, minimumSeverity: .critical)), ["payroll", "LT-0423"])
        XCTAssertEqual(names(AssetBoard(kinds: .all, scope: .all, seenWithin: 7)), ["payroll"])
        XCTAssertEqual(names(AssetBoard(kinds: .all, scope: .all, order: .name)), ["j.doe@kestrel.example", "LT-0423", "payroll"])
        XCTAssertEqual(names(AssetBoard(kinds: .all, scope: .all, order: .findings)).first, "LT-0423")
        XCTAssertEqual(names(AssetBoard(search: "laptop")), ["LT-0423"], "its detail matches")
        XCTAssertEqual(names(AssetBoard(scope: .all, search: "INV-0002")), ["payroll", "LT-0423"], "an Investigation it is in matches")
        XCTAssertEqual(names(AssetBoard(search: "malware")), [], "a closed case is outside the open scope")
    }

    /// Every case names hosts and accounts that matter only there. The window starts with those more than one
    /// Investigation recorded, or the threat model uses; a search looks through them all.
    func testKeyAssetsAreThoseSeveralInvestigationsRecordedOrTheThreatModelUses() throws {
        var cases = try cases()
        for (kind, name) in [(CaseRecord.Entity.Kind.service, "Default Blueprint"), (.service, "vpn"), (.host, "db-01"), (.identity, "deploy")] {
            cases[0].1.record(entity: kind, name: name, detail: nil, by: agent, at: day(-1))
        }
        let ids = Dictionary(uniqueKeysWithValues: cases[0].1.activeEntities.map { ($0.name, $0.id) })
        try cases[0].1.record(link: XCTUnwrap(ids["vpn"]), to: XCTUnwrap(ids["db-01"]), how: "", evidence: [], by: agent, at: day(-1))
        try cases[0].1.record(mark: XCTUnwrap(ids["deploy"]), entryPoint: true, exposure: .credentials, target: nil, why: "Used from outside", by: agent, at: day(-1))
        let assets = AssetBoard.assets(from: cases)
        func names(_ board: AssetBoard) -> [String] { board.shown(assets, now: now).map(\.name) }
        XCTAssertEqual(names(AssetBoard(order: .name)), ["db-01", "deploy", "LT-0423", "vpn"], "either end of a link, a mark, or two cases")
        XCTAssertEqual(names(AssetBoard(kinds: .all, order: .name)), ["db-01", "Default Blueprint", "deploy", "j.doe@kestrel.example", "LT-0423", "vpn"])
        XCTAssertEqual(names(AssetBoard(search: "blueprint")), ["Default Blueprint"])
        XCTAssertEqual(names(AssetBoard(search: "203.0.113.7")), [], "an indicator is no asset, searched for or not")

        // A mark withdrawn since no longer makes it one.
        try cases[0].1.record(mark: XCTUnwrap(ids["deploy"]), entryPoint: false, exposure: nil, target: nil, why: "Keys revoked", by: agent, at: day(-0.5))
        XCTAssertEqual(AssetBoard(order: .name).shown(AssetBoard.assets(from: cases), now: now).map(\.name), ["db-01", "LT-0423", "vpn"])

        // Two names of one thing in one case are still one Investigation's.
        var twice = CaseRecord()
        twice.record(entity: .service, name: "Iru", detail: nil, identifiers: ["kestrel.iru.com"], by: agent, at: day(-1))
        twice.record(entity: .service, name: "Kandji", detail: nil, identifiers: ["kestrel.iru.com"], by: agent, at: day(-1))
        XCTAssertEqual(AssetBoard().shown(AssetBoard.assets(from: [(investigation(4, "Macs", severity: .low), twice)]), now: now).count, 0)
    }

    func testAssetsAlikeInEveryOtherWayGoByName() {
        var record = CaseRecord()
        for name in ["web-02", "Web-01", "db-01"] { record.record(entity: .host, name: name, detail: nil, by: agent, at: day(-1)) }
        let assets = AssetBoard.assets(from: [(investigation(3, "Scan", severity: .low), record)])
        XCTAssertEqual(AssetBoard(kinds: .all).shown(assets, now: now).map(\.name), ["db-01", "Web-01", "web-02"], "the same each time the window draws")
    }

    func testTheSummaryCountsWhatNeedsAttention() throws {
        let summary = AssetBoard.summary(of: AssetBoard.assets(from: try cases()), now: now)
        XCTAssertEqual(summary.assets, 3, "hosts, identities and services; not indicators")
        XCTAssertEqual(summary.inOpenInvestigations, 2)
        XCTAssertEqual(summary.highOrCritical, 2, "high or critical among open cases")
        XCTAssertEqual(summary.seenThisWeek, 1)
    }

    /// Entities sharing an identifier are one asset whatever their names or kinds, and one asset gathers every identifier
    /// recorded for it; without one, the kind and name decide as before.
    func testEntitiesSharingAnIdentifierAreOneAsset() throws {
        var first = CaseRecord(), second = CaseRecord(), third = CaseRecord()
        first.record(entity: .service, name: "AWS 762074681397", detail: nil, identifiers: ["762074681397"], by: agent, at: day(-9))
        second.record(entity: .other, name: "AWS account 762074681397", detail: "Production", identifiers: [" 762074681397 ", "arn:aws:iam::762074681397:root"],
                      by: agent, at: day(-3))
        third.record(entity: .service, name: "aws 762074681397", detail: nil, by: agent, at: day(-5))
        third.record(entity: .service, name: "AWS sandbox", detail: nil, identifiers: ["111122223333"], by: agent, at: day(-5))
        let assets = AssetBoard.assets(from: [(investigation(1, "A", severity: .low), first), (investigation(2, "B", severity: .high), second),
                                              (investigation(3, "C", severity: nil), third)])
        XCTAssertEqual(assets.count, 2)
        let account = try XCTUnwrap(assets.first { $0.appearances.count == 3 })
        XCTAssertEqual(account.name, "AWS account 762074681397", "the newest name")
        XCTAssertEqual(account.identifiers, ["762074681397", "arn:aws:iam::762074681397:root"])
        XCTAssertEqual(account.id, "other:aws account 762074681397", "the first of its kinds and names, in order, stands for it")

        var record = CaseRecord()
        record.record(entity: .host, name: "web-1", detail: nil, identifiers: ["10.0.0.5"], by: agent, at: day(-2))
        let again = record.record(entity: .host, name: "WEB-1", detail: nil, identifiers: ["i-0abc", "10.0.0.5"], by: agent, at: day(-1))
        XCTAssertEqual(again.identifiers, ["10.0.0.5", "i-0abc"], "recording it again adds what is new")
    }

}
