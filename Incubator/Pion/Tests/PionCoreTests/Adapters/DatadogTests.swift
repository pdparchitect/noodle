// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Datadog's own v1 and v2 API documents, trimmed to what Pion calls, and every
/// answer a test gives is checked against them first.
final class DatadogTests: XCTestCase {
    private let datadog = try! Datadog.preset.makeConnection(name: "Datadog", values: ["site": "datadoghq.eu"])
    private let contract = try! ProviderContract("datadog")

    /// An answer for `path` with `status`, checked against what Datadog documents for it.
    private func answer(_ path: String, status: Int = 200, _ payload: Any) throws -> (Int, String) {
        (status, try contract.openAPIResponse("GET", path, status: status, payload))
    }

    private func assertRequestsFitTheContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.url?.host, "api.datadoghq.eu", file: file, line: line)
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            do { try contract.validateOpenAPIRequest(request) } catch { XCTFail("\(request.url!): \(error)", file: file, line: line) }
        }
    }

    private func requests(_ service: FakeService, to path: String) -> [URLRequest] { service.requests.filter { $0.url?.path == path } }

    // MARK: Payloads, in Datadog's documented shapes

    private func monitor(_ id: Int, _ name: String, message: String, state: String = "OK", priority: Any = NSNull(),
                         downtimes: [[String: Any]] = []) -> [String: Any] {
        ["id": id, "name": name, "type": "log alert", "query": "logs(\"service:checkout status:error\").index(\"*\").rollup(\"count\").last(\"5m\") > 10",
         "message": message, "overall_state": state, "priority": priority, "tags": ["service:checkout"],
         "created": "2026-02-01T09:00:00.000000+00:00", "modified": "2026-03-01T09:00:00.000000+00:00",
         "creator": ["email": "grace@kestrel.example", "name": "Grace Hopper", "handle": "grace@kestrel.example"],
         "options": ["notify_no_data": true, "renotify_interval": 30] as [String: Any], "matching_downtimes": downtimes]
    }

    private func auditEvent(_ id: String, at time: String, by email: String, _ action: String, _ type: String, _ asset: String,
                            event: String = "Log Management") -> [String: Any] {
        ["id": id, "type": "audit", "attributes": [
            "timestamp": time, "service": "datadog", "message": "\(email) \(action) \(type) \(asset)", "tags": ["source:audit"],
            "attributes": ["evt": ["name": event], "usr": ["email": email, "id": "u-" + id], "asset": ["type": type, "name": asset],
                           "action": action, "http": ["method": "PATCH"]] as [String: Any],
        ] as [String: Any]]
    }

    private func incident(_ number: Int, _ title: String, severity: String, declared: String, resolved: String?,
                          commander: String?) -> [String: Any] {
        ["id": "00000000-0000-0000-0000-00000000000\(number)", "type": "incidents",
         "attributes": [
            "public_id": number, "title": title, "severity": severity, "state": resolved == nil ? "active" : "resolved",
            "created": declared, "declared": declared, "detected": declared, "customer_impacted": resolved != nil,
            "customer_impact_start": resolved == nil ? NSNull() : declared, "customer_impact_end": resolved ?? NSNull(),
            "resolved": resolved ?? NSNull(), "time_to_detect": 0, "time_to_repair": 7_200, "time_to_resolve": 9_000, "is_test": false,
         ] as [String: Any],
         "relationships": ["commander_user": ["data": commander.map { ["id": $0, "type": "users"] as Any } ?? NSNull()] as [String: Any]]]
    }

    /// A page of Datadog's incident search.
    private func found(_ incidents: [[String: Any]], included: [[String: Any]] = []) -> [String: Any] {
        ["data": ["type": "incidents_search_results",
                  "attributes": ["facets": [:] as [String: Any], "incidents": incidents.map { ["data": $0] }, "total": incidents.count] as [String: Any]] as [String: Any],
         "included": included]
    }

    private let searchEveryIncident = "state:(active OR stable OR resolved OR completed)"

    private func currentUser(serviceAccount: Bool = true, permissions: [String] = Datadog.permissions) -> [String: Any] {
        let references: [[String: Any]] = permissions.indices.map { ["id": "perm-\($0)", "type": "permissions"] }
        let role: [String: Any] = ["id": "role-1", "type": "roles", "attributes": ["name": "Pion Evidence"],
                                   "relationships": ["permissions": ["data": references]]]
        let granted: [[String: Any]] = permissions.enumerated().map { ["id": "perm-\($0.offset)", "type": "permissions", "attributes": ["name": $0.element]] }
        return ["data": [
            "id": "sa-1", "type": "users",
            "attributes": ["email": "pion@kestrel.example", "name": "Pion", "handle": "pion@kestrel.example",
                           "service_account": serviceAccount, "status": "Active", "disabled": false] as [String: Any],
            "relationships": ["roles": ["data": [["id": "role-1", "type": "roles"]]]],
         ] as [String: Any],
         "included": [role] + granted]
    }

    private let forbidden: [String: Any] = ["errors": ["Forbidden"]]

    // MARK: The connection

    func testTheConnectionReachesTheSitesAPIWithABearerToken() async throws {
        XCTAssertEqual(datadog.endpoint.absoluteString, "https://api.datadoghq.eu")
        XCTAssertEqual(datadog.tokenHeader, "Authorization")
        XCTAssertEqual(datadog.adapter, "datadog")
        guard case .connection(let configuration) = Datadog.preset.configuration else { return XCTFail() }
        XCTAssertEqual(configuration.tokenScheme, "Bearer")
        XCTAssertNil(configuration.composedToken, "A Service Access Token goes alone, without an API key")
        XCTAssertEqual(Datadog.permissions, ["monitors_read", "audit_logs_read", "logs_read_config", "logs_read_archives", "incident_read"])
        guard case .choice(let sites) = Datadog.site.kind else { return XCTFail() }
        for site in sites {
            let connection = try Datadog.preset.makeConnection(name: site.title, values: ["site": site.value])
            XCTAssertEqual(connection.endpoint.host, "api." + site.value)
        }
        XCTAssertThrowsError(try Datadog.preset.makeConnection(name: "Elsewhere", values: ["site": "example.com"]))
        let tools = try JSONSerialization.jsonObject(with: try await Datadog.adapter.tools(for: datadog)) as? [String: Any]
        let listed = (tools?["tools"] as? [[String: Any]]) ?? []
        XCTAssertEqual(listed.compactMap { $0["name"] as? String }.sorted(), ["audit-trail", "check-access", "incidents", "log-retention", "monitors"])
        XCTAssertTrue(listed.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true })
    }

    func testHandlesAreTheMentionsAMonitorsMessageNotifies() {
        XCTAssertEqual(Datadog.handles("{{#is_alert}}@pagerduty-Checkout{{/is_alert}} @slack-ops, @sre@kestrel.example. Mail ops@kestrel.example. @slack-ops"),
                       ["@pagerduty-Checkout", "@slack-ops", "@sre@kestrel.example"])
        XCTAssertEqual(Datadog.handles("Disk is full on {{host.name}}"), [])
        XCTAssertEqual(Datadog.handles(nil), [])
    }

    // MARK: Monitors

    func testMonitorsReadsEveryPageAndSaysWhomEachNotifies() async throws {
        let service = FakeService()
        let first = [
            monitor(1, "Checkout errors", message: "Checkout failing {{#is_alert}}@pagerduty-checkout{{/is_alert}} @slack-ops", state: "Alert", priority: 1),
            monitor(2, "Disk full", message: "Disk is full on {{host.name}}, tell ops@kestrel.example", state: "No Data"),
        ] + (3...100).map { monitor($0, "Latency \($0)", message: "@slack-ops") }
        let second = [
            monitor(101, "Nightly backup", message: "@sre@kestrel.example", downtimes: [["id": 77, "start": 1_767_225_600, "end": NSNull(), "scope": ["env:prod"]]]),
            monitor(102, "Queue depth", message: "@webhook-oncall"),
        ]
        service.sequences["/api/v1/monitor"] = [try answer("/api/v1/monitor", first), try answer("/api/v1/monitor", second)]
        let result = try await callTool(Datadog.adapter, "monitors", "{}", on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertEqual(queryItems(service.requests.first), ["page": "0", "page_size": "100", "with_downtimes": "true"])
        XCTAssertEqual(queryItems(service.requests.last)["page"], "1")
        XCTAssertTrue(result.text.hasPrefix("102 monitors: OK 100, Alert 1, No Data 1."), result.text)
        XCTAssertTrue(result.text.contains("Notify no one: Disk full (#2)."), result.text)
        XCTAssertTrue(result.text.contains("Muted by a downtime now: Nightly backup (#101)."), result.text)
        XCTAssertTrue(result.text.contains("#1 Checkout errors [log alert, Alert, P1] → @pagerduty-checkout, @slack-ops; alerts on missing data; renotifies every 30 min"), result.text)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)
        XCTAssertEqual(result.structured?["notifyNoOne"] as? Int, 1)
        let monitors = try XCTUnwrap(result.structured?["monitors"] as? [[String: Any]])
        XCTAssertEqual(monitors.count, 102)
        XCTAssertEqual(monitors[100]["notifies"] as? [String], ["@sre@kestrel.example"])
        XCTAssertEqual(monitors[100]["mutedByDowntimes"] as? [Int], [77])
        XCTAssertEqual(monitors[0]["creator"] as? String, "grace@kestrel.example")
    }

    func testMonitorsNarrowsByNameAndTagsAndSaysWhenMoreMayExist() async throws {
        let service = FakeService()
        service.answers["/api/v1/monitor"] = try answer("/api/v1/monitor", [monitor(1, "Checkout errors", message: "@slack-ops")])
        let result = try await callTool(Datadog.adapter, "monitors", #"{"name":"checkout","tags":"service:checkout,team:payments","limit":1}"#,
                                        on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 1)
        let query = queryItems(service.requests.first)
        XCTAssertEqual(query["name"], "checkout")
        XCTAssertEqual(query["monitor_tags"], "service:checkout,team:payments")
        XCTAssertEqual(query["page_size"], "1")
        XCTAssertTrue(result.text.hasPrefix("1 monitor, the first 1: more may exist"), result.text)
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
    }

    func testARefusedReadSaysWhichScopeAndPermissionToGive() async throws {
        let service = FakeService()
        service.answers["/api/v1/monitor"] = try answer("/api/v1/monitor", status: 403, forbidden)
        let result = try await callTool(Datadog.adapter, "monitors", "{}", on: service, in: datadog)
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.hasPrefix("Datadog refused monitors: give the token the scope `monitors_read`"), result.text)
        XCTAssertTrue(result.text.contains("Running check-access"), result.text)
        assertRequestsFitTheContract(service)

        service.answers["/api/v1/monitor"] = (401, #"{"errors":["Unauthorized"]}"#)
        let rejected = try await callTool(Datadog.adapter, "monitors", "{}", on: service, in: datadog)
        XCTAssertTrue(rejected.isError)
        XCTAssertTrue(rejected.text.hasPrefix("Datadog did not accept the token"), rejected.text)
    }

    // MARK: Audit Trail

    func testAuditTrailReadsAPeriodNewestFirstAndFollowsTheCursor() async throws {
        let service = FakeService()
        service.sequences["/api/v2/audit/events"] = [
            try answer("/api/v2/audit/events", [
                "data": [auditEvent("e1", at: "2026-03-02T10:00:00+00:00", by: "ada@kestrel.example", "modified", "index", "main"),
                         auditEvent("e2", at: "2026-03-01T10:00:00+00:00", by: "linus@kestrel.example", "deleted", "monitor", "Disk full",
                                    event: "Monitors")],
                "meta": ["page": ["after": "cursor-2"], "status": "done", "elapsed": 12, "request_id": "r1"],
                "links": ["next": "https://api.datadoghq.eu/api/v2/audit/events?page[cursor]=cursor-2"],
            ]),
            try answer("/api/v2/audit/events", [
                "data": [auditEvent("e3", at: "2026-02-20T10:00:00+00:00", by: "ada@kestrel.example", "created", "role", "Pion Evidence",
                                    event: "Access Management")],
                "meta": ["page": [:] as [String: Any], "status": "done"],
            ]),
        ]
        let result = try await callTool(Datadog.adapter, "audit-trail",
                                        #"{"query":"@asset.type:(index OR monitor OR role)","since":"2026-01-01T00:00:00Z","until":"2026-04-01T00:00:00Z","limit":3}"#,
                                        on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 2)
        let first = queryItems(service.requests.first), second = queryItems(service.requests.last)
        XCTAssertEqual(first["filter[query]"], "@asset.type:(index OR monitor OR role)")
        XCTAssertEqual(first["filter[from]"], "2026-01-01T00:00:00Z")
        XCTAssertEqual(first["filter[to]"], "2026-04-01T00:00:00Z")
        XCTAssertEqual(first["sort"], "-timestamp")
        XCTAssertEqual(first["page[limit]"], "3")
        XCTAssertNil(first["page[cursor]"])
        XCTAssertEqual(second["page[cursor]"], "cursor-2")
        XCTAssertEqual(second["page[limit]"], "1")
        XCTAssertTrue(result.text.hasPrefix("3 Audit Trail events from 2026-01-01T00:00:00Z to 2026-04-01T00:00:00Z matching @asset.type:(index OR monitor OR role), newest first."), result.text)
        XCTAssertTrue(result.text.contains("By actor: ada@kestrel.example 2, linus@kestrel.example 1."), result.text)
        XCTAssertTrue(result.text.contains("2026-03-02T10:00:00+00:00 ada@kestrel.example: modified index “main” (Log Management)"), result.text)
        XCTAssertTrue(result.text.contains("linus@kestrel.example: deleted monitor “Disk full” (Monitors)"), result.text)
        let events = try XCTUnwrap(result.structured?["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["assetType"] as? String }, ["index", "monitor", "role"])
        XCTAssertEqual(events.first?["method"] as? String, "PATCH")
        XCTAssertNil(result.structured?["nextCursor"])
    }

    func testAuditTrailSaysWhereToGoOnAndWhenDatadogTimedOut() async throws {
        let service = FakeService()
        service.answers["/api/v2/audit/events"] = try answer("/api/v2/audit/events", [
            "data": [auditEvent("e1", at: "2026-03-02T10:00:00+00:00", by: "ada@kestrel.example", "modified", "index", "main")],
            "meta": ["page": ["after": "cursor-9"], "status": "timeout", "warnings": [["code": "unknown_index", "title": "One index was not searched", "detail": "Index archive is unavailable"]]],
        ])
        let result = try await callTool(Datadog.adapter, "audit-trail", #"{"limit":1,"cursor":"cursor-8"}"#, on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(queryItems(service.requests.first)["page[cursor]"], "cursor-8")
        XCTAssertNil(queryItems(service.requests.first)["filter[query]"])
        XCTAssertTrue(result.text.contains("More match: pass cursor cursor-9 with since \(queryItems(service.requests.first)["filter[from]"]!) and until \(queryItems(service.requests.first)["filter[to]"]!)."), result.text)
        XCTAssertTrue(result.text.contains("Datadog timed out searching"), result.text)
        XCTAssertTrue(result.text.contains("Datadog warned: Index archive is unavailable"), result.text)
        XCTAssertEqual(result.structured?["nextCursor"] as? String, "cursor-9")
        XCTAssertEqual(result.structured?["partial"] as? Bool, true)

        service.answers["/api/v2/audit/events"] = try answer("/api/v2/audit/events", ["data": [], "meta": ["status": "done"]])
        let none = try await callTool(Datadog.adapter, "audit-trail", "{}", on: service, in: datadog)
        XCTAssertTrue(none.text.contains("Audit Trail may be off"), none.text)
        assertRequestsFitTheContract(service)
    }

    // MARK: Log retention

    func testLogRetentionFlagsShortIndexesAndListsTheArchives() async throws {
        let service = FakeService()
        service.answers["/api/v1/logs/config/indexes"] = try answer("/api/v1/logs/config/indexes", ["indexes": [
            ["name": "main", "filter": ["query": "*"], "num_retention_days": 15, "num_flex_logs_retention_days": 180, "daily_limit": 300_000_000,
             "is_rate_limited": false,
             "exclusion_filters": [["name": "debug", "is_enabled": true, "filter": ["query": "status:debug", "sample_rate": 1.0]],
                                   ["name": "health", "is_enabled": true, "filter": ["query": "@http.url:/health", "sample_rate": 0.9]],
                                   ["name": "old", "is_enabled": false, "filter": ["query": "service:legacy", "sample_rate": 1.0]]]],
            ["name": "security", "filter": ["query": "source:cloudtrail"], "num_retention_days": 30, "exclusion_filters": []],
        ] as [[String: Any]]])
        service.answers["/api/v2/logs/config/archives"] = try answer("/api/v2/logs/config/archives", ["data": [
            ["id": "a1", "type": "archives", "attributes": [
                "name": "s3-archive", "query": "*", "state": "WORKING", "include_tags": false,
                "destination": ["type": "s3", "bucket": "kestrel-logs", "path": "datadog",
                                "integration": ["account_id": "123456789012", "role_name": "DatadogArchive"],
                                "encryption": ["type": "SSE_KMS", "key": "arn:aws:kms:eu-west-1:123456789012:key/abc"]],
            ] as [String: Any]],
            ["id": "a2", "type": "archives", "attributes": [
                "name": "gcs-archive", "query": "source:cloudtrail", "state": "FAILING",
                "destination": ["type": "gcs", "bucket": "kestrel-audit", "integration": ["client_email": "datadog@kestrel.iam.gserviceaccount.com"]],
            ] as [String: Any]],
        ]])
        let result = try await callTool(Datadog.adapter, "log-retention", #"{"minimumDays":90}"#, on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertTrue(result.text.hasPrefix("2 log indexes: kept from 30 days (security) to 180 days (main)."), result.text)
        XCTAssertTrue(result.text.contains("Kept fewer than 90 days: security (30 days)."), result.text)
        XCTAssertTrue(result.text.contains("main: 15 days searchable, kept 180 days in all with Flex for “*”, daily limit 300000000 events; excludes debug (all of “status:debug”), health (90% of “@http.url:/health”)"), result.text)
        XCTAssertFalse(result.text.contains("legacy"), "A disabled exclusion drops nothing")
        XCTAssertTrue(result.text.contains("s3-archive → s3 kestrel-logs/datadog (SSE_KMS), WORKING, for “*”"), result.text)
        XCTAssertTrue(result.text.contains("Failing, so not archiving: gcs-archive."), result.text)
        XCTAssertEqual(result.structured?["shorterThanMinimum"] as? [String], ["security (30 days)"])
        let indexes = try XCTUnwrap(result.structured?["indexes"] as? [[String: Any]])
        XCTAssertEqual(indexes.first?["totalDays"] as? Int, 180)
        XCTAssertEqual(indexes.last?["totalDays"] as? Int, 30)
    }

    func testLogRetentionStillListsIndexesWhenArchivesAreRefused() async throws {
        let service = FakeService()
        service.answers["/api/v1/logs/config/indexes"] = try answer("/api/v1/logs/config/indexes", ["indexes": [
            ["name": "main", "filter": ["query": "*"], "num_retention_days": 400],
        ]])
        service.answers["/api/v2/logs/config/archives"] = try answer("/api/v2/logs/config/archives", status: 403, forbidden)
        let result = try await callTool(Datadog.adapter, "log-retention", #"{"minimumDays":365}"#, on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(result.text.contains("Every index keeps logs at least 365 days."), result.text)
        XCTAssertTrue(result.text.contains("Archives were not read. Datadog refused log archives: give the token the scope `logs_read_archives`"), result.text)
        XCTAssertNil(result.structured?["archives"])

        service.answers["/api/v2/logs/config/archives"] = try answer("/api/v2/logs/config/archives", ["data": []])
        let empty = try await callTool(Datadog.adapter, "log-retention", "{}", on: service, in: datadog)
        XCTAssertTrue(empty.text.contains("No log archive is set up"), empty.text)
    }

    // MARK: Incidents

    func testIncidentsSearchesNewestFirstAndStopsBeforeThePeriod() async throws {
        let service = FakeService()
        service.answers["/api/v2/incidents/search"] = try answer("/api/v2/incidents/search", found([
            incident(4, "Later outage", severity: "SEV-2", declared: "2026-12-05T10:00:00+00:00", resolved: nil, commander: "user-grace"),
            incident(3, "Queue backlog", severity: "SEV-3", declared: "2026-06-01T08:00:00.123+00:00", resolved: nil, commander: nil),
            incident(1, "Checkout down", severity: "SEV-1", declared: "2026-03-01T10:00:00+00:00", resolved: "2026-03-01T12:30:00+00:00", commander: "user-grace"),
            incident(2, "Old outage", severity: "SEV-2", declared: "2025-01-01T10:00:00+00:00", resolved: "2025-01-01T11:00:00+00:00", commander: "user-grace"),
            incident(5, "Older still", severity: "SEV-2", declared: "2026-02-01T10:00:00+00:00", resolved: nil, commander: nil),
        ], included: [["id": "user-grace", "type": "users", "attributes": ["email": "grace@kestrel.example", "name": "Grace Hopper", "handle": "grace"]]]))
        let result = try await callTool(Datadog.adapter, "incidents", #"{"since":"2026-01-01T00:00:00Z","until":"2026-12-01T00:00:00Z"}"#,
                                        on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 1)
        XCTAssertEqual(queryItems(service.requests.first), ["query": searchEveryIncident, "sort": "-created", "include": "users",
                                                            "page[size]": "100", "page[offset]": "0"])
        XCTAssertTrue(result.text.hasPrefix("2 incidents declared from 2026-01-01T00:00:00Z to 2026-12-01T00:00:00Z: SEV-1 1, SEV-3 1."), result.text)
        XCTAssertTrue(result.text.contains("Not resolved: #3."), result.text)
        XCTAssertTrue(result.text.contains("No commander: #3."), result.text)
        XCTAssertTrue(result.text.contains("#1 [SEV-1, resolved] Checkout down — commander grace@kestrel.example; declared 2026-03-01T10:00:00+00:00, detected 2026-03-01T10:00:00+00:00, customer impact 2026-03-01T10:00:00+00:00 to 2026-03-01T12:30:00+00:00, resolved 2026-03-01T12:30:00+00:00 (2.5 h to resolve)"), result.text)
        XCTAssertFalse(result.text.contains("Later outage"), "After the period")
        XCTAssertFalse(result.text.contains("Old outage"), "Before the period")
        XCTAssertFalse(result.text.contains("Older still"), "Reading stops at the first incident created before the period")
        XCTAssertFalse(result.text.contains("may be missing"), result.text)
        let incidents = try XCTUnwrap(result.structured?["incidents"] as? [[String: Any]])
        XCTAssertEqual(incidents.map { $0["number"] as? Int }, [3, 1], "Newest first")
        XCTAssertEqual(incidents.last?["hoursToRepair"] as? Double, 2)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)
    }

    func testIncidentsReadsOnePastTheLimitToSayMoreWereDeclared() async throws {
        let service = FakeService()
        service.sequences["/api/v2/incidents/search"] = try (0..<2).map { page in
            try answer("/api/v2/incidents/search", found((1...100).map {
                incident(page * 100 + $0, "Flaky", severity: "SEV-4", declared: "2026-06-01T00:00:00+00:00", resolved: "2026-06-01T01:00:00+00:00", commander: "user-grace")
            }))
        }
        let result = try await callTool(Datadog.adapter, "incidents", #"{"since":"2026-01-01T00:00:00Z","until":"2026-12-01T00:00:00Z","limit":150}"#,
                                        on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.map { queryItems($0)["page[offset]"] }, ["0", "100"])
        XCTAssertTrue(result.text.hasPrefix("150 incidents declared from 2026-01-01T00:00:00Z to 2026-12-01T00:00:00Z, the newest 150: more were declared"), result.text)
        XCTAssertEqual(result.structured?["more"] as? Bool, true)
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
    }

    func testIncidentsSaysWhenItCouldNotReachThePeriod() async throws {
        let service = FakeService()
        service.sequences["/api/v2/incidents/search"] = try (0..<20).map { page in
            try answer("/api/v2/incidents/search", found((1...100).map {
                incident(page * 100 + $0, "Recent", severity: "SEV-4", declared: "2026-11-01T00:00:00+00:00", resolved: "2026-11-01T01:00:00+00:00", commander: nil)
            }))
        }
        let result = try await callTool(Datadog.adapter, "incidents", #"{"since":"2024-01-01T00:00:00Z","until":"2025-01-01T00:00:00Z"}"#,
                                        on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 20)
        XCTAssertTrue(result.text.hasPrefix("0 incidents declared"), result.text)
        XCTAssertTrue(result.text.contains("Read the newest 2000 incidents created in Datadog without reaching the start of the period"), result.text)
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
    }

    // MARK: Input

    func testOperationsRefuseInputBeforeSendingAnything() async throws {
        let service = FakeService()
        for (tool, arguments, said) in [
            ("monitors", #"{"limit":0}"#, "between 1 and 1000 monitors"),
            ("audit-trail", #"{"since":"last week"}"#, "ISO 8601"),
            ("audit-trail", #"{"since":"2026-03-01T00:00:00Z","until":"2026-02-01T00:00:00Z"}"#, "since must be before until"),
            ("audit-trail", #"{"limit":5000}"#, "between 1 and 1000 events"),
            ("log-retention", #"{"minimumDays":0}"#, "between 1 and 3650"),
            ("incidents", #"{"limit":501}"#, "between 1 and 500 incidents"),
            ("incidents", #"{"until":"tomorrow"}"#, "ISO 8601"),
        ] {
            let result = try await callTool(Datadog.adapter, tool, arguments, on: service, in: datadog)
            XCTAssertTrue(result.isError, tool)
            XCTAssertTrue(result.text.contains(said), "\(tool): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    // MARK: check-access

    private func answerEveryRead(_ service: FakeService) throws {
        service.answers["/api/v1/monitor"] = try answer("/api/v1/monitor", [monitor(1, "Checkout errors", message: "@slack-ops")])
        service.answers["/api/v2/audit/events"] = try answer("/api/v2/audit/events", ["data": [], "meta": ["status": "done"]])
        service.answers["/api/v1/logs/config/indexes"] = try answer("/api/v1/logs/config/indexes", ["indexes": [["name": "main", "filter": ["query": "*"]]]])
        service.answers["/api/v2/logs/config/archives"] = try answer("/api/v2/logs/config/archives", ["data": []])
        service.answers["/api/v2/incidents/search"] = try answer("/api/v2/incidents/search", found([]))
    }

    func testCheckAccessSaysWhoseTokenItIsAndTriesEveryRead() async throws {
        let service = FakeService()
        service.answers["/api/v2/current_user"] = try answer("/api/v2/current_user", currentUser(permissions: Datadog.permissions + ["monitors_write", "dashboards_read", "logs_read_data", "logs_live_tail", "timeseries_query", "user_self_profile_write"]))
        try answerEveryRead(service)
        let result = try await callTool(Datadog.adapter, "check-access", "{}", on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 6)
        let lines = result.text.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "✓ Token and site: it acts as Pion <pion@kestrel.example>, a service account, Active, with the role Pion Evidence")
        XCTAssertTrue(result.text.contains("· The service account's roles also allow changes, such as monitors_write: these tools never change Datadog."), result.text)
        for read in ["dashboards_read", "logs_read_data", "logs_live_tail", "timeseries_query", "user_self_profile_write"] {
            XCTAssertFalse(result.text.contains(read), "\(read) is no change")
        }
        XCTAssertTrue(result.text.contains("✓ Monitors (monitors_read): monitors can be listed"), result.text)
        XCTAssertTrue(result.text.contains("✓ Audit Trail (audit_logs_read): readable, but it holds no event from the last day"), result.text)
        XCTAssertTrue(result.text.contains("✓ Log indexes (logs_read_config): 1 index can be read"), result.text)
        XCTAssertTrue(result.text.contains("✓ Log archives (logs_read_archives): 0 archives can be read"), result.text)
        XCTAssertTrue(result.text.contains("✓ Incidents (incident_read): incidents can be searched"), result.text)
        XCTAssertFalse(result.text.contains("✗"), result.text)
        XCTAssertEqual(queryItems(requests(service, to: "/api/v1/monitor").first), ["page": "0", "page_size": "1"])
        XCTAssertEqual(queryItems(requests(service, to: "/api/v2/audit/events").first)["page[limit]"], "1")
        XCTAssertEqual(queryItems(requests(service, to: "/api/v2/incidents/search").first)["page[size]"], "1")
    }

    func testCheckAccessSaysWhatToChangeForEachRefusedRead() async throws {
        let service = FakeService()
        service.answers["/api/v2/current_user"] = try answer("/api/v2/current_user", currentUser(serviceAccount: false))
        try answerEveryRead(service)
        service.answers["/api/v1/monitor"] = try answer("/api/v1/monitor", status: 403, forbidden)
        service.answers["/api/v2/audit/events"] = try answer("/api/v2/audit/events", status: 403, forbidden)
        let result = try await callTool(Datadog.adapter, "check-access", "{}", on: service, in: datadog)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(result.text.contains("· It is a person's token, which stops working when they leave"), result.text)
        XCTAssertTrue(result.text.contains("✗ Monitors (monitors_read): give the token the scope `monitors_read`, under the service account's **Access Tokens**, and give the service account a role with that permission"), result.text)
        XCTAssertTrue(result.text.contains("✗ Audit Trail (audit_logs_read): give the token the scope `audit_logs_read`"), result.text)
        XCTAssertTrue(result.text.contains("Audit Trail must also be on"), result.text)
        XCTAssertTrue(result.text.contains("✓ Log indexes"), result.text)
        XCTAssertTrue(result.text.contains("✓ Incidents"), result.text)
    }

    func testCheckAccessStopsWhenDatadogRefusesTheToken() async throws {
        let refused = try contract.openAPIResponse("GET", "/api/v2/current_user", status: 403, forbidden)
        for (status, body) in [(401, #"{"errors":["Unauthorized"]}"#), (403, refused)] {
            let service = FakeService()
            service.answers["/api/v2/current_user"] = (status, body)
            try answerEveryRead(service)
            let result = try await callTool(Datadog.adapter, "check-access", "{}", on: service, in: datadog)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertEqual(service.requests.count, 1, "Nothing else is tried with a token Datadog refuses")
            assertRequestsFitTheContract(service)
            XCTAssertTrue(result.text.hasPrefix("✗ Token and site: Datadog did not accept the token"), "\(status): \(result.text)")
        }
    }

    // MARK: The contract itself

    func testTheContractRefusesWhatDatadogDoesNotTake() throws {
        func request(_ method: String, _ path: String) -> URLRequest {
            var request = URLRequest(url: URL(string: "https://api.datadoghq.eu" + path)!)
            request.httpMethod = method
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("GET", "/api/v1/monitor?page=0&page_size=100&with_downtimes=true")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v1/monitors")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v1/monitor?page_size=5000")), "Above Datadog's maximum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v1/monitor?tag=service:checkout")), "Datadog calls it monitor_tags")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/audit/events?sort=timestamp_desc")), "Outside the sort enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/audit/events?limit=10")), "Datadog calls it page[limit]")
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("GET", "/api/v2/incidents/search?query=state:active&sort=-created")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/incidents/search?query=state:active&include=teams")), "Outside the include enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/incidents/search?query=state:active&sort=-declared")), "Outside the sort enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/incidents/search?sort=-created")), "The search needs a query")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/api/v2/incidents")), "Pion searches instead")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("DELETE", "/api/v2/incidents/search")), "Pion never deletes")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/api/v1/monitor")), "Nor creates")

        var withField = monitor(1, "Checkout errors", message: "@slack-ops")
        withField["notified"] = ["@slack-ops"]
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v1/monitor", [withField]), "A field Datadog does not document")
        var withoutQuery = monitor(1, "Checkout errors", message: "@slack-ops")
        withoutQuery["query"] = nil
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v1/monitor", [withoutQuery]), "Datadog always gives the query")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v2/incidents/search", found([["id": "x", "type": "incident"]])), "Outside the type enum")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v2/incidents/search", ["data": ["type": "incidents_search_results",
                                                                                                    "attributes": ["incidents": [], "total": 0]]]),
                             "Datadog always gives the facets")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/api/v1/logs/config/indexes", ["indexes": [["name": "main", "filter": ["query": "*"], "retention_days": 15]]]),
                             "Datadog calls it num_retention_days")
    }
}
