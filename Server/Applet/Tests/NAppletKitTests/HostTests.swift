// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Glibc
import SurfaceEncoding
import SurfaceWire
import TrustedFiles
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

    /// Someone watches a bot's noodlet live, as noodled relays it: a key frame of the page at its size, their clicks
    /// reach the page, and bots wait until they leave.
    func testAPersonWatchesABotsNoodletLiveAndBotsWaitMeanwhile() async throws {
        guard let path = ProcessInfo.processInfo.environment["OPENH264"] else {
            throw XCTSkip("Set OPENH264 to Cisco's libopenh264 \(OpenH264.version) to encode.")
        }
        let codec = OpenH264(data: root, allowed: true, download: nil, service: "nappletd")
        try codec.load(URL(fileURLWithPath: path))
        let host = try NAppletHost(data: root.appendingPathComponent("data"), engine: WPEEngine.forTests, openH264: codec)
        defer { host.shutdown() }
        let socket = root.appendingPathComponent("a.sock")
        let me = getuid()
        let server = try AppletConnectionServer(
            socket: socket, authenticate: { _ = try AppletConnection.authenticatePeer($0, users: [me]); return NAppletHost.hub },
            handler: { request, caller in await host.respond(request, caller: caller, file: nil) },
            handover: { request, caller, file in await host.respond(request, caller: caller, file: file) },
            surface: { request, caller, socket in await host.watch(request, caller: caller, socket: socket) })
        defer { withExtendedLifetime(server) {} }
        let authenticate: @Sendable (Int32) throws -> String = { try AppletConnection.authenticatePeer($0, users: [me]) }

        let source = root.appendingPathComponent("noodled/Agents/\(bot)/workspace/Board.noodlet")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"version":1,"title":"Board","runtime":"html","entry":"index.html"}"#.utf8).write(to: source.appendingPathComponent("noodlet.json"))
        try Data("""
        <body style="margin:0;background:#2a6"><script>window.clicks = 0; addEventListener('click', () => window.clicks++)</script></body>
        """.utf8).write(to: source.appendingPathComponent("index.html"))
        let archive = root.appendingPathComponent("Board.archive")
        try NoodletArchive.write(try NoodletPackage(url: source).names(), from: source.resolvingSymlinksInPath(), to: archive)
        var open = AppletRequest(.open)
        open.path = source.path
        open.owner = bot
        open.mode = "headless"
        let opened = try await AppletConnection.call(open, socket: socket, attaching: try FileHandle(forReadingFrom: archive), authenticate: authenticate)
        XCTAssertNil(opened.error)
        let listed = try await AppletConnection.call(AppletRequest(.list), socket: socket, authenticate: authenticate)
        XCTAssertEqual(listed.features, [SurfaceSocket.feature], "It says it shows noodlets live")

        var watch = AppletRequest(.surfaceStream, sessionID: opened.sessionID)
        watch.owner = bot
        let viewer = try await AppletConnection.openSurface(watch, socket: socket, authenticate: authenticate)
        defer { viewer.close() }
        var frames = viewer.frames.makeAsyncIterator()
        let capability = await frames.next()
        XCTAssertEqual(capability.flatMap(SurfacePaste.init), .available(true))
        let next = await frames.next()
        let packet = try XCTUnwrap(SurfacePacket.decode(try XCTUnwrap(next))?.first)
        XCTAssertTrue(packet.keyFrame)
        XCTAssertEqual(packet.parameterSets.count, 2)
        XCTAssertGreaterThan(packet.width, 0)
        XCTAssertGreaterThan(packet.height, 0)

        var eval = AppletRequest(.eval, sessionID: opened.sessionID)
        eval.owner = bot
        eval.text = "return window.clicks"
        let busy = try await AppletConnection.call(eval, socket: socket, authenticate: authenticate)
        XCTAssertEqual(busy.errorCode, "session-busy", "A bot waits while a person watches")

        viewer.send(SurfaceControl.input(.pointer(.down, x: 20, y: 20)).encoded)
        viewer.send(SurfaceControl.input(.pointer(.up, x: 20, y: 20)).encoded)
        try await Task.sleep(for: .milliseconds(300))
        viewer.close()
        var answer = AppletResponse()
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            answer = try await AppletConnection.call(eval, socket: socket, authenticate: authenticate)
        } while answer.errorCode == "session-busy" && ContinuousClock.now < deadline
        XCTAssertEqual(answer.value, "1", "The click reached the page, and once the viewer left the bot could ask")
    }

    /// Cisco's licence has whoever runs OpenH264 able to turn it off: then nappletd shows nothing live.
    func testWithOpenH264OffNothingIsShownLive() async throws {
        let codec = OpenH264(data: root, allowed: false, download: nil, service: "nappletd")
        let host = try NAppletHost(data: root.appendingPathComponent("data"), engine: WPEEngine.forTests, openH264: codec)
        defer { host.shutdown() }
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let socket = SurfaceSocket(fd: fds[0], held: true)
        defer { socket.close(); close(fds[1]) }
        var watch = AppletRequest(.surfaceStream, sessionID: UUID())
        watch.owner = bot
        let refused = await host.watch(watch, caller: NAppletHost.hub, socket: socket)
        XCTAssertEqual(refused.error, "Live views are off on this machine: nappletd.yaml has openh264: false, which keeps nappletd from downloading and using Cisco's OpenH264.")
    }

    func testTheFileCanTurnOpenH264Off() throws {
        let places = ServicePlaces(service: "nappletd", account: "nappletd", user: 0, home: root.path, environment: [:])
        XCTAssertTrue(try NAppletConfiguration(yaml: "", defaults: places).openH264)
        XCTAssertFalse(try NAppletConfiguration(yaml: "openh264: false\n", defaults: places).openH264)
        XCTAssertThrowsError(try NAppletConfiguration(yaml: "openh264: maybe\n", defaults: places)) {
            XCTAssertEqual($0.localizedDescription, "nappletd.yaml: openh264: expected true or false.")
        }
    }

    /// A bot records its noodlet, picture and sound, and reads the MP4 back over the socket, as noodled does.
    func testABotRecordsItsNoodletWithItsSound() async throws {
        guard let path = ProcessInfo.processInfo.environment["OPENH264"] else {
            throw XCTSkip("Set OPENH264 to Cisco's libopenh264 \(OpenH264.version) to encode.")
        }
        let codec = OpenH264(data: root, allowed: true, download: nil, service: "nappletd")
        try codec.load(URL(fileURLWithPath: path))
        let host = try NAppletHost(data: root.appendingPathComponent("data"), engine: WPEEngine.forTests, openH264: codec)
        defer { host.shutdown() }
        let source = root.appendingPathComponent("noodled/Agents/\(bot)/workspace/Tone.noodlet")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"version":1,"title":"Tone","runtime":"html","entry":"index.html"}"#.utf8).write(to: source.appendingPathComponent("noodlet.json"))
        try Data("""
        <body style="margin:0"><canvas id=c width=320 height=200></canvas><script>
        const context = new AudioContext(), tone = context.createOscillator();
        tone.connect(context.destination); tone.start();
        const draw = time => { const g = c.getContext('2d'); g.fillStyle = `hsl(${time / 5 % 360} 80% 50%)`; g.fillRect(0, 0, 320, 200); requestAnimationFrame(draw); };
        requestAnimationFrame(draw);
        </script></body>
        """.utf8).write(to: source.appendingPathComponent("index.html"))
        let archive = root.appendingPathComponent("Tone.archive")
        try NoodletArchive.write(try NoodletPackage(url: source).names(), from: source.resolvingSymlinksInPath(), to: archive)
        var open = AppletRequest(.open)
        open.path = source.path
        open.owner = bot
        open.mode = "headless"
        let opened = await host.respond(open, caller: NAppletHost.hub, file: try FileHandle(forReadingFrom: archive))
        XCTAssertNil(opened.error)

        var start = AppletRequest(.recordStart, sessionID: opened.sessionID)
        start.owner = bot
        start.duration = 1
        let started = await host.respond(start, caller: NAppletHost.hub, file: nil)
        XCTAssertNil(started.error)
        try await Task.sleep(for: .milliseconds(1200))
        var stop = AppletRequest(.recordStop, sessionID: opened.sessionID)
        stop.owner = bot
        let stopped = await host.respond(stop, caller: NAppletHost.hub, file: nil)
        XCTAssertNil(stopped.error)
        XCTAssertEqual(stopped.mediaType, "video/mp4")

        var movie = Data(), offset = 0, done = false
        while !done {
            var read = AppletRequest(.artifact)
            read.owner = bot
            read.artifactID = stopped.artifactID
            read.offset = offset
            let part = await host.respond(read, caller: NAppletHost.hub, file: nil)
            XCTAssertNil(part.error)
            movie += part.data ?? Data()
            offset = part.offset ?? offset
            done = part.done ?? true
        }
        XCTAssertEqual(String(decoding: movie[4..<8], as: UTF8.self), "ftyp")
        XCTAssertNotNil(movie.range(of: Data("avc1".utf8)), "With its picture")
        XCTAssertNotNil(movie.range(of: Data("Opus".utf8)), "And the tone it played")
    }
}

