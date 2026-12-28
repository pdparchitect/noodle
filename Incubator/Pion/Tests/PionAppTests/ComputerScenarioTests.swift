// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import ComputerCore
import ComputerEngine
import Foundation
import XCTest

final class ComputerScenarioTests: XCTestCase {
    func testBuiltInComputersUsePionHostname() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Support/container-registry.json"))
        XCTAssertEqual(try ContainerRegistry(data: data).hostname, "pion-computer")
    }

    @MainActor func testPreparedComputerHasTerminalOutputWithoutAMachineOrShell() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ComputerStore(root: root)
        let computer = PionScenarioComputer(key: "lab", name: "Phishing Lab", terminal: "Prepared evidence\n", agents: [])
        let session = computer.makeSession()
        XCTAssertEqual(session.computer.name, "Phishing Lab")
        XCTAssertFalse(session.computer.networkEnabled)
        XCTAssertEqual(session.phase, .running)
        XCTAssertEqual(session.displayMode, .terminal)
        let terminal = try XCTUnwrap(session.terminal)
        XCTAssertTrue(terminal.view.getTerminal().getLine(row: 0)?.translateToString().contains("Prepared evidence") == true)
        let runtime = try XCTUnwrap(session.runtime)
        if case .none = runtime.surface(in: session) {} else { XCTFail("A scenario must have no live display") }
        XCTAssertNil(store.provider)
        XCTAssertTrue(try store.library.load().isEmpty)
        do { try await runtime.start(in: session, store: store); XCTFail("A scenario must never start a machine") } catch {}
        do { _ = try await runtime.openShell(); XCTFail("A scenario must never open a shell") } catch {}
    }

    func testSecondKeyRunsTheReportThatDrawsTheUsageChart() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Scenarios/second-key/scenario.json"))
        let scenario = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let computers = try XCTUnwrap(scenario["computers"] as? [[String: Any]])
        let terminal = try XCTUnwrap(computers.first?["terminal"] as? String)
        let lines = terminal.split(separator: "\n")
        XCTAssertTrue(lines.first?.contains("./night-shift --session S-17 --redact") == true)
        XCTAssertTrue(lines.dropFirst().contains { $0.contains("█") && $0.contains("PEAK") })
    }

    func testComputerAnalysisHasAnAssignedComputerAndDistinctCaptureViews() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Scenarios/computer-analysis/scenario.json"))
        let scenario = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let computers = try XCTUnwrap(scenario["computers"] as? [[String: Any]])
        XCTAssertEqual(computers.count, 1)
        let computer = try XCTUnwrap(computers.first)
        let key = try XCTUnwrap(computer["key"] as? String)
        let transcript = try XCTUnwrap(computer["terminal"] as? String)
        XCTAssertFalse(transcript.isEmpty)
        let cat = try XCTUnwrap(transcript.range(of: "cat analysis.txt\n"))
        let report = transcript[cat.upperBound...].components(separatedBy: "\n")
            .prefix { !$0.contains("agent@phishing-lab:") }.joined(separator: "\n")
        XCTAssertFalse(report.isEmpty)
        XCTAssertFalse(report.contains("\u{1b}["), "cat should display a plain text report without colour escapes")
        let agents = try XCTUnwrap(scenario["agents"] as? [[String: Any]])
        let agentKeys = Set(agents.compactMap { $0["key"] as? String })
        let assigned = try XCTUnwrap(computer["agents"] as? [String])
        XCTAssertFalse(assigned.isEmpty)
        XCTAssertTrue(Set(assigned).isSubset(of: agentKeys))
        let steps = try XCTUnwrap(scenario["timeline"] as? [[String: Any]])
        XCTAssertTrue(steps.contains { ($0["present"] as? [String: Any])?["select"] as? String == key })
        XCTAssertGreaterThanOrEqual(steps.compactMap { $0["capture"] as? String }.count, 3)
    }
}
