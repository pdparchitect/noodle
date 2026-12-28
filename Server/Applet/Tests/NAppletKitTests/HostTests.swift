// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Glibc
import XCTest

@testable import NAppletKit

/// nappletd as noodled reaches it: over its socket, sent each bot's noodlet with the request that names it.
@MainActor final class HostTests: XCTestCase {
    private let bot = "4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00"
    private var root: URL!

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp").appendingPathComponent("n-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testNoodledOpensABotsNoodletItSendsAndHearsBackInItsOwnPaths() async throws {
        let host = try NAppletHost(data: root.appendingPathComponent("data"), engine: WPEEngine.forTests)
        defer { host.shutdown() }
        let socket = root.appendingPathComponent("a.sock")
        let me = getuid()
        let server = try AppletConnectionServer(
            socket: socket, authenticate: { _ = try AppletConnection.authenticatePeer($0, users: [me]); return NAppletHost.hub },
            handler: { request, caller in await host.respond(request, caller: caller, file: nil) },
            handover: { request, caller, file in await host.respond(request, caller: caller, file: file) })
        defer { withExtendedLifetime(server) {} }

        // noodled's own folder, which nappletd cannot read on a server.
        let source = root.appendingPathComponent("noodled/Agents/\(bot)/workspace/Game.noodlet")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"version":1,"title":"Game","runtime":"html","entry":"index.html"}"#.utf8).write(to: source.appendingPathComponent("noodlet.json"))
        try Data("<script>window.score = 7</script>".utf8).write(to: source.appendingPathComponent("index.html"))
        let archive = root.appendingPathComponent("Game.archive")
        try NoodletArchive.write(try NoodletPackage(url: source).names(), from: source.resolvingSymlinksInPath(), to: archive)

        func call(_ request: AppletRequest, sending file: URL? = nil) async throws -> AppletResponse {
            try await AppletConnection.call(request, socket: socket, attaching: try file.map(FileHandle.init(forReadingFrom:))) {
                try AppletConnection.authenticatePeer($0, users: [me])
            }
        }
        var open = AppletRequest(.open)
        open.path = source.path
        open.owner = bot
        open.mode = "headless"
        let opened = try await call(open, sending: archive)
        XCTAssertNil(opened.error)
        XCTAssertEqual(opened.path, source.path)
        XCTAssertEqual(opened.sourcePath, source.path)

        var eval = AppletRequest(.eval, sessionID: opened.sessionID)
        eval.owner = bot
        eval.text = "return window.score"
        let answered = try await call(eval)
        XCTAssertEqual(answered.value, "7")

        // Another bot neither sends it in nor reaches the session.
        var other = AppletRequest(.eval, sessionID: opened.sessionID)
        other.owner = "9d0e5b1a-0000-4000-8000-000000000001"
        other.text = "return 1"
        let refused = try await call(other)
        XCTAssertNotNil(refused.error)

        var close = AppletRequest(.close, sessionID: opened.sessionID)
        close.owner = bot
        let closed = try await call(close)
        XCTAssertNil(closed.error)
    }
}
