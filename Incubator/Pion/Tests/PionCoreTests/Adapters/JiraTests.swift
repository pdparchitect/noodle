// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Atlassian's own Jira platform document, or for approvals against Pion's own
/// description of Jira Service Management's, and every answer a test gives is checked against it first.
final class JiraTests: XCTestCase {
    private static let cloudID = "1d3c5a7e-2b4f-4c6d-8e0a-9f1b3d5c7e2a"
    private let jira = try! Jira.preset.makeConnection(name: "Jira", values: ["cloudId": cloudID])
    private let platform = try! ProviderContract("jira")
    private let serviceDesk = try! ProviderContract("jira-service-management")
    private let base = "/ex/jira/" + cloudID

    private func contract(_ path: String) -> ProviderContract { path.contains("/servicedeskapi/") ? serviceDesk : platform }

    /// A 200 answer for `path`, below the site's address, checked against the provider's document.
    private func answer(_ path: String, method: String = "GET", _ payload: Any) throws -> (Int, String) {
        var request = URLRequest(url: URL(string: "https://api.atlassian.com" + base + path)!)
        request.httpMethod = method
        return (200, try contract(path).openAPIResponse(for: request, payload))
    }

    private func assertRequestsFitTheContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            do { try contract(request.url!.path).validateOpenAPIRequest(request) } catch { XCTFail("\(request.url!): \(error)", file: file, line: line) }
        }
    }

    private static let people = ["acc-ada": ("Ada Lovelace", "ada@kestrel.example"), "acc-grace": ("Grace Hopper", "grace@kestrel.example"),
                                 "acc-linus": ("Linus Torvalds", "linus@kestrel.example")]
    private func person(_ id: String) -> [String: Any] {
        ["accountId": id, "displayName": Self.people[id]!.0, "emailAddress": Self.people[id]!.1, "active": true]
    }

    private func issue(_ id: String, _ key: String, status: String = "Done", reporter: String = "acc-ada",
                       created: String = "2026-01-05T09:00:00.000+0000", resolved: String? = "2026-01-06T09:00:00.000+0000") -> [String: Any] {
        ["id": id, "key": key, "fields": [
            "summary": "Upgrade Postgres to 16", "issuetype": ["name": "Change"], "status": ["name": status], "priority": ["name": "High"],
            "resolution": resolved == nil ? NSNull() : ["name": "Done"], "created": created, "resolutiondate": resolved ?? NSNull(),
            "reporter": person(reporter), "assignee": person("acc-grace"), "project": ["key": "CHG", "name": "Changes"], "labels": ["database"],
        ] as [String: Any]]
    }

    private func history(_ id: String, by author: String, at time: String, _ field: String, _ from: String, _ to: String) -> [String: Any] {
        ["id": id, "author": person(author), "created": time,
         "items": [["field": field, "fieldId": field, "fieldtype": "jira", "fromString": from, "toString": to]]]
    }

    func testTheConnectionReachesTheSiteThroughAtlassiansGatewayWithBasicAuth() async throws {
        XCTAssertEqual(jira.endpoint.absoluteString, "https://api.atlassian.com/ex/jira/" + Self.cloudID)
        XCTAssertEqual(jira.tokenHeader, "Authorization")
        guard case .connection(let configuration) = Jira.preset.configuration else { return XCTFail() }
        XCTAssertEqual(configuration.tokenScheme, "Basic")
        XCTAssertEqual(try configuration.composedToken?.compose("pion@kestrel.example", "ATATT3x"),
                       Data("pion@kestrel.example:ATATT3x".utf8).base64EncodedString())
        XCTAssertEqual(Jira.scopes, ["read:jira-work", "read:jira-user", "read:servicedesk-request"])
        let tools = try JSONSerialization.jsonObject(with: try await Jira.adapter.tools(for: jira)) as? [String: Any]
        let names = ((tools?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.sorted()
        XCTAssertEqual(names, ["check-access", "status-changes", "ticket-history", "tickets"])
    }

    func testTicketsReadsAPopulationOverAPeriodPageByPage() async throws {
        let service = FakeService()
        service.sequences[base + "/rest/api/3/search/jql"] = [
            try answer("/rest/api/3/search/jql", ["issues": [issue("10001", "CHG-1"), issue("10002", "CHG-2", created: "2026-01-07T09:00:00.000+0000",
                                                                                         resolved: "2026-01-10T21:00:00.000+0000")],
                                                  "nextPageToken": "page-2", "isLast": false]),
            try answer("/rest/api/3/search/jql", ["issues": [issue("10003", "CHG-3", status: "In Review", resolved: nil)], "isLast": true]),
        ]
        let result = try await callTool(Jira.adapter, "tickets", #"{"jql":"project = CHG AND issuetype = Change","since":"2026-01-01","until":"2026-03-31","limit":3}"#,
                                        on: service, in: jira)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 2)
        let first = queryItems(service.requests.first), second = queryItems(service.requests.last)
        XCTAssertEqual(first["jql"], #"(project = CHG AND issuetype = Change) AND created >= "2026-01-01" AND created < "2026-04-01" ORDER BY created ASC"#)
        XCTAssertEqual(first["maxResults"], "3")
        XCTAssertNil(first["nextPageToken"])
        XCTAssertEqual(second["nextPageToken"], "page-2")
        XCTAssertEqual(second["maxResults"], "1")
        XCTAssertEqual(first["fields"], Jira.fields)
        XCTAssertTrue(result.text.hasPrefix("3 tickets for created 2026-01-01 to 2026-03-31"), result.text)
        XCTAssertTrue(result.text.contains("2 resolved, median 2.3 d to resolve."), result.text)
        XCTAssertTrue(result.text.contains("CHG-1 [Change, Done / Done] Upgrade Postgres to 16 — reported by Ada Lovelace <ada@kestrel.example>"), result.text)
        XCTAssertTrue(result.text.contains("(24 h to resolve)"), result.text)
        let tickets = try XCTUnwrap(result.structured?["tickets"] as? [[String: Any]])
        XCTAssertEqual(tickets.map { $0["key"] as? String }, ["CHG-1", "CHG-2", "CHG-3"])
        XCTAssertEqual(tickets[1]["hoursToResolve"] as? Double, 84)
        XCTAssertNil(tickets[2]["hoursToResolve"])
        XCTAssertNil(result.structured?["nextPageToken"])
    }

    func testTicketsSaysWhereToGoOnAndWhatJiraSaidOfBadJQL() async throws {
        let service = FakeService()
        service.answers[base + "/rest/api/3/search/jql"] = try answer("/rest/api/3/search/jql", ["issues": [issue("10001", "CHG-1")], "nextPageToken": "page-2", "isLast": false])
        let more = try await callTool(Jira.adapter, "tickets", #"{"limit":1,"dateField":"resolved"}"#, on: service, in: jira)
        XCTAssertFalse(more.isError, more.text)
        let since = try XCTUnwrap(more.structured?["since"] as? String), until = try XCTUnwrap(more.structured?["until"] as? String)
        XCTAssertTrue(more.text.contains("more match: pass nextPageToken with the same jql and dateField, since \(since) and until \(until) to go on."), more.text)
        XCTAssertEqual(more.structured?["nextPageToken"] as? String, "page-2")
        XCTAssertTrue(queryItems(service.requests.first)["jql"]!.hasPrefix("resolved >= "), queryItems(service.requests.first)["jql"]!)
        assertRequestsFitTheContract(service)

        service.answers[base + "/rest/api/3/search/jql"] = (400, #"{"errorMessages":["Field 'approver' does not exist or you do not have permission to view it."],"errors":{}}"#)
        let wrong = try await callTool(Jira.adapter, "tickets", #"{"jql":"approver = currentUser()"}"#, on: service, in: jira)
        XCTAssertTrue(wrong.isError)
        XCTAssertTrue(wrong.text.contains("Field 'approver' does not exist"), wrong.text)
        assertRequestsFitTheContract(service)
    }

    func testStatusChangesSaysWhoMovedEachTicketAndFlagsSelfApproval() async throws {
        let service = FakeService()
        service.answers[base + "/rest/api/3/search/jql"] = try answer("/rest/api/3/search/jql", [
            "issues": [issue("10001", "CHG-1"), issue("10002", "CHG-2", reporter: "acc-linus")], "isLast": true])
        service.answers[base + "/rest/api/3/changelog/bulkfetch"] = try answer("/rest/api/3/changelog/bulkfetch", method: "POST", ["issueChangeLogs": [
            ["issueId": "10001", "changeHistories": [
                history("1", by: "acc-grace", at: "2026-01-05T10:00:00.000+0000", "status", "To Do", "In Review"),
                history("2", by: "acc-ada", at: "2026-01-05T11:00:00.000+0000", "status", "In Review", "Approved"),
            ]],
            ["issueId": "10002", "changeHistories": [
                history("3", by: "acc-ada", at: "2026-01-05T12:00:00.000+0000", "status", "In Review", "Approved"),
                history("4", by: "acc-ada", at: "2026-01-05T12:05:00.000+0000", "assignee", "Grace Hopper", "Linus Torvalds"),
            ]],
        ]])
        let result = try await callTool(Jira.adapter, "status-changes", #"{"jql":"project = CHG","since":"2026-01-01","until":"2026-01-31"}"#, on: service, in: jira)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(service.requests.last?.httpBody)) as? [String: Any])
        XCTAssertEqual(body["issueIdsOrKeys"] as? [String], ["10001", "10002"])
        XCTAssertEqual(body["fieldIds"] as? [String], ["status", "assignee"])
        XCTAssertEqual(queryItems(service.requests.first)["maxResults"], "50")
        XCTAssertTrue(result.text.contains("Moved into an approved status by its own reporter or assignee: CHG-1."), result.text)
        XCTAssertTrue(result.text.contains("CHG-1 (Done, reported by Ada Lovelace <ada@kestrel.example>): → In Review by Grace Hopper <grace@kestrel.example> at 2026-01-05T10:00:00.000+0000; → Approved by Ada Lovelace"), result.text)
        let tickets = try XCTUnwrap(result.structured?["tickets"] as? [[String: Any]])
        XCTAssertEqual(tickets.map { $0["approvedByOwnReporterOrAssignee"] as? Bool }, [true, false])
        XCTAssertEqual((tickets[1]["changes"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)
    }

    func testTicketHistoryReadsTheWholeChangelogAndTheApprovals() async throws {
        let service = FakeService()
        service.answers[base + "/rest/api/3/issue/CHG-1"] = try answer("/rest/api/3/issue/CHG-1", issue("10001", "CHG-1"))
        service.sequences[base + "/rest/api/3/issue/CHG-1/changelog"] = [
            try answer("/rest/api/3/issue/CHG-1/changelog", ["startAt": 0, "maxResults": 2, "total": 3, "isLast": false, "values": [
                history("1", by: "acc-grace", at: "2026-01-05T10:00:00.000+0000", "status", "To Do", "In Review"),
                history("2", by: "acc-ada", at: "2026-01-05T10:30:00.000+0000", "description", "", "Rollback plan added"),
            ]]),
            try answer("/rest/api/3/issue/CHG-1/changelog", ["startAt": 2, "maxResults": 2, "total": 3, "isLast": true, "values": [
                history("3", by: "acc-linus", at: "2026-01-05T11:00:00.000+0000", "assignee", "Ada Lovelace", "Grace Hopper"),
            ]]),
        ]
        service.answers[base + "/rest/servicedeskapi/request/CHG-1/approval"] = try answer("/rest/servicedeskapi/request/CHG-1/approval", [
            "size": 1, "start": 0, "limit": 50, "isLastPage": true, "values": [[
                "id": "7", "name": "Change approval", "finalDecision": "approved",
                "approvers": [["approver": person("acc-linus"), "approverDecision": "approved"], ["approver": person("acc-grace"), "approverDecision": "approved"]],
                "createdDate": ["iso8601": "2026-01-05T10:00:00+0000", "epochMillis": 1_767_607_200_000],
                "completedDate": ["iso8601": "2026-01-05T10:45:00+0000", "epochMillis": 1_767_609_900_000],
            ]]])
        let result = try await callTool(Jira.adapter, "ticket-history", #"{"key":"chg-1"}"#, on: service, in: jira)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.map { queryItems($0)["startAt"] }, [nil, "0", "2", nil])
        XCTAssertEqual(queryItems(service.requests[0])["fields"], Jira.fields)
        XCTAssertTrue(result.text.contains("Approvals:\n  Change approval: approved (Linus Torvalds <linus@kestrel.example>: approved, Grace Hopper <grace@kestrel.example>: approved), asked 2026-01-05T10:00:00+0000, completed 2026-01-05T10:45:00+0000"), result.text)
        XCTAssertTrue(result.text.contains("Approved by its own reporter or assignee: Grace Hopper <grace@kestrel.example>."), result.text)
        XCTAssertTrue(result.text.contains("Status changes: 1\n  2026-01-05T10:00:00.000+0000 Grace Hopper <grace@kestrel.example>: To Do → In Review"), result.text)
        XCTAssertTrue(result.text.contains("Assignee changes: 1\n  2026-01-05T11:00:00.000+0000 Linus Torvalds <linus@kestrel.example>: Ada Lovelace → Grace Hopper"), result.text)
        XCTAssertTrue(result.text.contains("Other changes: description 1"), result.text)
        XCTAssertEqual((result.structured?["changes"] as? [[String: Any]])?.count, 3)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)

        service.answers[base + "/rest/servicedeskapi/request/CHG-1/approval"] = (404, #"{"errorMessage":"The request does not exist."}"#)
        service.sequences[base + "/rest/api/3/issue/CHG-1/changelog"] = [try answer("/rest/api/3/issue/CHG-1/changelog", ["isLast": true, "values": []])]
        let plain = try await callTool(Jira.adapter, "ticket-history", #"{"key":"CHG-1"}"#, on: service, in: jira)
        XCTAssertFalse(plain.isError, plain.text)
        XCTAssertTrue(plain.text.contains("No Jira Service Management approvals: CHG-1 is not a service request"), plain.text)
        XCTAssertTrue(plain.text.contains("Status changes: none"), plain.text)
        assertRequestsFitTheContract(service)
    }

    func testCheckAccessTriesEachReadAndSaysWhatTheAccountMayChange() async throws {
        let service = FakeService()
        service.answers[base + "/rest/api/3/myself"] = try answer("/rest/api/3/myself", [
            "accountId": "acc-pion", "accountType": "app", "displayName": "Pion", "emailAddress": "pion@serviceaccount.atlassian.com", "active": true])
        service.answers[base + "/rest/api/3/search/jql"] = try answer("/rest/api/3/search/jql", ["issues": [["id": "10001", "key": "CHG-1"]], "isLast": true])
        service.answers[base + "/rest/api/3/issue/CHG-1/changelog"] = try answer("/rest/api/3/issue/CHG-1/changelog", ["total": 0, "isLast": true, "values": []])
        service.answers[base + "/rest/servicedeskapi/servicedesk"] = try answer("/rest/servicedeskapi/servicedesk", [
            "size": 1, "start": 0, "limit": 1, "isLastPage": false, "values": [["id": "1", "projectKey": "IT", "projectName": "IT help"]]])
        service.answers[base + "/rest/api/3/mypermissions"] = try answer("/rest/api/3/mypermissions", ["permissions": [
            "BROWSE_PROJECTS": ["key": "BROWSE_PROJECTS", "havePermission": true], "EDIT_ISSUES": ["key": "EDIT_ISSUES", "havePermission": true],
            "ADMINISTER_PROJECTS": ["key": "ADMINISTER_PROJECTS", "type": "PROJECT", "havePermission": true],
            "ADMINISTER": ["key": "ADMINISTER", "type": "GLOBAL", "havePermission": false]]])
        let access = try await callTool(Jira.adapter, "check-access", "{}", on: service, in: jira)
        XCTAssertFalse(access.isError, access.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(access.text.contains("· Site \(Self.cloudID), reached through Atlassian's API gateway"), access.text)
        XCTAssertTrue(access.text.contains("✓ The account (read:jira-user): Pion <pion@serviceaccount.atlassian.com>, a service account"), access.text)
        XCTAssertTrue(access.text.contains("✓ Ticket search (read:jira-work): it finds tickets, such as CHG-1"), access.text)
        XCTAssertTrue(access.text.contains("✓ Ticket history (read:jira-work)"), access.text)
        XCTAssertTrue(access.text.contains("✓ Jira Service Management (read:servicedesk-request): the account sees service projects"), access.text)
        XCTAssertTrue(access.text.contains("The account holds Administer projects: the token's read scopes"), access.text)
        XCTAssertTrue(access.text.contains("Jira reports the account may hold Edit issues somewhere, which includes rights it would have as a ticket's reporter"), access.text)
        XCTAssertFalse(access.text.contains("Administer Jira"), access.text)
        XCTAssertFalse(access.text.contains("✗"), access.text)
        let search = try XCTUnwrap(service.requests.first { $0.url!.path.hasSuffix("/search/jql") })
        XCTAssertEqual(queryItems(search)["jql"], "created >= -30d ORDER BY created DESC")
        XCTAssertEqual(queryItems(search)["maxResults"], "1")
        XCTAssertTrue(service.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenOrMissingPermission() async throws {
        let service = FakeService()
        for path in ["/rest/api/3/myself", "/rest/api/3/search/jql", "/rest/servicedeskapi/servicedesk", "/rest/api/3/mypermissions"] {
            service.answers[base + path] = (401, #"{"code":401,"message":"Unauthorized; scope does not match"}"#)
        }
        let refused = try await callTool(Jira.adapter, "check-access", "{}", on: service, in: jira)
        XCTAssertFalse(refused.isError, refused.text)
        XCTAssertTrue(refused.text.contains("✗ The account (read:jira-user): Atlassian did not accept the email and API token"), refused.text)
        XCTAssertTrue(refused.text.contains("(it said: Unauthorized; scope does not match)"), refused.text)
        XCTAssertTrue(refused.text.contains("✗ Ticket search (read:jira-work): Atlassian did not accept"), refused.text)
        assertRequestsFitTheContract(service)
        service.requests.removeAll()

        service.answers[base + "/rest/api/3/myself"] = try answer("/rest/api/3/myself", ["displayName": "Pion", "accountType": "atlassian"])
        service.answers[base + "/rest/api/3/search/jql"] = (403, #"{"errorMessages":["You do not have permission to browse."]}"#)
        service.answers[base + "/rest/servicedeskapi/servicedesk"] = (403, #"{"errorMessage":"You do not have permission."}"#)
        service.answers[base + "/rest/api/3/mypermissions"] = try answer("/rest/api/3/mypermissions", ["permissions": [
            "BROWSE_PROJECTS": ["havePermission": false]]])
        let forbidden = try await callTool(Jira.adapter, "check-access", "{}", on: service, in: jira)
        XCTAssertTrue(forbidden.text.contains("✓ The account (read:jira-user): Pion, a user"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Ticket search (read:jira-work): the account may not read this: give it the Browse projects permission"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Jira Service Management: the account may not see service projects"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Browse projects: the account may browse no project"), forbidden.text)
        XCTAssertFalse(forbidden.text.contains("Ticket history"), forbidden.text)
        assertRequestsFitTheContract(service)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input, said) in [
            ("tickets", #"{"since":"2026/01/01"}"#, "Give days as YYYY-MM-DD"),
            ("tickets", #"{"since":"2026-03-01","until":"2026-01-01"}"#, "since must not be after until"),
            ("tickets", #"{"jql":"project = CHG ORDER BY key"}"#, "Leave ORDER BY out"),
            ("tickets", #"{"jql":"project = A) OR (project = B"}"#, "parentheses in jql do not balance"),
            ("status-changes", #"{"jql":"(project = A"}"#, "parentheses in jql do not balance"),
            ("tickets", #"{"limit":501}"#, "between 1 and 500"),
            ("tickets", #"{"dateField":"closed"}"#, "dateField is one of created, resolved, updated"),
            ("status-changes", #"{"limit":0}"#, "between 1 and 100"),
            ("ticket-history", #"{"key":"../../myself"}"#, "Give the ticket by its key"),
            ("ticket-history", #"{}"#, "key is required"),
        ] {
            let result = try await callTool(Jira.adapter, tool, input, on: service, in: jira)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
            XCTAssertTrue(result.text.contains(said), "\(tool) \(input): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertTrue(Jira.balanced(#"summary ~ "rollback (db" AND (project = CHG OR text ~ 'it\'s )')"#))
    }

    /// The contract checks would catch the adapter using the search Atlassian retired, a parameter of it, or a field Jira
    /// does not document.
    func testTheContractCatchesWrongPathsParametersAndFields() async throws {
        let service = FakeService()
        service.answers[base + "/rest/api/3/search/jql"] = try answer("/rest/api/3/search/jql", ["issues": [], "isLast": true])
        _ = try await callTool(Jira.adapter, "tickets", "{}", on: service, in: jira)
        let sent = try XCTUnwrap(service.requests.first)
        XCTAssertNoThrow(try platform.validateOpenAPIRequest(sent))

        func changed(_ path: String? = nil, _ rename: (String, String)? = nil) throws -> URLRequest {
            var request = sent
            var components = try XCTUnwrap(URLComponents(url: sent.url!, resolvingAgainstBaseURL: false))
            if let path { components.path = base + path }
            if let rename { components.queryItems = components.queryItems?.map { $0.name == rename.0 ? URLQueryItem(name: rename.1, value: $0.value) : $0 } }
            request.url = components.url
            return request
        }
        XCTAssertThrowsError(try platform.validateOpenAPIRequest(changed("/rest/api/3/search")), "The retired search is not in the document")
        XCTAssertThrowsError(try platform.validateOpenAPIRequest(changed(nil, ("maxResults", "limit"))), "search/jql takes maxResults")
        XCTAssertThrowsError(try platform.validateOpenAPIRequest(changed(nil, ("jql", "query"))))
        XCTAssertThrowsError(try answer("/rest/api/3/search/jql", ["issues": [], "total": 0]), "search/jql answers with no total")
        XCTAssertThrowsError(try answer("/rest/api/3/issue/CHG-1/changelog", ["values": [["items": [["field": "status", "toStatus": "Done"]]]]]))
        XCTAssertThrowsError(try answer("/rest/servicedeskapi/request/CHG-1/approval", ["values": [["finalDecision": "accepted"]]]))
        var approvals = URLRequest(url: URL(string: "https://api.atlassian.com\(base)/rest/servicedeskapi/request/CHG-1/approval?start=0&max=50")!)
        approvals.httpMethod = "GET"
        XCTAssertThrowsError(try serviceDesk.validateOpenAPIRequest(approvals), "approvals take limit, not max")
    }
}
