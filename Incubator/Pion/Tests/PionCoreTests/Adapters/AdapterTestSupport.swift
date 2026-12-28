// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// A service that answers from a table and records what it was asked.
final class FakeService: ServiceAccess, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    var answers: [String: (Int, String)] = [:]
    /// Answers given in turn for one address, as pages of one search come, before `answers` is asked.
    var sequences: [String: [(Int, String)]] = [:]
    /// Headers every answer carries, such as a cookie the service sets.
    var responseHeaders: [String: String] = [:]
    /// Headers for the answers of `sequences`, given in turn with them, such as a link to the next page.
    var sequenceHeaders: [String: [[String: String]]] = [:]
    /// For an AWS connection: the accounts its sign-in covers, and each one a lookup signed as, in turn.
    var awsAccountList = [AWSAccount(id: "111111111111", name: "Production", email: nil)]
    var awsAccountsUsed: [String] = []
    /// The roles the sign-in may take in each account, as Identity Center lists them.
    var awsRolesHeld: [String] = []
    var privateFiles: [String: Data] = [:]
    var accessToken = "synthetic-child-access"
    var accessTokenRequests = 0
    var credentialAccounts: [String] = []
    var credentialExpiry = Date().addingTimeInterval(3600)

    func freshAccessToken() async throws -> (token: String, expiresAt: Date, scope: String?) {
        lock.withLock { accessTokenRequests += 1; return (accessToken, credentialExpiry, "read") }
    }
    func awsRoleCredentials(_ account: String) async throws -> (accessKeyID: String, secretAccessKey: String, sessionToken: String, expiresAt: Date) {
        lock.withLock { credentialAccounts.append(account); return ("synthetic-key-id", "synthetic-secret-key", "synthetic-session-token", credentialExpiry) }
    }
    func writePrivateFile(_ data: Data, named name: String) async throws -> String {
        let path = ".noodle/private-files/" + name
        lock.withLock { privateFiles[path] = data }
        return path
    }

    func awsAccounts() async throws -> [AWSAccount] { lock.withLock { awsAccountList } }
    func awsRoles(inAWSAccount id: String) async throws -> [String] { lock.withLock { awsRolesHeld } }
    func access(asAWSAccount id: String) async throws -> any ServiceAccess {
        lock.withLock { awsAccountsUsed.append(id) }
        return self
    }

    /// How long each answer takes, at most, picked at random, so requests sent together finish out of order as a real
    /// service's do.
    var answerDelay: Double = 0

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let delay = lock.withLock { answerDelay }
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(Double.random(in: 0...delay) * 1_000_000_000)) }
        lock.withLock { requests.append(request) }
        let key = request.url!.path + (request.url!.query.map { "?" + $0 } ?? "")
        // AWS's Query APIs name the action in the query, or for a change sent as a form, in the body.
        let action = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "Action" }?.value
            ?? (request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true ? formItems(request)["Action"] : nil)
        // An answer for the request's target or action first, as AWS names its calls, then an exact one, then one for
        // the path whatever the query.
        let candidates = [request.value(forHTTPHeaderField: "X-Amz-Target"), action.map { "action:" + $0 }, key, request.url!.path]
        let (status, body, headers) = lock.withLock {
            if let path = candidates.compactMap({ $0 }).first(where: { self.sequences[$0]?.isEmpty == false }) {
                let (status, body) = self.sequences[path]!.removeFirst()
                let extra = self.sequenceHeaders[path]?.isEmpty == false ? self.sequenceHeaders[path]!.removeFirst() : [:]
                return (status, body, self.responseHeaders.merging(extra) { $1 })
            }
            let (status, body) = candidates.lazy.compactMap { $0 }.compactMap { self.answers[$0] }.first ?? (404, #"{"error":"NotFound"}"#)
            return (status, body, self.responseHeaders)
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

/// What a tool call returned: its text, whether it failed, and its structured result.
struct AdapterResult {
    let text: String
    let isError: Bool
    let structured: [String: Any]?
}

/// Runs `tool` of `adapter` for `connection` against a stand-in service.
func callTool(_ adapter: OperationAdapter, _ tool: String, _ arguments: String, on service: FakeService,
         in connection: ToolConnection, scripted: Bool = false) async throws -> AdapterResult {
    let data = try await adapter.run(tool, arguments: Data(arguments.utf8), connection: connection, access: service, scripted: scripted)
    let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    return AdapterResult(text: ((result["content"] as? [[String: Any]])?.first?["text"]) as? String ?? "",
                         isError: result["isError"] as? Bool ?? false, structured: result["structuredContent"] as? [String: Any])
}

/// A request's query values by name.
func queryItems(_ request: URLRequest?) -> [String: String] {
    let items = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

/// A form-encoded request body's values by name.
func formItems(_ request: URLRequest?) -> [String: String] {
    let body = String(data: request?.httpBody ?? Data(), encoding: .utf8) ?? ""
    let items = URLComponents(string: "https://form/?" + body)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

/// Runs an adapter's ordinary credential operation and reads only the stand-in service's saved file for assertions.
func issueCredentials(_ connection: ToolConnection, input: String, on service: FakeService) async throws
    -> (data: Data, metadata: [String: Any], shape: [String: String], expiresAt: String) {
    let adapter = try XCTUnwrap(PionAdapters.all[connection.adapter ?? ""] as? OperationAdapter)
    let result = try await callTool(adapter, "temporary-credentials", input, on: service, in: connection)
    guard !result.isError else { throw ServiceError.input(result.text) }
    let object = try XCTUnwrap(result.structured)
    let file = try XCTUnwrap(object["credentialsFile"] as? [String: Any])
    let path = try XCTUnwrap(file["path"] as? String)
    return (data: try XCTUnwrap(service.privateFiles[path]), metadata: try XCTUnwrap(object["session"] as? [String: Any]),
        shape: try XCTUnwrap(file["shape"] as? [String: String]), expiresAt: try XCTUnwrap(object["expiresAt"] as? String))
}
