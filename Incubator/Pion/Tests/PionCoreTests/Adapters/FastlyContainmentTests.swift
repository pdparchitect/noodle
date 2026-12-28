// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

final class FastlyContainmentTests: XCTestCase {
    private let fc = try! Fastly.containment.makeConnection(name: "Fastly Containment — Kestrel")
    private let reason = "Credential stuffing against /login, INV-42"
    private let entries = "/service/svc1/acl/acl1/entries"

    override func setUp() {
        super.setUp()
        Fastly.keepContainmentRecords(at: nil)
    }

    private func call(_ tool: String, _ arguments: String, _ service: FakeService) async throws -> AdapterResult {
        try await Vercel.$pauses.withValue([0, 0]) {
            try await Vercel.$pause.withValue({ _ in }) { try await callTool(Fastly.containmentAdapter, tool, arguments, on: service, in: fc) }
        }
    }

    private func changes(_ service: FakeService) -> [URLRequest] { service.requests.filter { $0.httpMethod != "GET" } }

    /// A service with version 4 active and 3 before it, serving an ACL named pion_blocklist.
    private func fastly(acls: String = #"[{"id":"acl1","name":"pion_blocklist"}]"#) -> FakeService {
        let service = FakeService()
        FastlyTests.account(service)
        service.answers["/service/svc1"] = (200, #"{"id":"svc1","name":"www"}"#)
        service.answers["/service/search"] = (200, #"{"id":"svc1","name":"www"}"#)
        service.answers["/service/svc1/details"] = (200, #"{"id":"svc1","name":"www","active_version":{"number":4},"versions":[{"number":3},{"number":4,"active":true}]}"#)
        service.answers["/service/svc1/version/4/acl"] = (200, acls)
        service.answers[entries] = (200, "[]")
        return service
    }

    func testEveryActionIsHeldForApproval() async throws {
        XCTAssertNil(Fastly.containmentAdapter.watchedTool)
        let listed = try JSONSerialization.jsonObject(with: try await Fastly.containmentAdapter.tools(for: fc)) as! [String: Any]
        for tool in try XCTUnwrap(listed["tools"] as? [[String: Any]]) {
            let name = tool["name"] as! String, hints = tool["annotations"] as! [String: Any]
            if ["service", "check-access"].contains(name) {
                XCTAssertEqual(hints["readOnlyHint"] as? Bool, true, name)
            } else {
                XCTAssertEqual(hints["destructiveHint"] as? Bool, true, "\(name) must be held for approval")
            }
        }
    }

    /// A block adds one entry to the ACL the VCL denies, as a form, keeps Pion's record of it, and reads it back.
    func testBlockIPAddsAnACLEntryAndKeepsARecord() async throws {
        let service = fastly()
        service.answers["/service/svc1/acl/acl1/entry"] = (200, #"{"id":"ent1","ip":"203.0.113.0","subnet":"24"}"#)
        service.answers["/service/svc1/acl/acl1/entry/ent1"] = (200, #"{"id":"ent1","ip":"203.0.113.0","subnet":"24","negated":"0"}"#)
        let result = try await call("block-ip", #"{"service":"www","ip":"203.0.113.0/24","reason":"\#(reason)"}"#, service)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("Blocked 203.0.113.0/24 on www: entry ent1 in pion_blocklist"), result.text)
        let post = try XCTUnwrap(changes(service).first)
        XCTAssertEqual(changes(service).count, 1)
        XCTAssertEqual(post.url?.path, "/service/svc1/acl/acl1/entry")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let form = formItems(post)
        XCTAssertEqual(form["ip"], "203.0.113.0")
        XCTAssertEqual(form["subnet"], "24")
        XCTAssertEqual(form["negated"], "0")
        XCTAssertEqual(form["comment"], "Pion, after the champion's approval: " + reason)
        let key = try ContainmentRecords<Fastly.Owned>.key(ServiceClient(base: fc.endpoint, access: service, account: fc.id), "cust1")
        XCTAssertEqual(Fastly.records.first(key) { $0.id == "ent1" }?.scope, "svc1/acl1")
    }

    func testBlockIPRefusesWithoutTheACLOrWhatIsAlreadyBlocked() async throws {
        let bare = fastly(acls: "[]")
        let missing = try await call("block-ip", #"{"service":"svc1","ip":"203.0.113.7","reason":"\#(reason)"}"#, bare)
        XCTAssertTrue(missing.isError && missing.text.contains("has no ACL pion_blocklist"), missing.text)
        XCTAssertTrue(changes(bare).isEmpty)
        let blocked = fastly()
        blocked.answers[entries] = (200, #"[{"id":"ent0","ip":"203.0.113.7","negated":"0"}]"#)
        let again = try await call("block-ip", #"{"service":"svc1","ip":"203.0.113.7","reason":"\#(reason)"}"#, blocked)
        XCTAssertTrue(again.isError && again.text.contains("already in pion_blocklist"), again.text)
        let wide = try await call("block-ip", #"{"service":"svc1","ip":"10.0.0.0/4","reason":"\#(reason)"}"#, blocked)
        XCTAssertTrue(wide.isError && wide.text.contains("prefix length"), wide.text)
        XCTAssertTrue(changes(blocked).isEmpty)
    }

    /// Pion removes only an entry it made, and only while it still blocks what it was made to.
    func testUnblockRemovesOnlyWhatPionMade() async throws {
        let service = fastly()
        let unknown = try await call("unblock", #"{"service":"svc1","entry":"someone"}"#, service)
        XCTAssertTrue(unknown.isError && unknown.text.contains("no record of making entry someone"), unknown.text)
        service.answers["/service/svc1/acl/acl1/entry"] = (200, #"{"id":"ent1"}"#)
        service.answers["/service/svc1/acl/acl1/entry/ent1"] = (200, #"{"id":"ent1","ip":"203.0.113.7"}"#)
        let made = try await call("block-ip", #"{"service":"svc1","ip":"203.0.113.7","reason":"\#(reason)"}"#, service)
        XCTAssertFalse(made.isError, made.text)
        service.answers["/service/svc1/acl/acl1/entry/ent1"] = (200, #"{"id":"ent1","ip":"198.51.100.1"}"#)
        let changed = try await call("unblock", #"{"service":"svc1","entry":"ent1"}"#, service)
        XCTAssertTrue(changed.isError && changed.text.contains("someone changed it"), changed.text)
        service.sequences["/service/svc1/acl/acl1/entry/ent1"] = [(200, #"{"id":"ent1","ip":"203.0.113.7"}"#), (200, "{}"), (404, #"{"msg":"Record not found"}"#)]
        let removed = try await call("unblock", #"{"service":"svc1","entry":"ent1"}"#, service)
        XCTAssertFalse(removed.isError, removed.text)
        XCTAssertEqual(changes(service).last?.httpMethod, "DELETE")
        XCTAssertTrue(removed.text.contains("Unblocked 203.0.113.7 on www"), removed.text)
    }

    func testPurgeIsSoftForAURLOrKeyAndNeverForEverything() async throws {
        let service = fastly()
        service.answers["/purge/www.example.com/assets/app.js"] = (200, #"{"status":"ok","id":"p1"}"#)
        let url = try await call("purge", #"{"url":"https://www.example.com/assets/app.js"}"#, service)
        XCTAssertFalse(url.isError, url.text)
        XCTAssertEqual(changes(service).last?.value(forHTTPHeaderField: "Fastly-Soft-Purge"), "1")
        service.answers["/service/svc1/purge_all"] = (200, #"{"status":"ok"}"#)
        let all = try await call("purge", #"{"service":"svc1","all":true,"soft":true}"#, service)
        XCTAssertFalse(all.isError, all.text)
        XCTAssertNil(changes(service).last?.value(forHTTPHeaderField: "Fastly-Soft-Purge"))
        let both = try await call("purge", #"{"service":"svc1","all":true,"key":"home"}"#, service)
        XCTAssertTrue(both.isError && both.text.contains("exactly one"), both.text)
        let query = try await call("purge", #"{"url":"https://www.example.com/?q=1"}"#, service)
        XCTAssertTrue(query.isError, query.text)
        XCTAssertEqual(changes(service).count, 2)
    }

    func testRollbackActivatesAnEarlierVersionAndSaysHowToUndoIt() async throws {
        let service = fastly()
        let active = try await call("rollback", #"{"service":"svc1","version":4}"#, service)
        XCTAssertTrue(active.isError && active.text.contains("already active"), active.text)
        service.answers["/service/svc1/version/3/activate"] = (200, #"{"number":3,"active":true}"#)
        service.sequences["/service/svc1/details"] = [(200, #"{"id":"svc1","active_version":{"number":4},"versions":[{"number":3},{"number":4}]}"#),
                                                     (200, #"{"id":"svc1","active_version":{"number":3}}"#)]
        let result = try await call("rollback", #"{"service":"svc1","version":3}"#, service)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(changes(service).last?.httpMethod, "PUT")
        XCTAssertTrue(result.text.contains("now serves version 3, in place of 4; activate 4 again to undo it"), result.text)
    }

    /// Pion never revokes its own token, and an ID that is no user's token is looked for among automation tokens.
    func testRevokeTokenSparesItsOwnAndFindsAutomationTokens() async throws {
        let service = fastly()
        service.answers["/tokens/self"] = (200, #"{"id":"mine"}"#)
        let own = try await call("revoke-token", #"{"token":"mine"}"#, service)
        XCTAssertTrue(own.isError && own.text.contains("this tool's own token"), own.text)
        // Read first, then the revocation, then read back gone.
        service.sequences["/automation-tokens/a1"] = [(200, #"{"id":"a1","name":"deploy"}"#), (204, ""), (404, "{}")]
        let result = try await call("revoke-token", #"{"token":"a1"}"#, service)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(changes(service).map { "\($0.httpMethod!) \($0.url!.path)" }, ["DELETE /automation-tokens/a1"])
        XCTAssertTrue(result.text.contains("Revoked automation token deploy"), result.text)
    }

    func testWAFBlockSendsAnExpiringBlockRule() async throws {
        let service = fastly()
        service.answers["/ngwaf/v1/workspaces"] = (200, #"{"data":[{"id":"ws1","name":"Production","mode":"log"}]}"#)
        service.answers["/ngwaf/v1/workspaces/ws1/rules"] = (200, #"{"id":"r1"}"#)
        service.answers["/ngwaf/v1/workspaces/ws1/rules/r1"] = (200, #"{"id":"r1"}"#)
        let result = try await call("waf-block-ip", #"{"workspace":"Production","ip":"203.0.113.7","hours":2,"reason":"\#(reason)"}"#, service)
        XCTAssertFalse(result.isError, result.text)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(changes(service).first?.httpBody)) as? [String: Any])
        XCTAssertEqual(body["type"] as? String, "request")
        XCTAssertEqual((body["actions"] as? [[String: Any]])?.first?["type"] as? String, "block")
        XCTAssertEqual((body["conditions"] as? [[String: Any]])?.first?["value"] as? String, "203.0.113.7")
        XCTAssertNotNil(body["expires_at"])
        let mode = try await call("set-waf-mode", #"{"workspace":"ws1","mode":"log"}"#, service)
        XCTAssertTrue(mode.isError && mode.text.contains("already in log mode"), mode.text)
    }
}
