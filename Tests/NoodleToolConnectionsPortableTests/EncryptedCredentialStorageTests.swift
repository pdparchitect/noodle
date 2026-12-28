// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import NoodleCore
@testable import NoodleToolConnections

final class EncryptedCredentialStorageTests: XCTestCase {
    private var root: URL!
    private var credentialDirectory: URL { root.appendingPathComponent("systemd") }
    private var vault: URL { root.appendingPathComponent("Credentials") }
    private var environment: [String: String] { ["CREDENTIALS_DIRECTORY": credentialDirectory.path] }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: credentialDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 32).write(to: credentialDirectory.appendingPathComponent("noodle-tool-key"))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func service(environment: [String: String]? = nil) -> ToolConnectionService {
        ToolConnectionService(namespace: "fixture", credentialDirectory: vault, credentialEnvironment: environment ?? self.environment)
    }
    private func connection() throws -> ToolConnection {
        try ToolConnection(name: "Fixture", endpoint: URL(string: "https://fixture.invalid/mcp")!, tokenHeader: "Authorization")
    }

    func testTokenSurvivesRestartWithoutStoringPlaintextAndIsScopedToItsConnection() async throws {
        let connection = try connection(), other = try self.connection()
        let first = service()
        try await first.saveToken("fixture-secret-not-for-disk", for: connection)
        let second = service()
        let restored = await second.hasCredentials(connection), unrelated = await second.hasCredentials(other)
        XCTAssertTrue(restored)
        XCTAssertFalse(unrelated)
        let files = FileManager.default.enumerator(at: vault, includingPropertiesForKeys: [.isRegularFileKey])!
        var encryptedFiles = 0
        for case let file as URL in files {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let data = try Data(contentsOf: file)
            XCTAssertNil(data.range(of: Data("fixture-secret-not-for-disk".utf8)))
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode.map { $0 & 0o777 }, 0o600)
            encryptedFiles += 1
        }
        XCTAssertGreaterThan(encryptedFiles, 0)
        _ = await second.signOut(connection)
        let afterRemoval = await service().hasCredentials(connection)
        XCTAssertFalse(afterRemoval)
    }

    /// A host that keeps the key itself, as the Windows app does under DPAPI, hands it over in memory.
    func testAKeyTheHostKeepsOpensTheSameStoreAfterARestart() async throws {
        let key = Data(repeating: 0x24, count: 32), connection = try connection()
        try await ToolConnectionService(namespace: "fixture", credentialDirectory: vault, credentialKey: key, credentialEnvironment: [:])
            .saveToken("fixture-secret-not-for-disk", for: connection)
        let restored = await ToolConnectionService(namespace: "fixture", credentialDirectory: vault, credentialKey: key, credentialEnvironment: [:])
            .hasCredentials(connection)
        XCTAssertTrue(restored)
        let short = ToolConnectionService(namespace: "fixture", credentialDirectory: vault, credentialKey: Data(count: 16), credentialEnvironment: [:])
        do {
            try await short.saveToken("secret", for: connection)
            XCTFail("A key must be 256 bits")
        } catch {}
    }

    func testMissingKeyRefusesWithAnActionableErrorAndWritesNothing() async throws {
        do {
            try await service(environment: [:]).saveToken("secret", for: connection())
            XCTFail("A key is required")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("noodle-tool-key"), error.localizedDescription)
            XCTAssertFalse(error.localizedDescription.contains("Keychain"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.path))
    }

    func testSignOutWithoutTheKeyStillRemovesStoredCredentials() async throws {
        let connection = try connection(), other = try self.connection()
        try await service().saveToken("remove-me", for: connection)
        try await service().saveToken("keep-me", for: other)
        _ = await service(environment: [:]).signOut(connection)
        let restored = await service().hasCredentials(connection), unrelated = await service().hasCredentials(other)
        XCTAssertFalse(restored, "A sign-out must not come back when the key is restored")
        XCTAssertTrue(unrelated)
    }

    func testInvalidKeyRefusesInsteadOfGeneratingOrReplacingIt() async throws {
        let key = credentialDirectory.appendingPathComponent("noodle-tool-key")
        try Data("short".utf8).write(to: key)
        do {
            try await service().saveToken("secret", for: connection())
            XCTFail("An invalid key must be refused")
        } catch { XCTAssertTrue(error.localizedDescription.contains("32"), error.localizedDescription) }
        XCTAssertEqual(try Data(contentsOf: key), Data("short".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.path))
    }
    func testAllCredentialKindsRoundTripIndependently() throws {
        let storage = try ConnectionFileStorage(directory: vault, environment: environment)
        let id = UUID(), endpoint = URL(string: "https://fixture.invalid/mcp")!
        let oauth: EncryptedConnectionStore<MCPCredentials> = storage.store(namespace: "fixture", kind: "oauth")
        let token: EncryptedConnectionStore<ConnectionToken> = storage.store(namespace: "fixture", kind: "token")
        let client: EncryptedConnectionStore<ConnectionClientSecret> = storage.store(namespace: "fixture", kind: "client")
        let aws: EncryptedConnectionStore<ConnectionAWSSession> = storage.store(namespace: "fixture", kind: "aws")
        try oauth.save(MCPCredentials(endpoint: endpoint, issuer: endpoint, authorizationEndpoint: endpoint,
            tokenEndpoint: endpoint, clientID: "client-id", redirectURI: endpoint, resource: endpoint, scope: nil,
            accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture), id: id)
        try token.save(ConnectionToken(endpoint: endpoint, header: "Authorization", value: "token"), id: id)
        try client.save(ConnectionClientSecret(endpoint: endpoint, tokenEndpoint: endpoint, clientID: "id", clientSecret: "client-secret"), id: id)
        try aws.save(ConnectionAWSSession(startURL: endpoint, region: "eu-west-1",
            client: AWSIdentityCenter.Client(id: "aws-id", secret: "aws-secret", expiresAt: .distantFuture),
            accessToken: "aws-access", refreshToken: "aws-refresh"), id: id)
        let fresh = try ConnectionFileStorage(directory: vault, environment: environment)
        let restored: EncryptedConnectionStore<MCPCredentials> = fresh.store(namespace: "fixture", kind: "oauth")
        XCTAssertEqual(try restored.load(id)?.refreshToken, "refresh")
        XCTAssertEqual(try token.load(id)?.value, "token")
        XCTAssertEqual(try client.load(id)?.clientSecret, "client-secret")
        XCTAssertEqual(try aws.load(id)?.refreshToken, "aws-refresh")
        try token.remove(id)
        XCTAssertNil(try token.load(id))
        XCTAssertEqual(try oauth.load(id)?.accessToken, "access")
        let mode = try FileManager.default.attributesOfItem(atPath: vault.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode.map { $0 & 0o777 }, 0o700)
    }

    func testSwappedTamperedAndWrongKeyRecordsAreRefused() throws {
        let storage = try ConnectionFileStorage(directory: vault, environment: environment)
        let store: EncryptedConnectionStore<ConnectionToken> = storage.store(namespace: "fixture", kind: "token")
        let id = UUID(), other = UUID()
        try store.save(ConnectionToken(endpoint: URL(string: "https://fixture.invalid/mcp")!, header: "Authorization", value: "secret"), id: id)
        let name = id.uuidString.lowercased() + ".token.enc"
        let ciphertext = try storage.directory.read(name, limit: 1_048_576)
        try storage.directory.writeData(ciphertext, named: other.uuidString.lowercased() + ".token.enc")
        XCTAssertThrowsError(try store.load(other))
        let otherNamespace: EncryptedConnectionStore<ConnectionToken> = storage.store(namespace: "other", kind: "token")
        XCTAssertThrowsError(try otherNamespace.load(id))
        let otherKind: EncryptedConnectionStore<ConnectionToken> = storage.store(namespace: "fixture", kind: "client")
        try storage.directory.writeData(ciphertext, named: id.uuidString.lowercased() + ".client.enc")
        XCTAssertThrowsError(try otherKind.load(id))
        try Data(repeating: 0x43, count: 32).write(to: credentialDirectory.appendingPathComponent("noodle-tool-key"))
        let differentKey = try ConnectionFileStorage(directory: vault, environment: environment)
        let unreadable: EncryptedConnectionStore<ConnectionToken> = differentKey.store(namespace: "fixture", kind: "token")
        XCTAssertThrowsError(try unreadable.load(id))
        var tampered = ciphertext
        tampered[tampered.count - 1] ^= 1
        try storage.directory.writeData(tampered, named: name)
        XCTAssertThrowsError(try store.load(id))
    }

    func testKeyAndVaultSymlinksAreRefused() throws {
        let key = credentialDirectory.appendingPathComponent("noodle-tool-key")
        let elsewhere = root.appendingPathComponent("actual-key")
        try FileManager.default.moveItem(at: key, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: key, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try ConnectionFileStorage(directory: vault, environment: environment))
        try FileManager.default.removeItem(at: key)
        try FileManager.default.moveItem(at: elsewhere, to: key)
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: vault, withDestinationURL: outside)
        XCTAssertThrowsError(try ConnectionFileStorage(directory: vault, environment: environment))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    func testOAuthSignInPersistsAndCanCallToolsAfterRestart() async throws {
        let configuration: @Sendable () -> URLSessionConfiguration = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [CredentialMCPFixture.self]
            return configuration
        }
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        func makeService() throws -> ToolConnectionService {
            let storage = try ConnectionFileStorage(directory: vault, environment: environment)
            return ToolConnectionService(credentials: storage.store(namespace: "fixture", kind: "oauth"),
                tokens: storage.store(namespace: "fixture", kind: "token"),
                clients: storage.store(namespace: "fixture", kind: "client"),
                awsSessions: storage.store(namespace: "fixture", kind: "aws"),
                oauth: MCPOAuth(session: session), httpConfiguration: configuration)
        }
        let connection = try ToolConnection(name: "OAuth fixture", endpoint: URL(string: "https://fixture.invalid/oauth-mcp")!)
        let redirect = URL(string: "http://localhost/callback")!
        let signedIn = try await makeService().signIn(connection, redirectURI: redirect) { address in
            let query = URLComponents(url: address, resolvingAgainstBaseURL: false)!.queryItems!
            let state = try XCTUnwrap(query.first { $0.name == "state" }?.value)
            XCTAssertNotNil(query.first { $0.name == "code_challenge" }?.value)
            var callback = URLComponents(url: redirect, resolvingAgainstBaseURL: false)!
            callback.queryItems = [URLQueryItem(name: "code", value: "fixture-code"), URLQueryItem(name: "state", value: state)]
            return callback.url!
        }
        XCTAssertEqual(signedIn, .signedIn)
        let fresh = try makeService()
        let restored = await fresh.hasCredentials(connection)
        XCTAssertTrue(restored)
        let request = MCPBridgeRequest(session: "", connectionID: connection.id, action: .tools, tool: nil, arguments: nil)
        let tools = try await fresh.perform(request, connection: connection)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: tools) as? [String: Any])
        // An expired access token renews through the same service and persists the rotated refresh token.
        let storage = try ConnectionFileStorage(directory: vault, environment: environment)
        let records: EncryptedConnectionStore<MCPCredentials> = storage.store(namespace: "fixture", kind: "oauth")
        var expired = try XCTUnwrap(records.load(connection.id))
        expired.expiresAt = .distantPast
        try records.save(expired, id: connection.id)
        _ = try await makeService().perform(request, connection: connection)
        XCTAssertEqual(try records.load(connection.id)?.refreshToken, "fixture-refresh-rotated")
    }

    func testMissingKeyAllowsOpenMCPButRefusesAuthenticationWithoutOpeningBrowser() async throws {
        let configuration: @Sendable () -> URLSessionConfiguration = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [CredentialMCPFixture.self]
            return configuration
        }
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let service = ToolConnectionService(credentials: NoConnectionCredentials(failure: .credentialKeyMissing),
            oauth: MCPOAuth(session: session), httpConfiguration: configuration, credentialStorageFailure: .credentialKeyMissing)
        let open = try ToolConnection(name: "Open", endpoint: URL(string: "https://fixture.invalid/open")!)
        let result = try await service.signIn(open, redirectURI: URL(string: "http://localhost/callback")!) { _ in
            XCTFail("An open service needs no browser")
            throw ToolConnectionServiceError.invalidCallback
        }
        XCTAssertEqual(result, .open)
        let protected = try ToolConnection(name: "Protected", endpoint: URL(string: "https://fixture.invalid/protected")!)
        do {
            _ = try await service.signIn(protected, redirectURI: URL(string: "http://localhost/callback")!) { _ in
                XCTFail("Do not open a browser without credential storage")
                throw ToolConnectionServiceError.invalidCallback
            }
            XCTFail("Authentication needs the key")
        } catch { XCTAssertTrue(error.localizedDescription.contains("noodle-tool-key"), error.localizedDescription) }
    }

}


/// Every request is answered in process: these tests never reach a network or an account.
private final class CredentialMCPFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let status = path == "/protected" ? 401 : 200
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var result: [String: Any] = ["tools": []]
        if object["method"] as? String == "initialize" {
            result = ["protocolVersion": "2025-03-26", "capabilities": ["tools": [:]], "serverInfo": ["name": "fixture", "version": "1"]]
        }
        let reply: [String: Any] = ["jsonrpc": "2.0", "id": object["id"] ?? 0, "result": result]
        let response: [String: Any]
        if path.contains("oauth-protected-resource") {
            response = ["resource": "https://fixture.invalid/oauth-mcp", "authorization_servers": ["https://fixture.invalid"]]
        } else if path.contains("oauth-authorization-server") {
            response = ["issuer": "https://fixture.invalid", "authorization_endpoint": "https://fixture.invalid/authorize",
                        "token_endpoint": "https://fixture.invalid/token", "registration_endpoint": "https://fixture.invalid/register"]
        } else if path == "/register" {
            response = ["client_id": "fixture-client"]
        } else if path == "/token" {
            let refreshing = String(decoding: data, as: UTF8.self).contains("grant_type=refresh_token")
            response = ["access_token": "fixture-access", "refresh_token": refreshing ? "fixture-refresh-rotated" : "fixture-refresh",
                        "token_type": "Bearer", "expires_in": 3600]
        } else {
            if path == "/oauth-mcp" { XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access") }
            response = reply
        }
        let body = try! JSONSerialization.data(withJSONObject: response)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
