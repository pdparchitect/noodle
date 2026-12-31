// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
import PionCore
import XCTest

/// What Pion's menu bar item shows: the open Investigations, the colour of the worst, and which are being worked on.
@MainActor final class MenuBarTests: XCTestCase {
    private var root: URL!
    private var model: PionModel!
    private var avery: AgentRecord!
    private var blake: AgentRecord!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PionMenuBar-\(UUID())")
        model = PionModel(root: root, messenger: nil, isScripted: true)
        model.start()
        avery = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: .codex, model: nil)
        blake = try model.createAgent(name: "Blake", description: nil, instructions: "", provider: .codex, model: nil)
    }

    override func tearDownWithError() throws {
        ScenarioClock.offset = 0
        model = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Times are kept to the second, so each step is a minute after the one before.
    private func say(_ text: String, in id: UUID) throws {
        ScenarioClock.offset += 60
        try model.send(text, in: id)
    }

    private func open(_ title: String, _ staff: UUID...) throws -> Investigation {
        ScenarioClock.offset += 60
        return try model.open(.init(title: title, lead: avery.id, staff: Set(staff)))
    }

    private func assess(_ id: UUID, _ severity: Investigation.Severity) throws {
        _ = try model.store.update(id, by: .agent(avery.id)) { investigation in
            investigation.severity = severity
            return [(event: "severity", detail: severity.title)]
        }
        model.reload()
    }

    func testOpenInvestigationsAreListedNewestFirstAndTheWorstGivesTheColour() throws {
        XCTAssertNil(model.worstOpenCase?.severityTitle)
        let first = try open("Beaconing laptop")
        let second = try open("Phishing wave")
        try say("Any news?", in: first.id)
        XCTAssertEqual(model.recentOpenCases.map(\.id), [first.id, second.id])
        XCTAssertNil(model.worstOpenCase?.severityTitle, "neither is assessed")
        try assess(first.id, .critical)
        try assess(second.id, .high)
        XCTAssertEqual(model.worstOpenCase?.severityTitle, "Critical")
        XCTAssertNotNil(model.worstOpenCase?.color)
        model.setStatus(.closed, of: first, outcome: .resolved)
        model.reload()
        XCTAssertEqual(model.recentOpenCases.map(\.id), [second.id])
        XCTAssertEqual(model.worstOpenCase?.severityTitle, "High")
        XCTAssertNotNil(model.worstOpenCase?.color)
    }

    func testAWorkingAgentCountsForWhereItWasLastActive() throws {
        let first = try open("Beaconing laptop")
        let second = try open("Phishing wave", blake.id)
        XCTAssertTrue(model.workingCases.isEmpty)
        try say("Look again.", in: first.id)
        model.scriptedPhases[avery.id] = .working
        XCTAssertEqual(model.workingCases, [first.id])
        model.scriptedPhases[blake.id] = .working
        XCTAssertEqual(model.workingCases, [first.id, second.id])
        // Asked in its own conversation, it works on no Investigation.
        try say("What is the weather?", in: XCTUnwrap(model.directConversation(of: avery)).id)
        XCTAssertEqual(model.workingCases, [second.id])
    }
}
