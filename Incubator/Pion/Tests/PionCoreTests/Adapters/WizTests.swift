// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

final class WizTests: XCTestCase {
    private let wiz = try! Wiz.preset.makeConnection(name: "Wiz", values: ["region": "us17"])

    func testATenantGetsWizAPITokensAndItsRegionsAddress() {
        XCTAssertEqual(wiz.endpoint.absoluteString, "https://api.us17.app.wiz.io/graphql")
        XCTAssertEqual(wiz.clientCredentials?.tokenEndpoint.absoluteString, "https://auth.app.wiz.io/oauth/token")
        XCTAssertEqual(wiz.clientCredentials?.parameters, ["audience": "wiz-api"])
        XCTAssertNotNil(PionAdapters.all["wiz"])
    }

    func testIssuesBySeverityAndStatus() async throws {
        let service = FakeService()
        service.answers["/graphql"] = (200, #"{"data":{"issues":{"nodes":[{"id":"i1","severity":"CRITICAL","status":"OPEN","createdAt":"2026-11-14T07:00:00Z","sourceRule":{"name":"Publicly exposed VM with a critical vulnerability"},"entitySnapshot":{"name":"web-01","type":"VIRTUAL_MACHINE","cloudPlatform":"AWS","subscriptionName":"prod"}}]}}}"#)
        let issues = try await callTool(Wiz.adapter, "issues", #"{"severities":["CRITICAL","HIGH"],"statuses":["OPEN"],"limit":20}"#, on: service, in: wiz)
        XCTAssertFalse(issues.isError, issues.text)
        XCTAssertTrue(issues.text.contains("web-01"), issues.text)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: service.requests.first?.httpBody ?? Data()) as? [String: Any])
        let variables = try XCTUnwrap(body["variables"] as? [String: Any])
        XCTAssertEqual(variables["first"] as? Int, 20)
        let filter = try XCTUnwrap(variables["filterBy"] as? [String: [String]])
        XCTAssertEqual(filter, ["severity": ["CRITICAL", "HIGH"], "status": ["OPEN"]])
    }

    /// A list that fills its limit looks like the whole answer unless it says more match.
    func testIssuesSayWhenMoreMatchThanTheyGive() async throws {
        func issues(more: Bool) async throws -> AdapterResult {
            let service = FakeService(), nodes = (0..<3).map { #"{"id":"i\#($0)","severity":"HIGH","status":"OPEN"}"# }.joined(separator: ",")
            service.answers["/graphql"] = (200, #"{"data":{"issues":{"nodes":[\#(nodes)],"pageInfo":{"hasNextPage":\#(more),"endCursor":"c3"}}}}"#)
            return try await callTool(Wiz.adapter, "issues", #"{"limit":3}"#, on: service, in: wiz)
        }
        let more = try await issues(more: true), all = try await issues(more: false)
        XCTAssertTrue(more.text.contains("More than these 3 match"), more.text)
        XCTAssertEqual((more.structured?["issues"] as? [Any])?.count, 3, "no more than asked for")
        XCTAssertEqual(more.structured?["complete"] as? Bool, false)
        XCTAssertFalse(all.text.contains("More than"), all.text)
        XCTAssertEqual(all.structured?["complete"] as? Bool, true)
    }

    func testAReadQueryRunsAndChangesAreRefused() async throws {
        let service = FakeService()
        service.answers["/graphql"] = (200, #"{"data":{"cloudResources":{"nodes":[{"name":"web-01"}]}}}"#)
        let read = try await callTool(Wiz.adapter, "query", #"{"query":"query { cloudResources(first: 1) { nodes { name } } }"}"#, on: service, in: wiz)
        XCTAssertFalse(read.isError, read.text)
        XCTAssertTrue(read.text.contains("web-01"), read.text)
        for query in ["mutation { deleteIssue(id: \\\"i1\\\") { id } }", "  subscription { x }", "{ a } mutation { b }", ""] {
            let refused = try await callTool(Wiz.adapter, "query", #"{"query":"\#(query)"}"#, on: service, in: wiz)
            XCTAssertTrue(refused.isError, query)
        }
        XCTAssertEqual(service.requests.count, 1)
    }

    func testItsTriggerFindsOpenHighAndCriticalIssuesSinceATime() async throws {
        let service = FakeService()
        service.answers["/graphql"] = (200, #"{"data":{"issues":{"nodes":[{"id":"i2","createdAt":"2026-11-19T09:14:00.123Z"},{"id":"i1","createdAt":"2026-11-19T09:11:00Z"}]}}}"#)
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-19T09:00:00Z"))
        let issues = try await Wiz.adapter.alerts(since: since, connection: wiz, access: service)
        XCTAssertEqual(issues.map(\.id), ["i2", "i1"])
        func variables(_ request: URLRequest?) throws -> [String: Any] {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request?.httpBody ?? Data()) as? [String: Any])
            return try XCTUnwrap(body["variables"] as? [String: Any])
        }
        let sent = try variables(service.requests.last)
        let filter = try XCTUnwrap(sent["filterBy"] as? [String: Any])
        XCTAssertEqual(filter["severity"] as? [String], ["CRITICAL", "HIGH"])
        XCTAssertEqual(filter["status"] as? [String], ["OPEN", "IN_PROGRESS"])
        XCTAssertEqual((filter["createdAt"] as? [String: String])?["after"], "2026-11-19T09:00:00Z")
        XCTAssertEqual(sent["first"] as? Int, ServiceAlert.most)
        XCTAssertEqual(Wiz.adapter.watchedTool, "issues")

        // The window a wake names can be read back with the issues operation.
        _ = try await callTool(Wiz.adapter, "issues", #"{"since":"2026-11-19T09:00:00Z"}"#, on: service, in: wiz)
        XCTAssertEqual(((try variables(service.requests.last)["filterBy"] as? [String: Any])?["createdAt"] as? [String: String])?["after"], "2026-11-19T09:00:00Z")
    }

    func testCheckAccessTriesEachScopeWithOneItem() async throws {
        let service = FakeService()
        service.sequences["/graphql"] = [(200, #"{"data":{"issuesV2":{"nodes":[{"id":"i1"}]}}}"#),
                                         (200, #"{"data":null,"errors":[{"message":"Unauthorized: missing scope read:resources","extensions":{"code":"UNAUTHORIZED"}}]}"#)]
        let access = try await callTool(Wiz.adapter, "check-access", "{}", on: service, in: wiz)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("Wiz data center us17"), access.text)
        XCTAssertTrue(access.text.contains("✓ Issues (read:issues)"), access.text)
        XCTAssertTrue(access.text.contains("✗ Cloud resources (read:resources): Wiz refused it (it said: Unauthorized: missing scope read:resources): give the service account read:resources."), access.text)
        let first = try JSONSerialization.jsonObject(with: try XCTUnwrap(service.requests.first?.httpBody)) as? [String: Any]
        XCTAssertEqual(first?["query"] as? String, "query { issuesV2(first: 1) { nodes { id } } }")
    }

    func testCheckAccessSaysWhatToChangeWhenWizRefusesTheToken() async throws {
        let service = FakeService()
        service.answers["/graphql"] = (401, #"{"message":"unauthorized"}"#)
        let access = try await callTool(Wiz.adapter, "check-access", "{}", on: service, in: wiz)
        XCTAssertTrue(access.text.contains("✗ Issues (read:issues): Wiz did not accept the service account's token"), access.text)
        XCTAssertTrue(access.text.contains("data center"), access.text)
    }
}
