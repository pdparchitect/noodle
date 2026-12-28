// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import HubMac
import NoodleCore
@testable import NoodleToolConnections
import NoodleRuntime
import XCTest

/// Starting the Hub's bots hands each of them the applet tool while Noodle Applet is installed, and
/// stopping them takes it back. Built by hand rather than through `Hub`, whose Applet controller asks
/// whether this Mac has Noodle Applet.
@MainActor final class HubBotsStartTests: XCTestCase {
    func testStartingTheBotsGrantsThemTheAppletToolAndStoppingTakesItBack() throws {
        let (runtime, _) = try fakeRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-bots-start-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        try repository.prepare()
        let kai = try repository.createAgent(named: "Kai").agent
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        let service = ToolConnectionService(credentials: NoCredentials(), oauth: MCPOAuth(), httpConfiguration: { .ephemeral })
        let connections = HubConnections(root: root, access: access, service: service, tools: tools, assignments: assignments)
        // Noodle Computer, Browser and Applet are never reached here.
        let computers = HubComputers(root: root, access: access, tools: tools, assignments: assignments,
                                     call: { _ in throw Unreachable() })
        let browsers = HubBrowsers(root: root, access: access, tools: tools, assignments: assignments,
                                   call: { _ in throw Unreachable() })
        let applets = AppletController(connection: { _ in throw Unreachable() }, isInstalled: { true })
        var grants: [[UUID: Set<String>]] = []
        applets.onGrantsChange = { grants.append($0) }
        let bots = HubBots(repository: repository, runtime: runtime, access: access, connections: connections,
                           computers: computers, browsers: browsers, applets: applets,
                           uploads: root.appendingPathComponent("Uploads", isDirectory: true),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)

        let ada = try access.addUser(named: "Ada")
        let remote = try repository.createAgent(named: "Eli").agent
        access.setOwner(ada, ofBot: remote.id)
        let account = try connections.add(ToolConnection(name: "Fixture", endpoint: URL(string: "https://example.com/mcp")!), for: ada)
        try connections.assign([account.id], to: remote.id, for: ada)
        let mac = access.addDevice(named: "Mac", key: LinkIdentity().publicKey, for: ada, at: Date())
        access.setHost(mac, ofBot: remote.id)

        try bots.start()
        XCTAssertEqual(connections.store.bots(), [kai.id: kai.displayName])
        XCTAssertTrue(connections.assigned(to: remote.id, for: ada).isEmpty)
        XCTAssertEqual(connections.link(for: ada).first?.botIDs, [])
        XCTAssertThrowsError(try connections.assign([], to: remote.id, for: ada))
        XCTAssertThrowsError(try computers.assign([], to: remote.id, for: ada))
        XCTAssertThrowsError(try browsers.assign([], to: remote.id, for: ada))
        XCTAssertEqual(grants.last, [kai.id: [AppletToolGrant.id]])

        // This Mac as a Hub hides its copies of bots kept on a joined Hub.
        access.setHost(nil, ofBot: remote.id)
        bots.isHidden = { $0 == remote.id }
        XCTAssertThrowsError(try connections.assign([], to: remote.id, for: ada))
        XCTAssertEqual(connections.link(for: ada).first?.botIDs, [])
        bots.isHidden = { _ in false }
        XCTAssertEqual(connections.assigned(to: remote.id, for: ada), [account.id])
        bots.stop()
        XCTAssertEqual(grants.last, [:])
    }
}

extension HubBotsStartTests {
    /// A bot whose harness is still ending is not moved: deleting it says to try again, and it stays.
    func testDeletingABotWhoseHarnessIsStillEndingAsksToTryAgain() async throws {
        let (runtime, _) = try fakeRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-bots-delete-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        try repository.prepare()
        let kai = try repository.createAgent(named: "Kai").agent
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        access.setOwner(ada, ofBot: kai.id)
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        let service = ToolConnectionService(credentials: NoCredentials(), oauth: MCPOAuth(), httpConfiguration: { .ephemeral })
        let connections = HubConnections(root: root, access: access, service: service, tools: tools, assignments: assignments)
        let bots = HubBots(repository: repository, runtime: runtime, access: access, connections: connections,
                           computers: nil, browsers: nil, applets: nil,
                           uploads: root.appendingPathComponent("Uploads", isDirectory: true),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        try bots.start()
        defer { bots.stop() }
        // Its harness, as the kernel sees it: holding the bot's lock.
        let held = try AgentRuntimeLock.acquire(layout: repository.storage(for: kai.id), grace: 0)
        defer { close(held) }
        do {
            try await bots.delete(kai.id, for: ada)
            XCTFail("A bot whose harness still runs was deleted")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("still stopping"), "\(error)")
        }
        XCTAssertEqual(try repository.loadAgents().map(\.id), [kai.id])
    }

    /// The Hub gives the bots it runs a face once they started, and tells their owner's devices and those of the people
    /// they are shared with, without starting any again. A bot its owner's Mac runs gets its face there.
    func testStartingTheBotsGivesThoseTheHubRunsAFaceAndTellsTheirDevices() async throws {
        let (runtime, processes) = try fakeRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-hub-bots-faces-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        try repository.prepare()
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let plan = try access.addPlan(named: "Family")
        access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        let ada = try access.addUser(named: "Ada"), grace = try access.addUser(named: "Grace"), bea = try access.addUser(named: "Bea")
        access.move(ada, to: plan)
        let kai = try repository.createAgent(named: "Kai", harnessIdentifier: "codex", avatarSymbolName: "sparkles").agent
        access.setOwner(ada, ofBot: kai.id)
        _ = try repository.createGuestConversation(with: kai, guest: ConversationGuest(id: grace.id, name: "Grace"))
        let hosted = try repository.createAgent(named: "Eli").agent
        access.setOwner(bea, ofBot: hosted.id)
        access.setHost(access.addDevice(named: "Mac", key: LinkIdentity().publicKey, for: bea, at: Date()), ofBot: hosted.id)
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        let service = ToolConnectionService(credentials: NoCredentials(), oauth: MCPOAuth(), httpConfiguration: { .ephemeral })
        let connections = HubConnections(root: root, access: access, service: service, tools: tools, assignments: assignments)
        let bots = HubBots(repository: repository, runtime: runtime, access: access, connections: connections,
                           computers: nil, browsers: nil, applets: nil,
                           uploads: root.appendingPathComponent("Uploads", isDirectory: true),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        var told: Set<UUID> = []
        bots.onChange = { user, event in if event == .botsChanged { told.insert(user) } }
        bots.chooseFaces = { names, _ in names.map { Data($0.utf8) } }
        let picture = { (id: UUID) in try XCTUnwrap(repository.loadAgents().first { $0.id == id }).avatarImageData }

        try bots.start()
        defer { bots.stop() }
        XCTAssertNil(try picture(kai.id), "Not while the Hub starts")
        await bots.giveFaces()?.value
        XCTAssertEqual(try picture(kai.id), Data("Kai".utf8))
        XCTAssertNil(try picture(hosted.id))
        XCTAssertEqual(told, [ada.id, grace.id])
        XCTAssertLessThanOrEqual(processes().count, 1, "Not started again")
        XCTAssertEqual(processes().map(\.stops).reduce(0, +), 0)
        XCTAssertEqual(processes().map(\.notifications).reduce(0, +), 0)

        // One made without asking for its icon, as in Noodle Terminal, gets a face; one from an editor keeps its symbol.
        var draft = LinkBotDraft(name: "Yuki", provider: "codex", avatarSymbolName: "sparkles")
        let edited = try bots.create(draft, for: ada)
        draft.name = "Nora"
        draft.hubPicksFace = true
        let plain = try bots.create(draft, for: ada)
        await bots.giveFaces()?.value
        XCTAssertNil(try picture(edited.id))
        XCTAssertEqual(try picture(plain.id), Data("Nora".utf8))

        // Taken off on a device, it stays off.
        var without = try XCTUnwrap(bots.bots(for: ada).first { $0.id == kai.id }).draft
        without.removePicture()
        _ = try bots.update(kai.id, with: without, for: ada)
        await bots.giveFaces()?.value
        XCTAssertNil(try picture(kai.id))
    }
}

private struct Unreachable: Error {}

/// A Keychain with no sign-ins, that takes none.
final class NoCredentials: MCPCredentialStorage, @unchecked Sendable {
    func load(_ id: UUID) throws -> MCPCredentials? { nil }
    func save(_ credentials: MCPCredentials, id: UUID) { XCTFail("These tests must never authorize an account") }
    func remove(_ id: UUID) throws {}
}
