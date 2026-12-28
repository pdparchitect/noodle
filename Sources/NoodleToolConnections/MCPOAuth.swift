// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Security)
import Security
#endif
import MCP
import NoodleCore

/// OAuth metadata and token exchanges never follow redirects or carry MCP tokens.
final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct MCPOAuth {
    typealias Object = [String: Any]
    let session: URLSession
    init(session: URLSession) { self.session = session }

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    static func preconfiguredCredentials(endpoint: URL, redirect: URL,
                                         configuration: MCPOAuthConfiguration?) throws -> MCPCredentials? {
        guard let configuration else { return nil }
        guard let client = configuration.clients.first(where: { $0.redirectURI == redirect }) else {
            throw ToolConnectionServiceError.invalidCallback
        }
        var credentials = MCPCredentials(endpoint: endpoint, issuer: configuration.issuer,
            authorizationEndpoint: configuration.authorizationEndpoint,
            tokenEndpoint: configuration.tokenEndpoint, clientID: client.id,
            redirectURI: redirect, resource: endpoint, scope: (configuration.scopes + configuration.unlistedScopes).joined(separator: " "))
        credentials.revocationEndpoint = configuration.revocationEndpoint
        return credentials
    }

    func validateConfiguration(_ credentials: MCPCredentials, configuration: MCPOAuthConfiguration?) throws {
        guard let configuration else { return }
        guard let expected = try Self.preconfiguredCredentials(endpoint: credentials.endpoint,
                redirect: credentials.redirectURI, configuration: configuration),
              credentials.issuer == expected.issuer, credentials.authorizationEndpoint == expected.authorizationEndpoint,
              credentials.tokenEndpoint == expected.tokenEndpoint, credentials.clientID == expected.clientID,
              credentials.resource == expected.resource else {
            throw ToolConnectionServiceError.invalidMetadata
        }
        guard Set(configuration.scopes).isSubset(of: Set((credentials.scope ?? "").split(separator: " ").map(String.init))) else {
            throw ToolConnectionServiceError.signInRequired
        }
    }

    func request(_ url: URL, json: Object? = nil, form: [String: String]? = nil) async throws -> Object {
        _ = try ToolConnection.validatedEndpoint(url)
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            request.httpBody = form.sorted { $0.key < $1.key }.map {
                "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
            }.joined(separator: "&").data(using: .utf8)
        }
        let (status, object) = try await answer(to: request)
        // GitHub refuses a spent or revoked refresh token as bad_refresh_token, with HTTP 200.
        if ["invalid_grant", "invalid_client", "bad_refresh_token"].contains(object["error"] as? String ?? "") {
            throw ToolConnectionServiceError.signInRequired
        }
        guard (200..<300).contains(status) else { throw ToolConnectionServiceError.network(status) }
        return object
    }

    /// The status and JSON of the answer to `request`, whatever the status.
    private func answer(to request: URLRequest) async throws -> (Int, Object) {
        let (data, response) = try await session.data(for: request, limit: 1_048_576, tooLarge: ToolConnectionServiceError.responseTooLarge)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? Object ?? [:])
    }

    /// A device sign-in under way: the code the person approves, where, and how often and until when to ask for the token.
    struct DeviceApproval: Sendable {
        let deviceCode: String
        let userCode: String
        let page: URL
        let interval: Int
        let expiresAt: Date
    }

    /// What a device sign-in's token exchange says while the person has not approved it yet.
    enum DevicePending: Error { case waiting, slower }

    /// Starts a device sign-in for `credentials`' client and scopes at `endpoint`.
    func startDeviceApproval(_ credentials: MCPCredentials, at endpoint: URL) async throws -> DeviceApproval {
        var form = ["client_id": credentials.clientID]
        if let scope = credentials.scope { form["scope"] = scope }
        let response = try await request(endpoint, form: form)
        guard let deviceCode = response["device_code"] as? String, let userCode = Self.displayable(response["user_code"] as? String),
              let page = (response["verification_uri_complete"] as? String ?? response["verification_uri"] as? String).flatMap(URL.init(string:)),
              page.scheme == "https", let lifetime = response["expires_in"] as? Double, lifetime > 0 else {
            throw ToolConnectionServiceError.invalidMetadata
        }
        return DeviceApproval(deviceCode: deviceCode, userCode: userCode, page: page,
                              interval: max(1, response["interval"] as? Int ?? 5), expiresAt: Date().addingTimeInterval(lifetime))
    }

    /// Asks once for the token of an approved device sign-in. A service may say it is still waiting with any status,
    /// as GitHub does with success; a token without a lifetime lasts until it is revoked, and scopes may come
    /// separated by commas, as GitHub lists them.
    func deviceToken(_ credentials: MCPCredentials, approval: DeviceApproval, configuration: MCPOAuthConfiguration?) async throws -> MCPCredentials {
        _ = try ToolConnection.validatedEndpoint(credentials.tokenEndpoint)
        var request = URLRequest(url: credentials.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        request.httpBody = ["client_id": credentials.clientID, "device_code": approval.deviceCode,
                            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"]
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&").data(using: .utf8)
        let (status, response) = try await answer(to: request)
        switch response["error"] as? String {
        case "authorization_pending": throw DevicePending.waiting
        case "slow_down": throw DevicePending.slower
        case "expired_token": throw ToolConnectionError.message("The code expired before it was approved. Connect again.")
        case let code?:
            throw ToolConnectionServiceError.authorizationRefused(code: Self.displayable(code) ?? "error",
                                                                  reason: Self.displayable(response["error_description"] as? String))
        case nil: break
        }
        guard (200..<300).contains(status) else { throw ToolConnectionServiceError.network(status) }
        guard let token = response["access_token"] as? String, !token.isEmpty,
              (response["token_type"] as? String)?.lowercased() == "bearer" else { throw ToolConnectionServiceError.invalidMetadata }
        let granted = (response["scope"] as? String).map {
            $0.split(whereSeparator: { $0 == "," || $0 == " " }).joined(separator: " ")
        } ?? credentials.scope
        if let configuration, !Set(configuration.scopes).isSubset(of: Set((granted ?? "").split(separator: " ").map(String.init))) {
            throw ToolConnectionServiceError.signInRequired
        }
        var result = credentials
        result.accessToken = token
        result.refreshToken = response["refresh_token"] as? String
        result.expiresAt = (response["expires_in"] as? Double).flatMap { $0 > 0 ? Date().addingTimeInterval($0) : nil } ?? .distantFuture
        return result
    }

    /// The protected-resource metadata the server publishes, naming where it signs in; nil when it publishes none.
    func protectedResource(for endpoint: URL) async -> Object? {
        for candidate in DefaultOAuthMetadataDiscovery().protectedResourceMetadataURLs(for: endpoint) {
            if let object = try? await request(candidate), object["authorization_servers"] is [String] { return object }
        }
        return nil
    }

    /// `authorizationServer` comes from the catalogue, for services that publish no
    /// protected-resource metadata; published metadata still wins when present.
    func discoverAndRegister(endpoint: URL, redirect: URL, clientName: String, authorizationServer: URL? = nil,
                             progress: @Sendable (String) async -> Void = { _ in }) async throws -> MCPCredentials {
        await progress("Discovering authorization…")
        let discovery = DefaultOAuthMetadataDiscovery()
        let protectedResource = await protectedResource(for: endpoint)
        let resource: URL, issuer: URL
        if let protectedResource {
            guard let resourceString = protectedResource["resource"] as? String,
                  let published = URL(string: resourceString),
                  Self.acceptsResource(published, for: endpoint),
                  let issuers = protectedResource["authorization_servers"] as? [String],
                  let first = issuers.first, let listed = URL(string: first) else { throw ToolConnectionServiceError.invalidMetadata }
            resource = published; issuer = listed
        } else if let authorizationServer {
            resource = endpoint; issuer = authorizationServer
        } else {
            throw ToolConnectionServiceError.invalidMetadata
        }
        _ = try ToolConnection.validatedEndpoint(issuer)
        var metadata: Object?
        await progress("Checking authorization server…")
        for candidate in discovery.authorizationServerMetadataURLs(for: issuer) {
            if let object = try? await request(candidate), Self.sameIssuer(object["issuer"] as? String, as: issuer) {
                metadata = object
                break
            }
        }
        guard let metadata,
              let authString = metadata["authorization_endpoint"] as? String, let authorization = URL(string: authString),
              let tokenString = metadata["token_endpoint"] as? String, let token = URL(string: tokenString) else {
            throw ToolConnectionServiceError.invalidMetadata
        }
        _ = try ToolConnection.validatedEndpoint(authorization)
        _ = try ToolConnection.validatedEndpoint(token)
        let scope = (protectedResource?["scopes_supported"] as? [String])?.joined(separator: " ")
        let revocation = (metadata["revocation_endpoint"] as? String).flatMap(URL.init(string:))
            .flatMap { try? ToolConnection.validatedEndpoint($0) }
        guard let registrationString = metadata["registration_endpoint"] as? String,
              let registration = URL(string: registrationString) else {
            // Without registration, a service may instead read Noodle's published client metadata, which only
            // allows https addresses: hence the relay pages. Others read it only from domains they
            // approved but take any client ID with a loopback address. The sign-in page is asked about each
            // before the browser opens; when it refuses both, the browser still shows it refusing the metadata.
            guard (metadata["token_endpoint_auth_methods_supported"] as? [String])?.contains("none") ?? true else {
                throw ToolConnectionServiceError.registrationUnsupported
            }
            func client(_ id: String, relay: URL) -> MCPCredentials {
                MCPCredentials(endpoint: endpoint, issuer: issuer, authorizationEndpoint: authorization, tokenEndpoint: token,
                               clientID: id, redirectURI: redirect, relayURI: relay, revocationEndpoint: revocation,
                               resource: resource, scope: scope)
            }
            var clients: [MCPCredentials] = []
            if metadata["client_id_metadata_document_supported"] as? Bool == true, let relay = Self.relays[redirect.absoluteString] {
                clients.append(client(Self.metadataDocument.absoluteString, relay: relay))
            }
            clients.append(client(clientName.replacingOccurrences(of: "—", with: "-"), relay: Self.loopbackRelay()))
            for candidate in clients {
                if await accepts(candidate) { return candidate }
            }
            guard let first = clients.first, first.clientID == Self.metadataDocument.absoluteString else {
                throw ToolConnectionServiceError.registrationUnsupported
            }
            return first
        }
        // Public desktop clients use PKCE, never embedded client secrets.
        await progress("Registering this connection…")
        func register(_ address: URL) async throws -> Object {
            try await request(registration, json: [
                "client_name": clientName, "redirect_uris": [address.absoluteString],
                "grant_types": ["authorization_code", "refresh_token"],
                "response_types": ["code"], "token_endpoint_auth_method": "none"
            ])
        }
        var relay: URL?
        var registered: Object
        do {
            registered = try await register(redirect)
        } catch ToolConnectionServiceError.network(400) {
            // Some services, such as Cloudflare, register only https addresses; the relay page is one
            // and hands the result on to the app's own address. A branded build has no relay page.
            do {
                guard let known = Self.relays[redirect.absoluteString] else { throw ToolConnectionServiceError.network(400) }
                relay = known
                registered = try await register(known)
            } catch ToolConnectionServiceError.network(400) {
                // Others, such as Vercel, register only apps they approved and loopback addresses; the app
                // listens there itself while the sign-in lasts.
                let loopback = Self.loopbackRelay()
                relay = loopback
                registered = try await register(loopback)
            }
        }
        guard let clientID = registered["client_id"] as? String, !clientID.isEmpty,
              (registered["token_endpoint_auth_method"] as? String ?? "none") == "none" else {
            throw ToolConnectionServiceError.registrationUnsupported
        }
        return MCPCredentials(endpoint: endpoint, issuer: issuer, authorizationEndpoint: authorization,
                              tokenEndpoint: token, clientID: clientID, redirectURI: redirect,
                              relayURI: relay, revocationEndpoint: revocation, resource: resource, scope: scope)
    }

    /// Revokes a sign-in at the service, as RFC 7009 has it: its refresh token, which takes its access tokens with it.
    /// A token the service no longer knows counts as revoked.
    func revoke(_ credentials: MCPCredentials, at endpoint: URL) async throws {
        guard let token = credentials.refreshToken ?? credentials.accessToken else { return }
        _ = try ToolConnection.validatedEndpoint(endpoint)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let form = ["token": token, "token_type_hint": credentials.refreshToken != nil ? "refresh_token" : "access_token",
                    "client_id": credentials.clientID]
        request.httpBody = form.sorted { $0.key < $1.key }.map {
            "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await session.data(for: request, limit: 65_536, tooLarge: ToolConnectionServiceError.responseTooLarge)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let error = ((try? JSONSerialization.jsonObject(with: data)) as? Object)?["error"] as? String
        guard (200..<300).contains(status) || error == "invalid_token" else { throw ToolConnectionServiceError.network(status) }
    }

    /// Published from website/oauth; its redirect_uris must list every relay below.
    static let metadataDocument = URL(string: "https://usenoodle.app/oauth/client.json")!
    static let relays: [String: URL] = [
        "noodle://mcp/oauth/callback": URL(string: "https://usenoodle.app/oauth/callback/")!,
        "noodle-dev://mcp/oauth/callback": URL(string: "https://usenoodle.app/oauth/callback/dev/")!,
        "noodle-mobile://mcp/oauth/callback": URL(string: "https://usenoodle.app/oauth/callback/mobile/")!,
        "pion://mcp/oauth/callback": URL(string: "https://usenoodle.app/oauth/callback/pion/")!,
        "pion-dev://mcp/oauth/callback": URL(string: "https://usenoodle.app/oauth/callback/pion/dev/")!
    ]

    /// Where the app listens for a sign-in's result, only while it waits for one, for services that register
    /// neither the app's own address nor an https relay. A random port for each sign-in, registered afresh.
    static func loopbackRelay() -> URL {
        URL(string: "http://127.0.0.1:\(loopbackPorts.randomElement()!)/mcp/oauth/callback")!
    }
    static let loopbackPorts = 49_152...65_535
    static func isLoopbackRelay(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let port = parts.port else { return false }
        return parts.scheme == "http" && parts.host == "127.0.0.1" && loopbackPorts.contains(port) &&
            parts.path == "/mcp/oauth/callback" && parts.query == nil && parts.fragment == nil && parts.user == nil && parts.password == nil
    }

    /// Metadata must name the issuer it was discovered for. Some servers list it with
    /// a trailing slash and report it without, or the reverse; that is the same URL,
    /// so only that one character may differ.
    static func sameIssuer(_ reported: String?, as issuer: URL) -> Bool {
        guard let reported else { return false }
        let listed = issuer.absoluteString
        return reported == listed || reported == listed + "/" || reported + "/" == listed
    }

    /// A canonical OAuth resource may be the server origin rather than its MCP
    /// transport path (for example Pipedream's /v2). Never accept another origin
    /// or an unrelated resource path, and never change the transport destination.
    static func acceptsResource(_ resource: URL, for endpoint: URL) -> Bool {
        guard (try? ToolConnection.validatedEndpoint(resource)) != nil,
              (try? ToolConnection.validatedEndpoint(endpoint)) != nil else { return false }
        if resource == endpoint { return true }
        guard let canonical = URLComponents(url: resource, resolvingAgainstBaseURL: false),
              let transport = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return false }
        return canonical.scheme?.lowercased() == transport.scheme?.lowercased() &&
            canonical.host?.lowercased() == transport.host?.lowercased() &&
            (canonical.port ?? 443) == (transport.port ?? 443) &&
            (canonical.percentEncodedPath.isEmpty || canonical.percentEncodedPath == "/") &&
            canonical.query == nil
    }

    /// Whether the sign-in page takes this client: one that refuses a client ID or its address says so at once, with an
    /// HTTP error, and never sees a sign-in. Any other answer, or none, counts as taken.
    func accepts(_ credentials: MCPCredentials) async -> Bool {
        guard let state = try? Self.nonce(), let challenge = try? Self.nonce(),
              let url = try? authorizationURL(credentials, configuration: nil, state: state, challenge: challenge),
              let (status, _) = try? await answer(to: URLRequest(url: url)) else { return true }
        return !(400..<500).contains(status)
    }

    func authorize(_ credentials: MCPCredentials, configuration: MCPOAuthConfiguration? = nil,
                   browser: @Sendable (URL) async throws -> URL) async throws -> MCPCredentials {
        try validateConfiguration(credentials, configuration: configuration)
        let verifier = try Self.nonce()
        let state = try Self.nonce()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let callback = try await browser(try authorizationURL(credentials, configuration: configuration, state: state, challenge: challenge))
        let expected = URLComponents(url: credentials.redirectURI, resolvingAgainstBaseURL: false)!
        guard let actual = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              actual.scheme == expected.scheme, actual.host == expected.host,
              actual.user == nil, actual.password == nil,
              actual.port == expected.port, actual.path == expected.path, actual.fragment == nil else {
            throw ToolConnectionServiceError.invalidCallback
        }
        let values = Dictionary(grouping: actual.queryItems ?? [], by: \.name)
        guard values["state"]?.count == 1, values["state"]?.first?.value == state else { throw ToolConnectionServiceError.invalidCallback }
        if let refusal = values["error"] {
            // Only a callback carrying our state may put the service's words on screen.
            guard refusal.count == 1, let code = Self.displayable(refusal.first?.value) else { throw ToolConnectionServiceError.invalidCallback }
            throw ToolConnectionServiceError.authorizationRefused(code: code,
                reason: values["error_description"]?.count == 1 ? Self.displayable(values["error_description"]?.first?.value) : nil)
        }
        guard values["code"]?.count == 1,
              let code = values["code"]?.first?.value, !code.isEmpty else { throw ToolConnectionServiceError.invalidCallback }
        var form = [
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier,
            "client_id": credentials.clientID, "redirect_uri": (credentials.relayURI ?? credentials.redirectURI).absoluteString
        ]
        if configuration?.usesResourceIndicator ?? true { form["resource"] = credentials.resource.absoluteString }
        let response = try await request(credentials.tokenEndpoint, form: form)
        return try updated(credentials, response: response, configuration: configuration)
    }

    /// The sign-in page's address for this client, with the PKCE challenge, state and any parameters the service adds.
    private func authorizationURL(_ credentials: MCPCredentials, configuration: MCPOAuthConfiguration?, state: String,
                                  challenge: String) throws -> URL {
        var components = URLComponents(url: credentials.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: credentials.clientID),
            .init(name: "redirect_uri", value: (credentials.relayURI ?? credentials.redirectURI).absoluteString),
            .init(name: "state", value: state), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256")
        ]
        if configuration?.usesResourceIndicator ?? true {
            components.queryItems?.append(.init(name: "resource", value: credentials.resource.absoluteString))
        }
        if let scope = credentials.scope, !scope.isEmpty { components.queryItems?.append(.init(name: "scope", value: scope)) }
        let reserved = Set((components.queryItems ?? []).map(\.name)).union(["scope", "resource", "client_secret"])
        for (name, value) in (configuration?.authorizationParameters ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard !reserved.contains(name) else { throw ToolConnectionServiceError.invalidMetadata }
            components.queryItems?.append(.init(name: name, value: value))
        }
        guard let url = components.url else { throw ToolConnectionServiceError.invalidMetadata }
        return url
    }

    /// One trimmed line of at most 300 characters, or nil when nothing printable is left.
    static func displayable(_ value: String?) -> String? {
        guard let value else { return nil }
        let line = value.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(300))
    }

    /// Exchanges a client ID and secret for an access token: the client-credentials grant, the secret sent in
    /// the form. A response without a lifetime is taken to last 30 minutes.
    func clientToken(_ secret: ConnectionClientSecret, scope: String?, parameters: [String: String]? = nil, json: Bool = false,
                     requireExpiry: Bool = false) async throws -> ConnectionClientSecret {
        var form = ["grant_type": "client_credentials", "client_id": secret.clientID, "client_secret": secret.clientSecret]
        if let scope { form["scope"] = scope }
        // The service's own fields never replace the standard ones.
        form.merge(parameters ?? [:]) { standard, _ in standard }
        let response = json ? try await request(secret.tokenEndpoint, json: form) : try await request(secret.tokenEndpoint, form: form)
        guard let token = response["access_token"] as? String, !token.isEmpty,
              (response["token_type"] as? String)?.lowercased() ?? "bearer" == "bearer" else { throw ToolConnectionServiceError.invalidMetadata }
        let reportedLifetime = (response["expires_in"] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        guard !requireExpiry || reportedLifetime != nil else { throw ToolConnectionServiceError.invalidMetadata }
        let lifetime = reportedLifetime ?? 1_800
        var result = secret
        result.accessToken = token
        result.expiresAt = Date().addingTimeInterval(lifetime)
        return result
    }

    func refresh(_ credentials: MCPCredentials, configuration: MCPOAuthConfiguration? = nil) async throws -> MCPCredentials {
        try validateConfiguration(credentials, configuration: configuration)
        guard let refreshToken = credentials.refreshToken else { throw ToolConnectionServiceError.signInRequired }
        var form = [
            "grant_type": "refresh_token", "refresh_token": refreshToken,
            "client_id": credentials.clientID
        ]
        if configuration?.usesResourceIndicator ?? true { form["resource"] = credentials.resource.absoluteString }
        let response = try await request(credentials.tokenEndpoint, form: form)
        return try updated(credentials, response: response, configuration: configuration)
    }
    private func updated(_ credentials: MCPCredentials, response: Object, configuration: MCPOAuthConfiguration?) throws -> MCPCredentials {
        guard let token = response["access_token"] as? String, !token.isEmpty,
              (response["token_type"] as? String)?.lowercased() == "bearer",
              let lifetime = response["expires_in"] as? Double, lifetime > 0 else { throw ToolConnectionServiceError.invalidMetadata }
        var result = credentials
        if let configuration, let granted = response["scope"] as? String,
           !Set(configuration.scopes).isSubset(of: Set(granted.split(separator: " ").map(String.init))) {
            throw ToolConnectionServiceError.signInRequired
        }
        result.accessToken = token
        result.refreshToken = response["refresh_token"] as? String ?? credentials.refreshToken
        result.expiresAt = Date().addingTimeInterval(lifetime)
        return result
    }
    static func nonce() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        #if canImport(Security)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ToolConnectionServiceError.credentialStorage
        }
        #else
        // The system generator is cryptographically secure on every platform Swift runs on.
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &generator) }
        #endif
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
