// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ProductIdentity
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A harness login that reaches Claude through Amazon Bedrock in the person's AWS account, signed in with
/// IAM Identity Center (AWS SSO) as `aws configure sso` does: the person gives the start URL and its region, approves
/// a code in the browser, then picks an account and role. Kept in the profile's record; the sign-in itself, which can
/// mint keys, is in `BedrockLogins`' secrets.
public struct BedrockLogin: Codable, Hashable, Sendable {
    public var startURL: URL
    /// Where the organization's IAM Identity Center runs.
    public var ssoRegion: String
    /// Where Bedrock is called.
    public var region: String
    public var accountID: String?
    public var accountName: String?
    public var roleName: String?

    public init(startURL: URL, ssoRegion: String, region: String, accountID: String? = nil,
                accountName: String? = nil, roleName: String? = nil) {
        self.startURL = startURL; self.ssoRegion = ssoRegion; self.region = region
        self.accountID = accountID; self.accountName = accountName; self.roleName = roleName
    }

    /// From what the person typed, before an account and role are chosen. A region left empty is the one the
    /// portal link names, and Bedrock's is IAM Identity Center's.
    public static func validated(startURL rawURL: String, ssoRegion rawSSORegion: String, region rawRegion: String) throws -> BedrockLogin {
        let text = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        // Copied from the address bar, the link carries the page's own `#/…`; AWS knows the portal by its bare address.
        guard var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false else {
            throw HarnessSetupError("Enter the AWS access portal’s URL, such as https://example.awsapps.com/start.")
        }
        parts.fragment = nil; parts.query = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw HarnessSetupError("Enter the AWS access portal’s URL, such as https://example.awsapps.com/start.") }
        let typedSSORegion = rawSSORegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ssoRegion = typedSSORegion.isEmpty ? portalRegion(in: text) ?? "" : typedSSORegion
        let typedRegion = rawRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let region = typedRegion.isEmpty ? ssoRegion : typedRegion
        guard isRegion(ssoRegion) else { throw HarnessSetupError("Enter the region of IAM Identity Center, such as us-east-1.") }
        guard isRegion(region) else { throw HarnessSetupError("Enter the region to use Bedrock in, such as us-east-1.") }
        return BedrockLogin(startURL: url, ssoRegion: ssoRegion, region: region)
    }

    /// The region an access portal link on app.aws names, as in https://ssoins-….portal.us-east-1.app.aws; the
    /// older links on awsapps.com name none.
    public static func portalRegion(in link: String) -> String? {
        guard let host = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else { return nil }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count == 5, labels[1] == "portal", labels[3] == "app", labels[4] == "aws", isRegion(labels[2]) else { return nil }
        return labels[2]
    }

    /// AWS region names, such as eu-west-1 or us-gov-west-1; they also become host names.
    static func isRegion(_ text: String) -> Bool {
        text.range(of: #"^[a-z]{2}(-[a-z]+)+-[0-9]{1,2}$"#, options: .regularExpression) != nil
    }

    public var isComplete: Bool { accountID != nil && roleName != nil }

    /// The same sign-in, whatever account and role are picked from it and whichever region Bedrock is used in.
    public func signsInLike(_ other: BedrockLogin) -> Bool {
        startURL == other.startURL && ssoRegion == other.ssoRegion
    }

    /// What a siloed bot on this login may reach. Claude Code calls the runtime for its turns and the Bedrock
    /// service once to look up its models; measured on Claude Code 2.1.
    public var siloAllowlist: Set<String> {
        ["bedrock-runtime.\(region).amazonaws.com:443", "bedrock.\(region).amazonaws.com:443"]
    }

    /// Shown where a Claude login shows its email address.
    public var accountLabel: String {
        guard let roleName else { return "Amazon Bedrock" }
        return "Amazon Bedrock · \(accountName ?? accountID ?? "") (\(roleName))"
    }

    /// The environment that points Claude Code at Bedrock instead of Anthropic's service.
    public var claudeEnvironment: [String: String] { ["CLAUDE_CODE_USE_BEDROCK": "1", "AWS_REGION": region] }

    /// What a harness runs for its keys: the bot's Messenger, through the shell, so the path is quoted.
    public static func credentialCommand(workspace: URL) -> String {
        let path = workspace.appendingPathComponent(".agents/skills/messenger/\(MessengerCLI.executableName)").path
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "' " + MessengerCLI.awsCredentialsCommand
    }

    /// OpenCode turns on its Bedrock provider for this region and an AWS profile, in a file of the bot's own that
    /// gets its keys from the bot's Messenger as the AWS SDK asks. A bot uses `only` that provider; the model list
    /// read for every bot keeps the others.
    public func openCodeEnvironment(workspace: URL, only: Bool = true) throws -> [String: String] {
        let file = workspace.appendingPathComponent(".noodle/aws-config")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let config = "[profile \(Self.awsProfile)]\ncredential_process = \(Self.credentialCommand(workspace: workspace))\nregion = \(region)\n"
        try AtomicFile.write(Data(config.utf8), to: file)
        var provider: [String: Any] = ["provider": ["amazon-bedrock": ["options": ["region": region, "profile": Self.awsProfile]]]]
        if only { provider["enabled_providers"] = ["amazon-bedrock"] }
        return ["AWS_CONFIG_FILE": file.path, "AWS_REGION": region,
                "OPENCODE_CONFIG_CONTENT": String(decoding: try JSONSerialization.data(withJSONObject: provider, options: [.sortedKeys]), as: UTF8.self)]
    }

    static let awsProfile = "bedrock"

    /// Codex's settings for its built-in Bedrock provider, which runs the bot's Messenger for keys itself. Its
    /// runtime provider, which Claude Code's Bedrock also uses, rather than Mantle, Bedrock's OpenAI endpoint,
    /// which offers the newer models in few regions.
    public func codexArguments(workspace: URL) -> [String] {
        let messenger = workspace.appendingPathComponent(".agents/skills/messenger/\(MessengerCLI.executableName)").path
        let export = "{command=\(Self.tomlString(messenger)),args=[\(Self.tomlString(MessengerCLI.awsCredentialsCommand))]}"
        return ["-c", "model_provider=\"\(Self.codexProvider)\"",
                "-c", "model_providers.\(Self.codexProvider).aws.region=\(Self.tomlString(region))",
                "-c", "model_providers.\(Self.codexProvider).aws.credential_export=\(export)"]
    }

    private static let codexProvider = "amazon-bedrock-runtime"

    /// Bedrock's runtime serves OpenAI's models only through inference profiles; the global one reaches them from
    /// every region, so a model picked by its OpenAI name gets that profile's prefix.
    public static func codexModel(_ model: String) -> String {
        model.contains("openai.") ? model : "global.openai." + model
    }

    /// A TOML basic string, whose escapes are JSON's but for an escaped slash.
    private static func tomlString(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: (try? encoder.encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }
}

public struct BedrockAccount: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
}

/// The IAM Identity Center calls `aws sso login` makes, all JSON over HTTPS and none signed with AWS keys.
public struct AWSSSOClient: Sendable {
    public struct Registration: Codable, Sendable {
        let clientID: String
        let clientSecret: String
        let expiresAt: Date
    }

    public struct Session: Codable, Sendable {
        let registration: Registration
        var accessToken: String
        var expiresAt: Date
        var refreshToken: String?
    }

    struct RoleKeys {
        let accessKeyID: String
        let secretAccessKey: String
        let sessionToken: String
        let expiresAt: Date
    }

    let region: String
    let transport: any RemoteTransport

    init(region: String, transport: any RemoteTransport) {
        self.region = region
        self.transport = transport
    }

    private var oidc: URL { URL(string: "https://oidc.\(region).amazonaws.com")! }
    private var portal: URL { URL(string: "https://portal.sso.\(region).amazonaws.com")! }

    /// Where the browser returns, on any port of this Mac: the AWS CLI registers the same.
    static let redirectPath = "/oauth/callback"

    /// A public client that signs in through the browser and may renew its tokens, as the AWS CLI registers one.
    func register(issuer: URL) async throws -> Registration {
        let body = try await post("client/register", ["clientName": ProductIdentity.current.name, "clientType": "public",
                                                       "grantTypes": ["authorization_code", "refresh_token"],
                                                       "redirectUris": ["http://127.0.0.1" + Self.redirectPath],
                                                       "issuerUrl": issuer.absoluteString, "scopes": ["sso:account:access"]])
        guard let id = body["clientId"] as? String, let secret = body["clientSecret"] as? String else {
            throw HarnessSetupError("AWS did not register \(ProductIdentity.current.name) to sign in.")
        }
        let expiry = (body["clientSecretExpiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return Registration(clientID: id, clientSecret: secret, expiresAt: expiry ?? Date().addingTimeInterval(30 * 86_400))
    }

    /// IAM Identity Center's sign-in page, which sends the browser back to `redirect` with a code for `challenge`'s verifier.
    func authorizationPage(_ registration: Registration, redirect: URL, state: String, challenge: String) -> URL {
        var page = URLComponents(url: oidc.appendingPathComponent("authorize"), resolvingAgainstBaseURL: false)!
        page.queryItems = [URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: registration.clientID),
                           URLQueryItem(name: "redirect_uri", value: redirect.absoluteString), URLQueryItem(name: "state", value: state),
                           URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "scopes", value: "sso:account:access"),
                           URLQueryItem(name: "code_challenge", value: challenge)]
        return page.url!
    }

    func exchange(_ registration: Registration, code: String, verifier: String, redirect: URL) async throws -> Session {
        try await token(registration, ["grantType": "authorization_code", "code": code, "codeVerifier": verifier,
                                       "redirectUri": redirect.absoluteString])
    }

    /// A new access token from the refresh token; the AWS CLI does the same when its token runs out.
    func refresh(_ session: Session) async throws -> Session {
        guard let refreshToken = session.refreshToken, session.registration.expiresAt > Date() else { throw BedrockLogins.signInNeeded }
        do {
            var renewed = try await token(session.registration, ["grantType": "refresh_token", "refreshToken": refreshToken])
            if renewed.refreshToken == nil { renewed.refreshToken = refreshToken }
            return renewed
        } catch let error as OIDCError where (400..<500).contains(error.status) {
            // An ended session is refused as invalid_grant or invalid_request, among others; the AWS CLI signs in again on any.
            throw BedrockLogins.signInNeeded
        }
    }

    private func token(_ registration: Registration, _ fields: [String: Any]) async throws -> Session {
        let body = try await post("token", fields.merging(["clientId": registration.clientID,
                                                           "clientSecret": registration.clientSecret]) { $1 })
        guard let token = body["accessToken"] as? String else { throw HarnessSetupError("AWS did not return a sign-in token.") }
        let lifetime = (body["expiresIn"] as? NSNumber)?.doubleValue ?? 3_600
        return Session(registration: registration, accessToken: token, expiresAt: Date().addingTimeInterval(lifetime),
                       refreshToken: body["refreshToken"] as? String)
    }

    func accounts(_ session: Session) async throws -> [BedrockAccount] {
        try await pages("assignment/accounts", query: [], list: "accountList", session: session).compactMap { item in
            guard let id = item["accountId"] as? String else { return nil }
            return BedrockAccount(id: id, name: item["accountName"] as? String ?? id)
        }
    }

    func roles(_ session: Session, accountID: String) async throws -> [String] {
        try await pages("assignment/roles", query: [URLQueryItem(name: "account_id", value: accountID)], list: "roleList",
                        session: session).compactMap { $0["roleName"] as? String }
    }

    func roleKeys(_ session: Session, accountID: String, roleName: String) async throws -> RoleKeys {
        let body = try await get("federation/credentials", query: [URLQueryItem(name: "account_id", value: accountID),
                                                                   URLQueryItem(name: "role_name", value: roleName)], session: session)
        guard let keys = body["roleCredentials"] as? [String: Any], let id = keys["accessKeyId"] as? String,
              let secret = keys["secretAccessKey"] as? String, let token = keys["sessionToken"] as? String,
              let expiration = keys["expiration"] as? NSNumber else {
            throw HarnessSetupError("AWS did not return keys for the role.")
        }
        return RoleKeys(accessKeyID: id, secretAccessKey: secret, sessionToken: token,
                        expiresAt: Date(timeIntervalSince1970: expiration.doubleValue / 1000))
    }

    private func pages(_ path: String, query: [URLQueryItem], list: String, session: Session) async throws -> [[String: Any]] {
        var items: [[String: Any]] = [], next: String?
        repeat {
            let body = try await get(path, query: query + [URLQueryItem(name: "max_result", value: "100")]
                                     + (next.map { [URLQueryItem(name: "next_token", value: $0)] } ?? []), session: session)
            items += body[list] as? [[String: Any]] ?? []
            next = (body["nextToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } while next != nil && items.count < 10_000
        return items
    }

    private func post(_ path: String, _ fields: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: oidc.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        return try await send(request)
    }

    private func get(_ path: String, query: [URLQueryItem], session: Session) async throws -> [String: Any] {
        var components = URLComponents(url: portal.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query
        var request = URLRequest(url: components.url!)
        request.setValue(session.accessToken, forHTTPHeaderField: "x-amz-sso_bearer_token")
        do { return try await send(request) }
        catch let error as OIDCError where error.status == 401 || error.code == "UnauthorizedException" { throw BedrockLogins.signInNeeded }
    }

    private func send(_ request: URLRequest) async throws -> [String: Any] {
        var request = request
        request.timeoutInterval = 30
        let response = try await transport.send(request)
        var text = ""
        for try await line in response.lines { text += line + "\n"; if text.utf8.count > 4_194_304 { break } }
        let body = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        guard (200..<300).contains(response.status) else {
            // OIDC names the error in the body, the portal in a header such as `UnauthorizedException:...`.
            let header = response.headers.first { $0.key.lowercased() == "x-amzn-errortype" }?.value
            let code = body["error"] as? String ?? header.map { String($0.prefix { $0 != ":" }) } ?? "\(response.status)"
            HarnessLoginLog.logger.notice("bedrock refused \(request.url?.path ?? "", privacy: .public) status=\(response.status) error=\(code, privacy: .public) \(body["error_description"] as? String ?? body["message"] as? String ?? "", privacy: .public)")
            throw OIDCError(status: response.status, code: code,
                            message: body["error_description"] as? String ?? body["message"] as? String)
        }
        return body
    }

    struct OIDCError: LocalizedError {
        let status: Int
        let code: String
        let message: String?
        var errorDescription: String? { "AWS refused the request (\(message ?? code))." }
    }
}

#if canImport(Network)
@MainActor private final class LoopbackWait {
    private var continuation: CheckedContinuation<(redirect: URL, fields: [String: String]), Error>?
    private var listener: LoopbackCallbackListener?
    private var timeout: Task<Void, Never>?

    func start(_ continuation: CheckedContinuation<(redirect: URL, fields: [String: String]), Error>, redirect: URL, state: String,
               open: @escaping @MainActor (URL) -> Void) {
        self.continuation = continuation
        let refused = HarnessSetupError("This Mac could not get ready to receive the sign-in. Sign in again.")
        listener = LoopbackCallbackListener(address: redirect, ready: { open(redirect) }, failed: { [weak self] in
            self?.finish(.failure(refused))
        }, deliver: { [weak self] query in
            var parts = URLComponents()
            parts.percentEncodedQuery = query
            var fields: [String: String] = [:]
            for item in parts.queryItems ?? [] where fields[item.name] == nil { fields[item.name] = item.value ?? "" }
            // Another page's return, or a refusal, is not taken: the browser is told the sign-in ended.
            guard fields["state"] == state else { return false }
            self?.finish(.success((redirect, fields)))
            return fields["code"] != nil
        })
        if listener == nil { finish(.failure(refused)) }
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600 * 1_000_000_000)
            if !Task.isCancelled { self?.finish(.failure(HarnessSetupError("The sign-in took too long. Sign in again."))) }
        }
    }

    func finish(_ result: Result<(redirect: URL, fields: [String: String]), Error>) {
        timeout?.cancel(); timeout = nil
        listener?.cancel(); listener = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
#endif

/// Bedrock sign-ins, kept per profile, and the role keys minted from them. Bots never hold a sign-in: their
/// harness asks the app for keys, which this mints from the sign-in and keeps until shortly before they expire.
@MainActor public final class BedrockLogins {
    public static let shared = BedrockLogins()

    nonisolated static let signInNeeded = HarnessSetupError("The Amazon Bedrock sign-in ended. Sign in again in the profile’s settings.")

    /// Opens the sign-in page once the browser can return, then waits for it: where it returned and what it brought.
    public typealias BrowserReturn = @MainActor (_ state: String, _ open: @escaping @MainActor (_ redirect: URL) -> Void)
        async throws -> (redirect: URL, fields: [String: String])

    private let secrets: any RemoteModelSecrets
    private let transport: any RemoteTransport
    private let browserReturn: BrowserReturn
    private var keys: [UUID: AWSSSOClient.RoleKeys] = [:]
    private var catalogs: [UUID: (region: String, models: Set<String>, until: Date)] = [:]
    /// One renewal per profile at a time: bots starting together share it, and a refresh token is spent once.
    private var renewals: [UUID: Task<AWSSSOClient.Session, Error>] = [:]

    public init(secrets: (any RemoteModelSecrets)? = nil, transport: any RemoteTransport = URLSessionRemoteTransport(),
                browserReturn: BrowserReturn? = nil) {
        #if canImport(Security)
        self.secrets = secrets ?? RemoteModelKeychain(service: "\(ProductIdentity.current.name) Amazon Bedrock sign-in")
        #else
        self.secrets = secrets ?? NoRemoteModelSecrets()
        #endif
        self.transport = transport
        self.browserReturn = browserReturn ?? Self.loopbackReturn
    }

    /// Signs in through IAM Identity Center's own page in the browser, as `aws sso login` does, and keeps the sign-in.
    /// The challenge has no code: its page returns to this Mac by itself.
    public func signIn(profile: UUID, login: BedrockLogin,
                       onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws {
        let client = AWSSSOClient(region: login.ssoRegion, transport: transport)
        let registration = try await client.register(issuer: login.startURL)
        let verifier = (0..<64).map { _ in String(Self.verifierCharacters.randomElement()!) }.joined()
        let state = UUID().uuidString
        let (redirect, fields) = try await browserReturn(state) { redirect in
            onChallenge(HarnessSignInChallenge(url: client.authorizationPage(registration, redirect: redirect, state: state,
                                                                              challenge: Self.challenge(for: verifier)), code: ""))
        }
        try Task.checkCancellation()
        guard fields["state"] == state else { throw HarnessSetupError("The sign-in did not finish. Sign in again.") }
        guard let code = fields["code"], !code.isEmpty else {
            throw HarnessSetupError(fields["error"] == "access_denied" ? "The sign-in was denied in the browser."
                                    : "The sign-in did not finish (\(fields["error_description"] ?? fields["error"] ?? "no code")). Sign in again.")
        }
        try save(try await client.exchange(registration, code: code, verifier: verifier, redirect: redirect), profile: profile)
    }

    private static let verifierCharacters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// PKCE's S256 challenge: the verifier's SHA-256, base64url without padding.
    private static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Listens on a loopback port of this Mac until the browser returns there with this sign-in's state.
    public static func loopbackReturn(state: String, open: @escaping @MainActor (URL) -> Void) async throws -> (redirect: URL, fields: [String: String]) {
        #if canImport(Network)
        let redirect = URL(string: "http://127.0.0.1:\(Int.random(in: 49_152...65_535))\(AWSSSOClient.redirectPath)")!
        let wait = LoopbackWait()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                wait.start(continuation, redirect: redirect, state: state, open: open)
            }
        } onCancel: {
            Task { @MainActor in wait.finish(.failure(CancellationError())) }
        }
        #else
        throw HarnessSetupError("Signing in to Amazon Bedrock needs a browser on this computer.")
        #endif
    }

    public func hasSignIn(profile: UUID) -> Bool { (try? session(profile)) != nil }

    /// Whether the sign-in can still mint keys, renewing its token if it ran out.
    public func isSignedIn(profile: UUID, login: BedrockLogin) async throws -> Bool {
        guard login.isComplete, try session(profile) != nil else { return false }
        do { _ = try await current(profile, login: login); return true }
        catch let error as HarnessSetupError where error.message == Self.signInNeeded.message { return false }
    }

    public func accounts(profile: UUID, login: BedrockLogin) async throws -> [BedrockAccount] {
        let session = try await current(profile, login: login)
        return try await AWSSSOClient(region: login.ssoRegion, transport: transport).accounts(session)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func roles(profile: UUID, login: BedrockLogin, accountID: String) async throws -> [String] {
        let session = try await current(profile, login: login)
        return try await AWSSSOClient(region: login.ssoRegion, transport: transport).roles(session, accountID: accountID).sorted()
    }

    /// Keys for the login's role, printed so both Claude Code's `awsCredentialExport` and an AWS `credential_process` read them.
    public func credentials(profile: UUID, login: BedrockLogin) async throws -> String {
        let keys = try await roleKeys(profile, login: login)
        let fields = ["AccessKeyId": keys.accessKeyID, "SecretAccessKey": keys.secretAccessKey,
                      "SessionToken": keys.sessionToken, "Expiration": ISO8601DateFormatter().string(from: keys.expiresAt)]
        // Claude Code reads the keys under Credentials; the AWS SDK's credential_process, as OpenCode uses it, at the top.
        var object: [String: Any] = fields
        object["Version"] = 1
        object["Credentials"] = fields
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The Bedrock models the login's account can run in its region, kept for an hour; see `BedrockCatalog`.
    public func models(profile: UUID, login: BedrockLogin) async throws -> Set<String> {
        if let kept = catalogs[profile], kept.region == login.region, kept.until > Date() { return kept.models }
        let models = try await BedrockCatalog(region: login.region, keys: try await roleKeys(profile, login: login),
                                              transport: transport).models()
        catalogs[profile] = (login.region, models, Date().addingTimeInterval(3_600))
        return models
    }

    private func roleKeys(_ profile: UUID, login: BedrockLogin) async throws -> AWSSSOClient.RoleKeys {
        guard let accountID = login.accountID, let roleName = login.roleName else { throw Self.signInNeeded }
        if let cached = keys[profile], cached.expiresAt > Date().addingTimeInterval(300) { return cached }
        let session = try await current(profile, login: login)
        let minted = try await AWSSSOClient(region: login.ssoRegion, transport: transport)
            .roleKeys(session, accountID: accountID, roleName: roleName)
        keys[profile] = minted
        return minted
    }

    /// Forgets the sign-in and its keys; the profile keeps where it signs in.
    public func signOut(profile: UUID) throws {
        Self.log("signed out", profile)
        renewals[profile]?.cancel()
        renewals[profile] = nil
        keys[profile] = nil
        catalogs[profile] = nil
        try secrets.delete(profile)
    }

    /// Whether keys minted from the sign-in are still good: a refusal while they are is not about signing in.
    public func hasKeys(profile: UUID) -> Bool { keys[profile].map { $0.expiresAt > Date() } ?? false }

    /// Keys minted for the earlier account or role are no longer the ones to hand out.
    public func forgetKeys(profile: UUID) { keys[profile] = nil; catalogs[profile] = nil }

    private func current(_ profile: UUID, login: BedrockLogin) async throws -> AWSSSOClient.Session {
        if let renewal = renewals[profile] { return try await renewal.value }
        guard let session = try session(profile) else { throw Self.signInNeeded }
        guard session.expiresAt <= Date().addingTimeInterval(60) else { return session }
        let client = AWSSSOClient(region: login.ssoRegion, transport: transport)
        let renewal = Task { try await client.refresh(session) }
        renewals[profile] = renewal
        defer { renewals[profile] = nil }
        Self.log("renewing", profile, "token-left=\(Int(session.expiresAt.timeIntervalSinceNow))s refresh-token=\(session.refreshToken != nil)")
        // A sign-in made while the renewal was out is newer than either outcome, so it stays.
        do {
            let renewed = try await renewal.value
            if let stored = try self.session(profile), stored.accessToken != session.accessToken { return stored }
            try save(renewed, profile: profile)
            return renewed
        } catch let error as HarnessSetupError where error.message == Self.signInNeeded.message {
            if let stored = try self.session(profile), stored.accessToken != session.accessToken { return stored }
            Self.log("forgetting", profile, "renewal refused")
            try? secrets.delete(profile)
            throw error
        } catch {
            Self.log("renewal failed", profile, "\(error)")
            throw error
        }
    }

    private func session(_ profile: UUID) throws -> AWSSSOClient.Session? {
        guard let text = try secrets.read(profile) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(AWSSSOClient.Session.self, from: Data(text.utf8)) }
        catch { Self.log("unreadable", profile, "\(error)"); return nil }
    }

    /// What happened to a profile's sign-in, never its tokens.
    private static func log(_ event: String, _ profile: UUID, _ detail: String = "") {
        HarnessLoginLog.logger.notice("bedrock \(event, privacy: .public) profile=\(profile.uuidString.prefix(8), privacy: .public) \(detail, privacy: .public)")
    }

    private func save(_ session: AWSSSOClient.Session, profile: UUID) throws {
        Self.log("saved", profile, "token-lasts=\(Int(session.expiresAt.timeIntervalSinceNow))s refresh-token=\(session.refreshToken != nil)")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        try secrets.write(String(decoding: try encoder.encode(session), as: UTF8.self), account: profile)
        keys[profile] = nil
    }
}
