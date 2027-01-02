// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if os(Linux)
import HubCompanions
#endif
import HubCore
import HubWire
import NoodleCore
import NoodleHarnessExecution
import NoodleToolConnections
import NoodleRuntime

/// A Hub's core as Noodle Server runs it: people, plans, bots and their tools, served over `listen`,
/// with calls on Linux when the isolated helper and codecs are available. Waking phones through Push is optional.
@MainActor public final class ServerHub {
    public let access: HubAccess
    public let bots: HubBots
    public let link: HubLinkService
    let repository: WorkspaceRepository
    let runtime: AgentRuntimeCoordinator
    /// The file it started with, for what noodlectl asks of its logins.
    let configuration: ServerConfiguration
    private let usage: UsageHistory
    private let tokenLimits: HubTokenLimits
    /// Which group each bot runs in, for the file's limits.
    let placement: BotPlacement
    #if os(Linux)
    /// The computers the server lends, when the file asks for them.
    let computers: HubComputers?
    /// The browsers the server lends, when the file asks for them.
    let browsers: HubBrowsers?
    #endif

    /// `groups` are where bots are held to the file's limits, made ready before anything starts; nil without any.
    public convenience init(configuration: ServerConfiguration, listen: @escaping LinkListen, groups: BotGroups? = nil,
                            toolConnectionService: ToolConnectionService? = nil, allowCallPush: Bool = false) throws {
        #if os(Linux)
        let mediaAvailable = LinuxCallMedia.available
        let sandboxProblem = mediaAvailable ? PlatformHarnessIsolation().problem() : nil
        let transport = allowCallPush ? NoodlePushTransport() : nil
        #else
        let mediaAvailable = false
        let sandboxProblem: String? = nil
        let transport: (any CallPushTransport)? = nil
        #endif
        try self.init(configuration: configuration, listen: listen, groups: groups, toolConnectionService: toolConnectionService,
                      mediaAvailable: mediaAvailable, sandboxProblem: sandboxProblem, callPushes: transport,
                      alertPushes: NoodlePushTransport())
    }

    init(configuration: ServerConfiguration, listen: @escaping LinkListen, groups: BotGroups? = nil,
         toolConnectionService: ToolConnectionService? = nil, mediaAvailable: Bool, sandboxProblem: String?,
         callPushes: (any CallPushTransport)?, alertPushes: (any CallPushTransport)? = nil) throws {
        let root = configuration.data
        self.configuration = configuration
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        repository = WorkspaceRepository(rootURL: root, launcherExecutableURL: HarnessSandbox.messenger, handlesToolRequests: true)
        try repository.prepare()
        // Bots run the harnesses the file names, from where it says, by the server itself: under bubblewrap on
        // Linux, under Seatbelt on a Mac, and with a restricted token on Windows.
        let placement = BotPlacement(groups: groups, configuration: configuration)
        self.placement = placement
        // Not in preferences: the account a service runs as may have no home folder to keep them in.
        let memory = RuntimeMemory(file: root.appendingPathComponent("runtime-memory.json"))
        #if os(Linux)
        // Each bot in its owner's group, when the file sets limits.
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: configuration.harnesses), memory: memory, harnesses: HarnessSelection(),
                                          makeProcess: { [logins, placement] launch in
            launch.makeProcess {
                SandboxedHarnessConnection(workspace: launch.workspaceURL, logins: logins, profileOverride: launch.profileOverride,
                                           isolation: placement.isolation(forWorkspace: launch.workspaceURL))
            }
        }, connectHarness: { [logins, placement] _, workspace in
            SandboxedHarnessConnection(workspace: workspace, logins: logins, profileOverride: nil,
                                       isolation: placement.isolation(forWorkspace: workspace))
        })
        #elseif os(macOS) || os(Windows)
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: configuration.harnesses), memory: memory, harnesses: HarnessSelection(),
                                          makeProcess: { [logins] launch in
            launch.makeProcess { SandboxedHarnessConnection(workspace: launch.workspaceURL, logins: logins, profileOverride: launch.profileOverride) }
        }, connectHarness: { [logins] _, workspace in SandboxedHarnessConnection(workspace: workspace, logins: logins, profileOverride: nil) })
        #else
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: configuration.harnesses), memory: memory, harnesses: HarnessSelection())
        #endif
        // The file's heartbeat, whatever the runtime kept from before.
        runtime.configureHeartbeats(enabled: configuration.heartbeat != nil, intervalMinutes: configuration.heartbeat ?? 30)
        runtime.configureTaskReviews(everyDays: configuration.taskReview ?? 0)
        runtime.remoteModels = RemoteModelAccountStore(repository: root)
        runtime.harnessProfiles = repository.harnessProfiles
        usage = UsageHistory(url: root.appendingPathComponent("usage.sqlite"))
        access = HubAccess(url: root.appendingPathComponent("access.json"))
        access.log = HubActivityLog(url: root.appendingPathComponent("activity.jsonl"))
        access.actLocally(as: .server)
        try ServerAccess.apply(configuration, to: access, profiles: repository.harnessProfiles)
        placement.access = access
        tokenLimits = HubTokenLimits(access: access, usage: usage)
        // Tokens count against the plan of whoever owns the bot when it uses them.
        runtime.onUsage = { [usage, access, tokenLimits] sample in
            var sample = sample
            sample.owner = access.owner(ofBot: sample.agentID)
            usage.record(sample)
            tokenLimits.check()
        }
        runtime.recordedUsage = { [usage] in usage.recorded(session: $0) }
        // A bot paused for want of a login comes back once its login works, as on the Mac: the one it runs on now,
        // its fallback's while it is on one.
        let signIns = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        runtime.checkSignIn = { [repository] target in
            let id = target.profile ?? HarnessProfileStore.defaultID(target.provider)
            guard let login = try? repository.harnessProfiles.validated(id, for: target.provider) else { return false }
            // As the harness says, as on the Mac: an expired login's files are still there.
            return await signIns.status(login).signedIn
        }
        access.onTokenLimitsChange = { [tokenLimits] in tokenLimits.check() }
        // One broker serves every tool a bot is given here, whichever kind it is.
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        #if os(Linux)
        let toolService = toolConnectionService ?? ToolConnectionService(namespace: "noodled", credentialDirectory: root.appendingPathComponent("Credentials"))
        #else
        let toolService = toolConnectionService ?? ToolConnectionService(namespace: "noodled")
        #endif
        let connections = HubConnections(root: root, access: access, service: toolService,
                                         tools: tools, assignments: assignments)
        #if os(Linux)
        var computers: HubComputers?
        if let lent = configuration.computers {
            computers = ServerComputers.make(lent, root: root, access: access, tools: tools, assignments: assignments)
        }
        self.computers = computers
        var browsers: HubBrowsers?
        if let lent = configuration.browsers {
            browsers = ServerBrowsers.make(lent, root: root, access: access, tools: tools, assignments: assignments)
        }
        self.browsers = browsers
        let applets = configuration.applets.map(ServerApplets.init)
        #else
        let computers: (any HubComputing)? = nil
        let browsers: (any HubBrowsing)? = nil
        let applets: (any HubNoodletRunning)? = nil
        #endif
        #if os(macOS)
        let shareKey = PrivateShares.keychainKey()
        #else
        // Without a key of its own the server keeps shares only while it runs.
        let shareKey = ToolConnectionService.serverKey().map { key in { @Sendable in key } } ?? PrivateShares.temporaryKey()
        #endif
        #if os(Linux)
        let calls = mediaAvailable && sandboxProblem == nil
        #else
        let calls = false
        #endif
        bots = HubBots(repository: repository, runtime: self.runtime, access: access, connections: connections,
                       computers: computers, browsers: browsers, applets: applets,
                       uploads: root.appendingPathComponent("Uploads", isDirectory: true), readMarks: root.appendingPathComponent("read.json"),
                       pins: root.appendingPathComponent("pins.json"), notifications: root.appendingPathComponent("notifications.json"),
                       shares: PrivateShares(repository: repository, key: shareKey), voiceCallsEnabled: calls)
        #if os(Linux)
        if calls {
            bots.makeCallPeer = { LinuxCallMedia.makePeer() }
            bots.makeCallAudio = { peer, send in try LinuxCallMedia.makeAudio(peer, send: send) }
        }
        if let applets {
            // The applet tool, granted and answered as on a Mac's Hub.
            let appletTool = HubAppletTool(tools: tools, assignments: assignments, bots: bots, runtime: self.runtime,
                                           repository: repository) { [applets] in try await applets.tool($0) }
            applets.onGrantsChange = { appletTool.grant($0) }
            applets.onIdle = { appletTool.wake($0) }
        }
        #endif
        bots.tokenLimits = tokenLimits
        bots.appliesSuspensions = true
        tokenLimits.onChange = { [weak bots] in bots?.applyTokenLimits() }
        // Whoever ran out before the server last stopped stays held.
        tokenLimits.check()
        access.onSuspensionChange = { [weak bots] in bots?.synchronizeSuspensions() }
        bots.synchronizeSuspensions()
        #if os(Linux)
        access.onOwnersChange = { [weak bots, weak computers, weak browsers] in
            bots?.synchronizeOwners()
            bots?.synchronizeSuspensions()
            Task { await computers?.synchronizeOwners() }
            Task { await browsers?.synchronizeOwners() }
        }
        #else
        access.onOwnersChange = { [weak bots] in
            bots?.synchronizeOwners()
            bots?.synchronizeSuspensions()
        }
        #endif
        link = HubLinkService(hubName: configuration.name, directory: root.appendingPathComponent("Link", isDirectory: true),
                              access: access, profiles: HarnessProfilesController(store: repository.harnessProfiles),
                              bots: bots, connections: connections, computers: computers, browsers: browsers, port: configuration.port, listen: listen, network: nil, networkPolicy: configuration.network,
                              callPushes: calls ? callPushes : nil, alertPushes: alertPushes, allowAddressLookup: false, allowWidgetPush: false)
    }

    /// Restarts at once the bots waiting for `login`, which someone just signed in to with noodlectl, as a sign-in
    /// in Noodle's Settings does.
    func signedIn(_ login: ServerConfiguration.Login) throws {
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        let profile = login.profile == nil ? nil : try logins.login(login.provider, profile: login.profile).id
        runtime.retryAfterSignIn(provider: login.provider, profile: profile, agents: (try? repository.loadAgents()) ?? [],
                                 repository: repository)
    }

    /// Starts the bots, as Noodle Hub does before it listens, then serves devices.
    public func start() async throws {
        try bots.start()
        await link.start()
    }

    public func stop() {
        link.stop()
        bots.stop()
    }
}
