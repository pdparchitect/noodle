// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime

@MainActor final class ACPRuntimeTests: XCTestCase {
    private func fixture() throws -> HarnessRuntimeFixture {
        let f = try HarnessRuntimeFixture(); addTeardownBlock { @MainActor in f.cleanUp() }; return f
    }

    func testProvidersConfigureAccessModelEffortAndResumeSavedSessions() async throws {
        for provider in [HarnessProvider.apple, .fx, .grokBuild, .openCode, .copilot, .devin] {
            for extended in [false, true] {
                let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: provider, extended: extended)
                p.start(); try await f.openACP(wire, provider: provider)
                XCTAssertTrue(p.canReceiveHeartbeat)
                XCTAssertEqual(wire.launches.first?.0, provider)
                XCTAssertEqual(wire.launches.first?.1, extended)
                p.stop { _ in }
                let next = HarnessWire(), resumed = f.acp(next, provider: provider, extended: extended)
                resumed.start(); try await f.openACP(next, provider: provider, resuming: true)
                XCTAssertEqual(next.count("session/new"), 0)
                XCTAssertTrue(resumed.canReceiveHeartbeat)
            }
        }
    }

    func testUnsupportedProtocolAndMalformedSessionNeverBecomeReady() async throws {
        for invalidVersion in [false, true] {
            let f = try fixture(), wire = HarnessWire(), p = f.acp(wire)
            p.start(); try await f.wait { wire.count("initialize") == 1 }
            try wire.reply("initialize", result: ["protocolVersion": invalidVersion ? 2 : 1])
            if !invalidVersion {
                try await f.wait { wire.count("session/new") == 1 }
                try wire.reply("session/new", result: ["sessionId": "bad session\n"])
            }
            try await f.wait { p.snapshot.phase == .failed }
            XCTAssertFalse(p.isAlive); XCTAssertEqual(f.failures.count, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.state(.fx).path))
        }
    }

    func testSessionWriteFailureStopsStartupBeforeSendingPendingPrompt() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire)
        try FileManager.default.createDirectory(at: f.state(.fx), withIntermediateDirectories: true)
        p.notify(); try await f.wait { wire.count("initialize") == 1 }
        try wire.reply("initialize", result: ["protocolVersion": 1])
        try await f.wait { wire.count("session/new") == 1 }
        try wire.reply("session/new", result: ["sessionId": "fixture-session"])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(wire.count("session/prompt"), 0)
        XCTAssertEqual(f.failures.first?.1, true)
    }

    func testMissingFXSessionStartsFreshButGrokPausesAndRetainsPointer() async throws {
        for provider in [HarnessProvider.fx, .grokBuild] {
            let f = try fixture(), old = HarnessWire(), first = f.acp(old, provider: provider)
            first.start(); try await f.openACP(old, provider: provider); first.stop { _ in }
            let wire = HarnessWire(), p = f.acp(wire, provider: provider)
            p.start(); try await f.wait { wire.count("initialize") == 1 }
            try wire.reply("initialize", result: ["protocolVersion": 1])
            if provider == .grokBuild {
                try await f.wait { wire.count("authenticate") == 1 }; try wire.reply("authenticate")
            }
            try await f.wait { wire.count("session/load") == 1 }
            try wire.reply("session/load", error: ["message": "Session not found"])
            if provider == .fx {
                try await f.wait { wire.count("session/new") == 1 }
                XCTAssertFalse(FileManager.default.fileExists(atPath: f.state(provider).path))
            } else {
                try await f.wait { p.snapshot.phase == .failed }
                XCTAssertTrue(FileManager.default.fileExists(atPath: f.state(provider).path))
                XCTAssertTrue(p.isAlive)
                p.notify(); wire.onExit?(1); await f.drain()
                XCTAssertEqual(wire.count("session/new"), 0); XCTAssertTrue(f.failures.isEmpty)
                p.stop { _ in }; XCTAssertFalse(p.isAlive)
            }
        }
    }

    /// Copilot names a missing session in its own words; the bot waits for Kick to recover it from history.
    func testMissingCopilotSessionPausesForRecoveryAndKeepsPointer() async throws {
        let f = try fixture(), old = HarnessWire(), first = f.acp(old, provider: .copilot)
        first.start(); try await f.openACP(old, provider: .copilot); first.stop { _ in }
        let wire = HarnessWire(), p = f.acp(wire, provider: .copilot)
        p.start(); try await f.wait { wire.count("initialize") == 1 }
        try wire.reply("initialize", result: ["protocolVersion": 1])
        try await f.wait { wire.count("session/load") == 1 }
        try wire.reply("session/load", error: ["code": -32002, "message": "Resource not found: Session fixture-session not found"])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(p.snapshot.failure, .missingSession("fixture-session"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.state(.copilot).path))
        XCTAssertEqual(wire.count("session/new"), 0)
        XCTAssertTrue(f.failures.isEmpty)
    }

    /// Signed out, Copilot refuses the session; the bot waits for sign-in instead of restarting.
    func testSignedOutCopilotPausesForSignIn() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: .copilot)
        p.start(); try await f.wait { wire.count("initialize") == 1 }
        try wire.reply("initialize", result: ["protocolVersion": 1])
        try await f.wait { wire.count("session/new") == 1 }
        try wire.reply("session/new", error: ["code": -32000, "message": "Authentication required"])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(p.snapshot.failure, .authenticationRequired)
        XCTAssertTrue(f.failures.isEmpty)
    }

    /// Devin keeps no session it never ran a turn in, so one missing after a restart is replaced with a new one.
    func testMissingDevinSessionStartsFresh() async throws {
        let f = try fixture(), old = HarnessWire(), first = f.acp(old, provider: .devin)
        first.start(); try await f.openACP(old, provider: .devin); first.stop { _ in }
        let wire = HarnessWire(), p = f.acp(wire, provider: .devin)
        p.start(); try await f.wait { wire.count("initialize") == 1 }
        try wire.reply("initialize", result: ["protocolVersion": 1])
        try await f.wait { wire.count("session/load") == 1 }
        try wire.reply("session/load", error: ["code": -32016, "message": "Session not found",
                                               "data": ["cognition.ai/errorKind": "session_not_found"]])
        try await f.wait { wire.count("session/new") == 1 }
        XCTAssertTrue(f.failures.isEmpty)
    }

    /// Signed out, Devin opens the session and refuses the prompt; a rejected login refuses the session.
    /// Either way the bot waits for sign-in, keeping its unfinished turn, instead of restarting.
    func testSignedOutDevinPausesForSignIn() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: .devin)
        p.start(); try await f.openACP(wire, provider: .devin); p.notify()
        try await f.wait { wire.count("session/prompt") == 1 }
        try wire.reply("session/prompt", error: ["code": -32000, "message": "Please log in to use Devin. Use `/login` to authenticate again."])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(p.snapshot.failure, .authenticationRequired)
        XCTAssertFalse(p.snapshot.detail.contains("/login"))
        XCTAssertTrue(f.recovery(.devin).hasUnfinishedTurn)
        XCTAssertTrue(f.failures.isEmpty)

        let g = try fixture(), next = HarnessWire(), q = g.acp(next, provider: .devin)
        q.start(); try await g.wait { next.count("initialize") == 1 }
        try next.reply("initialize", result: ["protocolVersion": 1])
        try await g.wait { next.count("session/new") == 1 }
        try next.reply("session/new", error: ["code": -32000, "message": "Authentication failed: that API key was rejected"])
        try await g.wait { q.snapshot.phase == .failed }
        XCTAssertEqual(q.snapshot.failure, .authenticationRequired)
        XCTAssertTrue(g.failures.isEmpty)
    }

    /// Devin names the session's model in its model option, which usage records.
    func testDevinUsageRecordsTheSessionsModel() async throws {
        var activity: [[String: Any]] = []
        let f = try fixture(), wire = HarnessWire()
        let p = ACPAgentProcess(provider: .devin, agent: .init(displayName: "Fixture bot", harnessIdentifier: "devin"),
            executableURL: f.root, workspaceURL: f.workspace, extendedAccess: true, recoverInterruptedWork: false,
            onSnapshot: { _ in }, onHeartbeat: {}, onUnexpectedTermination: { _, _, _ in },
            onActivity: { activity.append($0) }, makeConnection: { wire }, sleep: { [clock = f.clock] in try await clock.sleep($0) })
        defer { p.stop { _ in } }
        p.start(); try await f.wait { wire.count("initialize") == 1 }
        try wire.reply("initialize", result: ["protocolVersion": 1])
        try await f.wait { wire.count("session/new") == 1 }
        try wire.reply("session/new", result: ["sessionId": "fixture-session", "configOptions": [
            ["id": "model", "type": "select", "currentValue": "swe-2-high", "options": [["value": "swe-2-high", "name": "SWE-2"]]]]])
        try await f.wait { p.canReceiveHeartbeat }
        XCTAssertEqual(wire.count("session/set_config_option"), 0, "No model was chosen, so Devin keeps its own")
        p.notify(); try await f.wait { wire.count("session/prompt") == 1 }
        try wire.reply("session/prompt", result: ["stopReason": "end_turn", "usage": ["inputTokens": 10, "outputTokens": 2]])
        try await f.wait { p.canReceiveHeartbeat }
        XCTAssertEqual(activity.last?["model"] as? String, "swe-2-high")
    }

    func testNonMissingLoadFailureRetainsSavedPointer() async throws {
        let f = try fixture(), old = HarnessWire(), first = f.acp(old)
        first.start(); try await f.openACP(old); first.stop { _ in }
        let before = try Data(contentsOf: f.state(.fx)), wire = HarnessWire(), p = f.acp(wire)
        p.start(); try await f.wait { wire.count("initialize") == 1 }; try wire.reply("initialize", result: ["protocolVersion": 1])
        try await f.wait { wire.count("session/load") == 1 }
        try wire.reply("session/load", error: ["message": "Unauthorized private account"])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(try Data(contentsOf: f.state(.fx)), before)
        XCTAssertEqual(wire.count("session/new"), 0)
        XCTAssertFalse(p.snapshot.detail.contains("private account"))
    }

    /// Cancelling would end the turn and any background work or sub-agents it runs, and ACP cannot add a message
    /// to a running prompt, so an urgent message waits for the turn to end.
    func testUrgentWakeWaitsForTheTurnInsteadOfCancellingIt() async throws {
        for provider in [HarnessProvider.apple, .fx, .grokBuild, .openCode, .copilot, .devin] {
            let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: provider)
            p.start(); try await f.openACP(wire, provider: provider); p.notify()
            let id = p.notify(immediately: true); p.promoteNotification(id)
            await f.drain()
            XCTAssertEqual(wire.count("session/cancel"), 0, "\(provider)")
            XCTAssertEqual(wire.count("session/prompt"), 1, "\(provider)")
            try wire.reply("session/prompt", result: ["stopReason": "end_turn"])
            try await f.wait { wire.count("session/prompt") == 2 }
            try wire.reply("session/prompt", result: ["stopReason": "end_turn"])
            try await f.wait { p.canReceiveHeartbeat }
        }
    }

    func testStopRequestCancelsOnceAndWaitsForPromptCompletion() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire)
        p.start(); try await f.openACP(wire); p.notify()
        let id = p.notify(); p.requestStop(id); p.requestStop(id)
        XCTAssertEqual(wire.count("session/cancel"), 1)
        XCTAssertEqual(wire.count("session/prompt"), 1)
        try wire.reply("session/prompt", result: ["stopReason": "cancelled"])
        try await f.wait { wire.count("session/prompt") == 2 }
        try wire.reply("session/prompt", result: ["stopReason": "end_turn"])
        try await f.wait { p.canReceiveHeartbeat }
        XCTAssertFalse(f.recovery(.fx).hasUnfinishedTurn)
    }

    func testPermissionRepliesAreSessionScopedOnceOnlyAndCancelledDuringInterrupt() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, extended: false)
        p.start(); try await f.openACP(wire); p.notify()
        for (id, session) in [("foreign", "other-session"), ("allowed", "fixture-session")] {
            wire.emit(["id": id, "method": "session/request_permission", "params": ["sessionId": session,
                "options": [["kind": "allow_always", "optionId": "forever"], ["kind": "allow_once", "optionId": "once"]]]])
        }
        try await f.wait { wire.writes.contains { $0["id"] as? String == "allowed" && $0["result"] != nil } }
        func outcome(_ id: String) throws -> [String: String] {
            let reply = try XCTUnwrap(wire.writes.last { $0["id"] as? String == id })
            return try XCTUnwrap((reply["result"] as? [String: Any])?["outcome"] as? [String: String])
        }
        XCTAssertEqual(try outcome("foreign")["outcome"], "cancelled")
        XCTAssertEqual(try outcome("allowed")["optionId"], "once")
        p.requestStop(p.notify(immediately: true))
        wire.emit(["id": "cancelled", "method": "session/request_permission", "params": ["sessionId": "fixture-session",
            "options": [["kind": "allow_once", "optionId": "once"]]]])
        wire.emit(["id": "unsupported", "method": "fs/read_text_file", "params": [:]])
        try await f.wait { wire.writes.contains { $0["id"] as? String == "unsupported" && $0["error"] != nil } }
        XCTAssertEqual(try outcome("cancelled")["outcome"], "cancelled")
        XCTAssertEqual((wire.writes.last { $0["id"] as? String == "unsupported" }?["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testFailedTurnPreservesMarkerAndNextRuntimeRecovers() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire)
        p.start(); try await f.openACP(wire); p.notify()
        try wire.reply("session/prompt", error: ["message": "ConnectionResetByPeer"])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertTrue(f.recovery(.fx).hasUnfinishedTurn)
        p.stop { _ in }
        let next = HarnessWire(), recovered = f.acp(next)
        recovered.start(); try await f.openACP(next, resuming: true)
        try await f.wait { next.count("session/prompt") == 1 }
        let params = try XCTUnwrap(next.last("session/prompt")["params"] as? [String: Any])
        XCTAssertEqual((params["prompt"] as? [[String: String]])?.first?["text"], AgentWakeReason.runtimeRecovered.eventText)
    }

    func testRefusalPausesAsSafetyStopWithoutReplayingTheTurn() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire)
        p.start(); try await f.openACP(wire); p.notify()
        try wire.reply("session/prompt", result: ["stopReason": "refusal"])
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(p.snapshot.failure, .safetyStop)
        XCTAssertFalse(f.recovery(.fx).hasUnfinishedTurn)
        p.notify(); await f.drain()
        XCTAssertTrue(f.failures.isEmpty)
        XCTAssertEqual(wire.count("session/prompt"), 1)
        XCTAssertEqual(wire.launches.count, 1)
    }

    /// Copilot ends a turn whose model request failed as if it finished: `end_turn`, no usage, and the error
    /// as a reply chunk of its own, without a message ID. Captured from Copilot 1.0.116 answering a 429.
    private func copilotFailedTurn(_ wire: HarnessWire, _ text: String) throws {
        wire.emit(["method": "session/update", "params": ["sessionId": "fixture-session", "update": [
            "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": text]]]])
        try wire.reply("session/prompt", result: ["stopReason": "end_turn"])
    }

    func testCopilotRateLimitPausesForUsageWithItsResetAndKeepsUnfinishedWork() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: .copilot)
        p.start(); try await f.openACP(wire, provider: .copilot); p.notify()
        let sent = Date()
        try copilotFailedTurn(wire, "Error: 429 Sorry, you've hit a rate limit that restricts the number of Copilot model requests you can make within a specific time period. Please try again in 4 minutes.")
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertEqual(p.snapshot.failure, .usageLimit)
        let reset = try XCTUnwrap(p.snapshot.usageResetsAt)
        XCTAssertEqual(reset.timeIntervalSince(sent), 240, accuracy: 30)
        wire.onExit?(1); p.notify(); await f.drain()
        XCTAssertTrue(f.failures.isEmpty)
        XCTAssertTrue(p.isAlive); XCTAssertTrue(f.recovery(.copilot).hasUnfinishedTurn)
        XCTAssertEqual(wire.count("session/prompt"), 1)
        p.stop { _ in }
    }

    func testCopilotFailedModelRequestFailsTheTurnInsteadOfFinishingIt() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: .copilot)
        p.start(); try await f.openACP(wire, provider: .copilot); p.notify()
        try copilotFailedTurn(wire, "Error: Execution failed: Model \"fixture-model\" is not available.")
        try await f.wait { p.snapshot.phase == .failed }
        XCTAssertNotEqual(p.snapshot.failure, .usageLimit)
        XCTAssertFalse(p.snapshot.detail.contains("fixture-model"), "Copilot's own words stay out of the status")
        XCTAssertTrue(f.recovery(.copilot).hasUnfinishedTurn)
        XCTAssertFalse(p.canReceiveHeartbeat)
    }

    /// A reply of the model's own carries a message ID, even when it starts with "Error:".
    func testCopilotReplyThatMentionsAnErrorStillFinishesTheTurn() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: .copilot)
        p.start(); try await f.openACP(wire, provider: .copilot); p.notify()
        wire.emit(["method": "session/update", "params": ["sessionId": "fixture-session", "update": [
            "sessionUpdate": "agent_message_chunk", "messageId": "fixture-message",
            "content": ["type": "text", "text": "Error: you've hit a rate limit, says the log you sent."]]]])
        try wire.reply("session/prompt", result: ["stopReason": "end_turn", "usage": ["inputTokens": 10, "outputTokens": 5]])
        try await f.wait { p.canReceiveHeartbeat }
        XCTAssertFalse(f.recovery(.copilot).hasUnfinishedTurn)
    }

    func testGrokUsageFailurePausesWithoutRestartAndKeepsUnfinishedWork() async throws {
        let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: .grokBuild)
        p.start(); try await f.openACP(wire, provider: .grokBuild); p.notify()
        try wire.reply("session/prompt", error: ["message": "Private billing account", "data": ["http_status": 402]])
        try await f.wait { p.snapshot.phase == .failed }
        wire.onExit?(1); p.notify(); await f.drain()
        XCTAssertTrue(f.failures.isEmpty)
        XCTAssertTrue(p.isAlive); XCTAssertTrue(f.recovery(.grokBuild).hasUnfinishedTurn)
        XCTAssertFalse(p.snapshot.detail.contains("Private billing"))
        XCTAssertEqual(wire.launches.count, 1)
        p.stop { _ in }; XCTAssertFalse(p.isAlive)
    }

    /// Stop cancels the running prompt once and drops the wake waiting behind it, so the bot goes idle.
    func testStopCancelsTheTurnOnceAndStartsNoOtherForWaitingMessages() async throws {
        for provider in [HarnessProvider.apple, .fx, .grokBuild, .openCode, .copilot, .devin] {
            let f = try fixture(), wire = HarnessWire(), p = f.acp(wire, provider: provider)
            p.start(); try await f.openACP(wire, provider: provider)
            XCTAssertFalse(p.cancelTurn(), "No turn to cancel")
            p.notify(); p.notify()
            XCTAssertEqual(wire.count("session/prompt"), 1)
            XCTAssertTrue(p.cancelTurn()); XCTAssertTrue(p.cancelTurn())
            XCTAssertEqual(wire.count("session/cancel"), 1, "\(provider)")
            try wire.reply("session/prompt", result: ["stopReason": "cancelled"])
            try await f.wait { p.canReceiveHeartbeat }
            await f.drain()
            XCTAssertEqual(wire.count("session/prompt"), 1, "\(provider): the waiting wake is dropped")
            XCTAssertFalse(f.recovery(provider).hasUnfinishedTurn)
            XCTAssertTrue(f.failures.isEmpty)
        }
    }
}
