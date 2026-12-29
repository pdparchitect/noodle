// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import BrowserBridge
import Foundation
import Glibc
import HubCompanions
import HubCore
import NoodleCore
@testable import ServerCore
import XCTest

/// The browsers a server lends, from nbrowserd on the same machine: made for a person, theirs on the Hub, and asked of
/// nbrowserd only on the socket its own account answers.
@MainActor final class BrowserLendingTests: XCTestCase {
    private final class Provider: @unchecked Sendable {
        let lock = NSLock()
        var asked: [BrowserOperation] = []
        var owners: [UUID: BrowserOwner?] = [:]
        let made = RemoteBrowser(id: UUID(), name: "Research", description: nil, symbol: "globe", colour: 0, icon: nil, muted: true,
                                 paused: false, tabCount: 0, owner: nil)
        func answer(_ request: BrowserRequest) -> BrowserResponse {
            lock.withLock {
                asked.append(request.operation)
                var response = BrowserResponse()
                switch request.operation {
                case .create: response.browser = made
                case .list: response.browsers = [made]
                case .setOwner: owners[request.browserID!] = request.owner
                default: break
                }
                return response
            }
        }
    }

    private var root: URL!

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp").appendingPathComponent("bl-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Hub"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func serve(_ provider: Provider, at socket: URL) throws -> BrowserConnectionServer {
        let me = getuid()
        return try BrowserConnectionServer(socket: socket, authenticate: { try BrowserConnection.authenticatePeer($0, users: [me]) },
                                           handler: { request, _ in provider.answer(request) })
    }

    func testABrowserIsMadeInNbrowserdForItsPerson() async throws {
        let provider = Provider()
        let socket = root.appendingPathComponent("b.sock")
        let server = try serve(provider, at: socket)
        defer { withExtendedLifetime(server) {} }
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        let me = String(cString: getpwuid(getuid())!.pointee.pw_name)
        let browsers = ServerBrowsers.make(.init(socket: socket, account: me), root: root.appendingPathComponent("Hub"), access: access,
                                           tools: ToolProviderRegistry(), assignments: ToolAssignmentStore())
        let made = try await browsers.create(BrowserDraft(name: "Research"), for: ada)
        XCTAssertEqual(made.id, provider.made.id)
        // As the server does whenever owners change.
        await browsers.synchronizeOwners()
        XCTAssertEqual(provider.lock.withLock { provider.owners[made.id]??.name }, "Ada", "nbrowserd lists it as Ada's")
        XCTAssertEqual(browsers.link(for: ada).map(\.name), ["Research"])
    }

    func testOnlyNbrowserdsOwnAccountIsAsked() async throws {
        let provider = Provider()
        let socket = root.appendingPathComponent("b.sock")
        let server = try serve(provider, at: socket)
        defer { withExtendedLifetime(server) {} }
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        // An account this test doesn't run as, which CI's root is.
        let other = try XCTUnwrap(getpwnam("nobody"))
        try XCTSkipIf(other.pointee.pw_uid == getuid(), "This runs as nobody")
        let browsers = ServerBrowsers.make(.init(socket: socket, account: "nobody"), root: root.appendingPathComponent("Hub"), access: access,
                                           tools: ToolProviderRegistry(), assignments: ToolAssignmentStore())
        do {
            _ = try await browsers.create(BrowserDraft(name: "Research"), for: ada)
            XCTFail("Asked a socket another account answers")
        } catch { XCTAssertEqual(error.localizedDescription, "This account may not use the browser provider.") }
        XCTAssertTrue(provider.lock.withLock { provider.asked.isEmpty })
    }
}
#endif
