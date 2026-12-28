// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own document of Confluence's API, and every answer the fake service gives
/// is built through it, so a parameter Confluence does not take or a field it does not document fails here.
final class ConfluenceTests: XCTestCase {
    private static let cloudID = "1a11d016-8984-4c3e-b9ab-142dd06acb1b"
    private let confluence = try! Confluence.preset.makeConnection(name: "Confluence", values: ["cloudId": ConfluenceTests.cloudID])
    private let contract = try! ProviderContract("confluence")
    private let root = "/ex/confluence/\(ConfluenceTests.cloudID)/wiki"
    private let recent = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-30 * 86_400))

    private func answer(_ path: String, _ payload: [String: Any], method: String = "GET") throws -> (Int, String) {
        (200, try contract.openAPIResponse(method, path, payload))
    }

    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), "\(request.httpMethod ?? "") \(request.url!)", file: file, line: line)
        }
    }

    private let people: [String: Any] = ["results": [
        ["accountId": "u-owner", "displayName": "Mara Quist", "email": "mara@kestrel.example", "accountStatus": "active"],
        ["accountId": "u-left", "displayName": "Tom Reyes", "email": "", "accountStatus": "inactive"],
    ]]

    func testTheGatewaySiteAndBasicCredentials() throws {
        XCTAssertEqual(confluence.endpoint.absoluteString, "https://api.atlassian.com/ex/confluence/\(Self.cloudID)/wiki")
        XCTAssertEqual(confluence.tokenHeader, "Authorization")
        XCTAssertEqual(confluence.adapter, "confluence")
        guard case .connection(let configuration) = Confluence.preset.configuration else { return XCTFail() }
        XCTAssertEqual(try configuration.composedToken?.compose("pion@serviceaccount.atlassian.com", "T0K"),
                       Data("pion@serviceaccount.atlassian.com:T0K".utf8).base64EncodedString())
        for wrong in ["a/b", "x?y=1", ""] {
            XCTAssertThrowsError(try Confluence.preset.makeConnection(name: "Confluence", values: ["cloudId": wrong]), wrong)
        }
        XCTAssertTrue(Confluence.setup.contains { $0.contains("https://admin.atlassian.com") && $0.contains("Service accounts") })
        XCTAssertTrue(Confluence.setup.contains { $0.contains("/_edge/tenant_info") })
        XCTAssertTrue(Confluence.scopes.allSatisfy { $0.hasPrefix("read:") || $0.hasPrefix("search:") })
    }

    func testSpacesFollowTheCursorAndNameTheirOwners() async throws {
        let service = FakeService()
        service.sequences[root + "/api/v2/spaces"] = [
            try answer("/api/v2/spaces", ["results": [["id": "65537", "key": "POL", "name": "Policies", "type": "global", "status": "current",
                                                       "spaceOwnerId": "u-owner", "createdAt": "2024-02-01T10:00:00.000Z"]],
                                          "_links": ["next": "/wiki/api/v2/spaces?cursor=c2&limit=1", "base": "https://kestrel.atlassian.net/wiki"]]),
            try answer("/api/v2/spaces", ["results": [["id": "65538", "key": "ISMS", "name": "ISMS", "type": "global", "status": "current",
                                                       "spaceOwnerId": "u-left", "createdAt": "2023-05-01T10:00:00.000Z"]],
                                          "_links": ["base": "https://kestrel.atlassian.net/wiki"]]),
        ]
        service.answers[root + "/api/v2/users-bulk"] = try answer("/api/v2/users-bulk", people, method: "POST")
        let result = try await callTool(Confluence.adapter, "spaces", #"{"keys":["POL","ISMS"]}"#, on: service, in: confluence)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("POL — Policies (global, ID 65537), owner Mara Quist, made 2024-02-01"), result.text)
        XCTAssertTrue(result.text.contains("owner Tom Reyes (inactive)"), result.text)
        XCTAssertFalse(result.text.contains("More spaces exist"), result.text)
        checkRequests(service)
        XCTAssertEqual(service.requests.count, 3)
        XCTAssertEqual(queryItems(service.requests[0])["keys"], "POL,ISMS")
        XCTAssertEqual(queryItems(service.requests[0])["status"], "current")
        XCTAssertNil(queryItems(service.requests[0])["cursor"])
        XCTAssertEqual(queryItems(service.requests[1])["cursor"], "c2")
        let lookup = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(service.requests[2].httpBody)) as? [String: [String]])
        XCTAssertEqual(lookup["accountIds"], ["u-left", "u-owner"])

        let refused = try await callTool(Confluence.adapter, "spaces", #"{"keys":["PO\"L"]}"#, on: service, in: confluence)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("is not a space key"), refused.text)
    }

    func testFindPagesSearchesByCQLOldestFirstAndMarksOverduePages() async throws {
        let service = FakeService()
        service.answers[root + "/rest/api/search"] = try answer("/rest/api/search", [
            "results": [
                ["content": ["id": "98306", "type": "page", "status": "current", "title": "Access Control Policy"],
                 "title": "@@@hl@@@Access@@@endhl@@@ Control Policy", "url": "/spaces/POL/pages/98306/Access+Control+Policy",
                 "lastModified": "2024-11-02T09:15:00.000Z", "resultGlobalContainer": ["title": "Policies", "displayUrl": "/spaces/POL"]],
                ["content": ["id": "98410", "type": "page", "status": "current", "title": "Incident Response Policy"],
                 "title": "Incident Response Policy", "url": "/spaces/POL/pages/98410/Incident+Response+Policy",
                 "lastModified": recent, "resultGlobalContainer": ["title": "Policies", "displayUrl": "/spaces/POL"]],
            ],
            "start": 0, "limit": 50, "size": 2, "totalSize": 2, "cqlQuery": "type = page", "searchDuration": 12,
            "_links": ["base": "https://kestrel.atlassian.net/wiki"],
        ])
        let result = try await callTool(Confluence.adapter, "find-pages", #"{"space":"POL","label":"policy","title":"policy"}"#, on: service, in: confluence)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("2 pages match; 2 shown, oldest change first, 1 not changed in 365 days"), result.text)
        XCTAssertTrue(result.text.contains("overdue Access Control Policy (ID 98306) in Policies, last changed 2024-11-02"), result.text)
        XCTAssertTrue(result.text.contains("\nIncident Response Policy (ID 98410)"), result.text)
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["cql"], #"type = page AND space = "POL" AND label = "policy" AND title ~ "policy" ORDER BY lastmodified ASC"#)
        XCTAssertEqual(sent["excerpt"], "none")
        XCTAssertEqual(sent["limit"], "50")

        _ = try await callTool(Confluence.adapter, "find-pages", #"{"label":"policy","overdueOnly":true,"reviewDays":30}"#, on: service, in: confluence)
        XCTAssertTrue(queryItems(service.requests.last)["cql"]!.contains(#"label = "policy" AND lastmodified < ""#))

        for (input, reason) in [("{}", "Give a space, label, title or text"), (#"{"title":"a\" OR space = \"HR"}"#, "without quotes"),
                                (#"{"label":"policy","limit":0}"#, "between 1 and 200"), (#"{"label":"policy","reviewDays":0}"#, "between 1 and 3650")] {
            let refused = try await callTool(Confluence.adapter, "find-pages", input, on: service, in: confluence)
            XCTAssertTrue(refused.isError, input)
            XCTAssertTrue(refused.text.contains(reason), refused.text)
        }
        checkRequests(service)
    }

    func testAPageWithItsOwnerVersionRestrictionAndText() async throws {
        let service = FakeService()
        let storage = """
        <h1>Purpose</h1><p>Access is granted on approval &amp; reviewed <strong>quarterly</strong>.</p>\
        <ac:structured-macro ac:name="info"><ac:parameter ac:name="title">secret-setting</ac:parameter>\
        <ac:rich-text-body><p>Owner&#39;s note&nbsp;&#x2014; read&#8230;</p></ac:rich-text-body></ac:structured-macro>\
        <ul><li>MFA everywhere</li><li>No shared accounts</li></ul><ac:plain-text-body><![CDATA[if a < b]]></ac:plain-text-body>
        """
        service.answers[root + "/api/v2/pages/98306"] = try answer("/api/v2/pages/98306", [
            "id": "98306", "status": "current", "title": "Access Control Policy", "spaceId": "65537", "authorId": "u-left",
            "ownerId": "u-owner", "createdAt": "2023-01-10T08:00:00.000Z",
            "version": ["number": 7, "createdAt": "2026-03-04T11:00:00.000Z", "authorId": "u-owner", "message": "Annual review, approved by CISO", "minorEdit": false],
            "body": ["storage": ["representation": "storage", "value": storage]],
            "labels": ["results": [["id": "1", "name": "policy", "prefix": "global"], ["id": "2", "name": "iso27001", "prefix": "global"]]],
            "_links": ["webui": "/spaces/POL/pages/98306/Access+Control+Policy", "base": "https://kestrel.atlassian.net/wiki"],
        ])
        service.answers[root + "/api/v2/pages/98306/restriction-state"] = try answer("/api/v2/pages/98306/restriction-state", [
            "state": "EDIT_RESTRICTED", "createdAt": "2025-06-01T08:00:00.000Z", "createdBy": "u-owner",
        ])
        service.answers[root + "/api/v2/users-bulk"] = try answer("/api/v2/users-bulk", people, method: "POST")
        let result = try await callTool(Confluence.adapter, "page", #"{"id":"98306"}"#, on: service, in: confluence)
        XCTAssertFalse(result.isError, result.text)
        for expected in ["Access Control Policy (page 98306, current) in space 65537",
                         "Owner: Mara Quist; made by Tom Reyes (inactive) on 2023-01-10",
                         #"Current version 7, 2026-03-04, by Mara Quist, message "Annual review, approved by CISO""#,
                         "Labels: policy, iso27001", "Restrictions: EDIT_RESTRICTED, set by Mara Quist on 2025-06-01",
                         "Link: https://kestrel.atlassian.net/wiki/spaces/POL/pages/98306/Access+Control+Policy",
                         "Access is granted on approval & reviewed quarterly.", "Owner's note — read…", "• MFA everywhere", "if a < b"] {
            XCTAssertTrue(result.text.contains(expected), "\(expected) not in \(result.text)")
        }
        XCTAssertFalse(result.text.contains("secret-setting"), result.text)
        XCTAssertFalse(result.text.replacingOccurrences(of: "if a < b", with: "").contains("<"), "Markup is left: \(result.text)")
        XCTAssertEqual(queryItems(service.requests.first)["body-format"], "storage")
        XCTAssertEqual(queryItems(service.requests.first)["include-labels"], "true")
        XCTAssertEqual(result.structured?["owner"] as? String, "Mara Quist")

        let short = try await callTool(Confluence.adapter, "page", #"{"id":"98306","maxCharacters":10}"#, on: service, in: confluence)
        XCTAssertTrue(short.text.contains("more characters: ask for more with maxCharacters."), short.text)
        XCTAssertEqual(short.structured?["truncated"] as? Bool, true)

        // Without the names, the IDs stand in and the result says why.
        service.answers[root + "/api/v2/users-bulk"] = (401, #"{"code":401,"message":"Unauthorized; scope does not match"}"#)
        let unnamed = try await callTool(Confluence.adapter, "page", #"{"id":"98306"}"#, on: service, in: confluence)
        XCTAssertTrue(unnamed.text.contains("Owner: account u-owner"), unnamed.text)
        XCTAssertTrue(unnamed.text.contains("Names could not be read"), unnamed.text)

        let missing = try await callTool(Confluence.adapter, "page", #"{"id":"404"}"#, on: service, in: confluence)
        XCTAssertTrue(missing.text.contains("Confluence has no page 404 that the service account may view"), missing.text)
        for wrong in [#"{"id":"../spaces"}"#, #"{"id":"12a"}"#, #"{"id":"98306","maxCharacters":-1}"#] {
            let refused = try await callTool(Confluence.adapter, "page", wrong, on: service, in: confluence)
            XCTAssertTrue(refused.isError, wrong)
        }
        checkRequests(service)
    }

    func testPageVersionsNewestFirstAcrossCursorPages() async throws {
        let service = FakeService()
        let path = root + "/api/v2/pages/98306/versions"
        service.sequences[path] = [
            try answer("/api/v2/pages/98306/versions", ["results": [
                ["number": 7, "createdAt": recent, "authorId": "u-owner", "message": "Annual review, approved by CISO", "minorEdit": false],
                ["number": 6, "createdAt": recent, "authorId": "u-owner", "message": "", "minorEdit": true],
            ], "_links": ["next": "/wiki/api/v2/pages/98306/versions?cursor=v5&limit=2&sort=-modified-date"]]),
            try answer("/api/v2/pages/98306/versions", ["results": [
                ["number": 5, "createdAt": "2024-02-20T10:00:00.000Z", "authorId": "u-left", "message": "Reviewed", "minorEdit": false],
            ], "_links": [:]]),
        ]
        service.answers[root + "/api/v2/users-bulk"] = try answer("/api/v2/users-bulk", people, method: "POST")
        let result = try await callTool(Confluence.adapter, "page-versions", #"{"id":"98306"}"#, on: service, in: confluence)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("3 versions shown, newest first. In the last 365 days: 2, 1 of them not minor, by 1 person."), result.text)
        XCTAssertTrue(result.text.contains(#"by Mara Quist — "Annual review, approved by CISO""#), result.text)
        XCTAssertTrue(result.text.contains("(minor)"), result.text)
        XCTAssertTrue(result.text.contains(#"v5 2024-02-20 by Tom Reyes (inactive) — "Reviewed""#), result.text)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests[0])["sort"], "-modified-date")
        XCTAssertEqual(queryItems(service.requests[0])["limit"], "100")
        XCTAssertEqual(queryItems(service.requests[1])["cursor"], "v5")
        XCTAssertEqual(queryItems(service.requests[1])["limit"], "98")

        let refused = try await callTool(Confluence.adapter, "page-versions", #"{"id":"98306","limit":501}"#, on: service, in: confluence)
        XCTAssertTrue(refused.text.contains("between 1 and 500"), refused.text)
    }

    func testCheckAccessTriesEachReadAndWarnsWhenTheAccountMayEdit() async throws {
        let service = FakeService()
        service.answers[root + "/api/v2/spaces"] = try answer("/api/v2/spaces", ["results": [
            ["id": "65537", "key": "POL", "name": "Policies", "type": "global", "status": "current"],
        ], "_links": [:]])
        service.answers[root + "/rest/api/search"] = try answer("/rest/api/search", [
            "results": [["content": ["id": "98306", "type": "page", "status": "current", "title": "Access Control Policy"],
                         "title": "Access Control Policy", "url": "/spaces/POL/pages/98306", "lastModified": recent]],
            "start": 0, "limit": 1, "size": 1, "totalSize": 40, "cqlQuery": "type = page", "searchDuration": 3, "_links": [:],
        ])
        service.answers[root + "/api/v2/pages/98306"] = try answer("/api/v2/pages/98306", [
            "id": "98306", "authorId": "u-owner",
            "operations": ["results": [["operation": "read", "targetType": "page"], ["operation": "update", "targetType": "page"]]],
        ])
        service.answers[root + "/api/v2/pages/98306/versions"] = try answer("/api/v2/pages/98306/versions", ["results": [["number": 7]], "_links": [:]])
        service.answers[root + "/api/v2/users-bulk"] = try answer("/api/v2/users-bulk", people, method: "POST")
        let access = try await callTool(Confluence.adapter, "check-access", "{}", on: service, in: confluence)
        XCTAssertFalse(access.isError, access.text)
        for expected in ["✓ Spaces (read:space:confluence): it sees 1 space: POL", "✓ Page search (search:confluence)",
                         "✓ Pages and their versions (read:page:confluence): page 98306 and its versions can be read",
                         "✓ People's names (read:user:confluence)", "also lets it update page 98306",
                         "Give it only read:space:confluence, read:page:confluence, read:user:confluence, search:confluence"] {
            XCTAssertTrue(access.text.contains(expected), "\(expected) not in \(access.text)")
        }
        XCTAssertEqual(queryItems(service.requests.first { $0.url!.path.hasSuffix("/pages/98306") })["include-operations"], "true")

        // What a Viewer may do besides reading changes nothing, so it brings no warning.
        service.answers[root + "/api/v2/pages/98306"] = try answer("/api/v2/pages/98306", [
            "id": "98306", "authorId": "u-owner",
            "operations": ["results": ["read", "export", "copy", "use"].map { ["operation": $0, "targetType": "page"] }],
        ])
        let viewer = try await callTool(Confluence.adapter, "check-access", "{}", on: service, in: confluence)
        XCTAssertTrue(viewer.text.contains("✓ Pages and their versions"), viewer.text)
        XCTAssertFalse(viewer.text.contains("also lets it"), viewer.text)
        checkRequests(service)
    }

    func testNamesAreLookedUpAtMost250AtATime() async throws {
        let service = FakeService()
        let versions = (1...300).map { ["number": $0, "createdAt": recent, "authorId": "u-\($0)", "minorEdit": false] as [String: Any] }
        service.sequences[root + "/api/v2/pages/98306/versions"] = [
            try answer("/api/v2/pages/98306/versions", ["results": Array(versions[..<250]),
                                                         "_links": ["next": "/wiki/api/v2/pages/98306/versions?cursor=v2"]]),
            try answer("/api/v2/pages/98306/versions", ["results": Array(versions[250...]), "_links": [:]]),
        ]
        service.answers[root + "/api/v2/users-bulk"] = try answer("/api/v2/users-bulk", ["results": [
            ["accountId": "u-300", "displayName": "Last Author", "accountStatus": "active"],
        ]], method: "POST")
        let result = try await callTool(Confluence.adapter, "page-versions", #"{"id":"98306","limit":300}"#, on: service, in: confluence)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("v300 "), result.text)
        XCTAssertTrue(result.text.contains("by Last Author"), result.text)
        let lookups = try service.requests.filter { $0.url!.path.hasSuffix("/users-bulk") }.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: [String]])["accountIds"]?.count
        }
        XCTAssertEqual(lookups, [250, 50])
        checkRequests(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenOrAnAccountWithoutConfluence() async throws {
        let service = FakeService()
        let refusal = (401, #"{"code":401,"message":"Unauthorized; scope does not match"}"#)
        service.answers[root + "/api/v2/spaces"] = refusal
        service.answers[root + "/rest/api/search"] = refusal
        let wrong = try await callTool(Confluence.adapter, "check-access", "{}", on: service, in: confluence)
        XCTAssertTrue(wrong.text.contains("✗ Spaces: Atlassian did not accept the token for this"), wrong.text)
        XCTAssertTrue(wrong.text.contains("or it lacks the scope read:space:confluence"), wrong.text)
        XCTAssertTrue(wrong.text.contains("✗ Page search: Atlassian did not accept the token for this: the email or token is wrong, the token expired or was revoked, or it lacks the scope search:confluence"), wrong.text)
        XCTAssertTrue(wrong.text.contains("no page to try them on"), wrong.text)

        let forbidden = (403, #"{"statusCode":403,"message":"Current user not permitted to use Confluence"}"#)
        service.answers[root + "/api/v2/spaces"] = forbidden
        service.answers[root + "/rest/api/search"] = forbidden
        let unlicensed = try await callTool(Confluence.adapter, "check-access", "{}", on: service, in: confluence)
        XCTAssertTrue(unlicensed.text.contains("✗ Spaces: the service account may not use Confluence on this site: in Atlassian Administration, give it the Confluence User role."), unlicensed.text)

        // An operation refused the same way says what to change too.
        let search = try await callTool(Confluence.adapter, "find-pages", #"{"label":"policy"}"#, on: service, in: confluence)
        XCTAssertTrue(search.isError)
        XCTAssertTrue(search.text.contains("Confluence refused page search: the service account may not use Confluence"), search.text)
        checkRequests(service)
    }

    func testTheContractRefusesWhatConfluenceDoesNotTake() throws {
        func request(_ method: String, _ path: String, body: [String: Any]? = nil) -> URLRequest {
            var request = URLRequest(url: URL(string: "https://api.atlassian.com" + root + path)!)
            request.httpMethod = method
            request.httpBody = body.map { try! JSONSerialization.data(withJSONObject: $0) }
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("GET", "/api/v2/spaces?keys=POL&status=current&limit=25")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/spaces?space-key=POL")), "Not a parameter of spaces")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/spaces?limit=500")), "Above the maximum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/page/98306")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("PUT", "/api/v2/pages/98306")), "Pion never writes")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/pages/98306/versions?sort=newest")), "Outside the enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/rest/api/search?limit=5")), "cql is required")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/api/v2/users-bulk", body: ["ids": ["u-owner"]])), "Wrong body field")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v2/pages/98306", ["id": "98306", "lastModifiedBy": "u-owner"]), "Not a documented field")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v2/pages/98306/restriction-state", ["createdBy": "u-owner"]), "state is required")
    }
}
