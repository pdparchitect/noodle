// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
#if canImport(Glibc)
import Glibc
#endif
import HubCore
import HubLink
import HubWire
import NoodleCore
import ProductIdentity
@testable import ServerCore
import XCTest

/// The server's Hub as a device sees it: someone named in the file pairs, keeps a bot and talks to it,
/// and is refused what the server does not keep, over the link it really uses: msquic on Linux, and on
/// a Mac the listener Noodle Hub uses.
@MainActor final class ServerHubTests: XCTestCase {
    #if os(Linux)
    private actor CallRelay: CallPushTransport {
        var paths: [String] = []

        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            paths.append(url.path)
            return (200, Data())
        }
    }

    func testCallsRequireMediaAndIsolationAndOnlyPushRequiresOptIn() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("calls-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        for (media, sandboxProblem, optIn) in [(false, nil, true), (true, "blocked", true),
                                              (true, nil, false), (true, nil, true)] as [(Bool, String?, Bool)] {
            let root = base.appendingPathComponent(UUID().uuidString)
            let relay = CallRelay()
            var configuration = try ServerConfiguration(yaml: "data: \(root.path)\n")
            configuration.port = 0
            let hub = try ServerHub(configuration: configuration,
                                    listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")),
                                    mediaAvailable: media, sandboxProblem: sandboxProblem, callPushes: optIn ? relay : nil)
            defer { hub.stop() }
            let enabled = media && sandboxProblem == nil
            XCTAssertEqual(hub.bots.makeCallPeer != nil, enabled)
            XCTAssertEqual(hub.bots.makeCallAudio != nil, enabled)
            XCTAssertFalse(hub.link.addressLookup)
            let owner = try hub.add("Ada")
            let agent = try hub.repository.createAgent(named: "Kai", harnessIdentifier: HarnessProvider.codex.rawValue).agent
            hub.access.setOwner(owner, ofBot: agent.id)
            XCTAssertEqual(try hub.bots.bots(for: owner).first?.canCall, enabled)

            // Start only the local link. Never start a harness or the media peer.
            await hub.link.start()
            guard case .listening = hub.link.state else { return XCTFail("Could not listen") }
            let phone = HubPairing(directory: root.appendingPathComponent("Phone"), deviceName: "Phone")
            await phone.join(try hub.link.invite(owner).url().absoluteString)
            let status = try XCTUnwrap(phone.status)
            XCTAssertEqual(status.ringsThroughPush, enabled && optIn)
            XCTAssertNil(status.addressLookup)
            XCTAssertTrue(status.supportsWidgets)
            XCTAssertFalse(status.supportsWidgetPush)
            if !enabled { XCTAssertTrue(status.harnesses.allSatisfy { $0.voices.isEmpty }) }
            do { _ = try await phone.request(.addressReader); XCTFail("Unexpected address publication") } catch {}

            let expires = Date().addingTimeInterval(600)
            let widget = try phone.callGrant(sealed: Data([1]), expiresAt: expires, widgets: true)
            try await phone.setWidgetAccess(enabled: true, grant: widget, directory: root.appendingPathComponent("Widget"))
            XCTAssertNotNil(hub.access.devices.first?.widgetKey)
            XCTAssertNil(hub.access.devices.first?.widgetGrant)
            let grant = try phone.callGrant(sealed: Data([2]), expiresAt: expires)
            let push = LinkCallPush(grant: grant, callKey: Data(repeating: 3, count: 32))
            if enabled && optIn {
                _ = try await phone.request(.callPush(push))
                XCTAssertEqual(hub.access.devices.first?.callPush?.grant, grant)
            } else {
                do { _ = try await phone.request(.callPush(push)); XCTFail("Unexpected call grant") } catch {}
                XCTAssertNil(hub.access.devices.first?.callPush)
            }
            if enabled {
                let request = try hub.repository.requestCall(agentID: agent.id, reason: "Fixture")
                hub.bots.ringCall(of: agent.id)
                XCTAssertEqual(hub.bots.ringingCalls(for: owner.id).map(\.id), [request.id])
                if optIn {
                    for _ in 0..<100 {
                        if await !relay.paths.isEmpty { break }
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    _ = try await phone.request(.callPush(.init(grant: nil, callKey: nil)))
                    XCTAssertNil(hub.access.devices.first?.callPush)
                }
                hub.bots.stopRinging(request.id)
                _ = try hub.repository.endCall(agentID: agent.id, id: request.id)
            }
            let paths = await relay.paths
            XCTAssertEqual(paths, enabled && optIn ? ["/v1/ring"] : [])
        }
    }
    #endif

    #if os(macOS) || os(Linux)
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
        """), listen: { _, _, _, _ in throw LinkError("Not listening in this test.") }, groups: groups)
        try hub.add("Ada", plan: "Family")
        try hub.add("Bob")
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

    #if os(Linux)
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
        plans:
          Family:
            computers:
              types: [windows]
        """)
        configuration.port = 0
        let hub = try ServerHub(configuration: configuration, listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")))
        try hub.add("Ada", plan: "Family")
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try hub.link.invite(ada).url().absoluteString)
        XCTAssertNil(device.error)
        guard case .computerTemplates(let templates) = try await device.request(.computerTemplates) else { return XCTFail("no templates") }
        XCTAssertEqual(templates.map(\.id), ["windows"], "Only the kinds Ada's plan allows")
        guard case .computers(let computers) = try await device.request(.computers) else { return XCTFail("no computers") }
        XCTAssertEqual(computers, [])
    }
    #endif

    #if os(Linux)
    /// A device of someone whose plan leaves computers and noodlets out is told so, lists no computers and is refused
    /// a new one, though the server lends computers and runs noodlets for others.
    func testADeviceIsToldWhatItsPlanLeavesOut() async throws {
        let root = URL(fileURLWithPath: "/tmp/noodled-\(UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let socket = root.appendingPathComponent("c.sock")
        let provider = try ComputerConnectionServer(socket: socket, authenticate: { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }) { request, _ in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            if request.operation == .templates { response.templates = [.init(id: "shell", name: "Shell", description: "Alpine", symbol: "terminal")] }
            return response
        }
        addTeardownBlock { withExtendedLifetime(provider) {} }
        let account = try XCTUnwrap(getpwuid(getuid())).pointee.pw_name.map { String(cString: $0) } ?? ""
        var configuration = try ServerConfiguration(yaml: """
        data: \(root.appendingPathComponent("Data").path)
        computers:
          socket: \(socket.path)
          account: \(account)
        applets:
          socket: \(root.appendingPathComponent("a.sock").path)
          account: \(account)
        plans:
          Guests:
            computers:
              enabled: false
            applets:
              enabled: false
        """)
        configuration.port = 0
        let hub = try ServerHub(configuration: configuration, listen: QUICListener.listen(certificates: root.appendingPathComponent("Certificates")))
        try hub.add("Ada")
        try hub.add("Gus", plan: "Guests")
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        for (name, included) in [("Ada", true), ("Gus", false)] {
            let user = try XCTUnwrap(hub.access.users.first { $0.name == name })
            let device = HubPairing(directory: root.appendingPathComponent("Device-\(name)"), deviceName: "Mac")
            await device.join(try hub.link.invite(user).url().absoluteString)
            XCTAssertNil(device.error)
            guard case .status(let status) = try await device.request(.status) else { return XCTFail("no status") }
            XCTAssertEqual(status.offersComputers, included, name)
            XCTAssertEqual(status.offersNoodlets, included, name)
            XCTAssertEqual(status.streamsNoodlets, included, name)
            guard case .computers(let computers) = try await device.request(.computers) else { return XCTFail("no computers") }
            XCTAssertEqual(computers, [])
            do {
                guard case .computerTemplates(let templates) = try await device.request(.computerTemplates) else { return XCTFail("no templates") }
                XCTAssertTrue(included, "\(name) was offered \(templates)")
            } catch {
                XCTAssertFalse(included, "\(name): \(error)")
                XCTAssertEqual(error.localizedDescription, "Your plan does not include computers.")
            }
        }
    }
    #endif

    func testCorruptIdentityStopsTheHubBeforeOpeningAListener() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Link/hub.key")
        _ = try LinkIdentity.loadOrCreate(at: file)
        let sidecar = file.appendingPathExtension("mldsa65")
        try Data([1]).write(to: sidecar)
        let configuration = try ServerConfiguration(yaml: "data: \(root.path)\n")
        let hub = try ServerHub(configuration: configuration) { _, _, _, _ in
            XCTFail("A Hub with unreadable credentials opened a listener")
            throw LinkError("Listener was called")
        }
        await hub.link.start()
        guard case .failed(let reason) = hub.link.state else { return XCTFail("Missing identity error") }
        XCTAssertTrue(reason.contains("hub.key"), reason)
        XCTAssertThrowsError(try hub.link.key)
        let user = try hub.add("Ada")
        XCTAssertThrowsError(try hub.link.invite(user))
        XCTAssertEqual(try Data(contentsOf: sidecar), Data([1]))
    }

    /// No address is advertised until all configured listeners have started successfully.
    func testAnUnstartedServerAdvertisesNoAddresses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let configuration = try ServerConfiguration(yaml: "data: \(root.appendingPathComponent("Data").path)\n")
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        let hub = try ServerHub(configuration: configuration, listen: listen)
        let ada = try hub.add("Ada")
        func isLoopback(_ endpoint: LinkEndpoint) -> Bool {
            let host = endpoint.host.lowercased()
            return host.hasPrefix("127.") || host == "::1" || host == "localhost" || host.hasPrefix("::ffff:127.")
        }

        let invitation = try hub.link.invite(ada)

        XCTAssertTrue(invitation.endpoints.isEmpty, "\(invitation.endpoints)")
        XCTAssertFalse(LinkEndpoint.local(port: configuration.port).contains(where: isLoopback))
    }

    /// Whoever looks after the server finds in its log who paired, connected and left, what was refused, and
    /// what the server did itself, without opening Noodle.
    func testTheLogSaysWhoCameWentAndWasRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let lines = LogLines()
        ProductLog.sink = { lines.append("\($0.category.rawValue) \($0.level.rawValue): \($0.line)") }
        addTeardownBlock { ProductLog.sink = nil }
        var configuration = try ServerConfiguration(yaml: "data: \(root.appendingPathComponent("Data").path)\n")
        configuration.port = 0
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        let hub = try ServerHub(configuration: configuration, listen: listen)
        try hub.add("Ada")
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        // What the server does itself, as `noodlectl user invite` does, is the server's, not a Mac's.
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let invitation = try hub.link.invite(ada)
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
        ProductLog.sink = { lines.append("\($0.category.rawValue) \($0.level.rawValue): \($0.line)") }
        addTeardownBlock { ProductLog.sink = nil }
        let missing = root.appendingPathComponent("not-installed/claude").path
        let hub = try ServerHub(configuration: ServerConfiguration(yaml: """
        data: \(root.appendingPathComponent("Data").path)
        harnesses:
          claude-code: \(missing)
        plans:
          Family:
            harnesses: [claude-code]
        """), listen: { _, _, _, _ in throw LinkError("Not listening in this test.") })
        try hub.add("Ada", plan: "Family")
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
            try ServerHub(configuration: ServerConfiguration(yaml: "data: \(root.path)\nheartbeat: \(heartbeat)\ntask-review: \(heartbeat == "off" ? "off" : "3")\n"), listen: listen)
        }
        let every10 = try hub("10").runtime.heartbeatConfiguration
        XCTAssertTrue(every10.isEnabled)
        XCTAssertEqual(every10.intervalMinutes, 10)
        XCTAssertEqual(try hub("10").runtime.taskReviewDays, 3)
        XCTAssertEqual(try hub("off").runtime.taskReviewDays, 0)
        XCTAssertFalse(try hub("off").runtime.heartbeatConfiguration.isEnabled)
        XCTAssertTrue(try hub("45").runtime.heartbeatConfiguration.isEnabled, "a later file turns them back on")
    }

    /// A device shows a file's picture from a small copy the server makes, as a Mac's Hub does, rather than downloading
    /// the whole file; a file with nothing to show has none.
    func testADeviceGetsASmallPictureOfAFileWithoutDownloadingIt() async throws {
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
        """)
        configuration.port = 0
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        let hub = try ServerHub(configuration: configuration, listen: listen)
        try hub.add("Ada", plan: "Family")
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try hub.link.invite(ada).url().absoluteString)
        XCTAssertNil(device.error)
        guard case .bot(let bot) = try await device.request(.createBot(LinkBotDraft(name: "Alfred", provider: "claude-code"))) else {
            return XCTFail("no bot")
        }

        // A red picture, 1000 by 500.
        let red = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAA+gAAAH0CAIAAAAhSpB6AAAIeklEQVR42u3WMQ0AAAjAsPk3DSY4OJpUwa41BQAAPCcBAAAYdwAA"
        + "wLgDAIBxBwAAjDsAAGDcAQDAuAMAAMYdAAAw7gAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAwLgDAIBxBwAAjDsAACAB"
        + "AAAYdwAAwLgDAIBxBwAAjDsAAGDcAQDAuAMAAMYdAAAw7gAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAwLgDAIBxBwAA"
        + "jDsAAGDcAQDAuAMAAMYdAACMOwAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADAuAMAAMYd"
        + "AACMOwAAYNwBAADjDgAAxh0AADDuAABg3AEAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADAuAMAgHEHAACMOwAAYNwBAMC4AwAA"
        + "xh0AADDuAABg3AEAAOMOAAAYdwAAMO4AAIBxBwAA4w4AABh3AADAuAMAgHEHAACMOwAAYNwBAMC4AwAAxh0AAIw7AABg3AEAAOMO"
        + "AADGHQAAMO4AAIBxBwAA4w4AABh3AADAuAMAgHEHAACMOwAAGHcAAMC4AwAAxh0AAIw7AABg3AEAAOMOAADGHQAAMO4AAGDcAQAA"
        + "4w4AABh3AAAw7gAAgHEHAACMOwAAGHcAAMC4AwAAxh0AAIw7AABg3AEAwLgDAADGHQAAMO4AAGDcAQAA4w4AABh3AAAw7gAAgHEH"
        + "AADjDgAAGHcAAMC4AwCAcQcAAIw7AABg3AEAwLgDAADGHQAAMO4AAGDcAQAA4w4AAMYdAAAw7gAAgHEHAADjDgAAGHcAAMC4AwCA"
        + "cQcAAIw7AAAYdwAAwLgDAADGHQAAjDsAAGDcAQAA4w4AAMYdAAAw7gAAgHEHAADjDgAAGHcAADDuAACAcQcAAIw7AAAYdwAAwLgD"
        + "AADGHQAAjDsAAGDcAQDAuAMAAMYdAAAw7gAAYNwBAADjDgAAGHcAADDuAACAcQcAAIw7AAAYdwAAwLgDAIBxBwAAjDsAAGDcAQDA"
        + "uAMAAMYdAAAw7gAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAwLgDAIBxBwAAjDsAAGDcAQDAuAMAAMYdAACMOwAAYNwB"
        + "AADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADAuAMAAMYdAACMOwAAYNwBAADjDgAAxh0AADDuAABg"
        + "3AEAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADAuAMAgHEHAACMOwAAYNwBAMC4AwAAxh0AADDuAABg3AEAAOMOAAAYdwAAMO4A"
        + "AIBxBwAA4w4AABh3AADAuAMAgHEHAACMOwAAYNwBAMC4AwAAxh0AAIy7BAAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAA"
        + "wLgDAIBxBwAAjDsAABh3AADAuAMAAMYdAACMOwAAYNwBAADjDgAAxh0AADDuAACABAAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMO"
        + "AAAYdwAAwLgDAIBxBwAAjDsAABh3AADAuAMAAMYdAACMOwAAYNwBAADjDgAAxh0AADDuAACABAAAYNwBAADjDgAAxh0AADDuAACA"
        + "cQcAAOMOAAAYdwAAwLgDAIBxBwAAjDsAABh3AADAuAMAAMYdAACMOwAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAMO4A"
        + "AIBxBwAAjDsAABh3AADAuAMAAMYdAACMOwAAYNwBAMC4AwAAxh0AADDuAABg3AEAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADA"
        + "uAMAgHEHAACMOwAAYNwBAMC4AwAAxh0AADDuAABg3AEAAOMOAADGHQAAMO4AAIBxBwAA4w4AABh3AADAuAMAgHEHAACMOwAAYNwB"
        + "AMC4AwAAxh0AAIw7AABg3AEAAOMOAADGHQAAMO4AAIBxBwAA4w4AABh3AAAw7gAAgHEHAACMOwAAGHcAAMC4AwAAxh0AAIw7AABg"
        + "3AEAAOMOAADGHQAAMO4AAGDcAQAA4w4AABh3AAAw7gAAgHEHAACMOwAAGHcAAMC4AwCAcQcAAIw7AABg3AEAwLgDAADGHQAAMO4A"
        + "AGDcAQAA4w4AABh3AAAw7gAAgHEHAADjDgAAGHcAAMC4AwCAcQcAAIw7AABg3AEAwLgDAADGHQAAjDsAAGDcAQAA4w4AAMYdAAAw"
        + "7gAAgHEHAADjDgAAGHcAAMC4AwCAcQcAAIw7AAAYdwAAwLgDAADGHQAAjDsAAGDcAQAA4w4AAMYdAAAw7gAAYNwBAADjDgAAGHcA"
        + "ADDuAACAcQcAAIw7AAAYdwAAwLgDAADGHQAAjDsAAGDcAQDAuAMAAMYdAAAw7gAAYNwBAADjDgAAGHcAADDuAACAcQcAAOMOAAAY"
        + "dwAAwLgDAIBxBwAAjDsAAGDcAQDAuAMAAMYdAAAw7gAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAwLgDAIBxBwAAjDsA"
        + "ABh3AADAuAMAAMYdAACMOwAAYNwBAADjDgAAxh0AADDuAACAcQcAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADAuAMAAMYdAACM"
        + "OwAAYNwBAMC4AwAAxh0AADDuAABg3AEAAOMOAAAYdwAAMO4AAIBxBwAAjDsAABh3AADAuAMAgHEHAACMOwAAYNwBAMC4AwAAxh0A"
        + "ADDuAABg3AEAAOMOAADGHQAAMO4AAIBxBwAA4w4AABh3AADAuAMAgHEHAACMOwAAYNwBAMC4AwAAxh0AAIw7AABg3AEAAOMOAADG"
        + "HQAAMO4AAIBxBwAA4w4AABh3AAAw7hIAAIBxBwAADiwae/DYRIkxrAAAAABJRU5ErkJggg==")!
        let picture = LinkAttachment(id: UUID(), filename: "Red.png", mediaType: "image/png", byteCount: red.count)
        _ = try await device.request(.upload(conversationID: bot.conversationID, attachment: picture, offset: 0, data: red))
        guard case .picture(let preview?) = try await device.request(
            .attachmentPreview(conversationID: bot.conversationID, attachmentID: picture.id, pixels: 720)) else {
            return XCTFail("No preview")
        }
        XCTAssertEqual(Self.jpegSize(preview)?.width, 720)
        XCTAssertEqual(Self.jpegSize(preview)?.height, 360)

        let note = LinkAttachment(id: UUID(), filename: "Note.txt", mediaType: "text/plain", byteCount: 3)
        _ = try await device.request(.upload(conversationID: bot.conversationID, attachment: note, offset: 0, data: Data("cat".utf8)))
        let none = try await device.request(.attachmentPreview(conversationID: bot.conversationID, attachmentID: note.id, pixels: 720))
        XCTAssertEqual(none, .picture(nil))
    }

    /// A JPEG's size, from its frame header.
    private static func jpegSize(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var offset = 2
        while offset + 9 < bytes.count, bytes[offset] == 0xFF {
            let marker = bytes[offset + 1], length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            if (0xC0...0xC3).contains(marker) {
                return (Int(bytes[offset + 7]) << 8 | Int(bytes[offset + 8]), Int(bytes[offset + 5]) << 8 | Int(bytes[offset + 6]))
            }
            offset += 2 + length
        }
        return nil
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
        """)
        configuration.port = 0
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        let hub = try ServerHub(configuration: configuration, listen: listen)
        try hub.add("Ada", plan: "Family")
        try await hub.start()
        addTeardownBlock { await MainActor.run { hub.stop() } }
        guard case .listening = hub.link.state else { throw XCTSkip("Could not listen: \(hub.link.state)") }

        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let device = HubPairing(directory: root.appendingPathComponent("Device"), deviceName: "Mac")
        await device.join(try hub.link.invite(ada).url().absoluteString)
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

        // Ada sees her own bots' usage, and nobody else's.
        let bea = try hub.add("Bea")
        let jeeves = try hub.repository.createAgent(named: "Jeeves", harnessIdentifier: "claude-code").agent
        hub.access.setOwner(bea, ofBot: jeeves.id)
        for (id, name, owner, tokens) in [(bot.id, "Alfred", ada.id, 3000), (jeeves.id, "Jeeves", bea.id, 5000)] {
            hub.runtime.onUsage?(UsageSample(date: Date(), agentID: id, agentName: name, harness: "claude-code", model: "sonnet",
                                             tokens: UsageTokens(input: tokens), costUSD: nil, owner: owner))
        }
        let week = LinkUsageQuery(from: Date().addingTimeInterval(-86_400), to: Date().addingTimeInterval(86_400), by: .bot)
        guard case .usage(let mine) = try await device.request(.usage(week)) else { return XCTFail("no usage") }
        XCTAssertEqual(mine.rows.map(\.name), ["Alfred"])
        XCTAssertEqual(mine.tokens.total, 3000)
        var someoneElses = week
        someoneElses.person = "Bea"
        do {
            _ = try await device.request(.usage(someoneElses))
            XCTFail("Ada saw Bea's usage")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Only an admin of this Hub can see someone else's usage.")
        }
    }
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
