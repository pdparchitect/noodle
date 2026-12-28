// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

/// Whether the app behind a bot's messenger and tools is still there, as the bot tells it. On Linux, bubblewrap
/// gives each bot process IDs of its own, where the app's process is not there to see.
final class BridgeBrokerTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!
    private var bot: AgentRecord!
    private var messenger: MessengerBroker!
    private var tools: ToolBridgeBroker!
    private var workspace: URL { repository.directory(for: bot) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root)
        bot = try repository.createAgent(named: "Ada").agent
        messenger = MessengerBroker(repository: repository)
        try messenger.start(agents: [bot])
        tools = ToolBridgeBroker(registry: ToolProviderRegistry()) { _ in .none }
        try tools.start(agents: [ToolBridgeAgent(id: bot.id, workspace: workspace)])
    }

    override func tearDownWithError() throws {
        messenger?.stop()
        tools?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Rewrites each bridge's session as if the app's process were one nobody has, among `namespace`'s.
    private func sessions(namespace: String?) throws {
        for path in [MessengerBridgeClient.path, ToolBroker.path] {
            let mailbox = try WorkspaceMailbox(workspace: workspace, path: path)
            let session = try JSONDecoder().decode(MCPBridgeSession.self, from: mailbox.read("session.json", limit: 4096))
            try mailbox.write(MCPBridgeSession(token: session.token, processID: .max, processNamespace: namespace), named: "session.json")
        }
    }

    private func toolRequest() throws -> Data {
        try ToolBridgeClient.request(.providers, workspace: workspace, currentDirectory: workspace)
    }

    func testTheAppAnswersABotWhoseSandboxHasProcessIDsOfItsOwn() throws {
        try sessions(namespace: "pid:[the app's]")
        XCTAssertEqual(try MessengerBridgeClient.request(.listConversations, workspace: workspace).exitCode, 0)
        XCTAssertNoThrow(try toolRequest())
    }

    /// Where the bot sees the app's process, it is told at once that the app is gone, rather than waiting minutes,
    /// or for a tool an hour, for an answer that cannot come.
    func testABotThatCanSeeTheAppsProcessIsToldAtOnceThatItStopped() throws {
        try sessions(namespace: MCPBridgeSession.currentProcessNamespace())
        XCTAssertThrowsError(try MessengerBridgeClient.request(.listConversations, workspace: workspace)) { error in
            XCTAssertTrue(error.localizedDescription.contains("stopped during the Messenger request"), error.localizedDescription)
        }
        XCTAssertThrowsError(try toolRequest()) { error in
            XCTAssertTrue(error.localizedDescription.contains("stopped during the tool call"), error.localizedDescription)
        }
    }
}
