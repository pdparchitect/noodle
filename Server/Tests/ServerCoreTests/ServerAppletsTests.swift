// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import AppletService
import Foundation
import Glibc
import HubCore
import HubWire
import NoodleCore
import NoodleRuntime
import NoodleToolConnections
@testable import ServerCore
import XCTest

/// noodled sends a bot's noodlet to nappletd with each request that names it, as nappletd cannot read its files.
@MainActor final class ServerAppletsTests: XCTestCase {
    let bot = "4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00"

    func testABotsNoodletGoesWithItsRequestAndARestartSendsItsNewestFiles() async throws {
        let root = URL(fileURLWithPath: "/tmp").appendingPathComponent("s-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let noodlet = root.appendingPathComponent("Agents/\(bot)/workspace/Game.noodlet")
        try FileManager.default.createDirectory(at: noodlet, withIntermediateDirectories: true)
        try Data(#"{"version":1,"title":"Game","runtime":"html","entry":"index.html"}"#.utf8).write(to: noodlet.appendingPathComponent("noodlet.json"))
        try Data("one".utf8).write(to: noodlet.appendingPathComponent("index.html"))

        // A stand-in for nappletd: it unpacks what it is sent and says what the page holds.
        let me = getuid(), session = UUID()
        let heard = Heard()
        let socket = root.appendingPathComponent("a.sock")
        let server = try AppletConnectionServer(
            socket: socket, authenticate: { _ = try AppletConnection.authenticatePeer($0, users: [me]); return "hub" },
            handler: { request, _ in
                heard.add("\(request.operation.rawValue) without a noodlet")
                var response = AppletResponse()
                response.sessionID = request.sessionID
                return response
            },
            handover: { request, _, file in
                let unpacked = root.appendingPathComponent("unpacked-\(UUID().uuidString)")
                try? NoodletArchive.extract(URL(fileURLWithPath: "/proc/self/fd/\(file.fileDescriptor)"), to: unpacked)
                let page = (try? String(contentsOf: unpacked.appendingPathComponent("index.html"), encoding: .utf8)) ?? "nothing"
                heard.add("\(request.operation.rawValue) \(request.path ?? "") \(page)")
                var response = AppletResponse()
                response.sessionID = session
                response.path = request.path
                return response
            })
        defer { withExtendedLifetime(server) {} }

        let account = String(cString: getpwuid(me).pointee.pw_name)
        let applets = ServerApplets(ServerConfiguration.Applets(socket: socket, account: account))
        var open = AppletRequest(.open)
        open.path = noodlet.path
        open.owner = bot
        open.mode = "headless"
        let opened = try await applets.tool(open)
        XCTAssertEqual(opened.sessionID, session)

        try Data("two".utf8).write(to: noodlet.appendingPathComponent("index.html"))
        var restart = AppletRequest(.restart, sessionID: session)
        restart.owner = bot
        _ = try await applets.tool(restart)
        XCTAssertEqual(heard.lines, ["open \(noodlet.path) one", "validate \(noodlet.path) two", "restart without a noodlet"])

        // Only a bot's request goes through the tool, and never into the foreground.
        var foreground = AppletRequest(.open)
        foreground.owner = bot
        foreground.mode = "foreground"
        foreground.path = noodlet.path
        do {
            _ = try await applets.tool(foreground)
            XCTFail("A bot's noodlet stays out of sight")
        } catch {}
    }
}

extension ServerAppletsTests {
    /// Someone watching a bot's noodlet is relayed nappletd's live view of it, asked by the server's own account.
    func testALiveViewComesFromNappletd() async throws {
        let root = URL(fileURLWithPath: "/tmp").appendingPathComponent("s-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let me = getuid(), session = UUID()
        let asked = Heard()
        let server = try AppletConnectionServer(
            socket: root.appendingPathComponent("a.sock"),
            authenticate: { _ = try AppletConnection.authenticatePeer($0, users: [me]); return "hub" },
            handler: { _, _ in AppletResponse() },
            surface: { request, _, socket in
                asked.add("\(request.operation.rawValue) \(request.sessionID == session)")
                socket.send(Data("video".utf8))
                return AppletResponse()
            })
        defer { withExtendedLifetime(server) {} }
        let applets = ServerApplets(ServerConfiguration.Applets(socket: root.appendingPathComponent("a.sock"),
                                                                account: String(cString: getpwuid(me).pointee.pw_name)))
        var watch = AppletRequest(.surfaceStream, sessionID: session)
        watch.owner = bot
        _ = try await applets.liveView(watch)
        XCTAssertEqual(asked.lines, ["surface-stream true"])
    }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [String] = []
    func add(_ line: String) { lock.withLock { heard.append(line) } }
    var lines: [String] { lock.withLock { heard } }
}

extension ServerAppletsTests {
    /// Stands in for nappletd: which bots it was told may use the applet tool.
    private final class Runner: HubNoodletRunning {
        var granted: Set<UUID> = []
        func start(agents: [AgentRecord]) { granted = Set(agents.map(\.id)) }
        func hasPreview(_ url: URL) async -> Bool { false }
        func listedNoodlets() async throws -> [AppletItem] { [] }
        func companion(_ request: AppletRequest) async throws -> AppletResponse { throw LinkError("Not here.") }
        func liveView(_ request: AppletRequest) async throws -> any HubLiveView { throw LinkError("Not here.") }
    }

    /// A bot has the applet tool only while its owner's plan, and the server, include noodlets.
    func testOnlyBotsWhoseOwnersHaveNoodletsGetTheAppletTool() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodlets-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let alice = try repository.createAgent(named: "Alice").agent, bert = try repository.createAgent(named: "Bert").agent
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada"), bob = try access.addUser(named: "Bob")
        let family = try access.addPlan(named: "Family")
        access.move(bob, to: family)
        access.setOwner(ada, ofBot: alice.id)
        access.setOwner(bob, ofBot: bert.id)
        let runner = Runner()
        let bots = HubBots(repository: repository, runtime: AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [:]), harnesses: HarnessSelection()),
                           access: access, connections: HubConnections(root: root, access: access, service: ToolConnectionService(namespace: "test"),
                                                                       tools: ToolProviderRegistry(), assignments: ToolAssignmentStore()),
                           computers: nil, browsers: nil, applets: runner, uploads: root.appendingPathComponent("Uploads"),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        try bots.start()
        defer { bots.stop() }
        XCTAssertEqual(runner.granted, [alice.id, bert.id])
        access.setOffers(.noodlets, false, in: family)
        for _ in 0..<1000 where runner.granted.count != 1 { await Task.yield() }
        XCTAssertEqual(runner.granted, [alice.id], "Bob's plan leaves noodlets out")
        access.setOffers(.noodlets, false)
        for _ in 0..<1000 where !runner.granted.isEmpty { await Task.yield() }
        XCTAssertEqual(runner.granted, [], "The server leaves them out for everyone")
        access.setOffers(.noodlets, true)
        access.setOffers(.noodlets, true, in: family)
        for _ in 0..<1000 where runner.granted.count != 2 { await Task.yield() }
        XCTAssertEqual(runner.granted, [alice.id, bert.id])
    }
}
#endif
