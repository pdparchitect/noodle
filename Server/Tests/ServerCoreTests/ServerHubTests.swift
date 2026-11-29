import Foundation
import HubCore
import HubLink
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
    #endif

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
