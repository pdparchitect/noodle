// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import NoodleRuntime

/// A harness on Amazon Bedrock reports a model the AWS account may not use as if it needed signing in. While the
/// profile's sign-in still hands out keys, the bot is told its model is unavailable instead.
@MainActor final class BedrockModelRefusalTests: XCTestCase {
    private let login = BedrockLogin(startURL: URL(string: "https://example.awsapps.com/start")!, ssoRegion: "eu-west-1",
                                     region: "eu-west-3", accountID: "111122223333", accountName: "Prod", roleName: "Bedrock")

    private func bedrockBot(keys: Bool) async throws -> (RuntimeCoordinatorFixture, AgentRecord, [UUID]) {
        let f = try RuntimeCoordinatorFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let store = f.repository.harnessProfiles
        f.runtime.harnessProfiles = store
        let profile = try store.setBedrock(login, for: try store.create(provider: .openCode, named: "Bedrock"))
        var agent = try f.agent(harness: .openCode)
        agent.modelIdentifier = "amazon-bedrock/zai.glm-5.3"
        try f.repository.updateAgentHarnessProfile(agent, profile: profile.id)

        let secrets = Secrets()
        let expiry = Int(Date().timeIntervalSince1970) + 3_600
        try secrets.write(#"{"registration":{"clientID":"c","clientSecret":"s","expiresAt":\#(expiry)},"accessToken":"t","expiresAt":\#(expiry),"refreshToken":"r"}"#,
                          account: profile.id)
        let logins = BedrockLogins(secrets: secrets, transport: KeysTransport())
        if keys { _ = try await logins.credentials(profile: profile.id, login: login) }
        f.runtime.bedrockLogins = logins
        var signIns: [UUID] = []
        f.runtime.onSignInRequired = { signIns.append($0) }
        try f.start(agent).transition(.failed, failure: .authenticationRequired)
        return (f, agent, signIns)
    }

    func testARefusalWhileTheSignInHandsOutKeysNamesTheModel() async throws {
        let (f, agent, signIns) = try await bedrockBot(keys: true)
        let snapshot = f.runtime.snapshot(for: agent.id)
        XCTAssertEqual(snapshot.failure, .modelUnavailable)
        XCTAssertTrue(snapshot.detail.contains("zai.glm-5.3"), snapshot.detail)
        XCTAssertTrue(snapshot.detail.contains("eu-west-3"), snapshot.detail)
        XCTAssertEqual(snapshot.pauseSummary, "Paused: model unavailable")
        XCTAssertTrue(signIns.isEmpty)
    }

    func testARefusalWithoutKeysStillAsksToSignIn() async throws {
        let (f, agent, _) = try await bedrockBot(keys: false)
        XCTAssertEqual(f.runtime.snapshot(for: agent.id).failure, .authenticationRequired)
    }
}

/// OpenCode lists every Bedrock model it knows; a Bedrock profile offers only those its account can run in its region.
@MainActor final class BedrockModelListTests: XCTestCase {
    func testOpenCodeListsOnlyTheBedrockModelsItsProfileCanRun() async throws {
        let model = { (id: String) in HarnessModel(id: id, displayName: id, description: "", supportedEfforts: [], defaultEffort: "", isDefault: false) }
        let f = try RuntimeCoordinatorFixture(inspectHost: { _ in
            HarnessHostInspection(executablePath: "/opencode", models: [model("amazon-bedrock/zai.glm-5.3"),
                                  model("amazon-bedrock/moonshot.kimi-k3"), model("anthropic/claude-fable-5")], capabilityError: nil)
        })
        addTeardownBlock { @MainActor in f.cleanUp() }
        let store = f.repository.harnessProfiles
        f.runtime.harnessProfiles = store
        let login = BedrockLogin(startURL: URL(string: "https://example.awsapps.com/start")!, ssoRegion: "eu-west-1",
                                 region: "eu-west-3", accountID: "111122223333", accountName: "Prod", roleName: "Bedrock")
        let profile = try store.setBedrock(login, for: try store.create(provider: .openCode, named: "Bedrock"))
        let secrets = Secrets()
        let expiry = Int(Date().timeIntervalSince1970) + 3_600
        try secrets.write(#"{"registration":{"clientID":"c","clientSecret":"s","expiresAt":\#(expiry)},"accessToken":"t","expiresAt":\#(expiry),"refreshToken":"r"}"#,
                          account: profile.id)
        f.runtime.bedrockLogins = BedrockLogins(secrets: secrets, transport: CatalogTransport())
        f.runtime.setHarness(.openCode, on: true)
        await f.runtime.rediscover(.openCode)
        XCTAssertEqual(f.runtime.models(for: "opencode").map(\.id), ["amazon-bedrock/moonshot.kimi-k3", "anthropic/claude-fable-5"])
    }
}

/// IAM Identity Center's keys, then Bedrock in Paris offering Kimi but not GLM to this account.
private final class CatalogTransport: RemoteTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> RemoteHTTPResponse {
        let expiry = Int64(Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1000)
        let body = switch request.url?.path ?? "" {
        case "/federation/credentials": #"{"roleCredentials":{"accessKeyId":"AKIA","secretAccessKey":"s","sessionToken":"t","expiration":\#(expiry)}}"#
        case "/foundation-models": #"{"modelSummaries":[{"modelId":"moonshot.kimi-k3","inferenceTypesSupported":["ON_DEMAND"]},{"modelId":"zai.glm-5.3","inferenceTypesSupported":["ON_DEMAND"]}]}"#
        case "/inference-profiles": #"{"inferenceProfileSummaries":[]}"#
        case "/foundation-model-availability/zai.glm-5.3": #"{"authorizationStatus":"NOT_AUTHORIZED"}"#
        default: #"{"authorizationStatus":"AUTHORIZED","entitlementAvailability":"AVAILABLE","regionAvailability":"AVAILABLE"}"#
        }
        return RemoteHTTPResponse(status: 200, headers: [:], lines: AsyncThrowingStream { $0.yield(body); $0.finish() })
    }
}

private final class Secrets: RemoteModelSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: String] = [:]
    func read(_ account: UUID) throws -> String? { lock.withLock { values[account] } }
    func write(_ key: String, account: UUID) throws { lock.withLock { values[account] = key } }
    func delete(_ account: UUID) throws { _ = lock.withLock { values.removeValue(forKey: account) } }
}

/// IAM Identity Center handing out keys for the role.
private final class KeysTransport: RemoteTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> RemoteHTTPResponse {
        let expiry = Int64(Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1000)
        let body = #"{"roleCredentials":{"accessKeyId":"AKIA","secretAccessKey":"s","sessionToken":"t","expiration":\#(expiry)}}"#
        return RemoteHTTPResponse(status: 200, headers: [:], lines: AsyncThrowingStream { $0.yield(body); $0.finish() })
    }
}
