// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own document of 1Password's Events API v3 reference, and every answer the
/// stand-in gives is first checked against it, so a field or parameter 1Password does not document fails here.
final class OnePasswordTests: XCTestCase {
    private let onePassword = try! OnePassword.preset.makeConnection(name: "1Password", values: ["region": "api.1password.com"])
    private let contract = try! ProviderContract("onepassword")
    private let path = "/v3/accounts/-/audit-events"

    private func daysAgo(_ days: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400)) }

    private let wendy: [String: Any] = ["type": "user", "id": "4HCGRGYCTRQFBMGVEGTABYDU2V", "name": "Wendy Appleseed", "email": "wendy@kestrel.example"]

    private func user(_ name: String, _ email: String) -> [String: Any] {
        ["type": "user", "id": "OYBARQG5SNEFZHGYT4NDXCHGNI", "user": ["id": "OYBARQG5SNEFZHGYT4NDXCHGNI", "name": name, "email": email]]
    }

    /// An event as the reference shows them, with the context Pion reads.
    private func event(_ id: String, _ category: String, _ action: String, at time: String = "2026-12-01T10:00:00Z", actor: [String: Any]? = nil,
                       targets: [[String: Any]] = [], outcome: [String: Any] = ["result": "success"], diff: Any = NSNull(),
                       country: String = "CA", city: String = "Toronto", ip: String = "192.0.2.254") -> [String: Any] {
        ["id": id, "create_time": time, "insert_time": time, "category": category, "action": action, "actor": actor ?? wendy,
         "targets": targets, "diff": diff, "correlation_id": NSNull(), "outcome": outcome,
         "context": ["account": ["id": "VZSYVT2LGHTBWBQGUJAIZVRABM", "name": "Kestrel"], "origin": "Admin Console",
                     "session": ["id": "X6TARAEE2NGKFLMK5POQBZ4U2Q", "login_time": time],
                     "location": ["ip_address": ip, "region_code": country, "city": city, "latitude": 43.6, "longitude": -79.4],
                     "device": NSNull(), "client": ["name": "1Password Extension", "version": "81224010"], "os": NSNull(), "user_agent": NSNull()]]
    }

    private func page(_ events: [[String: Any]], next: String = "") throws -> (Int, String) {
        (200, try contract.openAPIResponse("GET", path, ["results": events, "next_page_token": next]))
    }

    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.url?.host, "api.1password.com", file: file, line: line)
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertNil(request.httpBody, file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url?.absoluteString ?? "", file: file, line: line)
        }
    }

    func testEachRegionGetsTokensAndEventsFromItsOwnHost() async throws {
        XCTAssertEqual(onePassword.endpoint.absoluteString, "https://api.1password.com/v3/accounts/-")
        XCTAssertEqual(onePassword.clientCredentials?.tokenEndpoint.absoluteString, "https://api.1password.com/v1/oauth/token")
        XCTAssertNil(onePassword.clientCredentials?.scope, "1Password takes no scope: the application's own is granted")
        XCTAssertEqual(onePassword.adapter, "onepassword")
        let europe = try OnePassword.preset.makeConnection(name: "1Password", values: ["region": "api.1password.eu"])
        XCTAssertEqual(europe.endpoint.absoluteString, "https://api.1password.eu/v3/accounts/-")
        XCTAssertEqual(europe.clientCredentials?.tokenEndpoint.absoluteString, "https://api.1password.eu/v1/oauth/token")
        for bad in ["events.1password.com", "api.1password.com.evil.example", ""] {
            XCTAssertThrowsError(try OnePassword.preset.makeConnection(name: "Bad", values: ["region": bad]), bad)
        }
        let data = try await OnePassword.adapter.tools(for: onePassword)
        let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["admin-changes", "sign-in-attempts", "item-usage", "check-access", "temporary-credentials"])
        for tool in tools where tool["name"] as? String != "temporary-credentials" {
            XCTAssertEqual((tool["annotations"] as? [String: Bool])?["readOnlyHint"], true, "\(tool["name"] ?? "")")
        }
        XCTAssertTrue(OnePassword.setup[0].contains("https://start.1password.com/integrations/directory"))
        XCTAssertTrue(OnePassword.setup[1].contains("**View audit events** (`audit-events.view`)"))
    }

    func testAdminChangesReadsEveryPageAndKeepsTheAreasChanges() async throws {
        let service = FakeService()
        let since = daysAgo(30)
        let administrators: [String: Any] = ["type": "group", "id": "ufq7xg2nhqbhzzcx5vmsdb4cqe", "group": ["id": "ufq7xg2nhqbhzzcx5vmsdb4cqe", "name": "Administrators"]]
        let vault: [String: Any] = ["type": "vault", "id": "lc5fqgbrcm4plajd8mwncv2b3u", "vault": ["id": "lc5fqgbrcm4plajd8mwncv2b3u", "type": "U", "type_description": "user-created"]]
        service.sequences[path] = [
            try page([
                event("E1", "user", "user.provision", at: "2026-11-20T09:00:00Z", targets: [user("Patrick Appleseed", "patrick@kestrel.example")]),
                event("E2", "sign-in", "sign-in.evaluate", at: "2026-11-20T09:05:00Z"),
                event("E3", "group", "group.access.grant", at: "2026-11-21T09:00:00Z", targets: [administrators, user("Patrick Appleseed", "patrick@kestrel.example")]),
            ], next: "cGFnZTI="),
            try page([
                event("E4", "vault", "vault.access.update", at: "2026-11-22T09:00:00Z", targets: [vault, user("Patrick Appleseed", "patrick@kestrel.example")],
                      diff: ["type": "user-vault-access-change", "old_value": ["acl": 15730672, "aclDescription": ["read-item"]],
                             "new_value": ["acl": 15730674, "aclDescription": ["manage", "reveal-password", "read-item"]]]),
                event("E5", "user", "user.suspend", at: "2026-11-30T17:00:00Z", targets: [user("Kim Lee", "kim@kestrel.example")]),
                event("E6", "vault-item-usage", "vault-item.fill", at: "2026-11-30T18:00:00Z", targets: [vault]),
            ]),
        ]
        let result = try await callTool(OnePassword.adapter, "admin-changes", #"{"since":"\#(since)"}"#, on: service, in: onePassword)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("4 changes in every area from \(since) to now: "), result.text)
        XCTAssertTrue(result.text.contains("1 to privileged groups."), result.text)
        // The privileged change leads, then the rest newest first.
        XCTAssertTrue(result.text.contains("""
            \n- 2026-11-21T09:00:00Z group.access.grant by Wendy Appleseed (wendy@kestrel.example): group Administrators, user Patrick Appleseed (patrick@kestrel.example) [privileged group]
            - 2026-11-30T17:00:00Z user.suspend by Wendy Appleseed (wendy@kestrel.example): user Kim Lee (kim@kestrel.example)
            - 2026-11-22T09:00:00Z vault.access.update by Wendy Appleseed (wendy@kestrel.example): vault lc5fqgbrcm4plajd8mwncv2b3u, user Patrick Appleseed (patrick@kestrel.example); now manage, reveal-password, read-item
            """), result.text)
        XCTAssertFalse(result.text.contains("sign-in.evaluate") || result.text.contains("vault-item.fill"), result.text)
        XCTAssertFalse(result.text.contains("Pion read the first"), result.text)
        let structured = try XCTUnwrap(result.structured)
        XCTAssertEqual(structured["read"] as? Int, 6)
        XCTAssertEqual(structured["matched"] as? Int, 4)
        XCTAssertEqual(structured["complete"] as? Bool, true)
        XCTAssertEqual((structured["counts"] as? [String: Int])?["user.suspend"], 1)

        XCTAssertEqual(service.requests.count, 2)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests[0]), ["max_page_size": "1000", "start_time": since])
        XCTAssertEqual(queryItems(service.requests[1]), ["page_token": "cGFnZTI="], "A page token goes alone")

        // people keeps users only; an email and an action narrow it further.
        service.requests = []
        service.answers[path] = try page([
            event("E1", "user", "user.provision", targets: [user("Patrick Appleseed", "patrick@kestrel.example")]),
            event("E3", "group", "group.access.grant", targets: [administrators]),
            event("E5", "user", "user.suspend", targets: [user("Kim Lee", "kim@kestrel.example")]),
        ])
        let until = daysAgo(10)
        let people = try await callTool(OnePassword.adapter, "admin-changes",
                                        #"{"area":"people","email":"KIM@kestrel.example","action":"user.suspend","until":"\#(until)","limit":5}"#,
                                        on: service, in: onePassword)
        XCTAssertTrue(people.text.hasPrefix("1 change in people from "), people.text)
        XCTAssertTrue(people.text.contains("to \(until) naming kim@kestrel.example, action user.suspend: user.suspend ×1."), people.text)
        XCTAssertFalse(people.text.contains("group.access.grant"), people.text)
        XCTAssertEqual(queryItems(service.requests.last)["end_time"], until)
        let weekBefore = ISO8601DateFormatter().string(from: try XCTUnwrap(ISO8601DateFormatter().date(from: until)).addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(queryItems(service.requests.last)["start_time"], weekBefore, "since defaults to a week before until")
        checkRequests(service)
    }

    func testSignInAttemptsCountsOutcomesAndListsFailuresWithWhoWhyAndWhere() async throws {
        let service = FakeService()
        let mallory: [String: Any] = ["type": "user", "id": "MALLORYID", "name": "Bob Brown", "email": "bob@kestrel.example"]
        let credentials: [String: Any] = ["type": "sign-in", "id": "", "sign_in": ["stage": "credentials"]]
        let mfa: [String: Any] = ["type": "sign-in", "id": "", "sign_in": ["stage": "mfa"]]
        service.answers[path] = try page([
            event("S1", "sign-in", "sign-in.evaluate", at: "2026-12-01T08:00:00Z", targets: [credentials]),
            event("S2", "sign-in", "sign-in.evaluate", at: "2026-12-01T09:00:00Z", actor: mallory, targets: [credentials],
                  outcome: ["result": "failure", "reason": "invalid-credentials"], country: "RU", city: "Moscow", ip: "203.0.113.9"),
            event("S3", "sign-in", "sign-in.evaluate", at: "2026-12-01T09:01:00Z", actor: mallory, targets: [credentials],
                  outcome: ["result": "failure", "reason": "invalid-credentials"], country: "RU", city: "Moscow", ip: "203.0.113.9"),
            event("S4", "sign-in", "sign-in.evaluate", at: "2026-12-01T10:00:00Z", targets: [mfa], outcome: ["result": "timeout", "reason": "challenge-expired"]),
            event("S5", "user", "user.lockout", at: "2026-12-01T09:02:00Z", actor: ["type": "system", "id": "", "name": NSNull(), "email": NSNull()],
                  targets: [user("Bob Brown", "bob@kestrel.example")]),
            event("S6", "user", "user.suspend", at: "2026-12-01T11:00:00Z"),
        ])
        let result = try await callTool(OnePassword.adapter, "sign-in-attempts", "{}", on: service, in: onePassword)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("4 sign-in attempts from "), result.text)
        XCTAssertTrue(result.text.contains("to now: failure ×2, success ×1, timeout ×1. 1 lockout."), result.text)
        XCTAssertTrue(result.text.contains("\nWhy they failed: invalid-credentials ×2, challenge-expired ×1."), result.text)
        XCTAssertTrue(result.text.contains("\nWho failed most: bob@kestrel.example ×2, wendy@kestrel.example ×1."), result.text)
        XCTAssertTrue(result.text.contains("\nFrom: RU ×2, CA ×1."), result.text)
        XCTAssertTrue(result.text.contains("""
            \n- 2026-12-01T10:00:00Z Wendy Appleseed (wendy@kestrel.example): timeout (challenge-expired) at mfa, from Toronto, CA, 192.0.2.254, with 1Password Extension
            - 2026-12-01T09:02:00Z system locked out (user Bob Brown (bob@kestrel.example)), from Toronto, CA, 192.0.2.254, with 1Password Extension
            - 2026-12-01T09:01:00Z Bob Brown (bob@kestrel.example): failure (invalid-credentials) at credentials, from Moscow, RU, 203.0.113.9, with 1Password Extension
            """), result.text)
        XCTAssertFalse(result.text.contains("08:00:00Z"), "A success is counted, not listed")
        XCTAssertFalse(result.text.contains("user.suspend"), result.text)
        XCTAssertEqual(result.structured?["matched"] as? Int, 5)
        XCTAssertEqual((result.structured?["events"] as? [[String: Any]])?.count, 4)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests.last)["max_page_size"], "1000")

        // all lists successes too; an email keeps one person's.
        let bob = try await callTool(OnePassword.adapter, "sign-in-attempts", #"{"show":"all","email":"bob@kestrel.example","limit":1}"#, on: service, in: onePassword)
        XCTAssertTrue(bob.text.hasPrefix("2 sign-in attempts from "), bob.text)
        XCTAssertTrue(bob.text.contains(" by bob@kestrel.example: failure ×2. 1 lockout."), bob.text)
        XCTAssertTrue(bob.text.contains("\n- 2026-12-01T09:02:00Z system locked out"), bob.text)
        XCTAssertTrue(bob.text.hasSuffix("\n2 more not listed: raise limit, or ask for everything."), bob.text)
        checkRequests(service)
    }

    func testItemUsageKeepsOneVaultAndListsSensitiveUses() async throws {
        let service = FakeService()
        let finance: [String: Any] = ["type": "vault", "id": "f1nancevau1tid000000000000", "vault": ["id": "f1nancevau1tid000000000000", "type": "U", "type_description": "user-created"]]
        let other: [String: Any] = ["type": "vault", "id": "othervau1tid00000000000000"]
        let item: [String: Any] = ["type": "vault-item", "id": "f5b5s5n3vbf3zfh4vx5mzw6zly", "vault_item": ["id": "f5b5s5n3vbf3zfh4vx5mzw6zly"]]
        service.answers[path] = try page([
            event("I1", "vault-item-usage", "vault-item.fill", at: "2026-12-02T08:00:00Z", targets: [item, finance]),
            event("I2", "vault-item-usage", "vault-item.concealed-field.reveal", at: "2026-12-02T09:00:00Z", targets: [item, finance]),
            event("I3", "vault-item-usage", "vault-item.export", at: "2026-12-02T10:00:00Z", targets: [item, other]),
            event("I4", "vault", "vault.access.grant", at: "2026-12-02T11:00:00Z", targets: [finance]),
        ])
        let result = try await callTool(OnePassword.adapter, "item-usage", #"{"vault":"F1NANCEVAU1TID000000000000","show":"sensitive"}"#, on: service, in: onePassword)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 item uses from "), result.text)
        XCTAssertTrue(result.text.contains(" in vault f1nancevau1tid000000000000: vault-item.concealed-field.reveal ×1, vault-item.fill ×1."), result.text)
        XCTAssertTrue(result.text.contains("\nBy person: wendy@kestrel.example ×2. 1 sensitive"), result.text)
        XCTAssertTrue(result.text.contains("\n- 2026-12-02T09:00:00Z vault-item.concealed-field.reveal by Wendy Appleseed (wendy@kestrel.example): vault-item f5b5s5n3vbf3zfh4vx5mzw6zly, vault f1nancevau1tid000000000000, from Toronto, CA, 192.0.2.254, with 1Password Extension"), result.text)
        XCTAssertFalse(result.text.contains("2026-12-02T08:00:00Z") || result.text.contains("vault-item.export") || result.text.contains("vault.access.grant"), result.text)
        checkRequests(service)

        let all = try await callTool(OnePassword.adapter, "item-usage", #"{"email":"nobody@kestrel.example"}"#, on: service, in: onePassword)
        XCTAssertFalse(all.isError, all.text)
        XCTAssertTrue(all.text.hasPrefix("0 item uses from "), all.text)
        XCTAssertTrue(all.text.hasSuffix(" by nobody@kestrel.example."), all.text)
        checkRequests(service)
    }

    func testAReadStopsAfterTwentyPagesAndSaysWhereToGoOn() async throws {
        let service = FakeService()
        service.sequences[path] = try (1...21).map { number in
            try page([event("P\(number)", "user", "user.update", at: String(format: "2026-11-%02dT10:00:00Z", number))], next: "page\(number + 1)")
        }
        let result = try await callTool(OnePassword.adapter, "admin-changes", #"{"area":"people","limit":1}"#, on: service, in: onePassword)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(service.requests.count, 20)
        XCTAssertTrue(result.text.hasPrefix("20 changes in people"), result.text)
        XCTAssertTrue(result.text.contains("\n- 2026-11-20T10:00:00Z user.update"), "Newest first: \(result.text)")
        XCTAssertTrue(result.text.hasSuffix("\nPion read the first 20 events stored in this period, up to 2026-11-20T10:00:00Z. For the rest, ask again with since 2026-11-20T09:59:59Z; it starts a second early so nothing is missed, and may repeat a few events."), result.text)
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        checkRequests(service)
    }

    func testCheckAccessNamesTheAccountOrSaysWhatToChange() async throws {
        let service = FakeService()
        service.answers[path] = try page([event("C1", "report", "report.view", at: "2026-12-08T09:00:00Z")])
        let result = try await callTool(OnePassword.adapter, "check-access", "{}", on: service, in: onePassword)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("✓ Token and audit events: audit events can be read; the newest of the last hour is report.view at 2026-12-08T09:00:00Z"), result.text)
        XCTAssertTrue(result.text.contains("· The application reads Kestrel (VZSYVT2LGHTBWBQGUJAIZVRABM)."), result.text)
        XCTAssertTrue(result.text.contains("has View audit events alone."), result.text)
        XCTAssertEqual(queryItems(service.requests.last), ["max_page_size": "1"])
        checkRequests(service)

        service.answers[path] = try page([])
        let quiet = try await callTool(OnePassword.adapter, "check-access", "{}", on: service, in: onePassword)
        XCTAssertTrue(quiet.text.hasPrefix("✓ Token and audit events: audit events can be read; none was stored in the last hour"), quiet.text)

        let rejected = try contract.openAPIResponse("GET", path, status: 401, ["code": "unauthenticated", "message": "invalid access token"])
        service.answers[path] = (401, rejected)
        let refused = try await callTool(OnePassword.adapter, "check-access", "{}", on: service, in: onePassword)
        XCTAssertTrue(refused.text.hasPrefix("✗ Token and audit events: 1Password did not accept the token"), refused.text)
        XCTAssertTrue(refused.text.contains("(it said: invalid access token)"), refused.text)
        XCTAssertFalse(refused.text.contains("· The application reads"), refused.text)

        let denied = try contract.openAPIResponse("GET", path, status: 403, ["code": "permission_denied", "message": "missing scope"])
        service.answers[path] = (403, denied)
        let forbidden = try await callTool(OnePassword.adapter, "check-access", "{}", on: service, in: onePassword)
        XCTAssertTrue(forbidden.text.hasPrefix("✗ Token and audit events: the application may not read audit events: it lacks the View audit events scope (`audit-events.view`)"), forbidden.text)
        checkRequests(service)
    }

    func testInputsAreCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, arguments, reason) in [
            ("admin-changes", #"{"since":"\#(daysAgo(121))"}"#, "1Password keeps events for 120 days"),
            ("admin-changes", #"{"since":"\#(daysAgo(2))","until":"\#(daysAgo(3))"}"#, "until must come after since"),
            ("admin-changes", #"{"since":"last week"}"#, "ISO 8601"),
            ("admin-changes", #"{"area":"billing"}"#, "area is one of people, access, settings, all"),
            ("admin-changes", #"{"action":"user suspend"}"#, "Give an action as 1Password names it"),
            ("sign-in-attempts", #"{"email":"bob"}"#, "not an email address"),
            ("sign-in-attempts", #"{"show":"success"}"#, "show is one of failed, all"),
            ("item-usage", #"{"limit":500}"#, "between 1 and 200"),
            ("item-usage", #"{"vault":"a\"b"}"#, "without quotes"),
        ] {
            let result = try await callTool(OnePassword.adapter, tool, arguments, on: service, in: onePassword)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
            XCTAssertTrue(result.text.contains(reason), "\(tool) \(arguments): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    /// The document must refuse what 1Password does not take, or the checks above prove nothing: the legacy API's
    /// names and shapes above all.
    func testTheContractCatchesWrongNamesAndShapes() throws {
        func request(_ method: String, _ address: String) -> URLRequest {
            var request = URLRequest(url: URL(string: "https://api.1password.com" + address)!)
            request.httpMethod = method
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("GET", path + "?max_page_size=1000&start_time=2026-11-01T00:00:00Z")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", path + "?limit=100")), "The legacy limit")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", path + "?max_page_size=5000")), "Above 1000")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", path + "?page_token=")), "An empty page token")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/api/v2/auditevents")), "The legacy endpoint")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/v3/accounts/-/auditevents")), "A wrong path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", path)), "No such method")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", path, ["items": [], "cursor": "x", "has_more": false]), "The legacy page")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", path, ["results": [["uuid": "E1", "timestamp": "2026-12-01T10:00:00Z"]]]), "The legacy event")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", path, ["results": [["targets": [["type": "vault"]]]]]), "A target without its id")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", path, ["results": [["actor": ["login": "wendy"]]]]), "An undocumented actor field")
    }
}
