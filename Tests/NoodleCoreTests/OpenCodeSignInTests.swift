// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NoodleCore

/// OpenCode's own sign-in, through the private server the Agent Host runs for one login.
final class OpenCodeSignInTests: XCTestCase {
    private let server = OpenCodeSignInServer(url: URL(string: "http://127.0.0.1:50999")!, password: "secret")

    /// The list is empty until OpenCode has loaded it; only keys and browser sign-ins are offered.
    func testProvidersAreListedOnceLoadedWithTheMethodsThisAppOffers() async throws {
        let transport = ScriptTransport([
            #"{"data":[]}"#,
            #"{"data":[{"id":"poe","name":"Poe","methods":[{"type":"key"},{"type":"env","names":["POE_API_KEY"]},{"id":"browser","type":"oauth","label":"Login with Poe"}],"connections":[]},"#
                + #"{"id":"claude-agent","name":"Claude Agent","methods":[{"id":"claude-login","type":"external","label":"Claude Agent"}],"connections":[]},"#
                + #"{"id":"302ai","name":"302.AI","methods":[{"type":"key"}],"connections":[{"type":"credential","id":"cred_1","label":"302.AI","method":"key"}]}]}"#,
        ])
        let integrations = try await OpenCodeSignIn(server: server, transport: transport, pause: { _ in }).integrations()
        XCTAssertEqual(integrations.map(\.id), ["302ai", "poe"])
        XCTAssertEqual(integrations.last?.methods.map(\.type), ["key", "oauth"])
        XCTAssertEqual(integrations.first?.isConnected, true)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:50999/api/integration")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("opencode:secret".utf8).base64EncodedString())
    }

    func testAKeyIsSavedWithTheAnswersItsFormAsks() async throws {
        let transport = ScriptTransport([""])
        try await OpenCodeSignIn(server: server, transport: transport, pause: { _ in })
            .connect("snowflake-cortex", key: "pat-1", answers: ["account": .string("org-acct")])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/integration/snowflake-cortex/connect/key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["key"] as? String, "pat-1")
        XCTAssertEqual((body["answer"] as? [String: Any])?["account"] as? String, "org-acct")
    }

    /// The browser sign-in is followed until OpenCode says it finished, or why it did not.
    func testABrowserSignInIsFollowedUntilItFinishes() async throws {
        let transport = ScriptTransport([
            #"{"data":{"attemptID":"con_1","url":"https://example.com/device?user_code=AB-CD","instructions":"Enter code: AB-CD","mode":"auto","time":{"created":1,"expires":2}}}"#,
            #"{"data":{"status":"pending","time":{"created":1,"expires":2}}}"#,
            #"{"data":{"status":"complete","time":{"created":1,"expires":2}}}"#,
        ])
        let signIn = OpenCodeSignIn(server: server, transport: transport, pause: { _ in })
        let attempt = try await signIn.begin("opencode", method: "device", answers: [:])
        XCTAssertEqual(attempt.url.absoluteString, "https://example.com/device?user_code=AB-CD")
        XCTAssertEqual(attempt.instructions, "Enter code: AB-CD")
        XCTAssertFalse(attempt.needsCode)
        try await signIn.wait("opencode", attempt: attempt)
        XCTAssertEqual(transport.requests.map(\.url?.path), ["/api/integration/opencode/connect/oauth",
            "/api/integration/opencode/connect/oauth/con_1", "/api/integration/opencode/connect/oauth/con_1"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: transport.requests[0].httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["methodID"] as? String, "device")

        let failing = ScriptTransport([#"{"data":{"status":"failed","message":"The code expired.","time":{"created":1,"expires":2}}}"#])
        do {
            try await OpenCodeSignIn(server: server, transport: failing, pause: { _ in }).wait("opencode", attempt: attempt)
            XCTFail("A failed sign-in must say so")
        } catch { XCTAssertEqual(error.localizedDescription, "The code expired.") }
    }

    /// A field shows only when its conditions hold; hidden fields still send their defaults.
    func testAFormAsksOnlyWhatApplies() throws {
        let fields = try JSONDecoder().decode([OpenCodeFormField].self, from: Data(#"""
        [{"key":"deploymentType","type":"string","required":true,"options":[{"value":"github.com","label":"GitHub.com"},{"value":"enterprise","label":"GitHub Enterprise"}]},
         {"key":"enterpriseUrl","type":"string","required":true,"when":[{"key":"deploymentType","op":"eq","value":"enterprise"}]},
         {"key":"server","type":"string","hidden":true,"default":"https://opencode.ai/console"}]
        """#.utf8))
        var answers: [String: OpenCodeFormValue] = ["deploymentType": .string("github.com")]
        XCTAssertEqual(OpenCodeFormField.shown(fields, answers: answers).map(\.key), ["deploymentType"])
        XCTAssertEqual(OpenCodeFormField.answer(fields, answers: answers),
                       ["deploymentType": .string("github.com"), "server": .string("https://opencode.ai/console")])
        XCTAssertTrue(OpenCodeFormField.isComplete(fields, answers: answers))
        answers["deploymentType"] = .string("enterprise")
        XCTAssertEqual(OpenCodeFormField.shown(fields, answers: answers).map(\.key), ["deploymentType", "enterpriseUrl"])
        XCTAssertFalse(OpenCodeFormField.isComplete(fields, answers: answers))
    }

    func testTheServerIsFoundFromWhatItPrints() {
        XCTAssertEqual(OpenCodeSignInServer.listening(#"{"url":"http://127.0.0.1:55722"}"#, password: "p"),
                       OpenCodeSignInServer(url: URL(string: "http://127.0.0.1:55722")!, password: "p"))
        XCTAssertNil(OpenCodeSignInServer.listening(#"{"url":"http://example.com:55722"}"#, password: "p"))
        XCTAssertNil(OpenCodeSignInServer.listening("starting", password: "p"))
    }
}

/// Answers each request with the next reply, in order.
private final class ScriptTransport: RemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private(set) var requests: [URLRequest] = []
    init(_ replies: [String]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> RemoteHTTPResponse {
        let body = lock.withLock { requests.append(request); return replies.isEmpty ? "" : replies.removeFirst() }
        return RemoteHTTPResponse(status: body.isEmpty ? 204 : 200, headers: [:], lines: AsyncThrowingStream { $0.yield(body); $0.finish() })
    }
}
