// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own OpenAPI document of the PagerDuty reads, written from PagerDuty's REST
/// API reference, and every answer the stand-in gives for a success is built through it, so a parameter PagerDuty does
/// not take, or a field the adapter reads that the reference does not describe, fails here.
final class PagerDutyTests: XCTestCase {
    private let account = try! PagerDuty.preset.makeConnection(name: "PagerDuty", values: ["region": "api.pagerduty.com"])
    private let contract = try! ProviderContract("pagerduty")

    private func ref(_ id: String, _ type: String, _ summary: String) -> [String: Any] { ["id": id, "type": type, "summary": summary] }

    private func answer(_ path: String, _ payload: [String: Any], on service: FakeService) throws {
        service.answers[path] = (200, try contract.openAPIResponse("GET", path, payload))
    }

    private func refuse(_ path: String, _ status: Int, _ message: String, on service: FakeService) throws {
        service.answers[path] = (status, try contract.openAPIResponse("GET", path, status: status, ["error": ["message": message, "code": 2_006]]))
    }

    /// Every request sent so far is a GET the document has, with parameters it takes, asking for version 2.
    private func assertContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.pagerduty+json;version=2", file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url!.absoluteString, file: file, line: line)
        }
    }

    private func incident(_ id: String, _ number: Int, _ title: String, status: String, urgency: String, created: String,
                          resolved: String? = nil, by: String? = nil, priority: String? = nil) -> [String: Any] {
        var incident: [String: Any] = [
            "id": id, "type": "incident", "incident_number": number, "title": title, "status": status, "urgency": urgency, "created_at": created,
            "resolved_at": resolved ?? NSNull(), "html_url": "https://kestrel.pagerduty.com/incidents/\(id)",
            "service": ref("PSVC001", "service_reference", "Payments API"), "escalation_policy": ref("PEP0001", "escalation_policy_reference", "Payments on-call"),
            "priority": priority.map { ["id": "PPRI001", "type": "priority", "summary": $0, "name": $0] as Any } ?? NSNull(),
        ]
        if let by { incident["last_status_change_by"] = ref("PUSR002", "user_reference", by) }
        return incident
    }

    private var payments: [String: Any] {
        incident("PINC001", 1041, "Payments API down", status: "resolved", urgency: "high", created: "2026-11-02T09:00:00Z",
                 resolved: "2026-11-02T13:00:00Z", by: "Ana Silva", priority: "P1")
    }

    private func entry(_ type: String, _ at: String, _ summary: String, by agent: [String: Any], channel: String? = nil, note: String? = nil) -> [String: Any] {
        var entry: [String: Any] = ["id": UUID().uuidString, "type": type, "created_at": at, "summary": summary, "agent": agent,
                                    "incident": ref("PINC001", "incident_reference", "Payments API down")]
        if let channel { entry["channel"] = ["type": channel] }
        if let note { entry["note"] = note }
        return entry
    }

    private var ana: [String: Any] { ref("PUSR002", "user_reference", "Ana Silva") }
    private var paymentsService: [String: Any] { ref("PSVC001", "service_reference", "Payments API") }

    private var policies: [[String: Any]] {
        [["id": "PEP0002", "type": "escalation_policy", "name": "Batch on-call", "num_loops": 0, "escalation_rules": [
            ["id": "R3", "escalation_delay_in_minutes": 30, "targets": [ref("PUSR003", "user_reference", "Cleo Park")]]]],
         ["id": "PEP0001", "type": "escalation_policy", "name": "Payments on-call", "num_loops": 2, "escalation_rules": [
            ["id": "R1", "escalation_delay_in_minutes": 30, "targets": [ref("PSCH001", "schedule_reference", "Payments primary")]],
            ["id": "R2", "escalation_delay_in_minutes": 15, "targets": [ref("PUSR004", "user_reference", "Ben Ode")]]]]]
    }

    func testThePresetSendsTheKeyAfterTokenTokenToTheChosenRegion() throws {
        XCTAssertEqual(account.endpoint.absoluteString, "https://api.pagerduty.com")
        XCTAssertEqual(account.tokenHeader, "Authorization")
        XCTAssertEqual(account.tokenScheme, "Token token=", "PagerDuty takes the key only as Token token=<key>")
        XCTAssertEqual(account.adapter, "pagerduty")
        let eu = try PagerDuty.preset.makeConnection(name: "PagerDuty", values: ["region": "api.eu.pagerduty.com"])
        XCTAssertEqual(eu.endpoint.absoluteString, "https://api.eu.pagerduty.com")
        XCTAssertThrowsError(try PagerDuty.preset.makeConnection(name: "PagerDuty", values: ["region": "api.example.com"]))
        XCTAssertTrue(PagerDuty.setup.contains { $0.contains("`https://kestrel.pagerduty.com/api_keys`") }, "the step links the API Access Keys page")
        XCTAssertTrue(PagerDuty.setup.contains { $0.contains("**Read-only API Key**") })
    }

    func testIncidentsInAPeriodWithTheirResolutionAndTheMedian() async throws {
        let service = FakeService()
        try answer("/incidents", ["incidents": [payments, incident("PINC002", 1042, "Disk filling on db-2", status: "triggered", urgency: "low",
                                                                      created: "2026-11-05T10:00:00Z")],
                                  "limit": 100, "offset": 0, "more": false, "total": NSNull()], on: service)
        let result = try await callTool(PagerDuty.adapter, "incidents", #"{"since":"2026-09-01","until":"2026-11-30"}"#, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 incidents created 2026-09-01 to 2026-11-30. 1 high urgency. 1 resolved, median 4 h to resolve."), result.text)
        XCTAssertTrue(result.text.contains("#1041 [high, resolved, P1] Payments API down — Payments API, created 2026-11-02T09:00:00Z, resolved 2026-11-02T13:00:00Z by Ana Silva (4 h)"), result.text)
        XCTAssertTrue(result.text.contains("#1042 [low, triggered] Disk filling on db-2 — Payments API, created 2026-11-05T10:00:00Z\n") || result.text.hasSuffix("created 2026-11-05T10:00:00Z"), result.text)
        XCTAssertEqual(result.structured?["medianHoursToResolve"] as? Double, 4)
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["since"], "2026-09-01T00:00:00Z")
        XCTAssertEqual(sent["until"], "2026-12-01T00:00:00Z")
        XCTAssertEqual(sent["sort_by"], "created_at:asc")
        XCTAssertEqual(sent["time_zone"], "Etc/UTC")
        XCTAssertEqual(sent["limit"], "100")
        XCTAssertEqual(sent["offset"], "0")
        assertContract(service)

        let filtered = FakeService()
        try answer("/incidents", ["incidents": [payments], "limit": 1, "offset": 5, "more": true], on: filtered)
        let next = try await callTool(PagerDuty.adapter, "incidents", #"{"since":"2026-11-01","until":"2026-11-30","urgency":"high","status":"resolved","service":"psvc001","limit":1,"offset":5}"#,
                                      on: filtered, in: account)
        XCTAssertFalse(next.isError, next.text)
        XCTAssertTrue(next.text.hasPrefix("1 incident created 2026-11-01 to 2026-11-30, urgency high, status resolved, service PSVC001 from 6 on; more match: pass offset 6 to go on, or ask for everything."), next.text)
        XCTAssertEqual(next.structured?["nextOffset"] as? Int, 6)
        let paged = queryItems(filtered.requests.first)
        XCTAssertEqual(paged["urgencies[]"], "high")
        XCTAssertEqual(paged["statuses[]"], "resolved")
        XCTAssertEqual(paged["service_ids[]"], "PSVC001")
        XCTAssertEqual(paged["limit"], "1")
        XCTAssertEqual(paged["offset"], "5")
        XCTAssertEqual(filtered.requests.count, 1, "the limit is reached, so no second page")
        assertContract(filtered)
    }

    func testResponseTimesFlagAnIncidentResolvedWithoutAcknowledgement() async throws {
        let service = FakeService()
        let flapping = incident("PINC003", 1043, "Health check flapping", status: "resolved", urgency: "low", created: "2026-11-06T08:00:00Z",
                                resolved: "2026-11-06T08:30:00Z", by: "Payments API")
        try answer("/incidents", ["incidents": [payments, flapping], "more": false], on: service)
        // Newest first, as PagerDuty may give them.
        try answer("/incidents/PINC001/log_entries", ["log_entries": [
            entry("resolve_log_entry", "2026-11-02T13:00:00Z", "Resolved by Ana Silva.", by: ana, channel: "website"),
            entry("acknowledge_log_entry", "2026-11-02T09:04:00Z", "Acknowledged by Ana Silva.", by: ana, channel: "website"),
            entry("trigger_log_entry", "2026-11-02T09:00:00Z", "Triggered through the API.", by: paymentsService, channel: "api"),
        ], "more": false], on: service)
        try answer("/incidents/PINC003/log_entries", ["log_entries": [
            entry("trigger_log_entry", "2026-11-06T08:00:00Z", "Triggered through the API.", by: paymentsService, channel: "api"),
            entry("resolve_log_entry", "2026-11-06T08:30:00Z", "Resolved through the API.", by: paymentsService, channel: "auto"),
        ], "more": false], on: service)
        let result = try await callTool(PagerDuty.adapter, "response-times", #"{"since":"2026-11-01","until":"2026-11-30"}"#, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 incidents created 2026-11-01 to 2026-11-30. 1 acknowledged, median 4 min to acknowledge. 2 resolved, median 2.3 h to resolve."), result.text)
        XCTAssertTrue(result.text.contains("Resolved without being acknowledged: #1043; of these, resolved by their service or a timeout rather than a person: #1043."), result.text)
        XCTAssertTrue(result.text.contains("#1041 [high] Payments API down: acknowledged 2026-11-02T09:04:00Z by Ana Silva (4 min); resolved 2026-11-02T13:00:00Z by Ana Silva (4 h)"), result.text)
        XCTAssertTrue(result.text.contains("#1043 [low] Health check flapping: never acknowledged; resolved 2026-11-06T08:30:00Z by Payments API (30 min)"), result.text)
        XCTAssertEqual(result.structured?["resolvedWithoutAcknowledgement"] as? [String], ["#1043"])
        XCTAssertEqual(result.structured?["medianMinutesToAcknowledge"] as? Double, 4)
        let overview = queryItems(service.requests.first { $0.url!.path == "/incidents/PINC001/log_entries" })
        XCTAssertEqual(overview["is_overview"], "true")
        XCTAssertEqual(overview["limit"], "100")
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "50")
        assertContract(service)
    }

    func testAnIncidentsTimelineByNumberWithItsNotes() async throws {
        let service = FakeService()
        try answer("/incidents/1041", ["incident": payments], on: service)
        try answer("/incidents/PINC001/log_entries", ["log_entries": [
            entry("trigger_log_entry", "2026-11-02T09:00:00Z", "Triggered through the API.", by: paymentsService, channel: "api"),
            entry("notify_log_entry", "2026-11-02T09:00:05Z", "Notified Ana Silva by SMS.", by: paymentsService),
            entry("notify_log_entry", "2026-11-02T09:00:06Z", "Notified Ana Silva by push notification.", by: paymentsService),
            entry("acknowledge_log_entry", "2026-11-02T09:04:00Z", "Acknowledged by Ana Silva.", by: ana, channel: "website"),
            entry("annotate_log_entry", "2026-11-02T10:00:00Z", "Note added.", by: ana, channel: "note", note: "Rolled back deploy 512"),
            entry("resolve_log_entry", "2026-11-02T13:00:00Z", "Resolved by Ana Silva.", by: ana, channel: "website"),
        ], "more": false], on: service)
        try answer("/incidents/PINC001/notes", ["notes": [
            ["id": "PNOTE01", "user": ana, "content": "Root cause: expired certificate on the payments gateway.", "created_at": "2026-11-02T12:00:00Z"],
        ]], on: service)
        let result = try await callTool(PagerDuty.adapter, "incident-timeline", ##"{"incident":"#1041"}"##, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("#1041 [high, resolved, P1] Payments API down"), result.text)
        XCTAssertTrue(result.text.contains("Timeline, 6 entries, 2 of them notifications, not shown:"), result.text)
        XCTAssertTrue(result.text.contains("  2026-11-02T09:04:00Z Acknowledged by Ana Silva. (via website)"), result.text)
        XCTAssertTrue(result.text.contains("  2026-11-02T10:00:00Z Note added. (via note): Rolled back deploy 512"), result.text)
        XCTAssertFalse(result.text.contains("Notified"), result.text)
        XCTAssertTrue(result.text.contains("Notes: 1\n  2026-11-02T12:00:00Z Ana Silva: Root cause: expired certificate on the payments gateway."), result.text)
        XCTAssertEqual((result.structured?["timeline"] as? [Any])?.count, 6)
        XCTAssertEqual(service.requests.map(\.url!.path), ["/incidents/1041", "/incidents/PINC001/log_entries", "/incidents/PINC001/notes"])
        assertContract(service)

        let missing = FakeService()
        try refuse("/incidents/9999", 404, "Not Found", on: missing)
        let none = try await callTool(PagerDuty.adapter, "incident-timeline", #"{"incident":"9999"}"#, on: missing, in: account)
        XCTAssertTrue(none.isError)
        XCTAssertTrue(none.text.contains("HTTP 404"), none.text)
    }

    func testServicesWithTheirEscalationPoliciesFlagASingleLevel() async throws {
        let service = FakeService()
        try answer("/services", ["services": [
            ["id": "PSVC001", "type": "service", "name": "Payments API", "status": "active", "escalation_policy": ref("PEP0001", "escalation_policy_reference", "Payments on-call"),
             "teams": [ref("PTEAM01", "team_reference", "Payments")], "last_incident_timestamp": "2026-11-06T08:00:00Z"],
            ["id": "PSVC002", "type": "service", "name": "Legacy batch", "status": "disabled", "escalation_policy": ref("PEP0002", "escalation_policy_reference", "Batch on-call"),
             "teams": [], "last_incident_timestamp": NSNull()],
        ], "more": false], on: service)
        try answer("/escalation_policies", ["escalation_policies": policies, "more": false], on: service)
        let result = try await callTool(PagerDuty.adapter, "services", "{}", on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 services, on 2 escalation policies. Disabled: Legacy batch. Escalation policies with one level only, so an unacknowledged incident reaches no one else: Batch on-call."), result.text)
        XCTAssertTrue(result.text.contains("Payments API [active] (Payments) → Payments on-call: L1 Payments primary (30 min); L2 Ben Ode (15 min); repeats 2 times"), result.text)
        XCTAssertTrue(result.text.contains("Legacy batch [disabled] → Batch on-call: L1 Cleo Park (30 min)"), result.text)
        XCTAssertEqual(result.structured?["singleLevelPolicies"] as? [String], ["Batch on-call"])
        XCTAssertEqual(queryItems(service.requests.first)["sort_by"], "name")
        XCTAssertNil(queryItems(service.requests.first)["query"])
        assertContract(service)
    }

    func testOnCallAtATimeFlagsAPolicyWithNobodyAtTheFirstLevel() async throws {
        let service = FakeService()
        try answer("/oncalls", ["oncalls": [
            ["escalation_policy": ref("PEP0001", "escalation_policy_reference", "Payments on-call"), "user": ana,
             "schedule": ref("PSCH001", "schedule_reference", "Payments primary"), "escalation_level": 1,
             "start": "2026-12-07T09:00:00Z", "end": "2026-12-09T09:00:00Z"],
            ["escalation_policy": ref("PEP0001", "escalation_policy_reference", "Payments on-call"), "user": ref("PUSR004", "user_reference", "Ben Ode"),
             "schedule": NSNull(), "escalation_level": 2, "start": NSNull(), "end": NSNull()],
        ], "more": false], on: service)
        try answer("/escalation_policies", ["escalation_policies": policies, "more": false], on: service)
        let result = try await callTool(PagerDuty.adapter, "on-call", #"{"at":"2026-12-08T02:00:00Z"}"#, on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("On call 2026-12-08T02:00:00Z: 1 escalation policy of 2. Nobody on call at the first level of: Batch on-call."), result.text)
        XCTAssertTrue(result.text.contains("Payments on-call: L1 Ana Silva (Payments primary, until 2026-12-09T09:00:00Z); L2 Ben Ode (directly, permanently)"), result.text)
        XCTAssertEqual(result.structured?["nobodyAtFirstLevel"] as? [String], ["Batch on-call"])
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["since"], "2026-12-08T02:00:00Z")
        XCTAssertEqual(sent["until"], "2026-12-08T02:00:00Z")
        assertContract(service)

        let now = FakeService()
        try answer("/oncalls", ["oncalls": [], "more": false], on: now)
        try answer("/escalation_policies", ["escalation_policies": [], "more": false], on: now)
        let current = try await callTool(PagerDuty.adapter, "on-call", "{}", on: now, in: account)
        XCTAssertTrue(current.text.hasPrefix("On call now: 0 escalation policies of 0."), current.text)
        XCTAssertNil(queryItems(now.requests.first)["since"], "PagerDuty answers for now when no time is given")
        assertContract(now)
    }

    func testUsersWithTheirRolesNameTheAdministrators() async throws {
        let service = FakeService()
        func user(_ id: String, _ name: String, _ role: String, title: String? = nil, invited: Bool = false, teams: [[String: Any]] = []) -> [String: Any] {
            ["id": id, "type": "user", "name": name, "email": "\(name.split(separator: " ")[0].lowercased())@kestrel.example", "role": role,
             "job_title": title ?? NSNull(), "invitation_sent": invited, "teams": teams]
        }
        try answer("/users", ["users": [
            user("PUSR001", "Dora Lee", "owner"), user("PUSR002", "Ana Silva", "admin"),
            user("PUSR004", "Ben Ode", "user", title: "SRE", teams: [ref("PTEAM01", "team_reference", "Payments")]),
            user("PUSR003", "Cleo Park", "limited_user", invited: true), user("PUSR005", "Eve Moss", "observer"),
        ], "more": false], on: service)
        let result = try await callTool(PagerDuty.adapter, "users", "{}", on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("5 users: 1 Account Owner, 1 Global Admin, 1 Manager, 1 Observer, 1 Responder. Account Owner and Global Admins: Dora Lee <dora@kestrel.example>, Ana Silva <ana@kestrel.example>. Invitations not yet accepted: Cleo Park <cleo@kestrel.example>."), result.text)
        XCTAssertTrue(result.text.contains("\nBen Ode <ben@kestrel.example> — Manager, SRE, teams Payments"), result.text)
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "100")

        let admins = try await callTool(PagerDuty.adapter, "users", #"{"role":"admin"}"#, on: service, in: account)
        XCTAssertTrue(admins.text.contains("\n1 user with the Global Admin role:\nAna Silva <ana@kestrel.example> — Global Admin"), admins.text)
        XCTAssertEqual((admins.structured?["users"] as? [Any])?.count, 1)
        assertContract(service)
    }

    func testCheckAccessTriesEachReadAndSaysWhoseKeyItIs() async throws {
        let service = FakeService()
        try answer("/incidents", ["incidents": [payments], "more": true], on: service)
        try answer("/incidents/PINC001/log_entries", ["log_entries": [], "more": false], on: service)
        try answer("/services", ["services": [], "more": false], on: service)
        try answer("/escalation_policies", ["escalation_policies": policies, "more": false], on: service)
        try answer("/oncalls", ["oncalls": [], "more": false], on: service)
        try answer("/users", ["users": [["id": "PUSR002", "type": "user", "name": "Ana Silva", "email": "ana@kestrel.example"]], "more": false], on: service)
        try refuse("/users/me", 400, "Requires a user token", on: service)
        let result = try await callTool(PagerDuty.adapter, "check-access", "{}", on: service, in: account)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("· PagerDuty's US service region, at https://api.pagerduty.com."), result.text)
        XCTAssertTrue(result.text.contains("✓ Incidents: it finds incidents, such as #1041"), result.text)
        XCTAssertTrue(result.text.contains("✓ Incident timelines\n"), result.text)
        XCTAssertTrue(result.text.contains("✓ Services: it works, but finds none"), result.text)
        XCTAssertTrue(result.text.contains("✓ Escalation policies\n"), result.text)
        XCTAssertTrue(result.text.contains("✓ Users\n"), result.text)
        XCTAssertTrue(result.text.contains("The key is a general access key of the account. PagerDuty does not say whether it is read-only"), result.text)
        XCTAssertFalse(result.text.contains("✗"), result.text)
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "1")
        assertContract(service)

        try answer("/users/me", ["user": ["id": "PUSR002", "type": "user", "name": "Ana Silva", "email": "ana@kestrel.example", "role": "admin"]], on: service)
        let token = try await callTool(PagerDuty.adapter, "check-access", "{}", on: service, in: account)
        XCTAssertTrue(token.text.contains("The key is the user token of Ana Silva <ana@kestrel.example>, with the Global Admin base role."), token.text)
        XCTAssertTrue(token.text.contains("A user's token cannot be made read-only"), token.text)
        assertContract(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedKeyOrAMissingPermission() async throws {
        let service = FakeService()
        try refuse("/incidents", 401, "Invalid Credentials", on: service)
        let wrong = try await callTool(PagerDuty.adapter, "check-access", "{}", on: service, in: account)
        XCTAssertTrue(wrong.text.contains("✗ Incidents: PagerDuty did not accept the key"), wrong.text)
        XCTAssertTrue(wrong.text.contains("(it said: Invalid Credentials)"), wrong.text)
        XCTAssertEqual(service.requests.count, 1, "nothing else is tried with a refused key")

        let limited = FakeService()
        try answer("/incidents", ["incidents": [], "more": false], on: limited)
        try answer("/services", ["services": [], "more": false], on: limited)
        try answer("/escalation_policies", ["escalation_policies": [], "more": false], on: limited)
        try answer("/oncalls", ["oncalls": [], "more": false], on: limited)
        try refuse("/users", 403, "Access Denied", on: limited)
        try refuse("/users/me", 400, "Requires a user token", on: limited)
        let partial = try await callTool(PagerDuty.adapter, "check-access", "{}", on: limited, in: account)
        XCTAssertTrue(partial.text.contains("✓ Incidents: it works, but finds no incident created in the last 30 days"), partial.text)
        XCTAssertTrue(partial.text.contains("✗ Users: the key may not read this: a user's token reads only what that user may."), partial.text)
        XCTAssertFalse(partial.text.contains("Incident timelines"), "no incident, so no timeline to try")
        assertContract(limited)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        let cases: [(String, String, String)] = [
            ("incidents", #"{"since":"01/09/2026"}"#, "Give days as YYYY-MM-DD, such as 2026-01-31."),
            ("incidents", #"{"since":"2026-01-01","until":"2026-11-30"}"#, "Give a period of at most 180 days: PagerDuty searches incidents six months at a time."),
            ("incidents", #"{"since":"2026-11-30","until":"2026-11-01"}"#, "since must not be after until."),
            ("incidents", #"{"limit":0}"#, "Ask for between 1 and 500 incidents."),
            ("incidents", #"{"offset":9500}"#, "Give an offset between 0 and 9000."),
            ("incidents", #"{"urgency":"urgent"}"#, "urgency is one of high, low."),
            ("incidents", #"{"service":"P/1"}"#, "Give the service by its PagerDuty ID, such as PXPGF42."),
            ("response-times", #"{"limit":101}"#, "Ask for between 1 and 100 incidents."),
            ("incident-timeline", #"{"incident":"../x"}"#, "Give the incident by its PagerDuty ID, such as PXPGF42."),
            ("incident-timeline", "{}", "incident is required."),
            ("on-call", #"{"at":"yesterday"}"#, "Give times in ISO 8601, such as 2026-11-13T00:00:00Z."),
            ("users", #"{"role":"superuser"}"#, "role is one of admin, limited_user, observer, owner, read_only_limited_user, read_only_user, restricted_access, user."),
            ("services", #"{"limit":501}"#, "Ask for between 1 and 500 services."),
        ]
        for (tool, arguments, reason) in cases {
            let result = try await callTool(PagerDuty.adapter, tool, arguments, on: service, in: account)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
            XCTAssertEqual(result.text, reason, "\(tool) \(arguments)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testTheContractRefusesAWrongParameterPathOrField() throws {
        func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://api.pagerduty.com" + path)!) }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/incidents?statuses%5B%5D=resolved&limit=100&sort_by=created_at:asc")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/incidents?status%5B%5D=resolved")), "PagerDuty's filter is statuses[]")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/incidents?sort_by=opened_at")), "No such sort field")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/incidents?limit=500")), "Pages hold at most 100")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/incident/PINC001/log_entries")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/escalation_policies?include%5B%5D=targets")), "Pion's document takes no include")
        var write = request("/incidents")
        write.httpMethod = "POST"
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(write), "Only reads are in the document")
        var undocumented = payments
        undocumented["acknowledged_at"] = "2026-11-02T09:04:00Z"
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/incidents", ["incidents": [undocumented]]), "Incidents carry no acknowledged_at")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/incidents", ["incidents": [], "more": "no"]), "more is a boolean")
    }
}
