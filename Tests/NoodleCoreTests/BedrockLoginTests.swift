// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
import CryptoKit
@testable import NoodleCore

@MainActor
final class BedrockLoginTests: XCTestCase {
    private let login = BedrockLogin(startURL: URL(string: "https://example.awsapps.com/start")!, ssoRegion: "eu-west-1",
                                     region: "us-east-1", accountID: "111122223333", accountName: "Prod", roleName: "Bedrock")
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-bedrock-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// What IAM Identity Center answers a sign-in the person completes in the browser.
    private func signInReplies(tokenLifetime: Int) -> [(Int, String)] {
        let expiry = Int(Date().timeIntervalSince1970) + 90 * 86_400
        return [(200, #"{"clientId":"client","clientSecret":"secret","clientSecretExpiresAt":\#(expiry)}"#),
                (200, #"{"accessToken":"token-1","expiresIn":\#(tokenLifetime),"refreshToken":"refresh-1"}"#)]
    }

    /// Stands in for the browser: the person signs in, and IAM Identity Center sends it back to this Mac.
    private static let redirect = URL(string: "http://127.0.0.1:50123/oauth/callback")!
    private func make(_ transport: any RemoteTransport, secrets: any RemoteModelSecrets = MemorySecrets(),
                        returning reply: @escaping (_ state: String) -> [String: String] = { ["code": "auth-code", "state": $0] }) -> BedrockLogins {
        BedrockLogins(secrets: secrets, transport: transport) { state, open in
            open(Self.redirect)
            return (Self.redirect, reply(state))
        }
    }

    private func keysReply(_ id: String) -> (Int, String) {
        let expiry = Int64(Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1000)
        return (200, #"{"roleCredentials":{"accessKeyId":"\#(id)","secretAccessKey":"s","sessionToken":"t","expiration":\#(expiry)}}"#)
    }

    func testSignInGoesThroughTheBrowserThenMintsAndKeepsKeysForTheRole() async throws {
        let transport = StubTransport(responses: signInReplies(tokenLifetime: 3_600) + [
            (200, #"{"accountList":[{"accountId":"111122223333","accountName":"Prod"}]}"#),
            keysReply("AKIA1")])
        let logins = make(transport)
        let profile = UUID()
        var challenge: HarnessSignInChallenge?
        try await logins.signIn(profile: profile, login: login) { challenge = $0 }
        // Registered as the AWS CLI registers its browser sign-in, for any port on this Mac.
        let registration = try body(transport.requests[0])
        XCTAssertEqual(registration["scopes"] as? [String], ["sso:account:access"])
        XCTAssertEqual(registration["grantTypes"] as? [String], ["authorization_code", "refresh_token"])
        XCTAssertEqual(registration["redirectUris"] as? [String], ["http://127.0.0.1/oauth/callback"])
        XCTAssertEqual(registration["issuerUrl"] as? String, "https://example.awsapps.com/start")
        // The browser opens IAM Identity Center's own sign-in, with nothing to type.
        let page = try XCTUnwrap(challenge.flatMap { URLComponents(url: $0.url, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(challenge?.code, "")
        XCTAssertEqual(page.host, "oidc.eu-west-1.amazonaws.com")
        XCTAssertEqual(page.path, "/authorize")
        let query = Dictionary(uniqueKeysWithValues: (page.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], "client")
        XCTAssertEqual(query["redirect_uri"], Self.redirect.absoluteString)
        XCTAssertEqual(query["scopes"], "sso:account:access")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        let exchange = try body(transport.requests[1])
        XCTAssertEqual(exchange["grantType"] as? String, "authorization_code")
        XCTAssertEqual(exchange["code"] as? String, "auth-code")
        XCTAssertEqual(exchange["redirectUri"] as? String, Self.redirect.absoluteString)
        let verifier = try XCTUnwrap(exchange["codeVerifier"] as? String)
        XCTAssertEqual(query["code_challenge"], Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""))

        let accounts = try await logins.accounts(profile: profile, login: login)
        XCTAssertEqual(accounts, [BedrockAccount(id: "111122223333", name: "Prod")])
        XCTAssertEqual(transport.requests[2].value(forHTTPHeaderField: "x-amz-sso_bearer_token"), "token-1")
        XCTAssertEqual(transport.requests[2].url?.host, "portal.sso.eu-west-1.amazonaws.com")

        let printed = try await logins.credentials(profile: profile, login: login)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(printed.utf8)) as? [String: Any])
        let keys = object["Credentials"] as? [String: String]
        XCTAssertEqual(keys?["AccessKeyId"], "AKIA1")
        XCTAssertNotNil(keys?["Expiration"])
        // The same keys at the top, as an AWS credential_process prints them for OpenCode.
        XCTAssertEqual(object["Version"] as? Int, 1)
        XCTAssertEqual(object["AccessKeyId"] as? String, "AKIA1")
        XCTAssertEqual(object["SessionToken"] as? String, "t")
        XCTAssertEqual(transport.requests[3].url?.query?.contains("role_name=Bedrock"), true)
        // Kept until shortly before they expire, so a second bot asking makes no request.
        _ = try await logins.credentials(profile: profile, login: login)
        XCTAssertEqual(transport.requests.count, 4)
    }

    func testAnExpiredTokenIsRenewedAndAnEndedSessionNeedsSigningInAgain() async throws {
        let transport = StubTransport(responses: signInReplies(tokenLifetime: 0) + [
            (200, #"{"accessToken":"token-2","expiresIn":3600}"#), keysReply("AKIA2")])
        let secrets = MemorySecrets()
        let logins = make(transport, secrets: secrets)
        let profile = UUID()
        try await logins.signIn(profile: profile, login: login) { _ in }
        _ = try await logins.credentials(profile: profile, login: login)
        let renewal = try body(transport.requests[2])
        XCTAssertEqual(renewal["grantType"] as? String, "refresh_token")
        XCTAssertEqual(renewal["refreshToken"] as? String, "refresh-1")
        XCTAssertEqual(transport.requests[3].value(forHTTPHeaderField: "x-amz-sso_bearer_token"), "token-2")

        let ended = StubTransport(responses: signInReplies(tokenLifetime: 0) + [(400, #"{"error":"invalid_grant"}"#)])
        let other = make(ended, secrets: secrets)
        let second = UUID()
        try await other.signIn(profile: second, login: login) { _ in }
        let signedIn = try await other.isSignedIn(profile: second, login: login)
        XCTAssertFalse(signedIn)
        XCTAssertFalse(other.hasSignIn(profile: second))
        XCTAssertTrue(other.hasSignIn(profile: profile))
    }

    /// IAM Identity Center ends sessions after its own limit and refuses their renewal in more than one way;
    /// like the AWS CLI, any refusal means signing in again.
    func testARenewalRefusedInAnyWayNeedsSigningInAgain() async throws {
        let transport = StubTransport(responses: signInReplies(tokenLifetime: 0)
                                      + [(400, #"{"error":"invalid_request","error_description":"Invalid request"}"#)])
        let logins = make(transport)
        let profile = UUID()
        try await logins.signIn(profile: profile, login: login) { _ in }
        let signedIn = try await logins.isSignedIn(profile: profile, login: login)
        XCTAssertFalse(signedIn)
        XCTAssertFalse(logins.hasSignIn(profile: profile))
    }

    /// A bot asking for keys while the person signs in again must not lose the new sign-in when the old one's renewal fails.
    func testASignInMadeWhileARenewalIsOutSurvivesIt() async throws {
        let secrets = MemorySecrets()
        let profile = UUID()
        let transport = HookTransport(StubTransport(responses: signInReplies(tokenLifetime: 0) + [
            (400, #"{"error":"invalid_grant"}"#), keysReply("AKIA3")]))
        let logins = make(transport, secrets: secrets)
        try await logins.signIn(profile: profile, login: login) { _ in }
        let expiry = Int(Date().timeIntervalSince1970) + 86_400
        transport.beforeRefresh = {
            try? secrets.write(#"{"registration":{"clientID":"c2","clientSecret":"s2","expiresAt":\#(expiry)},"accessToken":"token-new","expiresAt":\#(expiry),"refreshToken":"refresh-new"}"#,
                               account: profile)
        }
        let printed = try await logins.credentials(profile: profile, login: login)
        XCTAssertTrue(printed.contains("AKIA3"))
        XCTAssertEqual(transport.stub.requests.last?.value(forHTTPHeaderField: "x-amz-sso_bearer_token"), "token-new")
        XCTAssertTrue(logins.hasSignIn(profile: profile))
    }

    /// Only the browser this sign-in opened may finish it, and a refusal there ends it.
    func testTheBrowserMustReturnThisSignInsStateAndACode() async throws {
        for (reply, message) in [(["code": "auth-code", "state": "other"], "did not finish"),
                                 (["error": "access_denied", "state": "same"], "denied")] {
            let transport = StubTransport(responses: signInReplies(tokenLifetime: 3_600))
            let logins = make(transport) { state in reply.mapValues { $0 == "same" ? state : $0 } }
            do {
                try await logins.signIn(profile: UUID(), login: login) { _ in }
                XCTFail("A sign-in finished with \(reply)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription)
            }
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    /// The browser comes back to a listener on this Mac's loopback address, which takes only this sign-in's state.
    func testTheBrowserReturnsToThisMac() async throws {
        let (redirect, fields) = try await BedrockLogins.loopbackReturn(state: "state-1") { redirect in
            Task.detached {
                var wrong = URLComponents(url: redirect, resolvingAgainstBaseURL: false)!
                wrong.queryItems = [URLQueryItem(name: "code", value: "stolen"), URLQueryItem(name: "state", value: "other")]
                _ = try? await URLSession.shared.data(from: wrong.url!)
                var right = wrong
                right.queryItems = [URLQueryItem(name: "code", value: "auth-code"), URLQueryItem(name: "state", value: "state-1")]
                _ = try? await URLSession.shared.data(from: right.url!)
            }
        }
        XCTAssertEqual(redirect.host, "127.0.0.1")
        XCTAssertEqual(redirect.path, "/oauth/callback")
        XCTAssertEqual(fields["code"], "auth-code")
    }

    /// Bedrock's region is where the keys are used, not where they come from, so changing it keeps the sign-in.
    func testAnotherBedrockRegionKeepsTheSignIn() throws {
        var moved = login
        moved.region = "eu-central-1"
        XCTAssertTrue(moved.signsInLike(login))
        var elsewhere = login
        elsewhere.ssoRegion = "eu-central-1"
        XCTAssertFalse(elsewhere.signsInLike(login))
    }

    func testTypedLoginIsChecked() throws {
        let typed = try BedrockLogin.validated(startURL: " https://example.awsapps.com/start ", ssoRegion: "EU-West-1", region: "us-gov-west-1")
        XCTAssertEqual(typed.ssoRegion, "eu-west-1")
        XCTAssertFalse(typed.isComplete)
        XCTAssertThrowsError(try BedrockLogin.validated(startURL: "http://example.awsapps.com/start", ssoRegion: "eu-west-1", region: "eu-west-1"))
        XCTAssertThrowsError(try BedrockLogin.validated(startURL: "https://example.awsapps.com/start", ssoRegion: "eu-west-1", region: "evil.com/x"))
        // An access portal link on app.aws names its region, which is then used for Bedrock too unless another is given.
        let portal = try BedrockLogin.validated(startURL: "https://ssoins-0123456789abcdef.portal.ap-south-2.app.aws/", ssoRegion: "", region: "")
        XCTAssertEqual(portal.ssoRegion, "ap-south-2")
        XCTAssertEqual(portal.region, "ap-south-2")
        XCTAssertEqual(BedrockLogin.portalRegion(in: "https://ssoins-0123456789abcdef.portal.ap-south-2.app.aws/"), "ap-south-2")
        XCTAssertNil(BedrockLogin.portalRegion(in: "https://example.awsapps.com/start"))
        // A link copied from the browser's address bar signs in as the portal's own address.
        let pasted = try BedrockLogin.validated(startURL: "https://ssoins-0123456789abcdef.portal.ap-south-2.app.aws/#/", ssoRegion: "", region: "")
        XCTAssertEqual(pasted.startURL.absoluteString, "https://ssoins-0123456789abcdef.portal.ap-south-2.app.aws")
        XCTAssertEqual(pasted.ssoRegion, "ap-south-2")
        XCTAssertEqual(try BedrockLogin.validated(startURL: "https://example.awsapps.com/start/#/?tab=accounts", ssoRegion: "us-east-1",
                                                  region: "").startURL.absoluteString, "https://example.awsapps.com/start")
        XCTAssertThrowsError(try BedrockLogin.validated(startURL: "https://example.awsapps.com/start", ssoRegion: "", region: ""))
        XCTAssertEqual(login.siloAllowlist, ["bedrock-runtime.us-east-1.amazonaws.com:443", "bedrock.us-east-1.amazonaws.com:443"])
    }

    func testClaudeOnBedrockAsksTheBotsMessengerForKeys() throws {
        func settings(_ workspace: URL?) throws -> [String: Any] {
            let arguments = try ClaudeLaunch.arguments(sessionID: UUID(), resumeSession: false, model: nil, effort: nil,
                                                       restricted: true, bedrockWorkspace: workspace)
            let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
        }
        XCTAssertEqual(try settings(URL(fileURLWithPath: "/Bots/it's here"))["awsCredentialExport"] as? String,
                       #"'/Bots/it'\''s here/.agents/skills/messenger/messenger' --aws-credentials"#)
        XCTAssertNil(try settings(nil)["awsCredentialExport"])
        // How Claude Code ends a turn when the messenger has no keys because the sign-in ended: the bot pauses for sign-in.
        XCTAssertTrue(ClaudeProtocol.isAuthenticationFailure("API Error: Could not load AWS credentials · Could not load credentials from any providers. Check or refresh your AWS credentials and try again."))
    }

    func testOpenCodeOnBedrockGetsAnAWSProfileThatAsksTheBotsMessengerForKeys() throws {
        let workspace = root.appendingPathComponent("it's here", isDirectory: true)
        let environment = try login.openCodeEnvironment(workspace: workspace)
        let file = try XCTUnwrap(environment["AWS_CONFIG_FILE"])
        XCTAssertTrue(file.hasPrefix(workspace.path + "/"))
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), """
            [profile bedrock]
            credential_process = '\(workspace.path.replacingOccurrences(of: "'", with: #"'\''"#))/.agents/skills/messenger/messenger' --aws-credentials
            region = us-east-1

            """)
        XCTAssertEqual(environment["AWS_REGION"], "us-east-1")
        func config(_ environment: [String: String]) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(environment["OPENCODE_CONFIG_CONTENT"]).utf8)) as? [String: Any])
        }
        let bot = try config(environment)
        XCTAssertEqual((bot["provider"] as? [String: [String: [String: String]]])?["amazon-bedrock"]?["options"],
                       ["region": "us-east-1", "profile": "bedrock"])
        // A bot on Bedrock uses only Bedrock; the model list read for every bot keeps OpenCode's own providers.
        XCTAssertEqual(bot["enabled_providers"] as? [String], ["amazon-bedrock"])
        XCTAssertNil(try config(login.openCodeEnvironment(workspace: workspace, only: false))["enabled_providers"])
    }

    func testCodexOnBedrockUsesItsBuiltInProviderWithKeysFromTheBotsMessenger() throws {
        XCTAssertEqual(login.codexArguments(workspace: URL(fileURLWithPath: "/Bots/it's \"here\"")), [
            "-c", #"model_provider="amazon-bedrock-runtime""#,
            "-c", #"model_providers.amazon-bedrock-runtime.aws.region="us-east-1""#,
            "-c", #"model_providers.amazon-bedrock-runtime.aws.credential_export={command="/Bots/it's \"here\"/.agents/skills/messenger/messenger",args=["--aws-credentials"]}"#])
        // Bedrock's global inference IDs reach the models from every region, Europe's included.
        XCTAssertEqual(BedrockLogin.codexModel("gpt-6.3-astra"), "global.openai.gpt-6.3-astra")
        XCTAssertEqual(BedrockLogin.codexModel("us.openai.gpt-6.3-astra"), "us.openai.gpt-6.3-astra")
    }

    func testARestrictedCodexBotOnBedrockStartsWithoutAChatGPTLogin() throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle", isDirectory: true))
        try repository.prepare()
        let agent = try repository.createAgent(named: "Bedrock Bot", harnessIdentifier: "codex").agent
        let workspace = repository.storage(for: agent.id).workspace
        let home = repository.harnessProfiles.loginHome(try repository.harnessProfiles.create(provider: .codex, named: "Work"))
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home) { _, _ in nil })
        try RestrictedHarnessStorage.prepare(provider: .codex, workspace: workspace, loginHome: home, bedrock: true) { _, _ in nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".noodle/home/.codex/auth.json").path))
    }

    func testAnOpenCodeProfileCanSignInWithBedrock() throws {
        let store = HarnessProfileStore(root: root)
        let work = try store.create(provider: .openCode, named: "Work")
        _ = try store.setBedrock(login, for: work)
        XCTAssertEqual(try store.profile(work.id).bedrock, login)
    }

    func testAProfileSwitchesToBedrockAndBack() throws {
        let store = HarnessProfileStore(root: root)
        let work = try store.create(provider: .claudeCode, named: "Work")
        _ = try store.setBedrock(login, for: work)
        XCTAssertEqual(try store.profile(work.id).bedrock, login)
        _ = try store.setBedrock(nil, for: work)
        XCTAssertNil(try store.profile(work.id).bedrock)
        // The default login is made the first time it is switched.
        _ = try store.setBedrock(login, for: HarnessProfileStore.defaultRecord(.claudeCode))
        XCTAssertEqual(try store.defaultProfile(.claudeCode).bedrock, login)
        XCTAssertThrowsError(try store.setBedrock(login, for: try store.create(provider: .grokBuild, named: "Grok")))
    }

    func testARestrictedBotOnBedrockStartsWithoutAClaudeLoginAndLosesItsCopy() throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle", isDirectory: true))
        try repository.prepare()
        let agent = try repository.createAgent(named: "Bedrock Bot", harnessIdentifier: "claudeCode").agent
        let workspace = repository.storage(for: agent.id).workspace
        let profile = try repository.harnessProfiles.create(provider: .claudeCode, named: "Work")
        let home = repository.harnessProfiles.loginHome(profile)
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home) { _, _ in
            Data(#"{"claudeAiOauth":{"accessToken":"a"}}"#.utf8)
        }
        let copy = workspace.appendingPathComponent(".noodle/home/.claude/.credentials.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home, bedrock: true) { _, _ in nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertThrowsError(try RestrictedHarnessStorage.prepare(provider: .claudeCode, workspace: workspace, loginHome: home) { _, _ in nil })
    }

    /// AWS's own Signature Version 4 example: IAM ListUsers, signed on 30 August 2015.
    func testRequestsAreSignedAsAWSSpecifies() throws {
        var request = URLRequest(url: URL(string: "https://iam.amazonaws.com/?Action=ListUsers&Version=2010-05-08")!)
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2015-08-30T12:36:00Z"))
        AWSSignature.sign(&request, accessKeyID: "AKIDEXAMPLE", secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
                          sessionToken: nil, region: "us-east-1", service: "iam", date: date)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Amz-Date"), "20150830T123600Z")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                       "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/iam/aws4_request, "
                       + "SignedHeaders=content-type;host;x-amz-date, Signature=5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7")
    }

    /// The models a profile can run: those Bedrock offers in its region, on demand or through a cross-region
    /// profile, that AWS does not report as unauthorised, unentitled or elsewhere.
    func testTheModelsAProfileCanRunInItsRegion() async throws {
        let secrets = MemorySecrets()
        let profile = UUID()
        let expiry = Int(Date().timeIntervalSince1970) + 3_600
        try secrets.write(#"{"registration":{"clientID":"c","clientSecret":"s","expiresAt":\#(expiry)},"accessToken":"t","expiresAt":\#(expiry),"refreshToken":"r"}"#,
                          account: profile)
        let arn = "arn:aws:bedrock:eu-west-3::foundation-model/"
        let transport = RouteTransport([
            "/federation/credentials": keysReply("ASIA1").1,
            "/foundation-models": #"{"modelSummaries":[{"modelId":"moonshot.kimi-k3","inferenceTypesSupported":["ON_DEMAND"]},{"modelId":"zai.glm-5.3","inferenceTypesSupported":["ON_DEMAND"]},{"modelId":"anthropic.claude-fable-5","inferenceTypesSupported":["INFERENCE_PROFILE"]},{"modelId":"old.model","inferenceTypesSupported":["ON_DEMAND"],"modelLifecycle":{"status":"LEGACY"}}]}"#,
            "/inference-profiles": #"{"inferenceProfileSummaries":[{"inferenceProfileId":"eu.anthropic.claude-fable-5","status":"ACTIVE","models":[{"modelArn":"\#(arn)anthropic.claude-fable-5"}]}]}"#,
            "/foundation-model-availability/moonshot.kimi-k3": #"{"authorizationStatus":"AUTHORIZED","entitlementAvailability":"AVAILABLE","regionAvailability":"AVAILABLE"}"#,
            "/foundation-model-availability/zai.glm-5.3": #"{"authorizationStatus":"AUTHORIZED","entitlementAvailability":"NOT_AVAILABLE","regionAvailability":"AVAILABLE"}"#,
            "/foundation-model-availability/anthropic.claude-fable-5": #"{"authorizationStatus":"AUTHORIZED","entitlementAvailability":"AVAILABLE","regionAvailability":"AVAILABLE"}"#,
        ])
        var paris = login
        paris.region = "eu-west-3"
        let logins = BedrockLogins(secrets: secrets, transport: transport)
        let models = try await logins.models(profile: profile, login: paris)
        XCTAssertEqual(models, ["moonshot.kimi-k3", "eu.anthropic.claude-fable-5"])
        let listing = try XCTUnwrap(transport.requests.first { $0.url?.path == "/foundation-models" })
        XCTAssertEqual(listing.url?.host, "bedrock.eu-west-3.amazonaws.com")
        XCTAssertTrue(listing.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 Credential=ASIA1/") == true)
        XCTAssertTrue(listing.value(forHTTPHeaderField: "Authorization")?.contains("/eu-west-3/bedrock/aws4_request") == true)
        XCTAssertEqual(listing.value(forHTTPHeaderField: "X-Amz-Security-Token"), "t")
        // Kept for a while, so listing models again asks nothing.
        let asked = transport.requests.count
        _ = try await logins.models(profile: profile, login: paris)
        XCTAssertEqual(transport.requests.count, asked)
    }

    func testTheKeysCommandIsParsedButNotOfferedToBots() throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle", isDirectory: true))
        try repository.prepare()
        let agent = try repository.createAgent(named: "Bedrock Bot", harnessIdentifier: "claudeCode").agent
        let workspace = repository.storage(for: agent.id).workspace
        let result = MessengerCLI.runDirect(arguments: ["messenger", "--agent-directory", workspace.path, "--aws-credentials"])
        XCTAssertEqual(result.exitCode, 2)
        XCTAssertTrue(result.standardError.contains("Amazon Bedrock is not available"), result.standardError)
        XCTAssertFalse(MessengerDocumentation.cliHelp.contains("--aws-credentials"))
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}

/// Answers each path with its own reply; anything else is refused.
private final class RouteTransport: RemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let routes: [String: String]
    private(set) var requests: [URLRequest] = []
    init(_ routes: [String: String]) { self.routes = routes }
    func send(_ request: URLRequest) async throws -> RemoteHTTPResponse {
        let body = lock.withLock { requests.append(request); return routes[request.url?.path ?? ""] }
        return RemoteHTTPResponse(status: body == nil ? 403 : 200, headers: [:], lines: AsyncThrowingStream {
            $0.yield(body ?? #"{"message":"no"}"#); $0.finish()
        })
    }
}

/// Runs a step just before a token renewal is answered.
private final class HookTransport: RemoteTransport, @unchecked Sendable {
    let stub: StubTransport
    var beforeRefresh: (() -> Void)?
    init(_ stub: StubTransport) { self.stub = stub }
    func send(_ request: URLRequest) async throws -> RemoteHTTPResponse {
        if let body = request.httpBody, String(decoding: body, as: UTF8.self).contains(#""refresh_token""#) { beforeRefresh?() }
        return try await stub.send(request)
    }
}

private final class MemorySecrets: RemoteModelSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: String] = [:]
    func read(_ account: UUID) throws -> String? { lock.withLock { values[account] } }
    func write(_ key: String, account: UUID) throws { lock.withLock { values[account] = key } }
    func delete(_ account: UUID) throws { _ = lock.withLock { values.removeValue(forKey: account) } }
}
