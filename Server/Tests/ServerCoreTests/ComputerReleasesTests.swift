// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import ComputerBridge
import Foundation
import HubCompanions
import HubCore
import NoodleCore
import NoodleToolConnections
import XCTest

/// Devices hear each kind of computer's release, as Noodle Computer says it, so they can offer a choice of releases
/// once a kind has more than one, and say which a computer runs.
@MainActor final class ComputerReleasesTests: XCTestCase {
    func testDevicesHearEachKindAndRelease() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("releases-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { request in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            if request.operation == .templates {
                response.templates = [ComputerTemplateSummary(id: "ubuntu-24.04", name: "Linux", description: "", symbol: "terminal",
                                                              kind: "Linux", release: "Ubuntu 24.04"),
                                      ComputerTemplateSummary(id: "shell", name: "Shell", description: "", symbol: "terminal")]
            }
            return response
        }, openSurface: { _ in throw ComputerBridgeError("No live view here.") })

        let templates = try await computers.linkTemplates(for: ada)
        XCTAssertEqual(templates.map(\.kind), ["Linux", nil])
        XCTAssertEqual(templates.map(\.release), ["Ubuntu 24.04", nil])

        let builder = RemoteComputer(id: UUID(), name: "Builder", kind: "Linux", state: "Running", symbol: "terminal", release: "Ubuntu 24.04")
        XCTAssertEqual(computers.link(builder, for: ada).release, "Ubuntu 24.04")
    }
}
#endif
