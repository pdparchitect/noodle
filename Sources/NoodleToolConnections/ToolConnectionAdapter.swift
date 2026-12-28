// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
import NoodleCore
import ProductIdentity

/// Answers for the connections an app serves itself rather than through an MCP server: the app's own code
/// calling a service's API. Results are shaped as MCP's, so bots use them as they use any other connection.
public protocol ToolConnectionAdapter: Sendable {
    /// The tools, as an MCP tools/list result.
    func tools(for connection: ToolConnection) async throws -> Data
    /// One call with its JSON arguments, as an MCP tools/call result. `access` reaches the service with the
    /// connection's credentials.
    func call(_ tool: String, arguments: Data, connection: ToolConnection, access: ToolConnectionAccess) async throws -> Data
    /// The tool that reads in full what `alerts` finds, for an adapter whose service has a feed of new and serious things,
    /// which the app then watches for every connection it serves; nil for one without, such as a lookup service.
    var watchedTool: String? { get }
    /// What the service raised from `since` on, at most `ServiceAlert.most` of it, newest first.
    func alerts(since: Date, connection: ToolConnection, access: ToolConnectionAccess) async throws -> [ServiceAlert]
    /// How far each check for alerts reads back from the newest one seen, as the service lists some after their time.
    var alertLookBack: TimeInterval { get }
    /// How many requests the service takes at once from one connection, for a service known to refuse a burst
    /// beyond that; nil for no limit. The rest wait their turn.
    var simultaneousRequests: Int? { get }
    /// How long a call may take, for one that reads far more than usual, such as a whole fleet; other calls on its
    /// connection then run beside it. Nil for the usual limit, one call at a time.
    func timeLimit(_ tool: String, arguments: Data, scripted: Bool) -> TimeInterval?
    /// What the adapter adds to the connection's skill; nil for nothing.
    func skillText(for connection: ToolConnection) -> String?
}

public extension ToolConnectionAdapter {
    var watchedTool: String? { nil }
    var simultaneousRequests: Int? { nil }
    func skillText(for connection: ToolConnection) -> String? { nil }
    func timeLimit(_ tool: String, arguments: Data, scripted: Bool) -> TimeInterval? { nil }
    var alertLookBack: TimeInterval { AlertWatch.overlap }
    func alerts(since: Date, connection: ToolConnection, access: ToolConnectionAccess) async throws -> [ServiceAlert] { [] }
}

/// Diagnostics for tool calls. Bearer tokens, URLs, arguments, response bodies and raw errors are excluded.
public enum ToolAdapterDiagnostics {
    /// Count each decoded page once, including empty pages. Available only while the call is running.
    public static func recordPage(records: Int) {
        ConnectionCallMetrics.current?.recordPage(records: records)
    }

    struct Context: Sendable {
        let connection: UUID
        let adapter: String
        let operation: String
    }

    @TaskLocal static var context: Context?
    /// A provider-defined feed name, never a request argument or customer-supplied identifier.
    @TaskLocal public static var feed: String?
    private static let logger = ProductLog(.current, .tools)

    public enum Failure: String, Sendable {
        case authentication, permission, rateLimit, providerRefusal, invalidInput, notFound, unreadable
        case http, network, timeout, responseTooLarge, lifecycle, other
    }

    public static func failure(_ kind: Failure, code: Int = 0) {
        failure(kind, code: code, requestID: nil)
    }

    fileprivate static func failure(_ kind: Failure, code: Int, requestID: String?) {
        guard let context else { return }
        let request = requestID.flatMap { value -> String? in
            guard value.utf8.count <= 128, value.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }) else { return nil }
            return DiagnosticScrubber.identifier(value) ?? DiagnosticScrubber.text(value)
        } ?? "-"
        logger.warning("event=adapter-failure adapter=\(context.adapter, privacy: .public) connection=\(context.connection.uuidString, privacy: .public) operation=\(context.operation, privacy: .public) feed=\(feed ?? "-", privacy: .public) kind=\(kind.rawValue, privacy: .public) code=\(code) request=\(request, privacy: .public)")
    }

    /// Use only the registered name of an adapter operation.
    public static func withOperation<Value>(_ operation: String, run: () async throws -> Value) async rethrows -> Value {
        let named = context.map { Context(connection: $0.connection, adapter: $0.adapter, operation: operation) }
        return try await $context.withValue(named, operation: run)
    }

    static func failure(_ error: any Error) {
        switch error {
        case is CancellationError: break
        case let error as URLError where error.code == .cancelled: break
        case let error as URLError:
            failure(error.code == .timedOut ? .timeout : .network, code: error.errorCode)
        case ToolConnectionServiceError.network(let status): failure(.http, code: status)
        case ToolConnectionServiceError.timedOut: failure(.timeout)
        case ToolConnectionServiceError.responseTooLarge: failure(.responseTooLarge)
        case ToolConnectionServiceError.signInRequired, ToolConnectionServiceError.authorizationRefused:
            failure(.authentication)
        case ToolConnectionServiceError.notAllowed: failure(.permission)
        case ToolConnectionServiceError.revoked: failure(.lifecycle)
        default: failure(.other)
        }
    }
}

/// How an adapter reaches its service: only the connection's own host, over its own scheme (HTTPS, or HTTP for a
/// service on this Mac or the local network), with the connection's credentials added and never shown to it. Redirects are not followed, so they cannot carry the credentials away.
public struct ToolConnectionAccess: Sendable {
    let endpoint: URL
    let authorization: ConnectionAuthorization?
    /// The connection's share of its service, for a service that takes only so many requests at once.
    let gate: RequestGate?
    /// Waits the given seconds before a request is tried again.
    let pause: @Sendable (Double) async throws -> Void
    let configuration: @Sendable () -> URLSessionConfiguration
    /// Whether a script made the call, so its result need not be kept short for a bot to read.
    public let scripted: Bool
    private let workspace: URL?
    private let authorize: @Sendable () async -> Bool
    private let refreshAccessToken: (@Sendable () async throws -> (token: String, expiresAt: Date, scope: String?))?
    static let limit = 8 * 1_048_576

    init(endpoint: URL, authorization: ConnectionAuthorization?, gate: RequestGate? = nil,
         pause: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
         scripted: Bool = false, workspace: URL? = nil, authorize: @escaping @Sendable () async -> Bool = { true },
         refreshAccessToken: (@Sendable () async throws -> (token: String, expiresAt: Date, scope: String?))? = nil,
         configuration: @escaping @Sendable () -> URLSessionConfiguration) {
        self.endpoint = endpoint; self.authorization = authorization; self.gate = gate; self.pause = pause; self.configuration = configuration
        self.scripted = scripted; self.workspace = workspace; self.authorize = authorize; self.refreshAccessToken = refreshAccessToken
    }
    private func url(_ request: URLRequest) -> URL? { request.url }

    /// A fresh short-lived OAuth token, without the stored refresh token or client secret. An adapter must
    /// explicitly request it; authentication never adds an operation to an adapter's tool list.
    public func freshAccessToken() async throws -> (token: String, expiresAt: Date, scope: String?) {
        guard await authorize() else { throw ToolConnectionServiceError.revoked }
        guard let refreshAccessToken else { throw ToolConnectionError.message("This connection cannot obtain a fresh OAuth access token.") }
        let token = try await refreshAccessToken()
        guard await authorize() else { throw ToolConnectionServiceError.revoked }
        return token
    }

    /// Writes private output in the calling agent's workspace. No path is taken from tool arguments, and these
    /// bytes never enter an MCP result. Providers decide the contents and describe the returned relative path.
    public func writePrivateFile(_ data: Data, named name: String) async throws -> String {
        guard let workspace else { throw ToolConnectionError.message("This operation needs an agent workspace.") }
        guard !data.isEmpty, data.count <= 1_048_576 else { throw ToolConnectionError.message("The private file is empty or too large.") }
        try Task.checkCancellation()
        guard await authorize() else { throw ToolConnectionServiceError.revoked }
        let mailbox = try WorkspaceMailbox(workspace: workspace, path: ".noodle/private-files", create: true)
        try mailbox.writeNewData(data, named: name)
        do {
            try Task.checkCancellation()
            guard await authorize() else { throw ToolConnectionServiceError.revoked }
            return ".noodle/private-files/" + name
        } catch { mailbox.remove(name); throw error }
    }

    /// Access with no credentials at all to one public service an adapter consults beside its own, such as a
    /// DNS-over-HTTPS resolver: only that endpoint's host and scheme, no redirects followed, as for any connection, and
    /// each try given up after `timeout` seconds.
    public static func anonymous(_ endpoint: URL, timeout: TimeInterval) -> ToolConnectionAccess {
        ToolConnectionAccess(endpoint: endpoint, authorization: nil, configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = timeout
            return configuration
        })
    }

    /// For an AWS connection signed in through IAM Identity Center: every account its sign-in covers.
    public func awsAccounts() async throws -> [AWSAccount] {
        guard case .awsOrganisation(let organisation)? = authorization else { throw Self.notIdentityCenter }
        return try await Self.awsIdentityCenter("account-list") { try await organisation.accounts() }
    }

    /// The same access, signing as the connection's role in one of the accounts its sign-in covers.
    public func awsAccount(_ id: String) async throws -> ToolConnectionAccess {
        guard case .awsOrganisation(let organisation)? = authorization else { throw Self.notIdentityCenter }
        let keys = try await Self.awsIdentityCenter("account-role-credentials") { try await organisation.keys(id, false) }
        return ToolConnectionAccess(endpoint: endpoint, authorization: .aws(keys, defaultRegion: organisation.region),
                                    gate: gate, pause: pause, configuration: configuration)
    }

    /// For an AWS connection signed in through IAM Identity Center: every role its sign-in may take in one of its
    /// accounts, the connection's own and any other, as Identity Center would give keys for each.
    public func awsRoles(_ account: String) async throws -> [String] {
        guard case .awsOrganisation(let organisation)? = authorization else { throw Self.notIdentityCenter }
        return try await Self.awsIdentityCenter("account-role-list") { try await organisation.roles(account) }
    }

    /// Fresh keys for the connection's configured role. The adapter owns the operation's inputs and output format.
    public func awsRoleCredentials(_ account: String) async throws -> (accessKeyID: String, secretAccessKey: String, sessionToken: String, expiresAt: Date) {
        guard await authorize() else { throw ToolConnectionServiceError.revoked }
        guard case .awsOrganisation(let organisation)? = authorization else { throw Self.notIdentityCenter }
        let keys = try await Self.awsIdentityCenter("account-role-credentials") { try await organisation.keys(account, true) }
        guard let token = keys.sessionToken, !token.isEmpty, let expiry = keys.expiresAt, expiry > Date() else {
            throw ToolConnectionServiceError.invalidMetadata
        }
        guard await authorize() else { throw ToolConnectionServiceError.revoked }
        return (keys.accessKeyID, keys.secretAccessKey, token, expiry)
    }

    private static func awsIdentityCenter<Value>(_ feed: String, run: () async throws -> Value) async throws -> Value {
        try await ToolAdapterDiagnostics.$feed.withValue(feed) {
            do { return try await run() }
            catch {
                ToolAdapterDiagnostics.failure(error)
                throw error
            }
        }
    }

    private static let notIdentityCenter = ToolConnectionError.message("This connection does not sign in through AWS IAM Identity Center.")

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // An organisation's sign-in signs nothing itself: each request goes as one account's role.
        if case .awsOrganisation? = authorization { throw ToolConnectionError.message("Name the AWS account the request is for.") }
        let host = url(request)?.host?.lowercased() ?? "", home = endpoint.host?.lowercased() ?? ""
        let reachable = host == home || authorization?.reaches(host, from: home) == true
        guard let url = request.url, url.scheme?.lowercased() == endpoint.scheme?.lowercased(), reachable, url.port == endpoint.port, url.user == nil else {
            throw ToolConnectionError.message("A tool adapter may only reach its own service.")
        }
        var request = request
        var googleToken: String?
        if case .google(_, _, let current) = authorization {
            guard await authorize() else { throw ToolConnectionServiceError.revoked }
            googleToken = try await current(nil)
        }
        authorization?.apply(to: &request, googleToken: googleToken)
        // A service that turned the request away for now gets it again after a pause, as long as a bot would wait.
        var attempt = 1, waited = 0.0
        while true {
            let (data, response): (Data, HTTPURLResponse)
            do { (data, response) = try await send(request) }
            catch {
                ToolAdapterDiagnostics.failure(error)
                throw error
            }
            let status = response.statusCode
            let throttled = status == 429 || Self.isQuotaRefusal(status, data)
                || (authorization?.signsForAWS == true && Self.isAWSThrottle(status, data))
            if throttled { ConnectionCallMetrics.current?.rateLimited() }
            // Renew at most once for this page. A refusal of a write must never replay it.
            if response.statusCode == 401, let rejected = googleToken, Self.isRead(request.httpMethod),
               case .google(_, _, let current) = authorization, Self.canRenewGoogleAccess(data) {
                guard await authorize() else { throw ToolConnectionServiceError.revoked }
                let renewed = try await current(rejected)
                guard await authorize() else { throw ToolConnectionServiceError.revoked }
                if renewed != rejected {
                    googleToken = nil
                    authorization?.apply(to: &request, googleToken: renewed)
                    Retries.record()
                    continue
                }
            }
            guard attempt < Self.attempts,
                  let pause = Self.pause(after: response, throttled: throttled, method: request.httpMethod, attempt: attempt),
                  waited + pause <= Self.patience else {
                // A resource lookup can use a 404 to confirm absence. A failed operation logs it separately.
                if !(200..<300).contains(status), status != 404 {
                    let kind: ToolAdapterDiagnostics.Failure = switch status {
                    case _ where throttled: .rateLimit
                    case 401: .authentication
                    case 403: .permission
                    default: .http
                    }
                    let requestID = response.value(forHTTPHeaderField: "x-request-id")
                        ?? response.value(forHTTPHeaderField: "x-amzn-requestid")
                        ?? response.value(forHTTPHeaderField: "x-ms-request-id")
                    ToolAdapterDiagnostics.failure(kind, code: status, requestID: requestID)
                }
                return (data, response)
            }
            attempt += 1
            waited += pause
            ConnectionCallMetrics.current?.waitingToRetry(true)
            defer { ConnectionCallMetrics.current?.waitingToRetry(false) }
            try await self.pause(pause)
            Retries.record()
        }
    }

    static let attempts = 4, patience = 30.0

    private static func isRead(_ method: String?) -> Bool {
        ["GET", "HEAD"].contains(method?.uppercased() ?? "GET")
    }

    // Google can report configuration problems as 401. Preserve the original refusal for the adapter.
    private static func canRenewGoogleAccess(_ data: Data) -> Bool {
        let reason = String(decoding: data, as: UTF8.self)
        return !googleScopeMissing(reason) && !googleAPIDisabled(reason)
    }

    public static func googleScopeMissing(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        return lower.contains("insufficient authentication scopes") || lower.contains("access_token_scope_insufficient")
    }

    public static func googleAPIDisabled(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        return lower.contains("has not been used in project") || lower.contains("service_disabled") || lower.contains("it is disabled")
    }

    /// How long to wait before sending a request again, or nil when it should not be: only when the service was rate
    /// limiting, or could not answer a read. A write it could not answer may still have been done, so it never goes twice.
    /// A request signed for AWS is also tried again when AWS throttled it, which it says with a 400 or 503 naming a
    /// throttling error rather than a 429; AWS did nothing with such a request, so even a write goes again, as AWS's own
    /// SDKs send it. Only AWS's requests are read that way, so no other service's 400 is ever sent twice.
    private static func pause(after response: HTTPURLResponse, throttled: Bool, method: String?, attempt: Int) -> Double? {
        guard throttled || (response.statusCode == 503 && isRead(method)) else { return nil }
        if let asked = response.value(forHTTPHeaderField: "Retry-After").flatMap(retryAfter) { return asked }
        return Double(1 << (attempt - 1)) * Double.random(in: 0.5...1)
    }

    /// Retry-After in seconds, or as an HTTP date.
    private static func retryAfter(_ value: String) -> Double? {
        if let seconds = Double(value.trimmingCharacters(in: .whitespaces)) { return seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }

    /// Whether a 403 is a quota or rate limit rather than missing permission, as Google says it, in the reason of
    /// its JSON error or its status.
    public static func isQuotaRefusal(_ status: Int, _ data: Data) -> Bool {
        guard status == 403, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return false }
        if error["status"] as? String == "RESOURCE_EXHAUSTED" { return true }
        let reasons = ((error["errors"] as? [[String: Any]]) ?? []).compactMap { $0["reason"] as? String }
            + ((error["details"] as? [[String: Any]]) ?? []).compactMap { $0["reason"] as? String }
        return reasons.contains { ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded", "RATE_LIMIT_EXCEEDED"].contains($0) }
    }

    /// The error codes AWS throttles with, as its SDKs list them, less those that may mean the request is still being
    /// done, such as a transaction in progress: each says AWS did nothing with the request, so even a write may go
    /// again.
    static let awsThrottles: Set<String> = ["Throttling", "ThrottlingException", "ThrottledException", "RequestThrottledException",
                                            "TooManyRequestsException", "ProvisionedThroughputExceededException", "RequestLimitExceeded",
                                            "RequestThrottled", "SlowDown", "EC2ThrottledException"]

    /// Where AWS puts the code of an error in XML, the whole path from the answer's root: its Query APIs' ErrorResponse,
    /// EC2's Response, and S3's bare Error. A Code anywhere else, such as in a listing's items, is not an error's.
    static let awsErrorCodePaths: Set<[String]> = [["ErrorResponse", "Error", "Code"], ["Response", "Errors", "Error", "Code"], ["Error", "Code"]]

    /// Whether AWS turned a request away because too many came: a 400, 429 or 503 whose error, in AWS's own envelope,
    /// is a throttling one. JSON APIs name it in the answer's own __type or code, XML APIs in the Code of the error the
    /// answer is; a code found anywhere else is never taken for one.
    public static func isAWSThrottle(_ status: Int, _ data: Data) -> Bool {
        guard [400, 429, 503].contains(status) else { return false }
        let code: String?
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            code = (object["__type"] ?? object["code"] ?? object["Code"]) as? String
        } else {
            code = AWSErrorCode.read(data)
        }
        guard let name = code?.split(separator: "#").last.map(String.init)?.split(separator: ":").first.map(String.init) else { return false }
        return awsThrottles.contains(name)
    }

    /// One try, in turn with the connection's other requests when its service takes only so many at once.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await gate?.enter()
        do {
            let answer = try await reach(request)
            await gate?.leave()
            return answer
        } catch {
            await gate?.leave()
            throw error
        }
    }

    private func reach(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // The guard on MCP traffic takes only public HTTPS and turns every answer but a success into an error. An adapter
        // checks its own requests above, and reads the service's status to say what went wrong, so it goes without it.
        let configuration = configuration()
        configuration.protocolClasses = configuration.protocolClasses?.filter { $0 != MCPGuardedHTTP.self }
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        ConnectionCallMetrics.current?.startRequest()
        var receivedResponse = false
        defer { ConnectionCallMetrics.current?.endRequest(receivedResponse: receivedResponse) }
        let (data, response) = try await session.data(for: request, limit: Self.limit, tooLarge: ToolConnectionServiceError.responseTooLarge)
        guard let http = response as? HTTPURLResponse else { throw ToolConnectionServiceError.network(0) }
        receivedResponse = true
        return (data, http)
    }
}

/// Lets at most `limit` requests through at once; the rest wait their turn, in the order they came.
actor RequestGate {
    private let limit: Int
    private var running = 0
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) { self.limit = max(1, limit) }

    /// How many requests are waiting their turn.
    var queued: Int { waiting.count }

    /// Waits for a place, giving up its turn if cancelled meanwhile.
    func enter() async throws {
        guard running >= limit else { running += 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, Error>) -> Void in
                if Task.isCancelled { turn.resume(throwing: CancellationError()) } else { waiting.append((id: id, turn: turn)) }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    private func abandon(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(throwing: CancellationError())
    }

    /// Hands the place to the longest waiting request, if any.
    func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().turn.resume() }
    }
}

/// The requests a bot's call or an alert check sent again, after its service rate limited them or could not answer,
/// so its line in the tool's activity can say so.
public final class Retries: @unchecked Sendable {
    /// The count for whatever this task, and the tasks it starts, send.
    @TaskLocal public static var counting: Retries?
    private let lock = NSLock()
    private var count = 0

    public init() {}
    public var total: Int { lock.withLock { count } }
    static func record() {
        counting?.add()
        ConnectionCallMetrics.current?.retried()
    }
    func add() { lock.withLock { count += 1 } }

    /// What a line of activity adds for them: nothing when there were none.
    public var shown: String { Self.shown(total) }

    static func shown(_ count: Int) -> String {
        switch count {
        case ...0: ""
        case 1: "1 request retried"
        default: "\(count) requests retried"
        }
    }
}

/// An AWS account a connection signed in through IAM Identity Center may use.
public struct AWSAccount: Equatable, Sendable {
    public let id: String
    public let name: String
    public let email: String?
    public init(id: String, name: String, email: String?) { self.id = id; self.name = name; self.email = email }
}

/// What an AWS connection signed in through Identity Center reaches: the accounts its sign-in covers, the roles it may
/// take in each, and keys for the connection's role in one of them, got when first asked for.
struct AWSOrganisation: Sendable {
    /// Where requests go unless they name another region.
    let region: String
    let accounts: @Sendable () async throws -> [AWSAccount]
    let keys: @Sendable (String, Bool) async throws -> ConnectionAWSKey
    /// Every role the sign-in may take in one account.
    let roles: @Sendable (String) async throws -> [String]
}

/// How a request proves who its connection is: a header, or for a service that takes its key only there, a
/// parameter in its address.
enum ConnectionAuthorization: Sendable {
    case header(String, String)
    case parameter(String, String)
    /// Signed with one account's AWS keys, for the service and region each request's address names.
    case aws(ConnectionAWSKey, defaultRegion: String)
    /// An organisation's Identity Center sign-in, which signs as one of its accounts once the adapter names it.
    case awsOrganisation(AWSOrganisation)
    /// A Google access token, good for every googleapis.com service its scopes allow.
    case google(String, scopes: Set<String>, current: @Sendable (_ rejected: String?) async throws -> String)
    /// A Duo Admin API application's integration key and secret key, which sign each request rather than going with it.
    case duo(integrationKey: String, secretKey: String)

    /// Whether each request is signed for AWS with one account's keys, so AWS's own way of saying it throttled a request
    /// is read.
    var signsForAWS: Bool {
        if case .aws = self { return true }
        return false
    }

    /// Workspace connections are saved at the Admin SDK host. Only the specific sibling APIs named
    /// by their preset's scopes can receive the same Google sign-in.
    func reaches(_ host: String, from home: String) -> Bool {
        switch self {
        case .google(_, let scopes, _) where home == "admin.googleapis.com":
            switch host {
            case "cloudidentity.googleapis.com": return scopes.contains("https://www.googleapis.com/auth/cloud-identity.policies.readonly")
            case "openidconnect.googleapis.com": return scopes.contains("https://www.googleapis.com/auth/userinfo.email")
            case "chromemanagement.googleapis.com":
                return scopes.contains("https://www.googleapis.com/auth/chrome.management.reports.readonly")
                    || scopes.contains("https://www.googleapis.com/auth/chrome.management.profiles.readonly")
            default: return false
            }
        case .aws, .awsOrganisation, .google: return host.hasSuffix("." + home)
        case .header, .parameter, .duo: return false
        }
    }

    func apply(to request: inout URLRequest, googleToken: String? = nil) {
        switch self {
        case .header(let name, let value):
            request.setValue(value, forHTTPHeaderField: name)
        case .google(let token, _, _):
            request.setValue("Bearer " + (googleToken ?? token), forHTTPHeaderField: "Authorization")
        case .parameter(let name, let value):
            guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
            components.queryItems = (components.queryItems ?? []).filter { $0.name != name } + [URLQueryItem(name: name, value: value)]
            // A token may hold characters a query keeps as they are, such as + and /.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "/", with: "%2F")
            request.url = components.url ?? url
        case .aws(let key, let defaultRegion):
            guard let host = request.url?.host, let scope = AWSSignature.scope(of: host, defaultRegion: defaultRegion) else { return }
            AWSSignature.sign(&request, key: key, region: scope.region, service: scope.service)
        case .duo(let integrationKey, let secretKey):
            DuoSignature.sign(&request, integrationKey: integrationKey, secretKey: secretKey)
        case .awsOrganisation:
            break
        }
    }
}

/// The Code of the error an AWS XML answer is, read only at the places AWS's error envelopes put it.
private final class AWSErrorCode: NSObject, XMLParserDelegate {
    private var path: [String] = []
    private var text = ""
    private var code: String?

    static func read(_ data: Data) -> String? {
        let reader = AWSErrorCode()
        let parser = XMLParser(data: data)
        // An answer never reaches out for entities it names.
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { return nil }
        return reader.code
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        path.append(name)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if code == nil, ToolConnectionAccess.awsErrorCodePaths.contains(path) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { code = value }
        }
        path.removeLast()
        text = ""
    }
}
