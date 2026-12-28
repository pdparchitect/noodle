// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import ComputerBridge
import Foundation
import HubCompanions
import HubCore
import NoodleCore
import NoodleRuntime
import NoodleToolConnections
import XCTest

/// What Noodle Computer says of a computer reaches the bots it concerns: the one it names, or every bot the computer
/// is assigned to when it is for them all, as when it finished installing.
@MainActor final class ComputerNoticesTests: XCTestCase {
    func testANoticeForAComputersBotsWakesEachBotItIsAssignedTo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        let computer = UUID(), alice = UUID(), bob = UUID(), elsewhere = UUID()
        let notices = NoticeBox()
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { request in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            switch request.operation {
            case .create: response.computers = [RemoteComputer(id: computer, name: "Build box", kind: "Windows", state: "Installing…", symbol: "pc")]
            case .idle: response.idle = notices.all
            default: break
            }
            return response
        }, openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        _ = try await computers.create(ComputerDraft(template: "windows", name: "Build box", description: nil, symbol: "pc", colour: 0), for: ada)
        for bot in [alice, bob, elsewhere] { access.setOwner(ada, ofBot: bot) }
        try computers.assign([computer], to: alice, for: ada)
        try computers.assign([computer], to: bob, for: ada)

        notices.all = [ComputerIdleNotice(computerID: computer, agentID: nil, note: "Build box finished installing.", assigned: true),
                       ComputerIdleNotice(computerID: computer, agentID: bob, note: "Build box has been running unused.")]
        let woken = await computers.idleNotices()
        XCTAssertEqual(Set(woken.filter { $0.note == "Build box finished installing." }.compactMap(\.agentID)), [alice, bob])
        XCTAssertEqual(woken.filter { $0.note == "Build box has been running unused." }.compactMap(\.agentID), [bob])
    }

    /// A bot is told when one of its person's computers is given to it or taken away, by assigning or by deleting
    /// the computer, so it knows to use it, or to stop; saving the same computers again tells it nothing.
    func testABotIsToldWhenItsComputersChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("told-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        let computer = UUID(), alice = UUID(), bob = UUID()
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { request in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            if request.operation == .create {
                response.computers = [RemoteComputer(id: computer, name: "Build box", kind: "SSH", state: "Running", symbol: "server.rack")]
            }
            return response
        }, openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        var told: [(bot: UUID, note: String)] = []
        computers.onNote = { told.append(($0, $1)) }
        _ = try await computers.create(ComputerDraft(template: "ssh", name: "Build box", description: nil, symbol: "server.rack", colour: 0), for: ada)
        for bot in [alice, bob] { access.setOwner(ada, ofBot: bot) }

        try computers.assign([computer], to: alice, for: ada)
        XCTAssertEqual(told.map(\.bot), [alice])
        XCTAssertTrue(told.last?.note.contains("You were given the computer Build box (SSH).") == true, told.last?.note ?? "")

        try computers.assign([computer], to: alice, for: ada)
        XCTAssertEqual(told.count, 1, "The same computers again say nothing")

        try computers.assign([], to: alice, for: ada)
        XCTAssertEqual(told.map(\.bot), [alice, alice])
        XCTAssertTrue(told.last?.note.contains("You no longer have the computer Build box") == true, told.last?.note ?? "")

        try computers.assign([computer], to: alice, for: ada)
        try computers.assign([computer], to: bob, for: ada)
        told = []
        try await computers.delete(computer, for: ada)
        XCTAssertEqual(Set(told.map(\.bot)), [alice, bob])
        XCTAssertTrue(told.allSatisfy { $0.note.contains("You no longer have the computer Build box") }, "\(told)")
    }

    /// Through the Hub, the note wakes the bot, which reads it with its other wakes.
    func testTheHubWakesABotGivenAComputer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("woken-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = WorkspaceRepository(rootURL: root)
        let alice = try repository.createAgent(named: "Alice", harnessIdentifier: "claude-code").agent
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        access.setOwner(ada, ofBot: alice.id)
        let computer = UUID()
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        let computers = HubComputers(root: root, access: access, tools: tools, assignments: assignments,
                                     stagingRoot: { root }, call: { request in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            if request.operation == .create {
                response.computers = [RemoteComputer(id: computer, name: "Build box", kind: "SSH", state: "Running", symbol: "server.rack")]
            }
            return response
        }, openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        let bots = HubBots(repository: repository, runtime: AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [:]), harnesses: HarnessSelection()),
                           access: access, connections: HubConnections(root: root, access: access, service: ToolConnectionService(namespace: "test"),
                                                                       tools: tools, assignments: assignments),
                           computers: computers, browsers: nil, applets: nil, uploads: root.appendingPathComponent("Uploads"),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        _ = try await computers.create(ComputerDraft(template: "ssh", name: "Build box", description: nil, symbol: "server.rack", colour: 0), for: ada)

        try computers.assign([computer], to: alice.id, for: ada)
        var due: [AgentWake] = []
        for _ in 0..<100 where due.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            due = try repository.listWakes(agentID: alice.id).due
        }
        XCTAssertTrue(due.first?.note.contains("You were given the computer Build box (SSH).") == true, "\(due)")
        withExtendedLifetime(bots) {}
    }
}

private final class NoticeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var notices: [ComputerIdleNotice] = []
    var all: [ComputerIdleNotice] {
        get { lock.withLock { notices } }
        set { lock.withLock { notices = newValue } }
    }
}
#endif
