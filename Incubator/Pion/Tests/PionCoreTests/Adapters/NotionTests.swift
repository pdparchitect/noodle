// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Notion's own OpenAPI document, pinned in Fixtures/APIContracts/notion.json, and
/// every answer is built through its response schemas, so a parameter Notion does not take or a field it does not
/// document fails here.
final class NotionTests: XCTestCase {
    private let notion = try! Notion.preset.makeConnection(name: "Notion")
    private let contract = try! ProviderContract("notion")

    private let policyID = "1a2b3c4d-0000-4000-8000-00000000a001"
    private let dana = "5e6f7a8b-0000-4000-8000-00000000b001"
    private let sam = "5e6f7a8b-0000-4000-8000-00000000b002"

    private func ok(_ method: String, _ path: String, _ payload: Any) throws -> (Int, String) {
        (200, try contract.openAPIResponse(method, path, payload))
    }

    /// Every request the adapter sent is an operation of Notion's document, and names the API version.
    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            try contract.validateOpenAPIRequest(request)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Notion-Version"), "2026-12-01", file: file, line: line)
            XCTAssertTrue(["GET", "POST"].contains(request.httpMethod ?? ""), "Only reads", file: file, line: line)
        }
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request?.httpBody)) as? [String: Any])
    }

    private func user(_ id: String) -> [String: Any] { ["object": "user", "id": id] }
    private func person(_ id: String, _ name: String) -> [String: Any] { ["object": "user", "id": id, "type": "person", "name": name] }
    private func title(_ text: String) -> [[String: Any]] { [["type": "text", "plain_text": text]] }

    private func page(_ id: String, _ name: String, edited: String, properties: [String: Any] = [:]) -> [String: Any] {
        ["object": "page", "id": id, "created_time": "2024-02-01T09:00:00.000Z", "created_by": user(sam),
         "last_edited_time": edited, "last_edited_by": user(dana), "in_trash": false,
         "parent": ["type": "page_id", "page_id": "9f000000-0000-4000-8000-000000000001"],
         "url": "https://app.notion.com/p/\(id.replacingOccurrences(of: "-", with: ""))",
         "properties": properties.merging(["title": ["id": "title", "type": "title", "title": title(name)]]) { first, _ in first }]
    }

    private func list(_ results: [[String: Any]], next: String? = nil) -> [String: Any] {
        ["object": "list", "results": results, "next_cursor": next.map { $0 as Any } ?? NSNull(), "has_more": next != nil, "type": "page_or_data_source", "page_or_data_source": [:]]
    }

    private func answerNames(_ service: FakeService) throws {
        service.answers["/v1/users/\(dana)"] = try ok("GET", "/v1/users/\(dana)", person(dana, "Dana Reyes"))
        service.answers["/v1/users/\(sam)"] = try ok("GET", "/v1/users/\(sam)", person(sam, "Sam Ortiz"))
    }

    func testTheConnectionSendsABearerTokenToNotionsAPI() {
        XCTAssertEqual(notion.endpoint.absoluteString, "https://api.notion.com/v1")
        XCTAssertEqual(notion.tokenHeader, "Authorization")
        XCTAssertEqual(notion.tokenScheme, "Bearer")
        XCTAssertEqual(notion.adapter, "notion")
        XCTAssertNil(Notion.adapter.watchedTool)
        XCTAssertTrue(Notion.setup.joined().contains("https://app.notion.com/developers/connections"))
        XCTAssertTrue(Notion.setup.joined().contains("**Read content**"))
        XCTAssertTrue(Notion.setup.joined().contains("**Edit selected agents** off"))
    }

    func testFindPoliciesListsMatchesWithWhoCreatedAndLastEditedThem() async throws {
        let service = FakeService()
        let recent = ServiceInput.daysAgo(20)
        let source: [String: Any] = [
            "object": "data_source", "id": "7c000000-0000-4000-8000-00000000c001", "title": title("Policy register"),
            "properties": ["Name": ["id": "title", "name": "Name", "type": "title", "title": [:]]],
            "parent": ["type": "database_id", "database_id": "7d000000-0000-4000-8000-00000000d001"],
            "created_time": "2023-05-01T09:00:00.000Z", "created_by": user(sam), "last_edited_time": recent, "last_edited_by": user(dana), "in_trash": false,
        ]
        service.answers["/v1/search"] = try ok("POST", "/v1/search", list([
            page(policyID, "Access Control Policy", edited: recent), source,
            page("1a2b3c4d-0000-4000-8000-00000000a002", "Old Backup Policy", edited: "2021-06-01T09:00:00.000Z"),
        ]))
        try answerNames(service)
        let result = try await callTool(Notion.adapter, "find-policies", "{}", on: service, in: notion)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("3 matches for \"policy\""), result.text)
        XCTAssertTrue(result.text.contains("Page \"Access Control Policy\": last edited \(recent) by Dana Reyes, created 2024-02-01T09:00:00.000Z by Sam Ortiz"), result.text)
        XCTAssertTrue(result.text.contains("Database \"Policy register\""), result.text)
        XCTAssertTrue(result.text.contains("read it with policy-register"), result.text)
        XCTAssertTrue(result.text.contains("\"Old Backup Policy\": last edited 2021-06-01T09:00:00.000Z by Dana Reyes, created 2024-02-01T09:00:00.000Z by Sam Ortiz (not edited for over a year)"), result.text)
        XCTAssertTrue(result.text.contains("1 not edited for over a year"), result.text)
        let search = try body(service.requests.first)
        XCTAssertEqual(search["query"] as? String, "policy")
        XCTAssertEqual(search["page_size"] as? Int, 50)
        XCTAssertNil(search["filter"])
        XCTAssertEqual(service.requests.filter { $0.url?.path.hasPrefix("/v1/users/") == true }.count, 2, "Each person is looked up once")
        try checkRequests(service)
    }

    func testFindPoliciesNarrowsToDatabasesAndFollowsTheCursor() async throws {
        let service = FakeService()
        let source = { (id: String) -> [String: Any] in
            ["object": "data_source", "id": id, "title": self.title("Risk register"), "properties": [:], "in_trash": false]
        }
        service.sequences["/v1/search"] = [
            try ok("POST", "/v1/search", list([source("7c000000-0000-4000-8000-00000000c001")], next: "cursor-2")),
            try ok("POST", "/v1/search", list([source("7c000000-0000-4000-8000-00000000c002")])),
        ]
        let result = try await callTool(Notion.adapter, "find-policies", #"{"query":"risk register","kind":"database","limit":5}"#, on: service, in: notion)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("2 matches"), result.text)
        let first = try body(service.requests[0]), second = try body(service.requests[1])
        XCTAssertEqual((first["filter"] as? [String: Any])?["value"] as? String, "data_source")
        XCTAssertEqual((first["filter"] as? [String: Any])?["property"] as? String, "object")
        XCTAssertEqual(first["query"] as? String, "risk register")
        XCTAssertEqual(first["page_size"] as? Int, 5)
        XCTAssertNil(first["start_cursor"])
        XCTAssertEqual(second["start_cursor"] as? String, "cursor-2")
        XCTAssertEqual(second["page_size"] as? Int, 4)
        try checkRequests(service)
    }

    func testPolicyPageReadsItsPropertiesEditorsAndText() async throws {
        let service = FakeService()
        let properties: [String: Any] = [
            "Owner": ["id": "own1", "type": "people", "people": [person(sam, "Sam Ortiz")]],
            "Next review": ["id": "rev1", "type": "date", "date": ["start": "2027-03-01", "end": NSNull(), "time_zone": NSNull()]],
            "Status": ["id": "sta1", "type": "status", "status": ["id": "s1", "name": "Approved", "color": "green"]],
            "Verification": ["id": "vrfy", "type": "verification", "verification": [
                "state": "verified", "verified_by": user(sam),
                "date": ["start": "2026-09-01T09:00:00.000Z", "end": "2027-09-01T09:00:00.000Z", "time_zone": NSNull()]]],
        ]
        service.answers["/v1/pages/\(policyID)"] = try ok("GET", "/v1/pages/\(policyID)", page(policyID, "Access Control Policy", edited: "2026-10-02T08:00:00.000Z", properties: properties))
        let text = "# Access Control Policy\n\nAccess is granted on least privilege and reviewed quarterly.\n" + String(repeating: "Detail. ", count: 300)
        service.answers["/v1/pages/\(policyID)/markdown"] = try ok("GET", "/v1/pages/\(policyID)/markdown",
            ["object": "page_markdown", "id": policyID, "markdown": text, "truncated": true, "unknown_block_ids": ["2b000000-0000-4000-8000-0000000000e1"]])
        try answerNames(service)
        let undashed = policyID.replacingOccurrences(of: "-", with: "").uppercased()
        let result = try await callTool(Notion.adapter, "policy-page", #"{"page":"\#(undashed)","maxCharacters":1000}"#, on: service, in: notion)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("\"Access Control Policy\""), result.text)
        XCTAssertTrue(result.text.contains("created 2024-02-01T09:00:00.000Z by Sam Ortiz, last edited 2026-10-02T08:00:00.000Z by Dana Reyes"), result.text)
        XCTAssertTrue(result.text.contains("Next review: 2027-03-01"), result.text)
        XCTAssertTrue(result.text.contains("Owner: Sam Ortiz"), result.text)
        XCTAssertTrue(result.text.contains("Status: Approved"), result.text)
        XCTAssertTrue(result.text.contains("Verification: verified by Sam Ortiz on 2026-09-01T09:00:00.000Z, until 2027-09-01T09:00:00.000Z"), result.text)
        XCTAssertTrue(result.text.contains("reviewed quarterly"), result.text)
        XCTAssertTrue(result.text.contains("Shown: the first 1000 of \(text.count) characters."), result.text)
        XCTAssertTrue(result.text.contains("Notion left out 1 blocks"), result.text)
        XCTAssertEqual(service.requests.first?.url?.path, "/v1/pages/\(policyID)", "The ID goes in the dashed form Notion gives")
        XCTAssertEqual(result.structured?["shortened"] as? Bool, true)
        try checkRequests(service)
    }

    func testPolicyPageSaysWhenThePageIsNotShared() async throws {
        let service = FakeService()
        service.answers["/v1/pages/\(policyID)"] = (404, #"{"object":"error","status":404,"code":"object_not_found","message":"Could not find page."}"#)
        let result = try await callTool(Notion.adapter, "policy-page", #"{"page":"\#(policyID)"}"#, on: service, in: notion)
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("Notion has no page \(policyID) shared with the connection"), result.text)
        try checkRequests(service)
    }

    func testPolicyRegisterReadsADatabaseAndFlagsOverdueAndMissingReviewsVerificationAndOwners() async throws {
        // Notion does not say whether a database's ID read as a data source is not found or invalid; either leads to the database.
        for refusal in [(404, #"{"object":"error","status":404,"code":"object_not_found","message":"Could not find data source."}"#),
                        (400, #"{"object":"error","status":400,"code":"validation_error","message":"Provided ID is a database, not a data source."}"#)] {
            try await checkPolicyRegister(refusingTheDatabaseIDWith: refusal)
        }
    }

    private func checkPolicyRegister(refusingTheDatabaseIDWith refusal: (Int, String)) async throws {
        let service = FakeService()
        let database = "7d000000-0000-4000-8000-00000000d001", source = "7c000000-0000-4000-8000-00000000c001"
        service.answers["/v1/data_sources/\(database)"] = refusal
        service.answers["/v1/databases/\(database)"] = try ok("GET", "/v1/databases/\(database)", [
            "object": "database", "id": database, "title": title("Policies"),
            "data_sources": [["id": source, "name": "Policies"], ["id": "7c000000-0000-4000-8000-00000000c009", "name": "Archive"]],
        ])
        service.answers["/v1/data_sources/\(source)"] = try ok("GET", "/v1/data_sources/\(source)", [
            "object": "data_source", "id": source, "title": title("Policies"),
            "properties": [
                "Name": ["id": "title", "name": "Name", "type": "title", "title": [:]],
                "Owner": ["id": "own1", "name": "Owner", "type": "people", "people": [:]],
                "Approver": ["id": "apr1", "name": "Approver", "type": "people", "people": [:]],
                "Next review": ["id": "rev1", "name": "Next review", "type": "date", "date": [:]],
                "Status": ["id": "sta1", "name": "Status", "type": "status", "status": [:]],
                "Verification": ["id": "vrfy", "name": "Verification", "type": "verification", "verification": [:]],
            ],
        ])
        func row(_ id: String, _ name: String, owner: [[String: Any]], review: String?, verification: Any) -> [String: Any] {
            page(id, name, edited: "2026-09-01T08:00:00.000Z", properties: [
                "Owner": ["id": "own1", "type": "people", "people": owner],
                "Approver": ["id": "apr1", "type": "people", "people": [user(dana)]],
                "Next review": ["id": "rev1", "type": "date", "date": review.map { ["start": $0, "end": NSNull(), "time_zone": NSNull()] as Any } ?? NSNull()],
                "Status": ["id": "sta1", "type": "status", "status": ["id": "s1", "name": "Approved", "color": "green"]],
                "Verification": ["id": "vrfy", "type": "verification", "verification": verification],
            ])
        }
        func verified(_ state: String, by: String, _ start: String, _ end: String) -> [String: Any] {
            ["state": state, "verified_by": user(by), "date": ["start": start, "end": end, "time_zone": NSNull()]]
        }
        service.answers["/v1/data_sources/\(source)/query"] = try ok("POST", "/v1/data_sources/\(source)/query", list([
            row("1a2b3c4d-0000-4000-8000-00000000a001", "Access Control Policy", owner: [person(sam, "Sam Ortiz")], review: "2020-01-15",
                verification: verified("verified", by: dana, "2026-09-01T09:00:00.000Z", "2099-09-01T09:00:00.000Z")),
            row("1a2b3c4d-0000-4000-8000-00000000a002", "Incident Response Policy", owner: [], review: "2099-01-15",
                verification: verified("expired", by: sam, "2025-01-01T09:00:00.000Z", "2026-01-01T09:00:00.000Z")),
            row("1a2b3c4d-0000-4000-8000-00000000a003", "Backup Policy", owner: [person(sam, "Sam Ortiz")], review: nil, verification: NSNull()),
        ]))
        try answerNames(service)
        let result = try await callTool(Notion.adapter, "policy-register", #"{"database":"\#(database)"}"#, on: service, in: notion)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("\"Policies\" (data source \(source)): 3 entries"), result.text)
        XCTAssertTrue(result.text.contains("review \"Next review\" (when the next review is due)"), result.text)
        XCTAssertTrue(result.text.contains("verification \"Verification\""), result.text)
        XCTAssertTrue(result.text.contains("Flagged: 1 no owner, 1 no review date, 1 review overdue, 1 unverified, 1 verification expired."), result.text)
        XCTAssertTrue(result.text.contains("\"Access Control Policy\", owner Sam Ortiz, approver Dana Reyes, review 2020-01-15, status Approved, verified by Dana Reyes on 2026-09-01T09:00:00.000Z, until 2099-09-01T09:00:00.000Z"), result.text)
        XCTAssertTrue(result.text.contains("expired (verified by Sam Ortiz on 2025-01-01T09:00:00.000Z, lapsed 2026-01-01T09:00:00.000Z), last edited"), result.text)
        XCTAssertTrue(result.text.contains("[no owner, verification expired]"), result.text)
        XCTAssertTrue(result.text.contains("unverified, last edited"), result.text)
        XCTAssertTrue(result.text.contains("[review overdue]"), result.text)
        XCTAssertTrue(result.text.contains("owner none"), result.text)
        XCTAssertTrue(result.text.contains("other data sources, not read: Archive"), result.text)
        let query = try XCTUnwrap(service.requests.first { $0.url?.path == "/v1/data_sources/\(source)/query" })
        let asked = URLComponents(url: query.url!, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "filter_properties" }.compactMap(\.value)
        XCTAssertEqual(Set(asked ?? []), ["title", "own1", "apr1", "rev1", "sta1", "vrfy"], "On this version a query answers only the title unless asked")
        XCTAssertEqual(try body(query)["page_size"] as? Int, 100)
        try checkRequests(service)
    }

    func testCheckAccessTriesEachReadAndSaysWhatTheTokenIs() async throws {
        let service = FakeService()
        service.answers["/v1/users/me"] = try ok("GET", "/v1/users/me", ["object": "user", "id": "b0000000-0000-4000-8000-000000000001", "type": "bot", "name": "Pion",
                                                                          "bot": ["owner": ["type": "workspace", "workspace": true], "workspace_name": "Kestrel"]])
        service.answers["/v1/search"] = try ok("POST", "/v1/search", list([page(policyID, "Access Control Policy", edited: "2026-10-02T08:00:00.000Z")]))
        service.answers["/v1/pages/\(policyID)/markdown"] = try ok("GET", "/v1/pages/\(policyID)/markdown", ["object": "page_markdown", "id": policyID, "markdown": "# Access", "truncated": false, "unknown_block_ids": []])
        service.answers["/v1/users"] = try ok("GET", "/v1/users", ["object": "list", "results": [person(dana, "Dana Reyes")], "next_cursor": NSNull(), "has_more": false, "type": "user", "user": [:]])
        let access = try await callTool(Notion.adapter, "check-access", "{}", on: service, in: notion)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("✓ Token: it acts as Pion in Kestrel"), access.text)
        XCTAssertTrue(access.text.contains("✓ Search of shared pages: finds pages, such as \"Access Control Policy\""), access.text)
        XCTAssertTrue(access.text.contains("✓ Page text: reads \"Access Control Policy\""), access.text)
        XCTAssertTrue(access.text.contains("✓ People's names"), access.text)
        XCTAssertFalse(access.text.contains("email"), access.text)
        XCTAssertEqual(try body(service.requests.first { $0.url?.path == "/v1/search" })["page_size"] as? Int, 1)
        try checkRequests(service)

        // A personal access token, as Notion answers one: a bot owned by the person who made it, who may not list
        // people. It reaches everything they can, and here reads email addresses too: both more than these reads need.
        service.requests = []
        let maker: [String: Any] = ["object": "user", "id": dana, "type": "person", "name": "Dana Reyes", "avatar_url": NSNull(), "person": ["email": "dana@kestrel.example"]]
        service.answers["/v1/users/me"] = try ok("GET", "/v1/users/me", ["object": "user", "id": "b0000000-0000-4000-8000-000000000002", "type": "bot", "name": "Dana's token",
                                                                          "bot": ["owner": ["type": "user", "user": maker], "workspace_name": "Kestrel"]])
        service.answers["/v1/users/\(dana)"] = try ok("GET", "/v1/users/\(dana)", maker)
        service.answers["/v1/users"] = (403, #"{"object":"error","status":403,"code":"restricted_resource","message":"Personal access tokens cannot list users."}"#)
        let wide = try await callTool(Notion.adapter, "check-access", "{}", on: service, in: notion)
        XCTAssertTrue(wide.text.contains("This token acts for Dana Reyes: it is a personal access token, which reaches everything they can in Notion"), wide.text)
        XCTAssertTrue(wide.text.contains("Use an internal connection owned by the workspace"), wide.text)
        XCTAssertTrue(wide.text.contains("✓ People's names"), wide.text)
        XCTAssertTrue(wide.text.contains("also reads people's email addresses"), wide.text)
        XCTAssertFalse(service.requests.contains { $0.url?.path == "/v1/users" }, "Notion lists no people for a personal access token")
        try checkRequests(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenMissingCapabilitiesOrNothingShared() async throws {
        let service = FakeService()
        service.answers["/v1/users/me"] = (401, #"{"object":"error","status":401,"code":"unauthorized","message":"API token is invalid."}"#)
        let wrong = try await callTool(Notion.adapter, "check-access", "{}", on: service, in: notion)
        XCTAssertTrue(wrong.text.contains("✗ Token: Notion did not accept the token"), wrong.text)
        XCTAssertTrue(wrong.text.contains("API token is invalid."), wrong.text)
        XCTAssertEqual(service.requests.count, 1)
        try checkRequests(service)

        service.requests = []
        service.answers["/v1/users/me"] = try ok("GET", "/v1/users/me", ["object": "user", "id": "b0000000-0000-4000-8000-000000000001", "type": "bot", "name": "Pion", "bot": [:]])
        service.answers["/v1/search"] = (403, #"{"object":"error","status":403,"code":"restricted_resource","message":"API token does not have access to this resource."}"#)
        service.answers["/v1/users"] = (403, #"{"object":"error","status":403,"code":"restricted_resource","message":"Insufficient permissions for this endpoint."}"#)
        let missing = try await callTool(Notion.adapter, "check-access", "{}", on: service, in: notion)
        XCTAssertTrue(missing.text.contains("✗ Search of shared pages: the connection may not read content: on its Configuration tab"), missing.text)
        XCTAssertTrue(missing.text.contains("tick Read content"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ People's names: the token may not read user information"), missing.text)
        XCTAssertFalse(missing.text.contains("Page text"), missing.text)
        try checkRequests(service)

        service.requests = []
        service.answers["/v1/search"] = try ok("POST", "/v1/search", list([]))
        let empty = try await callTool(Notion.adapter, "check-access", "{}", on: service, in: notion)
        XCTAssertTrue(empty.text.contains("✗ Search of shared pages: no page is shared with the connection"), empty.text)
        try checkRequests(service)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, arguments, reason) in [
            ("policy-page", #"{"page":"not-an-id"}"#, "Notion ID"),
            ("policy-page", #"{"page":"\#(policyID)","maxCharacters":10}"#, "between 1000 and 100000"),
            ("policy-register", #"{"database":"https://example.com/../x"}"#, "Notion ID"),
            ("policy-register", #"{"database":"\#(policyID)","limit":900}"#, "between 1 and 500"),
            ("find-policies", #"{"kind":"wiki"}"#, "kind is one of page, database"),
            ("find-policies", #"{"query":"  "}"#, "query of up to 200"),
            ("find-policies", #"{"limit":0}"#, "between 1 and 100"),
        ] {
            let result = try await callTool(Notion.adapter, tool, arguments, on: service, in: notion)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
            XCTAssertTrue(result.text.contains(reason), result.text)
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testTheContractRefusesWhatNotionDoesNotDocument() throws {
        func request(_ method: String, _ address: String, body: [String: Any]? = nil) -> URLRequest {
            var request = URLRequest(url: URL(string: "https://api.notion.com" + address)!)
            request.httpMethod = method
            request.httpBody = body.map { try! JSONSerialization.data(withJSONObject: $0) }
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("GET", "/v1/users?page_size=10")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/v1/users?limit=10")), "Notion pages with page_size")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/v1/page/\(policyID)")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("DELETE", "/v1/blocks/\(policyID)")), "Not an operation Pion may send")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("PATCH", "/v1/pages/\(policyID)")), "No writes")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/v1/search", body: ["filter": ["property": "object", "value": "database"]])),
                             "Search filters by page or data_source")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v1/pages/\(policyID)", ["object": "page", "id": policyID, "owner": "Sam"]), "Undocumented field")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v1/pages/\(policyID)", ["object": "page"]), "id is required")
        XCTAssertThrowsError(try contract.openAPIResponse("POST", "/v1/search", ["object": "list", "results": [], "has_more": false]), "next_cursor is required")
    }
}
