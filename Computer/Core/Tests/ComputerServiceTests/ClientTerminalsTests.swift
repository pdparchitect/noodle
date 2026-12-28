// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import XCTest
@testable import ComputerService

/// Clients' shells belong to whoever opened them, on the computer and run they were opened in, within limits.
@MainActor final class ClientTerminalsTests: XCTestCase {
    private let computer = UUID(), other = UUID()
    private let run = Run(), laterRun = Run()
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testAShellIsItsOwnersOnItsComputerInItsRunOnly() throws {
        let terminals = ClientTerminals()
        let id = terminals.add(StandIn(), computer: computer, owner: "bot", person: false, run: run, at: start)
        XCTAssertNoThrow(try terminals.owned(id, by: "bot", on: computer, run: run))
        XCTAssertThrowsError(try terminals.owned(id, by: "another bot", on: computer, run: run))
        XCTAssertThrowsError(try terminals.owned(id, by: "bot", on: other, run: run))
        XCTAssertThrowsError(try terminals.owned(id, by: "bot", on: computer, run: laterRun), "A shell does not outlive its run")
        XCTAssertThrowsError(try terminals.owned(nil, by: "bot", on: computer, run: run))
    }

    func testEachOwnerListsOnlyTheirOwnShellsOldestFirst() async throws {
        let terminals = ClientTerminals()
        let first = terminals.add(StandIn(), computer: computer, owner: "bot", person: false, run: run, at: start)
        _ = terminals.add(StandIn(), computer: computer, owner: "another bot", person: false, run: run, at: start)
        let second = terminals.add(StandIn(), computer: computer, owner: "bot", person: false, run: run, at: start.addingTimeInterval(1))
        let listed = await terminals.list(of: "bot", on: computer)
        XCTAssertEqual(listed.map(\.id), [first, second])
        XCTAssertEqual(listed.first?.running, false, "A shell at its prompt runs nothing")
    }

    func testAComputerHoldsSixteenOpenShellsAndAllOfThemSixtyFour() throws {
        let terminals = ClientTerminals()
        for _ in 0..<16 { _ = terminals.add(StandIn(), computer: computer, owner: "bot", person: false, run: run, at: start) }
        XCTAssertThrowsError(try terminals.checkRoom(on: computer)) {
            XCTAssertEqual($0.localizedDescription, "Too many terminal sessions. Close an unused session first.")
        }
        XCTAssertNoThrow(try terminals.checkRoom(on: other))
        for _ in 0..<48 { _ = terminals.add(StandIn(), computer: UUID(), owner: "bot", person: false, run: run, at: start) }
        XCTAssertThrowsError(try terminals.checkRoom(on: UUID()))
    }

    func testRevokingClosesOnlyThatOwnersShellsOnThatComputer() async throws {
        let terminals = ClientTerminals()
        let mine = StandIn(), theirs = StandIn(), elsewhere = StandIn()
        _ = terminals.add(mine, computer: computer, owner: "bot", person: false, run: run, at: start)
        _ = terminals.add(theirs, computer: computer, owner: "another bot", person: false, run: run, at: start)
        _ = terminals.add(elsewhere, computer: other, owner: "bot", person: false, run: run, at: start)
        await terminals.revoke(owner: "bot", on: computer)
        XCTAssertTrue(mine.closed)
        XCTAssertFalse(theirs.closed)
        XCTAssertFalse(elsewhere.closed)
    }

    /// The same rules as `AgentTerminalSweep`: an agent's shell idle at its prompt for half an hour closes, one that
    /// cannot say whether it runs a command after six hours, and a person's own never.
    func testTheSweepClosesAgentsIdleShellsAndKeepsPeoples() async throws {
        let terminals = ClientTerminals()
        let idle = StandIn(running: false), unsure = StandIn(running: nil), persons = StandIn(running: false)
        _ = terminals.add(idle, computer: computer, owner: "bot", person: false, run: run, at: start)
        _ = terminals.add(unsure, computer: computer, owner: "bot", person: false, run: run, at: start)
        _ = terminals.add(persons, computer: computer, owner: "human", person: true, run: run, at: start)
        await terminals.sweep(at: start.addingTimeInterval(31 * 60), watched: { _ in false })
        XCTAssertTrue(idle.closed)
        XCTAssertFalse(unsure.closed)
        XCTAssertFalse(persons.closed)
        await terminals.sweep(at: start.addingTimeInterval(6 * 60 * 60 + 60), watched: { _ in false })
        XCTAssertTrue(unsure.closed)
        XCTAssertFalse(persons.closed)
    }

    func testShellsOfARunThatEndedAreForgotten() throws {
        let terminals = ClientTerminals()
        let id = terminals.add(StandIn(), computer: computer, owner: "bot", person: false, run: run, at: start)
        terminals.prune { $0.run !== self.run }
        XCTAssertThrowsError(try terminals.owned(id, by: "bot", on: computer, run: run))
    }
}

private final class Run {}

@MainActor private final class StandIn: ComputerShell {
    let id = UUID()
    let running: Bool?
    private(set) var exited = false
    private(set) var closed = false
    init(running: Bool? = false) { self.running = running }
    func read(from offset: Int64) async throws -> ComputerResponse { .init() }
    func recent(_ bytes: Int) async throws -> ComputerResponse { .init() }
    func write(_ data: Data) async throws {}
    func resize(columns: Int, rows: Int) async throws {}
    func runsCommand() async -> Bool? { running }
    func close() async { closed = true; exited = true }
}
