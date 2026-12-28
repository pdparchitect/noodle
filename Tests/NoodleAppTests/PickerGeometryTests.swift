// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
@testable import Noodle
@testable import NoodleRuntimeSettings

@MainActor final class PickerGeometryTests: HiddenViewTests {
    /// SwiftUI's rendered text nodes expose their screen rectangles through AppKit accessibility.
    private func rect(_ node: NSObject) throws -> CGRect {
        XCTAssertTrue(node.responds(to: NSSelectorFromString("accessibilityFrame")))
        let result = try XCTUnwrap((node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue)
        XCTAssertFalse(result.isEmpty)
        return result
    }

    func testCompanionPromptIsCenteredBetweenSearchAndLibraryAction() async throws {
        let chooser = host(CompanionAssignmentChooser(title: "Computers", items: [], selectedIDs: .constant([]),
            search: .constant(""), createPrompt: Text("No computers available"), openLibraryButton: Button("Open Library") {}))
        let prompt = try await control("No computers available", in: chooser)
        let library = try await control("Open Library", in: chooser)
        let search = try await textField("Search computers", in: chooser)
        let message = try rect(prompt)
        let upper = search.accessibilityFrame()
        let lower = try rect(library)
        XCTAssertGreaterThan(abs(upper.midY - lower.midY), 150)
        XCTAssertEqual(message.midY, (upper.midY + lower.midY) / 2, accuracy: 8)
        XCTAssertEqual(message.midX, upper.midX, accuracy: 4)
    }

    func testEmptyAgentListMessageIsCenteredBelowSearch() async throws {
        let chooser = host(GroupMemberChooser(agents: [], selectedIDs: .constant([]), search: .constant("")))
        let message = try await control("No bots available", in: chooser)
        let search = try await textField("Search bots", in: chooser)
        let field = search.accessibilityFrame()
        let empty = try rect(message)
        // 280-point chooser, with 16-point top/bottom insets and a 12-point gap after search.
        XCTAssertEqual(abs(field.midY - empty.midY), (280 - 32 + 12) / 2, accuracy: 6)
        XCTAssertEqual(empty.midX, field.midX, accuracy: 4)
    }

    func testToolSearchMessageIsCenteredInTheCatalogueResults() async throws {
        let catalogue = host(ToolCatalogView(onSelect: { _ in }, onCustomMCP: {}, onCancel: {}))
        let search = try await textField("Search tools", in: catalogue)
        edit(search, text: "no-matching-geometry-fixture")
        let message = try await control("No matching tools. You can add a custom MCP below.", in: catalogue)
        let header = try await control("Choose a service to add it and sign in. You can customize it afterward.", in: catalogue)
        let custom = try await control("Custom MCP…", in: catalogue)
        let empty = try rect(message)
        let upper = try rect(header)
        let lower = try rect(custom)
        XCTAssertGreaterThan(abs(upper.midY - lower.midY), 300)
        XCTAssertEqual(empty.midY, (upper.midY + lower.midY) / 2, accuracy: 14)
        XCTAssertEqual(empty.midX, search.accessibilityFrame().midX, accuracy: 4)
    }
}
