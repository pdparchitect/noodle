// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

final class HarnessHandoffTests: XCTestCase {
    private func failedSwitch() throws -> (claude: URL, codex: URL, turn: AgentTurnRecovery, marker: Data) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude.json")
        let codex = root.appendingPathComponent("codex.json")
        try HarnessHandoff.enter(claude)
        var turn = AgentTurnRecovery(sessionStateURL: claude)
        try turn.begin()
        let marker = try Data(contentsOf: claude.appendingPathExtension("unfinished"))

        let blocked = codex.appendingPathExtension("handoff")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        XCTAssertThrowsError(try HarnessHandoff.enter(codex))
        try FileManager.default.removeItem(at: blocked)
        return (claude, codex, turn, marker)
    }

    func testRetryAfterHandoffWriteFailsKeepsTheInterruptedTurn() throws {
        let state = try failedSwitch()
        var turn = state.turn
        try HarnessHandoff.enter(state.codex)
        XCTAssertEqual(try Data(contentsOf: state.codex.appendingPathExtension("unfinished")), state.marker)
        XCTAssertFalse(turn.hasUnfinishedTurn)
        XCTAssertTrue(HarnessHandoff(sessionStateURL: state.codex).isPending)

        try turn.finish()
        var resumed = AgentTurnRecovery(sessionStateURL: state.codex)
        XCTAssertTrue(resumed.hasUnfinishedTurn)
        try resumed.begin()
        try resumed.finish()
        // A host that exited just after switching could have left the old copy behind.
        try state.marker.write(to: state.claude.appendingPathExtension("unfinished"))
        try HarnessHandoff.enter(state.claude)
        XCTAssertFalse(turn.hasUnfinishedTurn, "Returning to Claude must not replay completed work")
    }

    func testWorkFinishedOnTheOriginalHarnessAfterAFailedSwitchIsNotReplayed() throws {
        let state = try failedSwitch()
        try HarnessHandoff.enter(state.claude)
        var turn = AgentTurnRecovery(sessionStateURL: state.claude)
        XCTAssertTrue(turn.hasUnfinishedTurn)
        try turn.begin()
        try turn.finish()
        try HarnessHandoff.enter(state.codex)
        XCTAssertFalse(AgentTurnRecovery(sessionStateURL: state.codex).hasUnfinishedTurn)
    }
}
