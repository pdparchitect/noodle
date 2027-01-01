// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleToolConnections
@testable import NoodleRuntimeSettings

/// Exercise the app controller and real workspace IPC. The service uses an empty
/// credential store, so broker rejection and reconnect paths need no accounts.
@MainActor final class ToolConnectionsControllerTests: XCTestCase {
    private func fixture(credentialFailure: Bool = false, removed: XCTestExpectation? = nil) throws -> ToolConnectionsControllerFixture {
        let f = try ToolConnectionsControllerFixture(credentialFailure: credentialFailure, removed: removed)
        addTeardownBlock { @MainActor in
            f.controller.start(agents: [])
            f.stop()
            try? FileManager.default.removeItem(at: f.root)
        }
        return f
    }

    func testToolCardGrantsOnlyAReadyAccountToTheRequestingBot() async throws {
        let f = try fixture()
        let request = try f.repository.requestTool(agentID: f.a.id, name: "Airtable", reason: "Check orders")
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.id == request.catalogueID })
        let settings = f.controller
        XCTAssertTrue(settings.requestChoices(request).isEmpty)
        var work = try tool.makeConnection(name: "Work")
        let home = try tool.makeConnection(name: "Personal")
        try settings.save(work)
        try settings.save(home)
        try settings.store.signedIn(work, icon: nil)
        let first = try XCTUnwrap(settings.requestChoices(request).first)
        XCTAssertEqual(settings.requestChoices(request).map(\.name), ["Work"])
        try settings.store.signedIn(home, icon: nil)
        XCTAssertEqual(Set(settings.requestChoices(request).map(\.name)), ["Work", "Personal"])
        work.name = "Other"
        try settings.save(work)
        XCTAssertThrowsError(try settings.answer(request, account: first, agent: f.a, repository: f.repository))
        settings.remove(work)
        XCTAssertThrowsError(try settings.answer(request, account: first, agent: f.a, repository: f.repository))
        XCTAssertThrowsError(try settings.answer(request, account: nil, agent: f.b, repository: f.repository))
        XCTAssertEqual(try f.repository.toolRequests(agentID: f.a.id).first?.state, .waiting)
        let choice = try XCTUnwrap(settings.requestChoices(request).first)
        let answer = try settings.answer(request, account: choice, agent: f.a, repository: f.repository)
        XCTAssertEqual(answer.state, .connected)
        XCTAssertEqual(settings.selectedIDs(for: f.a), [home.id])
        XCTAssertTrue(settings.selectedIDs(for: f.b).isEmpty)
        XCTAssertTrue(try f.repository.reconcileToolRequests(agentID: f.a.id).isEmpty, "No second wake")
    }

    func testCancelledCardSignInLeavesTheDecisionOpen() async throws {
        let f = try fixture()
        let request = try f.repository.requestTool(agentID: f.a.id, name: "Airtable", reason: "Check orders")
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.id == request.catalogueID })
        let work = try tool.makeConnection(name: "Work")
        try f.controller.save(work)
        let signIn = Task { @MainActor in try await f.controller.signInForRequest(work) }
        signIn.cancel()
        do { try await signIn.value; XCTFail("Cancelled sign-in succeeded") } catch is CancellationError {}
        XCTAssertTrue(f.controller.selectedIDs(for: f.a).isEmpty)
        XCTAssertEqual(try f.repository.toolRequests(agentID: f.a.id).first?.state, .waiting)
        let result = try f.controller.answer(request, account: nil, agent: f.a, repository: f.repository)
        XCTAssertEqual(result.state, .declined)
        XCTAssertTrue(try f.repository.reconcileToolRequests(agentID: f.a.id).isEmpty)
    }

    func testToolRequestOutlivesCardAndGrantsOnceAfterReturningFromBrowser() async throws {
        let f = try fixture(), signIns = ToolRequestSignIns()
        let request = try f.repository.requestTool(agentID: f.a.id, name: "Airtable", reason: "Check orders")
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.id == request.catalogueID })
        guard case .connection(let configuration) = tool.configuration else { return XCTFail() }
        let id = UUID()
        var browser: CheckedContinuation<Void, Never>?
        // SwiftUI cancels this view task when the row scrolls out or the person changes chats.
        let card = Task {
            signIns.start(request, connection: id) {
                try await f.controller.withRequestAccount(tool, configuration: configuration, id: id) { account in
                    await withCheckedContinuation { browser = $0 }
                    try Task.checkCancellation()
                    try f.controller.store.signedIn(account, icon: nil)
                    _ = try f.controller.answer(request, account: .init(id: account.id, name: account.name),
                                                agent: f.a, repository: f.repository)
                }
            }
            try await Task.sleep(for: .seconds(60))
        }
        try await f.waitUntil { browser != nil }
        card.cancel()
        signIns.checkAnswers(in: [])
        // A second copy of this request sees the same browser, never another sign-in.
        signIns.start(request) { XCTFail("Sign-in restarted") }
        let running = try XCTUnwrap(signIns.running[request.id])
        XCTAssertEqual(running.connection, id)
        browser?.resume()
        await running.task.value
        XCTAssertNil(signIns.running[request.id])
        XCTAssertNil(signIns.problems[request.id])
        XCTAssertEqual(f.controller.selectedIDs(for: f.a), [id])
        XCTAssertTrue(f.controller.selectedIDs(for: f.b).isEmpty)
        XCTAssertEqual(try f.repository.toolRequests(agentID: f.a.id).first?.state, .connected)
    }

    func testFailedCancelledOrAnsweredRequestRemovesOnlyItsOwnDraft() async throws {
        let f = try fixture(), signIns = ToolRequestSignIns()
        let request = try f.repository.requestTool(agentID: f.a.id, name: "Airtable", reason: "Check orders")
        let tool = try XCTUnwrap(ToolCatalog.entries.first { $0.id == request.catalogueID })
        guard case .connection(let configuration) = tool.configuration else { return XCTFail() }
        let existing = try tool.makeConnection(name: tool.name)
        try f.controller.save(existing)
        for id in [existing.id, UUID()] {
            do {
                try await f.controller.withRequestAccount(tool, configuration: configuration, id: id) { draft in
                    XCTAssertNotEqual(draft.id, existing.id)
                    throw ToolConnectionError.message("Could not sign in.")
                }
                XCTFail("Unexpected success")
            } catch {}
            XCTAssertEqual(f.controller.registry.connections, [existing])
        }
        for elsewhere in [false, true] {
            let id = UUID()
            signIns.start(request, connection: id) {
                try await f.controller.withRequestAccount(tool, configuration: configuration, id: id) { _ in
                    try await Task.sleep(for: .seconds(60))
                }
            }
            try await f.waitUntil { f.controller.registry.connections.contains { $0.id == id } }
            let task = try XCTUnwrap(signIns.running[request.id]?.task)
            if elsewhere {
                _ = try f.repository.withdrawToolRequest(agentID: f.a.id, requestID: request.id)
                let messages = try f.repository.loadMessages(conversationID: request.conversationID)
                signIns.checkAnswers(in: messages)
            } else {
                signIns.cancel(request.id)
            }
            await task.value
            XCTAssertEqual(f.controller.registry.connections, [existing])
            XCTAssertTrue(f.controller.selectedIDs(for: f.a).isEmpty)
        }
    }

    func testToolPageReusesSuccessfulListingsForOneMinutePerAccount() async throws {
        let f = try fixture(), adapter = FlakyAdapter(), start = ContinuousClock.now
        await f.service.useAdapters(["flaky": adapter])
        var first = try f.account(), second = try f.account(name: "Second")
        first.adapter = "flaky"
        second.adapter = "flaky"
        try f.controller.save(first)
        try f.controller.save(second)
        await f.controller.readSignIns()
        await f.controller.listTools(first, at: start)
        XCTAssertEqual(f.controller.tools(for: first), .loaded([.init(name: "lookup", summary: "", readOnly: false)]))
        XCTAssertEqual(f.controller.tools(for: second), .loading)
        await f.controller.listTools(second, at: start)
        await f.controller.listTools(first, at: start + .seconds(59))
        XCTAssertEqual(adapter.listings.count, 2, "Returning to a page should reuse its own list")

        adapter.failing = true
        await f.controller.listTools(first, at: start + .seconds(60))
        XCTAssertEqual(adapter.listings.count, 3)
        adapter.failing = false
        await f.controller.listTools(first, at: start + .seconds(61))
        XCTAssertEqual(adapter.listings.count, 4, "A failed refresh must be retried on the next visit")
        first.settings = ["region": "other"]
        try f.controller.save(first)
        XCTAssertEqual(f.controller.tools(for: first), .loading)
        await f.controller.listTools(first, at: start + .seconds(62))
        XCTAssertEqual(adapter.listings.count, 5, "Editing the connection invalidates the listing")
        f.controller.remove(first)
        XCTAssertEqual(f.controller.tools(for: first), .loading)
    }

    func testToolPageSharesOverlappingLoadsWithoutCachingAgentRequests() async throws {
        let f = try fixture(), adapter = FlakyAdapter()
        await f.service.useAdapters(["flaky": adapter])
        var account = try f.account()
        account.adapter = "flaky"
        try f.controller.save(account)
        await f.controller.readSignIns()
        let connection = account
        let first = Task { await f.controller.listTools(connection) }
        await f.controller.listTools(connection)
        await first.value
        XCTAssertEqual(adapter.listings.count, 1)
        let request = MCPBridgeRequest(session: "", connectionID: account.id, action: .tools, tool: nil, arguments: nil)
        _ = try await f.service.perform(request, connection: account)
        XCTAssertEqual(adapter.listings.count, 2, "Only the page reuses listings")
    }

    func testToolPageUsesTheFreshListFromReconnect() async throws {
        let f = try fixture(), adapter = FlakyAdapter()
        await f.service.useAdapters(["flaky": adapter])
        var account = try f.account()
        account.adapter = "flaky"
        try f.controller.save(account)
        await f.controller.readSignIns()
        await f.controller.listTools(account)
        f.controller.connect(account)
        while f.controller.isSigningIn { await Task.yield() }
        XCTAssertEqual(f.controller.status(of: account), .connected)
        XCTAssertEqual(adapter.listings.count, 2, "Reconnect always checks the service")
        XCTAssertEqual(f.controller.tools(for: account), .loaded([.init(name: "lookup", summary: "", readOnly: false)]))
        await f.controller.listTools(account)
        XCTAssertEqual(adapter.listings.count, 2, "The page can reuse the list from that check")
    }

    func testSaveRenameAndReloadKeepAccountIdentityAndAssignments() throws {
        let f = try fixture()
        var account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        account.name = "Renamed account"
        account.instructions = "Use the work account only."
        try f.controller.save(account)
        XCTAssertEqual(f.controller.registry.connections, [account])
        XCTAssertEqual(f.controller.selectedIDs(for: f.a), [account.id])
        XCTAssertTrue(f.controller.selectedIDs(for: f.b).isEmpty)
        let reloaded = ToolConnectionsController(repository: f.repository, service: f.service)
        XCTAssertNil(reloaded.errorMessage)
        XCTAssertEqual(reloaded.registry, f.controller.registry)
        XCTAssertEqual(reloaded.selectedIDs(for: f.a), [account.id])
    }

    func testPresetsCreateIndependentAccountsAndRejectMismatchedSetup() throws {
        let f = try fixture()
        let configuration = ToolConnectionConfiguration(endpoint: URL(string: "https://example.com/mcp")!)
        let tool = ToolDefinition(id: "fixture", name: "Fixture", summary: "Fixture tools",
            defaultInstructions: "Keep accounts separate", iconName: "tools", configuration: .connection(configuration))
        defer { ToolCatalog.use(ToolCatalog.noodle) }
        ToolCatalog.use(ToolCatalog.noodle + [tool])
        let first = try f.controller.addPreset(tool, configuration: configuration)
        let second = try f.controller.addPreset(tool, configuration: configuration)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.name, second.name)
        XCTAssertNotEqual(first.skillName, second.skillName)
        XCTAssertEqual(first.description, tool.summary)
        XCTAssertEqual(first.instructions, tool.defaultInstructions)
        XCTAssertEqual(first.endpoint, second.endpoint)
        XCTAssertTrue(f.controller.registry.assignments.isEmpty)
        XCTAssertTrue(f.controller.connected.isEmpty)
        let saved = try Data(contentsOf: f.registryURL)
        XCTAssertThrowsError(try f.controller.addPreset(tool,
            configuration: .init(endpoint: URL(string: "https://other.example.com/mcp")!)))
        XCTAssertEqual(try Data(contentsOf: f.registryURL), saved)
        XCTAssertEqual(f.controller.registry.connections, [first, second])
    }

    func testEachConnectionSaysWhetherItNeedsThePersonToSignIn() async throws {
        let f = try fixture()
        let browser = try f.account(name: "Browser")
        var token = try f.account(name: "Token")
        token.tokenHeader = "Authorization"
        // One the app's own adapter answers without a secret is always ready.
        var open = try f.account(name: "Open")
        open.adapter = "fixture"
        // So is an MCP server that answers without a sign-in.
        var server = try f.account(name: "Open Server")
        server.open = true
        for connection in [browser, token, open, server] { try f.controller.save(connection) }
        await f.controller.readSignIns()
        XCTAssertEqual(f.controller.status(of: browser), .signInRequired)
        XCTAssertEqual(f.controller.status(of: token), .tokenRequired)
        XCTAssertEqual(f.controller.status(of: open), .connected)
        XCTAssertEqual(f.controller.status(of: server), .connected)
        XCTAssertTrue(f.controller.status(of: browser).needsAttention)
        XCTAssertTrue(f.controller.status(of: token).needsAttention)
        XCTAssertFalse(f.controller.status(of: open).needsAttention)
    }

    /// One that needs no key or sign-in has nothing to sign out of, and only a failure to try again.
    func testAConnectionWithoutASignInOffersOnlyToTryAgainAfterAFailure() async throws {
        let f = try fixture()
        let browser = try f.account(name: "Browser")
        var token = try f.account(name: "Token")
        token.tokenHeader = "Authorization"
        var open = try f.account(name: "Open")
        open.adapter = "fixture"
        var server = try f.account(name: "Open Server")
        server.open = true
        for connection in [browser, token, open, server] { try f.controller.save(connection) }
        await f.controller.readSignIns()
        XCTAssertEqual(f.controller.signInAction(for: browser), .connect("Connect"))
        XCTAssertEqual(f.controller.signInAction(for: token), .edit("Enter Token…"))
        XCTAssertNil(f.controller.signInAction(for: open))
        XCTAssertFalse(f.controller.offersSignOut(open))
        XCTAssertNil(f.controller.signInAction(for: server))
        XCTAssertFalse(f.controller.offersSignOut(server))

        // No adapter answers it here, so its check fails as a service that cannot be reached does.
        f.controller.connect(open)
        while f.controller.isSigningIn { await Task.yield() }
        XCTAssertTrue(f.controller.status(of: open).needsAttention)
        XCTAssertEqual(f.controller.signInAction(for: open), .connect("Try Again"))
        XCTAssertFalse(f.controller.offersSignOut(open))
    }

    func testUnknownAssignmentPreservesSavedAndInMemorySelection() throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        let saved = try Data(contentsOf: f.registryURL)
        XCTAssertThrowsError(try f.controller.assign([account.id, UUID()], to: f.a))
        XCTAssertEqual(try Data(contentsOf: f.registryURL), saved)
        XCTAssertEqual(f.controller.selectedIDs(for: f.a), [account.id])
        XCTAssertTrue(f.controller.selectedIDs(for: f.b).isEmpty)
    }

    func testPresetRetryPreservesEditedAccountAndCannotOverwriteAnotherServer() throws {
        let f = try fixture()
        let configuration = ToolConnectionConfiguration(endpoint: URL(string: "https://example.com/mcp")!)
        let tool = ToolDefinition(id: "fixture", name: "Fixture", summary: "Fixture account", defaultInstructions: "",
            iconName: "tools", configuration: .connection(configuration))
        var account = try f.controller.addPreset(tool, configuration: configuration)
        account.name = "Edited account"
        try f.controller.save(account)
        XCTAssertEqual(try f.controller.addPreset(tool, configuration: configuration, connectionID: account.id), account)
        let before = try Data(contentsOf: f.registryURL)
        let other = ToolConnectionConfiguration(endpoint: URL(string: "https://other.example.com/mcp")!)
        let different = ToolDefinition(id: "different", name: "Different", summary: "", defaultInstructions: "",
            iconName: "tools", configuration: .connection(other))
        XCTAssertThrowsError(try f.controller.addPreset(different, configuration: other, connectionID: account.id))
        XCTAssertEqual(try Data(contentsOf: f.registryURL), before)
        XCTAssertEqual(f.controller.registry.connections, [account])
    }

    func testAssignmentAndRenameUpdateOnlyTheAssignedBotsInstructions() async throws {
        let f = try fixture(), account = try f.account()
        try f.start([f.a, f.b])
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        // A bot's instructions list the skills Noodle generated for it, shortly after the grant.
        try await f.waitUntil { (try? f.instructions(f.a).contains(account.name)) == true }
        XCTAssertFalse(try f.instructions(f.b).contains(account.name))
        var renamed = account
        renamed.name = "Renamed fixture tools"
        try f.controller.save(renamed)
        try await f.waitUntil { (try? f.instructions(f.a).contains(renamed.name)) == true }
        XCTAssertFalse(try f.instructions(f.a).contains(account.name))
        try f.controller.assign([], to: f.a)
        try await f.waitUntil { (try? f.instructions(f.a).contains(renamed.name)) == false }
    }

    func testUnreadableRegistryBlocksAllMutationsWithoutOverwritingIt() throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        let damaged = Data("{ damaged registry with recoverable user data".utf8)
        try damaged.write(to: f.registryURL)
        let controller = ToolConnectionsController(repository: f.repository, service: f.service)
        XCTAssertTrue(controller.errorMessage?.contains("have not been replaced") == true)
        XCTAssertThrowsError(try controller.save(account))
        XCTAssertThrowsError(try controller.validateAssignment([]))
        XCTAssertThrowsError(try controller.assign([], to: f.a))
        controller.remove(account)
        XCTAssertTrue(controller.errorMessage?.contains("Restore the registry") == true)
        XCTAssertEqual(try Data(contentsOf: f.registryURL), damaged)
        XCTAssertTrue(controller.registry.connections.isEmpty)
    }

    func testFailedRegistryWritesDoNotPublishSaveAssignmentOrRemoval() throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        let before = f.controller.registry
        // A directory at the destination forces atomic writes to fail even as root.
        try FileManager.default.removeItem(at: f.registryURL)
        try FileManager.default.createDirectory(at: f.registryURL, withIntermediateDirectories: false)
        var renamed = account
        renamed.name = "Cannot persist this"
        XCTAssertThrowsError(try f.controller.save(renamed))
        XCTAssertEqual(f.controller.registry, before)
        XCTAssertThrowsError(try f.controller.assign([], to: f.a))
        XCTAssertEqual(f.controller.registry, before)
        f.controller.remove(account)
        XCTAssertNotNil(f.controller.errorMessage)
        XCTAssertEqual(f.controller.registry, before)
    }

    func testRemovalRevokesEveryAssignmentAndPersistsBeforeCredentialCleanup() async throws {
        let removed = expectation(description: "Credentials removed")
        let f = try fixture(removed: removed), account = try f.account(), other = try f.account(name: "Other tools")
        try f.controller.save(account)
        try f.controller.save(other)
        try f.controller.assign([account.id, other.id], to: f.a)
        try f.controller.assign([account.id], to: f.b)
        try f.start([f.a, f.b])
        f.controller.remove(account)
        // These assertions run before the asynchronous disconnect can execute.
        XCTAssertEqual(f.controller.registry.connections, [other])
        XCTAssertEqual(f.controller.selectedIDs(for: f.a), [other.id])
        XCTAssertTrue(f.controller.selectedIDs(for: f.b).isEmpty)
        XCTAssertEqual(try ToolConnectionRegistry.load(root: f.root), f.controller.registry)
        try await f.waitUntil { (try? f.instructions(f.a).contains(other.name)) == true && (try? f.instructions(f.a).contains(account.name)) == false }
        await fulfillment(of: [removed], timeout: 2)
        XCTAssertNil(f.controller.errorMessage)
    }

    func testCleanupUsesTheSavedRegistryWhenAnotherHostHasFinishedARemoval() async throws {
        let f = try fixture(), removed = try f.account(), kept = try f.account(name: "Keep")
        try f.controller.save(removed)
        let keychain = RefusingControllerCredentials()
        let service = ToolConnectionService(credentials: keychain, oauth: MCPOAuth(), httpConfiguration: { .ephemeral })
        let store = ToolConnections(root: f.root, service: service)
        // The other host adds a connection, then commits only the first of two scheduled removals.
        try f.controller.save(kept)
        let url = f.root.appendingPathComponent("MCP/removed-sign-ins.json")
        try DeletionJournal<UUID>(url: url).schedule([removed.id, kept.id])
        var disk = try ToolConnectionRegistry.load(root: f.root)
        disk.remove(removed.id)
        try disk.save(root: f.root)
        let checked = expectation(description: "Startup checked sign-ins after draining pending removals")
        store.onActivity = { id, _, _ in if id == removed.id { checked.fulfill() } }
        store.start()
        await fulfillment(of: [checked], timeout: 5)
        XCTAssertEqual(keychain.removed, [removed.id])
        XCTAssertTrue(DeletionJournal<UUID>(url: url).scheduled.isEmpty)
    }

    func testASignInThatFailsToDeleteIsDeletedWhenNoodleNextStarts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-mcp-deletions-\(UUID())").resolvingSymlinksInPath()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        try repository.prepare()
        let keychain = RefusingControllerCredentials()
        let service = ToolConnectionService(credentials: keychain, oauth: MCPOAuth(), httpConfiguration: { .ephemeral })
        let account = try ToolConnection(name: "Fixture tools", endpoint: URL(string: "https://example.com/mcp")!)
        let first = ToolConnectionsController(repository: repository, service: service)
        try first.save(account)
        keychain.refusing = true
        first.remove(account)
        XCTAssertTrue(first.registry.connections.isEmpty, "Access must be revoked before the sign-in is deleted")
        for _ in 0..<200 where first.errorMessage == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(first.errorMessage)
        XCTAssertEqual(keychain.removed, [])

        keychain.refusing = false
        let next = ToolConnectionsController(repository: repository, service: service)
        next.start(agents: [])
        for _ in 0..<200 where keychain.removed.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(keychain.removed, [account.id])
    }

    // The request files, sessions and clean-up now belong to the tool bridge every provider
    // shares. These tests drive it with this controller's real connections behind it.
    func testBridgeSessionsArePrivateStableAndRotatedAfterAnAgentIsRemoved() throws {
        let f = try fixture()
        try f.start([f.a, f.b])
        let first = try f.session(f.a), second = try f.session(f.b)
        XCTAssertFalse(first.token.isEmpty)
        XCTAssertNotEqual(first.token, second.token)
        XCTAssertEqual(first.processID, getpid())
        try f.start([f.a, f.b])
        XCTAssertEqual(try f.session(f.a).token, first.token)
        try f.start([f.b])
        try f.start([f.a, f.b])
        XCTAssertNotEqual(try f.session(f.a).token, first.token)
        XCTAssertEqual(try f.session(f.b).token, second.token)
    }

    func testForgedExpiredAndOversizedRequestsAreRejectedAndConsumed() async throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a, f.b])
        try await f.skill(account, for: f.a)
        let reached = f.reach.count
        let session = try f.session(f.a).token
        let valid = ToolBridgeRequest(session: session, action: .tools, provider: account.skillName)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
        let variants: [(String, Any)] = [
            ("id", UUID().uuidString), ("session", "forged"), ("session", try f.session(f.b).token),
            ("expiresAt", Date().addingTimeInterval(-1).timeIntervalSinceReferenceDate),
            ("expiresAt", Date().addingTimeInterval(600).timeIntervalSinceReferenceDate),
            ("tool", String(repeating: "é", count: 513)),
            ("provider", String(repeating: "x", count: 49)),
            ("currentDirectory", String(repeating: "x", count: 4097)),
            ("action", "unknown-action")
        ]
        for (field, value) in variants {
            var invalid = object
            invalid[field] = value
            let response = try await f.exchange(data: JSONSerialization.data(withJSONObject: invalid), id: valid.id)
            XCTAssertNotNil(response.error, field)
            XCTAssertNil(response.result, field)
            XCTAssertFalse(f.exists(valid.id, extension: "request"))
            XCTAssertFalse(f.exists(valid.id, extension: "running"))
        }
        // A file ID must also agree with the decoded request ID.
        object["session"] = session
        let mismatch = try await f.exchange(data: JSONSerialization.data(withJSONObject: object), id: UUID())
        XCTAssertNotNil(mismatch.error)
        for invalid in [Data("{unfinished JSON".utf8), Data(repeating: 65, count: 4 * 1_048_576)] {
            let response = try await f.exchange(data: invalid, id: UUID())
            XCTAssertNotNil(response.error)
        }
        XCTAssertEqual(f.reach.count, reached, "Invalid requests must not be dispatched to the service")
    }

    func testUnassignedAndUnknownConnectionsCannotReachTheService() async throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.b)
        try f.start([f.a, f.b])
        try await f.skill(account, for: f.b)
        let reached = f.reach.count
        for provider in [account.skillName, "mcp-missing", account.id.uuidString.lowercased()] {
            let request = ToolBridgeRequest(session: try f.session(f.a).token, action: .tools, provider: provider)
            let response = try await f.exchange(request)
            XCTAssertNotNil(response.error, provider)
            XCTAssertNil(response.result)
            XCTAssertFalse(f.exists(request.id, extension: "running"))
        }
        XCTAssertEqual(f.reach.count, reached)
        // The bot it is assigned to reaches the service's sign-in gate.
        let granted = try await f.exchange(ToolBridgeRequest(session: try f.session(f.b).token, action: .tools, provider: account.skillName), agent: f.b)
        XCTAssertEqual(granted.error, ToolConnectionServiceError.signInRequired.localizedDescription)
        XCTAssertEqual(f.reach.count, reached + 1)
    }

    func testAssignedConnectionsReachTheServiceAndCannotReplay() async throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        let request = ToolBridgeRequest(session: try f.session(f.a).token, action: .tools, provider: account.skillName)
        let response = try await f.exchange(request)
        XCTAssertEqual(response.error, ToolConnectionServiceError.signInRequired.localizedDescription)
        try await f.waitUntil { f.controller.errors[account.id] == response.error }
        XCTAssertFalse(f.exists(request.id, extension: "running"))
        let replay = try await f.exchange(request)
        XCTAssertEqual(replay.error, "Invalid or expired tool session.", "An uncertain tool call must never be replayed")
    }

    func testUnexpectedServiceErrorsDoNotExposePrivateDetailsToTheBot() async throws {
        let f = try fixture(credentialFailure: true), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        let response = try await f.exchange(ToolBridgeRequest(session: try f.session(f.a).token, action: .tools, provider: account.skillName))
        // Only the kind of error, never what the service said.
        XCTAssertEqual(response.error, "The tool connection could not complete the request (fixture 1). Try reconnecting it in Tools.")
        try await f.waitUntil { f.controller.errors[account.id] == response.error }
        XCTAssertNil(response.result)
    }

    /// Each connection keeps its own activity: which agent called which tool and how it went, a failure in Noodle's own
    /// words only, never what the service said.
    func testAConnectionsActivityNamesTheAgentTheToolAndOnlyASafeFailure() async throws {
        let f = try fixture()
        var account = try f.account()
        account.adapter = "activity"
        await f.service.useAdapters(["activity": ActivityAdapter()])
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        let session = try f.session(f.a).token
        let answered = try await f.exchange(ToolBridgeRequest(session: session, action: .call, provider: account.skillName,
                                                              tool: "lookup", arguments: Data("{}".utf8)))
        XCTAssertNil(answered.error)
        let refused = try await f.exchange(ToolBridgeRequest(session: session, action: .call, provider: account.skillName,
                                                             tool: "refuse", arguments: Data("{}".utf8)))
        let reason = try XCTUnwrap(refused.error)
        let log = f.controller.activity.log(for: account.id)
        try await f.waitUntil { log.text.contains("refuse") }
        XCTAssertTrue(log.text.contains("MCP A called lookup"), log.text)
        XCTAssertTrue(log.text.contains("MCP A: refuse failed"), log.text)
        XCTAssertTrue(log.text.contains(reason), log.text)
        XCTAssertFalse(log.text.contains(ActivityAdapter.secret), log.text)
        XCTAssertEqual(log.entries.count, 2, "Listing tools before every call is not activity: \(log.text)")
    }

    /// A call or check whose service rate limited some of its requests says how many were retried on its own line, and
    /// one without retries says nothing more, so retries add no lines of their own.
    func testACallOrCheckSaysHowManyRequestsItRetried() async throws {
        let f = try fixture(), adapter = RetryingAdapter()
        var account = try f.account()
        account.adapter = "retrying"
        f.controller.serve(["retrying": adapter])
        await f.service.useAdapters(["retrying": adapter])
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        await f.controller.readSignIns()
        let session = try f.session(f.a).token
        _ = try await f.exchange(ToolBridgeRequest(session: session, action: .call, provider: account.skillName,
                                                   tool: "lookup", arguments: Data("{}".utf8)))
        let log = f.controller.activity.log(for: account.id)
        try await f.waitUntil { log.text.contains("called lookup") }
        XCTAssertTrue(log.text.contains("s, 2 requests retried)"), log.text)
        let now = Date()
        await f.controller.checkWatched(at: now) { _, _ in }
        await f.controller.checkWatched(at: now.addingTimeInterval(300)) { _, _ in }
        XCTAssertTrue(log.text.contains("Checked for alerts: nothing new (2 requests retried)"), log.text)
        adapter.retrying = false
        await f.controller.checkWatched(at: now.addingTimeInterval(600)) { _, _ in }
        XCTAssertTrue(log.entries.contains { $0.title == "Checked for alerts: nothing new" }, log.text)
    }

    /// The bots a connection is assigned to are told once it is signed in again after failing, so one waiting on it can
    /// retry and carry on; a bot without it is left alone, and signing in while it works tells no one.
    func testSigningInAfterAFailureWakesTheBotsItIsAssignedTo() async throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a, f.b])
        var woken: [(UUID, String)] = []
        f.controller.store.watch { woken.append(($0, $1)) }
        addTeardownBlock { @MainActor in f.controller.stopWatching() }
        let failed = try await f.exchange(ToolBridgeRequest(session: try f.session(f.a).token, action: .tools, provider: account.skillName))
        try await f.waitUntil { f.controller.errors[account.id] == failed.error }
        try f.controller.store.signedIn(account, icon: nil)
        try await f.waitUntil { !woken.isEmpty }
        XCTAssertEqual(woken.map(\.0), [f.a.id])
        XCTAssertTrue(woken.first?.1.contains(account.name) == true, "\(woken)")
        XCTAssertTrue(woken.first?.1.contains(".agents/skills/\(account.skillName)/SKILL.md") == true, "\(woken)")
        XCTAssertTrue(f.controller.activity.log(for: account.id).text.contains("Told MCP A it is working"),
                      f.controller.activity.log(for: account.id).text)
        try f.controller.store.signedIn(account, icon: nil)
        XCTAssertEqual(woken.count, 1, "Signing in while it works tells no one")
    }

    /// A tool that failed and comes back by itself is noticed by the next round of checks, which clears its failure and
    /// wakes the bots it is assigned to once; a check that still fails changes nothing.
    func testAFailedToolThatAnswersAgainIsNoticedAndItsBotsWoken() async throws {
        let f = try fixture(), flaky = FlakyAdapter()
        var account = try f.account()
        account.adapter = "flaky"
        await f.service.useAdapters(["flaky": flaky])
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a, f.b])
        await f.controller.readSignIns()
        flaky.failing = true
        let failed = try await f.exchange(ToolBridgeRequest(session: try f.session(f.a).token, action: .call, provider: account.skillName,
                                                            tool: "lookup", arguments: Data("{}".utf8)))
        try await f.waitUntil { f.controller.errors[account.id] != nil && f.controller.errors[account.id] == failed.error }
        let log = f.controller.activity.log(for: account.id)
        let lines = log.entries.count
        var woken: [(UUID, String)] = []
        await f.controller.store.checkFailed { woken.append(($0, $1)) }
        XCTAssertTrue(woken.isEmpty)
        XCTAssertNotNil(f.controller.errors[account.id])
        XCTAssertEqual(log.entries.count, lines, "A check that still fails adds nothing: \(log.text)")
        flaky.failing = false
        await f.controller.store.checkFailed { woken.append(($0, $1)) }
        XCTAssertEqual(woken.map(\.0), [f.a.id])
        XCTAssertTrue(woken.first?.1.contains("working again") == true, "\(woken)")
        XCTAssertNil(f.controller.errors[account.id])
        XCTAssertTrue(log.text.contains("Working again"), log.text)
        XCTAssertTrue(log.text.contains("Told MCP A it is working"), log.text)
        await f.controller.store.checkFailed { woken.append(($0, $1)) }
        XCTAssertEqual(woken.count, 1, "A recovery is told once")
    }

    /// A tool that never listed its tools has them in its bots' skills by the time they are told it works again, so they
    /// find them listed and hear of both at once.
    func testAToolThatWorksAgainHasItsSkillRewrittenBeforeItsBotsAreTold() async throws {
        let f = try fixture(), flaky = FlakyAdapter()
        var account = try f.account()
        account.adapter = "flaky"
        flaky.failing = true
        await f.service.useAdapters(["flaky": flaky])
        f.controller.refreshSkills = { [tools = f.tools] in await tools.synchronizeSkills().value }
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        await f.controller.readSignIns()
        let skill = f.repository.directory(for: f.a).appendingPathComponent(".agents/skills/\(account.skillName)/SKILL.md")
        try await f.waitUntil { f.controller.errors[account.id] != nil && FileManager.default.fileExists(atPath: skill.path) }
        XCTAssertFalse(try String(contentsOf: skill, encoding: .utf8).contains("### lookup"))
        flaky.failing = false
        var listed: [Bool] = []
        await f.controller.store.checkFailed { _, _ in
            listed.append(((try? String(contentsOf: skill, encoding: .utf8)) ?? "").contains("### lookup"))
        }
        XCTAssertEqual(listed, [true], "Told once, with its tools already in the skill")
    }

    /// A bot whose own call works after the tool failed shows it came back: the other bots it is assigned to are told,
    /// the bot that made the call already knows.
    func testACallThatWorksAfterAFailureTellsTheOtherBots() async throws {
        let f = try fixture(), flaky = FlakyAdapter()
        var account = try f.account()
        account.adapter = "flaky"
        await f.service.useAdapters(["flaky": flaky])
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.controller.assign([account.id], to: f.b)
        try f.start([f.a, f.b])
        var woken: [(UUID, String)] = []
        f.controller.store.watch { woken.append(($0, $1)) }
        addTeardownBlock { @MainActor in f.controller.stopWatching() }
        let session = try f.session(f.a).token
        flaky.failing = true
        let failed = try await f.exchange(ToolBridgeRequest(session: session, action: .call, provider: account.skillName,
                                                            tool: "lookup", arguments: Data("{}".utf8)))
        try await f.waitUntil { f.controller.errors[account.id] != nil && f.controller.errors[account.id] == failed.error }
        flaky.failing = false
        let answered = try await f.exchange(ToolBridgeRequest(session: session, action: .call, provider: account.skillName,
                                                              tool: "lookup", arguments: Data("{}".utf8)))
        XCTAssertNil(answered.error)
        try await f.waitUntil { f.controller.errors[account.id] == nil && !woken.isEmpty }
        XCTAssertEqual(woken.map(\.0), [f.b.id])
    }

    /// A connection found without a sign-in when the app starts says so in its activity, once, so the sidebar's mark
    /// on it never opens an empty log.
    func testAConnectionWithoutASignInSaysSoInItsActivityOnce() async throws {
        let f = try fixture()
        let account = try f.account()
        try f.controller.save(account)
        try f.start([f.a])
        let log = f.controller.activity.log(for: account.id)
        try await f.waitUntil { log.text.contains("Sign-in required") }
        await f.controller.readSignIns()
        XCTAssertEqual(log.entries.count, 1, "Read again, nothing has changed: \(log.text)")
    }

    /// A connection that could not be offered to agents at all says why in its activity, as every failure does.
    func testAConnectionThatCannotBeOfferedToAgentsSaysSoInItsActivity() async throws {
        let f = try fixture()
        let account = try f.account()
        // Something else already goes by the name its tools would be offered under.
        try f.registry.register(TakenName(manifest: .init(id: account.skillName, title: "Taken", summary: "")))
        try f.controller.save(account)
        let reason = try XCTUnwrap(f.controller.errors[account.id])
        let log = f.controller.activity.log(for: account.id)
        XCTAssertTrue(log.text.contains("Could not offer it to agents"), log.text)
        XCTAssertTrue(log.text.contains(reason), log.text)
    }

    /// Any app watches a connection whose adapter has a feed, with nothing set up: the first check marks where watching
    /// starts, a later one wakes the bots it is assigned to for what is new, each check is in the connection's activity,
    /// and its skill says what the wake means. A lookup without a feed is never checked.
    func testAConnectionWhoseAdapterHasAFeedWakesItsBotsAndLogsEachCheck() async throws {
        let f = try fixture(), feed = FeedAdapter()
        var account = try f.account(), lookup = try f.account(name: "Lookup")
        account.adapter = "feed"
        lookup.adapter = "activity"
        f.controller.serve(["feed": feed, "activity": ActivityAdapter()])
        await f.service.useAdapters(["feed": feed, "activity": ActivityAdapter()])
        try f.controller.save(account)
        try f.controller.save(lookup)
        try f.controller.assign([account.id, lookup.id], to: f.a)
        try f.start([f.a])
        await f.controller.readSignIns()
        let now = Date()
        var woken: [(UUID, String)] = []
        await f.controller.checkWatched(at: now) { woken.append(($0, $1)) }
        XCTAssertTrue(woken.isEmpty, "The first check only marks where watching starts")
        feed.found = [ServiceAlert(id: "a1", time: now.addingTimeInterval(60))]
        await f.controller.checkWatched(at: now.addingTimeInterval(300)) { woken.append(($0, $1)) }
        XCTAssertEqual(woken.map(\.0), [f.a.id])
        XCTAssertTrue(woken.first?.1.contains(#"<tool-alerts account="Fixture tools""#) == true, "\(woken)")
        XCTAssertTrue(woken.first?.1.contains(#"tool="read-alerts" new="1""#) == true, "\(woken)")
        let log = f.controller.activity.log(for: account.id).text
        XCTAssertTrue(log.contains("Found 1 new alert; woke MCP A"), log)
        XCTAssertEqual(feed.checks, 1)
        XCTAssertTrue(f.controller.activity.log(for: lookup.id).entries.isEmpty, "A lookup is never checked")
        let skill = f.repository.directory(for: f.a).appendingPathComponent(".agents/skills/\(account.skillName)/SKILL.md")
        try await f.waitUntil { ((try? String(contentsOf: skill, encoding: .utf8)) ?? "").contains("<tool-alerts") }
    }

    /// Watching that begins as the app starts checks its connections in its first round, once the app knows which are
    /// signed in, rather than finding none ready and waiting a round; an account first watched says it is from now on.
    func testTheFirstRoundAtLaunchChecksTheConnectionsOnceTheAppKnowsTheyAreReady() async throws {
        let f = try fixture(), feed = FeedAdapter()
        var account = try f.account()
        account.adapter = "feed"
        f.controller.serve(["feed": feed])
        await f.service.useAdapters(["feed": feed])
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        f.controller.store.watch { _, _ in }
        addTeardownBlock { @MainActor in f.controller.stopWatching() }
        let log = f.controller.activity.log(for: account.id)
        try await f.waitUntil { log.text.contains("Watching for alerts from now on") }
    }

    /// A watched connection no bot is assigned to is never checked, and says so in its activity once, until one is.
    func testAWatchedConnectionNoBotIsAssignedToSaysOnceThatItIsNotChecked() async throws {
        let f = try fixture(), feed = FeedAdapter()
        var account = try f.account()
        account.adapter = "feed"
        f.controller.serve(["feed": feed])
        await f.service.useAdapters(["feed": feed])
        try f.controller.save(account)
        try f.start([f.a])
        await f.controller.readSignIns()
        let now = Date(), log = f.controller.activity.log(for: account.id)
        await f.controller.checkWatched(at: now) { _, _ in }
        await f.controller.checkWatched(at: now.addingTimeInterval(300)) { _, _ in }
        XCTAssertEqual(log.entries.count, 1, log.text)
        XCTAssertTrue(log.text.contains("Not checked for alerts until it is assigned"), log.text)
        try f.controller.assign([account.id], to: f.a)
        await f.controller.checkWatched(at: now.addingTimeInterval(600)) { _, _ in }
        XCTAssertTrue(log.text.contains("Watching for alerts from now on"), log.text)
        XCTAssertEqual(feed.checks, 0)
    }

    /// What a tool's page shows of its watch since the app started: whether it is watched, how many checks, the last
    /// one and what it found, when the next is due, and each wake with whom it woke. A lookup is not watched.
    func testAWatchedConnectionKeepsWhatItsChecksFoundSinceTheAppStarted() async throws {
        let f = try fixture(), feed = FeedAdapter()
        var account = try f.account(), lookup = try f.account(name: "Lookup")
        account.adapter = "feed"
        lookup.adapter = "activity"
        f.controller.serve(["feed": feed, "activity": ActivityAdapter()])
        await f.service.useAdapters(["feed": feed, "activity": ActivityAdapter()])
        try f.controller.save(account)
        try f.controller.save(lookup)
        try f.controller.assign([account.id, lookup.id], to: f.a)
        try f.start([f.a])
        await f.controller.readSignIns()
        XCTAssertTrue(f.controller.store.watches(account))
        XCTAssertFalse(f.controller.store.watches(lookup))
        XCTAssertNil(f.controller.store.watchStatus[account.id])
        let now = Date()
        await f.controller.checkWatched(at: now) { _, _ in }
        feed.found = [ServiceAlert(id: "a1", time: now.addingTimeInterval(60))]
        await f.controller.checkWatched(at: now.addingTimeInterval(300)) { _, _ in }
        let status = try XCTUnwrap(f.controller.store.watchStatus[account.id])
        XCTAssertEqual(status.checks, 2)
        XCTAssertEqual(status.lastChecked, now.addingTimeInterval(300))
        XCTAssertEqual(status.last, .found("1 new alert"))
        XCTAssertEqual(status.nextCheck, now.addingTimeInterval(600))
        XCTAssertEqual(status.wakes.map(\.found), ["1 new alert"])
        XCTAssertEqual(status.wakes.first?.woke.map(\.id), [f.a.id])
        XCTAssertEqual(status.wakes.first?.woke.map(\.name), ["MCP A"])
        XCTAssertNil(f.controller.store.watchStatus[lookup.id])
    }

    /// A tool's page assigns it to a bot and takes it away, leaving the bot's other tools as they were.
    func testAToolsPageAssignsItToABotAndTakesItAwayAlone() throws {
        let f = try fixture()
        let account = try f.account(), other = try f.account(name: "Other")
        try f.controller.save(account)
        try f.controller.save(other)
        try f.controller.assign([other.id], to: f.a)
        try f.start([f.a, f.b])
        XCTAssertEqual(Set(f.controller.agents.map(\.id)), [f.a.id, f.b.id])
        XCTAssertTrue(f.controller.holders(of: account).isEmpty)
        try f.controller.setAssigned(true, account, to: f.a)
        XCTAssertEqual(f.controller.holders(of: account).map(\.id), [f.a.id])
        XCTAssertEqual(f.controller.selectedIDs(for: f.a), [account.id, other.id])
        try f.controller.setAssigned(false, account, to: f.a)
        XCTAssertTrue(f.controller.holders(of: account).isEmpty)
        XCTAssertEqual(f.controller.selectedIDs(for: f.a), [other.id])
    }

    func testRevokedAssignmentAndOldSessionAreRejectedOnLaterScans() async throws {
        let f = try fixture(), account = try f.account()
        try f.controller.save(account)
        try f.controller.assign([account.id], to: f.a)
        try f.start([f.a])
        let oldToken = try f.session(f.a).token
        try await f.skill(account, for: f.a)
        try f.controller.assign([], to: f.a)
        try await f.skill(account, for: f.a, exists: false)
        let reached = f.reach.count
        let response = try await f.exchange(ToolBridgeRequest(session: oldToken, action: .tools, provider: account.skillName))
        XCTAssertTrue(response.error?.contains("not assigned") == true, response.error ?? "no error")
        try f.start([])
        try f.start([f.a])
        XCTAssertEqual(f.reach.count, reached)
        try f.controller.assign([account.id], to: f.a)
        try await f.skill(account, for: f.a)
        let listed = f.reach.count
        let staleResponse = try await f.exchange(ToolBridgeRequest(session: oldToken, action: .tools, provider: account.skillName))
        XCTAssertEqual(staleResponse.error, "Invalid or expired tool session.")
        XCTAssertEqual(f.reach.count, listed)
    }

    func testScanCleansOnlyExpiredResponseAndRunningFilesWithRequestIDs() async throws {
        let f = try fixture()
        try f.start([f.a])
        let folder = f.folder(f.a), staleID = UUID().uuidString.lowercased(), recentID = UUID().uuidString.lowercased()
        for name in ["\(staleID).response", "\(staleID).running", "user-notes.response", "user-notes.running"] {
            let url = folder.appendingPathComponent(name)
            try Data("keep unless stale IPC".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: url.path)
        }
        let recent = folder.appendingPathComponent("\(recentID).response")
        try Data("recent response".utf8).write(to: recent)
        // A response to this request proves the scan has run; wait for all stale files too.
        _ = try await f.exchange(data: Data("invalid".utf8), id: UUID())
        try await f.waitUntil {
            !FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(staleID).response").path) &&
            !FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(staleID).running").path)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("user-notes.response").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("user-notes.running").path))
    }
}

@MainActor final class ToolConnectionsControllerFixture {
    let root: URL
    let repository: WorkspaceRepository
    let a: AgentRecord
    let b: AgentRecord
    let service: ToolConnectionService
    let controller: ToolConnectionsController
    /// The same pieces the app wires together around this controller.
    let tools: ToolBridgeBroker
    let registry: ToolProviderRegistry
    let reach = ToolConnectionServiceReach()
    var registryURL: URL { root.appendingPathComponent("MCP/connections.json") }

    init(credentialFailure: Bool, removed: XCTestExpectation?) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-mcp-controller-\(UUID())").resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root, handlesToolRequests: true)
        try repository.prepare()
        a = try repository.createAgent(named: "MCP A").agent
        b = try repository.createAgent(named: "MCP B").agent
        service = ToolConnectionService(credentials: EmptyControllerCredentials(fails: credentialFailure, removed: removed, reach: reach), oauth: MCPOAuth(),
            httpConfiguration: { XCTFail("An empty credential store must never start transport"); return .ephemeral })
        controller = ToolConnectionsController(repository: repository, service: service)
        let assignments = ToolAssignmentStore(), registry = ToolProviderRegistry()
        let broker = ToolBridgeBroker(registry: registry) { assignments.assignments(for: $0) }
        tools = broker
        self.registry = registry
        controller.toolRegistry = registry
        controller.onAssignmentsChange = { assignments.replace(ConnectionToolProvider.grantKind, with: $0); broker.synchronizeSkills() }
        let repository = repository, agents = [a, b]
        broker.onSkillsChanged = { id, _ in
            Task { @MainActor in if let agent = agents.first(where: { $0.id == id }) { try? repository.synchronizeAgentWorkspace(agent) } }
        }
    }
    /// What the app does whenever its bots change.
    func start(_ agents: [AgentRecord]) throws {
        controller.start(agents: agents)
        try tools.start(agents: agents.map { ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0)) })
    }
    func stop() { tools.stop() }
    /// Noodle lists a connection's tools to write its skill, which reaches the service once. Waiting for
    /// the skill leaves only the requests under test to move `reach`.
    func skill(_ account: ToolConnection, for agent: AgentRecord, exists: Bool = true) async throws {
        let file = repository.directory(for: agent).appendingPathComponent(".agents/skills/\(account.skillName)/SKILL.md")
        try await waitUntil { FileManager.default.fileExists(atPath: file.path) == exists }
    }

    func account(name: String = "Fixture tools") throws -> ToolConnection {
        try ToolConnection(name: name, endpoint: URL(string: "https://example.com/mcp")!)
    }
    func folder(_ agent: AgentRecord) -> URL { repository.directory(for: agent).appendingPathComponent(ToolBroker.path) }
    func session(_ agent: AgentRecord) throws -> MCPBridgeSession {
        try JSONDecoder().decode(MCPBridgeSession.self, from: Data(contentsOf: folder(agent).appendingPathComponent("session.json")))
    }
    func instructions(_ agent: AgentRecord) throws -> String {
        try String(contentsOf: repository.directory(for: agent).appendingPathComponent("AGENTS.md"), encoding: .utf8)
    }
    func file(_ id: UUID, extension suffix: String, agent: AgentRecord? = nil) -> URL {
        folder(agent ?? a).appendingPathComponent(id.uuidString.lowercased() + "." + suffix)
    }
    func exists(_ id: UUID, extension suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: file(id, extension: suffix).path)
    }
    func exchange(_ request: ToolBridgeRequest, agent: AgentRecord? = nil) async throws -> ToolBridgeResponse {
        try await exchange(data: JSONEncoder().encode(request), id: request.id, agent: agent)
    }
    /// Written the way the real client writes it, so only what is under test can refuse it.
    func exchange(data: Data, id: UUID, agent: AgentRecord? = nil) async throws -> ToolBridgeResponse {
        let owner = agent ?? a, response = file(id, extension: "response", agent: owner)
        if FileManager.default.fileExists(atPath: response.path) { try FileManager.default.removeItem(at: response) }
        try WorkspaceMailbox(workspace: repository.directory(for: owner), path: ToolBroker.path)
            .writeData(data, named: id.uuidString.lowercased() + ".request")
        try await waitUntil {
            FileManager.default.fileExists(atPath: response.path) &&
                !FileManager.default.fileExists(atPath: self.file(id, extension: "running", agent: owner).path)
        }
        return try JSONDecoder().decode(ToolBridgeResponse.self, from: Data(contentsOf: response))
    }
    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("MCP bridge did not finish before the test deadline")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Every request the service accepts starts by loading the connection's credentials.
final class ToolConnectionServiceReach: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

private struct EmptyControllerCredentials: MCPCredentialStorage {
    let fails: Bool
    let removed: XCTestExpectation?
    let reach: ToolConnectionServiceReach
    func load(_ id: UUID) throws -> MCPCredentials? {
        reach.increment()
        if fails { throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "private-token=secret-fixture"]) }
        return nil
    }
    func save(_ credentials: MCPCredentials, id: UUID) { XCTFail("These tests must never authorize an account") }
    func remove(_ id: UUID) { removed?.fulfill() }
}

/// A Keychain that refuses deletions until told otherwise, and records the ones it made.
private final class RefusingControllerCredentials: MCPCredentialStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var refusal = false, deleted: [UUID] = []
    var refusing: Bool { get { lock.withLock { refusal } } set { lock.withLock { refusal = newValue } } }
    var removed: [UUID] { lock.withLock { deleted } }
    func load(_ id: UUID) throws -> MCPCredentials? { nil }
    func save(_ credentials: MCPCredentials, id: UUID) { XCTFail("These tests must never authorize an account") }
    func remove(_ id: UUID) throws {
        try lock.withLock {
            if refusal { throw ToolConnectionServiceError.keychain(-25308) }
            deleted.append(id)
        }
    }
}

/// An app's adapter that answers `lookup` and refuses anything else with words of its own, which may be private.
private struct ActivityAdapter: ToolConnectionAdapter {
    static let secret = "Account 4411 has no access to tenant contoso"
    func tools(for connection: ToolConnection) async throws -> Data {
        Data(#"{"tools":[{"name":"lookup","inputSchema":{"type":"object"}},{"name":"refuse","inputSchema":{"type":"object"}}]}"#.utf8)
    }
    func call(_ tool: String, arguments: Data, connection: ToolConnection, access: ToolConnectionAccess) async throws -> Data {
        guard tool == "lookup" else { throw NSError(domain: "service", code: 403, userInfo: [NSLocalizedDescriptionKey: Self.secret]) }
        return Data(#"{"content":[{"type":"text","text":"clean"}],"isError":false}"#.utf8)
    }
}

/// An app's adapter with a feed whose service rate limits two of the requests of each call and check while the test
/// says so.
private final class RetryingAdapter: ToolConnectionAdapter, @unchecked Sendable {
    private let lock = NSLock()
    private var limited = true
    var retrying: Bool { get { lock.withLock { limited } } set { lock.withLock { limited = newValue } } }
    var watchedTool: String? { "read-alerts" }
    func tools(for connection: ToolConnection) async throws -> Data {
        Data(#"{"tools":[{"name":"lookup","inputSchema":{"type":"object"}},{"name":"read-alerts","inputSchema":{"type":"object"}}]}"#.utf8)
    }
    private func retry() { if retrying { Retries.counting?.add(); Retries.counting?.add() } }
    func call(_ tool: String, arguments: Data, connection: ToolConnection, access: ToolConnectionAccess) async throws -> Data {
        retry()
        return Data(#"{"content":[{"type":"text","text":"clean"}],"isError":false}"#.utf8)
    }
    func alerts(since: Date, connection: ToolConnection, access: ToolConnectionAccess) async throws -> [ServiceAlert] {
        retry()
        return []
    }
}

/// An app's adapter whose service fails while the test says so, and answers otherwise.
private final class FlakyAdapter: ToolConnectionAdapter, @unchecked Sendable {
    let listings = ToolConnectionServiceReach()
    private let lock = NSLock()
    private var down = false
    var failing: Bool { get { lock.withLock { down } } set { lock.withLock { down = newValue } } }
    func tools(for connection: ToolConnection) async throws -> Data {
        listings.increment()
        if failing { throw URLError(.cannotConnectToHost) }
        return Data(#"{"tools":[{"name":"lookup","inputSchema":{"type":"object"}}]}"#.utf8)
    }
    func call(_ tool: String, arguments: Data, connection: ToolConnection, access: ToolConnectionAccess) async throws -> Data {
        if failing { throw URLError(.cannotConnectToHost) }
        return Data(#"{"content":[{"type":"text","text":"clean"}],"isError":false}"#.utf8)
    }
}

/// An app's adapter whose service has a feed: it answers with what the test puts there, and counts the checks.
final class FeedAdapter: ToolConnectionAdapter, @unchecked Sendable {
    private let lock = NSLock()
    private var alerts: [ServiceAlert] = [], count = 0
    var found: [ServiceAlert] { get { lock.withLock { alerts } } set { lock.withLock { alerts = newValue } } }
    var checks: Int { lock.withLock { count } }
    var watchedTool: String? { "read-alerts" }
    func tools(for connection: ToolConnection) async throws -> Data {
        Data(#"{"tools":[{"name":"read-alerts","inputSchema":{"type":"object"}}]}"#.utf8)
    }
    func call(_ tool: String, arguments: Data, connection: ToolConnection, access: ToolConnectionAccess) async throws -> Data {
        Data(#"{"content":[],"isError":false}"#.utf8)
    }
    func alerts(since: Date, connection: ToolConnection, access: ToolConnectionAccess) async throws -> [ServiceAlert] {
        lock.withLock { count += 1; return alerts }
    }
}

/// A provider that only holds a name.
private struct TakenName: ToolProvider {
    let kind = ToolProviderKind.builtIn
    let manifest: ToolProviderManifest
    func tools(context: ToolCallContext) async throws -> Data { Data(#"{"tools":[]}"#.utf8) }
    func call(_ tool: String, arguments: Data, files: [ToolFile], context: ToolCallContext) async throws -> Data { Data() }
}
