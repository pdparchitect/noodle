// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// Every tool's usual limits keep an ordinary answer short, and none may keep an agent from the rest: a call that gives
/// `everything`, as a script's calls do by themselves, reads and lists all there is.
final class EverythingTests: XCTestCase {
    /// An operation that lists up to a number the bot may raise stops somewhere, so it offers everything too.
    func testEveryReadWithALimitOffersEverything() async throws {
        let connection = try ToolConnection(name: "Any", endpoint: URL(string: "https://service.example/v1")!, adapter: "any")
        var missing: [String] = []
        for (name, adapter) in PionAdapters.all.sorted(by: { $0.key < $1.key }) {
            let data = try await adapter.tools(for: connection)
            let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
            for tool in tools {
                let properties = (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
                if properties["limit"] != nil, properties["everything"] == nil { missing.append("\(name) \(tool["name"] as? String ?? "?")") }
            }
        }
        XCTAssertEqual(missing, [])
    }

    /// A service that answers each request as `answer` says, by how many came before it.
    private final class Pages: ServiceAccess, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requests: [URLRequest] = []
        private let answer: @Sendable (URLRequest, Int) -> (status: Int, body: String, headers: [String: String])

        init(_ answer: @escaping @Sendable (URLRequest, Int) -> (Int, String, [String: String])) { self.answer = answer }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let before = lock.withLock { requests.append(request); return requests.count - 1 }
            let (status, body, headers) = answer(request, before)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    private func run(_ adapter: OperationAdapter, _ tool: String, _ arguments: [String: Any], on service: Pages, in connection: ToolConnection) async throws -> AdapterResult {
        let data = try await adapter.run(tool, arguments: JSONSerialization.data(withJSONObject: arguments), connection: connection, access: service)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return AdapterResult(text: ((result["content"] as? [[String: Any]])?.first?["text"]) as? String ?? "",
                             isError: result["isError"] as? Bool ?? false, structured: result["structuredContent"] as? [String: Any])
    }

    private static func list(_ item: String, _ count: Int) -> String { "[" + Array(repeating: item, count: count).joined(separator: ",") + "]" }

    /// A number a request gives in its query or its JSON body.
    private static func number(_ request: URLRequest, _ name: String) -> Int {
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
        return queryItems(request)[name].flatMap { Int($0) } ?? body?[name] as? Int ?? 0
    }

    /// Lifting a limit is for Pion's own count: a service is only ever asked for a page of a size it gives.
    func testNoServiceIsAskedForAnEndlessPage() async throws {
        let connection = try ToolConnection(name: "Any", endpoint: URL(string: "https://service.example/v1")!, adapter: "any")
        var asked = 0
        for (name, adapter) in PionAdapters.all {
            guard let adapter = adapter as? OperationAdapter else { continue }
            let data = try await adapter.tools(for: connection)
            let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
            for tool in tools {
                let schema = tool["inputSchema"] as? [String: Any], properties = schema?["properties"] as? [String: Any] ?? [:]
                guard let title = tool["name"] as? String, properties["everything"] != nil, (schema?["required"] as? [String] ?? []).isEmpty else { continue }
                for body in ["{}", "[]", ""] {
                    let service = Pages { _, _ in (body.isEmpty ? 404 : 200, body, [:]) }
                    _ = try? await run(adapter, title, ["everything": true], on: service, in: connection)
                    asked += service.requests.count
                    for request in service.requests {
                        let said = (request.url?.absoluteString ?? "") + (String(data: request.httpBody ?? Data(), encoding: .utf8) ?? "")
                        // The number itself, and those a page's size may make of it.
                        XCTAssertNil(said.range(of: #"(?<!\d)(1000000\d{3}|999999\d{3})(?!\d)"#, options: .regularExpression), "\(name) \(title): \(said.prefix(300))")
                    }
                }
            }
        }
        XCTAssertGreaterThan(asked, 200)
    }

    /// A read the service pages by cursor is one page as a rule, with the cursor to go on from, and is followed to its
    /// end when everything is asked for.
    func testListsPagedByCursorAreFollowedToTheirEnd() async throws {
        struct Case { let adapter: OperationAdapter, tool: String, connection: ToolConnection, list: String, page: @Sendable (URLRequest, Int) -> (Int, String, [String: String]) }
        // Three pages of two.
        let cases = [
            Case(adapter: Linear.adapter, tool: "teams", connection: try Linear.preset.makeConnection(name: "Linear"), list: "teams") { _, page in
                (200, #"{"data":{"teams":{"nodes":\#(Self.list(#"{"id":"t","key":"ENG"}"#, 2)),"pageInfo":{"hasNextPage":\#(page < 2),"endCursor":"c\#(page)"}}}}"#, [:])
            },
            Case(adapter: Sentry.adapter, tool: "projects", connection: try Sentry.server.makeConnection(name: "Sentry", values: [
                "host": "sentry.kestrel.example", "org": "sentry", "clientID": String(repeating: "a", count: 64)]), list: "projects") { _, page in
                (200, Self.list(#"{"id":"1","slug":"web"}"#, 2),
                 ["Link": #"<https://sentry.kestrel.example/>; rel="previous"; results="true"; cursor="p", <https://sentry.kestrel.example/>; rel="next"; results="\#(page < 2)"; cursor="c\#(page)""#])
            },
            Case(adapter: URLScan.adapter, tool: "search", connection: try URLScan.preset.makeConnection(name: "urlscan"), list: "scans") { _, page in
                (200, #"{"total":6,"has_more":\#(page < 2),"results":\#(Self.list(#"{"_id":"u","sort":[1763051400000,"c\#(page)"]}"#, 2))}"#, [:])
            },
            Case(adapter: Wiz.adapter, tool: "issues", connection: try Wiz.preset.makeConnection(name: "Wiz", values: ["region": "us17"]), list: "issues") { _, page in
                (200, #"{"data":{"issues":{"nodes":\#(Self.list(#"{"id":"i"}"#, 2)),"pageInfo":{"hasNextPage":\#(page < 2),"endCursor":"c\#(page)"}}}}"#, [:])
            },
            Case(adapter: Drata.adapter, tool: "vendors", connection: try Drata.preset.makeConnection(name: "Drata", values: ["region": "public-api.drata.com"]),
                 list: "vendors") { _, page in
                (200, #"{"data":\#(Self.list(#"{"id":1,"name":"Acme"}"#, 2)),"pagination":{"cursor":\#(page < 2 ? "\"c\(page)\"" : "null"),"totalCount":6}}"#, [:])
            },
        ]
        for item in cases {
            let arguments: [String: Any] = item.tool == "search" ? ["query": "domain:kestrel.example"] : [:]
            let whole = Pages(item.page)
            let all = try await run(item.adapter, item.tool, arguments.merging(["everything": true]) { $1 }, on: whole, in: item.connection)
            XCTAssertEqual((all.structured?[item.list] as? [Any])?.count, 6, "\(item.tool): \(all.text.prefix(300))")
            XCTAssertEqual(whole.requests.count, 3, item.tool)
            // Each page is asked for from where the one before ended.
            for (page, request) in whole.requests.enumerated() {
                let said = (request.url?.query?.removingPercentEncoding ?? "") + (String(data: request.httpBody ?? Data(), encoding: .utf8) ?? "")
                XCTAssertEqual(said.contains("c\(page - 1)"), page > 0, "\(item.tool) page \(page): \(said.suffix(300))")
            }
            let few = Pages(item.page)
            let usual = try await run(item.adapter, item.tool, arguments.merging(["limit": 2]) { $1 }, on: few, in: item.connection)
            if item.tool != "projects" {
                XCTAssertEqual((usual.structured?[item.list] as? [Any])?.count, 2, "\(item.tool): \(usual.text.prefix(300))")
                XCTAssertEqual(few.requests.count, 1, item.tool)
            }
        }
    }

    /// The same of lists paged by how many to skip, each asked for in pages of the size its service gives.
    func testListsPagedByOffsetAreReadToTheirEnd() async throws {
        struct Case: Sendable {
            let adapter: OperationAdapter, tool: String, arguments: [String: String], connection: ToolConnection, list: String
            let total: Int, size: Int, sizeName: String, skipName: String
            let body: @Sendable (_ count: Int, _ total: Int) -> (String, [String: String])
        }
        let cases = [
            Case(adapter: NVD.adapter, tool: "recent", arguments: ["keyword": "grafana"], connection: try NVD.preset.makeConnection(name: "NVD"), list: "cves",
                 total: 4_100, size: 2_000, sizeName: "resultsPerPage", skipName: "startIndex") { count, total in
                (#"{"totalResults":\#(total),"vulnerabilities":\#(Self.list(#"{"cve":{"id":"CVE-2026-1"}}"#, count))}"#, [:])
            },
            Case(adapter: Opsgenie.adapter, tool: "users", arguments: [:], connection: try Opsgenie.preset.makeConnection(name: "Opsgenie", values: ["region": "api.opsgenie.com"]),
                 list: "users", total: 250, size: 100, sizeName: "limit", skipName: "offset") { count, total in
                (#"{"data":\#(Self.list(#"{"id":"u"}"#, count)),"totalCount":\#(total)}"#, [:])
            },
            // ServiceNow drops what the user may not read after paging, so a short page is not the last.
            Case(adapter: ServiceNow.adapter, tool: "incidents", arguments: [:], connection: try ServiceNow.preset.makeConnection(name: "ServiceNow", values: ["instance": "kestrel.service-now.com"]),
                 list: "incidents", total: 2_400, size: 1_000, sizeName: "sysparm_limit", skipName: "sysparm_offset") { count, total in
                (#"{"result":\#(Self.list(#"{"number":{"value":"INC1","display_value":"INC1"}}"#, count))}"#, ["X-Total-Count": String(total)])
            },
            Case(adapter: HuntIO.adapter, tool: "threat-actors", arguments: ["query": "bear"], connection: try HuntIO.preset.makeConnection(name: "Hunt.io"), list: "actors",
                 total: 23, size: 10, sizeName: "limit", skipName: "offset") { count, total in
                (#"{"ok":true,"data":{"ok":true,"total":\#(total),"rows":\#(Self.list(#"{"name":"APT28"}"#, count))}}"#, [:])
            },
        ]
        for item in cases {
            let service = Pages { request, _ in
                let size = Self.number(request, item.sizeName), (body, headers) = item.body(max(0, min(size, item.total - Self.number(request, item.skipName))), item.total)
                return (200, body, headers)
            }
            let all = try await run(item.adapter, item.tool, (item.arguments as [String: Any]).merging(["everything": true]) { $1 }, on: service, in: item.connection)
            XCTAssertEqual((all.structured?[item.list] as? [Any])?.count, item.total, "\(item.tool): \(all.text.prefix(300))")
            XCTAssertEqual(service.requests.map { Self.number($0, item.skipName) }, stride(from: 0, to: item.total, by: item.size).map { $0 }, item.tool)
            XCTAssertEqual(Set(service.requests.map { Self.number($0, item.sizeName) }), [item.size], item.tool)
        }
    }

    /// A Sumo Logic search holds far more than the first 100 it reads as a rule.
    func testASumoLogicSearchIsReadToItsEnd() async throws {
        let sumo = try SumoLogic.preset.makeConnection(name: "Sumo Logic", values: ["deployment": "api.eu.sumologic.com"])
        let service = Pages { request, _ in
            let path = request.url!.path
            if path.hasSuffix("/jobs") { return (202, #"{"id":"J1"}"#, [:]) }
            if path.hasSuffix("/J1") { return (200, #"{"state":"DONE GATHERING RESULTS","messageCount":12000,"recordCount":0}"#, [:]) }
            let query = queryItems(request), left = 12_000 - Int(query["offset"]!)!
            let rows = Array(repeating: #"{"map":{"src_ip":"203.0.113.77"}}"#, count: min(Int(query["limit"]!)!, left)).joined(separator: ",")
            return (200, #"{"fields":[{"name":"src_ip"}],"messages":[\#(rows)]}"#, [:])
        }
        let all = try await run(SumoLogic.adapter, "search", ["query": "error", "everything": true], on: service, in: sumo)
        XCTAssertEqual((all.structured?["rows"] as? [Any])?.count, 12_000, String(all.text.prefix(300)))
        XCTAssertEqual(all.structured?["complete"] as? Bool, true)
        XCTAssertEqual(service.requests.filter { $0.url!.path.hasSuffix("messages") }.map { queryItems($0)["offset"] }, ["0", "10000"])
    }
}
