// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

final class FastlyTests: XCTestCase {
    private let detection = try! Fastly.preset.makeConnection(name: "Fastly — Kestrel")
    private let audit = try! Fastly.audit.makeConnection(name: "Fastly Audit — Kestrel")

    private func call(_ tool: String, _ arguments: String = "{}", _ service: FakeService, adapter: OperationAdapter = Fastly.adapter) async throws -> AdapterResult {
        try await callTool(adapter, tool, arguments, on: service, in: adapter.watchedTool == nil ? audit : detection)
    }

    static func account(_ service: FakeService, users: String = #"[{"id":"u1","login":"ana@example.com","role":"superuser","two_factor_auth_enabled":true}]"#) {
        service.answers["/current_customer"] = (200, #"{"id":"cust1","name":"Kestrel","force_2fa":false,"force_sso":false,"owner_id":"u1"}"#)
        service.answers["/customer/cust1/users"] = (200, users)
    }

    func testEachToolTakesAFastlyKeyAndOnlyReadsButContainment() async throws {
        for (tool, adapter) in [(Fastly.preset, "fastly"), (Fastly.audit, "fastly-audit"), (Fastly.containment, "fastly-containment")] {
            let connection = try tool.makeConnection(name: tool.name)
            XCTAssertEqual(connection.endpoint.absoluteString, "https://api.fastly.com", tool.name)
            XCTAssertEqual(connection.tokenHeader, "Fastly-Key", tool.name)
            XCTAssertNil(connection.tokenScheme, tool.name)
            XCTAssertEqual(connection.adapter, adapter)
            XCTAssertNotNil(PionAdapters.all[adapter])
            XCTAssertTrue(PionCatalogue.entries.contains { $0.id == tool.id }, tool.name)
        }
        XCTAssertEqual(Fastly.adapter.watchedTool, "security-events")
        XCTAssertTrue(Fastly.audit.setup.joined().contains("`global:read`) alone"))
        XCTAssertTrue(Fastly.preset.setup.joined().contains("**Superuser**"))
        XCTAssertTrue(Fastly.containment.setup.joined().contains("pion_blocklist"))
    }

    /// Nothing goes anywhere but api.fastly.com.
    func testOnlyAPIFastlyComIsReached() async throws {
        let service = FakeService()
        for base in ["https://api.fastly.com.evil.example", "http://api.fastly.com", "https://api.fastly.com:8443", "https://api.fastly.com/v1"] {
            let client = ServiceClient(base: URL(string: base)!, access: service)
            do { _ = try await Fastly.Services().run(.init(), on: client); XCTFail(base) }
            catch { XCTAssertTrue(error.localizedDescription.contains("Nothing was sent"), "\(base): \(error.localizedDescription)") }
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    /// A token Fastly does not accept is said as such, a missing role or scope names both, and a limit says when it resets.
    func testRefusalsSayWhatToChange() async throws {
        let service = FakeService()
        service.answers["/service"] = (401, #"{"msg":"Provided credentials are missing or invalid"}"#)
        let rejected = try await call("services", "{}", service)
        XCTAssertTrue(rejected.isError && rejected.text.contains("did not accept the API token") && rejected.text.contains("missing or invalid"), rejected.text)
        service.answers["/service"] = (403, #"{"errors":[{"title":"Forbidden","detail":"Insufficient permissions"}]}"#)
        let forbidden = try await call("services", "{}", service)
        XCTAssertTrue(forbidden.isError && forbidden.text.contains("Forbidden: Insufficient permissions") && forbidden.text.contains("`global:read`"), forbidden.text)
        service.answers["/service"] = (429, #"{"msg":"Rate limit exceeded"}"#)
        service.responseHeaders = ["Fastly-RateLimit-Reset": "4102444800"]
        let limited = try await call("services", "{}", service)
        XCTAssertTrue(limited.isError && limited.text.contains("2100-01-01T00:00:00Z"), limited.text)
    }

    /// The event log is read newest first within the window, page after page as JSON:API pages it, with each user's login.
    func testEventLogFiltersPagesAndNamesUsers() async throws {
        let service = FakeService()
        Self.account(service)
        service.sequences["/events"] = [
            (200, #"{"data":[{"id":"e2","type":"event","attributes":{"event_type":"token.create","user_id":"u1","ip":"198.51.100.7","created_at":"2026-12-17T10:00:00Z","description":"Token Pion made"}}],"meta":{"total_pages":2}}"#),
            (200, #"{"data":[{"id":"e1","type":"event","attributes":{"event_type":"version.activate","user_id":"u9","service_id":"svc1","admin":true,"created_at":"2026-12-17T09:00:00Z","description":"Version 4 activated"}}],"meta":{"total_pages":2}}"#),
        ]
        let result = try await call("event-log", #"{"since":"2026-12-17T00:00:00Z","type":"token.create","user":"u1"}"#, service)
        XCTAssertFalse(result.isError, result.text)
        let first = queryItems(service.requests.first { $0.url?.path == "/events" })
        XCTAssertEqual(first["filter[created_at][gte]"], "2026-12-17T00:00:00Z")
        XCTAssertEqual(first["filter[event_type]"], "token.create")
        XCTAssertEqual(first["filter[user_id]"], "u1")
        XCTAssertEqual(first["sort"], "-created_at")
        XCTAssertEqual(first["page[number]"], "1")
        XCTAssertEqual(queryItems(service.requests.last { $0.url?.path == "/events" })["page[number]"], "2")
        XCTAssertTrue(result.text.contains("token.create by ana@example.com [u1] from 198.51.100.7"), result.text)
        XCTAssertTrue(result.text.contains("by user u9 (Fastly staff)") && result.text.contains("on service svc1"), result.text)
        XCTAssertEqual((result.structured?["events"] as? [[String: Any]])?.count, 2)
        let refused = try await call("event-log", #"{"type":"Token Create"}"#, service)
        XCTAssertTrue(refused.isError, refused.text)
    }

    func testWAFEventsReadEachWorkspace() async throws {
        let service = FakeService()
        service.answers["/ngwaf/v1/workspaces"] = (200, #"{"data":[{"id":"ws1","name":"Production","mode":"block"},{"id":"ws2","name":"Staging","mode":"log"}]}"#)
        service.answers["/ngwaf/v1/workspaces/ws1/events"] = (200, #"{"data":[{"id":"ev1","source":"203.0.113.9","country":"NL","action":"flagged","reasons":{"SQLI":40},"request_count":120,"detected_at":"2026-12-17T08:00:00Z","expires_at":"2026-12-18T08:00:00Z"}]}"#)
        service.answers["/ngwaf/v1/workspaces/ws2/events"] = (200, #"{"data":[]}"#)
        let result = try await call("waf-events", #"{"ip":"203.0.113.9"}"#, service)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("Production [ws1]: 1 event") && result.text.contains("203.0.113.9 (NL): flagged for {\"SQLI\":40}, 120 requests"), result.text)
        XCTAssertTrue(result.text.contains("Staging [ws2]: nothing flagged"), result.text)
        XCTAssertEqual(queryItems(service.requests.first { $0.url?.path == "/ngwaf/v1/workspaces/ws1/events" })["ip"], "203.0.113.9")
        let missing = try await call("waf-events", #"{"workspace":"Elsewhere"}"#, service)
        XCTAssertTrue(missing.isError && missing.text.contains("no Next-Gen WAF workspace Elsewhere"), missing.text)
    }

    /// The watch wakes agents for who may act in the account and for attacks, not for every deploy, and says which feed it
    /// could not read.
    func testTheWatchRaisesHighRiskChangesAndAttacksOnly() async throws {
        let service = FakeService()
        Self.account(service)
        let now = Date(), at = Fastly.iso(now.addingTimeInterval(-600))
        service.answers["/events"] = (200, #"{"data":[{"id":"e1","attributes":{"event_type":"version.activate","created_at":"\#(at)"}},{"id":"e2","attributes":{"event_type":"two_factor_auth.disable","user_id":"u1","created_at":"\#(at)"}}],"meta":{"total_pages":1}}"#)
        service.answers["/ddos-protection/v1/events"] = (200, #"{"data":[{"id":"d1","service_id":"svc1","started_at":"\#(at)","requests_detected":900000}],"meta":{"next_cursor":null}}"#)
        let client = ServiceClient(base: detection.endpoint, access: service, settings: [:], account: detection.id)
        let alerts = try await Fastly.NewSecurityEvents().check(since: now.addingTimeInterval(-3_600), on: client, account: UUID())
        XCTAssertEqual(Set(alerts.map(\.id)), ["event:e2", "ddos:d1"])
        let read = try await call("security-events", "{}", service)
        XCTAssertTrue(read.text.contains("two-factor authentication turned off") && read.text.contains("DDoS attack") && !read.text.contains("version.activate"), read.text)

        service.answers["/ddos-protection/v1/events"] = (403, #"{"msg":"Not entitled"}"#)
        let gaps = try await Fastly.NewSecurityEvents().check(since: now.addingTimeInterval(-3_600), on: client, account: UUID())
        XCTAssertEqual(gaps.compactMap(\.coverageGap), ["DDoS attacks"])
        XCTAssertTrue(gaps.contains { $0.id == "event:e2" })
    }

    func testUsersFlagMissingTwoFactorUnlessSSOIsRequired() async throws {
        let service = FakeService()
        Self.account(service, users: #"[{"id":"u2","login":"bo@example.com","role":"engineer","two_factor_auth_enabled":false},{"id":"u1","login":"ana@example.com","role":"superuser","two_factor_auth_enabled":true,"locked":true}]"#)
        service.answers["/invitations"] = (200, #"{"data":[{"id":"i1","attributes":{"email":"new@example.com","role":"superuser"}}],"meta":{"total_pages":1}}"#)
        let result = try await call("users", "{}", service, adapter: Fastly.auditAdapter)
        XCTAssertFalse(result.isError, result.text)
        let lines = result.text.components(separatedBy: "\n")
        XCTAssertTrue(lines[1].hasPrefix("ana@example.com: superuser; locked"), result.text)
        XCTAssertTrue(lines[2].contains("bo@example.com: engineer; ⚠ no two-factor authentication"), result.text)
        XCTAssertTrue(result.text.contains("new@example.com: superuser"), result.text)
        let account = try await call("account", "{}", service, adapter: Fastly.auditAdapter)
        XCTAssertTrue(account.text.contains("⚠ Two-factor authentication is not required"), account.text)
    }

    func testAPITokensPutWhatCanDoMostFirst() async throws {
        let service = FakeService()
        Self.account(service)
        let recent = Fastly.iso(Date().addingTimeInterval(-86_400))
        service.answers["/customer/cust1/tokens"] = (200, #"[{"id":"t1","name":"ci","scope":"global:read","services":["svc1"],"expires_at":"2027-01-01T00:00:00Z","last_used_at":"\#(recent)","user_id":"u1"},{"id":"t2","name":"old","scope":"global","services":[],"user_id":"u1","ip":"192.0.2.4","last_used_at":"2025-01-01T00:00:00Z"}]"#)
        service.answers["/automation-tokens"] = (200, #"{"data":[{"id":"a1","name":"deploy","role":"engineer","scope":"global","services":["svc1"],"expires_at":"2027-01-01T00:00:00Z","last_used_at":"\#(recent)"}]}"#)
        let result = try await call("api-tokens", "{}", service, adapter: Fastly.auditAdapter)
        XCTAssertFalse(result.isError, result.text)
        let lines = result.text.components(separatedBy: "\n")
        XCTAssertTrue(lines[1].hasPrefix("old (API token, ana@example.com)") && lines[1].contains("can change the account, reaches every service, never expires, unused for 90 days") && lines[1].contains("from 192.0.2.4"), result.text)
        XCTAssertTrue(lines[2].hasPrefix("deploy (automation token, role engineer)"), result.text)
        XCTAssertTrue(lines[3].hasPrefix("ci (API token") && !lines[3].contains("⚠"), result.text)
    }

    /// One service's version is read in full: backends without TLS or a certificate check, HTTPS not forced, and every
    /// logging endpoint with where it goes, each type read on its own.
    func testServiceConfigFlagsWeakBackendsAndListsLogging() async throws {
        let service = FakeService()
        service.answers["/service/svc1"] = (200, #"{"id":"svc1","name":"www"}"#)
        service.answers["/service/svc1/details"] = (200, #"{"id":"svc1","name":"www","active_version":{"number":4,"active":true,"backends":[{"name":"origin","address":"origin.example.com","port":443,"use_ssl":true,"ssl_check_cert":false},{"name":"legacy","address":"203.0.113.5","port":80,"use_ssl":false}],"domains":[{"name":"www.example.com"}],"request_settings":[],"snippets":[{"name":"blocklist","type":"recv","dynamic":"0"}]}}"#)
        service.answers["/service/svc1/version/4/acl"] = (200, #"[{"id":"acl1","name":"pion_blocklist"}]"#)
        service.answers["/service/svc1/version/4/logging/s3"] = (200, #"[{"name":"archive","bucket_name":"kestrel-logs"}]"#)
        service.answers["/service/svc1/version/4/logging/https"] = (200, #"[{"name":"siem","url":"https://logs.example.net/in"}]"#)
        for type in Fastly.loggingTypes where !["s3", "https"].contains(type) { service.answers["/service/svc1/version/4/logging/\(type)"] = (200, "[]") }
        let result = try await call("service-config", #"{"service":"svc1"}"#, service, adapter: Fastly.auditAdapter)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("origin (origin.example.com:443) does not check the origin's certificate"), result.text)
        XCTAssertTrue(result.text.contains("legacy (203.0.113.5:80) reaches the origin without TLS"), result.text)
        XCTAssertTrue(result.text.contains("HTTPS is not forced"), result.text)
        XCTAssertTrue(result.text.contains("s3 archive → kestrel-logs") && result.text.contains("https siem → https://logs.example.net/in"), result.text)
        XCTAssertTrue(result.text.contains("pion_blocklist [acl1]"), result.text)
        XCTAssertFalse(result.text.contains("Not read"), result.text)
        XCTAssertEqual(service.requests.filter { $0.url?.path.contains("/logging/") == true }.count, Fastly.loggingTypes.count)
    }

    func testTLSFlagsExpiredCertificatesAndOldProtocols() async throws {
        let service = FakeService()
        service.answers["/tls/certificates"] = (200, #"{"data":[{"id":"c1","type":"tls_certificate","attributes":{"name":"www","issuer":"Example CA","not_after":"2020-01-01T00:00:00Z"}},{"id":"c2","attributes":{"name":"api","not_after":"2099-01-01T00:00:00Z"}}],"meta":{"total_pages":1}}"#)
        service.answers["/tls/bulk/certificates"] = (403, #"{"errors":[{"title":"Forbidden"}]}"#)
        service.answers["/tls/subscriptions"] = (200, #"{"data":[{"id":"s1","attributes":{"state":"failed","certificate_authority":"lets-encrypt"}}],"meta":{"total_pages":1}}"#)
        service.answers["/tls/configurations"] = (200, #"{"data":[{"id":"cfg1","attributes":{"name":"Default","tls_protocols":["1.1","1.2","1.3"]}}],"meta":{"total_pages":1}}"#)
        let result = try await call("tls", "{}", service, adapter: Fastly.auditAdapter)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("Uploaded certificates: 2, 1 expired") && result.text.contains("www from Example CA: ⚠ expired 2020-01-01T00:00:00Z"), result.text)
        XCTAssertTrue(result.text.contains("Platform TLS certificates could not be read"), result.text)
        XCTAssertTrue(result.text.contains("lets-encrypt subscription: failed") && result.text.contains("Default: 1.1, 1.2, 1.3"), result.text)
    }

    /// A read-only tool's check-access warns when its token can change the account.
    func testCheckAccessWarnsOfATokenThatCanChangeTheAccount() async throws {
        let service = FakeService()
        Self.account(service)
        service.answers["/tokens/self"] = (200, #"{"id":"tok","name":"Pion Detection","scope":"global","services":[]}"#)
        service.answers["/current_user"] = (200, #"{"id":"u1","login":"pion@example.com","role":"superuser","two_factor_auth_enabled":true}"#)
        service.answers["/events"] = (200, #"{"data":[],"meta":{"total_pages":1}}"#)
        service.answers["/service"] = (200, "[]")
        service.answers["/ngwaf/v1/workspaces"] = (403, #"{"msg":"Not entitled"}"#)
        service.answers["/ddos-protection/v1/events"] = (200, #"{"data":[],"meta":{}}"#)
        let result = try await call("check-access", "{}", service)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("✗ Read-only: this token's scope is global"), result.text)
        XCTAssertTrue(result.text.contains("never expires"), result.text)
        XCTAssertTrue(result.text.contains("✓ The event log") && result.text.contains("✓ The account's users: 1 user"), result.text)
        XCTAssertTrue(result.text.contains("✗ Next-Gen WAF") && result.text.contains("✓ Services: 0 services"), result.text)
        XCTAssertTrue(service.requests.allSatisfy { $0.httpMethod == "GET" })
    }
}
