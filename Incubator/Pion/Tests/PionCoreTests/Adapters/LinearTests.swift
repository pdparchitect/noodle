// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CoreFoundation
import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Linear's published GraphQL schema, pinned and trimmed to what the tool uses, and the checks made with it: every
/// field a query selects and every argument it passes exist with those types, the variables sent fit their declared
/// types, none of them is one Linear has deprecated, and a stand-in answer has exactly the fields the query asks for,
/// typed as the schema says.
private struct LinearSchema {
    struct Field { let type: String; let args: [String: String]; let deprecated: String? }
    struct Kind { let kind: String; let fields: [String: Field]; let values: [String] }
    struct Violation: Error, CustomStringConvertible { let description: String; init(_ description: String) { self.description = description } }

    indirect enum Value { case variable(String), int, bool, string, enumValue, object([String: Value]), list([Value]) }
    struct Selection { let key: String; let name: String; let args: [String: Value]; let children: [Selection]? }
    struct Document { let variables: [String: String]; let selections: [Selection] }

    let types: [String: Kind]

    init() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "linear", withExtension: "json", subdirectory: "APIContracts"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        guard document["dialect"] as? String == "graphql" else { throw Violation("linear.json is not a GraphQL contract") }
        let types = try XCTUnwrap(document["types"] as? [String: [String: Any]])
        self.types = types.mapValues { type in
            Kind(kind: type["kind"] as? String ?? "", fields: (type["fields"] as? [String: [String: Any]] ?? [:]).mapValues { field in
                Field(type: field["type"] as? String ?? "", args: (field["args"] as? [String: [String: Any]] ?? [:]).compactMapValues { $0["type"] as? String },
                      deprecated: field["deprecated"] as? String)
            }, values: type["values"] as? [String] ?? [])
        }
    }

    static func named(_ type: String) -> String { type.filter { $0 != "[" && $0 != "]" && $0 != "!" } }

    // MARK: Requests

    /// Checks a request the tool sent: a POST of a JSON query to Linear's endpoint, whose fields, arguments and
    /// variables all fit the schema.
    func check(_ request: URLRequest) throws {
        guard request.httpMethod == "POST", request.url?.host == "api.linear.app", request.url?.path == "/graphql", request.url?.query == nil else {
            throw Violation("\(request.httpMethod ?? "?") \(request.url?.absoluteString ?? "?") is not Linear's GraphQL endpoint")
        }
        guard request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true,
              let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any],
              let query = body["query"] as? String else { throw Violation("the body is no JSON GraphQL request") }
        guard Set(body.keys).isSubset(of: ["query", "variables", "operationName"]) else { throw Violation("the body has \(body.keys.sorted())") }
        try check(query, variables: body["variables"] as? [String: Any] ?? [:])
    }

    func check(_ query: String, variables: [String: Any]) throws {
        let operation = try parse(query)
        for (name, type) in operation.variables {
            try input(variables[name], type, "$\(name)")
        }
        if let extra = Set(variables.keys).subtracting(operation.variables.keys).first { throw Violation("$\(extra) is sent but not declared") }
        try select(operation.selections, on: "Query", declared: operation.variables, path: "")
    }

    private func select(_ selections: [Selection], on parent: String, declared: [String: String], path: String) throws {
        guard let kind = types[parent], kind.kind == "object" else { throw Violation("\(parent) is no object type") }
        for selection in selections {
            let at = path + "." + selection.name
            guard let field = kind.fields[selection.name] else { throw Violation("\(parent) has no field \(selection.name)") }
            if let reason = field.deprecated { throw Violation("\(at) is deprecated: \(reason)") }
            for (name, value) in selection.args {
                guard let type = field.args[name] else { throw Violation("\(at) takes no argument \(name)") }
                try argument(value, type, declared: declared, "\(at)(\(name))")
            }
            for (name, type) in field.args where type.hasSuffix("!") && selection.args[name] == nil {
                throw Violation("\(at) needs \(name)")
            }
            let base = Self.named(field.type)
            let isObject = types[base]?.kind == "object"
            switch (isObject, selection.children) {
            case (true, let children?): try select(children, on: base, declared: declared, path: at)
            case (true, nil): throw Violation("\(at) is an object and needs a selection")
            case (false, nil): break
            case (false, _?): throw Violation("\(at) is a \(base) and takes no selection")
            }
        }
    }

    private func argument(_ value: Value, _ type: String, declared: [String: String], _ path: String) throws {
        switch value {
        case .variable(let name):
            guard let variable = declared[name] else { throw Violation("\(path): $\(name) is not declared") }
            guard variable == type || variable == type + "!" else { throw Violation("\(path): $\(name) is \(variable), the argument is \(type)") }
        case .int: guard Self.named(type) == "Int", !type.hasPrefix("[") else { throw Violation("\(path) is \(type), not Int") }
        case .bool: guard Self.named(type) == "Boolean", !type.hasPrefix("[") else { throw Violation("\(path) is \(type), not Boolean") }
        case .string, .enumValue, .object, .list: throw Violation("\(path): only variables, whole numbers and true or false are written in queries here")
        }
    }

    /// A variable's value against its input type.
    private func input(_ value: Any?, _ type: String, _ path: String) throws {
        guard let value, !(value is NSNull) else {
            if type.hasSuffix("!") { throw Violation("\(path) is required") }
            return
        }
        let inner = type.hasSuffix("!") ? String(type.dropLast()) : type
        if inner.hasPrefix("[") {
            guard let list = value as? [Any] else { throw Violation("\(path) should be a list") }
            for (index, item) in list.enumerated() { try input(item, String(inner.dropFirst().dropLast()), "\(path)[\(index)]") }
            return
        }
        guard let kind = types[inner] else { throw Violation("\(path): \(inner) is not in the contract") }
        if kind.kind == "input" {
            guard let object = value as? [String: Any] else { throw Violation("\(path) should be an object") }
            for (key, item) in object {
                guard let field = kind.fields[key] else { throw Violation("\(inner) has no field \(key) (at \(path))") }
                try input(item, field.type, "\(path).\(key)")
            }
            return
        }
        try scalar(value, inner, path)
    }

    private func scalar(_ value: Any, _ type: String, _ path: String) throws {
        let isBool = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        if let kind = types[type], kind.kind == "enum" {
            guard let value = value as? String, kind.values.contains(value) else { throw Violation("\(path) is not one of \(type)'s values: \(value)") }
            return
        }
        let fits = switch type {
        case "String", "ID", "DateTime", "DateTimeOrDuration": value is String
        case "JSONObject": value is [String: Any]
        case "Boolean": isBool
        case "Int": !isBool && (value as? NSNumber).map { $0.doubleValue.rounded() == $0.doubleValue } == true
        case "Float": !isBool && value is NSNumber
        default: false
        }
        if !fits { throw Violation("\(path) is not a \(type): \(value)") }
    }

    // MARK: Answers

    /// A stand-in answer to `query`, checked to carry exactly what the query selects, as Linear's body.
    func answer(_ query: String, _ data: String) throws -> String {
        let object = try JSONSerialization.jsonObject(with: Data(data.utf8))
        try output(object, of: try parse(query).selections, on: "Query", path: "data")
        return String(decoding: try JSONSerialization.data(withJSONObject: ["data": object]), as: UTF8.self)
    }

    private func output(_ value: Any, of selections: [Selection], on parent: String, path: String) throws {
        guard let object = value as? [String: Any], let kind = types[parent] else { throw Violation("\(path) should be a \(parent) object") }
        let keys = Set(selections.map(\.key))
        if let extra = Set(object.keys).subtracting(keys).first { throw Violation("\(path).\(extra) is not asked for") }
        for selection in selections {
            guard object.keys.contains(selection.key) else { throw Violation("\(path).\(selection.key) is asked for but missing") }
            guard let field = kind.fields[selection.name] else { throw Violation("\(parent) has no field \(selection.name)") }
            try output(object[selection.key]!, field.type, selection.children, path: path + "." + selection.key)
        }
    }

    private func output(_ value: Any, _ type: String, _ children: [Selection]?, path: String) throws {
        if value is NSNull {
            if type.hasSuffix("!") { throw Violation("\(path) is \(type) but null") }
            return
        }
        let inner = type.hasSuffix("!") ? String(type.dropLast()) : type
        if inner.hasPrefix("[") {
            guard let list = value as? [Any] else { throw Violation("\(path) should be a list") }
            for (index, item) in list.enumerated() { try output(item, String(inner.dropFirst().dropLast()), children, path: "\(path)[\(index)]") }
            return
        }
        if types[inner]?.kind == "object" { try output(value, of: children ?? [], on: inner, path: path) } else { try scalar(value, inner, path) }
    }

    // MARK: Parsing the few forms the tool's queries use

    func parse(_ query: String) throws -> Document {
        var tokens = try Self.tokens(query)[...]
        func next() throws -> String { guard let token = tokens.popFirst() else { throw Violation("the query ends early") }; return token }
        func expect(_ token: String) throws { let got = try next(); if got != token { throw Violation("expected \(token), found \(got)") } }
        func typeReference() throws -> String {
            var type: String
            if tokens.first == "[" { _ = try next(); type = "[" + (try typeReference()) + "]"; try expect("]") } else { type = try next() }
            if tokens.first == "!" { _ = try next(); type += "!" }
            return type
        }
        func value() throws -> Value {
            let token = try next()
            switch token {
            case "$": return .variable(try next())
            case "true", "false": return .bool
            case "{":
                var fields: [String: Value] = [:]
                while tokens.first != "}" { let name = try next(); try expect(":"); fields[name] = try value() }
                _ = try next(); return .object(fields)
            case "[":
                var items: [Value] = []
                while tokens.first != "]" { items.append(try value()) }
                _ = try next(); return .list(items)
            default:
                if token.hasPrefix("\"") { return .string }
                return Int(token) != nil ? .int : .enumValue
            }
        }
        func selectionSet() throws -> [Selection] {
            try expect("{")
            var selections: [Selection] = []
            while tokens.first != "}" {
                let key = try next()
                var name = key
                if tokens.first == ":" { _ = try next(); name = try next() }
                if key == "$" || name == "$" { throw Violation("a selection cannot start with $") }
                var args: [String: Value] = [:]
                if tokens.first == "(" {
                    _ = try next()
                    while tokens.first != ")" { let arg = try next(); try expect(":"); args[arg] = try value() }
                    _ = try next()
                }
                let children = tokens.first == "{" ? try selectionSet() : nil
                selections.append(Selection(key: key, name: name, args: args, children: children))
            }
            _ = try next()
            return selections
        }
        var variables: [String: String] = [:]
        if tokens.first == "query" {
            _ = try next()
            if let name = tokens.first, name != "(", name != "{" { _ = try next() }
            if tokens.first == "(" {
                _ = try next()
                while tokens.first != ")" { try expect("$"); let name = try next(); try expect(":"); variables[name] = try typeReference() }
                _ = try next()
            }
        } else if tokens.first != "{" { throw Violation("only queries are sent, not \(tokens.first ?? "nothing")") }
        let selections = try selectionSet()
        guard tokens.isEmpty else { throw Violation("one operation per request") }
        return Document(variables: variables, selections: selections)
    }

    static func tokens(_ text: String) throws -> [String] {
        var tokens: [String] = [], current = ""
        func flush() { if !current.isEmpty { tokens.append(current); current = "" } }
        var characters = text[...]
        while let character = characters.popFirst() {
            if character.isWhitespace || character == "," { flush() }
            else if "{}()[]:$!".contains(character) { flush(); tokens.append(String(character)) }
            else if character == "\"" {
                flush()
                var string = "\""
                while let next = characters.popFirst(), next != "\"" { string.append(next) }
                tokens.append(string + "\"")
            } else if character.isLetter || character.isNumber || character == "_" || character == "-" { current.append(character) }
            else { throw Violation("unexpected \(character)") }
        }
        flush()
        return tokens
    }
}

final class LinearTests: XCTestCase {
    private let linear = try! Linear.preset.makeConnection(name: "Linear")
    private let schema = try! LinearSchema()
    private let path = "/graphql"

    /// Every request the stand-in service saw, checked against the schema.
    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertNoThrow(try schema.check(request), "\(String(decoding: request.httpBody ?? Data(), as: UTF8.self))", file: file, line: line)
        }
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: request?.httpBody ?? Data()) as? [String: Any])
    }

    private func variables(_ request: URLRequest?) throws -> [String: Any] { try body(request)["variables"] as? [String: Any] ?? [:] }

    func testThePresetSendsAPersonalKeyAsItIsToLinearsGraphQLEndpoint() {
        XCTAssertEqual(linear.endpoint.absoluteString, "https://api.linear.app/graphql")
        XCTAssertEqual(linear.tokenHeader, "Authorization")
        XCTAssertNil(linear.tokenScheme)
        XCTAssertEqual(linear.adapter, "linear")
        XCTAssertTrue(Linear.setup.joined().contains("https://linear.app/settings/account/security"))
        XCTAssertTrue(Linear.setup.joined().contains("**Read** alone"))
    }

    func testIssuesByTeamLabelStateAndCompletionWindowAPageAtATime() async throws {
        let service = FakeService()
        let issue = #"{"id":"0b6c","identifier":"ENG-412","title":"Rotate the payments database password","url":"https://linear.app/kestrel/issue/ENG-412","priorityLabel":"High","createdAt":"2026-10-02T09:12:00.000Z","updatedAt":"2026-10-05T16:40:00.000Z","startedAt":"2026-10-03T08:00:00.000Z","completedAt":"2026-10-05T16:40:00.000Z","canceledAt":null,"state":{"name":"Done","type":"completed"},"team":{"key":"ENG","name":"Engineering"},"creator":{"name":"Ada Hart","email":"ada@kestrel.example"},"assignee":{"name":"Ben Ode","email":"ben@kestrel.example"},"labels":{"nodes":[{"name":"change"},{"name":"approved"}]},"parent":null}"#
        service.sequences[path] = [
            (200, try schema.answer(Linear.Issues.query, #"{"issues":{"nodes":[\#(issue)],"pageInfo":{"hasNextPage":true,"endCursor":"c-1"}}}"#)),
            (200, try schema.answer(Linear.Issues.query, #"{"issues":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}"#)),
        ]
        let first = try await callTool(Linear.adapter, "issues", #"{"team":"ENG","label":"change","states":["completed","canceled"],"field":"completed","since":"2026-10-01T00:00:00Z","until":"2026-12-31T23:59:59Z","limit":1}"#,
                                       on: service, in: linear)
        XCTAssertFalse(first.isError, first.text)
        XCTAssertTrue(first.text.contains("1 issue in ENG, labelled change completed from 2026-10-01T00:00:00Z to 2026-12-31T23:59:59Z"), first.text)
        XCTAssertTrue(first.text.contains("ENG-412 [Done] Rotate the payments database password — created 2026-10-02 09:12, completed 2026-10-05 16:40, by Ada Hart, assigned to Ben Ode, labels change, approved"), first.text)
        XCTAssertTrue(first.text.contains("pass cursor c-1 with the same filter and since 2026-10-01T00:00:00Z"), first.text)
        XCTAssertEqual(first.structured?["nextCursor"] as? String, "c-1")
        // Linear archives closed issues on its own, so the population asks for archived ones too.
        XCTAssertTrue(try XCTUnwrap(body(service.requests.first)["query"] as? String).contains("includeArchived: true"))
        let sent = try variables(service.requests.first)
        XCTAssertEqual(sent["first"] as? Int, 1)
        let filter = try XCTUnwrap(sent["filter"] as? [String: Any])
        XCTAssertEqual(((filter["team"] as? [String: Any])?["key"] as? [String: String])?["eqIgnoreCase"], "ENG")
        XCTAssertEqual((((filter["labels"] as? [String: Any])?["some"] as? [String: Any])?["name"] as? [String: String])?["eqIgnoreCase"], "change")
        XCTAssertEqual(((filter["state"] as? [String: Any])?["type"] as? [String: [String]])?["in"], ["completed", "canceled"])
        XCTAssertEqual(filter["completedAt"] as? [String: String], ["gte": "2026-10-01T00:00:00Z", "lte": "2026-12-31T23:59:59Z"])
        XCTAssertNil(filter["createdAt"])

        let second = try await callTool(Linear.adapter, "issues", #"{"team":"ENG","label":"change","states":["completed","canceled"],"field":"completed","since":"2026-10-01T00:00:00Z","until":"2026-12-31T23:59:59Z","limit":1,"cursor":"c-1"}"#,
                                        on: service, in: linear)
        XCTAssertFalse(second.isError, second.text)
        XCTAssertEqual(try variables(service.requests.last)["after"] as? String, "c-1")
        XCTAssertNil(second.structured?["nextCursor"])
        checkRequests(service)
    }

    func testIssuesLeftOpenAreThoseCreatedInTheLastNinetyDays() async throws {
        let service = FakeService()
        service.answers[path] = (200, try schema.answer(Linear.Issues.query, #"{"issues":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}"#))
        let result = try await callTool(Linear.adapter, "issues", "{}", on: service, in: linear)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("0 issues created from"), result.text)
        let sent = try variables(service.requests.first)
        XCTAssertEqual(sent["first"] as? Int, 50)
        XCTAssertNil(sent["after"])
        let window = try XCTUnwrap((sent["filter"] as? [String: Any])?["createdAt"] as? [String: String])
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: try XCTUnwrap(window["gte"])))
        XCTAssertEqual(since.timeIntervalSinceNow, -90 * 86_400, accuracy: 120)
        XCTAssertNil(window["lte"])
        checkRequests(service)
    }

    func testAnIssuesHistorySaysWhoChangedWhatAndWhen() async throws {
        let service = FakeService()
        let ada = #"{"name":"Ada Hart","email":"ada@kestrel.example"}"#, ben = #"{"name":"Ben Ode","email":"ben@kestrel.example"}"#
        let change = { (time: String, actor: String, from: String, to: String, fromAssignee: String, toAssignee: String, added: String, removed: String, priority: String) in
            #"{"createdAt":"\#(time)","actor":\#(actor),"fromState":\#(from),"toState":\#(to),"fromAssignee":\#(fromAssignee),"toAssignee":\#(toAssignee),"addedLabels":\#(added),"removedLabels":\#(removed),\#(priority)}"#
        }
        let history = [
            change("2026-10-05T16:40:00.000Z", ben, #"{"name":"In Review"}"#, #"{"name":"Done"}"#, "null", "null", "null", "null", #""fromPriority":null,"toPriority":null"#),
            change("2026-10-04T11:00:00.000Z", ada, "null", "null", "null", "null", #"[{"name":"approved"}]"#, #"[{"name":"needs-review"}]"#, #""fromPriority":null,"toPriority":null"#),
            change("2026-10-03T08:00:00.000Z", ada, #"{"name":"Todo"}"#, #"{"name":"In Review"}"#, "null", ben, "null", "null", #""fromPriority":3,"toPriority":2"#),
            change("2026-10-02T09:15:00.000Z", "null", "null", "null", "null", "null", "null", "null", #""fromPriority":null,"toPriority":null"#),
        ].joined(separator: ",")
        let long = String(repeating: "Reviewed the rollout plan. ", count: 40)
        let data = """
        {"issue":{"id":"0b6c","identifier":"ENG-412","title":"Rotate the payments database password","url":"https://linear.app/kestrel/issue/ENG-412","priorityLabel":"High",\
        "createdAt":"2026-10-02T09:12:00.000Z","startedAt":"2026-10-03T08:00:00.000Z","completedAt":"2026-10-05T16:40:00.000Z","canceledAt":null,\
        "state":{"name":"Done","type":"completed"},"team":{"key":"ENG","name":"Engineering"},"creator":\(ada),"assignee":\(ben),\
        "labels":{"nodes":[{"name":"change"},{"name":"approved"}]},"parent":{"identifier":"ENG-400","title":"Q4 secret rotation"},\
        "children":{"nodes":[{"identifier":"ENG-413","title":"Update the service's secret","completedAt":"2026-10-05T15:00:00.000Z","state":{"name":"Done","type":"completed"},"assignee":\(ben)}]},\
        "attachments":{"nodes":[{"title":"Rotate payments DB password #881","url":"https://github.com/kestrel/payments/pull/881","sourceType":"github","createdAt":"2026-10-03T09:00:00.000Z","creator":null}]},\
        "comments":{"nodes":[{"createdAt":"2026-10-04T10:58:00.000Z","body":"\(long)","user":\(ada)},{"createdAt":"2026-10-03T08:05:00.000Z","body":"Approved.","user":\(ben)}]},\
        "history":{"nodes":[\(history)],"pageInfo":{"hasNextPage":true,"endCursor":"h-4"}}}}
        """
        service.answers[path] = (200, try schema.answer(Linear.IssueHistory.query, data))
        let result = try await callTool(Linear.adapter, "issue-history", #"{"issue":"ENG-412","limit":4}"#, on: service, in: linear)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("ENG-412 Rotate the payments database password — Done in ENG, created 2026-10-02 09:12 by Ada Hart, completed 2026-10-05 16:40, assigned to Ben Ode."), result.text)
        XCTAssertTrue(result.text.contains("Sub-issue of ENG-400."), result.text)
        XCTAssertTrue(result.text.contains("""
        History, oldest first:
        2026-10-03 08:00 Ada Hart: state Todo → In Review; assignee no one → Ben Ode; priority medium → high
        2026-10-04 11:00 Ada Hart: labels +approved −needs-review
        2026-10-05 16:40 Ben Ode: state In Review → Done
        Older history is left out
        """), result.text)
        XCTAssertTrue(result.text.contains("ENG-413 [Done] Update the service's secret"), result.text)
        XCTAssertTrue(result.text.contains("github: Rotate payments DB password #881 https://github.com/kestrel/payments/pull/881"), result.text)
        XCTAssertTrue(result.text.contains("Older history is left out: ask for a larger limit, up to 250, or for everything."), result.text)
        XCTAssertTrue(result.text.contains("Comments, oldest first:\n2026-10-03 08:05 Ben Ode: Approved.\n2026-10-04 10:58 Ada Hart: Reviewed the rollout plan."), result.text)
        let kept = try XCTUnwrap(((result.structured?["issue"] as? [String: Any])?["comments"] as? [String: Any])?["nodes"] as? [[String: Any]])
        XCTAssertEqual((kept.last?["body"] as? String)?.count, 501)
        // The oldest comments, where approvals are, and archived sub-issues too.
        let query = try XCTUnwrap(body(service.requests.first)["query"] as? String)
        XCTAssertTrue(query.contains("comments(last: $related)"), query)
        XCTAssertTrue(query.contains("children(first: $subIssues, includeArchived: true)"), query)
        let sent = try variables(service.requests.first)
        XCTAssertEqual(sent["id"] as? String, "ENG-412")
        XCTAssertEqual(sent["first"] as? Int, 4)
        XCTAssertEqual([sent["subIssues"] as? Int, sent["related"] as? Int], [50, 20])
        checkRequests(service)
    }

    func testAnIssueTheKeyCannotSeeIsAFinding() async throws {
        let service = FakeService()
        service.answers[path] = (200, #"{"data":null,"errors":[{"message":"Entity not found: Issue","path":["issue"],"extensions":{"type":"invalid input","code":"INPUT_ERROR","userPresentableMessage":"Could not find referenced Issue."}}]}"#)
        let result = try await callTool(Linear.adapter, "issue-history", #"{"issue":"SEC-9"}"#, on: service, in: linear)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.text, "Linear has no issue SEC-9 that this key may read.")
        checkRequests(service)
    }

    func testTeamsWithTheirWorkflowStates() async throws {
        let service = FakeService()
        service.answers[path] = (200, try schema.answer(Linear.Teams.query, """
        {"teams":{"nodes":[{"id":"t1","key":"ENG","name":"Engineering","visibility":"public","createdAt":"2024-02-01T10:00:00.000Z","states":{"nodes":[{"name":"Todo","type":"unstarted"},{"name":"In Review","type":"started"},{"name":"Done","type":"completed"}]}},\
        {"id":"t2","key":"SEC","name":"Security","visibility":"private","createdAt":"2024-05-01T10:00:00.000Z","states":{"nodes":[{"name":"Triage","type":"triage"}]}},\
        {"id":"t3","key":"IR","name":"Incident response","visibility":"restricted","createdAt":"2024-06-01T10:00:00.000Z","states":{"nodes":[]}}],\
        "pageInfo":{"hasNextPage":false,"endCursor":"c-2"}}}
        """))
        let result = try await callTool(Linear.adapter, "teams", "{}", on: service, in: linear)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("ENG Engineering: Todo (unstarted), In Review (started), Done (completed)"), result.text)
        XCTAssertTrue(result.text.contains("SEC Security (private): Triage (triage)"), result.text)
        XCTAssertTrue(result.text.contains("IR Incident response (restricted): "), result.text)
        XCTAssertFalse(result.text.contains("cursor"), result.text)
        XCTAssertEqual(try variables(service.requests.first)["first"] as? Int, 50)
        checkRequests(service)
    }

    func testMembersWithTheirRolesAndTheWorkspacesSignInSettings() async throws {
        let service = FakeService()
        service.sequences[path] = [
            (200, try schema.answer(Linear.Members.query, """
            {"users":{"nodes":[\
            {"id":"u1","name":"Ada Hart","email":"ada@kestrel.example","admin":true,"owner":true,"guest":false,"app":false,"active":true,"createdAt":"2024-01-10T09:00:00.000Z","lastSeen":"2026-12-07T18:00:00.000Z"},\
            {"id":"u2","name":"Cal Reyes","email":"cal@contractor.example","admin":false,"owner":false,"guest":true,"app":false,"active":false,"createdAt":"2025-03-01T09:00:00.000Z","lastSeen":null}],\
            "pageInfo":{"hasNextPage":true,"endCursor":"c-3"}}}
            """)),
            (200, try schema.answer(Linear.Members.workspace, #"{"organization":{"name":"Kestrel","urlKey":"kestrel","createdAt":"2024-01-10T09:00:00.000Z","userCount":41,"samlEnabled":true,"scimEnabled":false,"authSettings":{"allowedAuthServices":["saml"]}}}"#)),
        ]
        let result = try await callTool(Linear.adapter, "members", #"{"includeDisabled":true,"limit":2}"#, on: service, in: linear)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("Workspace Kestrel (kestrel): 41 active users, SAML on, SCIM off, allows saml."), result.text)
        XCTAssertTrue(result.text.contains("2 people (1 guest, 1 owner):"), result.text)
        XCTAssertTrue(result.text.contains("Ada Hart <ada@kestrel.example> — owner, added 2024-01-10 09:00, last seen 2026-12-07 18:00"), result.text)
        XCTAssertTrue(result.text.contains("Cal Reyes <cal@contractor.example> — guest, disabled, added 2025-03-01 09:00, last seen never"), result.text)
        XCTAssertTrue(result.text.contains("pass cursor c-3"), result.text)
        XCTAssertNotNil(result.structured?["workspace"] as? [String: Any])
        let sent = try variables(service.requests.first)
        XCTAssertEqual(sent["includeDisabled"] as? Bool, true)
        XCTAssertEqual(sent["first"] as? Int, 2)
        XCTAssertNil(sent["filter"])
        checkRequests(service)
    }

    func testALaterPageOfAdminsLeavesTheWorkspaceOutAndASettingsRefusalDoesNotStopTheMembers() async throws {
        let service = FakeService()
        let none = try schema.answer(Linear.Members.query, #"{"users":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}"#)
        service.answers[path] = (200, none)
        let later = try await callTool(Linear.adapter, "members", #"{"admins":true,"cursor":"c-3"}"#, on: service, in: linear)
        XCTAssertFalse(later.isError, later.text)
        XCTAssertEqual(service.requests.count, 1)
        let sent = try variables(service.requests.first)
        // Linear keeps owners apart from admins, so both are asked for.
        let either = try XCTUnwrap((sent["filter"] as? [String: Any])?["or"] as? [[String: [String: Bool]]])
        XCTAssertEqual(either, [["admin": ["eq": true]], ["owner": ["eq": true]]])
        XCTAssertEqual(sent["after"] as? String, "c-3")
        XCTAssertEqual(sent["first"] as? Int, 100)

        service.sequences[path] = [(200, none), (400, #"{"errors":[{"message":"Forbidden","extensions":{"type":"forbidden","code":"FORBIDDEN","statusCode":403}}]}"#)]
        let first = try await callTool(Linear.adapter, "members", "{}", on: service, in: linear)
        XCTAssertFalse(first.isError, first.text)
        XCTAssertTrue(first.text.hasPrefix("Linear did not show this key the workspace's sign-in settings.\n0 people."), first.text)
        checkRequests(service)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, arguments) in [("issues", #"{"states":["done"]}"#), ("issues", #"{"states":[]}"#), ("issues", #"{"limit":0}"#), ("issues", #"{"limit":101}"#),
                                  ("issues", #"{"field":"closed"}"#), ("issues", #"{"since":"last week"}"#), ("issues", #"{"team":"  "}"#),
                                  ("issues", #"{"cursor":""}"#), ("issue-history", #"{"issue":"ENG 412"}"#), ("issue-history", "{}"),
                                  ("issue-history", #"{"issue":"ENG-1","limit":251}"#), ("teams", #"{"limit":-1}"#), ("members", #"{"limit":"ten"}"#)] {
            let result = try await callTool(Linear.adapter, tool, arguments, on: service, in: linear)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testCheckAccessSaysWhoseKeyItIsAndWarnsOfAnAdmin() async throws {
        let service = FakeService()
        let viewer = { (admin: Bool, guest: Bool) in
            try self.schema.answer(Linear.CheckAccess.viewer, #"{"viewer":{"id":"u9","name":"Pion","email":"pion@kestrel.example","admin":\#(admin),"owner":false,"guest":\#(guest),"active":true},"organization":{"name":"Kestrel","urlKey":"kestrel"}}"#)
        }
        let probes = [try schema.answer(Linear.CheckAccess.probes[0].1, #"{"issues":{"nodes":[{"id":"i1"}]}}"#),
                      try schema.answer(Linear.CheckAccess.probes[1].1, #"{"teams":{"nodes":[{"id":"t1"}]}}"#),
                      try schema.answer(Linear.CheckAccess.probes[2].1, #"{"users":{"nodes":[{"id":"u1"}]}}"#)].map { (200, $0) }
        service.sequences[path] = [(200, try viewer(false, false))] + probes
        let member = try await callTool(Linear.adapter, "check-access", "{}", on: service, in: linear)
        XCTAssertFalse(member.isError, member.text)
        XCTAssertTrue(member.text.contains("✓ The key and its user: Pion <pion@kestrel.example> in Kestrel (kestrel)"), member.text)
        for part in ["Issues", "Teams", "Members"] { XCTAssertTrue(member.text.contains("✓ \(part)"), member.text) }
        XCTAssertFalse(member.text.contains("admin"), member.text)
        XCTAssertTrue(member.text.contains("should show Read alone"), member.text)

        service.sequences[path] = [(200, try viewer(true, false))] + probes
        let admin = try await callTool(Linear.adapter, "check-access", "{}", on: service, in: linear)
        XCTAssertTrue(admin.text.contains("The key's user is an admin, which may change the workspace: a Member is enough"), admin.text)
        XCTAssertEqual(service.requests.count, 8)
        checkRequests(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedKey() async throws {
        let service = FakeService()
        service.answers[path] = (401, #"{"errors":[{"message":"Authentication required, not authenticated"}]}"#)
        let refused = try await callTool(Linear.adapter, "check-access", "{}", on: service, in: linear)
        XCTAssertFalse(refused.isError, refused.text)
        XCTAssertTrue(refused.text.contains("✗ The key and its user: Linear did not accept the key"), refused.text)
        XCTAssertEqual(service.requests.count, 1)

        // Linear also refuses a key with HTTP 400, saying why in its errors.
        service.answers[path] = (400, #"{"errors":[{"message":"Authentication required, not authenticated","extensions":{"type":"authentication error","code":"AUTHENTICATION_ERROR","statusCode":401,"userPresentableMessage":"Your API key is not valid."}}]}"#)
        let invalid = try await callTool(Linear.adapter, "check-access", "{}", on: service, in: linear)
        XCTAssertTrue(invalid.text.contains("✗ The key and its user: Linear did not accept the key"), invalid.text)
        XCTAssertTrue(invalid.text.contains("(it said: Your API key is not valid.)"), invalid.text)
        XCTAssertEqual(service.requests.count, 2)
        checkRequests(service)
    }

    func testCheckAccessSaysWhatToChangeForAMissingPermission() async throws {
        let service = FakeService()
        service.sequences[path] = [
            (200, try schema.answer(Linear.CheckAccess.viewer, #"{"viewer":{"id":"u9","name":"Pion","email":"pion@kestrel.example","admin":false,"owner":false,"guest":true,"active":true},"organization":{"name":"Kestrel","urlKey":"kestrel"}}"#)),
            (403, #"{"errors":[{"message":"Forbidden"}]}"#),
            (200, #"{"data":null,"errors":[{"message":"Forbidden: this API key does not have the required scope","extensions":{"type":"forbidden","code":"FORBIDDEN","statusCode":403}}]}"#),
            (429, #"{"errors":[{"message":"Rate limit exceeded","extensions":{"code":"RATELIMITED"}}]}"#),
        ]
        let access = try await callTool(Linear.adapter, "check-access", "{}", on: service, in: linear)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("✗ Issues: the key may not read this: create it again with the Read permission"), access.text)
        XCTAssertTrue(access.text.contains("✗ Teams: the key may not read this"), access.text)
        XCTAssertTrue(access.text.contains("(it said: Forbidden: this API key does not have the required scope)"), access.text)
        XCTAssertTrue(access.text.contains("✗ Members: Linear is rate limiting"), access.text)
        XCTAssertTrue(access.text.contains("The key's user is a guest"), access.text)
        checkRequests(service)
    }

    func testTheContractCatchesFieldsArgumentsVariablesAndAnswersLinearDoesNotDocument() throws {
        // What the tool sends passes.
        XCTAssertNoThrow(try schema.check(Linear.Issues.query, variables: ["first": 5, "filter": ["team": ["key": ["eqIgnoreCase": "ENG"]]]]))
        // A field, an argument, a variable's type, a filter's name and a required argument Linear does not have.
        XCTAssertThrowsError(try schema.check("query { issues(first: 1) { nodes { identifer } } }", variables: [:]))
        XCTAssertThrowsError(try schema.check("query { issues(limit: 1) { nodes { id } } }", variables: [:]))
        XCTAssertThrowsError(try schema.check("query Q($first: String) { issues(first: $first) { nodes { id } } }", variables: [:]))
        XCTAssertThrowsError(try schema.check(Linear.Issues.query, variables: ["filter": ["teamKey": ["eq": "ENG"]]]))
        XCTAssertThrowsError(try schema.check(Linear.Issues.query, variables: ["first": "5"]))
        XCTAssertThrowsError(try schema.check(Linear.Issues.query, variables: ["limit": 5]))
        XCTAssertThrowsError(try schema.check("query { issue { id } }", variables: [:]))
        XCTAssertThrowsError(try schema.check("query { issues { nodes { state } } }", variables: [:]))
        XCTAssertThrowsError(try schema.check("mutation { issueDelete(id: \"x\") { success } }", variables: [:]))
        // Fields Linear has deprecated, and a value outside an enum.
        XCTAssertThrowsError(try schema.check("query { teams(first: 1) { nodes { private } } }", variables: [:]))
        XCTAssertThrowsError(try schema.check("query { organization { allowedAuthServices } }", variables: [:]))
        XCTAssertThrowsError(try schema.answer("query { teams(first: 1) { nodes { visibility } } }", #"{"teams":{"nodes":[{"visibility":"secret"}]}}"#))
        // A request to another path, and an answer with a field not asked for, a missing one or a null where Linear promises a value.
        var request = URLRequest(url: URL(string: "https://api.linear.app/graphql/v2")!)
        request.httpMethod = "POST"
        XCTAssertThrowsError(try schema.check(request))
        XCTAssertThrowsError(try schema.answer(Linear.Teams.query, #"{"teams":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null,"total":0}}}"#))
        XCTAssertThrowsError(try schema.answer(Linear.Teams.query, #"{"teams":{"nodes":[]}}"#))
        XCTAssertThrowsError(try schema.answer(Linear.Teams.query, #"{"teams":{"nodes":[{"id":"t1","key":null,"name":"E","visibility":"public","createdAt":"x","states":{"nodes":[]}}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}"#))
        XCTAssertThrowsError(try schema.answer(Linear.Teams.query, #"{"teams":{"nodes":[],"pageInfo":{"hasNextPage":"no","endCursor":null}}}"#))
    }
}
