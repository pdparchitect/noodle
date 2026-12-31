// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation
import NoodleCore
import ProductIdentity

private let noodleAppVersion = Bundle.main.object(
    forInfoDictionaryKey: "CFBundleShortVersionString"
) as? String ?? "development"

@MainActor
public final class CodexAgentProcess: AgentRuntimeProcess {
    private enum RequestPurpose {
        case initialize
        case startThread
        case resumeThread
        case setThreadName
        case startTurn(AgentWakeReason)
        case steerTurn(UUID, String)
        case interruptTurn(String)
        case startVoiceCall
        case voiceCall
        case sessionCleanup(CodexThreadDeletion.Step)
    }

    /// A cleanup of old threads running on one connection.
    private struct SessionCleanup {
        let connection: UUID
        var deletion: CodexThreadDeletion
        let completion: @MainActor () -> Void
    }

    private struct PersistedState: Codable {
        let version: Int
        let threadID: String
        var needsHistoryRecovery: Bool? = nil
        /// Whether the thread was made on Bedrock. Codex keeps a thread on its model provider and refuses to move it.
        var bedrock: Bool? = nil
    }

    public let configuration: AgentRecord
    private let executableURL: URL
    private let workspaceURL: URL
    private let extendedAccess: Bool
    private let appsEnabled: Bool
    /// On Bedrock, Codex knows the bot's model by its Bedrock name.
    private let onBedrock: Bool
    private var requestedModel: String? { configuration.modelIdentifier.map { onBedrock ? BedrockLogin.codexModel($0) : $0 } }
    private var connectionID: UUID?
    private let sleep: @MainActor (Duration) async throws -> Void
    private let now: @MainActor () -> Date
    private let makeConnection: @MainActor () throws -> any HarnessRuntimeConnection
    private var hostConnection: (any HarnessRuntimeConnection)?
    private let shutdown = RuntimeShutdown()
    private var hostRunning = false
    private var hostPID: Int32?
    private let onSnapshot: @MainActor (AgentRuntimeSnapshot) -> Void
    private let onHeartbeat: @MainActor () -> Void
    private let onModel: ModelReport
    private let onActivity: @MainActor ([String: Any]) -> Void
    private let onUnexpectedTermination: @MainActor (CodexAgentProcess, String, Bool) -> Void
    private let stateURL: URL
    private var turnRecovery: AgentTurnRecovery
    private let handoff: HarnessHandoff

    private var nextRequestID = 1
    private var purposes: [Int: RequestPurpose] = [:]
    private var threadID: String?
    private var needsHistoryRecovery = false
    private var turnIsActive = false
    private var activeTurnID: String?
    private var interruptingTurnID: String?
    private var finishedTurnID: String?
    private var threadModel: String?
    // Codex reroutes one turn. Its last usage can still arrive during the next turn.
    private var turnModel: String?
    private var finishedTurnModel: String?
    private var runningModel: String? { turnModel ?? threadModel }
    private var subagentRoutes: [String: (turn: String, model: String)] = [:]
    /// The model of each subagent thread started from this bot's thread, or from one of those, as Codex announced it.
    private var subagentModels: [String: String] = [:]
    private var earlyReroute: [String: Any]?
    private var earlyTurnCompletion: [String: Any]?
    private var earlyTurnError: [String: Any]?
    private var turnErrorDetail: String?
    private var reconnectingSince: Date?
    /// Whether the active turn's error said the model service was too busy to answer.
    private var turnWasBusy = false
    /// The account is out of usage: the bot waits for Kick or another harness instead of starting turns that fail again.
    private var usageLimited = false
    /// When the account's used-up limit resets, from its last rate limit report.
    private var usageResetsAt: Date?
    /// A turn the model service was too busy for, waiting to be tried again.
    private var busyRetry: Task<Void, Never>?
    private var busyRetries = 0
    private static let busyRetryDelays: [Duration] = [.seconds(30), .seconds(120), .seconds(300)]
    private var steeringNotificationID: UUID?
    private var startupTimeout: Task<Void, Never>?
    private var steeringTimeout: Task<Void, Never>?
    private var notifications = PendingAgentNotification()
    private var notificationPending: Bool { notifications.isPending }
    private var recoveryPending: Bool
    private var intentionallyStopped = false
    private var terminationReported = false
    private var lastErrorText: String?
    /// A call asked for while Codex is still starting, placed once its thread is open.
    private var pendingVoiceCall: [String: Any]?
    private var voiceCallEvents: (@MainActor (VoiceCallEvent) -> Void)?
    /// A spoken request is answered by the turn it starts or joins; only that answer is read aloud.
    private var spokenTurnID: String?
    private var spokenRequestPending = false
    private var lastAgentMessage: String?
    private var sessionCleanup: SessionCleanup?
    private lazy var trace = RuntimeTrace(agentID: configuration.id, provider: .codex, workspace: workspaceURL)

    public private(set) var snapshot: AgentRuntimeSnapshot

    init(
        agent: AgentRecord,
        executableURL: URL,
        workspaceURL: URL,
        extendedAccess: Bool,
        appsEnabled: Bool = false,
        onBedrock: Bool = false,
        recoverInterruptedWork: Bool,
        onSnapshot: @escaping @MainActor (AgentRuntimeSnapshot) -> Void,
        onHeartbeat: @escaping @MainActor () -> Void,
        onUnexpectedTermination: @escaping @MainActor (CodexAgentProcess, String, Bool) -> Void,
        onModel: @escaping ModelReport = { _, _ in },
        onActivity: @escaping @MainActor ([String: Any]) -> Void = { _ in },
        makeConnection: @escaping @MainActor () throws -> any HarnessRuntimeConnection = { try ExtendedAgentConnection() },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.makeConnection = makeConnection
        self.sleep = sleep
        self.now = now
        configuration = agent
        self.executableURL = executableURL
        self.workspaceURL = workspaceURL
        self.extendedAccess = extendedAccess
        self.appsEnabled = appsEnabled
        self.onBedrock = onBedrock
        self.onSnapshot = onSnapshot
        self.onHeartbeat = onHeartbeat
        self.onModel = onModel
        self.onActivity = onActivity
        self.onUnexpectedTermination = onUnexpectedTermination
        stateURL = AgentStorageLayout(workspace: workspaceURL).sessionState(provider: .codex, extendedAccess: extendedAccess)
        turnRecovery = AgentTurnRecovery(sessionStateURL: stateURL)
        handoff = HarnessHandoff(sessionStateURL: stateURL, workspace: workspaceURL)
        recoveryPending = recoverInterruptedWork || turnRecovery.hasUnfinishedTurn
        snapshot = AgentRuntimeSnapshot(agentID: agent.id, phase: .offline, detail: "Not started")
        let state = Self.loadState(from: stateURL)
        threadID = state?.version == Self.runtimeVersion ? state?.threadID : nil
        needsHistoryRecovery = state?.needsHistoryRecovery ?? false
        // A login moved to or from Bedrock gets a new thread, which picks up the conversation from its history.
        if threadID != nil, state?.bedrock ?? false != onBedrock {
            threadID = nil
            needsHistoryRecovery = true
        }
    }

    public func start() {
        guard hostConnection == nil, !shutdown.isPending else { return }
        intentionallyStopped = false
        terminationReported = false
        lastErrorText = nil
        update(.starting, "Starting Codex")
        trace.runtimeStarting()

        do {
            let connectionID = UUID()
            self.connectionID = connectionID
            let outputReader = JSONLineReader { [weak self] message in
                Task { @MainActor in
                    guard let self, self.connectionID == connectionID else { return }
                    self.handle(message)
                }
            }
            let connection = try makeConnection()
            hostConnection = connection
            connection.onData = { [weak self] data, isError in
                Task { @MainActor in
                    guard let self, self.connectionID == connectionID, !self.intentionallyStopped else { return }
                    if isError { self.lastErrorText = String(decoding: data, as: UTF8.self) }
                    else { outputReader.receive(data) }
                }
            }
            connection.onExit = { [weak self] status in Task { @MainActor in guard let self, self.connectionID == connectionID else { return }; self.didTerminate(status: status) } }
            connection.onFailure = { [weak self] detail in
                Task { @MainActor in guard let self, self.connectionID == connectionID else { return }; self.reportUnexpectedTermination(detail) }
            }
            hostRunning = true
            startupTimeout = Task { [weak self] in
                try? await self?.sleep(.seconds(60))
                guard let self, !Task.isCancelled, self.connectionID == connectionID else { return }
                self.reportUnexpectedTermination("Codex session startup timed out")
            }
            let started: (Int32, String?) -> Void = { [weak self] pid, error in
                Task { @MainActor in
                    guard let self, self.connectionID == connectionID, !self.intentionallyStopped else { return }
                    if let error {
                        // A start refused for want of a login waits for sign-in, as Claude Code's does.
                        if RestrictedHarnessStorage.isMissingLogin(error) { self.pauseForSignIn(error) } else { self.reportUnexpectedTermination(error) }
                        return
                    }
                    self.hostPID = pid
                    do { try self.initialize() }
                    catch { self.reportUnexpectedTermination(error.localizedDescription) }
                }
            }
            connection.startHarness(provider: .codex, agentID: configuration.id, executablePath: executableURL.path,
                                    extendedAccess: extendedAccess, appsEnabled: appsEnabled, sessionID: nil, resumeSession: false,
                                    modelIdentifier: nil, effortIdentifier: nil, reply: started)
        } catch { reportUnexpectedTermination(error.localizedDescription) }
    }

    private func initialize() throws {
        try request(.initialize, method: "initialize", params: [
            "clientInfo": ["name": "noodle", "title": "Noodle", "version": noodleAppVersion],
            "capabilities": ["experimentalApi": true]
        ])
    }

    public func stop(completion: @escaping (Bool) -> Void = { _ in }) {
        trace.finish(.runtimeStopped)
        connectionID = nil
        startupTimeout?.cancel()
        intentionallyStopped = true
        terminationReported = true
        let connection = hostConnection
        hostRunning = false
        hostConnection = nil
        purposes.removeAll()
        turnIsActive = false
        activeTurnID = nil
        earlyReroute = nil
        earlyTurnCompletion = nil
        earlyTurnError = nil
        turnErrorDetail = nil
        reconnectingSince = nil
        steeringNotificationID = nil
        steeringTimeout?.cancel()
        cancelBusyRetry()
        busyRetries = 0
        notifications.take()
        endVoiceCallLocally("The bot stopped.")
        update(.offline, "Stopped")
        shutdown.stop(connection, completion: completion)
    }

    @discardableResult
    public func notify(immediately: Bool = false) -> UUID {
        RuntimeDiagnostics.notificationQueued(agentID: configuration.id, coalesced: notificationPending)
        let notificationID = notifications.enqueue(immediately: immediately)
        if hostConnection == nil { start() }
        sendPendingNotificationIfPossible()
        return notificationID
    }

    public func promoteNotification(_ id: UUID) {
        notifications.promote(id)
        sendPendingNotificationIfPossible()
    }

    public func cancelTurn() -> Bool {
        guard turnIsActive, let threadID, let activeTurnID else { return false }
        if interruptingTurnID != activeTurnID {
            do {
                try request(.interruptTurn(activeTurnID), method: "turn/interrupt",
                            params: ["threadId": threadID, "turnId": activeTurnID])
                interruptingTurnID = activeTurnID
            } catch { return false }
        }
        notifications.take()
        steeringTimeout?.cancel()
        steeringNotificationID = nil
        return true
    }

    public var canReceiveHeartbeat: Bool {
        hostRunning && snapshot.phase == .ready
            && !turnIsActive && !notificationPending && steeringNotificationID == nil && threadID != nil
            && voiceCallEvents == nil && busyRetry == nil
    }

    public var isAlive: Bool { hostRunning }

    public var hasInterruptedWork: Bool {
        recoveryPending || turnIsActive || notificationPending || steeringNotificationID != nil || turnRecovery.hasUnfinishedTurn
            || busyRetry != nil
    }

    public func heartbeat() {
        guard canReceiveHeartbeat else { return }
        startTurn(reason: .heartbeat)
    }

    public func wake() {
        guard canReceiveHeartbeat else { return }
        startTurn(reason: .wake)
    }

    public func organize() {
        guard canReceiveHeartbeat else { return }
        startTurn(reason: .organize)
    }

    public func cleanUpSessions(before cutoff: Date, completion: @escaping @MainActor () -> Void) -> Bool {
        // An unrestricted bot's Codex keeps its threads in the person's own Codex home, which stays theirs.
        guard !extendedAccess else { completion(); return true }
        if let stale = sessionCleanup, stale.connection != connectionID {
            sessionCleanup = nil
            stale.completion()
        }
        guard canReceiveHeartbeat, sessionCleanup == nil, let connectionID else { return false }
        guard let deletion = CodexThreadDeletion(workspace: workspaceURL, before: cutoff, keeping: Set([threadID?.lowercased()].compactMap { $0 }))
        else { completion(); return true }
        sessionCleanup = SessionCleanup(connection: connectionID, deletion: deletion, completion: completion)
        continueSessionCleanup()
        return true
    }

    private func continueSessionCleanup(after step: CodexThreadDeletion.Step? = nil, succeeded: Bool = false) {
        guard var cleanup = sessionCleanup else { return }
        if let step { cleanup.deletion.answered(step, succeeded: succeeded) }
        guard let next = cleanup.deletion.next() else {
            sessionCleanup = nil
            cleanup.completion()
            return
        }
        sessionCleanup = cleanup
        do { try request(.sessionCleanup(next.step), method: next.method, params: next.params) }
        catch {
            sessionCleanup = nil
            cleanup.completion()
        }
    }

    private func didTerminate(status: Int32) {
        reportUnexpectedTermination(lastErrorText ?? "Codex exited with status \(status)")
    }

    /// Waits for sign-in, in the host's words, which say how to sign in where it runs; the runtime retries the bot
    /// once its login works, rather than counting it broken.
    private func pauseForSignIn(_ detail: String) {
        guard !intentionallyStopped, !terminationReported else { return }
        trace.finish(.runtimeFailed)
        connectionID = nil
        startupTimeout?.cancel()
        hostRunning = false
        hostConnection?.invalidate()
        hostConnection = nil
        purposes.removeAll()
        update(.failed, detail, failure: .authenticationRequired)
    }

    private func reportUnexpectedTermination(_ detail: String) {
        let detail = HarnessVersionPolicy.startupIssue(provider: .codex, text: detail) ?? detail
        guard !intentionallyStopped, !terminationReported else { return }
        trace.finish(.runtimeDisconnected)
        connectionID = nil
        startupTimeout?.cancel()
        terminationReported = true
        steeringTimeout?.cancel()
        let needsRecovery = hasInterruptedWork
        hostRunning = false
        hostConnection?.invalidate()
        hostConnection = nil
        purposes.removeAll()
        turnIsActive = false
        endVoiceCallLocally(detail)
        fail(detail)
        onUnexpectedTermination(self, detail, needsRecovery)
    }

    private func handle(_ message: [String: Any]) {
        guard !intentionallyStopped, hostRunning else { return }
        if let request = CodexRuntimeRequest(message: message) {
            let isCurrent = request.params["threadId"] as? String == threadID
                && (request.turnID == nil || (turnIsActive && (activeTurnID == nil || request.turnID == activeTurnID)))
            do { try send(request.response(extendedAccess: extendedAccess, isCurrent: isCurrent)) }
            catch { fail(error.localizedDescription) }
            return
        }
        if message["method"] == nil, let id = Self.integerID(message["id"]),
           let purpose = purposes.removeValue(forKey: id) {
            if let error = message["error"] as? [String: Any] {
                if case .interruptTurn(let turnID) = purpose {
                    if interruptingTurnID == turnID { interruptingTurnID = nil }
                    return
                }
                if case .steerTurn(let notificationID, _) = purpose {
                    guard steeringNotificationID == notificationID else { return }
                    steeringTimeout?.cancel()
                    steeringNotificationID = nil
                    notifications.restore(notificationID)
                    trace.record(.inboxSteerRejected)
                    sendPendingNotificationIfPossible()
                    return
                }
                if case .resumeThread = purpose {
                    threadID = nil
                    needsHistoryRecovery = true
                    recoveryPending = true
                    // Keep the old pointer until a new private thread is saved.
                    openThread()
                    return
                }
                switch purpose {
                case .startVoiceCall, .voiceCall:
                    endVoiceCallLocally(error["message"] as? String ?? "The call could not continue.")
                    return
                case .sessionCleanup(let step):
                    continueSessionCleanup(after: step, succeeded: false)
                    return
                default: break
                }
                if case .setThreadName = purpose {
                    // Naming is presentational. An older Codex installation that
                    // does not support it must not keep the bot from running.
                    finishOpeningThread()
                    return
                }
                fail(error["message"] as? String ?? "Codex request failed")
                return
            }
            let result = message["result"] as? [String: Any] ?? [:]
            switch purpose {
            case .initialize:
                try? sendNotification(method: "initialized", params: [:])
                openThread()
            case .startThread, .resumeThread:
                guard let thread = result["thread"] as? [String: Any],
                      let id = thread["id"] as? String else {
                    fail("Codex did not return a thread identifier")
                    return
                }
                threadID = id
                threadModel = result["model"] as? String
                turnModel = nil
                finishedTurnID = nil
                finishedTurnModel = nil
                subagentRoutes.removeAll()
                onModel(runningModel, nil)
                guard saveState(threadID: id) else { startupTimeout?.cancel(); return }
                setThreadName(id)
            case .setThreadName:
                finishOpeningThread()
            case .startTurn(let reason):
                guard let turn = result["turn"] as? [String: Any], let id = turn["id"] as? String else {
                    fail("Codex did not return a turn identifier")
                    return
                }
                needsHistoryRecovery = false
                if let threadID, !saveState(threadID: threadID) { return }
                activeTurnID = id
                if spokenRequestPending { spokenTurnID = id; spokenRequestPending = false }
                trace.record(.turnAccepted)
                turnIsActive = true
                update(.working, snapshot.detail)
                if reason.isScheduled { onHeartbeat() }
                if let route = earlyReroute {
                    earlyReroute = nil
                    handle(route)
                }
                if let error = earlyTurnError {
                    earlyTurnError = nil
                    handle(error)
                }
                if let completion = earlyTurnCompletion {
                    earlyTurnCompletion = nil
                    handle(completion)
                }
                sendPendingNotificationIfPossible()
            case .startVoiceCall, .voiceCall:
                break
            case .sessionCleanup(let step):
                continueSessionCleanup(after: step, succeeded: true)
            case .interruptTurn:
                break
            case .steerTurn(let notificationID, let expectedTurnID):
                guard steeringNotificationID == notificationID else { return }
                steeringTimeout?.cancel()
                steeringNotificationID = nil
                if result["turnId"] as? String != expectedTurnID {
                    notifications.restore(notificationID)
                    trace.record(.inboxSteerRejected)
                }
                sendPendingNotificationIfPossible()
            }
            return
        }

        guard let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any]
        if method.hasPrefix("thread/realtime/") {
            handleVoiceCall(method, params ?? [:])
            return
        }
        // Account limits belong to no thread or turn; the latest one is what Settings shows.
        if method == "account/rateLimits/updated", let params {
            if let limits = params["rateLimits"] as? [String: Any], limits["limitId"] as? String ?? "codex" == "codex",
               let usage = SubscriptionUsage.codex(limits, at: now()) {
                usageResetsAt = usage.windows.filter { ($0.usedPercent ?? 0) >= 100 }.compactMap(\.resetsAt).max()
            }
            onActivity(["method": method, "params": params])
            return
        }
        if method == "turn/started", !turnIsActive, voiceCallEvents != nil,
           params?["threadId"] as? String == threadID,
           let id = (params?["turn"] as? [String: Any])?["id"] as? String {
            // Only the call starts turns Noodle did not ask for. Track it so inbox
            // notifications steer into it instead of racing it.
            try? turnRecovery.begin()
            turnIsActive = true
            activeTurnID = id
            spokenTurnID = id
            spokenRequestPending = false
            lastAgentMessage = nil
            update(.working, "Answering on a call")
            return
        }
        if method == "item/completed", let activeTurnID, params?["turnId"] as? String == activeTurnID,
           params?["threadId"] as? String == threadID,
           let item = params?["item"] as? [String: Any], item["type"] as? String == "agentMessage",
           let text = item["text"] as? String {
            lastAgentMessage = text
        }
        if method.hasPrefix("item/"), turnIsActive,
           let params = message["params"] as? [String: Any],
           params["threadId"] as? String == threadID,
           let reportedTurn = params["turnId"] as? String,
           activeTurnID == nil || reportedTurn == activeTurnID {
            onActivity(message)
        }
        if method == "thread/started", let thread = params?["thread"] as? [String: Any], let id = thread["id"] as? String,
           let parent = thread["parentThreadId"] as? String, parent == threadID || subagentModels[parent] != nil {
            subagentModels[id] = thread["model"] as? String ?? threadModel ?? ""
        }
        if method == "model/rerouted", let params, let thread = params["threadId"] as? String,
           let turn = params["turnId"] as? String, let model = params["toModel"] as? String,
           FxProtocol.validIdentifier(model) {
            if thread == threadID, turnIsActive, turn == activeTurnID {
                turnModel = model
                onModel(runningModel, params["reason"] as? String)
            } else if thread == threadID, turn == finishedTurnID {
                finishedTurnModel = model
            } else if thread == threadID, turnIsActive, activeTurnID == nil {
                earlyReroute = message
            } else if subagentModels[thread] != nil {
                subagentRoutes[thread] = (turn, model)
            }
            return
        }
        // The last call's usage may arrive after its turn has completed. A subagent's calls are the bot's too, in
        // turns of their own.
        if method == "thread/tokenUsage/updated", var params = message["params"] as? [String: Any],
           let thread = params["threadId"] as? String {
            if thread == threadID, let reportedTurn = params["turnId"] as? String,
               reportedTurn == activeTurnID || reportedTurn == finishedTurnID {
                params["model"] = reportedTurn == activeTurnID ? runningModel : finishedTurnModel
                onActivity(["method": method, "params": params])
            } else if let model = subagentModels[thread] {
                if let route = subagentRoutes[thread], route.turn == params["turnId"] as? String {
                    params["model"] = route.model
                } else { params["model"] = model }
                onActivity(["method": method, "params": params])
            }
        }
        if method == "error" {
            guard turnIsActive, let params = message["params"] as? [String: Any],
                  params["threadId"] as? String == threadID,
                  params["turnId"] is String,
                  let error = params["error"] as? [String: Any],
                  let willRetry = params["willRetry"] as? Bool else { return }
            guard let activeTurnID else {
                earlyTurnError = message
                return
            }
            guard params["turnId"] as? String == activeTurnID else { return }
            let detail = Self.turnErrorDescription(error, willRetry: willRetry)
            turnWasBusy = turnWasBusy || Self.isBusyError(error)
            if turnErrorDetail != detail { trace.record(willRetry ? .turnRetrying : .turnError) }
            turnErrorDetail = detail
            // A retry notification does not finish the turn. Keep its recovery
            // marker and queued messages until Codex reports actual completion.
            if willRetry && Self.isConnectionError(error) {
                if reconnectingSince == nil { reconnectingSince = now() }
                update(.working, "Reconnecting…")
            } else if !willRetry, Self.isUsageLimitError(error) {
                reconnectingSince = nil
                usageLimited = true
                update(.failed, Self.usageLimitDetail, failure: .usageLimit)
            } else {
                reconnectingSince = nil
                update(.failed, detail)
            }
            return
        }
        if ["item/started", "item/completed", "item/agentMessage/delta",
            "item/reasoning/textDelta", "item/reasoning/summaryTextDelta"].contains(method),
           turnIsActive, let activeTurnID, let params = message["params"] as? [String: Any],
           params["threadId"] as? String == threadID, params["turnId"] as? String == activeTurnID {
            trace.outputObserved()
            if turnErrorDetail != nil {
                turnErrorDetail = nil
                reconnectingSince = nil
                update(.working, "Codex is responding again")
                sendPendingNotificationIfPossible()
            }
        }
        if method == "turn/completed" {
            guard turnIsActive else { return }
            if let reportedThread = (message["params"] as? [String: Any])?["threadId"] as? String,
               reportedThread != threadID { return }
            let reportedTurn = ((message["params"] as? [String: Any])?["turn"] as? [String: Any])?["id"] as? String
            guard let activeTurnID else {
                earlyTurnCompletion = message
                return
            }
            guard reportedTurn == activeTurnID else { return }
            do { try turnRecovery.finish() }
            catch {
                fail("Could not record finished Codex work: \(error.localizedDescription)")
                return
            }
            turnIsActive = false
            finishedTurnID = activeTurnID
            finishedTurnModel = runningModel
            clearRoute()
            speakAnswer(of: activeTurnID)
            self.activeTurnID = nil
            interruptingTurnID = nil
            turnErrorDetail = nil
            reconnectingSince = nil
            let params = message["params"] as? [String: Any]
            let turn = params?["turn"] as? [String: Any]
            let status = turn?["status"] as? String
            let outcome: RuntimeDiagnostics.Event = switch status {
            case "completed": .turnCompleted
            case "failed": .turnFailed
            case "interrupted": .turnInterrupted
            default: .turnEndedUnknown
            }
            trace.finish(outcome)
            let error = turn?["error"] as? [String: Any]
            if usageLimited || status == "failed" && error.map(Self.isUsageLimitError) == true {
                busyRetries = 0
                usageLimited = true
                update(.failed, Self.usageLimitDetail, failure: .usageLimit)
                return
            }
            // The person's message was read before the service turned the turn away,
            // so no later wake would answer it: try the work again after a while.
            if status == "failed", turnWasBusy || error.map(Self.isBusyError) == true,
               busyRetries < Self.busyRetryDelays.count {
                scheduleBusyRetry(after: Self.busyRetryDelays[busyRetries])
                busyRetries += 1
                update(.ready, "The Codex model service is busy. Trying again shortly.")
                sendPendingNotificationIfPossible()
                return
            }
            busyRetries = 0
            // Codex stays running after a failed turn, so the next message or
            // heartbeat tries again; only the error is left showing.
            update(.ready, status == "failed"
                ? Self.serviceErrorMessage(error?["message"] as? String) ?? "Codex turn failed" : "Codex ready")
            sendPendingNotificationIfPossible()
        }
    }

    private func setThreadName(_ threadID: String) {
        let botName = configuration.displayName
            .split(whereSeparator: \Character.isWhitespace)
            .joined(separator: " ")
        let name = botName.isEmpty ? "\(ProductIdentity.current.name) · Bot" : "\(ProductIdentity.current.name) · \(botName)"
        do {
            try request(
                .setThreadName,
                method: "thread/name/set",
                params: ["threadId": threadID, "name": name]
            )
        } catch {
            finishOpeningThread()
        }
    }

    private static func isBusyError(_ error: [String: Any]) -> Bool {
        ["serverOverloaded", "rateLimitExceeded"].contains(error["codexErrorInfo"] as? String)
    }

    /// The account's plan is used up; unlike a busy service, trying again soon cannot help.
    private static func isUsageLimitError(_ error: [String: Any]) -> Bool {
        ["usageLimitExceeded", "sessionBudgetExceeded"].contains(error["codexErrorInfo"] as? String)
    }

    private static let usageLimitDetail = "Codex's usage limit has been reached. The bot resumes by itself once usage is available again. Unfinished work is preserved."

    private func scheduleBusyRetry(after delay: Duration) {
        busyRetry = Task { [weak self] in
            do { try await self?.sleep(delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.busyRetry = nil
            guard self.hostRunning, !self.turnIsActive, self.snapshot.phase == .ready else { return }
            self.startTurn(reason: .runtimeRecovered)
        }
    }

    private func cancelBusyRetry() {
        busyRetry?.cancel()
        busyRetry = nil
    }

    private static func isConnectionError(_ error: [String: Any]) -> Bool {
        let variants = error["codexErrorInfo"] as? [String: Any] ?? [:]
        return ["httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected",
                "responseTooManyFailedAttempts"].contains { variants[$0] != nil }
    }

    private static func turnErrorDescription(_ error: [String: Any], willRetry: Bool) -> String {
        let info = error["codexErrorInfo"]
        let summary: String
        if isConnectionError(error) {
            summary = "Codex could not maintain its connection to the model service."
        } else {
            summary = switch info as? String {
            case "unauthorized": "Codex sign-in was rejected."
            case "usageLimitExceeded", "sessionBudgetExceeded": "Codex reached its usage limit."
            case "rateLimitExceeded", "serverOverloaded": "The Codex model service is busy."
            case "contextWindowExceeded": "The Codex conversation exceeded its context limit."
            case "sandboxError": "Codex reported a sandbox error."
            default: "Codex reported a turn error."
            }
        }
        return summary + (willRetry ? " Retrying automatically; use Kick to restart if it persists." : " Use Kick to retry.")
    }

    private func finishOpeningThread() {
        startupTimeout?.cancel()
        update(.ready, "Codex ready")
        placePendingVoiceCall()
        if recoveryPending {
            recoveryPending = false
            startTurn(reason: .runtimeRecovered)
            return
        }
        sendPendingNotificationIfPossible()
    }

    private func openThread() {
        var params: [String: Any] = [
            "cwd": workspaceURL.path,
            "approvalPolicy": extendedAccess ? "on-request" : "never",
            // Turns a voice call starts get no sandboxPolicy and fall back to this
            // mode. Inside the app sandbox Codex cannot apply its own, so leave
            // the app sandbox as the only one, as externalSandbox turns do.
            "sandbox": extendedAccess ? "workspace-write" : "danger-full-access",
            "serviceName": "noodle",
            // Given once for the thread, so no message carries it.
            "developerInstructions": MessengerDocumentation.sessionInstructions
        ]
        if let model = requestedModel { params["model"] = model }

        do {
            if let threadID {
                params["threadId"] = threadID
                try request(.resumeThread, method: "thread/resume", params: params)
            } else {
                try request(.startThread, method: "thread/start", params: params)
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func sendPendingNotificationIfPossible() {
        guard notificationPending, steeringNotificationID == nil, let threadID else { return }
        if turnIsActive {
            guard interruptingTurnID == nil, notifications.isImmediate, snapshot.phase == .working, reconnectingSince == nil, let activeTurnID,
                  let notificationID = notifications.take() else { return }
            steeringNotificationID = notificationID
            do {
                try request(.steerTurn(notificationID, activeTurnID), method: "turn/steer", params: [
                    "threadId": threadID, "expectedTurnId": activeTurnID,
                    "input": [["type": "text", "text": AgentWakeReason.inboxChanged.eventText]]
                ])
                trace.record(.inboxSteerSubmitted)
                steeringTimeout = Task { [weak self] in
                    do { try await self?.sleep(.seconds(10)) } catch { return }
                    guard let self, self.steeringNotificationID == notificationID else { return }
                    self.reportUnexpectedTermination("Codex did not acknowledge message steering.")
                }
            } catch {
                steeringNotificationID = nil
                notifications.restore(notificationID)
                reportUnexpectedTermination(error.localizedDescription)
            }
            return
        }
        guard snapshot.phase == .ready else { return }
        notifications.take()
        // A new message during a busy retry's wait starts the retry now; it checks the inbox first.
        startTurn(reason: busyRetry == nil ? .inboxChanged : .runtimeRecovered)
    }

    private func clearRoute() {
        guard turnModel != nil else { return }
        turnModel = nil
        onModel(runningModel, nil)
    }

    private func startTurn(reason: AgentWakeReason) {
        guard let threadID else { return }
        activeTurnID = nil
        interruptingTurnID = nil
        spokenTurnID = nil
        lastAgentMessage = nil
        clearRoute()
        earlyReroute = nil
        earlyTurnCompletion = nil
        earlyTurnError = nil
        turnErrorDetail = nil
        turnWasBusy = false
        usageLimited = false
        cancelBusyRetry()
        reconnectingSince = nil
        trace.begin(reason: reason)
        let policy: [String: Any] = extendedAccess ? [
            "type": "workspaceWrite",
            "writableRoots": [workspaceURL.path],
            "networkAccess": false
        ] : ["type": "externalSandbox", "networkAccess": "restricted"]
        var params: [String: Any] = [
            "threadId": threadID,
            "input": [[
                "type": "text",
                "text": reason.eventText + handoff.context(recoveringHistory: needsHistoryRecovery)
            ]],
            "cwd": workspaceURL.path,
            "approvalPolicy": extendedAccess ? "on-request" : "never",
            "sandboxPolicy": policy
        ]
        if let model = requestedModel { params["model"] = model }
        if let effort = configuration.reasoningEffort { params["effort"] = effort }

        do {
            try turnRecovery.begin()
            try request(.startTurn(reason), method: "turn/start", params: params)
            handoff.clear()
            trace.record(.wakeSubmitted)
            turnIsActive = true
            update(.working, reason.activityDetail)
        } catch {
            if reason == .inboxChanged { notifications.enqueue() }
            fail(error.localizedDescription)
        }
    }

    public func startVoiceCall(_ request: VoiceCallRequest, events: @escaping @MainActor (VoiceCallEvent) -> Void) throws {
        guard voiceCallEvents == nil, hostConnection != nil else { throw VoiceCallUnavailable() }
        var params: [String: Any] = [
            "outputModality": "audio",
            "version": "v3",
            // Noodle reads out only answers to spoken requests, never its own inbox turns.
            "clientManagedHandoffs": true,
            "transport": ["type": "webrtc", "sdp": request.offer],
            "realtimeStartInstructions": VoiceCallDocumentation.startInstructions(
                conversationID: request.conversationID, personName: request.personName,
                answeredCallReason: request.answeredCallReason),
            "realtimeEndInstructions": VoiceCallDocumentation.endInstructions,
            // Added to Codex's own voice prompt, which would otherwise have it introduce itself as Codex.
            "initialItems": (request.identity.map { [["role": "developer", "text": VoiceCallDocumentation.identity($0)]] } ?? [])
                + request.recentLines.map { ["role": $0.speaker == .person ? "user" : "assistant", "text": $0.text] }
        ]
        if let voice = request.voice { params["voice"] = voice }
        voiceCallEvents = events
        spokenRequestPending = false
        pendingVoiceCall = params
        placePendingVoiceCall()
    }

    private func placePendingVoiceCall() {
        guard var params = pendingVoiceCall, let threadID, snapshot.phase == .ready || snapshot.phase == .working else { return }
        pendingVoiceCall = nil
        params["threadId"] = threadID
        do { try request(.startVoiceCall, method: "thread/realtime/start", params: params) }
        catch { endVoiceCallLocally(error.localizedDescription) }
    }

    public func sendToVoiceCall(_ text: String) {
        guard voiceCallEvents != nil, let threadID else { return }
        try? request(.voiceCall, method: "thread/realtime/appendText", params: ["threadId": threadID, "text": text])
    }

    public func endVoiceCall() {
        guard voiceCallEvents != nil, let threadID else { return }
        voiceCallEvents = nil
        spokenRequestPending = false
        // Hung up before Codex was ready: nothing was placed to stop.
        if pendingVoiceCall != nil { pendingVoiceCall = nil; return }
        try? request(.voiceCall, method: "thread/realtime/stop", params: ["threadId": threadID])
    }

    private func endVoiceCallLocally(_ detail: String?) {
        pendingVoiceCall = nil
        guard let events = voiceCallEvents else { return }
        voiceCallEvents = nil
        spokenRequestPending = false
        events(.ended(detail))
    }

    private func handleVoiceCall(_ method: String, _ params: [String: Any]) {
        guard let events = voiceCallEvents, params["threadId"] as? String == threadID else { return }
        switch method {
        case "thread/realtime/sdp":
            if let sdp = params["sdp"] as? String { events(.answer(sdp)) }
        case "thread/realtime/started":
            events(.started)
        case "thread/realtime/transcript/done":
            let text = (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            switch params["role"] as? String {
            case "user": events(.line(.init(.person, text)))
            case "assistant": events(.line(.init(.bot, text)))
            default: break
            }
        case "thread/realtime/itemAdded":
            // A handoff joins the running turn, or starts the next one.
            guard (params["item"] as? [String: Any])?["handoff_id"] != nil else { return }
            if turnIsActive, let activeTurnID { spokenTurnID = activeTurnID } else { spokenRequestPending = true }
        case "thread/realtime/error":
            endVoiceCallLocally(Self.serviceErrorMessage(params["message"] as? String) ?? "The call failed.")
        case "thread/realtime/closed":
            endVoiceCallLocally(nil)
        default:
            break
        }
    }

    /// Model service errors can arrive as their raw JSON body.
    private static func serviceErrorMessage(_ text: String?) -> String? {
        guard let text else { return nil }
        let body = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        return (body?["error"] as? [String: Any])?["message"] as? String ?? text
    }

    private func speakAnswer(of turnID: String) {
        defer { spokenTurnID = nil; lastAgentMessage = nil }
        guard voiceCallEvents != nil, spokenTurnID == turnID, let threadID,
              let answer = lastAgentMessage?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let text = answer.hasPrefix("[FINAL]")
            ? String(answer.dropFirst("[FINAL]".count)).trimmingCharacters(in: .whitespaces) : answer
        guard !text.isEmpty else { return }
        try? request(.voiceCall, method: "thread/realtime/appendSpeech", params: ["threadId": threadID, "text": text])
    }

    private func request(_ purpose: RequestPurpose, method: String, params: [String: Any]) throws {
        let id = nextRequestID
        nextRequestID += 1
        purposes[id] = purpose
        try send(["method": method, "id": id, "params": params])
    }

    private func sendNotification(method: String, params: [String: Any]) throws {
        try send(["method": method, "params": params])
    }

    private func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let hostConnection else { throw CocoaError(.fileNoSuchFile) }
        hostConnection.write(data + Data([0x0A]))
    }

    private func saveState(threadID: String) -> Bool {
        do {
            let directory = stateURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try AtomicFile.write(JSONEncoder().encode(
                PersistedState(version: Self.runtimeVersion, threadID: threadID, needsHistoryRecovery: needsHistoryRecovery,
                               bedrock: onBedrock)
            ), to: stateURL)
            return true
        } catch {
            fail("Could not save Codex thread: \(error.localizedDescription)")
            return false
        }
    }

    private static func loadState(from url: URL) -> PersistedState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedState.self, from: data)
    }

    private func fail(_ detail: String) {
        reconnectingSince = nil
        startupTimeout?.cancel()
        trace.finish(.runtimeFailed)
        update(.failed, detail)
    }

    private func update(_ phase: AgentRuntimePhase, _ detail: String, failure: AgentRuntimeFailure? = nil) {
        snapshot = AgentRuntimeSnapshot(
            agentID: configuration.id,
            phase: phase,
            detail: detail,
            processIdentifier: hostPID,
            failure: failure,
            reconnectingSince: reconnectingSince,
            usageResetsAt: failure == .usageLimit ? usageResetsAt : nil
        )
        onSnapshot(snapshot)
    }

    fileprivate static func integerID(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static let runtimeVersion = 9
}

@MainActor
public final class CodexCapabilityProbe {
    private let executableURL: URL
    private var process: Process?
    private var input: ProcessInputWriter?
    private lazy var outputReader = JSONLineReader { [weak self] message in
        Task { @MainActor in self?.handle(message) }
    }
    private var completion: ((Result<[HarnessModel], Error>) -> Void)?
    private var timeoutTask: Task<Void, Never>?

    private let codexHome: URL

    init(executableURL: URL, codexHome: URL? = nil) {
        self.executableURL = executableURL
        self.codexHome = codexHome ?? HarnessStorage.codexHome
    }

    func loadModels(completion: @escaping (Result<[HarnessModel], Error>) -> Void) {
        self.completion = completion
        do {
            let child = Process()
            let inputPipe = Pipe()
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            child.executableURL = executableURL
            child.arguments = CodexLaunch.appServerArguments()
            child.standardInput = inputPipe
            child.standardOutput = outputPipe
            child.standardError = errorPipe
            var environment = ProcessInfo.processInfo.environment
            environment["CODEX_HOME"] = codexHome.path
            child.environment = environment

            // Exited before answering, once all it said has been read.
            let stopped = ProcessEnd { [weak self, child] in
                Task { @MainActor in
                    guard let self, self.completion != nil else { return }
                    self.finish(.failure(ProbeError("Codex capability check exited with status \(child.terminationStatus)")))
                }
            }
            child.terminationHandler = { _ in stopped.processExited() }

            try child.run()
            process = child
            input = ProcessInputWriter(handle: inputPipe.fileHandleForWriting)
            // Read once it runs; its exit ends the reading. Diagnostics are read and dropped, so they cannot fill
            // the pipe and hold up its start.
            let reader = outputReader
            // Its end counts once every line it wrote has been handed on.
            PipeReader.read(outputPipe.fileHandleForReading, each: { reader.receive($0) },
                            end: { reader.finish { stopped.outputEnded() } })
            PipeReader.read(errorPipe.fileHandleForReading, each: { _ in }, end: {})
            try send([
                "method": "initialize",
                "id": 1,
                "params": [
                    "clientInfo": ["name": "noodle", "title": "Noodle", "version": noodleAppVersion],
                    "capabilities": [:]
                ]
            ])
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.finish(.failure(ProbeError("Codex did not return its model list")))
                }
            }
        } catch {
            finish(.failure(error))
        }
    }

    func stop() {
        timeoutTask?.cancel()
        timeoutTask = nil
        completion = nil
        tearDown()
    }

    private func handle(_ message: [String: Any]) {
        guard completion != nil,
              let id = CodexAgentProcess.integerID(message["id"]) else { return }
        if let error = message["error"] as? [String: Any] {
            finish(.failure(ProbeError(error["message"] as? String ?? "Codex capability check failed")))
            return
        }
        if id == 1 {
            do {
                try send(["method": "initialized", "params": [:]])
                try send([
                    "method": "model/list",
                    "id": 2,
                    "params": ["includeHidden": false, "limit": 100]
                ])
            } catch {
                finish(.failure(error))
            }
        } else if id == 2 {
            let result = message["result"] as? [String: Any]
            let data = result?["data"] as? [[String: Any]] ?? []
            let models = data.compactMap(CodexInspection.model)
            guard !models.isEmpty else {
                finish(.failure(ProbeError("Codex returned no available models")))
                return
            }
            finish(.success(models))
        }
    }

    private func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let input else { throw CocoaError(.fileNoSuchFile) }
        input.write(data + Data([0x0A])) { [weak self] error in
            Task { @MainActor in
                self?.finish(.failure(error))
            }
        }
    }

    private func finish(_ result: Result<[HarnessModel], Error>) {
        guard let completion else { return }
        self.completion = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        tearDown()
        completion(result)
    }

    private func tearDown() {
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        input = nil
    }

    private struct ProbeError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

