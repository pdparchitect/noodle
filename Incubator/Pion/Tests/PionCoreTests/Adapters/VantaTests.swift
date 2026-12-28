// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own document of Vanta's Manage API reference, and every answer the
/// stand-in gives is first checked against it, so a field or parameter Vanta does not document fails here.
final class VantaTests: XCTestCase {
    private let vanta = try! Vanta.preset.makeConnection(name: "Vanta")
    private let contract = try! ProviderContract("vanta")

    /// A value, or JSON's null.
    private func orNull(_ value: Any?) -> Any { value ?? NSNull() }

    private func days(ago days: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400)) }

    /// One page of a listing as Vanta wraps it.
    private func page(_ data: [[String: Any]], next: String? = nil) -> [String: Any] {
        ["results": ["data": data, "pageInfo": ["endCursor": orNull(next), "hasNextPage": next != nil, "hasPreviousPage": false, "startCursor": NSNull()]]]
    }

    private func answer(_ service: FakeService, _ path: String, _ payload: Any) throws {
        service.answers["/v1" + path] = (200, try contract.openAPIResponse("GET", path, payload))
    }

    private func pages(_ service: FakeService, _ path: String, _ payloads: [Any]) throws {
        service.sequences["/v1" + path] = try payloads.map { (200, try contract.openAPIResponse("GET", path, $0)) }
    }

    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.url?.host, "api.vanta.com", file: file, line: line)
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertNil(request.httpBody, file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url?.absoluteString ?? "", file: file, line: line)
        }
    }

    private func values(_ request: URLRequest?, _ name: String) -> [String] {
        (request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []).filter { $0.name == name }.compactMap(\.value)
    }

    private let owner: [String: Any] = ["id": "64992d9c01bf8bd6638dfe40", "displayName": "Alex González", "emailAddress": "alex@kestrel.example"]

    private func framework(_ id: String, _ name: String) -> [String: Any] {
        ["id": id, "displayName": name, "shorthandName": name, "status": NSNull(), "numControlsCompleted": 1, "numControlsTotal": 2,
         "numDocumentsPassing": 1, "numDocumentsTotal": 2, "numTestsPassing": 1, "numTestsTotal": 2, "isPurchased": true]
    }

    /// The program's frameworks as the stand-in gives them: SOC 2 and ISO 27001:2022.
    private func frameworks(_ service: FakeService) throws {
        try answer(service, "/frameworks", page([framework("soc2", "SOC 2"), framework("iso27001_2022", "ISO 27001:2022")]))
    }

    func testTheApplicationIsAskedForTheReadScopeAloneAtVantasTokenEndpoint() async throws {
        XCTAssertEqual(vanta.endpoint.absoluteString, "https://api.vanta.com/v1")
        XCTAssertEqual(vanta.clientCredentials?.tokenEndpoint.absoluteString, "https://api.vanta.com/oauth/token")
        XCTAssertEqual(vanta.clientCredentials?.scope, "vanta-api.all:read")
        XCTAssertEqual(vanta.clientCredentials?.jsonBody, true, "Vanta refuses the exchange as a form")
        XCTAssertEqual(vanta.adapter, "vanta")
        let data = try await Vanta.adapter.tools(for: vanta)
        let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }),
                       ["frameworks", "failing-tests", "people", "policies", "documents", "vendors", "check-access", "temporary-credentials"])
        for tool in tools where tool["name"] as? String != "temporary-credentials" {
            XCTAssertEqual((tool["annotations"] as? [String: Bool])?["readOnlyHint"], true, "\(tool["name"] ?? "")")
        }
        XCTAssertEqual(Vanta.setup.count, 3)
        XCTAssertTrue(Vanta.setup[0].contains("(https://app.vanta.com/settings/developer-console)"))
        XCTAssertTrue(Vanta.setup[1].contains("**Manage Vanta**"))
        XCTAssertTrue(Vanta.setup[2].contains("`vanta-api.all:read`"))
    }

    func testFrameworksShowProgressAndOneFrameworksControlsWithTheirOwnersPageByPage() async throws {
        let service = FakeService()
        let soc2: [String: Any] = ["id": "soc2", "displayName": "SOC 2", "shorthandName": "SOC 2", "status": "ACTIVE", "numControlsCompleted": 78,
                                   "numControlsTotal": 92, "numDocumentsPassing": 40, "numDocumentsTotal": 45, "numTestsPassing": 120, "numTestsTotal": 130,
                                   "isPurchased": true]
        let iso: [String: Any] = ["id": "iso27001_2022", "displayName": "ISO 27001:2022", "shorthandName": "ISO 27001", "status": NSNull(), "numControlsCompleted": 50,
                                  "numControlsTotal": 93, "numDocumentsPassing": 20, "numDocumentsTotal": 38, "numTestsPassing": 90, "numTestsTotal": 110,
                                  "isPurchased": true]
        try answer(service, "/frameworks", page([soc2, iso]))
        let list = try await callTool(Vanta.adapter, "frameworks", "{}", on: service, in: vanta)
        XCTAssertFalse(list.isError, list.text)
        XCTAssertEqual(list.text, """
        SOC 2 (soc2), ACTIVE: 78 of 92 controls complete, 40 of 45 documents passing, 120 of 130 tests passing.
        ISO 27001:2022 (iso27001_2022): 50 of 93 controls complete, 20 of 38 documents passing, 90 of 110 tests passing.
        """)
        XCTAssertEqual(queryItems(service.requests.last)["pageSize"], "100")
        XCTAssertNil(queryItems(service.requests.last)["pageCursor"])

        func control(_ id: String, _ external: String, _ name: String, owned: Bool) -> [String: Any] {
            ["id": id, "externalId": external, "name": name, "domains": ["Access control"], "owner": orNull(owned ? owner : nil)]
        }
        try pages(service, "/frameworks/soc2/controls", [
            page([control("c1", "CC6.1", "Logical access is restricted", owned: true), control("c2", "CC6.2", "Access is provisioned on approval", owned: false)],
                 next: "cursor-2"),
            page([control("c3", "CC7.2", "Security events are monitored", owned: true)]),
        ])
        let controls = try await callTool(Vanta.adapter, "frameworks", #"{"framework":"soc2","limit":2}"#, on: service, in: vanta)
        XCTAssertFalse(controls.isError, controls.text)
        XCTAssertTrue(controls.text.hasPrefix("SOC 2 (soc2), ACTIVE: 78 of 92"), controls.text)
        XCTAssertTrue(controls.text.contains("3 controls, 1 without an owner."), controls.text)
        XCTAssertTrue(controls.text.contains("Controls (first 2 of 3):\n- CC6.2 Access is provisioned on approval: no owner (Access control)\n- CC6.1 Logical access is restricted: owner Alex González"), controls.text)
        XCTAssertEqual(controls.structured?["unowned"] as? Int, 1)
        let reads = service.requests.filter { $0.url?.path == "/v1/frameworks/soc2/controls" }
        XCTAssertEqual(reads.map { queryItems($0)["pageCursor"] }, [nil, "cursor-2"])
        checkRequests(service)

        let missing = try await callTool(Vanta.adapter, "frameworks", #"{"framework":"hipaa"}"#, on: service, in: vanta)
        XCTAssertFalse(missing.isError)
        XCTAssertEqual(missing.text, "The Vanta program has no framework hipaa; it has soc2, iso27001_2022.")
        checkRequests(service)
    }

    func testFailingTestsComeMostUrgentFirstWithTheResourcesFailingThem() async throws {
        let service = FakeService()
        func test(_ id: String, _ name: String, due: String?, status: String = "OVERDUE", items: Int, owned: Bool = true) -> [String: Any] {
            ["id": id, "name": name, "lastTestRunDate": "2026-12-07T23:20:42.307Z", "category": "Infrastructure", "integrations": ["aws"],
             "status": "NEEDS_ATTENTION", "remediationStatusInfo": ["status": status, "soonestRemediateByDate": orNull(due), "itemCount": items],
             "owner": orNull(owned ? owner : nil)]
        }
        try answer(service, "/tests", page([
            test("mfa-on-accounts", "MFA is enabled for all users", due: nil, status: "NEEDS_WORK", items: 2, owned: false),
            test("inventory-list-owners", "Inventory items have active owners", due: "2026-11-20T15:12:00.092Z", items: 8),
            test("s3-bucket-encryption", "S3 buckets are encrypted", due: "2026-12-20T00:00:00.000Z", status: "DUE_SOON", items: 1),
        ]))
        try answer(service, "/tests/inventory-list-owners/entities", page([
            ["id": "65fc81a3359c8508c9af880f", "entityStatus": "FAILING", "displayName": "account-123456789012", "responseType": "AWS account",
             "lastUpdatedDate": "2026-06-18T20:17:38.463Z", "createdDate": "2026-06-18T20:17:38.463Z"],
        ]))
        try answer(service, "/tests/s3-bucket-encryption/entities", page([]))
        try answer(service, "/tests/mfa-on-accounts/entities", page([]))
        try frameworks(service)
        let result = try await callTool(Vanta.adapter, "failing-tests", #"{"framework":"soc2","entities":5}"#, on: service, in: vanta)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 tests NEEDS_ATTENTION for soc2: 1 DUE_SOON, 1 NEEDS_WORK, 1 OVERDUE."), result.text)
        XCTAssertTrue(result.text.contains("""
        Most urgent (3):
        - [OVERDUE, fix by 2026-11-20] Inventory items have active owners (inventory-list-owners), Infrastructure, aws, owner Alex González: 8 failing, last run 2026-12-07
            AWS account account-123456789012, failing since 2026-06-18
        - [DUE_SOON, fix by 2026-12-20] S3 buckets are encrypted
        """), result.text)
        XCTAssertTrue(result.text.hasSuffix("- [NEEDS_WORK] MFA is enabled for all users (mfa-on-accounts), Infrastructure, aws, no owner: 2 failing, last run 2026-12-07"), result.text)
        checkRequests(service)
        let list = try XCTUnwrap(service.requests.first { $0.url?.path == "/v1/tests" })
        XCTAssertEqual(queryItems(list)["statusFilter"], "NEEDS_ATTENTION")
        XCTAssertEqual(queryItems(list)["frameworkFilter"], "soc2")
        let entities = try XCTUnwrap(service.requests.first { $0.url?.path == "/v1/tests/inventory-list-owners/entities" })
        XCTAssertEqual(queryItems(entities)["entityStatus"], "FAILING")
        XCTAssertEqual(queryItems(entities)["pageSize"], "5")

        // Tests in another status are listed without their resources.
        service.requests = []
        try answer(service, "/tests", page([test("s3-bucket-encryption", "S3 buckets are encrypted", due: nil, status: "NA", items: 0)]))
        let deactivated = try await callTool(Vanta.adapter, "failing-tests", #"{"status":"DEACTIVATED"}"#, on: service, in: vanta)
        XCTAssertTrue(deactivated.text.hasPrefix("1 test DEACTIVATED: 1 NA."), deactivated.text)
        XCTAssertEqual(service.requests.map { $0.url?.path }, ["/v1/tests"])
        checkRequests(service)
    }

    func testPeopleCountEachSecurityTaskAndNameWhoIsOverdue() async throws {
        let service = FakeService()
        func task(_ status: String, due: String? = nil, disabled: Bool = false) -> [String: Any] {
            ["status": status, "dueDate": orNull(due), "completionDate": orNull(status == "COMPLETE" ? "2026-03-01T00:00:00.000Z" : nil),
             "disabled": orNull(disabled ? ["date": "2026-01-01T00:00:00.000Z", "reason": "Contractor"] : nil)]
        }
        func person(_ id: String, _ name: String, training: String, trainings: [String] = [], policies: String, unaccepted: [String] = [],
                    background: String, backgroundDisabled: Bool = false, monitoring: String = "COMPLETE", summary: String) -> [String: Any] {
            var training = task(training, due: training == "COMPLETE" ? nil : "2026-11-30T00:00:00.000Z")
            training["incompleteTrainings"] = trainings.map { ["name": $0] }
            var policy = task(policies, due: policies == "COMPLETE" ? nil : "2026-12-15T00:00:00.000Z")
            policy["unacceptedPolicies"] = unaccepted.map { ["name": $0] }
            return ["id": id, "emailAddress": "\(id)@kestrel.example", "name": ["display": name],
                    "employment": ["status": "CURRENT", "startDate": "2025-02-03T00:00:00.000Z", "jobTitle": "Engineer", "endDate": NSNull()],
                    "tasksSummary": ["status": summary, "dueDate": NSNull(), "details": [
                        "completeTrainings": training, "acceptPolicies": policy,
                        "completeBackgroundChecks": task(background, disabled: backgroundDisabled), "installDeviceMonitoring": task(monitoring),
                        "completeCustomTasks": task("NONE"), "completeOffboardingCustomTasks": task("NONE"),
                    ]]]
        }
        let done = person("kim", "Kim Lee", training: "COMPLETE", policies: "COMPLETE", background: "COMPLETE", summary: "COMPLETE")
        let late = person("sam", "Sam Ortiz", training: "OVERDUE", trainings: ["AI_RISK_SECURITY_TRAINING"], policies: "DUE_SOON",
                          unaccepted: ["Secure Development Policy"], background: "COMPLETE", summary: "OVERDUE")
        let contractor = person("jo", "Jo Park", training: "COMPLETE", policies: "COMPLETE", background: "NONE", backgroundDisabled: true,
                                monitoring: "OVERDUE", summary: "OVERDUE")
        var unknown = person("lee", "Lee Chan", training: "COMPLETE", policies: "COMPLETE", background: "COMPLETE", summary: "COMPLETE")
        unknown["tasksSummary"] = NSNull()
        try pages(service, "/people", [page([done, late], next: "p2"), page([contractor, unknown])])
        let result = try await callTool(Vanta.adapter, "people", "{}", on: service, in: vanta)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("""
        4 people, employment CURRENT.
        Security training: 2 complete, 1 overdue.
        Policy acceptance: 2 complete, 1 due soon.
        Background check: 2 complete, 1 disabled.
        Device monitoring: 2 complete, 1 overdue.
        Custom tasks: 3 none set.
        """), result.text)
        XCTAssertTrue(result.text.contains("""
        Overdue or due soon (2):
        - Sam Ortiz <sam@kestrel.example>, Engineer, started 2025-02-03: security training overdue (due 2026-11-30): AI_RISK_SECURITY_TRAINING; policy acceptance due soon (due 2026-12-15): Secure Development Policy
        - Jo Park <jo@kestrel.example>, Engineer, started 2025-02-03: device monitoring overdue
        """), result.text)
        XCTAssertFalse(result.text.contains("Kim Lee"), result.text)
        let structured = try XCTUnwrap(result.structured)
        XCTAssertEqual(structured["total"] as? Int, 4)
        XCTAssertEqual(structured["complete"] as? Bool, true)
        checkRequests(service)
        XCTAssertEqual(service.requests.map { queryItems($0)["employmentStatus"] }, ["CURRENT", "CURRENT"])
        XCTAssertEqual(service.requests.map { queryItems($0)["pageCursor"] }, [nil, "p2"])

        // overdue leaves out what is only due soon; ALL sends no employment filter.
        service.requests = []
        try answer(service, "/people", page([late]))
        let overdue = try await callTool(Vanta.adapter, "people", #"{"employment":"ALL","show":"overdue"}"#, on: service, in: vanta)
        XCTAssertTrue(overdue.text.hasPrefix("1 person.\n"), overdue.text)
        XCTAssertTrue(overdue.text.hasSuffix("Overdue (1):\n- Sam Ortiz <sam@kestrel.example>, Engineer, started 2025-02-03: security training overdue (due 2026-11-30): AI_RISK_SECURITY_TRAINING"), overdue.text)
        XCTAssertFalse(overdue.text.contains("policy acceptance due soon"), overdue.text)
        XCTAssertNil(queryItems(service.requests.last)["employmentStatus"])
        checkRequests(service)
    }

    func testPoliciesFlagThoseNeverOrLongAgoApproved() async throws {
        let service = FakeService()
        try answer(service, "/policies", page([
            ["id": "p1", "name": "Information Security Policy", "status": "OK", "approvedAtDate": days(ago: 40), "latestVersion": ["status": "APPROVED"]],
            ["id": "p2", "name": "Access Control Policy", "status": "OK", "approvedAtDate": days(ago: 400), "latestVersion": ["status": "EXPIRED"]],
            ["id": "p3", "name": "Vendor Management Policy", "status": "NEEDS_REMEDIATION", "approvedAtDate": NSNull(), "latestVersion": ["status": "DRAFT"]],
        ]))
        let result = try await callTool(Vanta.adapter, "policies", "{}", on: service, in: vanta)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 policies, 2 flagged (approval older than 365 days counts)."), result.text)
        XCTAssertTrue(result.text.contains("- Access Control Policy: OK, approved \(days(ago: 400).prefix(10)), latest version EXPIRED — approved 400 days ago; latest version EXPIRED"), result.text)
        XCTAssertTrue(result.text.contains("- Vendor Management Policy: NEEDS_REMEDIATION, approved never, latest version DRAFT — needs remediation; never approved"), result.text)
        XCTAssertFalse(result.text.contains("Information Security Policy"), result.text)
        checkRequests(service)

        let all = try await callTool(Vanta.adapter, "policies", #"{"show":"all","maxAgeDays":30}"#, on: service, in: vanta)
        XCTAssertTrue(all.text.hasPrefix("3 policies, 3 flagged"), all.text)
        XCTAssertTrue(all.text.contains("Information Security Policy: OK, approved \(days(ago: 40).prefix(10)), latest version APPROVED — approved 40 days ago"), all.text)
        checkRequests(service)
    }

    func testDocumentsCountByStatusAndListThoseNeedingAnUpload() async throws {
        let service = FakeService()
        func document(_ id: String, _ title: String, _ status: String, since: String?) -> [String: Any] {
            ["id": id, "ownerId": NSNull(), "category": "Software development", "title": title, "uploadStatus": status,
             "uploadStatusDate": orNull(since), "url": "https://app.vanta.com/documents/\(id)"]
        }
        try answer(service, "/documents", page([
            document("d1", "Penetration test report", "Needs update", since: "2026-05-01T00:00:00.000Z"),
            document("d2", "Code review evidence", "OK", since: "2026-10-01T00:00:00.000Z"),
            document("d3", "Business continuity plan test", "Needs document", since: nil),
        ]))
        try frameworks(service)
        let result = try await callTool(Vanta.adapter, "documents", #"{"framework":"iso27001_2022"}"#, on: service, in: vanta)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.text, """
        3 documents for iso27001_2022: 1 Needs document, 1 Needs update, 1 OK.
        Needing a document or an update (2):
        - Needs document: Business continuity plan test (Software development)
        - Needs update: Penetration test report (Software development), since 2026-05-01
        """)
        checkRequests(service)
        XCTAssertEqual(values(service.requests.last, "frameworkMatchesAny"), ["iso27001_2022"])
    }

    func testAFrameworkThatIsNotInTheProgramIsSaidSoRatherThanReadAsNothingFailing() async throws {
        let service = FakeService()
        try frameworks(service)
        for tool in ["failing-tests", "documents"] {
            let result = try await callTool(Vanta.adapter, tool, #"{"framework":"iso27001"}"#, on: service, in: vanta)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertEqual(result.text, "The Vanta program has no framework iso27001; it has soc2, iso27001_2022.", tool)
        }
        XCTAssertEqual(service.requests.map { $0.url?.path }, ["/v1/frameworks", "/v1/frameworks"])
        checkRequests(service)
    }

    func testVendorsFlagOverdueReviewsAndRiskyVendorsNeverReviewed() async throws {
        let service = FakeService()
        func vendor(_ id: String, _ name: String, risk: String, last: String?, next: String?, owner: String? = "u1") -> [String: Any] {
            ["id": id, "name": name, "websiteUrl": NSNull(), "securityOwnerUserId": orNull(owner), "nextSecurityReviewDueDate": orNull(next),
             "lastSecurityReviewCompletionDate": orNull(last), "status": "MANAGED", "inherentRiskLevel": risk, "residualRiskLevel": "LOW"]
        }
        try answer(service, "/vendors", page([
            vendor("v1", "Stripe", risk: "HIGH", last: days(ago: 100), next: days(ago: -265)),
            vendor("v2", "Payroll Co", risk: "CRITICAL", last: nil, next: nil, owner: nil),
            vendor("v3", "Design Tool", risk: "LOW", last: days(ago: 500), next: days(ago: 135)),
        ]))
        let result = try await callTool(Vanta.adapter, "vendors", "{}", on: service, in: vanta)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 vendors MANAGED, by inherent risk: 1 CRITICAL, 1 HIGH, 1 LOW."), result.text)
        XCTAssertTrue(result.text.contains("""
        Flagged (2):
        - Payroll Co: CRITICAL inherent, LOW residual risk, last review never, next due unset — never reviewed; no security owner
        - Design Tool: LOW inherent, LOW residual risk, last review \(days(ago: 500).prefix(10)), next due \(days(ago: 135).prefix(10)) — security review overdue by 135 days
        """), result.text)
        XCTAssertFalse(result.text.contains("Stripe"), result.text)
        checkRequests(service)
        XCTAssertEqual(values(service.requests.last, "statusMatchesAny"), ["MANAGED"])
    }

    func testCheckAccessNamesTheOrganisationAndTriesEachListing() async throws {
        let service = FakeService()
        try answer(service, "/organization", ["id": "org1", "displayName": "Kestrel", "region": "us"])
        for path in ["/frameworks", "/tests", "/people", "/policies", "/documents", "/vendors"] { try answer(service, path, page([])) }
        let access = try await callTool(Vanta.adapter, "check-access", "{}", on: service, in: vanta)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertEqual(access.text, """
        ✓ Organisation: Kestrel, in region us
        ✓ Frameworks, for frameworks: can be read
        ✓ Tests, for failing-tests: can be read
        ✓ People, for people: can be read
        ✓ Policies, for policies: can be read
        ✓ Documents, for documents: can be read
        ✓ Vendors, for vendors: can be read
        · Pion asks Vanta only for vanta-api.all:read, so its token reads and cannot change anything, whatever else the application may do.
        """)
        checkRequests(service)
        XCTAssertTrue(service.requests.dropFirst().allSatisfy { queryItems($0)["pageSize"] == "1" })
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenOrARefusedRead() async throws {
        let service = FakeService()
        service.answers["/v1/organization"] = (401, #"{"message":"Unauthorized"}"#)
        let refused = try await callTool(Vanta.adapter, "check-access", "{}", on: service, in: vanta)
        XCTAssertTrue(refused.text.hasPrefix("✗ Organisation: Vanta did not accept the application's token"), refused.text)
        XCTAssertTrue(refused.text.contains("another program got a token with the same application"), refused.text)
        XCTAssertEqual(service.requests.count, 1)

        try answer(service, "/organization", ["id": "org1", "displayName": "Kestrel", "region": "eu"])
        for path in ["/frameworks", "/tests", "/people", "/policies", "/documents"] { try answer(service, path, page([])) }
        service.answers["/v1/vendors"] = (403, #"{"message":"Forbidden"}"#)
        let forbidden = try await callTool(Vanta.adapter, "check-access", "{}", on: service, in: vanta)
        XCTAssertTrue(forbidden.text.contains("✓ Documents, for documents: can be read"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Vendors, for vendors: Vanta accepted the token but refused this read, though vanta-api.all:read covers it"), forbidden.text)
        XCTAssertTrue(forbidden.text.hasSuffix("(it said: Forbidden)\n· Pion asks Vanta only for vanta-api.all:read, so its token reads and cannot change anything, whatever else the application may do."), forbidden.text)
        checkRequests(service)
    }

    func testInputsAreCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, arguments) in [("frameworks", #"{"framework":"soc2/../x"}"#), ("frameworks", #"{"limit":0}"#),
                                  ("failing-tests", #"{"status":"FAILING"}"#), ("failing-tests", #"{"entities":51}"#),
                                  ("failing-tests", #"{"framework":"soc 2"}"#), ("people", #"{"employment":"EVERYONE"}"#),
                                  ("people", #"{"show":"late"}"#), ("policies", #"{"maxAgeDays":10}"#), ("documents", #"{"limit":500}"#),
                                  ("vendors", #"{"status":"ACTIVE"}"#)] {
            let result = try await callTool(Vanta.adapter, tool, arguments, on: service, in: vanta)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testTheContractRefusesWhatVantaDoesNotTake() throws {
        func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://api.vanta.com/v1" + path)!) }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/tests?statusFilter=NEEDS_ATTENTION&pageSize=100")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/tests?status=NEEDS_ATTENTION")), "Wrong parameter name")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/tests?statusFilter=FAILING")), "Outside the enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/tests?pageSize=500")), "Above the maximum page")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/test")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/people?employment=CURRENT")), "Wrong parameter name")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/vendors?statusMatchesAny=ACTIVE")), "Outside the enum")
        var delete = request("/vendors/v1")
        delete.httpMethod = "DELETE"
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(delete), "No such method")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/policies", page([["id": "p1", "name": "X", "status": "OK", "approvedAtDate": NSNull(),
                                                                                    "latestVersion": ["status": "APPROVED"], "approvedBy": "kim"]])),
                             "A field Vanta does not document")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/organization", ["id": "org1", "displayName": "Kestrel"]), "A required field missing")
    }
}
