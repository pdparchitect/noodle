// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore


@MainActor
public protocol AgentRuntimeProcess: AnyObject {
    var configuration: AgentRecord { get }
    var snapshot: AgentRuntimeSnapshot { get }
    var isAlive: Bool { get }
    var hasInterruptedWork: Bool { get }
    var canReceiveHeartbeat: Bool { get }
    func start()
    func stop(completion: @escaping (Bool) -> Void)
    @discardableResult func notify(immediately: Bool) -> UUID
    func promoteNotification(_ id: UUID)
    /// The pending message asks the bot to stop. Harnesses that can add it to the running turn take it like any
    /// urgent message, and the bot decides what to stop.
    func requestStop(_ id: UUID)
    /// The person chose Stop: ends the running turn as the harness's own cancel does, and drops the wake waiting
    /// for the bot, so it takes no new turn by itself. Answers false when the harness cannot cancel a turn; the
    /// runtime then restarts it at once, keeping its session.
    @discardableResult func cancelTurn() -> Bool
    func heartbeat()
    /// Starts a turn for a wake the bot scheduled, when it can take one like a heartbeat.
    func wake()
    /// Starts a turn asking the bot to tidy its own workspace files, when it can take one like a heartbeat.
    func organize()
    /// Has the harness delete its own sessions last used before `cutoff`, other than those the bot still uses,
    /// while it is idle; see `HarnessSessionCleanup`. False when it is busy and should be asked again. True when
    /// it started and will call `completion` once done, or had nothing to delete this way and called it already.
    func cleanUpSessions(before cutoff: Date, completion: @escaping @MainActor () -> Void) -> Bool
    /// Only harnesses with voices take calls; the rest keep these defaults.
    func startVoiceCall(_ request: VoiceCallRequest, events: @escaping @MainActor (VoiceCallEvent) -> Void) throws
    func sendToVoiceCall(_ text: String)
    func endVoiceCall()
}

extension AgentRuntimeProcess {
    func notify() { _ = notify(immediately: false) }
    public func requestStop(_ id: UUID) { promoteNotification(id) }
    public func cancelTurn() -> Bool { false }
    public func cleanUpSessions(before cutoff: Date, completion: @escaping @MainActor () -> Void) -> Bool {
        completion()
        return true
    }
    public func startVoiceCall(_ request: VoiceCallRequest, events: @escaping @MainActor (VoiceCallEvent) -> Void) throws {
        throw VoiceCallUnavailable()
    }
    public func sendToVoiceCall(_ text: String) {}
    public func endVoiceCall() {}
}

/// A report from the main session. A nil ID withdraws the previous report.
typealias ModelReport = @MainActor (_ id: String?, _ reason: String?) -> Void

/// Construction is injected after workspace and access checks, so tests exercise
/// the same coordinator policy without launching a harness or an XPC helper.
@MainActor
public struct AgentRuntimeLaunch {
    public let agent: AgentRecord
    public let provider: HarnessProvider
    let executableURL: URL
    public let workspaceURL: URL
    let extendedAccess: Bool
    let appsEnabled: Bool
    let recoverInterruptedWork: Bool
    public let onSnapshot: @MainActor (AgentRuntimeSnapshot) -> Void
    let onHeartbeat: @MainActor () -> Void
    let onUnexpectedTermination: @MainActor (any AgentRuntimeProcess, String, Bool) -> Void
    var onModel: ModelReport = { _, _ in }
    var onActivity: @MainActor ([String: Any]) -> Void = { _ in }

    /// Only temporary fallback launches override the saved profile. The host resolves this UUID itself.
    public var profileOverride: UUID? = nil
    /// Whether the login the bot starts on reaches its models through Amazon Bedrock.
    public var onBedrock = false

    public func makeProcess() -> any AgentRuntimeProcess {
        makeProcess(connect: { try hostConnection() })
    }

    /// The bot's harness run through `connect`'s connection rather than the Agent Host's, as a server runs
    /// them. Muse Code has its own connection, which the Agent Host offers and a connection may offer too.
    public func makeProcess(connect: @escaping @MainActor () throws -> any HarnessRuntimeConnection) -> any AgentRuntimeProcess {
        makeProcess(connect: connect, connectMuse: {
            guard let muse = try connect() as? any MuseRuntimeConnection else { return try hostConnection() }
            return muse
        })
    }

    func hostConnection(_ connect: () throws -> ExtendedAgentConnection = { try ExtendedAgentConnection() }) throws -> ExtendedAgentConnection {
        let connection = try connect()
        connection.profileOverride = profileOverride
        return connection
    }

    private func makeProcess(connect: @escaping @MainActor () throws -> any HarnessRuntimeConnection,
                             connectMuse: @escaping @MainActor () throws -> any MuseRuntimeConnection) -> any AgentRuntimeProcess {
        switch provider {
        case .muse:
            return MuseAgentProcess(agent: agent, executableURL: executableURL, workspaceURL: workspaceURL,
                extendedAccess: extendedAccess, recoverInterruptedWork: recoverInterruptedWork,
                onSnapshot: onSnapshot, onHeartbeat: onHeartbeat,
                onUnexpectedTermination: { onUnexpectedTermination($0, $1, $2) },
                onModel: onModel, onActivity: onActivity, makeConnection: connectMuse)
        case .apple, .fx, .grokBuild, .openCode, .copilot, .devin:
            return ACPAgentProcess(provider: provider, agent: agent, executableURL: executableURL, workspaceURL: workspaceURL,
                extendedAccess: extendedAccess, recoverInterruptedWork: recoverInterruptedWork,
                onSnapshot: onSnapshot, onHeartbeat: onHeartbeat,
                onUnexpectedTermination: { onUnexpectedTermination($0, $1, $2) },
                onModel: onModel, onActivity: onActivity, makeConnection: { try connect() })
        case .codex:
            return CodexAgentProcess(agent: agent, executableURL: executableURL, workspaceURL: workspaceURL,
                extendedAccess: extendedAccess, appsEnabled: appsEnabled, onBedrock: onBedrock, recoverInterruptedWork: recoverInterruptedWork,
                onSnapshot: onSnapshot, onHeartbeat: onHeartbeat,
                onUnexpectedTermination: { onUnexpectedTermination($0, $1, $2) },
                onModel: onModel, onActivity: onActivity, makeConnection: { try connect() })
        case .antigravity:
            return AntigravityAgentProcess(agent: agent, executableURL: executableURL, workspaceURL: workspaceURL,
                extendedAccess: extendedAccess, recoverInterruptedWork: recoverInterruptedWork,
                onSnapshot: onSnapshot, onHeartbeat: onHeartbeat,
                onUnexpectedTermination: { onUnexpectedTermination($0, $1, $2) },
                onModel: onModel, onActivity: onActivity, makeConnection: { try connect() })
        case .claudeCode:
            return ClaudeAgentProcess(agent: agent, executableURL: executableURL, workspaceURL: workspaceURL,
                extendedAccess: extendedAccess, appsEnabled: appsEnabled, recoverInterruptedWork: recoverInterruptedWork,
                onSnapshot: onSnapshot, onHeartbeat: onHeartbeat,
                onUnexpectedTermination: { onUnexpectedTermination($0, $1, $2) },
                onModel: onModel, onActivity: onActivity, makeConnection: { try connect() })
        }
    }
}

extension AgentRuntimeProcess {
    /// A bot sets its own status line while it runs; that is not a change to how it runs.
    func runs(_ agent: AgentRecord) -> Bool {
        var started = configuration
        started.status = agent.status
        return started == agent
    }
}
