import ComputerBridge
import Foundation
#if canImport(Glibc)
import Glibc
#endif
import HubCore
import HubLink
import HubWire
@testable import ServerCore
import XCTest

/// The server's Hub as a device sees it: someone named in the file pairs, keeps a bot and talks to it,
/// and is refused what the server does not keep, over the link it really uses: msquic on Linux, and on
/// a Mac the listener Noodle Hub uses.
@MainActor final class ServerHubTests: XCTestCase {
    #if os(Linux)
    /// Each bot runs in its owner's group, held to their plan's limits as the file says when it starts.
    func testEachBotRunsInItsOwnersGroupWithTheirPlansLimits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let cgroup = root.appendingPathComponent("cgroup", isDirectory: true)
        try FileManager.default.createDirectory(at: cgroup, withIntermediateDirectories: true)
        try Data("memory pids\n".utf8).write(to: cgroup.appendingPathComponent("cgroup.controllers"))
        let groups = BotGroups(root: cgroup, memory: 1 << 30)
        try groups.prepare(limits: nil)
        let hub = try ServerHub(configuration: ServerConfiguration(yaml: """
        data: \(root.appendingPathComponent("Data").path)
        plans:
          Family:
            limits:
              processes: 10
        users:
          Ada:
            plan: Family
          Bob: {}
        """), listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")), groups: groups)
        func pids(_ group: URL?) throws -> String {
            try String(contentsOf: XCTUnwrap(group).appendingPathComponent("pids.max"), encoding: .utf8)
        }
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bob = try XCTUnwrap(hub.access.users.first { $0.name == "Bob" })
        let adasBot = UUID(), bobsBot = UUID()
        hub.access.setOwner(ada, ofBot: adasBot)
        hub.access.setOwner(bob, ofBot: bobsBot)
        let adas = try hub.placement.group(forBot: adasBot)
        XCTAssertEqual(adas, cgroup.appendingPathComponent("bots/\(ada.id.uuidString.lowercased())", isDirectory: true))
        XCTAssertEqual(try pids(adas), "10")
        XCTAssertEqual(try pids(try hub.placement.group(forBot: bobsBot)), "max")
        XCTAssertEqual(try hub.placement.group(forBot: UUID()), cgroup.appendingPathComponent("bots/nobody", isDirectory: true))
    }

    /// With computers in the file, a person's device gets the kinds of computer their plan allows from ncomputerd,
    /// over the socket ncomputerd's account answers.
    func testAPersonsDeviceIsOfferedTheComputersNoodleComputerMakes() async throws {
        let root = URL(fileURLWithPath: "/tmp/noodled-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let socket = root.appendingPathComponent("c.sock")
        let provider = try ComputerConnectionServer(socket: socket, authenticate: { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }) { request, _ in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            if request.operation == .templates {
                response.templates = [.init(id: "windows", name: "Windows", description: "Windows 11", symbol: "pc"),
                                      .init(id: "shell", name: "Shell", description: "Alpine", symbol: "terminal")]
            }
            return response
        }
        addTeardownBlock { withExtendedLifetime(provider) {} }
        let account = try XCTUnwrap(getpwuid(getuid())).pointee.pw_name.map { String(cString: $0) } ?? ""
        var configuration = try ServerConfiguration(yaml: """
        data: \(root.appendingPathComponent("Data").path)
        computers:
          socket: \(socket.path)
          account: \(account)
          transfers: \(root.appendingPathComponent("Transfers").path)
        plans:
          Family:
            computers:
              types: [windows]
        users:
          Ada:
            plan: Family
        """)
        configuration.port = 0
        let hub = try ServerHub(configuration: configuration, listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")))
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(hub.link.invite(ada).url().absoluteString)
        XCTAssertNil(device.error)
        guard case .computerTemplates(let templates) = try await device.request(.computerTemplates) else { return XCTFail("no templates") }
        XCTAssertEqual(templates.map(\.id), ["windows"], "Only the kinds Ada's plan allows")
        guard case .computers(let computers) = try await device.request(.computers) else { return XCTFail("no computers") }
        XCTAssertEqual(computers, [])
    }

    /// A computer the file lends someone reaches their devices, kept for them, so they can give it to their bots.
    func testAComputerTheFileLendsSomeoneIsTheirs() async throws {
        let root = URL(fileURLWithPath: "/tmp/noodled-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let socket = root.appendingPathComponent("c.sock")
        let windows = RemoteComputer(id: UUID(), name: "Windows", kind: "SSH", state: "Stopped", symbol: "network")
        let owners = OwnersSeen()
        let provider = try ComputerConnectionServer(socket: socket, authenticate: { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }) { request, _ in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            if request.operation == .list, request.capabilitiesOnly != true {
                response.computers = [windows, RemoteComputer(id: UUID(), name: "Someone else's", kind: "SSH", state: "Stopped", symbol: "network")]
            }
            if request.operation == .setOwner { owners.append(request.owner?.name) }
            return response
        }
        addTeardownBlock { withExtendedLifetime(provider) {} }
        let account = try XCTUnwrap(getpwuid(getuid())).pointee.pw_name.map { String(cString: $0) } ?? ""
        var configuration = try ServerConfiguration(yaml: """
        data: \(root.appendingPathComponent("Data").path)
        computers:
          socket: \(socket.path)
          account: \(account)
        users:
          Ada:
            computers: [windows]
          Bob: {}
        """)
        configuration.port = 0
        let hub = try ServerHub(configuration: configuration, listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")))
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bob = try XCTUnwrap(hub.access.users.first { $0.name == "Bob" })
        for _ in 0..<100 where hub.computers?.computers(for: ada).isEmpty != false { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(hub.computers?.computers(for: ada).map(\.name), ["Windows"], "Matched by name whatever its case")
        XCTAssertEqual(hub.computers?.computers(for: bob).map(\.name), [])
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(hub.link.invite(ada).url().absoluteString)
        guard case .computers(let computers) = try await device.request(.computers) else { return XCTFail("no computers") }
        XCTAssertEqual(computers.map(\.name), ["Windows"])
        for _ in 0..<100 where owners.all.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(Set(owners.all), ["Ada"], "ncomputerd is told whom it is kept for, and only that")
    }
    #endif

    /// Whoever looks after the server finds in its log who paired, connected and left, what was refused, and
    /// what the server did itself, without opening Noodle.
    func testTheLogSaysWhoCameWentAndWasRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let lines = LogLines()
        HubLog.sink = { category, level, line in lines.append("\(category) \(level.rawValue): \(line)") }
        addTeardownBlock { HubLog.sink = nil }
        var configuration = try ServerConfiguration(yaml: "data: \(root.appendingPathComponent("Data").path)\nusers:\n  Ada: {}\n")
        configuration.port = 0
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        let hub = try ServerHub(configuration: configuration, listen: listen)
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        // What the server does itself, as `noodled invite` does, is the server's, not a Mac's.
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let invitation = hub.link.invite(ada)
        XCTAssertEqual(hub.access.log?.entries.last?.who, "The server")
        try await lines.wait(for: "access notice: The server: Invited a device for Ada")

        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(invitation.url().absoluteString)
        XCTAssertNil(device.error)
        try await lines.wait(for: "access notice: Invitation from The server: Paired “Mac” for Ada")

        // Following the Hub, as Noodle does, is being connected; letting go is leaving.
        let identity = try LinkIdentity.loadOrCreate(at: root.appendingPathComponent("Ada's key"))
        hub.access.addDevice(named: "Phone", key: identity.publicKey, for: ada, at: Date())
        let subscription = try await LinkClient.subscribe(LinkProtocol.encode(.subscribe), identity: identity,
                                                          hubKey: invitation.hubKey, endpoints: invitation.endpoints)
        try await subscription.heard()
        try await lines.wait(for: "link notice: Ada on Phone connected")
        subscription.cancel()
        try await lines.wait(for: "link notice: Ada on Phone disconnected")

        // A key the server does not know is turned away and named, so a stranger knocking shows.
        let stranger = try LinkIdentity.loadOrCreate(at: root.appendingPathComponent("Stranger's key"))
        _ = try? await LinkClient.exchange(LinkProtocol.encode(.status), identity: stranger, hubKey: invitation.hubKey,
                                           endpoints: invitation.endpoints, timeout: .seconds(3))
        try await lines.wait(for: "link warning: Turned away a device that is not paired, with key \(stranger.publicKey.fingerprint)")
    }

    /// A bot that cannot run says why in the log, with whose it is, where the server's admin looks first.
    func testABotThatCannotRunSaysWhyInTheLog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let lines = LogLines()
        HubLog.sink = { category, level, line in lines.append("\(category) \(level.rawValue): \(line)") }
        addTeardownBlock { HubLog.sink = nil }
        let missing = root.appendingPathComponent("not-installed/claude").path
        let hub = try ServerHub(configuration: ServerConfiguration(yaml: """
        data: \(root.appendingPathComponent("Data").path)
        harnesses:
          claude-code: \(missing)
        plans:
          Family:
            harnesses: [claude-code]
        users:
          Ada:
            plan: Family
        """), listen: { _, _, _, _ in throw LinkError("Not listening in this test.") })
        try hub.bots.start()
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        _ = try hub.bots.create(LinkBotDraft(name: "Alfred", provider: "claude-code"), for: ada)
        try await lines.wait(containing: "bots warning: Alfred, Ada’s bot, could not run: ")
    }

    /// The file's heartbeat is what the server's bots run on, whatever was set before.
    func testBotsRunOnTheFilesHeartbeat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        func hub(_ heartbeat: String) throws -> ServerHub {
            try ServerHub(configuration: ServerConfiguration(yaml: "data: \(root.path)\nheartbeat: \(heartbeat)\n"), listen: listen)
        }
        let every10 = try hub("10").runtime.heartbeatConfiguration
        XCTAssertTrue(every10.isEnabled)
        XCTAssertEqual(every10.intervalMinutes, 10)
        XCTAssertFalse(try hub("off").runtime.heartbeatConfiguration.isEnabled)
        XCTAssertTrue(try hub("45").runtime.heartbeatConfiguration.isEnabled, "a later file turns them back on")
    }

    func testSomeoneInTheFilePairsKeepsABotAndIsRefusedTheRest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var configuration = try ServerConfiguration(yaml: """
        name: Test Server
        data: \(root.appendingPathComponent("Data").path)
        harnesses:
          claude-code: /bin/sh
        plans:
          Family:
            harnesses: [claude-code]
        users:
          Ada:
            plan: Family
        """)
        configuration.port = 0
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        let hub = try ServerHub(configuration: configuration, listen: listen)
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(hub.link.invite(ada).url().absoluteString)
        XCTAssertNil(device.error)

        guard case .bot(let bot) = try await device.request(.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))) else {
            return XCTFail("no bot")
        }
        // The server runs its bots: a new one is started at once, not left as never started.
        XCTAssertNotEqual(hub.runtime.snapshot(for: bot.id).phase, .offline, hub.runtime.snapshot(for: bot.id).detail)
        _ = try await device.request(.send(LinkOutgoingMessage(conversationID: bot.conversationID, id: UUID(), body: "Hi")))
        guard case .messages(let page) = try await device.request(.messages(conversationID: bot.conversationID, after: 0)) else {
            return XCTFail("no messages")
        }
        XCTAssertEqual(page.messages.last?.body, "Hi")

        do {
            _ = try await device.request(.computers)
            XCTFail("computers were answered")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This Noodle Hub does not keep computers.")
        }
    }
}

/// The owners a stand-in ncomputerd was told of.
private final class OwnersSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String?] = []
    func append(_ name: String?) { lock.withLock { names.append(name) } }
    var all: [String?] { lock.withLock { names } }
}

/// Lines the Hub wrote to its log, as a test reads them.
private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) { lock.withLock { lines.append(line) } }

    /// Waits until `line` is written, failing with what was written instead.
    func wait(for line: String, within seconds: Double = 10) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !lock.withLock({ lines.contains(line) }), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let written = lock.withLock { lines }
        XCTAssertTrue(written.contains(line), "“\(line)” was not written; the log has:\n" + written.joined(separator: "\n"))
    }

    /// Waits until a line with `part` in it is written.
    func wait(containing part: String, within seconds: Double = 10) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !lock.withLock({ lines.contains { $0.contains(part) } }), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let written = lock.withLock { lines }
        XCTAssertTrue(written.contains { $0.contains(part) }, "nothing with “\(part)” was written; the log has:\n" + written.joined(separator: "\n"))
    }
}
