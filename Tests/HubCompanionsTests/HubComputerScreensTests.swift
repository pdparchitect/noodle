// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
@testable import HubCompanions
@testable import HubCore
import HubLink
import NoodleCore
import XCTest

/// The pictures of computers' screens a Hub keeps for their cards.
@MainActor final class HubComputerScreensTests: XCTestCase {
    /// Stands in for Noodle Computer or ncomputerd.
    private final class Provider: @unchecked Sendable {
        private let lock = NSLock()
        private var state = "Running", screen = Data("first".utf8), asked = 0
        let id = UUID()
        var previews: Int { lock.withLock { asked } }
        func set(state: String? = nil, screen: String? = nil) {
            lock.withLock { if let state { self.state = state }; if let screen { self.screen = Data(screen.utf8) } }
        }
        func answer(_ request: ComputerRequest) -> ComputerResponse {
            lock.withLock {
                var response = ComputerResponse()
                switch request.operation {
                case .list: response.computers = [RemoteComputer(id: id, name: "Desktop", kind: "Desktop", state: state, symbol: "desktopcomputer", hasWebDisplay: true)]
                case .preview:
                    asked += 1
                    XCTAssertEqual(request.view, "web"); XCTAssertNil(request.agentID)
                    response.previewImage = screen
                case .start: XCTFail("A card must not start a computer")
                default: break
                }
                return response
            }
        }
    }

    func testTheLastScreenIsKeptForItsOwnerAndStaysWhenTheComputerStops() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-screens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let access = HubAccess(url: root.appendingPathComponent("access.json"), personal: true)
        let owner = try XCTUnwrap(access.users.first), provider = Provider()
        access.setOwner(owner, ofComputer: provider.id)
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { provider.answer($0) },
                                     openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        await computers.refresh()
        let first = await computers.screen(of: provider.id, for: owner)
        XCTAssertEqual(first, Data("first".utf8))
        // Cards that come and go don't ask each time.
        provider.set(screen: "second")
        let again = await computers.screen(of: provider.id, for: owner)
        XCTAssertEqual(again, Data("first".utf8))
        XCTAssertEqual(provider.previews, 1)
        // Stopped, it is not asked, and what was there last stays.
        provider.set(state: "Stopped")
        await computers.refresh()
        let stopped = await computers.screen(of: provider.id, for: owner)
        XCTAssertEqual(stopped, Data("first".utf8))
        XCTAssertEqual(provider.previews, 1)
        // Nobody else sees it, also once the computer is theirs.
        let bea = HubUser(name: "Bea")
        let others = await computers.screen(of: provider.id, for: bea)
        XCTAssertNil(others)
        access.setOwner(bea, ofComputer: provider.id)
        let given = await computers.screen(of: provider.id, for: bea)
        XCTAssertNil(given)
        provider.set(state: "Paused")
        await computers.refresh()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("ComputerScreens").path), [])
    }
}
