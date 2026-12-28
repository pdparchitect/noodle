// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own OpenAPI document of the Drata V2 reads, written from Drata's reference,
/// and every answer the stand-in gives for a success is built through it, so a parameter Drata does not take, or a field
/// the adapter reads that the reference does not describe, fails here.
final class DrataTests: XCTestCase {
    private let drata = try! Drata.preset.makeConnection(name: "Drata", values: ["region": "public-api.drata.com"])
    private let contract = try! ProviderContract("drata")

    private func answer(_ path: String, _ payload: [String: Any], on service: FakeService) throws {
        service.answers["/public/v2" + path] = (200, try contract.openAPIResponse("GET", path, payload))
    }

    private func refuse(_ path: String, _ status: Int, _ message: String, on service: FakeService) throws {
        service.answers["/public/v2" + path] = (status, try contract.openAPIResponse("GET", path, status: status,
            ["statusCode": status, "message": message, "code": status]))
    }

    private func page(_ items: [[String: Any]], cursor: String? = nil, total: Int? = nil) -> [String: Any] {
        var pagination: [String: Any] = ["cursor": cursor ?? NSNull()]
        if let total { pagination["totalCount"] = total }
        return ["data": items, "pagination": pagination]
    }

    private func workspaces(on service: FakeService) throws {
        try answer("/workspaces", page([["id": 4, "primary": false, "name": "Labs"], ["id": 1, "primary": true, "name": "Kestrel"]], total: 2), on: service)
    }

    private func user(_ id: Int, _ email: String) -> [String: Any] { ["id": id, "email": email, "firstName": NSNull(), "lastName": NSNull()] }

    /// Every value of a parameter the request repeats, such as expand[].
    private func values(_ request: URLRequest?, _ name: String) -> [String] {
        (request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []).filter { $0.name == name }.compactMap(\.value)
    }

    /// A list parameter's values, which come as name[] and which the shared check leaves alone, are each among those
    /// the document lists for it.
    private func validateListValues(_ request: URLRequest) throws {
        let paths = try XCTUnwrap(contract.document["paths"] as? [String: [String: Any]])
        let path = String(request.url!.path.dropFirst("/public/v2".count))
        let template = try XCTUnwrap(paths.keys.first { template in
            path.range(of: "^" + template.replacingOccurrences(of: #"\{[^}]+\}"#, with: "[^/]+", options: .regularExpression) + "$",
                       options: .regularExpression) != nil
        }, path)
        let parameters = (paths[template]?["get"] as? [String: Any])?["parameters"] as? [[String: Any]] ?? []
        for item in URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] where item.name.hasSuffix("[]") {
            let parameter = try XCTUnwrap(parameters.first { $0["name"] as? String == item.name }, item.name)
            let allowed = ((parameter["schema"] as? [String: Any])?["items"] as? [String: Any])?["enum"] as? [String] ?? []
            guard allowed.contains(item.value ?? "") else { throw ProviderContract.Violation("\(item.name)=\(item.value ?? "") is not a value Drata takes") }
        }
    }

    /// Every request sent so far is a read the document describes, with parameters and values it takes.
    private func assertContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url!.absoluteString, file: file, line: line)
            XCTAssertNoThrow(try validateListValues(request), request.url!.absoluteString, file: file, line: line)
        }
    }

    func testThePresetSendsTheKeyAsABearerTokenToTheChosenRegion() async throws {
        XCTAssertEqual(drata.endpoint.absoluteString, "https://public-api.drata.com/public/v2")
        XCTAssertEqual(drata.tokenHeader, "Authorization")
        XCTAssertEqual(drata.tokenScheme, "Bearer")
        XCTAssertEqual(drata.adapter, "drata")
        let europe = try Drata.preset.makeConnection(name: "Drata", values: ["region": "public-api.eu.drata.com"])
        XCTAssertEqual(europe.endpoint.absoluteString, "https://public-api.eu.drata.com/public/v2")
        XCTAssertThrowsError(try Drata.preset.makeConnection(name: "Drata", values: ["region": "drata.example.com"]), "only Drata's regions")
        XCTAssertTrue(Drata.setup.contains { $0.contains("`https://app.drata.com/account-settings/api-keys`") }, "the step links the API keys page")
        XCTAssertTrue(Drata.setup.contains { $0.contains("**Custom**") && $0.contains("**Controls › List Controls**") && $0.contains("**Risk Management › List Risks**") })
        let listed = try JSONSerialization.jsonObject(with: try await Drata.adapter.tools(for: drata)) as? [String: Any]
        XCTAssertEqual((listed?["tools"] as? [Any])?.count, 7, "every operation, all reads")
    }

    func testControlsInThePrimaryWorkspaceNameThoseNotReadyOrWithoutAnOwner() async throws {
        let service = FakeService()
        try workspaces(on: service)
        let flags: (Bool, Bool, Bool) -> [String: Any] = { ready, owner, evidence in
            ["hasEvidence": evidence, "hasPolicy": true, "isReady": ready, "hasOwner": owner, "isMonitored": true]
        }
        try answer("/workspaces/1/controls", page([
            ["id": 11, "code": "DCF-12", "name": "Access reviews", "updatedAt": "2026-11-20T10:00:00.000Z", "frameworkTags": ["SOC_2", "ISO270012022"],
             "flags": flags(false, true, false), "owners": ["data": [user(7, "ana@kestrel.example")], "totalCount": 1]],
            ["id": 12, "code": "DCF-31", "name": "Encryption at rest", "updatedAt": "2026-11-21T10:00:00.000Z", "frameworkTags": ["SOC_2"],
             "flags": flags(true, false, true), "owners": ["data": [], "totalCount": 0]],
            ["id": 13, "code": "DCF-40", "name": "Security awareness training", "updatedAt": "2026-11-22T10:00:00.000Z", "frameworkTags": ["ISO270012022"],
             "flags": flags(true, true, true), "owners": ["data": [user(8, "ben@kestrel.example")], "totalCount": 1]],
        ], cursor: "eyJpZCI6MTN9", total: 140), on: service)
        let result = try await callTool(Drata.adapter, "controls", #"{"limit":3}"#, on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["Workspace Kestrel (1)", "3 controls (Drata counted 140): 2 ready, 1 not ready, 1 without an owner, 1 without evidence.",
                     "DCF-12 Access reviews [not ready, no evidence] — ana@kestrel.example; SOC_2, ISO270012022",
                     "DCF-31 Encryption at rest — no owner; SOC_2", "ask again with cursor eyJpZCI6MTN9 for more"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        XCTAssertFalse(result.text.contains("DCF-40"), "a ready control with an owner is no exception")
        let sent = service.requests.last
        XCTAssertEqual(values(sent, "expand[]").sorted(), ["flags", "frameworkTags", "owners"])
        XCTAssertEqual(queryItems(sent)["isArchived"], "false")
        XCTAssertEqual(queryItems(sent)["size"], "3")
        XCTAssertEqual(queryItems(sent)["includeTotalCount"], "true")
        assertContract(service)

        try answer("/workspaces/4/controls", page([
            ["id": 41, "code": "DCF-12", "name": "Access reviews", "updatedAt": "2026-11-20T10:00:00.000Z", "frameworkTags": ["ISO270012022"],
             "flags": flags(false, true, true), "owners": ["data": [user(7, "ana@kestrel.example")], "totalCount": 1]],
            ["id": 42, "code": "DCF-90", "name": "Supplier reviews", "updatedAt": "2026-11-20T10:00:00.000Z", "frameworkTags": ["ISO270012022", "SOC_2"],
             "flags": ["hasEvidence": NSNull(), "hasPolicy": NSNull(), "isReady": NSNull(), "hasOwner": false, "isMonitored": false]],
            ["id": 43, "code": "DCF-91", "name": "Privacy notices", "updatedAt": "2026-11-20T10:00:00.000Z", "frameworkTags": ["GDPR"],
             "flags": flags(false, true, true)],
        ]), on: service)
        let iso = try await callTool(Drata.adapter, "controls", #"{"framework":"iso270012022","notReady":true,"workspace":4,"cursor":"eyJpZCI6MTN9"}"#,
                                     on: service, in: drata)
        XCTAssertTrue(iso.text.contains("Workspace 4, read"), iso.text)
        XCTAssertTrue(iso.text.contains("2 controls not ready tagged ISO270012022, of 3 read"), iso.text)
        XCTAssertTrue(iso.text.contains("DCF-90 Supplier reviews [not ready, no test] — no owner; ISO270012022, SOC_2"), iso.text)
        XCTAssertFalse(iso.text.contains("DCF-91"), "another framework's control is left out")
        XCTAssertEqual(service.requests.last?.url?.path, "/public/v2/workspaces/4/controls", "a workspace given needs no lookup")
        XCTAssertEqual(queryItems(service.requests.last)["isReady"], "false")
        XCTAssertNil(queryItems(service.requests.last)["includeTotalCount"], "Drata counts on the first page only")
        assertContract(service)
    }

    func testMonitoringTestsListThoseFailingWithTheirControls() async throws {
        let service = FakeService()
        try workspaces(on: service)
        try answer("/workspaces/1/monitoring-tests", page([
            ["id": 901, "testId": 42, "name": "MFA on the identity provider", "checkResultStatus": "FAILED", "checkStatus": "ENABLED",
             "lastPassedAt": "2026-10-01T08:00:00.000Z", "failedSince": "2026-10-02T08:00:00.000Z",
             "controls": [["id": 11, "code": "DCF-12", "name": "Access reviews"], ["id": 14, "code": "DCF-8", "name": "MFA"]]],
            ["id": 902, "testId": 77, "name": "Backups enabled", "checkResultStatus": "FAILED", "checkStatus": "ENABLED",
             "lastPassedAt": NSNull(), "failedSince": "2026-11-30T08:00:00.000Z", "controls": []],
        ], total: 2), on: service)
        let result = try await callTool(Drata.adapter, "monitoring-tests", "{}", on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["2 monitoring tests with the latest result failed.",
                     "MFA on the identity provider [FAILED, ENABLED] failing since 2026-10-02, last passed 2026-10-01; controls DCF-12, DCF-8",
                     "Backups enabled [FAILED, ENABLED] failing since 2026-11-30, never passed"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        XCTAssertEqual(queryItems(service.requests.last)["checkResultStatus"], "FAILED")
        XCTAssertEqual(values(service.requests.last, "expand[]"), ["controls"])
        assertContract(service)
    }

    func testEvidenceNeedingAttentionWithRenewalDatesAndOwners() async throws {
        let service = FakeService()
        try workspaces(on: service)
        try answer("/workspaces/1/evidence", page([
            ["id": 5, "name": "Penetration test report", "status": "EXPIRED", "renewalDate": "2025-11-01", "renewalScheduleType": "ONE_YEAR",
             "updatedAt": "2024-11-01T09:00:00.000Z", "owners": ["data": [user(7, "ana@kestrel.example")], "totalCount": 2],
             "controls": ["data": [["id": 20, "code": "DCF-55", "name": "Penetration testing", "isReady": false]], "totalCount": 1]],
            ["id": 6, "name": "Board minutes", "status": "NEEDS_ARTIFACT", "renewalDate": NSNull(), "renewalScheduleType": NSNull(),
             "updatedAt": "2026-01-01T09:00:00.000Z"],
        ]), on: service)
        let result = try await callTool(Drata.adapter, "evidence", "{}", on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["2 evidence items needing attention, 1 past their renewal date.",
                     "Penetration test report [EXPIRED, renewal 2025-11-01, ONE_YEAR] — ana@kestrel.example and 1 more; controls DCF-55",
                     "Board minutes [NEEDS_ARTIFACT, renewal ?, no schedule] — no owner"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        let sent = service.requests.last
        XCTAssertEqual(values(sent, "evidenceStatuses[]").sorted(), ["EXPIRED", "EXPIRING_SOON", "NEEDS_ARTIFACT", "TEST_ERROR", "TEST_FAILED"])
        XCTAssertNil(queryItems(sent)["includeTotalCount"], "the evidence list takes no count")
        assertContract(service)
    }

    func testPersonnelCountFailingChecksAndNameWhoFailsThem() async throws {
        let service = FakeService()
        let check: (String, String, String?) -> [String: Any] = { type, status, expires in
            ["type": type, "status": status, "expiresAt": expires ?? NSNull(), "lastCheckedAt": "2026-12-07T00:00:00.000Z", "completionDate": NSNull()]
        }
        try answer("/personnel", page([
            ["id": 1, "user": user(7, "ana@kestrel.example"), "employmentStatus": "CURRENT_EMPLOYEE", "startedAt": "2024-03-01T00:00:00.000Z",
             "separatedAt": NSNull(), "complianceChecks": [check("FULL_COMPLIANCE", "FAIL", nil), check("SECURITY_TRAINING", "FAIL", "2026-10-01T00:00:00.000Z"),
                                                          check("ACCEPTED_POLICIES", "FAIL", nil), check("HDD_ENCRYPTION", "PASS", nil)]],
            ["id": 2, "user": user(8, "ben@kestrel.example"), "employmentStatus": "CURRENT_CONTRACTOR", "startedAt": "2025-06-01T00:00:00.000Z",
             "complianceChecks": [check("FULL_COMPLIANCE", "FAIL", nil), check("SECURITY_TRAINING", "MISCONFIGURED", nil)]],
            ["id": 3, "user": user(9, "cy@kestrel.example"), "employmentStatus": "CURRENT_EMPLOYEE", "startedAt": NSNull(),
             "complianceChecks": [check("FULL_COMPLIANCE", "PASS", nil)]],
        ], total: 3), on: service)
        let result = try await callTool(Drata.adapter, "personnel", "{}", on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["3 people current. Failing checks: SECURITY_TRAINING 2, ACCEPTED_POLICIES 1.",
                     "ana@kestrel.example [CURRENT_EMPLOYEE], started 2024-03-01: failing SECURITY_TRAINING (expired 2026-10-01), ACCEPTED_POLICIES",
                     "ben@kestrel.example [CURRENT_CONTRACTOR], started 2025-06-01: failing SECURITY_TRAINING"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        XCTAssertFalse(result.text.contains("cy@kestrel.example"), "someone passing everything is no exception")
        XCTAssertEqual(values(service.requests.last, "employmentStatus[]"), ["CURRENT_EMPLOYEE", "CURRENT_CONTRACTOR"])
        XCTAssertEqual(values(service.requests.last, "expand[]"), ["complianceChecks", "user"])
        assertContract(service)

        try answer("/personnel", page([
            ["id": 4, "user": user(10, "dee@kestrel.example"), "employmentStatus": "FORMER_EMPLOYEE", "startedAt": "2023-01-09T00:00:00.000Z",
             "separatedAt": "2026-11-15T00:00:00.000Z",
             "complianceChecks": [["type": "OFFBOARDING", "status": "PASS", "completionDate": "2026-11-16T00:00:00.000Z"]]],
        ]), on: service)
        let former = try await callTool(Drata.adapter, "personnel", #"{"employment":"former","failingOnly":true}"#, on: service, in: drata)
        XCTAssertTrue(former.text.contains("dee@kestrel.example [FORMER_EMPLOYEE], started 2023-01-09, left 2026-11-15; offboarding PASS 2026-11-16"), former.text)
        XCTAssertEqual(values(service.requests.last, "complianceStatus[]"), ["FAIL"])
        assertContract(service)
    }

    func testVendorsInUseByRiskWithTheirReviewAndOwner() async throws {
        let service = FakeService()
        let vendor: (Int, String, String, Bool, String) -> [String: Any] = { id, name, risk, critical, renewal in
            ["id": id, "name": name, "risk": risk, "critical": critical, "status": "ACTIVE", "impactLevel": "MAJOR", "hasPii": true,
             "isSubProcessor": true, "passwordMfaEnabled": false, "renewalDate": renewal, "renewalDateStatus": NSNull(),
             "confirmedAt": "2025-01-10T00:00:00.000Z"]
        }
        var payroll = vendor(2, "Payroll Co", "HIGH", true, "2026-01-15")
        payroll["user"] = user(7, "ana@kestrel.example")
        var analytics = vendor(1, "Analytics Ltd", "LOW", false, "2027-03-01")
        analytics["user"] = NSNull()
        try answer("/vendors", page([analytics, payroll], total: 2), on: service)
        let result = try await callTool(Drata.adapter, "vendors", #"{"review":"overdue"}"#, on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["2 vendors in use with a review overdue: 1 high risk, 1 critical, 1 past their renewal date.",
                     "Payroll Co [HIGH risk, critical, impact MAJOR, ACTIVE] personal data, sub-processor, no MFA; renewal 2026-01-15; owner ana@kestrel.example",
                     "Analytics Ltd [LOW risk, impact MAJOR, ACTIVE] personal data, sub-processor, no MFA; renewal 2027-03-01; no owner"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        XCTAssertLessThan(result.text.range(of: "Payroll Co")!.lowerBound, result.text.range(of: "Analytics Ltd")!.lowerBound, "high risk first")
        let sent = service.requests.last
        XCTAssertEqual(values(sent, "nextReviewDeadlineStatus[]"), ["OVERDUE"])
        XCTAssertEqual(values(sent, "statuses[]"), ["CURRENT"])
        assertContract(service)
    }

    func testRisksByResidualScoreNameUntreatedAndLate() async throws {
        let service = FakeService()
        try answer("/risks-search", page([
            ["id": 31, "riskId": "AC-04", "title": "Shared admin accounts", "treatmentPlan": "MITIGATE", "score": 20, "residualScore": 12,
             "anticipatedCompletionDate": "2026-09-30T00:00:00.000Z", "completionDate": NSNull(), "status": "ACTIVE",
             "owners": ["data": [user(7, "ana@kestrel.example")], "totalCount": 1],
             "controls": ["data": [["id": 11, "code": "DCF-12", "name": "Access reviews"]], "totalCount": 3]],
            ["id": 32, "riskId": "VR-001", "title": "Payroll vendor breach", "treatmentPlan": "UNTREATED", "score": 15, "residualScore": 15,
             "anticipatedCompletionDate": NSNull(), "completionDate": NSNull(), "status": "ACTIVE", "owners": ["data": [], "totalCount": 0]],
        ], total: 2), on: service)
        let result = try await callTool(Drata.adapter, "risks", "{}", on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["2 risks active: 1 untreated, 1 with treatment past its target date, 1 without an owner.",
                     "AC-04 Shared admin accounts [MITIGATE, score 20 → residual 12, ACTIVE] — ana@kestrel.example; due 2026-09-30 (late); controls DCF-12 and 2 more",
                     "VR-001 Payroll vendor breach [UNTREATED, score 15 → residual 15, ACTIVE] — no owner"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        let sent = service.requests.last
        XCTAssertEqual(queryItems(sent)["sort"], "residualScore")
        XCTAssertEqual(queryItems(sent)["sortDir"], "DESC")
        XCTAssertEqual(values(sent, "status[]"), ["ACTIVE"])
        assertContract(service)
    }

    func testCheckAccessTriesEachReadOnceInThePrimaryWorkspace() async throws {
        let service = FakeService()
        try workspaces(on: service)
        for path in ["/workspaces/1/controls", "/workspaces/1/monitoring-tests", "/personnel", "/vendors", "/risks-search"] {
            try answer(path, page([]), on: service)
        }
        try answer("/workspaces/1/evidence", page([]), on: service)
        let result = try await callTool(Drata.adapter, "check-access", "{}", on: service, in: drata)
        XCTAssertFalse(result.isError, result.text)
        for line in ["✓ Workspaces (Workspaces › List Workspaces): Labs (4); Kestrel (1), primary",
                     "✓ Controls (Controls › List Controls): can be read in workspace 1",
                     "✓ Monitoring tests (Monitoring › List Monitors)", "✓ Evidence (Evidence Library › List Evidence)",
                     "✓ Personnel (Personnel & Users › List Personnel)", "✓ Vendors (Vendors › List Vendors)", "✓ Risks (Risk Management › List Risks)",
                     "Drata does not tell a key which permissions it holds"] {
            XCTAssertTrue(result.text.contains(line), line + "\n" + result.text)
        }
        XCTAssertEqual(service.requests.count, 7)
        XCTAssertEqual(queryItems(service.requests.first)["size"], "500", "every workspace on one page, so the primary is among them")
        XCTAssertTrue(service.requests.dropFirst().allSatisfy { queryItems($0)["size"] == "1" }, "one record each")
        assertContract(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedKeyOrAMissingPermission() async throws {
        let wrong = FakeService()
        try refuse("/workspaces", 401, "Invalid API key", on: wrong)
        let rejected = try await callTool(Drata.adapter, "check-access", "{}", on: wrong, in: drata)
        XCTAssertTrue(rejected.text.contains("✗ Workspaces (Workspaces › List Workspaces): Drata did not accept the key"), rejected.text)
        XCTAssertTrue(rejected.text.contains("the region chosen is not the account's"), rejected.text)
        XCTAssertEqual(wrong.requests.count, 1, "a refused key is not tried again")

        let partial = FakeService()
        try workspaces(on: partial)
        for path in ["/workspaces/1/controls", "/workspaces/1/monitoring-tests", "/workspaces/1/evidence", "/personnel", "/risks-search"] {
            try answer(path, page([]), on: partial)
        }
        try refuse("/vendors", 403, "You are not allowed to perform this action", on: partial)
        let vendors = try await callTool(Drata.adapter, "check-access", "{}", on: partial, in: drata)
        XCTAssertTrue(vendors.text.contains("✓ Risks"), vendors.text)
        XCTAssertTrue(vendors.text.contains("✗ Vendors (Vendors › List Vendors): the key lacks **Vendors › List Vendors**: give it Read"), vendors.text)
        XCTAssertFalse(vendors.text.contains("Third Party Risk Management"), "a 403 is a missing permission, not a missing feature")

        let unpaid = FakeService()
        try workspaces(on: unpaid)
        for path in ["/workspaces/1/controls", "/workspaces/1/monitoring-tests", "/workspaces/1/evidence", "/personnel", "/risks-search"] {
            try answer(path, page([]), on: unpaid)
        }
        try refuse("/vendors", 402, "You must upgrade your plan to use this feature", on: unpaid)
        let plan = try await callTool(Drata.adapter, "check-access", "{}", on: unpaid, in: drata)
        XCTAssertTrue(plan.text.contains("✗ Vendors (Vendors › List Vendors): the account's Drata plan does not include Third Party Risk Management"), plan.text)
        XCTAssertTrue(plan.text.contains("✓ Risks"), plan.text)

        let noWorkspaces = FakeService()
        try refuse("/workspaces", 403, "You are not allowed to perform this action", on: noWorkspaces)
        for path in ["/personnel", "/vendors", "/risks-search"] { try answer(path, page([]), on: noWorkspaces) }
        let blind = try await callTool(Drata.adapter, "check-access", "{}", on: noWorkspaces, in: drata)
        XCTAssertTrue(blind.text.contains("✗ Workspaces (Workspaces › List Workspaces): the key lacks **Workspaces › List Workspaces**"), blind.text)
        XCTAssertTrue(blind.text.contains("✗ Controls, monitoring tests and evidence: they are read in a workspace"), blind.text)
        XCTAssertTrue(blind.text.contains("✓ Personnel"), blind.text)

        let unmarked = FakeService()
        try answer("/workspaces", page([["id": 4, "primary": false, "name": "Labs"], ["id": 5, "primary": false, "name": "Beta"]]), on: unmarked)
        for path in ["/personnel", "/vendors", "/risks-search"] { try answer(path, page([]), on: unmarked) }
        let guessless = try await callTool(Drata.adapter, "check-access", "{}", on: unmarked, in: drata)
        XCTAssertTrue(guessless.text.contains("✓ Workspaces (Workspaces › List Workspaces): Labs (4); Beta (5)"), guessless.text)
        XCTAssertTrue(guessless.text.contains("✗ Controls, monitoring tests and evidence: they are read in a workspace, and Drata marks none of those listed as primary"), guessless.text)
        XCTAssertFalse(unmarked.requests.contains { $0.url?.path.hasPrefix("/public/v2/workspaces/4") == true }, "no workspace is guessed")
        for service in [wrong, partial, unpaid, noWorkspaces, unmarked] { assertContract(service) }
    }

    func testARefusedReadSaysWhatToChange() async throws {
        let service = FakeService()
        try refuse("/risks-search", 403, "You are not allowed to perform this action", on: service)
        let result = try await callTool(Drata.adapter, "risks", "{}", on: service, in: drata)
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("Drata refused risks (it said: You are not allowed to perform this action): the key lacks **Risk Management › List Risks**"), result.text)

        try refuse("/vendors", 402, "You must upgrade your plan to use this feature", on: service)
        let vendors = try await callTool(Drata.adapter, "vendors", "{}", on: service, in: drata)
        XCTAssertTrue(vendors.isError)
        XCTAssertTrue(vendors.text.contains("Drata refused vendors (it said: You must upgrade your plan to use this feature): the account's Drata plan does not include Third Party Risk Management"), vendors.text)

        try answer("/workspaces", page([["id": 4, "primary": false, "name": "Labs"], ["id": 5, "primary": false, "name": "Beta"]]), on: service)
        let evidence = try await callTool(Drata.adapter, "evidence", "{}", on: service, in: drata)
        XCTAssertTrue(evidence.isError)
        XCTAssertTrue(evidence.text.contains("Drata marks none of the key's 2 workspaces as primary"), evidence.text)
        XCTAssertEqual(service.requests.last?.url?.path, "/public/v2/workspaces", "no workspace is guessed")
        assertContract(service)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, arguments) in [("controls", #"{"limit":0}"#), ("controls", #"{"limit":501}"#), ("controls", #"{"framework":"SOC 2; drop"}"#),
                                  ("controls", #"{"cursor":"two words"}"#), ("controls", #"{"workspace":0}"#),
                                  ("monitoring-tests", #"{"result":"broken"}"#), ("evidence", #"{"status":"stale"}"#),
                                  ("personnel", #"{"employment":"contractors"}"#), ("vendors", #"{"review":"late"}"#), ("risks", #"{"status":"open"}"#)] {
            let result = try await callTool(Drata.adapter, tool, arguments, on: service, in: drata)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
        }
        XCTAssertTrue(service.requests.isEmpty, "nothing is sent for input that is not valid")
    }

    func testTheContractCatchesWhatDrataDoesNotTake() throws {
        func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://public-api.drata.com/public/v2" + path)!) }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/workspaces/1/controls?size=100&isReady=false")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/workspace/1/controls")), "no such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/workspaces/1/controls?limit=100")), "Drata pages with size")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/workspaces/1/controls?size=1000")), "above Drata's maximum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/workspaces/1/evidence?includeTotalCount=true")), "the evidence list takes no count")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/personnel?employmentStatus=CURRENT_EMPLOYEE")), "a list parameter is name[]")
        XCTAssertThrowsError(try validateListValues(request("/vendors?expand[]=user")), "Drata expands a vendor's owner as vendorUser")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/workspaces/1/monitoring-tests", page([["id": 1, "testId": 1, "name": "x",
            "checkResultStatus": "FAILED", "checkStatus": "ENABLED", "lastPassedAt": NSNull(), "failedSince": NSNull(), "severity": "high"]])),
            "a field Drata does not document")
    }
}
