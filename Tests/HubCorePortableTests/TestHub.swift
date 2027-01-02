// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
import NoodleToolConnections
import NoodleRuntime
import XCTest

@MainActor final class StandInProcess: AgentRuntimeProcess {
    let launch: AgentRuntimeLaunch
    var configuration: AgentRecord { launch.agent }
    var snapshot: AgentRuntimeSnapshot
    var isAlive = false
    var hasInterruptedWork = false
    var canReceiveHeartbeat = false
    init(_ launch: AgentRuntimeLaunch) { self.launch = launch; snapshot = .init(agentID: launch.agent.id, phase: .offline, detail: "") }
    func start() { isAlive = true; snapshot.phase = .ready; launch.onSnapshot(snapshot) }
    func stop(completion: @escaping (Bool) -> Void) { isAlive = false; completion(true) }
    var notifications = 0
    func notify(immediately: Bool) -> UUID { notifications += 1; return UUID() }
    func promoteNotification(_ id: UUID) {}
    /// How often it was given a turn without a message.
    var woken = 0
    func heartbeat() { woken += 1 }
    func wake() { woken += 1 }
    func organize() {}
}

/// The runtime's time, for what it does only hours later.
@MainActor final class TestClock { var now = Date() }

/// The Hub engine without any Mac services. A device talks to it over loopback QUIC.
@MainActor final class TestHub {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-\(UUID())")
    let repository: WorkspaceRepository
    let access: HubAccess
    let runtime: AgentRuntimeCoordinator
    let service = ToolConnectionService(namespace: "test")
    let connections: HubConnections
    let bots: HubBots
    let link: HubLinkService
    let processes: () -> [StandInProcess]

    init(_ test: XCTestCase, applets: (any HubNoodletRunning)? = nil, push: (any CallPushTransport)? = nil,
         pushes: (any HubPushPublisher)? = nil, alerts: (any CallPushTransport)? = nil, separatePins: Bool = false, clock: TestClock? = nil) throws {
        let root = root
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let suite = "TestHub.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        test.addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        var launched: [StandInProcess] = []
        processes = { launched }
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [.codex: CommandLine.arguments[0]]),
                                          defaults: defaults, makeProcess: { launch in
                                              let process = StandInProcess(launch)
                                              launched.append(process)
                                              return process
                                          },
                                          inspectHost: { _ in throw CancellationError() }, now: { clock?.now ?? Date() })
        repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Hub"), handlesToolRequests: true)
        try repository.prepare()
        access = HubAccess(url: root.appendingPathComponent("access.json"))
        connections = HubConnections(root: repository.rootURL, access: access, service: service)
        bots = HubBots(repository: repository, runtime: runtime, access: access, connections: connections,
                       computers: nil, browsers: nil, applets: applets,
                       uploads: root.appendingPathComponent("Uploads", isDirectory: true),
                       readMarks: root.appendingPathComponent("read.json"), pins: separatePins ? root.appendingPathComponent("pins.json") : nil, notifications: nil)
        #if os(Linux) || os(Windows)
        let listen = QUICListener.listen(certificates: root.appendingPathComponent("Certificates"))
        #else
        let listen = LinkServer.listen
        #endif
        link = HubLinkService(hubName: "Mac mini", directory: root.appendingPathComponent("Link"),
                              access: access, profiles: HarnessProfilesController(store: repository.harnessProfiles),
                              bots: bots, connections: connections, port: 0, listen: listen, network: nil,
                              networkPolicy: LinkNetwork(bindings: [.init(interface: "::1", port: 0)]), pushes: pushes, pushDelay: .zero, callPushes: push, alertPushes: alerts)
        test.addTeardownBlock { [link, runtime] in await MainActor.run { link.stop(); runtime.stopAll() } }
    }

    func start() async throws {
        await link.start()
        guard case .listening = link.state else { throw LinkError("Could not listen: \(link.state)") }
    }

    func device(_ name: String, of user: HubUser) async throws -> HubPairing {
        let device = HubPairing(directory: root.appendingPathComponent("Devices/\(UUID())"), deviceName: name)
        await device.join(try link.invite(user).url().absoluteString)
        XCTAssertNil(device.error)
        return device
    }
}
