// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import NoodleCore
import XCTest
@testable import Noodle

@MainActor final class ComputerIdleNoticeTests: XCTestCase {
    func testNoodleHandsOnWhatNoodleComputerSaysItsBotsLeftUnused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-idle-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let notice = ComputerIdleNotice(computerID: UUID(), agentID: UUID(), note: "Build box is unused")
        let controller = ComputerController(repository: repository, applicationLookup: { nil }, connection: { request in
            var response = ComputerResponse(); response.capabilities = ComputerCapabilities()
            if request.operation == .idle { response.idle = [notice] }
            return response
        })
        var told: [ComputerIdleNotice] = []
        controller.onIdle = { told += $0 }
        await controller.checkIdle()
        XCTAssertEqual(told, [notice])
    }

    // As a Hub does: a computer that finished installing names no bot, and each bot it is assigned to is told.
    func testEveryBotAComputerIsAssignedToHearsItFinishedInstalling() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-idle-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let computer = UUID(), alfred = UUID(), bruce = UUID()
        var assignments = ComputerAssignments()
        assignments.agents = [alfred.uuidString: [computer], bruce.uuidString: [computer, UUID()], UUID().uuidString: [UUID()]]
        try assignments.save(root: repository.rootURL)
        let installed = ComputerIdleNotice(computerID: computer, agentID: nil, note: "Build box finished installing Windows.", assigned: true)
        let controller = ComputerController(repository: repository, applicationLookup: { nil }, connection: { request in
            var response = ComputerResponse(); response.capabilities = ComputerCapabilities()
            if request.operation == .idle { response.idle = [installed] }
            return response
        })
        var told: [ComputerIdleNotice] = []
        controller.onIdle = { told += $0 }
        await controller.checkIdle()
        XCTAssertEqual(told, [alfred, bruce].sorted { $0.uuidString < $1.uuidString }.map {
            ComputerIdleNotice(computerID: computer, agentID: $0, note: "Build box finished installing Windows.")
        })
    }
}
