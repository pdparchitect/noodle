import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NoodleCore
import NoodleRuntime
@testable import NoodleToolConnections
import HubWire
@testable import HubCore
import XCTest

@MainActor final class ToolAdministrationTests: XCTestCase {
    private var root: URL!
    private var access: HubAccess!
    private var connections: HubConnections!
    private var service: ToolConnectionService!
    private var link: HubLinkService!
    private var ada: HubUser!
    private var bob: HubUser!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keys = root.appendingPathComponent("systemd")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 32).write(to: keys.appendingPathComponent("noodle-tool-key"))
        access = HubAccess(url: root.appendingPathComponent("access.json"))
        ada = try access.addUser(named: "Ada"); bob = try access.addUser(named: "Bob")
        service = ToolConnectionService(namespace: "tools-test", credentialDirectory: root.appendingPathComponent("Credentials"),
            credentialEnvironment: ["CREDENTIALS_DIRECTORY": keys.path])
        connections = HubConnections(root: root, access: access, service: service)
        link = HubLinkService(hubName: "Test Hub", directory: root.appendingPathComponent("Link"), access: access,
            profiles: HarnessProfilesController(store: HarnessProfileStore(root: root)), connections: connections, listen: { _, _, _, _ in throw LinkError("not listening") }, network: nil, localEndpoints: { _ in [] })
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    /// Exercise the admin transport too: the baseline has no tool command at all.
    private func perform(_ verb: String, _ fields: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: ["tools": ["_0": [verb: fields]]])
        let command = try JSONDecoder().decode(HubAdminCommand.self, from: data)
        let answer = try await HubAdministration(link, as: .hub).perform(command)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(answer)) as? [String: Any])
    }
    private func create(_ name: String = "Work", person: String = "Ada", auth: String = "token") async throws -> UUID {
        let result = try await perform("create", ["person": person, "settings": ["name": name,
            "endpoint": "https://fixture.invalid/mcp", "authentication": auth]])
        let rows = try XCTUnwrap(result["tools"] as? [[String: Any]])
        return try XCTUnwrap((rows.first?["id"] as? String).flatMap(UUID.init(uuidString:)))
    }

    func testListsAndCreatesSeparateConnectionsForEachPerson() async throws {
        let first = try await create(), second = try await create(person: "Bob")
        XCTAssertNotEqual(first, second)
        let result = try await perform("list", ["person": "ada"])
        let rows = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["person"] as? String, "Ada")
        XCTAssertEqual(access.owner(ofConnection: first), ada.id)
        XCTAssertEqual(access.owner(ofConnection: second), bob.id)
    }

    func testCredentialsAreStoredByTheSharedServiceAndNeverReturned() async throws {
        let id = try await create()
        let result = try await perform("credentials", ["tool": id.uuidString, "person": "Ada", "secret": ["token": ["_0": "fixture-secret"]]])
        let encoded = try JSONSerialization.data(withJSONObject: result)
        XCTAssertNil(encoded.range(of: Data("fixture-secret".utf8)))
        let record = try XCTUnwrap(connections.connections(for: ada).first)
        let stored = await service.hasCredentials(record)
        XCTAssertTrue(stored)
        let rows = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["credentialsStored"] as? Bool, true)
    }

    func testAnotherPersonsConnectionCannotBeEditedOrGivenCredentials() async throws {
        let id = try await create(person: "Bob")
        for (action, fields) in [("edit", ["tool": id.uuidString, "person": "Ada", "settings": ["name": "stolen"]] as [String: Any]),
            ("credentials", ["tool": id.uuidString, "person": "Ada", "secret": ["token": ["_0": "not-allowed"]]]),
            ("delete", ["tool": id.uuidString, "person": "Ada"])] {
            do { _ = try await perform(action, fields); XCTFail("Cross-person access was allowed") }
            catch { XCTAssertFalse(error.localizedDescription.contains("not-allowed")) }
        }
        XCTAssertEqual(connections.connections(for: bob).first?.name, "Work")
        let stored = await service.hasCredentials(try XCTUnwrap(connections.connections(for: bob).first))
        XCTAssertFalse(stored)
    }
    func testMetadataEditKeepsAnExistingBrowserPreset() async throws {
        let preset = try XCTUnwrap(ToolCatalog.entries.first {
            guard case .connection(let configuration) = $0.configuration else { return false }
            return configuration.adapter == nil && !configuration.open && !configuration.usesToken
                && configuration.clientCredentials == nil && configuration.fields.isEmpty
        })
        let record = try preset.makeConnection(name: "Browser connection")
        _ = try connections.add(record, for: ada)
        let updated = try await connections.saveMetadata(LinkConnectionDraft(id: record.id, name: "Renamed", endpoint: record.endpoint), for: ada)
        XCTAssertEqual(updated.name, "Renamed")
        XCTAssertEqual(updated.catalogueID, record.catalogueID)
        XCTAssertEqual(updated.skillName, record.skillName)
        XCTAssertNil(updated.open)
    }

    func testTokenHeaderAndQueryParameterCannotBothBeConfigured() async throws {
        do {
            _ = try await perform("create", ["person": "Ada", "settings": ["name": "Invalid", "endpoint": "https://fixture.invalid/mcp",
                "authentication": "token", "tokenHeader": "Authorization", "tokenParameter": "key"]])
            XCTFail("Conflicting token locations were accepted")
        } catch {}
        XCTAssertTrue(connections.connections(for: ada).isEmpty)
    }

    func testClientCredentialsAreSavedEncryptedAndMetadataChangesKeepThem() async throws {
        let created = try await perform("create", ["person": "Ada", "settings": ["name": "Client", "endpoint": "https://fixture.invalid/mcp",
            "authentication": "client", "tokenEndpoint": "https://fixture.invalid/token", "scope": "read"]])
        let rows = try XCTUnwrap(created["tools"] as? [[String: Any]])
        let id = try XCTUnwrap(rows.first?["id"] as? String)
        _ = try await perform("credentials", ["person": "Ada", "tool": id, "secret": ["client": ["id": "client-id", "secret": "client-secret"]]])
        _ = try await perform("edit", ["person": "Ada", "tool": id, "settings": ["name": "Renamed client"]])
        let record = try XCTUnwrap(connections.connections(for: ada).first)
        XCTAssertEqual(record.clientCredentials?.scope, "read")
        let stored = await service.hasCredentials(record)
        XCTAssertTrue(stored)
        XCTAssertNil(try Data(contentsOf: root.appendingPathComponent("MCP/connections.json")).range(of: Data("client-secret".utf8)))
        let edited = try await connections.saveMetadata(LinkConnectionDraft(id: record.id, name: "Edited from Mac", endpoint: record.endpoint), for: ada)
        XCTAssertEqual(edited.clientCredentials, record.clientCredentials)
        let stillStored = await service.hasCredentials(edited)
        XCTAssertTrue(stillStored)
    }

    func testChangingTheEndpointOrLoggingOutClearsStoredCredentials() async throws {
        let id = try await create()
        _ = try await perform("credentials", ["person": "Ada", "tool": id.uuidString, "secret": ["token": ["_0": "old-secret"]]])
        _ = try await perform("edit", ["person": "Ada", "tool": id.uuidString, "settings": ["endpoint": "https://other.invalid/mcp"]])
        var record = try XCTUnwrap(connections.connections(for: ada).first)
        let moved = await service.hasCredentials(record)
        XCTAssertFalse(moved)
        _ = try await perform("credentials", ["person": "Ada", "tool": id.uuidString, "secret": ["token": ["_0": "new-secret"]]])
        _ = try await perform("logout", ["person": "Ada", "tool": id.uuidString])
        record = try XCTUnwrap(connections.connections(for: ada).first)
        let signedOut = await service.hasCredentials(record)
        XCTAssertFalse(signedOut)
    }

    func testADeviceAdminCannotManageAnotherPersonsTools() async throws {
        access.setAdmin(true, for: ada)
        let administration = try HubAdministration(link, as: .admin(ada.id))
        do { _ = try await administration.perform(.tools(.list(person: "Bob"))); XCTFail("Device admin reached another person's tools") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Only the Hub itself")) }
    }

    func testCreationAndEditsNotifyTheOwnersConnectedDevices() async throws {
        var changed: [UUID] = []
        connections.onChanged = { changed.append($0) }
        let id = try await create()
        XCTAssertTrue(changed.contains(ada.id))
        changed = []
        _ = try await perform("edit", ["person": "Ada", "tool": id.uuidString, "settings": ["description": "Changed"]])
        XCTAssertTrue(changed.contains(ada.id))
        XCTAssertFalse(changed.contains(bob.id))
    }

    func testUnreadableRegistryDoesNotAcceptNewCredentials() async throws {
        let id = try await create()
        try Data("broken".utf8).write(to: root.appendingPathComponent("MCP/connections.json"))
        XCTAssertThrowsError(try connections.store.reload())
        do {
            _ = try await perform("credentials", ["person": "Ada", "tool": id.uuidString, "secret": ["token": ["_0": "must-not-store"]]])
            XCTFail("Credentials were changed through an unreadable registry")
        } catch {}
        let stored = await service.hasCredentials(try XCTUnwrap(connections.connections(for: ada).first))
        XCTAssertFalse(stored)
    }

    func testMissingServerKeyRefusesCredentialsWithoutEchoingThem() async throws {
        let locked = ToolConnectionService(namespace: "locked", credentialDirectory: root.appendingPathComponent("Locked"), credentialEnvironment: [:])
        let hub = HubConnections(root: root.appendingPathComponent("LockedHub"), access: access, service: locked)
        var settings = HubToolSettings(name: "Locked", endpoint: URL(string: "https://fixture.invalid/mcp")!, authentication: .token)
        settings.tokenScheme = "Bearer"
        let record = try await hub.configure(settings, id: UUID(), for: ada)
        do {
            try await hub.saveCredentials(.token("must-not-echo"), for: record.id, user: ada)
            XCTFail("Credentials were accepted without the server's key")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("must-not-echo"))
            XCTAssertTrue(error.localizedDescription.contains("key"))
        }
        let stored = await locked.hasCredentials(record)
        XCTAssertFalse(stored)
    }

    func testCheckUsesTheSharedServiceAndSavedToken() async throws {
        let vault = try ConnectionFileStorage(directory: root.appendingPathComponent("CheckCredentials"),
            environment: ["CREDENTIALS_DIRECTORY": root.appendingPathComponent("systemd").path])
        let configuration: @Sendable () -> URLSessionConfiguration = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ToolCheckProtocol.self]
            return configuration
        }
        let service = ToolConnectionService(credentials: vault.store(namespace: "check", kind: "oauth"),
            tokens: vault.store(namespace: "check", kind: "token"), oauth: MCPOAuth(session: URLSession(configuration: configuration())),
            httpConfiguration: configuration)
        let hub = HubConnections(root: root.appendingPathComponent("CheckHub"), access: access, service: service)
        var settings = HubToolSettings(name: "Check", endpoint: URL(string: "https://fixture.invalid/mcp")!, authentication: .token)
        settings.tokenScheme = "Bearer"
        let record = try await hub.configure(settings, id: UUID(), for: ada)
        try await hub.saveCredentials(.token("fixture-check-token"), for: record.id, user: ada)
        let functions = try await hub.check(record.id, for: ada)
        XCTAssertEqual(functions.map(\.name), ["fixture_tool"])
        XCTAssertTrue(hub.store.ready.contains(record.id))
    }
}

/// Every request stays in this process; an unexpected request fails rather than reaching the network.
private final class ToolCheckProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-check-token")
            var body = request.httpBody
            if body == nil, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                body = data
            }
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            var result: [String: Any] = [:]
            let status: Int
            if let id = object["id"] {
                switch object["method"] as? String {
                case "initialize":
                    let params = try XCTUnwrap(object["params"] as? [String: Any])
                    result = ["protocolVersion": try XCTUnwrap(params["protocolVersion"]), "capabilities": ["tools": [:]],
                              "serverInfo": ["name": "Fixture", "version": "1"]]
                case "tools/list":
                    result = ["tools": [["name": "fixture_tool", "description": "Fixture tool", "inputSchema": ["type": "object"]]]]
                default: throw URLError(.unsupportedURL)
                }
                result = ["jsonrpc": "2.0", "id": id, "result": result]
                status = 200
            } else { status = 202 }
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if status == 200 { client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: result)) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
