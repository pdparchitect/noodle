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
import Observation
#if canImport(OSLog)
import OSLog
#endif
import NoodleCore
import ProductIdentity
#if canImport(AppKit)
import AppKit
#endif

/// What the Agent Host reports about a harness the sandboxed app cannot inspect itself.
public struct HarnessHostInspection {
    let executablePath: String?
    let models: [HarnessModel]
    /// Why the harness cannot be used yet, shown beside it in Settings.
    let capabilityError: String?

    public init(executablePath: String?, models: [HarnessModel], capabilityError: String?) {
        self.executablePath = executablePath
        self.models = models
        self.capabilityError = capabilityError
    }

    init(_ result: GrokInspectionResult) {
        self.init(executablePath: result.executablePath, models: result.models,
            capabilityError: result.executablePath == nil ? "Grok Build is not installed" : (result.authenticated ? nil : "Sign in to Grok Build in Settings → Harness."))
    }

    init(_ result: OpenCodeInspectionResult) {
        self.init(executablePath: result.executablePath, models: result.models,
            capabilityError: result.executablePath == nil ? "OpenCode is not installed" : (result.authenticated || !result.models.isEmpty ? nil : "Sign in to OpenCode in Settings → Harness."))
    }

    init(_ result: MuseInspectionResult) {
        self.init(executablePath: result.executablePath, models: result.models,
            capabilityError: result.executablePath == nil ? "Muse Code is not installed" : nil)
    }

    init(_ result: AntigravityInspectionResult) {
        self.init(executablePath: result.executablePath, models: result.models,
            capabilityError: result.executablePath == nil ? "Antigravity is not installed" : (result.authenticated ? nil : "Run agy in Terminal to sign in, then check again."))
    }

    init(_ result: CopilotInspectionResult) {
        self.init(executablePath: result.executablePath, models: result.models,
            capabilityError: result.executablePath == nil ? "Copilot is not installed" : (result.authenticated ? nil : "Sign in to Copilot in Settings → Harness."))
    }

    init(_ result: DevinInspectionResult) {
        self.init(executablePath: result.executablePath, models: result.models,
            capabilityError: result.executablePath == nil ? "Devin is not installed" : (result.authenticated ? nil : "Sign in to Devin in Settings → Harness."))
    }

    static let providers: [HarnessProvider] = [.openCode, .grokBuild, .muse, .antigravity, .copilot, .devin]

    @MainActor public static func load(_ provider: HarnessProvider) async throws -> HarnessHostInspection {
        switch provider {
        case .grokBuild: return .init(try await GrokHostProbe.load())
        case .openCode: return .init(try await OpenCodeHostProbe.load())
        case .muse: return .init(try await MuseHostProbe.load())
        case .antigravity: return .init(try await AntigravityHostProbe.load())
        case .copilot: return .init(try await CopilotHostProbe.load())
        case .devin: return .init(try await DevinHostProbe.load())
        default: throw HarnessSetupError("\(provider.displayName) is not inspected by the Agent Host.")
        }
    }
}

/// A bot temporarily using another login after a quota limit or sign-in failure.
public struct HarnessFallback: Equatable, Sendable, Codable {
    let savedLogin: HarnessFallbackTarget
    public var primary: HarnessProvider { savedLogin.provider }
    public var current: HarnessProvider
    public var profile: UUID?
    var refusedUntil: [HarnessFallbackTarget: Date]
    public fileprivate(set) var returnAfter: Date
    /// How many times in a row the bot's own harness ran out again soon after it came back.
    let flaps: Int
    /// The bot's own login, keyed like SubscriptionUsageStore.
    @MainActor var primaryKey: String { SubscriptionUsageStore.key(primary, profile: savedLogin.profile) }
}

/// A confirmation is valid only for this bot configuration, runtime, and failure.
public struct AgentKickRequest: Identifiable {
    public let id = UUID()
    public let agent: AgentRecord
    public let failure: AgentRuntimeFailure
    fileprivate let runtimeID: UUID?
    fileprivate let lifecycleID: UUID
    fileprivate let extendedAccess: Bool
    /// For a bot paused on a usage limit: the signed-out fallback login that signing in lets it continue on.
    public fileprivate(set) var fallbackLogin: HarnessFallbackTarget?

    public var title: String {
        if fallbackLogin != nil { return "Sign in to reconnect \(agent.displayName)" }
        switch failure {
        case .missingSession: return "Recover \(agent.displayName)?"
        case .usageLimit: return "Usage limit reached"
        case .authenticationRequired: return "Sign in to reconnect \(agent.displayName)"
        case .recoveryFailed: return "Retry recovery?"
        case .safetyStop: return "Safeguards stopped \(agent.displayName)"
        case .modelUnavailable: return "\(agent.displayName)’s model is unavailable"
        }
    }

    /// The button that agrees.
    public var confirmTitle: String {
        if case .missingSession = failure { return "Recover Bot" }
        if failure == .safetyStop { return "Resume" }
        return "Retry Now"
    }

    /// A safety stop can also be left behind with a fresh session.
    public var offersNewSession: Bool { failure == .safetyStop }

    public var message: String {
        switch failure {
        case .missingSession:
            return "The previous session is unavailable. \(ProductIdentity.current.name) can start a replacement and help \(agent.displayName) continue using your conversation history.\n\nYour messages, files, and bot settings will be kept. Details remembered only within the previous session may be lost."
        case .usageLimit:
            return "The harness's usage limit has been reached. The bot resumes by itself once usage is available again. Retry now only if usage is already back. Your session and unfinished work will be kept."
        case .authenticationRequired:
            return "The harness needs you to sign in again. Open Harness settings for sign-in options, then retry. Your session and unfinished work will be kept."
        case .recoveryFailed:
            return "\(ProductIdentity.current.name) will retry recovery using your conversation history. Your messages and files will be kept."
        case .safetyStop:
            return "The model's safeguards stopped a response. Resume continues the same session. New Session starts with a fresh context and keeps the workspace, memory and messages."
        case .modelUnavailable:
            return "Amazon Bedrock refused the bot's model: this AWS account cannot use it in the profile's region. Choose another model in the bot's settings, then retry. Your session and unfinished work will be kept."
        }
    }
}

@MainActor
@Observable
public final class AgentRuntimeCoordinator {
    public let activity = ActivityStore()
    public private(set) var installations: [HarnessInstallation]
    private(set) var modelsByProvider: [HarnessProvider: [HarnessModel]] = [:]
    public private(set) var capabilityErrors: [HarnessProvider: String] = [:]
    /// Last known answer from the Apple host probe. It survives failed or
    /// skipped probes so Local Models can open without waiting for a new one.
    public private(set) var appleLocalModelsSupported: Bool?
    public private(set) var isLoadingCapabilities = false
    public private(set) var isRefreshingInstallations = false
    private var installationChanges = 0
    public private(set) var installationErrors: [HarnessProvider: String] = [:]
    private(set) var snapshots: [UUID: AgentRuntimeSnapshot] = [:] {
        didSet {
            latestSnapshots = snapshots
            snapshotRevisions.changed(from: oldValue, to: snapshots)
            activity.recordSnapshots(snapshots.filter { oldValue[$0.key] != $0.value })
            for (id, snapshot) in snapshots where snapshot.phase == .failed
                && (oldValue[id]?.phase != .failed || oldValue[id]?.detail != snapshot.detail) {
                onFailed?(id, snapshot.detail)
            }
            // A turn cut short by a restart, stop or crash counts as activity too.
            let leftWork = oldValue.filter { $0.value.phase == .working && snapshots[$0.key]?.phase != .working }
            if !leftWork.isEmpty {
                for id in leftWork.keys { lastActiveDates[id] = now() }
                saveLastActiveDates()
            }
            updateSleepAssertion()
        }
    }
    /// The same, for `snapshot(for:)`, which observes only its own bot.
    @ObservationIgnored private var latestSnapshots: [UUID: AgentRuntimeSnapshot] = [:]
    @ObservationIgnored private let snapshotRevisions = ObservedRevisions()
    public private(set) var preventIdleSleepWhileWorking: Bool
    public private(set) var heartbeatConfiguration: AgentHeartbeatConfiguration
    /// How many days apart a bot with old tasks is asked to look through them; 0 is never.
    public private(set) var taskReviewDays: Int
    /// When each bot last got a review, and each task was last in one.
    @ObservationIgnored private var taskReviewDates: [UUID: Date] = [:]
    @ObservationIgnored private var nextTaskReview: Date?
    /// When each bot last finished or abandoned a turn, heartbeat turns included.
    public private(set) var lastActiveDates: [UUID: Date]
    @ObservationIgnored private var sessionStartDates: [UUID: Date]
    /// Messages and the turns that answer them; heartbeats do not count.
    @ObservationIgnored private var lastInteractionDates: [UUID: Date]
    @ObservationIgnored private var heartbeatTurns: Set<UUID> = []
    public private(set) var accessConfiguration: AgentAccessConfiguration
    public private(set) var changingAccess: Set<UUID> = []
    /// Bots whose agent.json could not take the settings the Mac's preferences kept: they run with those, loaded at
    /// init, until a later move writes them. TODO(0.102.0, Hub 0.65.0): remove with moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
    @ObservationIgnored private var unmovedBotSettings: Set<UUID> = []
    /// The agent.json of each bot `synchronizeWorkspaces` brought up to date, as it was then, for the next `startAll`.
    @ObservationIgnored private var synchronizedWorkspaces: [UUID: Data] = [:]
    /// Whether unrestricted access was allowed when the running bots started, so a change
    /// restarts those it grants to with the access allowed now.
    @ObservationIgnored private var unrestrictedAccessAllowed = false
    /// The harnesses the organisation allowed when they were last looked for.
    @ObservationIgnored private var allowedHarnesses = Set(HarnessProvider.allCases.filter { Organisation.allows(.harness($0)) })
    @ObservationIgnored let sleepController = AgentActivitySleepController()
    /// Bots that live on a Noodle Hub. They run there, so they never start here, and one
    /// that was running here stops when it moves.
    public var remoteAgentIDs: Set<UUID> = [] {
        didSet {
            for id in remoteAgentIDs.subtracting(oldValue) {
                if processes[id] != nil { stop(agentID: id, revokeAccess: false) }
                cancelSupervision(for: id)
                snapshots[id] = nil
            }
        }
    }
    /// A remote bot has a local record for conversations, but uses tools where it runs.
    public func runsHere(_ id: UUID) -> Bool { !remoteAgentIDs.contains(id) }

    /// Archived bots keep everything but never run until they are unarchived.
    public var archivedAgentIDs: Set<UUID> = [] {
        didSet {
            for id in archivedAgentIDs.subtracting(oldValue) {
                if processes[id] != nil { stop(agentID: id, revokeAccess: false) }
                cancelSupervision(for: id)
                snapshots[id] = nil
            }
        }
    }
    /// Hub owners may suspend a user's bots without archiving or deleting them.
    public var suspendedAgentIDs: Set<UUID> = [] {
        didSet {
            for id in suspendedAgentIDs.subtracting(oldValue) {
                stop(agentID: id, revokeAccess: false)
                cancelSupervision(for: id)
            }
        }
    }
    /// Remote, archived, suspended and held bots never start here.
    private func neverStarts(_ id: UUID) -> Bool {
        remoteAgentIDs.contains(id) || archivedAgentIDs.contains(id) || suspendedAgentIDs.contains(id) || heldAgents[id] != nil
    }
    /// What holds a bot back, so each keeps its own bots without letting go of another's.
    public enum Hold: Int, CaseIterable, Sendable {
        /// Someone suspended the bot for a while; it says so before any limit.
        case suspension
        /// On a Hub, its owner's plan does not lend what it runs on.
        case plan
        /// On a Hub, its owner used up their plan's tokens.
        case planLimit
        /// It used up its own spending budget.
        case budget
        /// The app opened to export bots; they start once that is done.
        case export
        /// Windows updates the harness they run, which it replaces only once nothing runs it; they start once that is done.
        case update
    }
    @ObservationIgnored private var holds: [Hold: [UUID: String]] = [:]
    /// Bots that may take no new turn for now, each with why, shown as its status. One at work finishes
    /// its turn, then stops; whoever lets it go starts it again. Set with `hold(_:for:)`.
    public private(set) var heldAgents: [UUID: String] = [:] {
        didSet {
            for (id, reason) in heldAgents where oldValue[id] != reason { hold(id) }
            for id in oldValue.keys where heldAgents[id] == nil && processes[id] == nil && !blockedRestarts.contains(id) {
                snapshots[id] = nil
            }
        }
    }

    /// Holds exactly these bots for this reason, each with what it shows. Answers the bots nothing holds
    /// any more, for the caller to start again.
    @discardableResult
    public func hold(_ held: [UUID: String], for reason: Hold) -> Set<UUID> {
        holds[reason] = held
        var merged: [UUID: String] = [:]
        for reason in Hold.allCases.reversed() { merged.merge(holds[reason] ?? [:]) { _, earlier in earlier } }
        guard merged != heldAgents else { return [] }
        let released = Set(heldAgents.keys).subtracting(merged.keys)
        heldAgents = merged
        return released
    }

    /// Stops a held bot unless it is at work, keeping what it was doing for when it starts again,
    /// and shows why it waits.
    private func hold(_ id: UUID) {
        guard let reason = heldAgents[id], !remoteAgentIDs.contains(id), !archivedAgentIDs.contains(id) else { return }
        if let process = processes[id] {
            messageDelivery.cancel(for: id)
            guard process.snapshot.phase != .working else { return }
            stopForPolicy(process)
        }
        if !blockedRestarts.contains(id) { snapshots[id] = AgentRuntimeSnapshot(agentID: id, phase: .offline, detail: reason) }
    }

    /// A hold or policy change may end before the old process confirms its stop.
    private func stopForPolicy(_ process: any AgentRuntimeProcess) {
        let id = process.configuration.id
        runtimeIDs[id] = nil
        cancelSupervision(for: id)
        if process.hasInterruptedWork { recoveryPending.insert(id) }
        stopProcess(id) { [weak self] stopped in
            guard !stopped, let self, self.unconfirmedStops[id] === process, !self.changingAccess.contains(id),
                  !self.isStoppingAll, self.snapshots[id] != nil else { return }
            self.blockedRestarts.insert(id)
            self.snapshots[id] = .init(agentID: id, phase: .failed, detail: "The previous runtime could not be stopped. Use Kick to retry.")
        }
    }
    /// Receives what each model call cost, and each task a bot completed. Nothing is kept here.
    @ObservationIgnored public var onUsage: (@MainActor (UsageSample) -> Void)?
    /// How much of each signed-in account's plan limits is used, as the harnesses last reported.
    public let subscriptionUsage: SubscriptionUsageStore
    /// What the usage ledger holds for a session, so resumed totals are not counted twice.
    @ObservationIgnored public var recordedUsage: (@MainActor (String) -> [String: UsageTotal])?
    /// Lets a host withdraw outstanding questions when the person stops a bot.
    @ObservationIgnored public var onStopTurn: (@MainActor (UUID) -> Void)?
    /// Called once when a bot's harness needs the person to sign in again.
    @ObservationIgnored public var onSignInRequired: (@MainActor (UUID) -> Void)?
    /// Called once each time a bot pauses until Kick for a reported failure other than sign-in.
    @ObservationIgnored public var onPaused: (@MainActor (UUID) -> Void)?
    /// Called when a bot cannot run, with why, as its status says it; again when the reason changes.
    @ObservationIgnored public var onFailed: (@MainActor (UUID, String) -> Void)?
    /// Called with the line to show in the bot's conversation when it moves to another harness, or back to its own.
    @ObservationIgnored public var onHarnessSwitch: (@MainActor (UUID, String) -> Void)?
    /// Called when the person changes a bot's access, with what it was and is now.
    @ObservationIgnored public var onAccessChanged: (@MainActor (AgentRecord, AgentAccessConfiguration, AgentAccessConfiguration) -> Void)?
    /// Whether the host lets `agent` continue on `target` when its own login runs out: a Hub answers from the bot's
    /// owner's plan, so a person's bot never reaches past what they were lent. Nil, as in Noodle, allows any.
    public var fallbackAllowed: (@MainActor (_ agent: AgentRecord, _ target: HarnessFallbackTarget) -> Bool)?
    /// Where `agent` continues, in order, when its own login runs out, in place of the one list in `harnesses`:
    /// noodled gives each bot its owner's plan's. Nil from the host, or for a bot, uses `harnesses`' list.
    public var fallbackTargets: (@MainActor (_ agent: AgentRecord) -> [HarnessFallbackTarget]?)?
    /// Bots running on another harness because their own ran out of usage. agent.json and Edit Bot keep each
    /// bot's own harness; this is kept across launches, so a relaunch starts each bot where it continued.
    public private(set) var harnessFallbacks: [UUID: HarnessFallback] = [:] {
        didSet {
            for id in oldValue.keys where harnessFallbacks[id] == nil { activity.clearFallbackLogin(id) }
            if harnessFallbacks != oldValue { saveFallbacks() }
        }
    }
    /// Bots paused on a usage limit only because this fallback login is signed out.
    private var signedOutFallbacks: [UUID: HarnessFallbackTarget] = [:]
    /// Logins found out of usage, keyed like SubscriptionUsageStore, and until when; kept across launches too.
    private(set) var usageExhaustedUntil: [String: Date] = [:] {
        didSet { if usageExhaustedUntil != oldValue { saveFallbacks() } }
    }
    /// When each bot last came back to its own harness, and how many times in a row it ran out again soon after.
    @ObservationIgnored private var fallbackReturns: [UUID: (date: Date, flaps: Int)] = [:]
    /// The shortest stay on a fallback; it doubles each time the bot's own harness runs out again soon after it came back.
    static let fallbackCooldown: TimeInterval = 30 * 60
    static let longestFallbackCooldown: TimeInterval = 8 * 60 * 60
    /// How long a login that did not say when its usage comes back counts as out of usage.
    static let unknownUsageReset: TimeInterval = 60 * 60

    /// The harness a bot runs on instead of its own; nil while it runs on its own.
    public func runningHarness(for agentID: UUID) -> HarnessProvider? { harnessFallbacks[agentID]?.current }
    /// Retries before a turn finishes fail the same way, so they stay quiet.
    @ObservationIgnored private var signInAnnounced: Set<UUID> = []
    /// Whether a bot's harness login works now, asked without starting the bot or a turn;
    /// nil when it could not be told.
    @ObservationIgnored public var checkSignIn: (@MainActor (HarnessFallbackTarget) async -> Bool?)?
    @ObservationIgnored private var checkingFallback: [UUID: UUID] = [:]
    @ObservationIgnored private var pendingSwitch: [UUID: (target: HarnessFallbackTarget, line: String, usagePause: AgentRuntimeSnapshot?)] = [:]
    /// The app's harness logins; the model lists come from the default ones, which bots without a profile use.
    @ObservationIgnored public var harnessProfiles: HarnessProfileStore?
    @ObservationIgnored var bedrockLogins = BedrockLogins.shared
    /// Bot ID to the runtime whose login is being checked. A replaced runtime may still be waiting for its reply.
    @ObservationIgnored private var signInChecks: [UUID: UUID] = [:]
    @ObservationIgnored private var nextSignInCheck: [UUID: Date] = [:]
    /// Restarts since the bot was last seen signed out or finished a turn.
    @ObservationIgnored private var signInRetries: [UUID: Int] = [:]
    /// When each bot paused on a usage limit, for `retryOnceUsageIsBack`.
    @ObservationIgnored private var usagePausedAt: [UUID: Date] = [:]
    /// The usage limit each bot waits for that `askForSignIn` shows as a sign-in instead, and the runtime it paused.
    @ObservationIgnored private var hiddenUsagePauses: [UUID: (runtime: UUID?, snapshot: AgentRuntimeSnapshot)] = [:]
    /// When the login of bots paused on a usage limit is asked about again.
    @ObservationIgnored private var nextPausedLoginCheck: [HarnessFallbackTarget: Date] = [:]
    @ObservationIgnored private var usageMeters: [UUID: UsageMeter] = [:]
    private var lifecycleID = UUID()
    private var transitionIDs: [UUID: UUID] = [:]
    /// Edits made while a stop is pending replace the destination, without starting another stop.
    /// A requested fresh session remains requested when a later edit only changes configuration.
    private struct PendingRestart {
        var agent: AgentRecord
        var resetThread: Bool
    }
    private var pendingRestarts: [UUID: PendingRestart] = [:]
    private var blockedRestarts: Set<UUID> = []
    private var unconfirmedStops: [UUID: any AgentRuntimeProcess] = [:]
    private var restartAttempts: [UUID: Int] = [:]
    // Startup success alone does not reset this budget: a turn must finish,
    // or the user must explicitly retry.
    private var connectionRecoveryAttempts: [UUID: Int] = [:]
    @ObservationIgnored private var restartTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stabilityTasks: [UUID: Task<Void, Never>] = [:]
    private var recoveryPending: Set<UUID> = []
    private var blockedRecoveries: Set<UUID> = []
    /// A bot the person stopped, waiting for its harness to end the turn before it restarts.
    private struct StoppingTurn {
        let restart: @MainActor () -> Void
        var timeout: Task<Void, Never>?
    }
    private var stoppingTurns: [UUID: StoppingTurn] = [:]
    /// Bots that start again after Stop without picking up the unread messages waiting for them.
    @ObservationIgnored private var quietStarts: Set<UUID> = []
    /// Bots waiting out a group lead's head start, with the wake that holds them; stopping a bot lets it go.
    @ObservationIgnored private var heldForLead: [UUID: UUID] = [:]
    private var isStoppingAll = false

    @ObservationIgnored private var heartbeatScheduler: AgentHeartbeatScheduler
    /// Each bot's soonest scheduled wake, read from its package when it starts or Messenger changes it.
    @ObservationIgnored private var wakeDates: [UUID: Date] = [:]
    /// A failed startup read still needs to recover notes the previous process left unread.
    @ObservationIgnored private var unreadWakeChecks: Set<UUID> = []
    /// Wakes taken from storage whose turn could not start, because the bot became busy meanwhile.
    @ObservationIgnored private var owedWakes: Set<UUID> = []
    /// Wake storage is read and written off the main thread, one change per bot at a time.
    @ObservationIgnored private var wakeTasks: [UUID: Task<Void, Never>] = [:]
    private let defaults: UserDefaults
    @ObservationIgnored private lazy var messageDelivery = MessageDeliveryRouter(defaults: defaults)

    private var discovery: HarnessDiscovery
    public let harnesses: HarnessSelection
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let makeProcess: @MainActor (AgentRuntimeLaunch) -> any AgentRuntimeProcess
    @ObservationIgnored private let inspectHost: @MainActor (HarnessProvider) async throws -> HarnessHostInspection
    private var processes: [UUID: any AgentRuntimeProcess] = [:]
    private var runtimeIDs: [UUID: UUID] = [:] {
        didSet {
            for (id, old) in oldValue where runtimeIDs[id] != old { activity.end(id) }
        }
    }
    /// When old harness sessions are next cleaned up: first a while after launch, then once a day.
    @ObservationIgnored private var nextSessionCleanup: Date?
    /// Bots whose running harness was busy when its sessions were due, with the cutoff it is still owed.
    @ObservationIgnored private var owedSessionCleanups: [UUID: (agent: AgentRecord, cutoff: Date, providers: Set<HarnessProvider>)] = [:]
    /// Bots whose sessions are being cleaned up now.
    @ObservationIgnored private var runningSessionCleanups: Set<UUID> = []
    /// Bots held from starting while a harness runs for them outside their runtime, or its files are removed:
    /// a start would stop that harness, as a harness left behind.
    @ObservationIgnored private var cleaningAgents: Set<UUID> = []
    /// Starts a harness for a bot outside its runtime, as the bots' own harnesses are started.
    @ObservationIgnored private let connectHarness: @MainActor (UUID, URL) throws -> any HarnessRuntimeConnection
    private var capabilityProbe: CodexCapabilityProbe?
    private var fxCapabilityTask: Task<Void, Never>?
    /// The models of each FX profile other than Default: every login sends requests through its own
    /// Vercel team, and the team decides which models it may use.
    public private(set) var fxProfileModels: [UUID: [HarnessModel]] = [:]
    @ObservationIgnored private var fxProfileTasks: [UUID: Task<Void, Never>] = [:]
    /// Lists one FX profile's models; tests answer without the Agent Host.
    @ObservationIgnored public var loadFxProfileModels: @MainActor (UUID, String) async throws -> [HarnessModel] = { profile, path in
        try await FxModelProbe.load(path: path, profile: profile)
    }
    private var codexCapabilityTask: Task<Void, Never>?
    private var hostCapabilityTasks: [HarnessProvider: Task<Void, Never>] = [:]
    /// What the Agent Host last reported, which outranks the app's own discovery.
    private var hostInstallations: [HarnessProvider: HarnessInstallation] = [:]
    private var appleCapabilityTask: Task<Void, Never>?
    /// The person's remote-model accounts, offered as Apple harness models.
    public var remoteModels: RemoteModelAccountStore?
    #if NOODLE_DEV_HOOKS
    /// A scenario lists its own models, so its stub harnesses are never run to ask; see Scenario.swift.
    public var scriptedModels: [HarnessProvider: [HarnessModel]]?
    #endif

    private func refreshAppleCapabilities() async {
        guard harnesses.isOn(.apple), discovery.discover(.apple).isAvailable else {
            modelsByProvider[.apple] = []
            return
        }
        do {
            let probed = try await AppleHostProbe.load()
            guard !Task.isCancelled else { return }
            let result = probed.adding(remote: (try? remoteModels?.harnessModels()) ?? [])
            modelsByProvider[.apple] = result.models
            capabilityErrors[.apple] = result.unavailableReason
            appleLocalModelsSupported = result.localModelsSupported == true
        } catch {
            guard !Task.isCancelled else { return }
            modelsByProvider[.apple] = []
            capabilityErrors[.apple] = error.localizedDescription
        }
    }

    public func recordAppleLocalModelsSupport(_ supported: Bool) {
        if appleLocalModelsSupported != supported { appleLocalModelsSupported = supported }
    }

    private func discoveredInstallations() -> [HarnessInstallation] {
        discovery.discover().map { offered(hostInstallations[$0.provider] ?? $0) }
    }

    /// A harness turned off is shown as missing, so nothing offers or starts it.
    private func offered(_ installation: HarnessInstallation) -> HarnessInstallation {
        harnesses.isOn(installation.provider) ? installation : HarnessInstallation(provider: installation.provider, executablePath: nil)
    }

    private func refreshHostCapabilities(_ provider: HarnessProvider) async {
        guard harnesses.isOn(provider), discovery.allowsHostDiscovery(for: provider) else { return }
        do {
            let result = try await inspectHost(provider)
            guard !Task.isCancelled else { return }
            let installation = HarnessInstallation(provider: provider, executablePath: result.executablePath)
            hostInstallations[provider] = installation
            installationErrors[provider] = nil
            installations = installations.map { $0.provider == provider ? offered(installation) : $0 }
            modelsByProvider[provider] = await runnableBedrockModels(result.models, provider: provider)
            capabilityErrors[provider] = result.capabilityError
        } catch {
            guard !Task.isCancelled else { return }
            installationErrors[provider] = error.localizedDescription
            capabilityErrors[provider] = error.localizedDescription
        }
    }

    /// OpenCode lists every Bedrock model it knows; only those AWS lets the Bedrock profile's account run in its
    /// region are offered, the profile the Agent Host gives OpenCode while it lists them. When AWS will not say, all stay.
    private func runnableBedrockModels(_ models: [HarnessModel], provider: HarnessProvider) async -> [HarnessModel] {
        let prefix = "amazon-bedrock/"
        guard provider == .openCode, models.contains(where: { $0.id.hasPrefix(prefix) }), let store = harnessProfiles else { return models }
        let profiles = [try? store.defaultProfile(.openCode)].compactMap { $0 } + ((try? store.load()) ?? []).filter { $0.provider == .openCode }
        guard let profile = profiles.first(where: { $0.bedrock?.isComplete == true }), let login = profile.bedrock,
              let runnable = try? await bedrockLogins.models(profile: profile.id, login: login) else { return models }
        return models.filter { !$0.id.hasPrefix(prefix) || runnable.contains(String($0.id.dropFirst(prefix.count))) }
    }

    /// The async defaults are made here rather than written as default arguments: a debug build emits a closure
    /// default into every module that calls the initializer, the copies disagree on their async frame size, and
    /// the linker can pair one copy's code with another's size, which overruns the task allocator (swiftlang/swift#92017).
    public init(discovery: HarnessDiscovery = HarnessDiscovery(), defaults: UserDefaults = .standard,
         harnesses: HarnessSelection? = nil,
         makeProcess: @escaping @MainActor (AgentRuntimeLaunch) -> any AgentRuntimeProcess = { $0.makeProcess() },
         connectHarness: @escaping @MainActor (UUID, URL) throws -> any HarnessRuntimeConnection = { _, _ in try ExtendedAgentConnection() },
         inspectHost: (@MainActor (HarnessProvider) async throws -> HarnessHostInspection)? = nil,
         sleep: (@MainActor (Duration) async throws -> Void)? = nil,
         now: @escaping @MainActor () -> Date = Date.init) {
        self.now = now
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
        self.makeProcess = makeProcess
        self.connectHarness = connectHarness
        self.inspectHost = inspectHost ?? { try await HarnessHostInspection.load($0) }
        self.discovery = discovery
        self.defaults = defaults
        subscriptionUsage = SubscriptionUsageStore(defaults: defaults)
        self.harnesses = harnesses ?? HarnessSelection()
        preventIdleSleepWhileWorking = defaults.bool(forKey: Self.preventIdleSleepDefaultsKey)
        let access = AgentAccessConfiguration.load(from: defaults)
        accessConfiguration = access
        unrestrictedAccessAllowed = access.allowsUnrestrictedAccess
        let configuration = AgentHeartbeatConfiguration.load(from: defaults)
        heartbeatConfiguration = configuration
        heartbeatScheduler = AgentHeartbeatScheduler(
            configuration: configuration,
            lastActivity: Self.loadDates(from: defaults, key: Self.lastActivityDatesKey)
        )
        taskReviewDays = max(0, defaults.object(forKey: Self.taskReviewDaysKey) as? Int ?? 1)
        lastActiveDates = Self.loadDates(from: defaults, key: Self.lastActiveDatesKey)
        sessionStartDates = Self.loadDates(from: defaults, key: Self.sessionStartDatesKey)
        lastInteractionDates = Self.loadDates(from: defaults, key: Self.lastInteractionDatesKey)
        if let data = defaults.data(forKey: Self.fallbacksKey), let saved = try? JSONDecoder().decode(SavedFallbacks.self, from: data) {
            let date = now(), exhausted = saved.exhaustedUntil.filter { $0.value > date }
            usageExhaustedUntil = exhausted
            // Only while the bot's own login is still used up: one that needed signing in may work again by now.
            harnessFallbacks = saved.fallbacks.filter { exhausted[$0.value.primaryKey] != nil }
        }
        let selection = self.harnesses
        installations = discovery.discover().map { selection.isOn($0.provider) ? $0 : HarnessInstallation(provider: $0.provider, executablePath: nil) }
    }

    public func configurePreventIdleSleepWhileWorking(_ enabled: Bool) {
        preventIdleSleepWhileWorking = enabled
        defaults.set(enabled, forKey: Self.preventIdleSleepDefaultsKey)
        updateSleepAssertion()
    }

    private func updateSleepAssertion() {
        sleepController.update(shouldPreventIdleSleep: AgentSleepPolicy.shouldPreventIdleSleep(
            enabled: preventIdleSleepWhileWorking,
            phases: snapshots.values.map(\.phase)
        ))
    }

    private static let preventIdleSleepDefaultsKey = "Noodle.power.preventIdleSleepWhileWorking"

    /// The host's switch, and each bot's heartbeat and access as its agent.json says, so Settings shows archived bots
    /// and those not started yet as they are. Settings the Mac's preferences still keep are moved there first.
    public func reloadAccess(agents: [AgentRecord], repository: WorkspaceRepository) {
        // TODO(0.102.0, Hub 0.65.0): remove with moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
        moveBotSettings(agents: agents, repository: repository)
        accessConfiguration.unrestrictedAccessTurnedOn = defaults.bool(forKey: AgentAccessConfiguration.unrestrictedAccessKey)
        for agent in agents { loadBotSettings(agent.id, repository: repository) }
    }

    public func authorizeSelectedHarness(_ agent: AgentRecord, repository: WorkspaceRepository) {
        applyAccess(to: agent) { $0.authorizeSelectedHarness(for: agent) }
        saveBotSettings(agent.id, repository: repository)
    }

    /// Applies the person's change to a bot's access, and tells `onAccessChanged` when it changed anything.
    private func applyAccess(to agent: AgentRecord, _ apply: (inout AgentAccessConfiguration) -> Void) {
        let before = accessConfiguration
        apply(&accessConfiguration)
        if accessConfiguration != before { onAccessChanged?(agent, before, accessConfiguration) }
    }

    /// Takes the bot's heartbeat and access from its agent.json, which is what it runs with: a copied or edited
    /// file counts from the bot's next start.
    func loadBotSettings(_ agentID: UUID, repository: WorkspaceRepository) {
        // TODO(0.102.0, Hub 0.65.0): remove with moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
        guard !unmovedBotSettings.contains(agentID) else { return }
        guard let settings = try? repository.loadBotSettings(agentID: agentID) else { return }
        accessConfiguration.apply(settings, for: agentID)
        if heartbeatConfiguration.disabledAgentIDs.contains(agentID) != (settings.heartbeat == false) {
            var disabled = heartbeatConfiguration.disabledAgentIDs
            if settings.heartbeat == false { disabled.insert(agentID) } else { disabled.remove(agentID) }
            heartbeatScheduler.configure(AgentHeartbeatConfiguration(isEnabled: heartbeatConfiguration.isEnabled,
                intervalMinutes: heartbeatConfiguration.intervalMinutes, disabledAgentIDs: disabled), at: now())
            heartbeatConfiguration = heartbeatScheduler.configuration
        }
    }

    /// Writes the bot's heartbeat and access, as they are now, to its agent.json.
    private func saveBotSettings(_ agentID: UUID, repository: WorkspaceRepository) {
        let access = accessConfiguration, heartbeat = !heartbeatConfiguration.disabledAgentIDs.contains(agentID)
        try? repository.updateBotSettings(agentID: agentID) { settings in
            settings = access.settings(for: agentID, over: settings)
            settings.heartbeat = heartbeat ? nil : false
        }
    }

    /// Moves each bot's heartbeat and access from the Mac's preferences, where they were kept before, into its
    /// agent.json, once; noodled never kept them there. A bot whose agent.json cannot be written keeps its entries,
    /// to move at the next start, and runs with them until then; the others' are forgotten, so a later move never
    /// undoes a change made since.
    /// TODO(0.102.0, Hub 0.65.0): remove with its calls in startAll and reloadAccess, unmovedBotSettings and its check
    /// in loadBotSettings, AgentAccessConfiguration.forgetMoved, AgentHeartbeatConfiguration.forgetMoved, the legacy
    /// keys `load` reads and BotSettingsTests.testSettingsTheMacKeptInItsPreferencesMoveIntoEachAgentJSONOnce,
    /// testABotWhoseAgentJSONCannotBeWrittenKeepsItsSettingsToMoveLater and
    /// testABotWhoseSettingsCouldNotMoveRunsWithWhatThePreferencesKept. Milestone: Noodle 0.101.0, Hub 0.64.0.
    func moveBotSettings(agents: [AgentRecord], repository: WorkspaceRepository) {
        let keys = ["Noodle.access.autonomousAgents", "Noodle.access.requiredHarnessGrants", "Noodle.access.accountApps",
                    "Noodle.heartbeat.disabledAgents"]
        guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { unmovedBotSettings = []; return }
        let access = AgentAccessConfiguration.load(from: defaults), heartbeat = AgentHeartbeatConfiguration.load(from: defaults)
        // Only bots the preferences name: a bot that is not named there, or no longer, keeps its agent.json as it is.
        let named = access.autonomousAgentIDs.union(heartbeat.disabledAgentIDs)
            .union(access.requiredHarnessGrants.keys.compactMap(UUID.init(uuidString:)))
            .union(access.accountAppGrants.keys.compactMap(UUID.init(uuidString:)))
        var unmoved = Set<UUID>()
        for agent in agents where named.contains(agent.id) {
            do {
                try repository.updateBotSettings(agentID: agent.id) { settings in
                    settings = access.settings(for: agent.id, over: settings)
                    if heartbeat.disabledAgentIDs.contains(agent.id) { settings.heartbeat = false }
                }
            } catch { unmoved.insert(agent.id) }
        }
        AgentAccessConfiguration.forgetMoved(in: defaults, keeping: unmoved)
        AgentHeartbeatConfiguration.forgetMoved(in: defaults, keeping: unmoved)
        unmovedBotSettings = unmoved
    }

    public func setExtendedAccess(_ enabled: Bool, agent: AgentRecord, repository: WorkspaceRepository) {
        let required = HarnessProvider(rawValue: agent.harnessIdentifier ?? "")?.supportsRestrictedAccess == false
        guard (!required || enabled), !enabled || accessConfiguration.allowsUnrestrictedAccess,
              accessConfiguration.isExtended(for: agent) != enabled else { return }
        changeAccess(enabled, agent: agent, repository: repository) { configuration in
            if required { configuration.authorizeSelectedHarness(for: agent) }
            else { configuration.setExtended(enabled, for: agent.id) }
        }
    }

    public func setAppsEnabled(_ enabled: Bool, agent: AgentRecord, repository: WorkspaceRepository) {
        guard HarnessProvider(rawValue: agent.harnessIdentifier ?? "")?.supportsAccountApps == true,
              accessConfiguration.appsEnabled(for: agent) != enabled else { return }
        changeAccess(enabled, agent: agent, repository: repository) { $0.setAppsEnabled(enabled, for: agent) }
    }

    private func changeAccess(_ enabled: Bool, agent: AgentRecord, repository: WorkspaceRepository,
                              apply: @escaping (inout AgentAccessConfiguration) -> Void) {
        guard !changingAccess.contains(agent.id), !blockedRestarts.contains(agent.id) else { return }
        cancelSupervision(for: agent.id)
        changingAccess.insert(agent.id)
        let transitionID = UUID()
        transitionIDs[agent.id] = transitionID
        let lifecycle = lifecycleID
        // Persist revocation before stopping so relaunch cannot restore access.
        // Grants are saved only after the previous process has stopped.
        if !enabled {
            applyAccess(to: agent, apply)
            saveBotSettings(agent.id, repository: repository)
        }
        runtimeIDs[agent.id] = nil
        snapshots[agent.id] = .init(agentID: agent.id, phase: .starting, detail: "Changing agent access…")
        let finish: (Bool) -> Void = { [weak self] stopped in
            guard let self else { return }
            guard self.lifecycleID == lifecycle, self.transitionIDs[agent.id] == transitionID else { return }
            self.changingAccess.remove(agent.id)
            self.transitionIDs[agent.id] = nil
            let pending = self.pendingRestarts.removeValue(forKey: agent.id)
            guard stopped else {
                if pending?.resetThread == true { self.pendingRestarts[agent.id] = pending }
                self.blockedRestarts.insert(agent.id)
                self.snapshots[agent.id] = .init(agentID: agent.id, phase: .failed, detail: "Could not confirm that the old runtime stopped. Use Kick to retry.")
                return
            }
            self.applyAccess(to: agent, apply)
            self.saveBotSettings(agent.id, repository: repository)
            if let pending {
                self.restart(agent: pending.agent, repository: repository, resetThread: pending.resetThread, sessionRecovery: nil)
            } else {
                self.start(agent: agent, repository: repository)
            }
        }
        stopProcess(agent.id, completion: finish)
    }

    public func configureHeartbeats(enabled: Bool? = nil, intervalMinutes: Int? = nil) {
        applyHeartbeatConfiguration(AgentHeartbeatConfiguration(
            isEnabled: enabled ?? heartbeatConfiguration.isEnabled,
            intervalMinutes: intervalMinutes ?? heartbeatConfiguration.intervalMinutes,
            disabledAgentIDs: heartbeatConfiguration.disabledAgentIDs
        ))
    }

    public func configureTaskReviews(everyDays days: Int) {
        taskReviewDays = max(0, days)
        defaults.set(taskReviewDays, forKey: Self.taskReviewDaysKey)
    }

    /// Kept in the bot's agent.json.
    public func setHeartbeatEnabled(_ enabled: Bool, for agentID: UUID, repository: WorkspaceRepository) {
        var disabled = heartbeatConfiguration.disabledAgentIDs
        if enabled { disabled.remove(agentID) } else { disabled.insert(agentID) }
        applyHeartbeatConfiguration(AgentHeartbeatConfiguration(
            isEnabled: heartbeatConfiguration.isEnabled,
            intervalMinutes: heartbeatConfiguration.intervalMinutes,
            disabledAgentIDs: disabled
        ))
        saveBotSettings(agentID, repository: repository)
    }

    private func applyHeartbeatConfiguration(_ configuration: AgentHeartbeatConfiguration) {
        heartbeatScheduler.configure(configuration, at: now())
        heartbeatConfiguration = configuration
        configuration.save(to: defaults)
        saveHeartbeatActivityDates()
    }

    /// Each bot's heartbeat counts from the last message in any of its conversations, or else from when it was made.
    /// Only bots with no saved activity take it, so `lastMessage` is asked only for theirs.
    public func seedHeartbeatActivity(for agents: [AgentRecord], conversations: [BotConversation],
                                      lastMessage: (UUID) -> Date?) {
        for agent in agents where heartbeatScheduler.lastActivity[agent.id] == nil {
            let latest = conversations.filter { $0.participantIDs.contains(agent.id) }.compactMap { lastMessage($0.id) }.max()
            seedHeartbeatActivity(for: agent.id, at: latest ?? agent.createdAt)
        }
    }

    public func seedHeartbeatActivity(for agentID: UUID, at date: Date) {
        if heartbeatScheduler.register(agentID, at: date) {
            saveHeartbeatActivityDates()
        }
    }

    public func recordActivity(for agentID: UUID) {
        heartbeatScheduler.recordActivity(for: agentID, at: now())
        saveHeartbeatActivityDates()
    }

    private func recordHeartbeat(for agentID: UUID) {
        heartbeatTurns.insert(agentID)
    }

    private func saveLastActiveDates() {
        defaults.set(
            Dictionary(uniqueKeysWithValues: lastActiveDates.map {
                ($0.key.uuidString, $0.value.timeIntervalSince1970)
            }),
            forKey: Self.lastActiveDatesKey
        )
    }

    private func saveHeartbeatActivityDates() {
        defaults.set(
            Dictionary(uniqueKeysWithValues: heartbeatScheduler.lastActivity.map {
                ($0.key.uuidString, $0.value.timeIntervalSince1970)
            }),
            forKey: Self.lastActivityDatesKey
        )
    }

    private func recordInteraction(for agentID: UUID) {
        lastInteractionDates[agentID] = now()
        saveSessionDates()
    }

    private func saveSessionDates() {
        for (key, dates) in [(Self.sessionStartDatesKey, sessionStartDates), (Self.lastInteractionDatesKey, lastInteractionDates)] {
            defaults.set(Dictionary(uniqueKeysWithValues: dates.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) }),
                         forKey: key)
        }
    }

    /// Not "Noodle.harness.fallbacks": HarnessSelection keeps the person's fallback list there.
    private static let fallbacksKey = "Noodle.runtime.harnessFallbacks"

    private struct SavedFallbacks: Codable {
        var fallbacks: [UUID: HarnessFallback]
        var exhaustedUntil: [String: Date]
    }

    private func saveFallbacks() {
        guard let data = try? JSONEncoder().encode(SavedFallbacks(fallbacks: harnessFallbacks, exhaustedUntil: usageExhaustedUntil)) else { return }
        defaults.set(data, forKey: Self.fallbacksKey)
    }

    private static let taskReviewDaysKey = "Noodle.taskReview.days"
    private static let sessionStartDatesKey = "Noodle.session.startDates"
    private static let lastInteractionDatesKey = "Noodle.session.lastInteractionDates"
    private static let lastActivityDatesKey = "Noodle.heartbeat.lastActivityDates"
    /// Saved heartbeat times seed the dates: a heartbeat turn counts as activity too.
    private static let lastActiveDatesKey = "Noodle.heartbeat.lastDates"

    private static func loadDates(from defaults: UserDefaults, key: String) -> [UUID: Date] {
        guard let stored = defaults.dictionary(forKey: key) else { return [:] }
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
            guard let id = UUID(uuidString: key), let seconds = value as? TimeInterval else { return nil }
            return (id, Date(timeIntervalSince1970: seconds))
        })
    }

    public func checkHeartbeats() {
        let readyIDs = Set(processes.filter { $0.value.canReceiveHeartbeat }.map(\.key))
        let dueIDs = heartbeatScheduler.takeDueHeartbeats(readyAgentIDs: readyIDs, at: now())
        if !dueIDs.isEmpty { saveHeartbeatActivityDates() }
        for id in dueIDs {
            // Do not start offline/failed bots or enqueue a heartbeat behind real work.
            processes[id]?.heartbeat()
        }
    }

    private static let taskReviewSpacing: TimeInterval = 5 * 60
    private static let taskReviewIdle: TimeInterval = 30 * 60

    /// Called each second with the wake check: every few minutes, gives the old tasks of one idle bot back to it, so
    /// bots never all wake at once. It spends no turn on a bot without any.
    public func checkTaskReviews(repository: WorkspaceRepository) {
        let date = now()
        // Not at launch, when every bot is starting and the person has just opened the app.
        guard let due = nextTaskReview else {
            taskReviewDates = repository.loadTaskReviewDates()
            return nextTaskReview = date.addingTimeInterval(2 * Self.taskReviewSpacing)
        }
        guard taskReviewDays > 0, date >= due else { return }
        nextTaskReview = date.addingTimeInterval(Self.taskReviewSpacing)
        let interval = TimeInterval(taskReviewDays) * 86_400, reviewed = taskReviewDates
        // Heartbeats don't make a bot busy, or one that gets them often would never be idle long enough.
        let idle = processes.filter { id, process in
            process.canReceiveHeartbeat && !neverStarts(id) && !changingAccess.contains(id)
                && date.timeIntervalSince(lastInteractionDates[id] ?? .distantPast) >= Self.taskReviewIdle
                && date.timeIntervalSince(reviewed[id] ?? .distantPast) >= interval
        }.keys.sorted { (reviewed[$0] ?? .distantPast, $0.uuidString) < (reviewed[$1] ?? .distantPast, $1.uuidString) }
        guard !idle.isEmpty else { return }
        Task { [weak self] in
            let review = await Task.detached(priority: .utility) { repository.taskReview(of: idle, reviewed: reviewed, now: date) }.value
            guard let self, let review, !self.isStoppingAll, self.processes[review.agentID]?.canReceiveHeartbeat == true else { return }
            for id in [review.agentID] + review.taskIDs { self.taskReviewDates[id] = date }
            // Anything older no longer holds a review back.
            let kept = max(interval, AgentTaskReview.oldAfter)
            self.taskReviewDates = self.taskReviewDates.filter { date.timeIntervalSince($0.value) < kept }
            try? repository.saveTaskReviewDates(self.taskReviewDates)
            self.wake(review.agentID, note: review.note, repository: repository)
        }
    }

    /// Called each second with the heartbeat check: starts the daily cleanup of old harness sessions when due,
    /// and asks harnesses that were busy for theirs again.
    public func checkSessionCleanup(repository: WorkspaceRepository) {
        let date = now()
        guard let due = nextSessionCleanup else {
            // Not at launch, when every bot is starting and the person has just opened the app.
            nextSessionCleanup = date.addingTimeInterval(10 * 60)
            return
        }
        if date >= due {
            nextSessionCleanup = date.addingTimeInterval(24 * 60 * 60)
            Task { await cleanUpSessions(repository: repository) }
            return
        }
        for (id, owed) in owedSessionCleanups where !runningSessionCleanups.contains(id) {
            owedSessionCleanups[id] = nil
            // Owed only until the next daily round would ask again anyway.
            guard date.timeIntervalSince(owed.cutoff) < HarnessSessionCleanup.retention + 24 * 60 * 60 else { continue }
            Task { await cleanUpSessions(of: owed.agent, repository: repository, before: owed.cutoff, only: owed.providers) }
        }
    }

    /// Deletes every bot's harness sessions unused for `HarnessSessionCleanup.retention`: for each bot, each harness
    /// whose sessions are in its home, whichever it uses now, cleans up its own way; see `HarnessSessionCleaners`.
    /// The bot's temporary folder loses what has gone untouched as long.
    /// Returns once every harness has finished, other than a running one that was busy, which is asked again.
    public func cleanUpSessions(repository: WorkspaceRepository) async {
        let cutoff = now().addingTimeInterval(-HarnessSessionCleanup.retention)
        for agent in (try? repository.loadAgents()) ?? [] {
            await cleanUpSessions(of: agent, repository: repository, before: cutoff, only: nil)
        }
    }

    private func cleanUpSessions(of agent: AgentRecord, repository: WorkspaceRepository, before cutoff: Date,
                                 only providers: Set<HarnessProvider>?) async {
        guard runningSessionCleanups.insert(agent.id).inserted else { return }
        defer { runningSessionCleanups.remove(agent.id) }
        let workspace = repository.directory(forAgentID: agent.id), runtime = repository.storage(for: agent.id).runtime
        let kept = await Task.detached(priority: .utility) { HarnessSessionCleanup.keptSessions(runtime: runtime) }.value
        let context = HarnessSessionCleanupContext(
            agentID: agent.id, workspace: workspace, cutoff: cutoff, kept: kept,
            extendedAccess: accessConfiguration.isExtended(for: agent),
            process: { [weak self] in self?.processes[agent.id] },
            executable: { [weak self] provider in
                guard let self, self.harnesses.isOn(provider) else { return nil }
                return self.installations.first { $0.provider == provider && $0.isAvailable }?.executablePath.map(URL.init(fileURLWithPath:))
            },
            connect: { [connectHarness] in try connectHarness(agent.id, workspace) },
            whileStopped: { [weak self] work in
                guard let self, self.processes[agent.id] == nil, self.cleaningAgents.insert(agent.id).inserted else { return false }
                defer { self.cleaningAgents.remove(agent.id) }
                await work()
                return true
            })
        if providers == nil {
            // Noodle's own, whatever harness the bot uses.
            await Task.detached(priority: .utility) { HarnessSessionCleanup.sweepTemporary(workspace: workspace, before: cutoff) }.value
        }
        var busy = Set<HarnessProvider>()
        for cleaner in HarnessSessionCleaners.all where providers?.contains(cleaner.provider) ?? true {
            guard cleaner.isPresent(in: workspace) else { continue }
            if await cleaner.cleanUp(context) == .busy { busy.insert(cleaner.provider) }
        }
        if !busy.isEmpty { owedSessionCleanups[agent.id] = (agent, cutoff, busy) }
    }

    public func refreshWakes(for agentID: UUID, repository: WorkspaceRepository) {
        changeWakes(of: agentID) { coordinator in
            let schedule = await Task.detached { try? repository.readWakeSchedule(agentID: agentID) }.value
            guard !Task.isCancelled else { return nil }
            guard let schedule else { return coordinator.now().addingTimeInterval(60) }
            if coordinator.unreadWakeChecks.remove(agentID) != nil, schedule.hasUnread {
                coordinator.owedWakes.insert(agentID)
            }
            return schedule.next
        }
    }

    /// Refresh the tool index and tell a resumed session which generated instructions to reread.
    public func observeToolSkills(of broker: ToolBridgeBroker, repository: WorkspaceRepository,
                                  shouldWake: @escaping @MainActor @Sendable (UUID, [String]) -> Bool = { _, _ in true },
                                  agent: @escaping @MainActor @Sendable (UUID) -> AgentRecord?) {
        broker.onSkillsChanged = { [weak self] id, names in
            Task { @MainActor in
                guard let self, let bot = agent(id) else { return }
                _ = try? repository.synchronizeAgentWorkspace(bot)
                if shouldWake(id, names) { self.wake(id, note: AgentWake.toolSkillsUpdatedNote(names), repository: repository) }
            }
        }
    }

    /// Wakes a bot with a note from Noodle, listed with its own wakes; a busy bot gets it once free.
    public func wake(_ agentID: UUID, note: String, repository: WorkspaceRepository) {
        let date = now()
        changeWakes(of: agentID) { coordinator in
            let (delivered, schedule) = await Task.detached {
                ((try? repository.deliverWake(agentID: agentID, note: note, at: date)) != nil,
                 try? repository.readWakeSchedule(agentID: agentID))
            }.value
            if delivered { coordinator.owedWakes.insert(agentID) }
            // If the schedule could not be read, keep the deadline (or retry) already armed for this bot.
            guard let schedule else { return coordinator.wakeDates[agentID] }
            return schedule.next
        }
    }

    /// Wakes bots to introduce themselves in a conversation, once each is ready.
    public func introduce(_ agentIDs: [UUID], in conversationID: UUID, repository: WorkspaceRepository) {
        for id in agentIDs { wake(id, note: AgentWake.introductionNote(in: conversationID), repository: repository) }
    }

    /// Wakes a bot whose scheduled wake is due once it can take a turn; a busy bot keeps it.
    /// Checking only reads dates held in memory, so it can run every second.
    public func checkWakes(repository: WorkspaceRepository) {
        let date = now()
        for (id, due) in wakeDates where due <= date {
            guard let process = processes[id], process.canReceiveHeartbeat else { continue }
            wakeDates[id] = nil
            if unreadWakeChecks.contains(id) {
                refreshWakes(for: id, repository: repository)
                continue
            }
            // The bot reads all due notes together, including any left unread before it restarted.
            let alreadyOwed = owedWakes.remove(id) != nil
            changeWakes(of: id) { coordinator in
                let (fired, next) = await Task.detached {
                    // A failed read or write leaves the wake pending. Retry without polling disk every tick.
                    (try? repository.takeDueWakesAndNextDate(agentID: id, at: date)) ?? (false, date.addingTimeInterval(60))
                }.value
                if fired || alreadyOwed {
                    if let process = coordinator.processes[id], process.canReceiveHeartbeat { process.wake() }
                    else { coordinator.owedWakes.insert(id) }
                }
                return next
            }
        }
        for id in owedWakes {
            guard let process = processes[id], process.canReceiveHeartbeat else { continue }
            owedWakes.remove(id)
            process.wake()
        }
    }

    private func changeWakes(of agentID: UUID, _ change: @escaping @MainActor (AgentRuntimeCoordinator) async -> Date?) {
        let previous = wakeTasks[agentID]
        wakeTasks[agentID] = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let next = await change(self)
            // Removing the bot cancels this; its wakes are then no longer tracked.
            if !Task.isCancelled { wakeDates[agentID] = next }
        }
    }

    /// Waits for wake storage changes already started.
    func settleWakes() async {
        for task in wakeTasks.values { await task.value }
    }

    public var availableInstallations: [HarnessInstallation] {
        installations.filter(\.isAvailable)
    }

    public func checkExternalInstallation(_ provider: HarnessProvider) async {
        #if NOODLE_DEV_HOOKS
        discovery.checkExternalInstallationDuringSimulation(provider)
        #endif
        await refreshInstallations()
    }

    /// Discovery is shared by Settings and bot configuration. Refreshing the
    /// catalogue does not restart agents or launch capability-probe processes.
    public func refreshInstallations() async {
        guard !isRefreshingInstallations else { return }
        isRefreshingInstallations = true
        defer { isRefreshingInstallations = false }
        for provider in HarnessHostInspection.providers { await refreshHostCapabilities(provider) }
        await refreshAppleCapabilities()
        guard !Task.isCancelled else { return }
        // Look after the slow host probes, and again if Noodle installed or removed
        // a harness meanwhile: an earlier snapshot would undo that change.
        let discovery = discovery
        var detected: [HarnessInstallation]
        var changes: Int
        repeat {
            changes = installationChanges
            detected = await Task.detached(priority: .utility) { discovery.discover() }.value
            guard !Task.isCancelled else { return }
        } while changes != installationChanges
        let complete = detected.map { offered(hostInstallations[$0.provider] ?? $0) }
        if installations != complete { installations = complete }
    }

    /// Noodle installed or removed this harness itself. Only its files changed,
    /// so the other harnesses need none of the host probes a full refresh runs.
    @discardableResult
    public func refreshInstallation(_ provider: HarnessProvider) -> HarnessInstallation {
        installationChanges += 1
        // What the Agent Host last reported for this harness is now out of date.
        hostInstallations[provider] = nil
        let installation = offered(discovery.discover(provider))
        installations = installations.map { $0.provider == provider ? installation : $0 }
        return installation
    }

    /// Looks for every harness where `discovery` says from now on, as after an app that names where each is found one
    /// installed.
    public func replaceDiscovery(_ discovery: HarnessDiscovery) {
        self.discovery = discovery
        installationChanges += 1
        let found = discovery.discover().map { offered(hostInstallations[$0.provider] ?? $0) }
        if installations != found { installations = found }
    }

    /// Looks for one harness again after Noodle changed its files or which copy it prefers,
    /// asking the Agent Host too where only it can see the person's own installation.
    @discardableResult
    public func rediscover(_ provider: HarnessProvider) async -> HarnessInstallation {
        let installation = refreshInstallation(provider)
        guard HarnessHostInspection.providers.contains(provider) else { return installation }
        await refreshHostCapabilities(provider)
        return installations.first { $0.provider == provider } ?? installation
    }

    /// Turning a harness on looks for it again and asks for its models; its bots start when next started.
    public func setHarness(_ provider: HarnessProvider, on: Bool) {
        guard harnesses.isOn(provider) != on else { return }
        harnesses.set(provider, on: on)
        installationChanges += 1
        installations = installations.map { $0.provider == provider ? offered(hostInstallations[provider] ?? discovery.discover(provider)) : $0 }
        if on { refreshCapabilities() }
    }

    private func unstartableDetail(_ agent: AgentRecord) -> String {
        guard let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) else {
            return agent.harnessIdentifier == nil ? "Choose a harness in Edit Bot" : "The configured harness is not installed"
        }
        if !Organisation.allows(.harness(provider)) { return "Your organisation doesn't allow \(provider.displayName)." }
        return harnesses.isOn(provider)
            ? "The configured harness is not installed"
            : "\(provider.displayName) is turned off. Turn it on in Settings → Harness."
    }

    public func installation(for agent: AgentRecord) -> HarnessInstallation? {
        guard let identifier = agent.harnessIdentifier,
              let provider = HarnessProvider(rawValue: identifier) else { return nil }
        return installations.first { $0.provider == provider && $0.isAvailable && harnesses.isOn(provider) }
    }

    public func models(for harnessIdentifier: String?) -> [HarnessModel] {
        guard let harnessIdentifier,
              let provider = HarnessProvider(rawValue: harnessIdentifier) else { return [] }
        return modelsByProvider[provider, default: []]
    }

    /// The models a bot on this login can use: an FX profile's own, which follow its Vercel team,
    /// and otherwise the harness's.
    public func models(for harnessIdentifier: String?, profile: UUID?) -> [HarnessModel] {
        guard harnessIdentifier == HarnessProvider.fx.rawValue, let profile,
              profile != HarnessProfileStore.defaultID(.fx) else { return models(for: harnessIdentifier) }
        return fxProfileModels[profile, default: []]
    }

    /// Reads an FX profile's models again, as when it has signed in or changed team.
    public func refreshFxModels(profile: UUID) {
        guard profile != HarnessProfileStore.defaultID(.fx) else { return refreshCapabilities() }
        fxProfileTasks[profile]?.cancel()
        guard let path = availableInstallations.first(where: { $0.provider == .fx })?.executablePath else {
            fxProfileModels[profile] = []
            return
        }
        let load = loadFxProfileModels
        fxProfileTasks[profile] = Task { [weak self] in
            do {
                let models = try await load(profile, path)
                guard !Task.isCancelled else { return }
                self?.fxProfileModels[profile] = models
            } catch {
                // A login that is signed out, or that FX cannot read, offers no models until it can.
                guard !Task.isCancelled else { return }
                self?.fxProfileModels[profile] = []
            }
            self?.fxProfileTasks[profile] = nil
        }
    }

    public func snapshot(for agentID: UUID) -> AgentRuntimeSnapshot {
        snapshotRevisions.read(agentID)
        return latestSnapshots[agentID] ?? AgentRuntimeSnapshot(
            agentID: agentID,
            phase: .offline,
            detail: "Not started"
        )
    }

    public func refresh(agents: [AgentRecord], repository: WorkspaceRepository? = nil) {
        installations = discoveredInstallations()
        let liveIDs = Set(agents.map(\.id))
        heldForLead = heldForLead.filter { liveIDs.contains($0.key) }
        activity.retain(liveIDs)
        usageMeters = usageMeters.filter { liveIDs.contains($0.key) }
        let trackedIDs = Set(processes.keys).union(restartTasks.keys).union(stabilityTasks.keys)
            .union(changingAccess).union(recoveryPending).union(blockedRecoveries).union(blockedRestarts)
        for id in trackedIDs where !liveIDs.contains(id) {
            runtimeIDs[id] = nil
            transitionIDs[id] = nil
            stopProcess(id)
            blockedRestarts.remove(id)
            cancelSupervision(for: id)
            connectionRecoveryAttempts[id] = nil
            changingAccess.remove(id)
            pendingRestarts[id] = nil
            recoveryPending.remove(id)
            blockedRecoveries.remove(id)
            heartbeatScheduler.remove(id)
            saveHeartbeatActivityDates()
            sessionStartDates[id] = nil
            lastInteractionDates[id] = nil
            heartbeatTurns.remove(id)
            signInAnnounced.remove(id)
            forgetSignInRetries(id)
            saveSessionDates()
        }

        harnessFallbacks = harnessFallbacks.filter { liveIDs.contains($0.key) }
        fallbackReturns = fallbackReturns.filter { liveIDs.contains($0.key) }
        pendingSwitch = pendingSwitch.filter { liveIDs.contains($0.key) }
        var changedSelections = Set<UUID>()
        var waitingForUsage = Set<UUID>()
        for agent in agents {
            if discardFallbackAfterEdit(agent, repository: repository) { changedSelections.insert(agent.id) }
            // Archived bots never run, so they have nothing to report until unarchived.
            if archivedAgentIDs.contains(agent.id) || agent.archivedAt != nil { snapshots[agent.id] = nil; continue }
            if blockedRestarts.contains(agent.id) { continue }
            if blockedRecoveries.contains(agent.id), connectionRecoveryAttempts[agent.id] != nil { continue }
            if heldAgents[agent.id] != nil, processes[agent.id] == nil { hold(agent.id); continue }
            if let process = processes[agent.id] {
                // The last process can be a replacement that never started. Keep the original pause
                // and its reset time instead of restarting on a configuration mismatch.
                let hidden = hiddenUsagePause(of: agent.id)
                let pause = hidden ?? snapshots[agent.id]
                if process.snapshot.phase == .failed, pause?.failure == .usageLimit, pause != process.snapshot {
                    waitingForUsage.insert(agent.id)
                    continue
                }
                if let check = checkingFallback[agent.id], check == runtimeIDs[agent.id] { continue }
                if hidden == nil { snapshots[agent.id] = process.snapshot }
            } else if agent.harnessIdentifier == nil {
                snapshots[agent.id] = AgentRuntimeSnapshot(
                    agentID: agent.id,
                    phase: .failed,
                    detail: "Choose a harness in Edit Bot"
                )
            } else if installation(for: agent) != nil {
                let name = HarnessProvider(rawValue: agent.harnessIdentifier ?? "")?.displayName ?? "Harness"
                snapshots[agent.id] = AgentRuntimeSnapshot(
                    agentID: agent.id,
                    phase: .offline,
                    detail: "\(name) is configured"
                )
            } else {
                snapshots[agent.id] = AgentRuntimeSnapshot(
                    agentID: agent.id,
                    phase: .failed,
                    detail: unstartableDetail(agent)
                )
            }
        }
        snapshots = snapshots.filter { liveIDs.contains($0.key) }

        if let repository {
            for agent in agents where !waitingForUsage.contains(agent.id)
                && (changedSelections.contains(agent.id) || processes[agent.id]?.runs(runningAgent(agent)) != true)
                && !blockedRestarts.contains(agent.id)
                && !(blockedRecoveries.contains(agent.id) && connectionRecoveryAttempts[agent.id] != nil) {
                restart(agent: agent, repository: repository)
            }
        }
    }

    public func refreshCapabilities() {
        installations = discoveredInstallations()
        #if NOODLE_DEV_HOOKS
        if let scriptedModels { modelsByProvider = scriptedModels; return }
        #endif
        appleCapabilityTask?.cancel()
        appleCapabilityTask = Task { [weak self] in await self?.refreshAppleCapabilities() }
        for provider in HarnessHostInspection.providers {
            hostCapabilityTasks[provider]?.cancel()
            hostCapabilityTasks[provider] = Task { [weak self] in await self?.refreshHostCapabilities(provider) }
        }
        fxCapabilityTask?.cancel()
        if let path = availableInstallations.first(where: { $0.provider == .fx })?.executablePath {
            fxCapabilityTask = Task { [weak self] in
                do {
                    let models = try await FxModelProbe.load(path: path)
                    guard !Task.isCancelled else { return }
                    self?.modelsByProvider[.fx] = models
                    self?.capabilityErrors[.fx] = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.capabilityErrors[.fx] = error.localizedDescription
                }
            }
        } else { modelsByProvider[.fx] = [] }
        let fxProfiles = ((try? harnessProfiles?.load()) ?? []).filter { $0.provider == .fx }.map(\.id)
        for gone in fxProfileModels.keys where !fxProfiles.contains(gone) { fxProfileModels[gone] = nil }
        for profile in fxProfiles { refreshFxModels(profile: profile) }
        capabilityProbe?.stop()
        capabilityProbe = nil
        capabilityErrors.removeAll()

        if availableInstallations.contains(where: { $0.provider == .claudeCode }) {
            modelsByProvider[.claudeCode] = ClaudeCodeCapabilities.models
        } else {
            modelsByProvider[.claudeCode] = []
            capabilityErrors[.claudeCode] = "Claude Code is not installed"
        }

        guard let installation = availableInstallations.first(where: { $0.provider == .codex }),
              let executablePath = installation.executablePath else {
            modelsByProvider[.codex] = []
            capabilityErrors[.codex] = "Codex is not installed"
            isLoadingCapabilities = false
            return
        }

        isLoadingCapabilities = true
        codexCapabilityTask?.cancel()
        codexCapabilityTask = nil
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            // A Codex that Noodle installed sits in the app's container, where the
            // sandbox lets only the Agent Host run it.
            codexCapabilityTask = Task { [weak self] in
                do {
                    let models = try await FxModelProbe.load(path: executablePath, provider: .codex)
                    guard !Task.isCancelled else { return }
                    self?.modelsByProvider[.codex] = models
                    self?.capabilityErrors[.codex] = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.modelsByProvider[.codex] = []
                    self?.capabilityErrors[.codex] = error.localizedDescription
                }
                self?.isLoadingCapabilities = false
            }
            return
        }
        let probe = CodexCapabilityProbe(executableURL: URL(fileURLWithPath: executablePath),
            codexHome: harnessProfiles.flatMap { store in (try? store.defaultProfile(.codex)).map(store.accountHome) })
        capabilityProbe = probe
        probe.loadModels { [weak self, weak probe] result in
            guard let self, self.capabilityProbe === probe else { return }
            self.capabilityProbe = nil
            self.isLoadingCapabilities = false
            switch result {
            case .success(let models):
                self.modelsByProvider[.codex] = models
                self.capabilityErrors[.codex] = nil
            case .failure(let error):
                self.modelsByProvider[.codex] = []
                self.capabilityErrors[.codex] = error.localizedDescription
            }
        }
    }

    /// Brings every bot's workspace up to date, as a launch does, and tells each bot whose skills this build changed.
    /// The `startAll` that follows does not do it again for a bot done here whose agent.json is as it was; any other
    /// start does, as do those of a bot made or edited since, or one this stopped before, failing on it or an earlier one.
    public func synchronizeWorkspaces(of agents: [AgentRecord], repository: WorkspaceRepository) throws {
        synchronizedWorkspaces = [:]
        var changed: [UUID] = []
        for agent in agents {
            if try repository.synchronizeAgentWorkspace(agent) { changed.append(agent.id) }
            synchronizedWorkspaces[agent.id] = try? Data(contentsOf: repository.storage(for: agent.id).configuration)
        }
        // A bot's session keeps the skills it read; tell it once when this build changed them.
        for id in changed { wake(id, note: AgentWake.skillsUpdatedNote, repository: repository) }
    }

    public func startAll(agents: [AgentRecord], repository: WorkspaceRepository) {
        // TODO(0.102.0, Hub 0.65.0): remove with moveBotSettings. Milestone: Noodle 0.101.0, Hub 0.64.0.
        moveBotSettings(agents: agents, repository: repository)
        isStoppingAll = false
        installations = discoveredInstallations()
        let synchronized = synchronizedWorkspaces
        synchronizedWorkspaces = [:]
        for agent in agents {
            start(agent: agent, repository: repository, synchronized: synchronized[agent.id])
        }
    }

    public func start(agent configured: AgentRecord, repository: WorkspaceRepository) {
        start(agent: configured, repository: repository, synchronized: nil)
    }

    /// `synchronized` is the bot's agent.json when the launch brought its workspace up to date; unchanged, it is not
    /// done again.
    private func start(agent configured: AgentRecord, repository: WorkspaceRepository, synchronized: Data?) {
        guard !isStoppingAll else { return }
        let agent = runningAgent(configured)
        loadBotSettings(agent.id, repository: repository)
        // Whoever lets a held bot go starts it with its unread messages.
        if heldAgents[agent.id] != nil { quietStarts.remove(agent.id); hold(agent.id); return }
        guard !neverStarts(agent.id), processes[agent.id] == nil, !changingAccess.contains(agent.id), !blockedRestarts.contains(agent.id),
              !blockedRecoveries.contains(agent.id), !cleaningAgents.contains(agent.id) else { return }
        if unconfirmedStops[agent.id] != nil {
            restart(agent: configured, repository: repository, sessionRecovery: nil)
            return
        }
        if HarnessProvider(rawValue: agent.harnessIdentifier ?? "")?.supportsRestrictedAccess == false,
           !accessConfiguration.isExtended(for: agent) {
            snapshots[agent.id] = .init(agentID: agent.id, phase: .failed,
                detail: "This harness requires unrestricted access. Allow it in Settings → Bots before starting this bot.")
            return
        }
        do {
            if synchronized == nil || synchronized != (try? Data(contentsOf: repository.storage(for: agent.id).configuration)) {
                try repository.synchronizeAgentWorkspace(agent)
            }
        } catch {
            snapshots[agent.id] = AgentRuntimeSnapshot(agentID: agent.id, phase: .failed,
                detail: "Could not prepare the bot's workspace. Check its managed skill directories before retrying.")
            return
        }
        unreadWakeChecks.insert(agent.id)
        refreshWakes(for: agent.id, repository: repository)
        guard let installation = installation(for: agent),
              let executablePath = installation.executablePath else {
            snapshots[agent.id] = AgentRuntimeSnapshot(
                agentID: agent.id,
                phase: .failed,
                detail: unstartableDetail(agent)
            )
            return
        }

        do {
            try HarnessHandoff.enter(repository.storage(for: agent.id).sessionState(provider: installation.provider,
                extendedAccess: accessConfiguration.isExtended(for: agent)))
        } catch {
            snapshots[agent.id] = AgentRuntimeSnapshot(agentID: agent.id, phase: .failed,
                detail: "Could not prepare the bot's session on \(installation.provider.displayName). Use Kick to retry.")
            return
        }

        restartTasks.removeValue(forKey: agent.id)?.cancel()
        let runtimeID = UUID()
        runtimeIDs[agent.id] = runtimeID
        activity.log(for: agent.id).start(installation.provider)
        usageMeters[agent.id] = UsageMeter()
        let profile = runningProfile(for: configured, repository: repository)
        let process = makeProcess(AgentRuntimeLaunch(
            agent: agent, provider: installation.provider,
            executableURL: URL(fileURLWithPath: executablePath), workspaceURL: repository.directory(for: agent),
            extendedAccess: accessConfiguration.isExtended(for: agent),
            appsEnabled: accessConfiguration.appsEnabled(for: agent),
            recoverInterruptedWork: pendingSwitch[agent.id] == nil ? recoveryPending.remove(agent.id) != nil : recoveryPending.contains(agent.id),
            onSnapshot: runtimeSnapshotHandler(for: agent.id, runtimeID: runtimeID, agent: configured, repository: repository),
            onHeartbeat: { [weak self] in
                guard let self, self.runtimeIDs[agent.id] == runtimeID else { return }
                self.recordHeartbeat(for: agent.id)
            },
            onUnexpectedTermination: { [weak self] terminated, detail, needsRecovery in
                self?.runtimeTerminated(terminated, agent: configured, repository: repository,
                    detail: detail, needsRecovery: needsRecovery)
            },
            onModel: { [weak self] id, reason in
                guard let self, self.runtimeIDs[agent.id] == runtimeID else { return }
                if let id, !FxProtocol.validIdentifier(id) || id == "<synthetic>" { return }
                let name = id.flatMap { model in
                    self.models(for: installation.provider.rawValue, profile: profile).first { $0.id == model }?.displayName
                        ?? RemoteModelID(model)?.modelID
                }
                self.activity.log(for: agent.id).report(model: id, displayName: name, reason: reason)
            },
            onActivity: { [weak self] message in
                guard let self, self.runtimeIDs[agent.id] == runtimeID else { return }
                self.activity.record(message, provider: installation.provider, agentID: agent.id)
                self.recordUsage(message, provider: installation.provider, profile: profile, agent: agent)
                self.recordSubscriptionUsage(message, provider: installation.provider, profile: profile)
            }, profileOverride: harnessFallbacks[agent.id].map { $0.profile ?? HarnessProfileStore.defaultID($0.current) },
            onBedrock: installation.provider.supportsBedrock && (try? harnessProfiles?.validated(
                profile ?? HarnessProfileStore.defaultID(installation.provider), for: installation.provider))?.bedrock != nil))
        processes[agent.id] = process
        process.start()
        // After Stop, unread messages wait for the next time something wakes the bot.
        if quietStarts.remove(agent.id) == nil {
            recoverUnreadMessages(for: agent, process: processes[agent.id], repository: repository)
        }
    }

    /// Charged to the login the bot runs on, its harness's default one under that login's own ID.
    private func recordUsage(_ message: [String: Any], provider: HarnessProvider, profile: UUID?, agent: AgentRecord) {
        guard let onUsage else { return }
        let date = now()
        let readings = usageMeters[agent.id, default: UsageMeter()].readings(message, provider: provider) {
            recordedUsage?($0) ?? [:]
        }
        for reading in readings {
            onUsage(UsageSample(date: date, agentID: agent.id, agentName: agent.displayName, harness: provider.rawValue,
                model: reading.model.isEmpty ? agent.modelIdentifier ?? "" : reading.model,
                tokens: reading.tokens, costUSD: reading.costUSD, session: reading.session,
                profile: profile ?? HarnessProfileStore.defaultID(provider)))
        }
    }

    /// Reports the tasks a bot has done, for hosts to call when one of its tasks changes. The ledger counts each once,
    /// under the login the bot runs on now.
    public func recordFinishedTasks(of agentID: UUID, repository: WorkspaceRepository) {
        guard let onUsage, let agent = try? repository.loadAgents().first(where: { $0.id == agentID }),
              let login = runningLogin(for: agent, repository: repository) else { return }
        for task in (try? repository.loadTasks(agentID: agentID)) ?? [] where task.state == .done {
            onUsage(UsageSample(date: task.updatedAt, agentID: agentID, agentName: agent.displayName, harness: login.provider.rawValue,
                model: agent.modelIdentifier ?? "", tokens: UsageTokens(), costUSD: nil,
                profile: login.profile ?? HarnessProfileStore.defaultID(login.provider), taskID: task.id))
        }
    }

    /// Usage is charged to the actual login, including a temporary fallback profile.
    private func recordSubscriptionUsage(_ message: [String: Any], provider: HarnessProvider, profile: UUID?) {
        guard SubscriptionUsage.isReport(message, provider: provider) else { return }
        subscriptionUsage.record(message, provider: provider, profile: profile, at: now())
    }

    public func runningProfile(for agent: AgentRecord, repository: WorkspaceRepository) -> UUID? {
        runningLogin(for: agent, repository: repository)?.profile
    }

    /// Keys for the Amazon Bedrock login a bot runs on, for its Messenger to hand its harness; see
    /// `MessengerBroker.awsCredentials`. Only the login the bot is running on now is ever used.
    public func bedrockCredentials(for agentID: UUID, repository: WorkspaceRepository) async -> MessengerCommandResult {
        guard let agent = (try? repository.loadAgents())?.first(where: { $0.id == agentID }),
              let login = runningLogin(for: agent, repository: repository), login.provider.supportsBedrock,
              let store = harnessProfiles,
              case let id = login.profile ?? HarnessProfileStore.defaultID(login.provider),
              let bedrock = (try? store.validated(id, for: login.provider))?.bedrock else {
            HarnessLoginLog.logger.notice("bedrock keys refused bot=\(agentID.uuidString, privacy: .public) login-not-bedrock")
            return .init(exitCode: 2, standardError: "messenger: This bot’s login does not use Amazon Bedrock.\n")
        }
        do {
            let keys = try await bedrockLogins.credentials(profile: id, login: bedrock)
            HarnessLoginLog.logger.notice("bedrock keys handed bot=\(agentID.uuidString, privacy: .public) profile=\(id.uuidString.prefix(8), privacy: .public)")
            return .init(exitCode: 0, standardOutput: keys + "\n")
        } catch {
            HarnessLoginLog.logger.notice("bedrock keys failed bot=\(agentID.uuidString, privacy: .public) \(error.localizedDescription, privacy: .public)")
            return .init(exitCode: 1, standardError: "messenger: \(error.localizedDescription)\n")
        }
    }

    public func runningLogin(for agent: AgentRecord, repository: WorkspaceRepository) -> HarnessFallbackTarget? {
        if let fallback = harnessFallbacks[agent.id] { return .init(provider: fallback.current, profile: fallback.profile) }
        guard let provider = HarnessProvider(rawValue: agent.harnessIdentifier ?? "") else { return nil }
        return .init(provider: provider, profile: try? repository.loadAgentHarnessProfile(agent))
    }

    /// Organize waits for an idle bot, like a heartbeat, so it never cuts into work.
    public func canOrganize(_ agentID: UUID) -> Bool {
        processes[agentID]?.canReceiveHeartbeat == true && !changingAccess.contains(agentID)
    }

    public func organize(_ agentID: UUID) {
        guard canOrganize(agentID) else { return }
        processes[agentID]?.organize()
    }

    /// How long Stop lets a harness end its turn before restarting it anyway.
    static let stopGracePeriod: Duration = .seconds(5)

    /// Whether the person can stop the bot now: it runs here, is working, and is not being stopped already.
    public func canStopTurn(_ agentID: UUID) -> Bool {
        // The snapshot it shows, so menus follow it.
        guard !isStoppingAll, processes[agentID] != nil else { return false }
        return snapshot(for: agentID).phase == .working && stoppingTurns[agentID] == nil && !changingAccess.contains(agentID)
    }

    /// Stop: ends the turn the bot is working on, as the person asked. The harness cancels the turn, then
    /// restarts with the same session once the turn has ended, or after `stopGracePeriod`, so no sub-agent or
    /// background command it started keeps running. The bot goes back to idle, does not resume the turn, and
    /// leaves its unread messages for the next time it is woken. Answers whether there was a turn to stop.
    @discardableResult
    public func stopTurn(agent: AgentRecord, repository: WorkspaceRepository) -> Bool {
        guard canStopTurn(agent.id), let process = processes[agent.id] else { return false }
        onStopTurn?(agent.id)
        messageDelivery.cancel(for: agent.id)
        // Until a message arrives, which still wakes it.
        quietStarts.insert(agent.id)
        let runtimeID = runtimeIDs[agent.id]
        stoppingTurns[agent.id] = StoppingTurn(restart: { [weak self] in
            guard let self, self.runtimeIDs[agent.id] == runtimeID else { return }
            self.restart(agent: agent, repository: repository, sessionRecovery: nil, discardTurn: true)
        })
        guard process.cancelTurn() else {
            finishStop(agent.id)
            return true
        }
        stoppingTurns[agent.id]?.timeout = Task { [weak self, sleep] in
            do { try await sleep(Self.stopGracePeriod) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finishStop(agent.id)
        }
        return true
    }

    /// Restarts the harness of a bot the person stopped, once its turn ended or its time ran out.
    private func finishStop(_ agentID: UUID) {
        guard let stopping = stoppingTurns.removeValue(forKey: agentID) else { return }
        stopping.timeout?.cancel()
        stopping.restart()
    }

    /// Ordinary Kick remains immediate; replacing a missing session requires a
    /// concrete confirmation. Account failures explain the prerequisite first.
    public func kick(agent: AgentRecord, repository: WorkspaceRepository) -> AgentKickRequest? {
        guard !isStoppingAll, !changingAccess.contains(agent.id) else { return nil }
        // Kick takes a bot on a fallback back to its own harness at once; if that is still out
        // of usage, the bot falls back again.
        if let fallback = harnessFallbacks.removeValue(forKey: agent.id) {
            usageExhaustedUntil[fallback.primaryKey] = nil
            connectionRecoveryAttempts[agent.id] = nil
            forgetSignInRetries(agent.id)
            pendingSwitch[agent.id] = (fallback.savedLogin, "Back on \(fallbackName(fallback.savedLogin, repository: repository))", nil)
            restart(agent: agent, repository: repository, sessionRecovery: nil, retryFailedStop: true)
            return nil
        }
        guard snapshot(for: agent.id).canKick else { return nil }
        connectionRecoveryAttempts[agent.id] = nil
        // Retry Now resets the sign-in retries; until it is chosen, they keep their pace.
        if let failure = snapshot(for: agent.id).failure, failure != .recoveryFailed {
            return AgentKickRequest(agent: agent, failure: failure, runtimeID: runtimeIDs[agent.id],
                lifecycleID: lifecycleID, extendedAccess: accessConfiguration.isExtended(for: agent))
        }
        forgetSignInRetries(agent.id)
        restart(agent: agent, repository: repository,
            sessionRecovery: snapshot(for: agent.id).failure == .recoveryFailed ? sessionRecovery(.retry, for: agent) : nil,
            retryFailedStop: true)
        return nil
    }

    /// What signing in again answers for a bot waiting for sign-in, as Kick's request does but without Kick's own
    /// steps: a bot on a fallback stays on it, since the fallback's login is the one to sign in.
    /// A bot paused on a usage limit whose fallback is signed out gets that fallback's sign-in instead.
    public func signInRequest(agent: AgentRecord) -> AgentKickRequest? {
        guard !isStoppingAll, !changingAccess.contains(agent.id), snapshot(for: agent.id).phase == .failed else { return nil }
        let fallback = signedOutFallback(for: agent.id)
        guard snapshot(for: agent.id).failure == .authenticationRequired || fallback != nil else { return nil }
        var request = AgentKickRequest(agent: agent, failure: snapshot(for: agent.id).failure ?? .authenticationRequired,
            runtimeID: runtimeIDs[agent.id], lifecycleID: lifecycleID, extendedAccess: accessConfiguration.isExtended(for: agent))
        request.fallbackLogin = fallback
        return request
    }

    /// The fallback login a bot paused on a usage limit would continue on, once signed in; nil for any other pause.
    public func signedOutFallback(for agentID: UUID) -> HarnessFallbackTarget? {
        let snapshot = snapshot(for: agentID)
        guard snapshot.phase == .failed, snapshot.failure == .usageLimit, snapshot.fallbackNeedsSignIn != nil else { return nil }
        return signedOutFallbacks[agentID]
    }

    /// Only harnesses with a saved ACP session have recovery to prepare; the rest simply restart.
    private func sessionRecovery(_ recovery: SessionRecovery, for agent: AgentRecord) -> SessionRecovery? {
        let provider = runningAgent(agent).harnessIdentifier.flatMap(HarnessProvider.init(rawValue:))
        return provider?.recoversACPSessions == true ? recovery : nil
    }

    public func confirmKick(_ request: AgentKickRequest, repository: WorkspaceRepository) {
        let agent = request.agent
        // A bot waiting for sign-in may have been started again in the background, and refused, while
        // the alert was open; it still waits, so Retry Now retries. Other requests are for that runtime only.
        guard !isStoppingAll, !changingAccess.contains(agent.id), lifecycleID == request.lifecycleID,
              runtimeIDs[agent.id] == request.runtimeID || request.failure == .authenticationRequired,
              snapshot(for: agent.id).phase == .failed, snapshot(for: agent.id).failure == request.failure,
              processes[agent.id]?.runs(runningAgent(agent)) ?? true,
              accessConfiguration.isExtended(for: agent) == request.extendedAccess else { return }
        forgetSignInRetries(agent.id)
        let recovery: SessionRecovery
        switch request.failure {
        case .missingSession(let sessionID): recovery = .replace(sessionID)
        case .authenticationRequired:
            // The person asked for this try, so the host must not refuse it on a refusal noted earlier.
            if let provider = HarnessProvider(rawValue: runningAgent(agent).harnessIdentifier ?? "") {
                RestrictedHarnessStorage.forgetRefusedLogin(provider: provider, workspace: repository.directory(for: agent))
            }
            recovery = .retry
        case .usageLimit, .recoveryFailed, .modelUnavailable: recovery = .retry
        case .safetyStop:
            restart(agent: agent, repository: repository, sessionRecovery: nil, retryFailedStop: true)
            return
        }
        restart(agent: agent, repository: repository, sessionRecovery: sessionRecovery(recovery, for: agent))
    }

    /// A sign-in in Settings retries at once the bots waiting on that login, as Retry Now would.
    /// `profile` is nil for the harness's Default login.
    public func retryAfterSignIn(provider: HarnessProvider, profile: UUID?, agents: [AgentRecord], repository: WorkspaceRepository) {
        guard !isStoppingAll else { return }
        let target = HarnessFallbackTarget(provider: provider, profile: profile)
        nextPausedLoginCheck[target] = nil
        for agent in agents {
            if var fallback = harnessFallbacks[agent.id], fallback.refusedUntil.removeValue(forKey: target) != nil {
                if target == fallback.savedLogin { fallback.returnAfter = now() }
                harnessFallbacks[agent.id] = fallback
            }
            let hidden = hiddenUsagePause(of: agent.id)
            if signedOutFallback(for: agent.id) == target || hidden?.fallbackNeedsSignIn != nil && signedOutFallbacks[agent.id] == target,
               !changingAccess.contains(agent.id) {
                // Its own login is still used up, so the restart moves on to the login just signed in.
                restart(agent: agent, repository: repository, sessionRecovery: sessionRecovery(.retry, for: agent))
                continue
            }
            guard snapshot(for: agent.id).phase == .failed, snapshot(for: agent.id).failure == .authenticationRequired,
                  !changingAccess.contains(agent.id),
                  runningAgent(agent).harnessIdentifier == provider.rawValue,
                  runningProfile(for: agent, repository: repository) == target.profile else { continue }
            forgetSignInRetries(agent.id)
            if returnToUsagePause(agent, repository: repository) { continue }
            RestrictedHarnessStorage.forgetRefusedLogin(provider: provider, workspace: repository.directory(for: agent))
            restart(agent: agent, repository: repository, sessionRecovery: sessionRecovery(.retry, for: agent))
        }
    }

    /// Replaces the bot's harness session with a fresh one, keeping its workspace, memory and messages.
    public func startNewSession(agent: AgentRecord, repository: WorkspaceRepository) {
        guard !neverStarts(agent.id) else { return }
        connectionRecoveryAttempts[agent.id] = nil
        if queueRestartIfStopping(agent, resetThread: true) { return }
        restart(agent: agent, repository: repository, resetThread: true, sessionRecovery: nil, retryFailedStop: true)
    }

    /// Starts a fresh session for idle bots whose session is older than the configured age.
    /// Only a bot that could take a heartbeat is idle: never mid-turn or with work queued.
    private func checkSessionRollovers(agents: [AgentRecord], repository: WorkspaceRepository) {
        guard !isStoppingAll else { return }
        let policy = AgentSessionRollover.load(from: defaults), date = now()
        var seeded = false
        for agent in agents {
            guard let process = processes[agent.id] else { continue }
            let started: Date
            if let known = sessionStartDates[agent.id] { started = known } else {
                // Sessions from before this was tracked count from now.
                started = date
                sessionStartDates[agent.id] = date
                seeded = true
            }
            guard policy.isEnabled, process.canReceiveHeartbeat, !changingAccess.contains(agent.id),
                  !neverStarts(agent.id),
                  policy.isDue(sessionStarted: started, lastInteraction: lastInteractionDates[agent.id] ?? started, at: date)
            else { continue }
            startNewSession(agent: agent, repository: repository)
        }
        if seeded { saveSessionDates() }
    }

    public func restart(
        agent: AgentRecord,
        repository: WorkspaceRepository,
        resetThread: Bool = false
    ) {
        discardFallbackAfterEdit(agent, repository: repository)
        connectionRecoveryAttempts[agent.id] = nil
        if queueRestartIfStopping(agent, resetThread: resetThread) { return }
        restart(agent: agent, repository: repository, resetThread: resetThread, sessionRecovery: nil)
    }

    private func queueRestartIfStopping(_ agent: AgentRecord, resetThread: Bool) -> Bool {
        guard changingAccess.contains(agent.id) else { return false }
        pendingRestarts[agent.id] = PendingRestart(agent: agent,
            resetThread: resetThread || pendingRestarts[agent.id]?.resetThread == true)
        return true
    }

    private enum SessionRecovery { case replace(String), retry }

    /// Where the harness the bot runs on now keeps its session, and beside it the mark of an unfinished turn.
    private func sessionState(of agent: AgentRecord, repository: WorkspaceRepository) -> URL {
        let running = runningAgent(agent)
        let provider = HarnessProvider(rawValue: running.harnessIdentifier ?? "") ?? .codex
        return repository.storage(for: agent.id).sessionState(provider: provider,
            extendedAccess: accessConfiguration.isExtended(for: running))
    }

    private func restart(
        agent: AgentRecord,
        repository: WorkspaceRepository,
        resetThread requestedReset: Bool = false,
        sessionRecovery: SessionRecovery?,
        pauseAfterStop: Bool = false,
        retryFailedStop: Bool = false,
        discardTurn: Bool = false,
        scheduleAfterStop: (detail: String, immediately: Bool)? = nil
    ) {
        guard !isStoppingAll, !changingAccess.contains(agent.id),
              !blockedRestarts.contains(agent.id) || retryFailedStop else { return }
        let deferredRestart = pendingRestarts.removeValue(forKey: agent.id)
        let resetThread = requestedReset || deferredRestart?.resetThread == true
        blockedRecoveries.remove(agent.id)
        if pauseAfterStop { blockedRecoveries.insert(agent.id) }
        cancelSupervision(for: agent.id, resetAttempts: scheduleAfterStop == nil)
        changingAccess.insert(agent.id)
        let transitionID = UUID()
        transitionIDs[agent.id] = transitionID
        let lifecycle = lifecycleID
        let recoveryHarness = runningAgent(agent).harnessIdentifier
        runtimeIDs[agent.id] = nil
        let old = processes[agent.id] ?? unconfirmedStops[agent.id]
        // A stopped turn is over: the bot does not resume it.
        if discardTurn { recoveryPending.remove(agent.id) }
        else if !resetThread, old?.hasInterruptedWork == true { recoveryPending.insert(agent.id) }
        let finish: (Bool) -> Void = { [weak self] stopped in
            guard let self else { return }
            guard self.lifecycleID == lifecycle, self.transitionIDs[agent.id] == transitionID else { return }
            self.changingAccess.remove(agent.id)
            self.transitionIDs[agent.id] = nil
            let pending = self.pendingRestarts.removeValue(forKey: agent.id)
            let agent = pending?.agent ?? agent
            let resetThread = resetThread || pending?.resetThread == true
            if stopped {
                self.blockedRestarts.remove(agent.id)
                if pending != nil { self.blockedRecoveries.remove(agent.id) }
                // Only once the harness is gone, so it cannot mark the turn unfinished again.
                if discardTurn {
                    try? FileManager.default.removeItem(at: self.sessionState(of: agent, repository: repository)
                        .appendingPathExtension("unfinished"))
                }
                if pauseAfterStop, pending == nil {
                    self.snapshots[agent.id] = .init(agentID: agent.id, phase: .failed,
                        detail: "Codex could not reconnect after two automatic restarts. Use Kick to retry. Unfinished work is preserved.")
                    return
                }
                // The old harness can still write its session until it confirms the stop.
                if resetThread {
                    self.recoveryPending.remove(agent.id)
                    self.sessionStartDates[agent.id] = self.now()
                    self.saveSessionDates()
                    let state = self.sessionState(of: agent, repository: repository)
                    try? FileManager.default.removeItem(at: state)
                    try? FileManager.default.removeItem(at: state.appendingPathExtension("unfinished"))
                }
                // A model edit keeps the recovery the person confirmed; changing harness or asking
                // for a fresh session replaces it, so the old session ID cannot affect another harness.
                if let sessionRecovery, !resetThread, self.runningAgent(agent).harnessIdentifier == recoveryHarness {
                    do {
                        let storage = repository.storage(for: agent.id)
                        try storage.validate()
                        let running = self.runningAgent(agent)
                        guard let provider = running.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)),
                              provider.recoversACPSessions else {
                            throw HarnessSetupError("This harness does not support session recovery through Kick.")
                        }
                        let state = storage.sessionState(provider: provider,
                            extendedAccess: self.accessConfiguration.isExtended(for: running))
                        switch sessionRecovery {
                        case .replace(let sessionID): try ACPSessionState.prepareRecovery(at: state, replacing: sessionID)
                        case .retry: try ACPSessionState.allowRecoveryRetry(at: state)
                        }
                    } catch {
                        self.blockedRecoveries.insert(agent.id)
                        self.snapshots[agent.id] = .init(agentID: agent.id, phase: .failed,
                            detail: "Could not prepare recovery. Your messages and files are preserved. Choose Kick to check again.",
                            failure: .recoveryFailed)
                        return
                    }
                }
                if let scheduleAfterStop, pending == nil {
                    self.scheduleRestart(agent: agent, repository: repository,
                        detail: scheduleAfterStop.detail, immediately: scheduleAfterStop.immediately)
                } else {
                    self.start(agent: agent, repository: repository)
                }
            }
            else {
                // Retry the requested reset only after the old runtime confirms shutdown.
                if resetThread {
                    self.pendingRestarts[agent.id] = PendingRestart(agent: agent, resetThread: true)
                }
                self.blockedRestarts.insert(agent.id)
                self.snapshots[agent.id] = .init(agentID: agent.id, phase: .failed, detail: "The previous runtime could not be stopped. Use Kick to retry.")
            }
        }
        stopProcess(agent.id, completion: finish)
    }

    public func notify(_ agents: [AgentRecord], repository: WorkspaceRepository, interrupting: Set<UUID> = []) {
        guard !isStoppingAll else { return }
        for agent in agents where !neverStarts(agent.id) {
            heldForLead[agent.id] = nil
            quietStarts.remove(agent.id)
            recordActivity(for: agent.id)
            recordInteraction(for: agent.id)
            if processes[agent.id] == nil {
                start(agent: agent, repository: repository)
            }
            if let process = processes[agent.id] {
                messageDelivery.notify(process, repository: repository, interrupt: interrupting.contains(agent.id))
            }
        }
    }

    /// Wakes a conversation's bots for a person's new message: in a group with a lead, the lead and any bot the
    /// message names at once, the others after `GroupLead.headStart`.
    public func notify(_ agents: [AgentRecord], in conversation: BotConversation, body: String,
                       repository: WorkspaceRepository, interrupt: Bool = false) {
        guard !isStoppingAll else { return }
        let order = GroupLead.wakeOrder(agents, in: conversation, body: body)
        let targets = interrupt ? GroupLead.interruptionTargets(agents, in: conversation, body: body) : []
        notify(order.now, repository: repository, interrupting: targets)
        guard !order.later.isEmpty else { return }
        let hold = UUID()
        for agent in order.later { heldForLead[agent.id] = hold }
        Task { @MainActor [weak self, sleep] in
            do { try await sleep(GroupLead.headStart) } catch { return }
            guard let self else { return }
            // A newer message holds them again, and wakes them itself.
            let released = order.later.filter { self.heldForLead[$0.id] == hold }
            for agent in released { self.heldForLead[agent.id] = nil }
            self.notify(released, repository: repository, interrupting: targets)
        }
    }

    public func startVoiceCall(agentID: UUID, _ request: VoiceCallRequest,
                               events: @escaping @MainActor (VoiceCallEvent) -> Void) throws {
        guard let process = processes[agentID] else { throw VoiceCallUnavailable() }
        try process.startVoiceCall(request, events: events)
        recordActivity(for: agentID)
        recordInteraction(for: agentID)
    }

    public func sendToVoiceCall(agentID: UUID, _ text: String) {
        processes[agentID]?.sendToVoiceCall(text)
    }

    public func endVoiceCall(agentID: UUID) {
        processes[agentID]?.endVoiceCall()
    }

    public func stop(agentID: UUID, revokeAccess: Bool = true) {
        connectionRecoveryAttempts[agentID] = nil
        blockedRecoveries.remove(agentID)
        runtimeIDs[agentID] = nil
        cancelSupervision(for: agentID)
        recoveryPending.remove(agentID)
        quietStarts.remove(agentID)
        heldForLead[agentID] = nil
        changingAccess.remove(agentID)
        transitionIDs[agentID] = nil
        pendingRestarts[agentID] = nil
        // Its agent.json goes with it.
        if revokeAccess { accessConfiguration.remove(agentID) }
        stopProcess(agentID)
        blockedRestarts.remove(agentID)
        snapshots.removeValue(forKey: agentID)
        harnessFallbacks.removeValue(forKey: agentID)
        fallbackReturns.removeValue(forKey: agentID)
        checkingFallback[agentID] = nil
        pendingSwitch[agentID] = nil
        signInAnnounced.remove(agentID)
        forgetSignInRetries(agentID)
        heartbeatScheduler.remove(agentID)
        saveHeartbeatActivityDates()
        lastActiveDates.removeValue(forKey: agentID)
        saveLastActiveDates()
        wakeDates.removeValue(forKey: agentID)
        unreadWakeChecks.remove(agentID)
        owedWakes.remove(agentID)
        wakeTasks.removeValue(forKey: agentID)?.cancel()
    }

    /// Retain the child across releases, edits and host shutdown until its harness confirms exit.
    /// The harness coalesces concurrent stop requests and lets all waiters know the result.
    private func stopProcess(_ id: UUID, completion: @escaping (Bool) -> Void = { _ in }) {
        guard let process = processes.removeValue(forKey: id) ?? unconfirmedStops[id] else { completion(true); return }
        unconfirmedStops[id] = process
        process.stop { [weak self] stopped in
            if stopped, self?.unconfirmedStops[id] === process { self?.unconfirmedStops[id] = nil }
            completion(stopped)
        }
    }

    public func stopAll() {
        messageDelivery.cancelAll()
        fxCapabilityTask?.cancel()
        fxProfileTasks.values.forEach { $0.cancel() }
        hostCapabilityTasks.values.forEach { $0.cancel() }
        isStoppingAll = true
        heldForLead.removeAll()
        lifecycleID = UUID()
        runtimeIDs.removeAll()
        checkingFallback.removeAll()
        pendingSwitch.removeAll()
        changingAccess = []
        transitionIDs.removeAll()
        pendingRestarts.removeAll()
        capabilityProbe?.stop()
        capabilityProbe = nil
        restartTasks.values.forEach { $0.cancel() }
        restartTasks.removeAll()
        stabilityTasks.values.forEach { $0.cancel() }
        stabilityTasks.removeAll()
        restartAttempts.removeAll()
        connectionRecoveryAttempts.removeAll()
        recoveryPending.removeAll()
        blockedRecoveries.removeAll()
        // A subsequent start retries a failed stop before launching another process.
        blockedRestarts.removeAll()
        for id in Set(processes.keys).union(unconfirmedStops.keys) { stopProcess(id) }
        snapshots = snapshots.mapValues {
            AgentRuntimeSnapshot(agentID: $0.agentID, phase: .offline, detail: "Stopped")
        }
    }

    public func reconcile(agents: [AgentRecord], repository: WorkspaceRepository, immediately: Bool = false) {
        guard !isStoppingAll else { return }
        applyOrganisationPolicy(agents: agents, repository: repository)
        defer { checkPausedLogins(of: agents, repository: repository) }
        for agent in agents where !neverStarts(agent.id) {
            if let check = checkingFallback[agent.id], check == runtimeIDs[agent.id] { continue }
            if returnFromFallbackIfReady(agent, repository: repository) { continue }
            guard installation(for: runningAgent(agent)) != nil else { continue }
            // A bot waiting on the person for a reported failure keeps it until Kick; restarting
            // cannot answer a safety stop. A sign-in or usage coming back restarts it by itself.
            if processes[agent.id]?.snapshot.phase == .failed, let paused = snapshots[agent.id], let failure = paused.failure {
                if failure == .authenticationRequired { retryOnceSignedIn(agent, repository: repository) }
                if failure == .usageLimit { retryOnceUsageIsBack(agent, snapshot: paused, repository: repository) }
                continue
            }
            if let process = processes[agent.id], process.isAlive {
                if process.configuration.harnessIdentifier == HarnessProvider.codex.rawValue,
                   process.snapshot.phase == .working,
                   let since = process.snapshot.reconnectingSince,
                   now().timeIntervalSince(since) >= 10 * 60,
                   !changingAccess.contains(agent.id), !blockedRecoveries.contains(agent.id) {
                    let attempts = connectionRecoveryAttempts[agent.id] ?? 0
                    connectionRecoveryAttempts[agent.id] = attempts + 1
                    restart(agent: agent, repository: repository, resetThread: false, sessionRecovery: nil,
                            pauseAfterStop: attempts >= 2)
                }
                continue
            }
            if processes[agent.id] != nil {
                restart(agent: agent, repository: repository, sessionRecovery: nil,
                    scheduleAfterStop: ("Runtime connection was lost", immediately))
                continue
            }
            if immediately {
                restartTasks.removeValue(forKey: agent.id)?.cancel()
            }
            guard restartTasks[agent.id] == nil,
                  !changingAccess.contains(agent.id),
                  !blockedRestarts.contains(agent.id), !blockedRecoveries.contains(agent.id) else { continue }
            scheduleRestart(agent: agent, repository: repository, detail: "Runtime connection was lost", immediately: immediately)
        }
        checkSessionRollovers(agents: agents, repository: repository)
    }

    /// Stops what the organisation's policy no longer allows, keeping everything for when it does again: a bot
    /// on a harness it blocks stops at once, and one running with unrestricted access restarts with the access
    /// allowed now, also when it was turned on or off outside the app. `reconcile` starts them again once allowed.
    private func applyOrganisationPolicy(agents: [AgentRecord], repository: WorkspaceRepository) {
        let turnedOn = defaults.bool(forKey: AgentAccessConfiguration.unrestrictedAccessKey)
        if turnedOn != accessConfiguration.unrestrictedAccessTurnedOn { accessConfiguration.unrestrictedAccessTurnedOn = turnedOn }
        let unrestricted = accessConfiguration.allowsUnrestrictedAccess
        let accessChanged = unrestricted != unrestrictedAccessAllowed
        unrestrictedAccessAllowed = unrestricted
        let allowed = Set(HarnessProvider.allCases.filter { Organisation.allows(.harness($0)) })
        if allowed != allowedHarnesses {
            // Pickers and Settings list only what is allowed; one allowed again is looked for and asked for its models.
            let added = !allowed.subtracting(allowedHarnesses).isEmpty
            allowedHarnesses = allowed
            installationChanges += 1
            installations = discoveredInstallations()
            if added { refreshCapabilities() }
        }
        for agent in agents {
            if let fallback = harnessFallbacks[agent.id], !allowed.contains(fallback.current) { harnessFallbacks[agent.id] = nil }
            guard let process = processes[agent.id], !changingAccess.contains(agent.id) else { continue }
            if let provider = HarnessProvider(rawValue: process.configuration.harnessIdentifier ?? ""), !allowed.contains(provider) {
                stopForPolicy(process)
                if !blockedRestarts.contains(agent.id) {
                    snapshots[agent.id] = .init(agentID: agent.id, phase: .failed, detail: unstartableDetail(runningAgent(agent)))
                }
            } else if accessChanged, accessConfiguration.isGranted(for: process.configuration) {
                restart(agent: agent, repository: repository, sessionRecovery: nil)
            }
        }
    }

    /// Editing the saved login supersedes the fallback, even when both use the same harness.
    @discardableResult
    private func discardFallbackAfterEdit(_ agent: AgentRecord, repository: WorkspaceRepository?) -> Bool {
        guard let fallback = harnessFallbacks[agent.id] else { return false }
        if agent.harnessIdentifier == fallback.primary.rawValue {
            guard let repository else { return false }
            do {
                let profile = try repository.loadAgentHarnessProfile(agent)
                guard HarnessFallbackTarget(provider: fallback.primary, profile: profile) != fallback.savedLogin else { return false }
            } catch { return false }
        }
        harnessFallbacks[agent.id] = nil
        return true
    }

    /// A profile switch keeps the bot's model and effort; a harness switch uses the new defaults.
    func runningAgent(_ agent: AgentRecord) -> AgentRecord {
        guard let fallback = harnessFallbacks[agent.id], agent.harnessIdentifier == fallback.primary.rawValue else { return agent }
        var running = agent
        running.harnessIdentifier = fallback.current.rawValue
        if fallback.current != fallback.primary {
            running.modelIdentifier = nil
            running.reasoningEffort = nil
        }
        return running
    }

    /// Try an opted-in login on the current harness first, then the separate ordered fallback list.
    /// An expired or refused login, including the bot's saved login, must not block the other allowed logins.
    private func fallBack(_ agent: AgentRecord, repository: WorkspaceRepository, after snapshot: AgentRuntimeSnapshot) -> Bool {
        guard let failure = snapshot.failure,
              failure == .usageLimit || failure == .authenticationRequired,
              !isStoppingAll, !neverStarts(agent.id), !changingAccess.contains(agent.id),
              let primary = HarnessProvider(rawValue: agent.harnessIdentifier ?? "") else { return false }
        let date = now()
        let primaryTarget = HarnessFallbackTarget(provider: primary, profile: try? repository.loadAgentHarnessProfile(agent))
        let current = harnessFallbacks[agent.id].map { HarnessFallbackTarget(provider: $0.current, profile: $0.profile) } ?? primaryTarget
        let currentKey = SubscriptionUsageStore.key(current.provider, profile: current.profile)
        if failure == .usageLimit {
            let reset = (snapshot.usageResetsAt ?? reportedReset(currentKey, at: date)).flatMap { $0 > date ? $0 : nil }
            usageExhaustedUntil[currentKey] = reset ?? date.addingTimeInterval(Self.unknownUsageReset)
        }
        var refusedUntil = harnessFallbacks[agent.id]?.refusedUntil ?? [:]
        if failure == .authenticationRequired {
            let hostDeadline = snapshot.signInRefusedUntil ?? refusedLogin(of: agent, repository: repository)
            refusedUntil[current] = max(hostDeadline ?? date, date.addingTimeInterval(Self.fallbackCooldown))
            if harnessFallbacks[agent.id] != nil { harnessFallbacks[agent.id]?.refusedUntil = refusedUntil }
        }
        return chooseFallback(after: current, primary: primaryTarget, refusedUntil: refusedUntil, agent: agent,
                              repository: repository) { [weak self] next, refusals, signedOut in
            guard let self else { return }
            guard let next else {
                // Said where the pause shows, so the person knows signing in lets the bot go on.
                var snapshot = snapshot
                if failure == .usageLimit, let login = signedOut.first {
                    self.signedOutFallbacks[agent.id] = login
                    snapshot.fallbackNeedsSignIn = login.profile.flatMap { (try? repository.harnessProfiles.profile($0))?.displayName }
                        ?? login.provider.displayName
                }
                self.acceptSnapshot(snapshot, agent: agent, repository: repository)
                return
            }
            let usagePause = current == primaryTarget && failure == .usageLimit ? snapshot : self.pendingSwitch[agent.id]?.usagePause
            let from = usagePause == nil ? current : primaryTarget
            let reason = failure == .usageLimit || usagePause != nil ? "is out of usage" : "needs you to sign in"
            let line = "\(self.fallbackName(from, repository: repository)) \(reason), continuing on \(self.fallbackName(next, repository: repository))"
            self.switchLogin(agent, repository: repository, primary: primaryTarget, next: next,
                             refusedUntil: refusals, line: line, usagePause: usagePause)
        }
    }

    /// Check one candidate at a time without stopping the old runtime or consuming a turn. Re-read the plan
    /// after each answer: permissions, quotas and even the runtime itself can change while a harness replies.
    private func chooseFallback(after current: HarnessFallbackTarget, primary: HarnessFallbackTarget,
                                refusedUntil: [HarnessFallbackTarget: Date], sameHarnessOnly: Bool = false,
                                agent: AgentRecord, repository: WorkspaceRepository,
                                selected: @escaping @MainActor (HarnessFallbackTarget?, [HarnessFallbackTarget: Date],
                                                                _ signedOut: [HarnessFallbackTarget]) -> Void) -> Bool {
        func candidate(_ excluded: [HarnessFallbackTarget: Date]) -> HarnessFallbackTarget? {
            nextFallback(after: current, primary: primary, refusedUntil: excluded, sameHarnessOnly: sameHarnessOnly,
                         agent: agent, repository: repository, at: now())
        }
        let id = agent.id
        guard let first = candidate(refusedUntil), let runtime = runtimeIDs[id] else { return false }
        guard let checkSignIn else { selected(first, refusedUntil, []); return true }
        checkingFallback[id] = runtime
        Task { [weak self] in
            guard let self else { return }
            defer { if self.checkingFallback[id] == runtime { self.checkingFallback[id] = nil } }
            var excluded = refusedUntil, refusals = refusedUntil, signedOut: [HarnessFallbackTarget] = []
            while let next = candidate(excluded) {
                let signedIn = await checkSignIn(next)
                guard self.runtimeIDs[id] == runtime, self.checkingFallback[id] == runtime,
                      !self.neverStarts(id), !self.changingAccess.contains(id) else { return }
                if signedIn == true, candidate(excluded) == next {
                    selected(next, refusals, signedOut)
                    return
                }
                if signedIn == false { signedOut.append(next) }
                excluded[next] = .distantFuture
                // An idle bot on another harness checks again later, or as soon as the person signs in.
                if signedIn != true { refusals[next] = self.now().addingTimeInterval(Self.signInCheckInterval) }
            }
            if self.harnessFallbacks[id]?.refusedUntil == refusedUntil {
                self.harnessFallbacks[id]?.refusedUntil = refusals
            }
            selected(nil, refusals, signedOut)
        }
        return true
    }

    private func switchLogin(_ agent: AgentRecord, repository: WorkspaceRepository, primary primaryTarget: HarnessFallbackTarget,
                             next: HarnessFallbackTarget, refusedUntil: [HarnessFallbackTarget: Date], line: String,
                             usagePause: AgentRuntimeSnapshot? = nil) {
        let date = now()
        let primaryKey = SubscriptionUsageStore.key(primaryTarget.provider, profile: primaryTarget.profile)
        if var fallback = harnessFallbacks[agent.id] {
            fallback.current = next.provider
            fallback.profile = next.profile
            fallback.refusedUntil = refusedUntil
            harnessFallbacks[agent.id] = fallback
        } else {
            // Increase the stay away after a quick repeat failure to avoid flapping between logins.
            let flaps = fallbackReturns[agent.id].map { date.timeIntervalSince($0.date) < Self.fallbackCooldown ? $0.flaps + 1 : 0 } ?? 0
            let cooldown = min(Self.fallbackCooldown * pow(2, Double(flaps)), Self.longestFallbackCooldown)
            let reset = usageExhaustedUntil[primaryKey] ?? date.addingTimeInterval(Self.unknownUsageReset)
            harnessFallbacks[agent.id] = HarnessFallback(savedLogin: primaryTarget, current: next.provider, profile: next.profile,
                refusedUntil: refusedUntil, returnAfter: max(reset, date.addingTimeInterval(cooldown)), flaps: flaps)
        }
        pendingSwitch[agent.id] = (next, line, usagePause)
        restart(agent: agent, repository: repository, sessionRecovery: nil)
    }

    private func announceHarnessSwitch(_ agentID: UUID, _ line: String) {
        let log = activity.log(for: agentID)
        let title = line + (log.modelName.map { " · \($0)" } ?? "")
        log.record(ActivityEvent(title: title), at: now())
        onHarnessSwitch?(agentID, line)
    }

    private func fallbackName(_ target: HarnessFallbackTarget, repository: WorkspaceRepository) -> String {
        guard let id = target.profile, let profile = try? repository.harnessProfiles.profile(id) else { return target.provider.displayName }
        return "\(target.provider.displayName) · \(profile.displayName)"
    }

    /// An eligible login on the current harness, then the next usable choice in the ordered fallback list.
    private func nextFallback(after current: HarnessFallbackTarget, primary: HarnessFallbackTarget,
                              refusedUntil: [HarnessFallbackTarget: Date], sameHarnessOnly: Bool = false, agent: AgentRecord,
                              repository: WorkspaceRepository, at date: Date) -> HarnessFallbackTarget? {
        func usable(_ target: HarnessFallbackTarget) -> Bool {
            let provider = target.provider
            guard target != primary, target != current, (refusedUntil[target] ?? .distantPast) <= date,
                  !sameHarnessOnly || provider == current.provider, harnesses.isOn(provider),
                  !isOutOfUsage(SubscriptionUsageStore.key(provider, profile: target.profile), at: date),
                  installations.contains(where: { $0.provider == provider && $0.isAvailable }),
                  fallbackAllowed?(agent, target) ?? true else { return false }
            if let id = target.profile {
                // Model probes use Default's login. Its failure says nothing about a separate account.
                guard let profile = try? repository.harnessProfiles.validated(id), profile.provider == provider else { return false }
            } else if capabilityErrors[provider] != nil { return false }
            var running = agent
            running.harnessIdentifier = provider.rawValue
            return provider.supportsRestrictedAccess || accessConfiguration.isExtended(for: running)
        }

        // Try profiles in stable creation order, wrapping after the current login. A profile
        // on another harness never enters this pool; Default also requires explicit opt-in.
        let eligible = harnesses.usageRetryTargets.filter { $0.provider == current.provider && usable($0) }
        if eligible.count == 1 { return eligible.first }
        if !eligible.isEmpty {
            let profiles = (try? repository.harnessProfiles.load()) ?? []
            let local = [HarnessFallbackTarget(provider: current.provider)] + profiles
                .filter { $0.provider == current.provider }
                .map { HarnessFallbackTarget(provider: $0.provider, profile: $0.id) }
            let localStart = local.firstIndex(of: current).map { $0 + 1 } ?? 0
            let localOrder = Array(local[localStart...]) + Array(local[..<localStart])
            if let next = localOrder.first(where: eligible.contains) { return next }
        }

        let list: [HarnessFallbackTarget], otherHarnesses: [HarnessFallbackTarget]
        if let own = fallbackTargets?(agent) {
            // Wrap within the current harness before trying the plan's other harnesses in order.
            list = own.filter { $0.provider == current.provider }
            otherHarnesses = own.filter { $0.provider != current.provider }
        } else {
            guard harnesses.fallbackIsOn else { return nil }
            list = harnesses.fallbackTargets
            otherHarnesses = []
        }
        let start = list.firstIndex(of: current).map { $0 + 1 } ?? 0
        return (Array(list[start...]) + Array(list[..<start])).first(where: usable) ?? otherHarnesses.first(where: usable)
    }

    /// When this login has usage again; nil while it has usage left.
    public func usageReturns(_ provider: HarnessProvider, profile: UUID? = nil) -> Date? {
        let target = HarnessFallbackTarget(provider: provider, profile: profile)
        let key = SubscriptionUsageStore.key(provider, profile: target.profile), date = now()
        return [usageExhaustedUntil[key].flatMap { $0 > date ? $0 : nil }, reportedReset(key, at: date)].compactMap { $0 }.max()
    }

    private func isOutOfUsage(_ key: String, at date: Date) -> Bool {
        usageExhaustedUntil[key].map { $0 > date } == true || reportedReset(key, at: date) != nil
    }

    /// When a login's used-up plan limit resets, as the harness last reported; nil while none is used up.
    private func reportedReset(_ key: String, at date: Date) -> Date? {
        subscriptionUsage.accounts[key]?.current(at: date).filter { ($0.usedPercent ?? 0) >= 100 }.compactMap(\.resetsAt).max()
    }

    /// At an idle point prefer the saved login, then an allowed login on the saved harness.
    private func returnFromFallbackIfReady(_ agent: AgentRecord, repository: WorkspaceRepository) -> Bool {
        guard let fallback = harnessFallbacks[agent.id], !changingAccess.contains(agent.id),
              let process = processes[agent.id], canReturn(process) else { return false }
        let date = now()
        if date >= fallback.returnAfter, date >= (fallback.refusedUntil[fallback.savedLogin] ?? .distantPast),
           !isOutOfUsage(fallback.primaryKey, at: date) {
            harnessFallbacks[agent.id] = nil
            fallbackReturns[agent.id] = (date, fallback.flaps)
            pendingSwitch[agent.id] = (fallback.savedLogin, "Back on \(fallbackName(fallback.savedLogin, repository: repository))", nil)
            restart(agent: agent, repository: repository, sessionRecovery: nil)
            return true
        }
        guard fallback.current != fallback.primary else { return false }
        return chooseFallback(after: fallback.savedLogin, primary: fallback.savedLogin, refusedUntil: fallback.refusedUntil,
                              sameHarnessOnly: true, agent: agent, repository: repository) { [weak self] next, refusals, _ in
            guard let self, let next, self.canReturn(process), self.harnessFallbacks[agent.id] == fallback else { return }
            self.switchLogin(agent, repository: repository, primary: fallback.savedLogin, next: next, refusedUntil: refusals,
                             line: "Back on \(self.fallbackName(next, repository: repository))")
        }
    }

    private func canReturn(_ process: any AgentRuntimeProcess) -> Bool {
        process.canReceiveHeartbeat && process.snapshot.failure == nil
            || process.snapshot.phase == .failed && (process.snapshot.failure == .usageLimit || process.snapshot.failure == .authenticationRequired)
    }

    /// A bot parked on sign-in restarts by itself, as Kick would, once its harness reports a
    /// working login. The check runs no turn. A login that looks valid yet still fails is
    /// retried a few times with growing gaps, then only after the harness was seen signed out.
    /// Where the refusal of a login is noted, the host refuses starts on it until that note
    /// lapses, which spaces out the real tries, so the restarts go on.
    private func retryOnceSignedIn(_ agent: AgentRecord, repository: WorkspaceRepository) {
        guard let checkSignIn, let runtimeID = runtimeIDs[agent.id], signInChecks[agent.id] != runtimeID,
              let login = runningLogin(for: agent, repository: repository),
              processes[agent.id]?.runs(runningAgent(agent)) == true || hiddenUsagePause(of: agent.id) != nil else { return }
        if let next = nextSignInCheck[agent.id], now() < next { return }
        nextSignInCheck[agent.id] = now().addingTimeInterval(Self.signInCheckInterval)
        signInChecks[agent.id] = runtimeID
        let lifecycle = lifecycleID
        Task { [weak self] in
            let signedIn = await checkSignIn(login)
            guard let self, self.signInChecks[agent.id] == runtimeID else { return }
            self.signInChecks[agent.id] = nil
            guard !self.isStoppingAll, self.lifecycleID == lifecycle, self.runtimeIDs[agent.id] == runtimeID,
                  self.snapshot(for: agent.id).failure == .authenticationRequired else { return }
            if signedIn == false { self.signInRetries[agent.id] = nil }
            if signedIn == true, self.returnToUsagePause(agent, repository: repository) { return }
            let retries = self.signInRetries[agent.id, default: 0]
            guard signedIn == true,
                  retries < Self.signInRetryLimit || self.refusedLogin(of: agent, repository: repository) != nil else { return }
            self.signInRetries[agent.id] = retries + 1
            self.nextSignInCheck[agent.id] = self.now().addingTimeInterval(
                Self.signInCheckInterval * pow(2, Double(min(retries, Self.signInRetryLimit - 1))))
            self.restart(agent: agent, repository: repository, sessionRecovery: self.sessionRecovery(.retry, for: agent))
        }
    }

    /// A bot paused on a usage limit restarts by itself, as Kick would, once its usage is back: the
    /// reset its harness reported has passed, or an hour when it said none, and no reading says the
    /// login is still used up; or a reading taken a while after the pause shows usage left, as when
    /// a limit is reset early. A restart that meets the limit again pauses again, with a new reset.
    /// A paused fallback retries its current login too; returning to the primary still follows its own cooldown.
    private func retryOnceUsageIsBack(_ agent: AgentRecord, snapshot: AgentRuntimeSnapshot, repository: WorkspaceRepository) {
        guard usageIsBack(agent, snapshot: snapshot, repository: repository) else { return }
        usagePausedAt[agent.id] = nil
        restart(agent: agent, repository: repository, sessionRecovery: sessionRecovery(.retry, for: agent))
    }

    private func usageIsBack(_ agent: AgentRecord, snapshot: AgentRuntimeSnapshot, repository: WorkspaceRepository) -> Bool {
        guard let paused = usagePausedAt[agent.id],
              let provider = HarnessProvider(rawValue: runningAgent(agent).harnessIdentifier ?? "") else { return false }
        let date = now()
        let key = SubscriptionUsageStore.key(provider, profile: runningProfile(for: agent, repository: repository))
        // The harness's own reading at the pause may not show the limit yet, so only a later one counts.
        let usageLeft = subscriptionUsage.accounts[key].map { usage in
            let windows = usage.current(at: date)
            return usage.updatedAt >= paused.addingTimeInterval(Self.usageReadingDelay)
                && !windows.isEmpty && windows.allSatisfy { ($0.usedPercent ?? 100) < 100 }
        } ?? false
        let reset = snapshot.usageResetsAt ?? usageExhaustedUntil[key] ?? paused.addingTimeInterval(Self.unknownUsageReset)
        return usageLeft || date >= reset && reportedReset(key, at: date) == nil
    }

    /// Usage never comes back on a login that is signed out, so the login of bots paused on a limit is asked about now
    /// and then. That runs the harness's own command, not a turn, so bots on one login share the answer.
    private func checkPausedLogins(of agents: [AgentRecord], repository: WorkspaceRepository) {
        guard let checkSignIn else { return }
        var paused: [HarnessFallbackTarget: [AgentRecord]] = [:]
        for agent in agents where !neverStarts(agent.id) && !changingAccess.contains(agent.id)
            && snapshot(for: agent.id).phase == .failed && snapshot(for: agent.id).failure == .usageLimit {
            if let login = runningLogin(for: agent, repository: repository) { paused[login, default: []].append(agent) }
        }
        let date = now(), lifecycle = lifecycleID
        for (login, bots) in paused where nextPausedLoginCheck[login].map({ $0 <= date }) ?? true {
            nextPausedLoginCheck[login] = date.addingTimeInterval(Self.refusedSignInCheckInterval)
            let runtimes = bots.map { runtimeIDs[$0.id] }
            Task { [weak self] in
                guard await checkSignIn(login) == false, let self, !self.isStoppingAll, self.lifecycleID == lifecycle else { return }
                for (agent, runtime) in zip(bots, runtimes) where self.runtimeIDs[agent.id] == runtime {
                    self.askForSignIn(agent, login: login, repository: repository)
                }
            }
        }
    }

    /// Shows a usage limit as the sign-in it also waits for, the one the person can do something about.
    private func askForSignIn(_ agent: AgentRecord, login: HarnessFallbackTarget, repository: WorkspaceRepository) {
        let limit = snapshot(for: agent.id)
        guard limit.phase == .failed, limit.failure == .usageLimit, !neverStarts(agent.id), !changingAccess.contains(agent.id) else { return }
        nextSignInCheck[agent.id] = now().addingTimeInterval(Self.signInCheckInterval)
        acceptSnapshot(AgentRuntimeSnapshot(agentID: agent.id, phase: .failed,
            detail: "\(login.provider.displayName) needs you to sign in. Open Harness settings and sign in, then retry. Unfinished work is preserved.",
            failure: .authenticationRequired), agent: agent, repository: repository)
        hiddenUsagePauses[agent.id] = (runtimeIDs[agent.id], limit)
    }

    private func hiddenUsagePause(of id: UUID) -> AgentRuntimeSnapshot? {
        guard let hidden = hiddenUsagePauses[id], hidden.runtime == runtimeIDs[id], snapshots[id]?.phase == .failed,
              snapshots[id]?.failure == .authenticationRequired else { return nil }
        return hidden.snapshot
    }

    /// Signed in again, a bot goes back to waiting for its usage, unless that is back too. The limit was announced when it paused.
    private func returnToUsagePause(_ agent: AgentRecord, repository: WorkspaceRepository) -> Bool {
        guard let limit = hiddenUsagePause(of: agent.id) else { return false }
        hiddenUsagePauses[agent.id] = nil
        guard !usageIsBack(agent, snapshot: limit, repository: repository) else { return false }
        forgetSignInRetries(agent.id)
        // Signed out once more, it is told once more.
        signInAnnounced.remove(agent.id)
        snapshots[agent.id] = limit
        return true
    }

    private static let usageReadingDelay: TimeInterval = 5 * 60

    /// When the host lets a start on the login the bot's harness refused through again; nil when
    /// none is noted. Only restricted starts are checked.
    private func refusedLogin(of agent: AgentRecord, repository: WorkspaceRepository) -> Date? {
        guard !accessConfiguration.isExtended(for: agent),
              let provider = HarnessProvider(rawValue: runningAgent(agent).harnessIdentifier ?? "") else { return nil }
        return RestrictedHarnessStorage.refusedUntil(provider: provider, workspace: repository.directory(for: agent))
    }

    private static let signInCheckInterval: TimeInterval = 2 * 60
    private static let signInRetryLimit = 4
    /// How often a bot whose starts the host refuses asks again before the refusal lapses,
    /// which notices a new sign-in or another bot's refresh.
    private static let refusedSignInCheckInterval: TimeInterval = 10 * 60

    private func forgetSignInRetries(_ agentID: UUID) {
        nextSignInCheck[agentID] = nil
        signInRetries[agentID] = nil
    }

    private func runtimeTerminated(
        _ terminated: any AgentRuntimeProcess,
        agent: AgentRecord,
        repository: WorkspaceRepository,
        detail: String,
        needsRecovery: Bool
    ) {
        guard !isStoppingAll,
              let current = processes[agent.id],
              ObjectIdentifier(current) == ObjectIdentifier(terminated) else { return }
        activity.end(agent.id)
        // A reported pause owns its retry policy even if the child exits afterward.
        if current.snapshot.phase == .failed, current.snapshot.failure != nil, stoppingTurns[agent.id] == nil {
            if needsRecovery { recoveryPending.insert(agent.id) }
            return
        }
        processes.removeValue(forKey: agent.id)
        runtimeIDs[agent.id] = nil
        stabilityTasks.removeValue(forKey: agent.id)?.cancel()
        // It ended while the person stopped it: it starts again without the turn, as Stop would have.
        if let stopping = stoppingTurns.removeValue(forKey: agent.id) {
            stopping.timeout?.cancel()
            restart(agent: agent, repository: repository, sessionRecovery: nil, discardTurn: true)
            return
        }
        if needsRecovery { recoveryPending.insert(agent.id) }
        scheduleRestart(agent: agent, repository: repository, detail: detail)
    }

    private func scheduleRestart(
        agent: AgentRecord,
        repository: WorkspaceRepository,
        detail: String,
        immediately: Bool = false
    ) {
        if heldAgents[agent.id] != nil { hold(agent.id); return }
        guard !isStoppingAll, restartTasks[agent.id] == nil, !neverStarts(agent.id) else { return }
        let attempt = min((restartAttempts[agent.id] ?? 0) + 1, 7)
        restartAttempts[agent.id] = attempt
        let delay = immediately ? 0 : min(pow(2.0, Double(attempt - 1)), 30)
        let delayText = delay == 0 ? "now" : "in \(Int(delay)) seconds"
        snapshots[agent.id] = .init(
            agentID: agent.id,
            phase: .starting,
            detail: "\(detail). Restarting \(delayText)…"
        )
        restartTasks[agent.id] = Task { [weak self, sleep] in
            if delay > 0 { try? await sleep(.seconds(delay)) }
            guard let self, !Task.isCancelled, !self.isStoppingAll else { return }
            self.restartTasks[agent.id] = nil
            self.start(agent: agent, repository: repository)
        }
    }

    private func markStable(agentID: UUID) {
        guard stabilityTasks[agentID] == nil,
              let process = processes[agentID] else { return }
        stabilityTasks[agentID] = Task { [weak self, weak process, sleep] in
            try? await sleep(.seconds(60))
            guard let self, let process, !Task.isCancelled,
                  self.processes[agentID].map(ObjectIdentifier.init) == ObjectIdentifier(process),
                  process.isAlive else { return }
            self.restartAttempts[agentID] = nil
            self.stabilityTasks[agentID] = nil
        }
    }

    /// A harness on Amazon Bedrock reports a model the AWS account may not use as needing a sign-in. While the
    /// profile's sign-in still holds good keys, the refusal was for the model, and the bot is told so.
    private func bedrockModelRefusal(_ snapshot: AgentRuntimeSnapshot, agent: AgentRecord,
                                     repository: WorkspaceRepository) -> AgentRuntimeSnapshot {
        guard snapshot.phase == .failed, snapshot.failure == .authenticationRequired, snapshot.signInRefusedUntil == nil,
              let login = runningLogin(for: agent, repository: repository), login.provider.supportsBedrock,
              let store = harnessProfiles, case let id = login.profile ?? HarnessProfileStore.defaultID(login.provider),
              let bedrock = (try? store.validated(id, for: login.provider))?.bedrock, bedrockLogins.hasKeys(profile: id) else {
            return snapshot
        }
        var refused = snapshot
        refused.failure = .modelUnavailable
        let model = runningAgent(agent).modelIdentifier.map { "“\($0.replacingOccurrences(of: "amazon-bedrock/", with: ""))”" }
        refused.detail = "Amazon Bedrock refused \(model ?? "this bot’s model") in \(bedrock.region): this AWS account cannot use it there. Choose another model in the bot’s settings."
        return refused
    }

    private func cancelSupervision(for agentID: UUID, resetAttempts: Bool = true) {
        messageDelivery.cancel(for: agentID)
        stoppingTurns.removeValue(forKey: agentID)?.timeout?.cancel()
        restartTasks.removeValue(forKey: agentID)?.cancel()
        stabilityTasks.removeValue(forKey: agentID)?.cancel()
        if resetAttempts { restartAttempts.removeValue(forKey: agentID) }
    }

    private func runtimeSnapshotHandler(for agentID: UUID, runtimeID: UUID, agent: AgentRecord,
                                        repository: WorkspaceRepository) -> @MainActor (AgentRuntimeSnapshot) -> Void {
        var previousPhase: AgentRuntimePhase?
        return { [weak self] reported in
            guard let self, self.runtimeIDs[agentID] == runtimeID, reported.agentID == agentID else { return }
            let snapshot = self.bedrockModelRefusal(reported, agent: agent, repository: repository)
            // A paused adapter can retain its retry state after disconnecting the child.
            if snapshot.phase == .offline || (snapshot.phase == .failed && snapshot.failure != nil) {
                self.activity.end(agentID)
            }
            defer { previousPhase = snapshot.phase }
            // The stopped turn ended: restart now, once the harness has finished reporting it.
            if snapshot.phase != .working, self.stoppingTurns[agentID] != nil {
                Task { @MainActor [weak self] in self?.finishStop(agentID) }
            }
            if previousPhase == .working, snapshot.phase == .ready {
                self.recordActivity(for: agentID)
                if self.heartbeatTurns.remove(agentID) == nil { self.recordInteraction(for: agentID) }
                self.connectionRecoveryAttempts[agentID] = nil
                self.signInAnnounced.remove(agentID)
                self.forgetSignInRetries(agentID)
            }
            // A start the host refused reached no harness, so it is not a try. The bot asks again when
            // the refusal lapses, and before that only every few minutes.
            if snapshot.phase == .failed, snapshot.failure == .authenticationRequired, let until = snapshot.signInRefusedUntil {
                if let retries = self.signInRetries[agentID], retries > 0 { self.signInRetries[agentID] = retries - 1 }
                let wait = min(max(until.timeIntervalSince(self.now()), Self.signInCheckInterval), Self.refusedSignInCheckInterval)
                self.nextSignInCheck[agentID] = self.now().addingTimeInterval(wait)
            }
            let previous = self.snapshots[agentID]
            if snapshot.phase == .failed, previous?.phase != .failed || previous?.failure != snapshot.failure,
               self.fallBack(agent, repository: repository, after: snapshot) { return }
            self.acceptSnapshot(snapshot, agent: agent, repository: repository)
        }
    }

    private func acceptSnapshot(_ incoming: AgentRuntimeSnapshot, agent: AgentRecord, repository: WorkspaceRepository) {
        let agentID = agent.id, previous = snapshots[agentID]
        var snapshot = incoming
        // If every replacement failed before becoming ready, wait for the original quota, without a fallback cooldown.
        if snapshot.phase == .failed, snapshot.failure == .authenticationRequired || snapshot.failure == .usageLimit,
           let pause = pendingSwitch.removeValue(forKey: agentID)?.usagePause {
            harnessFallbacks[agentID] = nil
            snapshot = pause
        }
        if snapshot.phase == .ready || snapshot.phase == .working {
            let log = activity.log(for: agentID)
            if harnessFallbacks[agentID] != nil, log.fallbackLogin == nil,
               let login = runningLogin(for: agent, repository: repository) {
                log.fallbackLogin = fallbackName(login, repository: repository)
            }
            if let change = pendingSwitch.removeValue(forKey: agentID),
               runningLogin(for: agent, repository: repository) == change.target {
                recoveryPending.remove(agentID)
                announceHarnessSwitch(agentID, change.line)
            }
        }
        if snapshot.phase == .failed, snapshot.failure == .authenticationRequired,
           previous?.phase != .failed || previous?.failure != .authenticationRequired {
            HarnessLoginLog.logger.error("sign-in-needed bot=\(agentID.uuidString, privacy: .public) harness=\(runningAgent(agent).harnessIdentifier ?? "unknown", privacy: .public) refused-start=\(snapshot.signInRefusedUntil != nil)")
        }
        if snapshot.phase == .failed, snapshot.failure == .usageLimit,
           previous?.phase != .failed || previous?.failure != .usageLimit {
            usagePausedAt[agentID] = now()
        }
        if snapshot.failure == .authenticationRequired, signInAnnounced.insert(agentID).inserted {
            onSignInRequired?(agentID)
        }
        snapshots[agentID] = snapshot
        // Only failures the runtime keeps until Kick; a plain stop restarts by itself.
        if snapshot.phase == .failed, let failure = snapshot.failure, failure != .authenticationRequired,
           previous?.phase != .failed || previous?.failure != failure {
            onPaused?(agentID)
        }
        if snapshot.phase == .ready { markStable(agentID: agentID) }
        // A held bot's turn is over: it stops before it takes another.
        if snapshot.phase != .working, heldAgents[agentID] != nil { hold(agentID) }
    }

    /// Leave quiet schedule notices for the next turn. A reaction to one is a separate event.
    nonisolated static func needsUnreadRecovery(for id: UUID, repository: WorkspaceRepository) -> Bool {
        guard let unread = try? repository.latestMessages(for: id, consuming: false) else { return false }
        return unread.contains {
            $0.reactionChange != nil || $0.message.author != .system || $0.message.quietArchiveNotice != true
        }
    }

    private func recoverUnreadMessages(
        for agent: AgentRecord,
        process: (any AgentRuntimeProcess)?,
        repository: WorkspaceRepository
    ) {
        guard let process else { return }
        Task { [weak self, weak process] in
            let hasUnread = await Task.detached {
                Self.needsUnreadRecovery(for: agent.id, repository: repository)
            }.value
            guard let self, let process,
                  self.processes[agent.id].map(ObjectIdentifier.init) == ObjectIdentifier(process) else { return }
            if hasUnread { process.notify() }
        }
    }

}

extension AgentRuntimeCoordinator {
    /// Deletes a bot this app runs, with its workspace and its own conversation. A bot that could not be deleted
    /// starts again.
    public func deleteAgent(_ agent: AgentRecord, repository: WorkspaceRepository) throws {
        stop(agentID: agent.id, revokeAccess: false)
        do {
            try repository.deleteAgent(agent)
            stop(agentID: agent.id)
        } catch {
            start(agent: agent, repository: repository)
            throw error
        }
    }

    /// Deletes a group with its messages. Those of `members` whose folders change start again.
    public func deleteGroup(_ group: BotConversation, members: [AgentRecord], repository: WorkspaceRepository) throws {
        try repository.deleteConversation(id: group.id)
        let changed = BotConversation.botsWithChangedFolders(from: group, to: nil)
        for member in members where changed.contains(member.id) { restart(agent: member, repository: repository) }
    }
}

#if canImport(AppKit)
extension AgentRuntimeCoordinator {
    /// Packs these bots and groups, with every bot in those groups, into one export in `folder`, a folder the person
    /// chose, to move to another machine, and archives them here, each bot marked as moved, so none runs in two places.
    public func moveOut(bots: [UUID], groups: [UUID], into folder: URL, repository: WorkspaceRepository) throws -> URL {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let members = try repository.loadConversations().filter { groups.contains($0.id) }.flatMap(\.participantIDs)
        for id in Set(bots + members) { stop(agentID: id) }
        return try repository.moveOut(bots: bots, groups: groups, into: folder)
    }

    /// Takes bots and groups exported on another machine here, each under its own ID, from a bundle the person chose.
    /// The app starts the bots, if its bots are running.
    public func importExport(from bundle: URL, repository: WorkspaceRepository) throws -> NoodleExport.Contents {
        let access = bundle.startAccessingSecurityScopedResource()
        defer { if access { bundle.stopAccessingSecurityScopedResource() } }
        return try repository.importExport(from: bundle)
    }

    /// Starts again, as soon as the Mac wakes, the agents that sleep stopped, rather than waiting out their backoff.
    /// Keep the observer for as long as it should watch.
    public func reconcileOnWake(agents: @escaping @MainActor () -> [AgentRecord],
                                repository: WorkspaceRepository) -> NSObjectProtocol {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile(agents: agents(), repository: repository, immediately: true) }
        }
    }
}
#endif
