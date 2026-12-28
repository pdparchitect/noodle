// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import NoodleCore
import XCTest
@testable import Noodle

/// A computer moved to the Trash is no bot's any more, as a Hub forgets its own: a bot is not left holding a grant to
/// a computer that is gone.
@MainActor final class ComputerDeletionGrantTests: XCTestCase {
    func testDeletingAComputerTakesItFromEveryBot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-delete-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let box = RemoteComputer(id: UUID(), name: "Build box", kind: "Linux", state: "Stopped", symbol: "terminal")
        let lab = RemoteComputer(id: UUID(), name: "Lab", kind: "Linux", state: "Stopped", symbol: "terminal")
        var listed = [box, lab]
        let controller = ComputerController(repository: repository, applicationLookup: { nil }, connection: { request in
            var response = ComputerResponse(); response.capabilities = ComputerCapabilities()
            if request.operation == .list { response.computers = listed }
            if request.operation == .delete { listed.removeAll { $0.id == request.computerID } }
            return response
        })
        await controller.refresh()
        let ada = try repository.createAgent(named: "Ada", harnessIdentifier: "codex").agent
        try controller.assign([box.id, lab.id], to: ada, synchronizeWorkspace: false)

        try await controller.delete(box.id)
        XCTAssertEqual(controller.selectedIDs(for: ada), [lab.id])
        XCTAssertEqual(try ComputerAssignments.load(root: repository.rootURL).assigned(to: ada.id), [lab.id], "Saved so")
    }
}
