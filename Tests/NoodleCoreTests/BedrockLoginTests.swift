import XCTest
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

    /// What IAM Identity Center answers a sign-in whose code is approved on the second poll.
    private func signInReplies(tokenLifetime: Int) -> [(Int, String)] {
        let expiry = Int(Date().timeIntervalSince1970) + 90 * 86_400
        return [(200, #"{"clientId":"client","clientSecret":"secret","clientSecretExpiresAt":\#(expiry)}"#),
                (200, #"{"deviceCode":"device","userCode":"ABCD-EFGH","verificationUriComplete":"https://device.sso.eu-west-1.amazonaws.com/?user_code=ABCD-EFGH","expiresIn":600,"interval":1}"#),
                (400, #"{"error":"authorization_pending"}"#),
                (200, #"{"accessToken":"token-1","expiresIn":\#(tokenLifetime),"refreshToken":"refresh-1"}"#)]
    }

    private func keysReply(_ id: String) -> (Int, String) {
        let expiry = Int64(Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1000)
        return (200, #"{"roleCredentials":{"accessKeyId":"\#(id)","secretAccessKey":"s","sessionToken":"t","expiration":\#(expiry)}}"#)
    }

    func testSignInShowsTheCodeThenMintsAndKeepsKeysForTheRole() async throws {
        let transport = StubTransport(responses: signInReplies(tokenLifetime: 3_600) + [
            (200, #"{"accountList":[{"accountId":"111122223333","accountName":"Prod"}]}"#),
            keysReply("AKIA1")])
        let logins = BedrockLogins(secrets: MemorySecrets(), transport: transport)
        let profile = UUID()
        var challenge: HarnessSignInChallenge?
        try await logins.signIn(profile: profile, login: login) { challenge = $0 }
        XCTAssertEqual(challenge?.code, "ABCD-EFGH")
        XCTAssertEqual(challenge?.url.host, "device.sso.eu-west-1.amazonaws.com")
        XCTAssertEqual(try body(transport.requests[1])["startUrl"] as? String, "https://example.awsapps.com/start")
        XCTAssertEqual(try body(transport.requests[0])["scopes"] as? [String], ["sso:account:access"])

        let accounts = try await logins.accounts(profile: profile, login: login)
        XCTAssertEqual(accounts, [BedrockAccount(id: "111122223333", name: "Prod")])
        XCTAssertEqual(transport.requests[4].value(forHTTPHeaderField: "x-amz-sso_bearer_token"), "token-1")
        XCTAssertEqual(transport.requests[4].url?.host, "portal.sso.eu-west-1.amazonaws.com")

        let printed = try await logins.credentials(profile: profile, login: login)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(printed.utf8)) as? [String: Any])
        let keys = object["Credentials"] as? [String: String]
        XCTAssertEqual(keys?["AccessKeyId"], "AKIA1")
        XCTAssertNotNil(keys?["Expiration"])
        // The same keys at the top, as an AWS credential_process prints them for OpenCode.
        XCTAssertEqual(object["Version"] as? Int, 1)
        XCTAssertEqual(object["AccessKeyId"] as? String, "AKIA1")
        XCTAssertEqual(object["SessionToken"] as? String, "t")
        XCTAssertEqual(transport.requests[5].url?.query?.contains("role_name=Bedrock"), true)
        // Kept until shortly before they expire, so a second bot asking makes no request.
        _ = try await logins.credentials(profile: profile, login: login)
        XCTAssertEqual(transport.requests.count, 6)
    }

    func testAnExpiredTokenIsRenewedAndAnEndedSessionNeedsSigningInAgain() async throws {
        let transport = StubTransport(responses: signInReplies(tokenLifetime: 0) + [
            (200, #"{"accessToken":"token-2","expiresIn":3600}"#), keysReply("AKIA2")])
        let secrets = MemorySecrets()
        let logins = BedrockLogins(secrets: secrets, transport: transport)
        let profile = UUID()
        try await logins.signIn(profile: profile, login: login) { _ in }
        _ = try await logins.credentials(profile: profile, login: login)
        let renewal = try body(transport.requests[4])
        XCTAssertEqual(renewal["grantType"] as? String, "refresh_token")
        XCTAssertEqual(renewal["refreshToken"] as? String, "refresh-1")
        XCTAssertEqual(transport.requests[5].value(forHTTPHeaderField: "x-amz-sso_bearer_token"), "token-2")

        let ended = StubTransport(responses: signInReplies(tokenLifetime: 0) + [(400, #"{"error":"invalid_grant"}"#)])
        let other = BedrockLogins(secrets: secrets, transport: ended)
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
        let logins = BedrockLogins(secrets: MemorySecrets(), transport: transport)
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
        let logins = BedrockLogins(secrets: secrets, transport: transport)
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
