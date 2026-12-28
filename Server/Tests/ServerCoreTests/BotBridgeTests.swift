// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

/// A bot's messenger and tools reach noodled's brokers through files in its workspace, and tell whether noodled is
/// still there. Noodle's own tests of this run on Linux and macOS only; these also run on Windows.
final class BotBridgeTests: XCTestCase {
    private var root: URL!
    private var repository: WorkspaceRepository!
    private var bot: AgentRecord!
    private var messenger: MessengerBroker!
    private var tools: ToolBridgeBroker!
    private var workspace: URL { repository.directory(for: bot) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID())").resolvingSymlinksInPath()
        repository = WorkspaceRepository(rootURL: root)
        bot = try repository.createAgent(named: "Alfred").agent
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

    /// Rewrites each bridge's session as if noodled's process were one nobody has, among `namespace`'s.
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

    func testTheServerAnswersABotWhoseSandboxHasProcessIDsOfItsOwn() throws {
        try sessions(namespace: "pid:[noodled's]")
        XCTAssertEqual(try MessengerBridgeClient.request(.listConversations, workspace: workspace).exitCode, 0)
        XCTAssertNoThrow(try toolRequest())
    }

    func testABotThatCanSeeTheServersProcessIsToldAtOnceThatItStopped() throws {
        try sessions(namespace: MCPBridgeSession.currentProcessNamespace())
        XCTAssertThrowsError(try MessengerBridgeClient.request(.listConversations, workspace: workspace)) { error in
            XCTAssertTrue(error.localizedDescription.contains("stopped during the Messenger request"), error.localizedDescription)
        }
        XCTAssertThrowsError(try toolRequest()) { error in
            XCTAssertTrue(error.localizedDescription.contains("stopped during the tool call"), error.localizedDescription)
        }
    }
}
