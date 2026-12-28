// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import SwiftUI
import XCTest
@testable import Noodle
@testable import NoodleRuntimeSettings

/// The bot, computer, browser and connection pickers find by name or by the description each row shows, every word
/// in any order.
@MainActor final class PickerSearchTests: XCTestCase {
    func testEachPickerFindsByDescriptionToo() throws {
        var badger = AgentRecord(displayName: "Calm Badger", harnessIdentifier: "codex")
        badger.publicDescription = "GitHub Security Architect"
        let lucky = AgentRecord(displayName: "Lucky Starling", harnessIdentifier: "codex")
        let bots = GroupMemberChooser(agents: [badger, lucky], selectedIDs: .constant([]), search: .constant("security github"),
                                      picture: { _ in AnyView(EmptyView()) })
        XCTAssertEqual(bots.available.map(\.id), [badger.id])

        let lab = CompanionAssignmentItem(id: UUID(), name: "Lab", state: "Ready", symbol: "desktopcomputer", colour: 0,
                                          detail: "Malware detonation")
        let other = CompanionAssignmentItem(id: UUID(), name: "Office", state: "Ready", symbol: "desktopcomputer", colour: 0)
        let computers = CompanionAssignmentChooser(title: "Computers", items: [lab, other], selectedIDs: .constant([]),
                                                   search: .constant("malware"), createPrompt: EmptyView(), openLibraryButton: EmptyView())
        XCTAssertEqual(computers.available.map(\.id), [lab.id])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let controller = ToolConnectionsController(repository: repository)
        let tickets = try ToolConnection(name: "Tracker", endpoint: URL(string: "https://tracker.example/mcp")!, description: "Issue tickets")
        try controller.save(tickets)
        try controller.save(try ToolConnection(name: "Docs", endpoint: URL(string: "https://docs.example/mcp")!))
        let connections = ToolConnectionChooser(controller: controller, selectedIDs: .constant([]), search: .constant("tickets"),
                                                extras: { _ in EmptyView?.none }, onNewTool: {})
        XCTAssertEqual(connections.available.map(\.id), [tickets.id])
    }
}
