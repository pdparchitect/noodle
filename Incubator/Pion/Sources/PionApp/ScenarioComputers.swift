// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if PION_DEV_HOOKS
import ComputerCore
import ComputerEngine
import Foundation

/// Prepared terminal output in the real Computer views, without a machine, shell or connection.
struct PionScenarioComputer: Decodable {
    let key: String
    let name: String
    let terminal: String
    let agents: [String]
    /// Pinned after the conversations that are, in the order listed.
    var pinned: Bool?

    @MainActor func makeSession() -> ComputerSession {
        let session = ComputerSession(Computer(name: name, kind: .container, networkEnabled: false, installationComplete: true))
        session.runtime = ScenarioComputerRuntime()
        let screen = GuestTerminal()
        screen.view.resize(cols: 120, rows: 40)
        screen.view.feed(text: terminal.replacingOccurrences(of: "\n", with: "\r\n"))
        session.terminal = screen
        session.phase = .running
        return session
    }
}

/// Never creates a real runtime, even if a scripted session is asked to start.
@MainActor private final class ScenarioComputerRuntime: ComputerRuntime {
    var onEnd: ((ComputerRuntimeEnd) -> Void)?
    func start(in session: ComputerSession, store: ComputerStore) async throws {
        throw ComputerError("This computer is a prepared scenario.")
    }
    func stop(force: Bool) async throws -> ComputerStopOutcome { .stopped }
    func cleanUpFailedStart() async -> Bool { true }
}
#endif
