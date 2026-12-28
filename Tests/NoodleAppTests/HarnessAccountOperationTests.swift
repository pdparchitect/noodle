// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleAgentBridge
import NoodleCore
import XCTest
@testable import NoodleRuntime

/// The app uses its normal Agent Host wire protocol. Only the other end of the
/// anonymous XPC connection is a fixture, with no access to a real harness login.
private final class AccountHostFixture: AgentHostServiceFixture {
    enum Request: Equatable {
        case check(String, String), signIn(String, String), signOut(String)
    }
    typealias Handler = @MainActor (Request, NSXPCConnection, @escaping (Bool, String?) -> Void) -> Void
    let handle: Handler
    init(_ handle: @escaping Handler) { self.handle = handle }

    private func receive(_ request: Request, reply: @escaping (Bool, String?) -> Void) {
        guard let connection = NSXPCConnection.current() else { XCTFail("Expected an XPC request"); return }
        Task { @MainActor in handle(request, connection, reply) }
    }

    @objc func checkProfileAuthentication(profileID: String, executablePath: String, withReply reply: @escaping (Bool, String?) -> Void) {
        receive(.check(profileID, executablePath), reply: reply)
    }
    @objc func signInProfile(profileID: String, executablePath: String, withReply reply: @escaping (Bool, String?) -> Void) {
        receive(.signIn(profileID, executablePath), reply: reply)
    }
    @objc func signOutProfile(profileID: String, withReply reply: @escaping (String?) -> Void) {
        receive(.signOut(profileID)) { _, error in reply(error) }
    }
}

@MainActor final class HarnessAccountOperationTests: XCTestCase {
    private let profile = UUID()
    private let path = "/fixture/harness"

    private func connect(_ handle: @escaping AccountHostFixture.Handler) -> ExtendedAgentConnection {
        AccountHostFixture(handle).connect(in: self)
    }

    func testCheckRelaysTheSelectedProfileAccountAndUsage() async throws {
        let usage = SubscriptionUsage(windows: [.init(id: "weekly", minutes: 10080, usedPercent: 33, resetsAt: nil)], updatedAt: Date(timeIntervalSince1970: 1))
        let data = try JSONEncoder().encode(usage)
        var accounts: [String] = [], readings: [SubscriptionUsage] = []
        let accountReceived = expectation(description: "Account name delivered")
        let usageReceived = expectation(description: "Usage delivered")
        var hostReply: ((Bool, String?) -> Void)?
        let connection = connect { request, connection, reply in
            XCTAssertEqual(request, .check(self.profile.uuidString, self.path))
            hostReply = reply
            let client = connection.remoteObjectProxy as? AgentHostClient
            client?.accountName("invalid\nname")
            client?.accountName("  fixture@example.invalid  ")
            client?.accountUsage(Data("invalid".utf8))
            client?.accountUsage(data)
        }
        let task = Task {
            try await HarnessAccountOperation(connection: connection).run(executablePath: path, signIn: false, provider: .codex, profile: profile,
                onUsage: { readings.append($0); usageReceived.fulfill() },
                onAccount: { accounts.append($0); accountReceived.fulfill() })
        }
        await fulfillment(of: [accountReceived, usageReceived], timeout: 10)
        try XCTUnwrap(hostReply)(true, nil)
        let status = try await task.value
        XCTAssertEqual(status, .authenticated)
        XCTAssertEqual(accounts, ["fixture@example.invalid"])
        XCTAssertEqual(readings, [usage])
    }

    func testSignInOnlyRelaysChallengesForTheRequestedHarness() async throws {
        for (provider, url) in [(HarnessProvider.codex, "https://auth.openai.com/codex/device"),
                                (.grokBuild, "https://accounts.x.ai/oauth2/device"),
                                (.muse, "https://auth.meta.com/oauth/device/"),
                                (.copilot, "https://github.com/login/device"),
                                (.fx, "https://vercel.com/verify")] {
            var challenges: [String] = [], hostReply: ((Bool, String?) -> Void)?
            let challengeReceived = expectation(description: "Challenge delivered for \(provider)")
            let connection = connect { request, connection, reply in
                XCTAssertEqual(request, .signIn(self.profile.uuidString, self.path))
                hostReply = reply
                let client = connection.remoteObjectProxy as? AgentHostClient
                client?.signInChallenge("https://invalid.example/device", code: "ABCD-1234")
                client?.signInChallenge(url, code: "ABCD-1234")
            }
            let task = Task {
                try await HarnessAccountOperation(connection: connection).run(executablePath: path, signIn: true,
                    provider: provider, profile: profile, onChallenge: {
                        challenges.append($0.url.absoluteString)
                        challengeReceived.fulfill()
                    })
            }
            await fulfillment(of: [challengeReceived], timeout: 10)
            try XCTUnwrap(hostReply)(false, nil)
            let status = try await task.value
            XCTAssertEqual(status, .unauthenticated)
            XCTAssertEqual(challenges, [url])
        }
    }

    func testClaudeSignInIgnoresAnFXChallenge() async throws {
        var finishSignIn: ((Bool, String?) -> Void)?
        let connection = connect { _, connection, reply in
            let client = connection.remoteObjectProxy as? AgentHostClient
            finishSignIn = reply
            client?.signInChallenge("https://vercel.com/verify", code: "ABCD-1234")
            // A later name on the same connection acknowledges delivery of the preceding event.
            client?.accountName("fixture")
        }
        var challenges: [String] = []
        let status = try await HarnessAccountOperation(connection: connection).run(executablePath: path, signIn: true,
            provider: .claudeCode, profile: profile, onChallenge: { challenges.append($0.code) },
            onAccount: { _ in finishSignIn?(true, nil) })
        XCTAssertEqual(status, .authenticated)
        XCTAssertTrue(challenges.isEmpty)
    }

    func testHostErrorAndDisconnectBothEndTheCheck() async throws {
        for disconnect in [false, true] {
            let connection = connect { _, connection, reply in
                if disconnect { connection.invalidate() } else { reply(true, "Fixture refused the login") }
            }
            do {
                _ = try await HarnessAccountOperation(connection: connection).run(executablePath: path, signIn: false,
                    provider: .claudeCode, profile: profile)
                XCTFail("Expected the account check to fail")
            } catch {
                if disconnect { XCTAssertFalse(error.localizedDescription.isEmpty) }
                else { XCTAssertEqual(error.localizedDescription, "Fixture refused the login") }
            }
        }
    }

    func testSignOutReportsTheHostResultForTheRequestedProfile() async throws {
        for failure in [nil, "Fixture could not sign out"] as [String?] {
            let connection = connect { request, _, reply in
                XCTAssertEqual(request, .signOut(self.profile.uuidString))
                reply(false, failure)
            }
            do {
                try await HarnessAccountOperation(connection: connection).signOut(profile: profile)
                XCTAssertNil(failure)
            } catch { XCTAssertEqual(error.localizedDescription, failure) }
        }
    }

    func testAlreadyCancelledSignOutNeverSendsTheRequest() async {
        let connection = connect { _, _, reply in
            XCTFail("A cancelled sign-out reached the host")
            reply(false, nil)
        }
        let task = Task { try await HarnessAccountOperation(connection: connection).signOut(profile: profile) }
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAccountOperationDeadlines() async throws {
        for request in [AccountHostFixture.Request.check(profile.uuidString, path), .signIn(profile.uuidString, path), .signOut(profile.uuidString)] {
            let clock = RuntimeClockFixture()
            var lateReply: ((Bool, String?) -> Void)?
            let received = expectation(description: "Host received the pending request")
            let connection = connect { actual, _, reply in
                XCTAssertEqual(actual, request)
                lateReply = reply
                received.fulfill()
            }
            let operation = HarnessAccountOperation(connection: connection, sleep: { try await clock.sleep($0) })
            let task = Task {
                switch request {
                case .signOut: try await operation.signOut(profile: profile)
                case .check, .signIn:
                    _ = try await operation.run(executablePath: path, signIn: request == .signIn(profile.uuidString, path),
                        provider: .claudeCode, profile: profile)
                }
            }
            let signIn = request == .signIn(profile.uuidString, path)
            await fulfillment(of: [received], timeout: 10)
            let timer = try await clock.next(.seconds(signIn ? 600 : 40))
            timer.resolve(.success(()))
            do { try await task.value; XCTFail("Expected timeout") }
            catch { XCTAssertEqual(error.localizedDescription, request == .signOut(profile.uuidString) ? "Signing out timed out." : "Harness account check timed out.") }
            try XCTUnwrap(lateReply)(true, nil)
        }
    }

    func testCancellationEndsAPendingSignIn() async throws {
        let sent = expectation(description: "Host received sign-in")
        var lateReply: ((Bool, String?) -> Void)?
        let connection = connect { _, _, reply in lateReply = reply; sent.fulfill() }
        let task = Task {
            try await HarnessAccountOperation(connection: connection).run(executablePath: path, signIn: true,
                provider: .claudeCode, profile: profile)
        }
        await fulfillment(of: [sent], timeout: 10)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        lateReply?(true, nil)
    }

    func testCancellationAfterSignOutWasSentStillReceivesTheHostResult() async throws {
        var hostReply: ((Bool, String?) -> Void)?
        let sent = expectation(description: "Host received sign-out")
        let connection = connect { _, _, reply in hostReply = reply; sent.fulfill() }
        let task = Task { try await HarnessAccountOperation(connection: connection).signOut(profile: profile) }
        await fulfillment(of: [sent], timeout: 10)
        task.cancel()
        try XCTUnwrap(hostReply)(false, nil)
        try await task.value
    }
}
