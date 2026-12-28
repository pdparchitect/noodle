// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Opsgenie's own OpenAPI document, trimmed to the reads Pion makes, and every answer
/// the stand-in gives is built through it, so a parameter Opsgenie does not take, or a field the adapter reads that the
/// document does not describe, fails here.
final class OpsgenieTests: XCTestCase {
    private let account = try! Opsgenie.preset.makeConnection(name: "Opsgenie", values: ["region": "api.opsgenie.com"])
    private let contract = try! ProviderContract("opsgenie")
    private let alertID = "70413a06-38d6-4c85-92b8-5ebc900d42e2-1793660400000"
    private let november = "createdAt >= 1793491200000 AND createdAt <= 1796083199999"

    private func answer(_ path: String, _ payload: [String: Any], on service: FakeService) throws {
        service.answers[path] = (200, try contract.openAPIResponse("GET", path, payload.merging(["requestId": "4f1d2c3b", "took": 0.02]) { $1 }))
    }

    private func refuse(_ path: String, _ status: Int, _ message: String, on service: FakeService) throws {
        service.answers[path] = (status, try contract.openAPIResponse("GET", path, status: status, ["message": message, "took": 0.0, "requestId": "4f1d2c3c"]))
    }

    /// Every request sent so far is a read of the document, with parameters it takes.
    private func assertContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url!.absoluteString, file: file, line: line)
        }
    }

    private var acknowledged: [String: Any] {
        ["id": alertID, "tinyId": "1791", "message": "Payments API down", "status": "closed", "acknowledged": true, "priority": "P1",
         "owner": "ana@kestrel.example", "source": "Datadog", "createdAt": "2026-11-02T09:00:00.000Z", "updatedAt": "2026-11-02T11:10:00.000Z",
         "count": 3, "tags": ["payments"], "integration": ["id": "a1", "name": "Datadog", "type": "Datadog"],
         "report": ["ackTime": 240_000, "closeTime": 7_800_000, "acknowledgedBy": "ana@kestrel.example", "closedBy": "ben@kestrel.example"]]
    }

    func testThePresetSendsTheKeyAsGenieKeyToTheChosenRegionOnly() throws {
        XCTAssertEqual(account.endpoint.absoluteString, "https://api.opsgenie.com")
        XCTAssertEqual(account.tokenHeader, "Authorization")
        XCTAssertEqual(account.tokenScheme, "GenieKey")
        XCTAssertEqual(account.adapter, "opsgenie")
        let europe = try Opsgenie.preset.makeConnection(name: "Opsgenie", values: ["region": "api.eu.opsgenie.com"])
        XCTAssertEqual(europe.endpoint.absoluteString, "https://api.eu.opsgenie.com")
        for region in ["api.example.com", "https://api.opsgenie.com", ""] {
            XCTAssertThrowsError(try Opsgenie.preset.makeConnection(name: "Opsgenie", values: ["region": region]), region)
        }
        XCTAssertTrue(Opsgenie.setup.contains { $0.contains("Settings › App settings › API key management") && $0.contains("/settings/api-key-management") })
        XCTAssertTrue(Opsgenie.setup.contains { $0.contains("**Read**") && $0.contains("**Configuration Access**") && $0.contains("Leave **Create/Update** and **Delete** unticked") })
        XCTAssertTrue(Opsgenie.preset.summary.contains("15 December 2027"))
        XCTAssertTrue(Opsgenie.setup.contains { $0.contains("15 December 2027") && $0.contains("Jira Service Management") })
    }

    func testAlertsInAPeriodWithWhoAcknowledgedAndClosedThemAndHowSoon() async throws {
        let service = FakeService()
        try answer("/v2/alerts/count", ["data": ["count": 2]], on: service)
        try answer("/v2/alerts", ["data": [acknowledged, [
            "id": "81f2c3d4-0000-4000-8000-000000000002", "tinyId": "1792", "message": "Disk full on db-2", "status": "open",
            "acknowledged": false, "priority": "P3", "createdAt": "2026-11-05T10:00:00.000Z", "report": [:] as [String: Any],
        ]], "paging": ["first": "https://api.opsgenie.com/v2/alerts?offset=0&limit=100"]], on: service)
        let result = try await callTool(Opsgenie.adapter, "alerts", #"{"from":"2026-11-01","to":"2026-11-30"}"#, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 alerts created 2026-11-01 to 2026-11-30 (P1 1, P3 1 shown). 1 shown still open."), result.text)
        XCTAssertTrue(result.text.contains("Never acknowledged: #1792."), result.text)
        XCTAssertTrue(result.text.contains("#1791 [P1, closed] Payments API down — created 2026-11-02T09:00:00.000Z, acknowledged by ana@kestrel.example after 4 min, closed by ben@kestrel.example after 2 h 10 min; owner ana@kestrel.example; from Datadog"), result.text)
        XCTAssertTrue(result.text.contains("#1792 [P3, open] Disk full on db-2 — created 2026-11-05T10:00:00.000Z"), result.text)
        XCTAssertFalse(result.text.contains("Showing"), "everything counted was shown")
        XCTAssertEqual(result.structured?["unacknowledged"] as? [String], ["#1792"])
        XCTAssertEqual(queryItems(service.requests[0])["query"], november)
        let listed = queryItems(service.requests[1])
        XCTAssertEqual(listed["query"], november)
        XCTAssertEqual(listed["limit"], "100")
        XCTAssertEqual(listed["sort"], "createdAt")
        XCTAssertEqual(listed["order"], "asc")
        XCTAssertNil(listed["offset"])

        try answer("/v2/alerts/count", ["data": ["count": 40]], on: service)
        try answer("/v2/alerts", ["data": [acknowledged, acknowledged]], on: service)
        let next = try await callTool(Opsgenie.adapter, "alerts", #"{"from":"2026-11-01","to":"2026-11-30","limit":2,"offset":10}"#, on: service, in: account)
        XCTAssertTrue(next.text.contains("Showing 11–12 of 40 alerts; ask again with offset 12 for more."), next.text)
        XCTAssertEqual(queryItems(service.requests.last)["offset"], "10")
        XCTAssertEqual(queryItems(service.requests.last)["limit"], "2")

        try answer("/v2/alerts/count", ["data": ["count": 40]], on: service)
        try answer("/v2/alerts", ["data": [["id": "81f2c3d4-0000-4000-8000-000000000002", "tinyId": "1792", "acknowledged": false, "report": [:] as [String: Any]]]], on: service)
        let partial = try await callTool(Opsgenie.adapter, "alerts", #"{"from":"2026-11-01","to":"2026-11-30","limit":1}"#, on: service, in: account)
        XCTAssertTrue(partial.text.contains("\nNever acknowledged, of those shown: #1792."), partial.text)
        assertContract(service)
    }

    func testAlertLogReadsOneAlertAndEveryEntryOfItsLog() async throws {
        let service = FakeService()
        try answer("/v2/alerts/1791", ["data": acknowledged.merging(["description": "Checkout returns 503", "entity": "payments-api"]) { $1 }], on: service)
        let entries: [[String: Any]] = [
            ["log": "Alert created via Datadog", "type": "system", "owner": "System", "createdAt": "2026-11-02T09:00:00.000Z", "offset": "1793660400000_1"],
            ["log": "Acknowledged", "type": "alertAction", "owner": "ana@kestrel.example", "createdAt": "2026-11-02T09:04:00.000Z", "offset": "1793660640000_2"],
            ["log": "Closed", "type": "alertAction", "owner": "ben@kestrel.example", "createdAt": "2026-11-02T11:10:00.000Z", "offset": "1793668200000_3"],
        ]
        try answer("/v2/alerts/\(alertID)/logs", ["data": entries, "paging": ["first": "https://api.opsgenie.com/v2/alerts/\(alertID)/logs?order=asc"]], on: service)
        let result = try await callTool(Opsgenie.adapter, "alert-log", ##"{"alert":"#1791"}"##, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("#1791 [P1, closed] Payments API down — created 2026-11-02T09:00:00.000Z, acknowledged by ana@kestrel.example after 4 min, closed by ben@kestrel.example after 2 h 10 min."), result.text)
        XCTAssertTrue(result.text.contains("\n2026-11-02T09:04:00.000Z alertAction by ana@kestrel.example: Acknowledged"), result.text)
        XCTAssertTrue(result.text.contains("\n2026-11-02T11:10:00.000Z alertAction by ben@kestrel.example: Closed"), result.text)
        XCTAssertFalse(result.text.contains("goes on"), result.text)
        XCTAssertEqual(queryItems(service.requests.first)["identifierType"], "tiny")
        let log = queryItems(service.requests.last)
        XCTAssertEqual(log["limit"], "100")
        XCTAssertEqual(log["order"], "asc")
        XCTAssertNil(log["offset"])
        XCTAssertEqual(service.requests.last?.url?.path, "/v2/alerts/\(alertID)/logs", "the log is read by the alert's own ID")

        // A full page with more after it says where to go on, and going on asks for the next page from there.
        let long = (1...100).map { ["log": "Notified", "type": "notification", "owner": "ana@kestrel.example", "createdAt": "2026-11-02T09:00:00.000Z", "offset": "1793660400000_\($0)"] }
        try answer("/v2/alerts/\(alertID)", ["data": acknowledged], on: service)
        try answer("/v2/alerts/\(alertID)/logs", ["data": long,"paging": ["next": "https://api.opsgenie.com/v2/alerts/\(alertID)/logs?offset=1793660400000_100"]], on: service)
        let page = try await callTool(Opsgenie.adapter, "alert-log", "{\"alert\":\"\(alertID)\"}", on: service, in: account)
        XCTAssertTrue(page.text.contains("The log goes on: ask again with after 1793660400000_100."), page.text)
        XCTAssertEqual(queryItems(service.requests[service.requests.count - 2])["identifierType"], "id")
        _ = try await callTool(Opsgenie.adapter, "alert-log", #"{"alert":"1791","after":"1793660400000_100"}"#, on: service, in: account)
        XCTAssertEqual(queryItems(service.requests.last)["offset"], "1793660400000_100")
        XCTAssertEqual(queryItems(service.requests.last)["direction"], "next")
        assertContract(service)

        let none = FakeService()
        try refuse("/v2/alerts/9999", 404, "Alert does not exist", on: none)
        let missing = try await callTool(Opsgenie.adapter, "alert-log", #"{"alert":"9999"}"#, on: none, in: account)
        XCTAssertFalse(missing.isError, missing.text)
        XCTAssertEqual(missing.text, "Opsgenie has no alert #9999.")
        XCTAssertEqual(none.requests.count, 1, "no log asked for without an alert")
        assertContract(none)
    }

    func testIncidentsOfAPriorityOrMoreUrgentInAPeriod() async throws {
        let service = FakeService()
        try answer("/v1/incidents", ["data": [[
            "id": "c1d2e3f4-0000-4000-8000-000000000001", "tinyId": "42", "message": "Checkout outage", "status": "resolved", "priority": "P1",
            "createdAt": "2026-11-02T09:05:00.000Z", "updatedAt": "2026-11-02T12:00:00.000Z", "ownerTeam": "Payments", "tags": ["sev1"],
            "responders": [["type": "team", "id": "t1"], ["type": "user", "id": "u1"], ["type": "user", "id": "u2"]],
        ]], "paging": ["first": "https://api.opsgenie.com/v1/incidents?offset=0"]], on: service)
        let result = try await callTool(Opsgenie.adapter, "incidents", #"{"from":"2026-11-01","to":"2026-11-30","priority":"p2"}"#, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("1 incident shown, created 2026-11-01 to 2026-11-30 at P2 or more urgent."), result.text)
        XCTAssertTrue(result.text.contains("#42 [P1, resolved] Checkout outage — created 2026-11-02T09:05:00.000Z, last updated 2026-11-02T12:00:00.000Z; owner team Payments; responders: 1 team, 2 users"), result.text)
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["query"], november + " AND (priority: P1 OR priority: P2)")
        XCTAssertEqual(sent["sort"], "createdAt")
        XCTAssertEqual(sent["order"], "asc")
        XCTAssertEqual(sent["limit"], "100")
        assertContract(service)

        let plan = FakeService()
        try refuse("/v1/incidents", 402, "Your plan does not include this feature", on: plan)
        let refused = try await callTool(Opsgenie.adapter, "incidents", "{}", on: plan, in: account)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("Opsgenie refused incidents (it said: Your plan does not include this feature): Opsgenie's plan for this account does not include incidents"), refused.text)
        assertContract(plan)
    }

    func testOnCallNamesSchedulesWithNobodyOnCallAndEmptyRotations() async throws {
        let service = FakeService()
        try answer("/v2/schedules", ["expandable": ["rotation"], "data": [
            ["id": "s1", "name": "Primary", "timezone": "Europe/London", "enabled": true, "ownerTeam": ["id": "t1", "name": "Payments"],
             "rotations": [["id": "r1", "name": "Weekly", "type": "weekly", "length": 1, "startDate": "2026-01-05T09:00:00Z",
                            "participants": [["type": "user", "id": "u1"], ["type": "user", "id": "u2"]]]]],
            ["id": "s2", "name": "Weekend", "timezone": "UTC", "enabled": true,
             "rotations": [["id": "r2", "name": "Cover", "type": "daily", "length": 2, "startDate": "2026-01-03T00:00:00Z",
                            "endDate": "2026-12-31T00:00:00Z", "participants": [], "timeRestriction": ["type": "weekday-and-time-of-day"]]]],
        ]], on: service)
        try answer("/v2/schedules/on-calls", ["data": [
            ["_parent": ["id": "s1", "name": "Primary", "enabled": true], "onCallRecipients": ["ana@kestrel.example"]],
            ["_parent": ["id": "s2", "name": "Weekend", "enabled": true], "onCallRecipients": []],
        ]], on: service)
        try answer("/v2/escalations", ["data": [
            ["id": "e1", "name": "Payments escalation", "ownerTeam": ["id": "t1", "name": "Payments"], "rules": [
                ["condition": "if-not-acked", "notifyType": "default", "delay": ["timeAmount": 0, "timeUnit": "minutes"], "recipient": ["type": "schedule", "id": "s1"]],
                ["condition": "if-not-acked", "notifyType": "all", "delay": ["timeAmount": 10], "recipient": ["type": "team", "id": "t1"]],
            ], "repeat": ["waitInterval": 0, "count": 0, "resetRecipientStates": false, "closeAlertAfterAll": false]],
        ]], on: service)
        let result = try await callTool(Opsgenie.adapter, "on-call", "{}", on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 schedules, 1 escalation policy.\nNobody on call now: Weekend."), result.text)
        XCTAssertTrue(result.text.contains("Primary [enabled, Europe/London], team Payments; on call now: ana@kestrel.example\n  rotation Weekly: weekly × 1, 2 participants, from 2026-01-05T09:00:00Z"), result.text)
        XCTAssertTrue(result.text.contains("  rotation Cover: daily × 2, 0 participants, from 2026-01-03T00:00:00Z to 2026-12-31T00:00:00Z"), result.text)
        XCTAssertTrue(result.text.contains("Rotations with no one in them: Weekend › Cover."), result.text)
        XCTAssertTrue(result.text.contains("Escalation Payments escalation, team Payments: if-not-acked after 0 minutes, notify schedule Primary (default); if-not-acked after 10 minutes, notify team t1 (all);"), result.text)
        XCTAssertEqual(result.structured?["uncovered"] as? [String], ["Weekend"])
        XCTAssertEqual(queryItems(service.requests[0])["expand"], "rotation")
        XCTAssertEqual(queryItems(service.requests[1])["flat"], "true")
        assertContract(service)
    }

    func testUsersByRoleWithOwnersAndAdminsNamed() async throws {
        let service = FakeService()
        try answer("/v2/users", ["totalCount": 3, "data": [
            ["id": "u1", "username": "ana@kestrel.example", "fullName": "Ana Silva", "role": ["id": "Owner", "name": "Owner"],
             "blocked": false, "verified": true, "createdAt": "2024-01-10T10:00:00.000Z"],
            ["id": "u2", "username": "ben@kestrel.example", "fullName": "Ben Ode", "role": ["id": "Admin", "name": "Admin"],
             "blocked": true, "verified": true, "createdAt": "2025-03-01T10:00:00.000Z"],
            ["id": "u3", "username": "cleo@kestrel.example", "fullName": "Cleo Park", "role": ["id": "User", "name": "User"],
             "blocked": false, "verified": false, "createdAt": "2026-10-01T10:00:00.000Z", "timeZone": "Europe/London"],
        ], "paging": ["first": "https://api.opsgenie.com/v2/users?offset=0&limit=100"]], on: service)
        let result = try await callTool(Opsgenie.adapter, "users", "{}", on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 users (1 Admin, 1 Owner, 1 User shown).\nOwners and admins: ana@kestrel.example, ben@kestrel.example."), result.text)
        XCTAssertTrue(result.text.contains("ben@kestrel.example (Ben Ode): Admin, added 2025-03-01T10:00:00.000Z; blocked"), result.text)
        XCTAssertTrue(result.text.contains("cleo@kestrel.example (Cleo Park): User, added 2026-10-01T10:00:00.000Z; not verified"), result.text)
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "100")

        try answer("/v2/users", ["totalCount": 40, "data": [["id": "u1", "username": "ana@kestrel.example", "role": ["id": "Owner", "name": "Owner"]]]], on: service)
        let partial = try await callTool(Opsgenie.adapter, "users", #"{"limit":1}"#, on: service, in: account)
        XCTAssertTrue(partial.text.contains("\nOwners and admins shown: ana@kestrel.example."), partial.text)
        assertContract(service)

        let refused = FakeService()
        try refuse("/v2/users", 403, "You are not authorized to perform this action", on: refused)
        let forbidden = try await callTool(Opsgenie.adapter, "users", "{}", on: refused, in: account)
        XCTAssertTrue(forbidden.isError)
        XCTAssertTrue(forbidden.text.contains("Opsgenie refused users (it said: You are not authorized to perform this action): the key may not read Opsgenie's configuration"), forbidden.text)
        assertContract(refused)
    }

    func testTeamsWithTheirMembersAndThoseWithoutAnAdmin() async throws {
        let service = FakeService()
        try answer("/v2/teams", ["expandable": ["member"], "data": [
            ["id": "t1", "name": "Payments", "description": "Payments platform"], ["id": "t2", "name": "Data"],
        ]], on: service)
        try answer("/v2/teams/t1", ["data": ["id": "t1", "name": "Payments", "members": [
            ["user": ["id": "u1", "username": "ana@kestrel.example"], "role": "admin"], ["user": ["id": "u3", "username": "cleo@kestrel.example"], "role": "user"],
        ]]], on: service)
        try answer("/v2/teams/t2", ["data": ["id": "t2", "name": "Data", "members": [["user": ["id": "u3", "username": "cleo@kestrel.example"], "role": "user"]]]], on: service)
        let result = try await callTool(Opsgenie.adapter, "teams", "{}", on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 teams.\nNo team admin: Data."), result.text)
        XCTAssertTrue(result.text.contains("Payments: ana@kestrel.example (admin), cleo@kestrel.example (user)"), result.text)
        XCTAssertEqual(service.requests.count, 3)

        let paged = try await callTool(Opsgenie.adapter, "teams", #"{"limit":1,"offset":1}"#, on: service, in: account)
        XCTAssertTrue(paged.text.contains("Data: cleo@kestrel.example (user)"), paged.text)
        XCTAssertFalse(paged.text.contains("Payments:"), paged.text)
        XCTAssertEqual(service.requests.last?.url?.path, "/v2/teams/t2")
        assertContract(service)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input) in [("alerts", #"{"from":"2026-13-01"}"#), ("alerts", #"{"from":"2026-12-01","to":"2026-11-01"}"#),
                              ("alerts", #"{"from":"2024-01-01","to":"2026-01-01"}"#), ("alerts", #"{"limit":500}"#), ("alerts", #"{"offset":-1}"#),
                              ("alert-log", #"{"alert":""}"#), ("alert-log", #"{"alert":"1791/../x"}"#), ("alert-log", #"{"alert":"1791","after":"a b"}"#),
                              ("incidents", #"{"priority":"P0"}"#), ("incidents", #"{"to":"yesterday"}"#),
                              ("users", #"{"limit":0}"#), ("teams", #"{"limit":51}"#)] {
            let result = try await callTool(Opsgenie.adapter, tool, input, on: service, in: account)
            XCTAssertTrue(result.isError, "\(tool) \(input): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    private func readable(on service: FakeService) throws {
        try answer("/v2/alerts", ["data": [acknowledged]], on: service)
        try answer("/v1/incidents", ["data": []], on: service)
        try answer("/v2/users", ["data": [], "totalCount": 12], on: service)
        try answer("/v2/teams", ["data": [["id": "t1", "name": "Payments"]], "expandable": []], on: service)
        try answer("/v2/schedules", ["data": [["id": "s1", "name": "Primary"], ["id": "s2", "name": "Weekend"]], "expandable": ["rotation"]], on: service)
        try answer("/v2/escalations", ["data": [["id": "e1", "name": "Payments escalation"]]], on: service)
        try answer("/v2/account", ["data": ["name": "kestrel", "userCount": 12, "plan": ["name": "Enterprise", "maxUserCount": 50, "isYearly": true]]], on: service)
    }

    func testCheckAccessTriesEachReadAndNamesTheAccount() async throws {
        let service = FakeService()
        try readable(on: service)
        let access = try await callTool(Opsgenie.adapter, "check-access", "{}", on: service, in: account)
        XCTAssertFalse(access.isError, access.text)
        for line in ["· Region api.opsgenie.com.", "✓ Alerts: readable", "✓ Incidents: readable", "✓ Users: Opsgenie counts 12", "✓ Teams: 1 found",
                     "✓ Schedules: 2 found", "✓ Escalation policies: 1 found", "· Account kestrel, on the Enterprise plan, with 12 users.",
                     "check that this key has only Read and Configuration Access", "· Atlassian ends Opsgenie on 15 December 2027"] {
            XCTAssertTrue(access.text.contains(line), "\(line)\n\(access.text)")
        }
        XCTAssertFalse(access.text.contains("✗"), access.text)
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "1")
        assertContract(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedKeyMissingConfigurationAccessOrAPlanWithoutIncidents() async throws {
        let service = FakeService()
        try refuse("/v2/alerts", 401, "Could not authenticate", on: service)
        let wrong = try await callTool(Opsgenie.adapter, "check-access", "{}", on: service, in: account)
        XCTAssertTrue(wrong.text.contains("✗ Alerts: Opsgenie did not accept the key"), wrong.text)
        XCTAssertTrue(wrong.text.contains("(it said: Could not authenticate)"), wrong.text)
        XCTAssertEqual(service.requests.count, 1, "a refused key is tried once")
        assertContract(service)

        let limited = FakeService()
        try readable(on: limited)
        try refuse("/v1/incidents", 402, "Your plan does not include this feature", on: limited)
        for path in ["/v2/users", "/v2/teams", "/v2/schedules", "/v2/escalations", "/v2/account"] {
            try refuse(path, 403, "You are not authorized to perform this action", on: limited)
        }
        let missing = try await callTool(Opsgenie.adapter, "check-access", "{}", on: limited, in: account)
        XCTAssertTrue(missing.text.contains("✓ Alerts: readable"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Incidents: Opsgenie's plan for this account does not include incidents"), missing.text)
        for title in ["Users", "Teams", "Schedules", "Escalation policies"] {
            XCTAssertTrue(missing.text.contains("✗ \(title): the key may not read Opsgenie's configuration (users, teams, schedules and escalation policies): make a key with Configuration Access"), "\(title)\n\(missing.text)")
        }
        XCTAssertFalse(missing.text.contains("· Account"), "an account it may not read is left unsaid")
        assertContract(limited)
    }

    func testTheContractRefusesWhatOpsgenieDoesNotTake() async throws {
        let service = FakeService()
        try answer("/v2/alerts/count", ["data": ["count": 0]], on: service)
        try answer("/v2/alerts", ["data": []], on: service)
        _ = try await callTool(Opsgenie.adapter, "alerts", "{}", on: service, in: account)
        let sent = try XCTUnwrap(service.requests.last)
        func changed(_ path: String? = nil, _ edit: (inout [URLQueryItem]) -> Void) -> URLRequest {
            var request = sent, components = URLComponents(url: sent.url!, resolvingAgainstBaseURL: false)!
            if let path { components.path = path }
            var items = components.queryItems ?? []
            edit(&items)
            components.queryItems = items
            request.url = components.url
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(sent))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed { $0 = $0.map { $0.name == "sort" ? URLQueryItem(name: "sortField", value: $0.value) : $0 } }), "a wrong parameter name")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed { $0 = $0.map { $0.name == "sort" ? URLQueryItem(name: $0.name, value: "priority") : $0 } }), "a sort Opsgenie does not take")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed { $0 = $0.map { $0.name == "limit" ? URLQueryItem(name: $0.name, value: "500") : $0 } }), "above Opsgenie's limit")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed("/v2/alert") { _ in }), "a path Opsgenie does not have")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed("/v1/incidents") { $0.removeAll { $0.name == "query" } }), "incidents need a query")
        var write = sent
        write.httpMethod = "POST"
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(write), "no writes")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v2/alerts", ["requestId": "r", "took": 0, "data": [["id": "a", "description": "only the alert read alone has one"]]]), "a field the list does not document")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v2/alerts", ["data": []]), "the envelope's requestId and took are required")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v2/users", ["requestId": "r", "took": 0, "data": [["username": "a", "lastLogin": "x"]]]), "a user field Opsgenie does not document")
    }
}
