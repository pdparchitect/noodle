// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MCP
import NoodleCore
import ProductIdentity

public actor ToolConnectionService {
    private let credentialStorageFailure: ToolConnectionServiceError?
    private let credentials: any MCPCredentialStorage
    private let tokens: any ConnectionTokenStorage
    private let clients: any ConnectionClientSecretStorage
    private let awsSessions: any ConnectionAWSSessionStorage
    private let oauth: MCPOAuth
    private let httpConfiguration: @Sendable () -> URLSessionConfiguration
    /// Ends when the next call on the connection may start.
    private var queues: [UUID: Task<Void, Never>] = [:]
    private var queueTickets: [UUID: UUID] = [:]
    private var requests: [UUID: [UUID: MCPActiveRequest]] = [:]
    private var epochs: [UUID: Int] = [:]
    private var authenticating: Set<UUID> = []
    private var serverIcons: [UUID: [Icon]] = [:]
    private var adapters: [String: any ToolConnectionAdapter] = [:]
    /// Each adapted connection's share of a service that takes only so many requests at once, kept across its calls.
    var gates: [UUID: RequestGate] = [:]
    /// Long reads and alert checks can overlap. Share the current Google access token and serialize
    /// renewal per connection, so each page need not consult the Keychain.
    private struct GoogleAccess {
        let gate = RequestGate(limit: 1)
        var token: String?
        var expiresAt = Date.distantPast
    }
    private var googleAccess: [UUID: GoogleAccess] = [:]
    /// The accounts each Identity Center sign-in covers, as last listed, and when.
    private var awsAccountLists: [UUID: (accounts: [AWSAccount], listed: Date)] = [:]
    /// Each Identity Center connection's role keys, by account, while they last.
    private var awsRoleKeys: [UUID: [String: ConnectionAWSKey]] = [:]
    /// The app whose sign-ins these are, which a sign-in through an organisation's own client returns to.
    private let bundleIdentifier: String?
    /// With a credential directory, use the encrypted store, with the host's `credentialKey` or else systemd's key;
    /// otherwise use platform storage.
    public init(namespace: String, credentialDirectory: URL? = nil, credentialKey: Data? = nil,
                credentialEnvironment: [String: String] = ProcessInfo.processInfo.environment) {
        if let credentialDirectory {
            do {
                let storage = try credentialKey.map { try ConnectionFileStorage(directory: credentialDirectory, key: $0) }
                    ?? ConnectionFileStorage(directory: credentialDirectory, environment: credentialEnvironment)
                credentials = storage.store(namespace: namespace, kind: "oauth")
                tokens = storage.store(namespace: namespace, kind: "token")
                clients = storage.store(namespace: namespace, kind: "client")
                awsSessions = storage.store(namespace: namespace, kind: "aws")
                credentialStorageFailure = nil
                ProductLog(.hub, .access).notice("Tool credential storage ready.")
            } catch {
                let failure = (error as? ToolConnectionServiceError) ?? .encryptedCredentialStorage
                if let directory = ConnectionFileStorage.existingDirectory(credentialDirectory) {
                    // Keep deletion available while locked, without creating a store or accepting new sign-ins.
                    credentials = EncryptedConnectionStore(directory: directory, key: nil, namespace: namespace, kind: "oauth")
                    tokens = EncryptedConnectionStore(directory: directory, key: nil, namespace: namespace, kind: "token")
                    clients = EncryptedConnectionStore(directory: directory, key: nil, namespace: namespace, kind: "client")
                    awsSessions = EncryptedConnectionStore(directory: directory, key: nil, namespace: namespace, kind: "aws")
                } else {
                    let unavailable = NoConnectionCredentials(failure: failure)
                    credentials = unavailable; tokens = unavailable; clients = unavailable; awsSessions = unavailable
                }
                credentialStorageFailure = failure
                ProductLog(.hub, .access).warning("Tool credential storage unavailable: \(failure.localizedDescription, privacy: .public)")
            }
        } else {
            #if canImport(Security)
            credentialStorageFailure = nil
            credentials = ConnectionKeychainStore<MCPCredentials>(service: namespace + ".mcp.oauth",
                                                           label: "\(ProductIdentity.current.name) tool sign-in")
            tokens = ConnectionKeychainStore<ConnectionToken>(service: namespace + ".mcp.token", label: "\(ProductIdentity.current.name) tool token")
            clients = ConnectionKeychainStore<ConnectionClientSecret>(service: namespace + ".mcp.client",
                                                        label: "\(ProductIdentity.current.name) tool client secret")
            awsSessions = ConnectionKeychainStore<ConnectionAWSSession>(service: namespace + ".mcp.aws-sso", label: "\(ProductIdentity.current.name) AWS sign-in")
            #else
            credentialStorageFailure = .credentialStorage
            credentials = NoConnectionCredentials()
            tokens = NoConnectionCredentials()
            clients = NoConnectionCredentials()
            awsSessions = NoConnectionCredentials()
            #endif
        }
        oauth = MCPOAuth()
        httpConfiguration = Self.guardedConfiguration
        bundleIdentifier = Bundle.main.bundleIdentifier
    }
    /// systemd's key for a server, which its private shares are encrypted with too; nil where it was given none.
    public static func serverKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> Data? {
        guard let path = environment["CREDENTIALS_DIRECTORY"], !path.isEmpty,
              let directory = try? WorkspaceMailbox(workspace: URL(fileURLWithPath: path), path: ""),
              let key = try? directory.read(ConnectionFileStorage.keyName, limit: 32), key.count == 32 else { return nil }
        return key
    }
    /// Sessions that reach only public HTTPS services, and give up after 90 seconds.
    static let guardedConfiguration: @Sendable () -> URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MCPGuardedHTTP.self]
        configuration.timeoutIntervalForResource = 90
        return configuration
    }
    init(credentials: any MCPCredentialStorage, tokens: any ConnectionTokenStorage = MemoryConnectionTokens(),
         clients: any ConnectionClientSecretStorage = MemoryConnectionClientSecrets(),
         awsSessions: any ConnectionAWSSessionStorage = MemoryConnectionAWSSessions(),
         oauth: MCPOAuth, httpConfiguration: @escaping @Sendable () -> URLSessionConfiguration,
         bundleIdentifier: String? = Bundle.main.bundleIdentifier,
         credentialStorageFailure: ToolConnectionServiceError? = nil) {
        self.credentialStorageFailure = credentialStorageFailure
        self.bundleIdentifier = bundleIdentifier
        self.credentials = credentials; self.tokens = tokens; self.clients = clients; self.awsSessions = awsSessions
        self.oauth = oauth; self.httpConfiguration = httpConfiguration
    }
    /// The adapters this app serves connections with, by the name connections give.
    public func useAdapters(_ adapters: [String: any ToolConnectionAdapter]) {
        self.adapters = adapters
    }
    /// Runtime availability is separate from a preset's configuration and its owner's authentication.
    public func hasAdapter(_ name: String) -> Bool { adapters[name] != nil }

    /// Whether the connection holds what it signs in with, its sign-in checked as using it checks it: against the
    /// account's own client, scopes and, for one whose sign-in server is its own, that server.
    public func hasCredentials(_ connection: ToolConnection) -> Bool {
        let id = connection.id
        if (try? tokens.load(id)) != nil || (try? clients.load(id)) != nil { return true }
        if let session = try? awsSessions.load(id), session.accessToken != nil || session.refreshToken != nil { return true }
        guard let stored = try? credentials.load(id), stored.accessToken != nil, stored.endpoint == connection.endpoint else { return false }
        let configuration = Self.oauthConfiguration(for: connection, bundleIdentifier: bundleIdentifier)
        if configuration == nil, Self.signsInAtItsOwnServer(connection) { return false }
        return (try? oauth.validateConfiguration(stored, configuration: configuration)) != nil
    }
    /// What asking the service to revoke a connection's sign-in or key came to.
    public enum Revocation: Equatable, Sendable {
        /// The service revoked it, or no longer knew it.
        case revoked
        /// The service offers no way to revoke it through its API; it is only forgotten here.
        case notOffered
        /// The service could not be asked, or refused; it is still forgotten here.
        case failed(String)
    }

    /// Asks the service to revoke what this connection signed in with or was given: an OAuth sign-in at its
    /// revocation endpoint, or a key its catalogue entry says how to revoke. Nothing is forgotten here.
    public func revoke(_ connection: ToolConnection) async -> Revocation {
        if connection.awsIdentityCenter != nil {
            guard let session = try? awsSessions.load(connection.id), let token = session.accessToken else { return .notOffered }
            do { try await identityCenter.logout(region: session.region, accessToken: token); return .revoked }
            catch { return .failed(Self.revocationFailure(error)) }
        }
        if let stored = try? credentials.load(connection.id), stored.endpoint == connection.endpoint,
           stored.refreshToken != nil || stored.accessToken != nil {
            let configured = Self.oauthConfiguration(for: connection)
            let endpoint: URL?
            if Self.signsInAtItsOwnServer(connection) {
                // Only where the account's checked details say, never an address the saved sign-in carries.
                guard let configured else { return .failed("This connection's details no longer fit its tool, so its sign-in was sent nowhere.") }
                endpoint = configured.revocationEndpoint
            } else {
                endpoint = stored.revocationEndpoint ?? configured?.revocationEndpoint
            }
            guard let endpoint else { return .notOffered }
            do { try await oauth.revoke(stored, at: endpoint); return .revoked }
            catch { return .failed(Self.revocationFailure(error)) }
        }
        guard let revocation = ToolCatalog.definition(for: connection).flatMap({ tool -> TokenRevocation? in
            if case .connection(let configuration) = tool.configuration { return configuration.tokenRevocation }
            return nil
        }), connection.usesToken, let token = try? tokens.load(connection.id), token.endpoint == connection.endpoint else {
            return .notOffered
        }
        do {
            var address = connection.endpoint
            if revocation.path.hasPrefix("/") {
                var root = URLComponents(url: connection.endpoint, resolvingAgainstBaseURL: false)
                root?.path = revocation.path; root?.query = nil
                guard let url = root?.url else { return .notOffered }
                address = url
            } else {
                address = revocation.path.split(separator: "/").reduce(address) { $0.appendingPathComponent(String($1)) }
            }
            var request = URLRequest(url: address)
            request.httpMethod = revocation.method
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let body = revocation.body {
                // The key goes in as a JSON string, so whatever it holds stays inside its quotes.
                let quoted = String(decoding: try JSONEncoder().encode(token.value), as: UTF8.self)
                request.httpBody = Data(body.replacingOccurrences(of: "\"{token}\"", with: quoted).utf8)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let authorization: ConnectionAuthorization? = revocation.authorized
                ? try await self.authorization(for: connection, epoch: epochs[connection.id, default: 0], deadline: Date().addingTimeInterval(30))
                : nil
            let access = ToolConnectionAccess(endpoint: connection.endpoint, authorization: authorization, configuration: httpConfiguration)
            let (_, response) = try await access.data(for: request)
            // A key the service no longer accepts is as good as revoked.
            return (200..<300).contains(response.statusCode) || response.statusCode == 401 ? .revoked
                : .failed("The service answered \(response.statusCode).")
        } catch { return .failed(Self.revocationFailure(error)) }
    }

    /// Revokes what the connection holds at the service where it can, then forgets it here whatever the service said.
    public func signOut(_ connection: ToolConnection) async -> Revocation {
        let result = await revoke(connection)
        try? disconnect(connection.id)
        return result
    }

    private nonisolated static func revocationFailure(_ error: Error) -> String {
        error is ToolConnectionServiceError || error is ToolConnectionError ? error.localizedDescription : "The service could not be reached."
    }

    public func disconnect(_ id: UUID) throws {
        epochs[id, default: 0] += 1
        let pending = requests.removeValue(forKey: id) ?? [:]
        for request in pending.values {
            request.completion.finish(.failure(ToolConnectionServiceError.revoked))
            request.task.cancel()
        }
        queues[id] = nil
        queueTickets[id] = nil
        gates[id] = nil
        googleAccess[id] = nil
        serverIcons[id] = nil
        try credentials.remove(id)
        try tokens.remove(id)
        try clients.remove(id)
        try awsSessions.remove(id)
        awsAccountLists[id] = nil
        awsRoleKeys[id] = nil
    }

    private var identityCenter: AWSIdentityCenter { AWSIdentityCenter(configuration: httpConfiguration) }

    /// Signs an AWS connection in through its organisation's IAM Identity Center. `approve` is given the code and the
    /// page it is approved on, for the person to open; the sign-in completes once they have approved it there.
    public func signInWithAWS(_ connection: ToolConnection, progress: @Sendable (String) async -> Void = { _ in },
                              approve: @Sendable (_ code: String, _ page: URL) async -> Void) async throws {
        guard Organisation.allows(Organisation.action(for: connection)) else { throw ToolConnectionServiceError.notAllowed }
        if let credentialStorageFailure { throw credentialStorageFailure }
        guard let center = connection.awsIdentityCenter else {
            throw ToolConnectionError.message("This connection does not sign in through AWS IAM Identity Center.")
        }
        guard !authenticating.contains(connection.id) else { throw ToolConnectionServiceError.signInRequired }
        try Task.checkCancellation()
        authenticating.insert(connection.id)
        defer { authenticating.remove(connection.id) }
        let epoch = epochs[connection.id, default: 0]
        do {
            await progress("Finding your organisation's sign-in…")
            // The client registered last time is used again while it lasts a day more; registering is free but each one stays listed.
            let saved = try awsSessions.load(connection.id).flatMap { $0.startURL == center.startURL ? $0 : nil }
            let region: String
            if let known = saved?.region { region = known } else { region = try await identityCenter.region(of: center.startURL) }
            try checkActive(connection.id, epoch: epoch)
            var client = saved?.client
            if client.map({ $0.expiresAt < Date().addingTimeInterval(86_400) }) ?? true {
                client = try await identityCenter.register(region: region, startURL: center.startURL,
                                                           name: "\(ProductIdentity.current.name) — " + connection.name)
                try checkActive(connection.id, epoch: epoch)
            }
            let approval = try await identityCenter.startApproval(region: region, client: client!, startURL: center.startURL)
            try checkActive(connection.id, epoch: epoch)
            await progress("Approve code \(approval.userCode) in your browser…")
            await approve(approval.userCode, approval.page)
            var interval = max(1, approval.interval)
            var tokens: AWSIdentityCenter.Tokens?
            while tokens == nil {
                try await Task.sleep(for: .seconds(interval))
                try checkActive(connection.id, epoch: epoch)
                guard Date() < approval.expiresAt else {
                    throw ToolConnectionError.message("The code expired before it was approved. Connect again.")
                }
                do { tokens = try await identityCenter.token(region: region, client: client!, approval: approval) }
                catch AWSIdentityCenter.Pending.waiting { continue }
                catch AWSIdentityCenter.Pending.slower { interval += 5 }
            }
            try checkActive(connection.id, epoch: epoch)
            try awsSessions.save(ConnectionAWSSession(startURL: center.startURL, region: region, client: client!,
                                                      accessToken: tokens!.accessToken, expiresAt: tokens!.expiresAt,
                                                      refreshToken: tokens!.refreshToken), id: connection.id)
            awsAccountLists[connection.id] = nil
            awsRoleKeys[connection.id] = nil
        } catch {
            try checkActive(connection.id, epoch: epoch)
            throw error
        }
    }

    /// Signs a connection in with a code: `approve` is given the code and the service's page to approve it on, for the
    /// person to open, and the sign-in completes once they have. For services that sign native apps in only this way.
    public func signInWithCode(_ connection: ToolConnection, progress: @Sendable (String) async -> Void = { _ in },
                               approve: @Sendable (_ code: String, _ page: URL) async -> Void) async throws {
        guard Organisation.allows(Organisation.action(for: connection)) else { throw ToolConnectionServiceError.notAllowed }
        if let credentialStorageFailure { throw credentialStorageFailure }
        guard let configuration = Self.oauthConfiguration(for: connection), let start = configuration.deviceAuthorizationEndpoint else {
            throw ToolConnectionError.message("This connection does not sign in with a code.")
        }
        guard let client = configuration.clients.first else { throw ToolConnectionError.message("Enter the client ID first.") }
        // One that used a token or a client secret before signs in now; they would otherwise still count as its sign-in.
        try tokens.remove(connection.id)
        try clients.remove(connection.id)
        guard !authenticating.contains(connection.id) else { throw ToolConnectionServiceError.signInRequired }
        try Task.checkCancellation()
        authenticating.insert(connection.id)
        defer { authenticating.remove(connection.id) }
        let epoch = epochs[connection.id, default: 0]
        do {
            guard let pending = try MCPOAuth.preconfiguredCredentials(endpoint: connection.endpoint, redirect: client.redirectURI,
                                                                       configuration: configuration) else { throw ToolConnectionServiceError.invalidMetadata }
            await progress("Asking for a code…")
            let approval = try await oauth.startDeviceApproval(pending, at: start)
            try checkActive(connection.id, epoch: epoch)
            await progress("Approve code \(approval.userCode) in your browser…")
            await approve(approval.userCode, approval.page)
            var interval = approval.interval
            var signedIn: MCPCredentials?
            while signedIn == nil {
                try await Task.sleep(for: .seconds(interval))
                try checkActive(connection.id, epoch: epoch)
                guard Date() < approval.expiresAt else {
                    throw ToolConnectionError.message("The code expired before it was approved. Connect again.")
                }
                do { signedIn = try await oauth.deviceToken(pending, approval: approval, configuration: configuration) }
                catch MCPOAuth.DevicePending.waiting { continue }
                catch MCPOAuth.DevicePending.slower { interval += 5 }
            }
            try checkActive(connection.id, epoch: epoch)
            try credentials.save(signedIn!, id: connection.id)
        } catch {
            try checkActive(connection.id, epoch: epoch)
            throw error
        }
    }

    /// The connection's Identity Center sign-in with an access token good for a minute more, renewed with its refresh
    /// token first when it is not. One the service no longer renews means signing in again.
    private func awsSession(_ connection: ToolConnection, epoch: Int, deadline: Date) async throws -> (ConnectionAWSSession, String) {
        guard let center = connection.awsIdentityCenter, var session = try awsSessions.load(connection.id),
              session.startURL == center.startURL else { throw ToolConnectionServiceError.signInRequired }
        if let token = session.accessToken, (session.expiresAt ?? .distantPast) > Date().addingTimeInterval(60) { return (session, token) }
        guard let refreshToken = session.refreshToken else { throw ToolConnectionServiceError.signInRequired }
        do {
            let renewed = try await identityCenter.refresh(region: session.region, client: session.client, refreshToken: refreshToken)
            try checkActive(connection.id, epoch: epoch, deadline: deadline)
            session.accessToken = renewed.accessToken
            session.expiresAt = renewed.expiresAt
            session.refreshToken = renewed.refreshToken ?? refreshToken
            try awsSessions.save(session, id: connection.id)
            return (session, renewed.accessToken)
        } catch ToolConnectionServiceError.signInRequired {
            try checkActive(connection.id, epoch: epoch, deadline: deadline)
            session.accessToken = nil; session.expiresAt = nil; session.refreshToken = nil
            try awsSessions.save(session, id: connection.id)
            throw ToolConnectionServiceError.signInRequired
        }
    }

    /// The accounts the sign-in covers, listed again after five minutes.
    private func awsAccounts(_ connection: ToolConnection, epoch: Int, deadline: Date) async throws -> [AWSAccount] {
        if let listed = awsAccountLists[connection.id], listed.listed > Date().addingTimeInterval(-300) { return listed.accounts }
        let (session, token) = try await awsSession(connection, epoch: epoch, deadline: deadline)
        let accounts = try await identityCenter.accounts(region: session.region, accessToken: token)
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        awsAccountLists[connection.id] = (accounts, Date())
        return accounts
    }

    /// Keys for the connection's role in `account`, got again five minutes before they expire. An account where the
    /// person has no such role says which roles they do have there.
    private func awsKeys(_ connection: ToolConnection, account: String, epoch: Int, deadline: Date, fresh: Bool = false) async throws -> ConnectionAWSKey {
        guard let role = connection.awsIdentityCenter?.role else { throw ToolConnectionServiceError.signInRequired }
        guard account.count == 12, account.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw ToolConnectionError.message("Name the AWS account by its 12-digit ID.")
        }
        if !fresh, let key = awsRoleKeys[connection.id]?[account], (key.expiresAt ?? .distantPast) > Date().addingTimeInterval(300) { return key }
        let (session, token) = try await awsSession(connection, epoch: epoch, deadline: deadline)
        do {
            let key = try await identityCenter.keys(region: session.region, accessToken: token, account: account, role: role)
            try checkActive(connection.id, epoch: epoch, deadline: deadline)
            awsRoleKeys[connection.id, default: [:]][account] = key
            return key
        } catch is AWSIdentityCenter.RoleMissing {
            let roles = (try? await identityCenter.roles(region: session.region, accessToken: token, account: account)) ?? []
            throw ToolConnectionError.message("The sign-in has no \(role) role in account \(account)."
                + (roles.isEmpty ? " It has no roles there." : " Its roles there: \(roles.sorted().joined(separator: ", "))."))
        }
    }

    /// Every role the sign-in may take in `account`, whatever the connection's own role is.
    private func awsRoles(_ connection: ToolConnection, account: String, epoch: Int, deadline: Date) async throws -> [String] {
        guard account.count == 12, account.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw ToolConnectionError.message("Name the AWS account by its 12-digit ID.")
        }
        let (session, token) = try await awsSession(connection, epoch: epoch, deadline: deadline)
        let roles = try await identityCenter.roles(region: session.region, accessToken: token, account: account)
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        return roles
    }

    /// Keeps the client ID and secret a connection exchanges for access tokens, in place of signing in.
    /// A new pair starts afresh: no token got with the old one is used again.
    public func saveClientCredentials(clientID: String, secret: String, for connection: ToolConnection) throws {
        guard Organisation.allows(Organisation.action(for: connection)) else { throw ToolConnectionServiceError.notAllowed }
        if let credentialStorageFailure { throw credentialStorageFailure }
        guard let exchange = connection.clientCredentials else {
            throw ToolConnectionError.message("This connection does not use a client ID and secret.")
        }
        func line(_ value: String, _ name: String) throws -> String {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 4_096, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw ToolConnectionError.message("Paste the \(name) on one line.")
            }
            return value
        }
        try clients.save(ConnectionClientSecret(endpoint: connection.endpoint, tokenEndpoint: exchange.tokenEndpoint,
                                         clientID: line(clientID, "client ID"), clientSecret: line(secret, "client secret")),
                         id: connection.id)
    }

    /// Keeps the token a token connection sends, in place of signing in. Surrounding spaces are
    /// dropped; a token is one line, since it goes in a request header.
    public func saveToken(_ token: String, for connection: ToolConnection) throws {
        guard Organisation.allows(Organisation.action(for: connection)) else { throw ToolConnectionServiceError.notAllowed }
        if let credentialStorageFailure { throw credentialStorageFailure }
        guard connection.usesToken else {
            throw ToolConnectionError.message("This connection signs in through the browser, not with a token.")
        }
        let header = connection.tokenHeader ?? connection.tokenParameter ?? ""
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 8_192, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ToolConnectionError.message("Paste the token on one line.")
        }
        try tokens.save(ConnectionToken(endpoint: connection.endpoint, header: header, value: value), id: connection.id)
    }
    public func icon(for connection: ToolConnection) async -> Data? {
        await MCPIcon.load(serverIcons[connection.id] ?? [], endpoint: connection.endpoint)
    }
    /// Whether `url` is a loopback address a sign-in returns to, for a service that registers neither the app's
    /// address nor a relay page; the app listens there while the sign-in lasts.
    public nonisolated static func isLoopbackRedirect(_ url: URL) -> Bool { MCPOAuth.isLoopbackRelay(url) }
    public nonisolated static func configuredRedirectURI(for endpoint: URL,
                                                         bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> URL? {
        configuredRedirectURI(connectionConfiguration(for: endpoint), bundleIdentifier: bundleIdentifier)
    }
    /// Where the connection's sign-in returns, found from the account, so one whose address holds its own details,
    /// such as an Okta org's domain, is found too.
    public nonisolated static func configuredRedirectURI(for connection: ToolConnection,
                                                         bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> URL? {
        configuredRedirectURI(connectionConfiguration(for: connection), settings: connection.settings, bundleIdentifier: bundleIdentifier)
    }
    private nonisolated static func configuredRedirectURI(_ configuration: ToolConnectionConfiguration?, settings: [String: String]? = nil,
                                                          bundleIdentifier: String?) -> URL? {
        guard let configuration, let oauth = configuration.oauth else { return nil }
        if let key = configuration.oauthClientField, oauth.clients.isEmpty || settings?[key] != nil {
            return bundleIdentifier.flatMap(accountClientRedirect)
        }
        return oauth.clients.first { $0.bundleIdentifier == bundleIdentifier }?.redirectURI
    }
    private nonisolated static func accountClientRedirect(_ bundleIdentifier: String) -> URL? {
        URL(string: MCPOAuthConfiguration.accountRedirectURI(for: bundleIdentifier))
    }
    /// Whether the connection signs in through the browser: an MCP server's that keeps no key and is not open, or one
    /// the app's adapter answers whose catalogue entry names how to sign in, as Google's do.
    public nonisolated static func signsInThroughBrowser(_ connection: ToolConnection) -> Bool {
        connection.authentication == .oauth
    }
    /// Whether it needs nothing from the person: an open MCP server, or the app's own adapter answering it without a
    /// key or a sign-in.
    public nonisolated static func needsNoSignIn(_ connection: ToolConnection) -> Bool {
        connection.authentication == .none
    }
    /// Whether it signs in with a code the person approves on the service's page, rather than by being sent back.
    public nonisolated static func signsInWithCode(_ connection: ToolConnection) -> Bool {
        !connection.keepsSecret && connectionConfiguration(for: connection)?.oauth?.deviceAuthorizationEndpoint != nil
    }
    private nonisolated static func connectionConfiguration(for endpoint: URL) -> ToolConnectionConfiguration? {
        guard case .connection(let configuration)? = ToolCatalog.definition(forMCPEndpoint: endpoint)?.configuration else { return nil }
        return configuration
    }
    /// The connection's catalogue entry, found from the account, so one whose address holds its own details, such as
    /// an organisation's name, is found too.
    private nonisolated static func connectionConfiguration(for connection: ToolConnection) -> ToolConnectionConfiguration? {
        guard case .connection(let configuration)? = ToolCatalog.definition(for: connection)?.configuration else { return nil }
        return configuration
    }
    /// A client supplied by the account replaces the app's clients for both sign-in and refresh.
    private nonisolated static func oauthConfiguration(for connection: ToolConnection,
                                                       bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> MCPOAuthConfiguration? {
        guard let configuration = connectionConfiguration(for: connection),
              let oauth = configuration.oauth(for: connection.settings) else { return nil }
        guard let key = configuration.oauthClientField, let clientID = connection.settings?[key] else { return oauth }
        guard let bundleIdentifier, let redirect = accountClientRedirect(bundleIdentifier) else { return oauth.with(clients: []) }
        return oauth.with(clients: [MCPOAuthClientConfiguration(id: clientID, bundleIdentifier: bundleIdentifier, redirectURI: redirect)])
    }
    /// Refuses a connection whose catalogue entry signs in at each account's own server when its details no longer
    /// resolve that server, such as a tenant changed under it to one that names no one account: it is then neither
    /// signed in, nor used, nor refreshed, and nothing is sent, so no saved sign-in or discovery stands in for it.
    private nonisolated static func requireOwnServer(_ connection: ToolConnection) throws {
        guard signsInAtItsOwnServer(connection), oauthConfiguration(for: connection) == nil else { return }
        throw ToolConnectionError.message("This connection's details no longer fit its tool, so it is not signed in or used: correct them in its settings and connect again.")
    }
    /// Whether the connection's catalogue entry signs in at each account's own server, such as an Okta org's or a
    /// Microsoft tenant's, by the entry it names even when its details no longer fit that entry.
    private nonisolated static func signsInAtItsOwnServer(_ connection: ToolConnection) -> Bool {
        let own = { (configuration: ToolConnectionConfiguration?) in configuration?.oauthHostField != nil || configuration?.oauthPathField != nil }
        if own(connectionConfiguration(for: connection)) { return true }
        guard let id = connection.catalogueID,
              case .connection(let named)? = ToolCatalog.entries.first(where: { $0.id == id })?.configuration else { return false }
        return own(named)
    }
    private nonisolated static func authorizationServer(for endpoint: URL) -> URL? {
        guard case .connection(let configuration)? = ToolCatalog.definition(forMCPEndpoint: endpoint)?.configuration else { return nil }
        return configuration.authorizationServer
    }
    private func rememberIcons(_ icons: [Icon], id: UUID, epoch: Int) {
        if epochs[id, default: 0] == epoch { serverIcons[id] = icons }
    }
    /// What connecting through the browser came to.
    public enum SignIn: Equatable, Sendable {
        case signedIn
        /// The server publishes no way to sign in and answers without one: nothing was signed in, and the connection
        /// is to be kept as open.
        case open
    }

    @discardableResult
    public func signIn(_ connection: ToolConnection, redirectURI: URL,
                       progress: @Sendable (String) async -> Void = { _ in },
                       browser: @Sendable (URL) async throws -> URL) async throws -> SignIn {
        guard Organisation.allows(Organisation.action(for: connection)) else { throw ToolConnectionServiceError.notAllowed }
        try Self.requireOwnServer(connection)
        guard Self.signsInThroughBrowser(connection) else {
            throw ToolConnectionError.message("This connection does not sign in through the browser. Enter its details in its settings.")
        }
        // One that used a token or a client secret before signs in now; they would otherwise still count as its sign-in.
        try tokens.remove(connection.id)
        try clients.remove(connection.id)
        guard !authenticating.contains(connection.id) else { throw ToolConnectionServiceError.signInRequired }
        try Task.checkCancellation()
        authenticating.insert(connection.id)
        defer { authenticating.remove(connection.id) }
        let epoch = epochs[connection.id, default: 0]
        if let credentialStorageFailure {
            // An open MCP server needs no storage. Probe it without authorization before refusing sign-in;
            // never register an OAuth client or send the person to a browser without somewhere to save it.
            do {
                try await checkOpen(connection, epoch: epoch)
                return .open
            } catch {
                try checkActive(connection.id, epoch: epoch)
                throw credentialStorageFailure
            }
        }
        do {
            // Finish any refresh using the old grant before authorizing a replacement.
            if let previous = queues[connection.id] {
                await progress("Waiting for existing requests…")
                try checkActive(connection.id, epoch: epoch)
                let waiting = MCPRequestCompletion()
                Task { await previous.value; waiting.finish(.success(Data())) }
                await withTaskCancellationHandler {
                    _ = try? await waiting.value
                } onCancel: {
                    // Stop waiting without cancelling another caller's request.
                    waiting.finish(.failure(CancellationError()))
                }
            }
            try checkActive(connection.id, epoch: epoch)
            await progress("Checking saved sign-in…")
            try checkActive(connection.id, epoch: epoch)
            let configuration = Self.oauthConfiguration(for: connection, bundleIdentifier: bundleIdentifier)
            var stored = try MCPOAuth.preconfiguredCredentials(endpoint: connection.endpoint, redirect: redirectURI, configuration: configuration)
                ?? credentials.load(connection.id)
            // A loopback address is registered afresh with a new port each time, so no other app can be waiting on it.
            if stored?.endpoint != connection.endpoint || stored?.redirectURI != redirectURI
                || stored?.relayURI.map(MCPOAuth.isLoopbackRelay) == true {
                stored = nil
            }
            if stored == nil {
                let server = Self.authorizationServer(for: connection.endpoint)
                do {
                    stored = try await oauth.discoverAndRegister(endpoint: connection.endpoint, redirect: redirectURI,
                                                                 clientName: "\(ProductIdentity.current.name) — " + connection.name,
                                                                 authorizationServer: server, progress: progress)
                } catch ToolConnectionServiceError.invalidMetadata where configuration == nil && server == nil && connection.adapter == nil {
                    // One that publishes no way to sign in may need none.
                    try checkActive(connection.id, epoch: epoch)
                    guard await oauth.protectedResource(for: connection.endpoint) == nil else { throw ToolConnectionServiceError.invalidMetadata }
                    await progress("Checking access…")
                    try await checkOpen(connection, epoch: epoch)
                    return .open
                }
                try checkActive(connection.id, epoch: epoch)
                // Persist client ID BEFORE authorization; never re-register on app restart.
                try credentials.save(stored!, id: connection.id)
            }
            await progress("Complete sign-in in your browser…")
            try checkActive(connection.id, epoch: epoch)
            let authorized = try await oauth.authorize(stored!, configuration: configuration) { url in
                try await self.checkActive(connection.id, epoch: epoch)
                let callback = try await browser(url)
                try await self.checkActive(connection.id, epoch: epoch)
                return callback
            }
            try checkActive(connection.id, epoch: epoch)
            try credentials.save(authorized, id: connection.id)
            if configuration?.issuer.host == "accounts.google.com" {
                // A replacement sign-in may be for another account. Never join pages across sign-ins.
                epochs[connection.id, default: 0] += 1
                googleAccess[connection.id] = nil
            }
            return .signedIn
        } catch {
            // Preserve cancellation/revocation even when URLSession reports its own error.
            try checkActive(connection.id, epoch: epoch)
            throw error
        }
    }

    public func perform(_ request: MCPBridgeRequest, connection: ToolConnection, workspace: URL? = nil,
                        authorized: @escaping @Sendable () async -> Bool = { true }) async throws -> Data {
        // Every call asks, so a connection the organisation blocks stops at once, whoever calls.
        guard Organisation.allows(Organisation.action(for: connection)) else { throw ToolConnectionServiceError.notAllowed }
        try Task.checkCancellation()
        guard Date() < request.expiresAt else { throw ToolConnectionServiceError.timedOut }
        guard !authenticating.contains(connection.id) else { throw ToolConnectionServiceError.signInRequired }
        let long = longLimit(request, connection)
        let deadline = min(request.expiresAt, Date().addingTimeInterval(long ?? 90))
        let previous = queues[connection.id]
        let epoch = epochs[connection.id, default: 0]
        let ticket = UUID()
        let completion = MCPRequestCompletion()
        // A long read gives up its turn once it has signed in, as only renewing a sign-in must never happen twice at once.
        let (turn, endTurn) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            defer { endTurn.finish() }
            await previous?.value
            try self.checkActive(connection.id, epoch: epoch, deadline: deadline)
            guard Date() < request.expiresAt else { throw ToolConnectionServiceError.timedOut }
            guard await authorized() else { throw ToolConnectionServiceError.revoked }
            try self.checkActive(connection.id, epoch: epoch, deadline: deadline)
            return try await self.execute(request, connection: connection, epoch: epoch, deadline: deadline, workspace: workspace, authorized: authorized) {
                if long != nil { endTurn.finish() }
            }
        }
        queues[connection.id] = Task { for await _ in turn {} }
        queueTickets[connection.id] = ticket
        requests[connection.id, default: [:]][ticket] = MCPActiveRequest(task: task, completion: completion)
        // The caller's deadline includes queueing, permission checks and token refresh.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            if completion.finish(.failure(ToolConnectionServiceError.timedOut)) { task.cancel() }
        }
        Task {
            let result = await task.result
            timeout.cancel()
            completion.finish(result)
            requests[connection.id]?[ticket] = nil
            if requests[connection.id]?.isEmpty == true { requests[connection.id] = nil }
            // Keep the queue barrier until work has actually unwound. A cancelled
            // queued caller must not let a later call overtake the active request.
            if queueTickets[connection.id] == ticket {
                queues[connection.id] = nil
                queueTickets[connection.id] = nil
            }
        }
        return try await withTaskCancellationHandler {
            try await completion.value
        } onCancel: {
            timeout.cancel()
            if completion.finish(.failure(CancellationError())) { task.cancel() }
        }
    }

    /// How long the call's adapter gives it, for a long read; nil for an ordinary call.
    private func longLimit(_ request: MCPBridgeRequest, _ connection: ToolConnection) -> TimeInterval? {
        guard request.action == .call, let tool = request.tool, let adapter = connection.adapter.flatMap({ adapters[$0] }) else { return nil }
        return adapter.timeLimit(tool, arguments: request.arguments ?? Data("{}".utf8), scripted: request.scripted == true)
    }

    /// Lists the server's tools without authorization, which only an open server allows. One that refuses is not
    /// open, and since it publishes no way to sign in either, its metadata is what is wrong.
    private func checkOpen(_ connection: ToolConnection, epoch: Int) async throws {
        var open = connection
        open.open = true
        let request = MCPBridgeRequest(session: "", connectionID: connection.id, action: .tools, tool: nil, arguments: nil)
        do {
            _ = try await execute(request, connection: open, epoch: epoch, deadline: Date().addingTimeInterval(60)) { true }
        } catch ToolConnectionServiceError.signInRequired, ToolConnectionServiceError.network(403) {
            throw ToolConnectionServiceError.invalidMetadata
        }
    }

    private func checkActive(_ id: UUID, epoch: Int, deadline: Date? = nil) throws {
        guard epochs[id, default: 0] == epoch else { throw ToolConnectionServiceError.revoked }
        try Task.checkCancellation()
        if let deadline, Date() >= deadline { throw ToolConnectionServiceError.timedOut }
    }

    /// The header that proves who the connection is: its token as saved, or an OAuth access token,
    /// renewed first when it expires within `lasting` seconds.
    private func authorization(for connection: ToolConnection, epoch: Int, deadline: Date, fresh: Bool = false,
                               lasting: TimeInterval = 60, rejected: String? = nil) async throws -> ConnectionAuthorization {
        if let center = connection.awsIdentityCenter {
            // Signed out shows at once, before an adapter names an account.
            _ = try await awsSession(connection, epoch: epoch, deadline: deadline)
            return .awsOrganisation(AWSOrganisation(region: center.region,
                accounts: { try await self.awsAccounts(connection, epoch: epoch, deadline: deadline) },
                keys: { try await self.awsKeys(connection, account: $0, epoch: epoch, deadline: deadline, fresh: $1) },
                roles: { try await self.awsRoles(connection, account: $0, epoch: epoch, deadline: deadline) }))
        }
        if let parameter = connection.tokenParameter {
            guard let token = try tokens.load(connection.id), token.endpoint == connection.endpoint,
                  token.header == parameter else { throw ToolConnectionServiceError.signInRequired }
            return .parameter(parameter, token.value)
        }
        if let header = connection.tokenHeader {
            guard let token = try tokens.load(connection.id), token.endpoint == connection.endpoint,
                  token.header == header else { throw ToolConnectionServiceError.signInRequired }
            // A Duo key pair signs each request and is never sent itself. It signs only when both the pair, by its prefix,
            // and the connection's catalogue entry say so; when only one does, or the pair cannot be read, nothing is sent.
            let pairSaysDuo = token.value.hasPrefix(ComposedToken.duoSignaturePrefix), entrySaysDuo = Self.signsForDuo(connection)
            if pairSaysDuo || entrySaysDuo {
                let keys = token.value.dropFirst(ComposedToken.duoSignaturePrefix.count).split(separator: ":", maxSplits: 1).map(String.init)
                guard pairSaysDuo, entrySaysDuo, keys.count == 2, keys.allSatisfy({ !$0.isEmpty }) else {
                    throw ToolConnectionServiceError.signInRequired
                }
                return .duo(integrationKey: keys[0], secretKey: keys[1])
            }
            // The connection's scheme goes first. Otherwise a bare token in Authorization is a bearer token, and
            // one that names its own scheme goes as it is.
            let value = if let scheme = connection.tokenScheme { scheme + (scheme.hasSuffix("=") ? "" : " ") + token.value }
                else if header.caseInsensitiveCompare("Authorization") == .orderedSame && !token.value.contains(" ") { "Bearer " + token.value }
                else { token.value }
            return .header(header, value)
        }
        if let exchange = connection.clientCredentials {
            guard var secret = try clients.load(connection.id), secret.endpoint == connection.endpoint,
                  secret.tokenEndpoint == exchange.tokenEndpoint else { throw ToolConnectionServiceError.signInRequired }
            if fresh || secret.accessToken == nil || (secret.expiresAt ?? .distantPast) < Date().addingTimeInterval(lasting) {
                secret = try await oauth.clientToken(secret, scope: exchange.scope, parameters: exchange.parameters,
                                                     json: exchange.jsonBody == true, requireExpiry: fresh)
                try checkActive(connection.id, epoch: epoch, deadline: deadline)
                try clients.save(secret, id: connection.id)
            }
            guard let token = secret.accessToken else { throw ToolConnectionServiceError.signInRequired }
            return .header("Authorization", "Bearer " + token)
        }
        try Self.requireOwnServer(connection)
        let oauthConfiguration = Self.oauthConfiguration(for: connection, bundleIdentifier: bundleIdentifier)
        let google = oauthConfiguration?.issuer.host == "accounts.google.com"
        if google && googleAccess[connection.id] == nil { googleAccess[connection.id] = GoogleAccess() }
        let gate = google ? googleAccess[connection.id]?.gate : nil
        try await gate?.enter()
        defer { if let gate { Task { await gate.leave() } } }
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        guard var stored = try credentials.load(connection.id), stored.endpoint == connection.endpoint,
              let current = stored.accessToken else { throw ToolConnectionServiceError.signInRequired }
        try oauth.validateConfiguration(stored, configuration: oauthConfiguration)
        if fresh || rejected == current || (stored.expiresAt ?? .distantPast) < Date().addingTimeInterval(lasting) {
            do {
                stored = try await oauth.refresh(stored, configuration: oauthConfiguration)
                try checkActive(connection.id, epoch: epoch, deadline: deadline)
                // Rotating refresh token and access token are committed together.
                try credentials.save(stored, id: connection.id)
            } catch ToolConnectionServiceError.signInRequired {
                try checkActive(connection.id, epoch: epoch, deadline: deadline)
                googleAccess[connection.id]?.token = nil
                stored.accessToken = nil; stored.refreshToken = nil; stored.expiresAt = nil
                try credentials.save(stored, id: connection.id)
                throw ToolConnectionServiceError.signInRequired
            }
        }
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        guard let token = stored.accessToken else { throw ToolConnectionServiceError.signInRequired }
        // A Google sign-in is good for every googleapis.com service its scopes allow.
        if google, let oauthConfiguration {
            googleAccess[connection.id]?.token = token
            googleAccess[connection.id]?.expiresAt = stored.expiresAt ?? .distantPast
            let renewable = stored.refreshToken != nil
            return .google(token, scopes: Set(oauthConfiguration.scopes + oauthConfiguration.unlistedScopes)) { rejected in
                try await self.googleToken(for: connection, epoch: epoch, rejected: rejected, renewable: renewable)
            }
        }
        return .header("Authorization", "Bearer " + token)
    }

    /// A page that lost a race with another reader's renewal can use its result directly.
    private func googleToken(for connection: ToolConnection, epoch: Int, rejected: String?, renewable: Bool) async throws -> String {
        try checkActive(connection.id, epoch: epoch)
        guard let access = googleAccess[connection.id], let token = access.token else { throw ToolConnectionServiceError.signInRequired }
        if !renewable || (token != rejected && access.expiresAt.timeIntervalSinceNow > 60) { return token }
        let renewed = try await authorization(for: connection, epoch: epoch, deadline: Date().addingTimeInterval(30), rejected: rejected)
        guard case .google(let value, _, _) = renewed else { throw ToolConnectionServiceError.signInRequired }
        return value
    }

    /// Authentication primitive for native adapter operations. It returns only a fresh expiring access token;
    /// the adapter decides whether to offer such an operation and how to use or store its result.
    private func freshAccessToken(for connection: ToolConnection, epoch: Int, deadline: Date) async throws -> (token: String, expiresAt: Date, scope: String?) {
        guard !connection.usesToken, connection.awsIdentityCenter == nil else {
            throw ToolConnectionError.message("This connection does not use renewable OAuth authentication.")
        }
        _ = try await authorization(for: connection, epoch: epoch, deadline: deadline, fresh: true)
        let token: String?, expiry: Date?, scope: String?
        if let exchange = connection.clientCredentials {
            let stored = try clients.load(connection.id)
            token = stored?.accessToken; expiry = stored?.expiresAt; scope = exchange.scope
        } else {
            let stored = try credentials.load(connection.id)
            token = stored?.accessToken; expiry = stored?.expiresAt; scope = stored?.scope
        }
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        guard let token, !token.isEmpty, let expiry, expiry > Date(), expiry < .distantFuture else {
            throw ToolConnectionServiceError.invalidMetadata
        }
        return (token, expiry, scope)
    }

    /// Whether the connection's catalogue entry makes its token from a Duo key pair, which signs requests instead.
    private nonisolated static func signsForDuo(_ connection: ToolConnection) -> Bool {
        guard case .connection(let configuration)? = ToolCatalog.definition(for: connection)?.configuration else { return false }
        return configuration.composedToken?.format == .duoSignature
    }

    /// Reaches an adapted connection's service with its credentials for the app's own use, such as checking it for
    /// something new, rather than for a bot's call. Fails as a call would when the connection needs signing in again.
    public func access(for connection: ToolConnection) async throws -> ToolConnectionAccess {
        let epoch = epochs[connection.id, default: 0], deadline = Date().addingTimeInterval(30)
        try Self.requireOwnServer(connection)
        let credentials = connection.keepsSecret || Self.signsInThroughBrowser(connection)
        let authorization = credentials ? try await authorization(for: connection, epoch: epoch, deadline: deadline) : nil
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        return ToolConnectionAccess(endpoint: connection.endpoint, authorization: authorization, gate: gate(for: connection),
                                    configuration: httpConfiguration)
    }

    /// The connection's gate, when its adapter's service takes only so many requests at once.
    private func gate(for connection: ToolConnection) -> RequestGate? {
        guard let limit = connection.adapter.flatMap({ adapters[$0] })?.simultaneousRequests else { return nil }
        if let gate = gates[connection.id] { return gate }
        let gate = RequestGate(limit: limit)
        gates[connection.id] = gate
        return gate
    }

    /// What an adapted connection's service raised from `since` on, as its adapter's feed reads it with the connection's
    /// own sign-in; nothing for one whose adapter has no feed.
    public func alerts(since: Date, connection: ToolConnection) async throws -> [ServiceAlert] {
        guard let adapter = connection.adapter.flatMap({ adapters[$0] }), adapter.watchedTool != nil else { return [] }
        return try await diagnoseAdapter(connection, operation: "watch") {
            try await adapter.alerts(since: since, connection: connection, access: try await access(for: connection))
        }
    }

    /// A connection the app's adapter answers: its tools and calls come from the adapter, which reaches the
    /// service with the connection's credentials, if it has any.
    private func adapt(_ request: MCPBridgeRequest, adapter name: String, connection: ToolConnection, epoch: Int,
                       deadline: Date, workspace: URL?, authorized: @escaping @Sendable () async -> Bool, signedIn: () -> Void) async throws -> Data {
        guard let adapter = adapters[name] else {
            throw ToolConnectionError.message("\(ProductIdentity.current.name) cannot serve this connection.")
        }
        try Self.requireOwnServer(connection)
        let credentials = connection.keepsSecret || Self.signsInThroughBrowser(connection)
        // Services' tokens last half an hour or more, so a long read renews one with less than a quarter of an hour left.
        let lasting: TimeInterval = longLimit(request, connection) == nil ? 60 : 900
        let authorization = credentials ? try await authorization(for: connection, epoch: epoch, deadline: deadline, lasting: lasting) : nil
        try checkActive(connection.id, epoch: epoch, deadline: deadline)
        signedIn()
        switch request.action {
        case .tools:
            let data = try await adapter.tools(for: connection)
            _ = try JSONDecoder().decode(ListTools.Result.self, from: data)
            return data
        case .inspect:
            let tools = try JSONDecoder().decode(ListTools.Result.self, from: try await adapter.tools(for: connection)).tools
            guard let tool = tools.first(where: { $0.name == request.tool }) else {
                throw ToolConnectionError.message("This connection does not offer that tool. List its tools again.")
            }
            return try JSONEncoder().encode(tool)
        case .call:
            guard await authorized() else { throw ToolConnectionServiceError.revoked }
            try checkActive(connection.id, epoch: epoch, deadline: deadline)
            guard let tool = request.tool, !tool.isEmpty else { throw ToolConnectionServiceError.invalidMetadata }
            let access = ToolConnectionAccess(endpoint: connection.endpoint, authorization: authorization, gate: gate(for: connection),
                                              scripted: request.scripted == true, workspace: workspace, authorize: {
                                                  guard await authorized() else { return false }
                                                  return (try? await self.checkActive(connection.id, epoch: epoch, deadline: deadline)) != nil
                                              }, refreshAccessToken: {
                                                  guard await authorized() else { throw ToolConnectionServiceError.revoked }
                                                  return try await self.freshAccessToken(for: connection, epoch: epoch, deadline: deadline)
                                              },
                                              configuration: httpConfiguration)
            return try await adapter.call(tool, arguments: request.arguments ?? Data("{}".utf8), connection: connection, access: access)
        case .resources:
            return Data(#"{"resources":[]}"#.utf8)
        case .readResource:
            throw ToolConnectionError.message("This connection offers no resources.")
        }
    }

    private func diagnoseAdapter<Value>(_ connection: ToolConnection, operation: String,
                                        run: () async throws -> Value) async throws -> Value {
        let context = ToolAdapterDiagnostics.Context(connection: connection.id, adapter: connection.adapter ?? "-", operation: operation)
        return try await ToolAdapterDiagnostics.$context.withValue(context) {
            do { return try await run() }
            catch {
                ToolAdapterDiagnostics.failure(error)
                throw error
            }
        }
    }

    private func execute(_ request: MCPBridgeRequest, connection: ToolConnection, epoch: Int, deadline: Date, workspace: URL? = nil,
                         authorized: @escaping @Sendable () async -> Bool, signedIn: () -> Void = {}) async throws -> Data {
        if let name = connection.adapter {
            // Only known adapter operation names are logged. Unknown names came from a caller.
            let operation = request.action == .call ? "call" : request.action.rawValue
            return try await diagnoseAdapter(connection, operation: operation) {
                try await adapt(request, adapter: name, connection: connection, epoch: epoch, deadline: deadline, workspace: workspace, authorized: authorized,
                                signedIn: signedIn)
            }
        }
        // An open server is sent no authorization at all.
        let authorization = connection.open == true ? nil : try await authorization(for: connection, epoch: epoch, deadline: deadline)
        let configuration = httpConfiguration()
        let transport = HTTPClientTransport(endpoint: connection.endpoint, configuration: configuration, streaming: false,
            requestModifier: { original in
                var request = original
                authorization?.apply(to: &request)
                return request
            })
        // A fresh protocol session per operation avoids leaking server-side session
        // context between agents sharing an account. Credentials remain per connection.
        let client = Client(name: "Noodle", version: "1.0")
        var initialized = false
        do {
            let result = try await withTaskCancellationHandler {
                try checkActive(connection.id, epoch: epoch, deadline: deadline)
                let initialization = try await client.connect(transport: transport)
                initialized = true
                try checkActive(connection.id, epoch: epoch, deadline: deadline)
                rememberIcons(initialization.serverInfo.icons ?? [], id: connection.id, epoch: epoch)
                let data: Data
                switch request.action {
                case .tools, .inspect:
                    var tools: [Tool] = []
                    var cursor: String?
                    var seen: Set<String> = []
                    repeat {
                        try checkActive(connection.id, epoch: epoch, deadline: deadline)
                        let page = try await client.listTools(cursor: cursor)
                        tools += page.tools
                        cursor = page.nextCursor
                        guard tools.count <= 5_000 else { throw ToolConnectionServiceError.responseTooLarge }
                        if let cursor, !seen.insert(cursor).inserted { throw ToolConnectionServiceError.invalidMetadata }
                    } while cursor != nil
                    if request.action == .inspect {
                        guard let tool = tools.first(where: { $0.name == request.tool }) else {
                            throw ToolConnectionError.message("This connection does not offer that tool. List its tools again.")
                        }
                        data = try JSONEncoder().encode(tool)
                    } else {
                        data = try JSONEncoder().encode(ListTools.Result(tools: tools))
                    }
                case .call:
                    guard await authorized() else { throw ToolConnectionServiceError.revoked }
                    try checkActive(connection.id, epoch: epoch, deadline: deadline)
                    guard let name = request.tool, !name.isEmpty else { throw ToolConnectionServiceError.invalidMetadata }
                    let arguments = try JSONDecoder().decode([String: Value].self, from: request.arguments ?? Data("{}".utf8))
                    let context = try await client.send(CallTool.request(.init(name: name, arguments: arguments)))
                    data = try JSONEncoder().encode(try await context.value)
                case .resources:
                    var resources: [Resource] = []
                    var cursor: String?
                    var seen: Set<String> = []
                    repeat {
                        try checkActive(connection.id, epoch: epoch, deadline: deadline)
                        let page = try await client.listResources(cursor: cursor)
                        resources += page.resources
                        cursor = page.nextCursor
                        guard resources.count <= 5_000 else { throw ToolConnectionServiceError.responseTooLarge }
                        if let cursor, !seen.insert(cursor).inserted { throw ToolConnectionServiceError.invalidMetadata }
                    } while cursor != nil
                    data = try JSONEncoder().encode(ListResources.Result(resources: resources))
                case .readResource:
                    guard await authorized() else { throw ToolConnectionServiceError.revoked }
                    try checkActive(connection.id, epoch: epoch, deadline: deadline)
                    guard let uri = request.uri, !uri.isEmpty, uri.utf8.count <= 4096 else {
                        throw ToolConnectionServiceError.invalidMetadata
                    }
                    let context = try await client.send(ReadResource.request(.init(uri: uri)))
                    data = try JSONEncoder().encode(try await context.value)
                }
                try checkActive(connection.id, epoch: epoch, deadline: deadline)
                guard data.count <= MCPBridgeFiles.maxResultBytes else { throw ToolConnectionServiceError.responseTooLarge }
                return data
            } onCancel: {
                // The SDK owns unstructured request tasks; cancelling our task
                // alone does not resume those requests or close their transport.
                Task { await client.disconnect() }
            }
            await client.disconnect()
            try checkActive(connection.id, epoch: epoch, deadline: deadline)
            return result
        } catch {
            await client.disconnect()
            try checkActive(connection.id, epoch: epoch, deadline: deadline)
            // Never echo transport errors containing a provider's private response.
            if let error = error as? ToolConnectionServiceError { throw error }
            if let error = error as? ToolConnectionError { throw error }
            let underlying: Error
            if case MCPError.transportError(let cause) = error { underlying = cause }
            else { underlying = error }
            let http = underlying as NSError
            if http.domain == MCPHTTPError.errorDomain {
                // An open server that now refuses one without authorization has to be signed in to after all.
                if http.code == 401, connection.open == true { throw ToolConnectionServiceError.signInRequired }
                throw ToolConnectionServiceError.network(http.code)
            }
            let message: String
            if !initialized { message = "The MCP server could not start a connection. Try connecting again." }
            else if request.action == .call {
                message = "The tool request failed. Check whether the remote action completed before retrying."
            } else {
                message = "The MCP server could not return the requested tools or resources. Try again."
            }
            throw ToolConnectionError.message(message)
        }
    }
}

private struct MCPActiveRequest {
    let task: Task<Data, Error>
    let completion: MCPRequestCompletion
}

/// Resolves a caller once, even if cancellation, deadline and a late result race.
/// Work retains its queue position independently until transport cleanup finishes.
private final class MCPRequestCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Data, Error>?
    private var continuation: CheckedContinuation<Data, Error>?
    var value: Data {
        get async throws {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<Data, Error>? = lock.withLock {
                    if let result { return result }
                    self.continuation = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        }
    }
    @discardableResult
    func finish(_ result: Result<Data, Error>) -> Bool {
        let (won, pending) = lock.withLock {
            guard self.result == nil else { return (false, nil as CheckedContinuation<Data, Error>?) }
            self.result = result
            defer { continuation = nil }
            return (true, continuation)
        }
        pending?.resume(with: result)
        return won
    }
}
