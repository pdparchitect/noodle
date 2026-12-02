import Foundation
import HubCore
import HubLink
import NoodleCore
import NoodleHarnessExecution
import NoodleRuntime
import NoodleToolConnections

/// Runs this PC's bots in the app using the shared runtime and workspace store.
@MainActor final class LocalRuntime {
    let repository: WorkspaceRepository
    let hub: HubBots
    let owner: HubUser

    init(root: URL, messenger: URL) throws {
        let repository = WorkspaceRepository(rootURL: root, launcherExecutableURL: messenger)
        try repository.prepare()
        let profiles = repository.harnessProfiles
        let installations = Dictionary(uniqueKeysWithValues: LocalServer.harnesses.compactMap { harness -> (HarnessProvider, String)? in
            guard let provider = HarnessProvider(rawValue: harness.provider), let path = harness.path else { return nil }
            return (provider, path)
        })
        let sandbox = RestrictedTokenSandbox(messenger: messenger)
        func connection(_ workspace: URL, profile: UUID?) -> SandboxedHarnessConnection {
            SandboxedHarnessConnection(workspace: workspace, profiles: profiles, profileOverride: profile,
                                       messenger: messenger, isolation: sandbox, loginEnvironment: { login in
                let home = profiles.loginHome(login)
                let temporary = home.appendingPathComponent("tmp", isDirectory: true)
                try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
                return profiles.environment(login, over: RestrictedTokenSandbox.environment(home: home, temporary: temporary,
                                                                                             messenger: messenger))
            }, prepareLogin: { provider, login, workspace in
                try RestrictedHarnessStorage.prepare(provider: provider, workspace: workspace,
                                                     loginHome: profiles.loginHome(login), secret: { _, _ in nil })
            }, missingLogin: { provider in
                RestrictedHarnessStorage.missingLogin("Sign in to \(provider.displayName) in Noodle Settings.")
            })
        }
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: installations), makeProcess: { launch in
            launch.makeProcess { connection(launch.workspaceURL, profile: launch.profileOverride) }
        }, connectHarness: { _, workspace in
            connection(workspace, profile: nil)
        })
        runtime.harnessProfiles = profiles
        let access = HubAccess(url: root.appendingPathComponent("access.json"), personal: true)
        guard let owner = access.users.first else { throw CocoaError(.fileReadCorruptFile) }
        let connections = HubConnections(root: root, access: access,
                                         service: ToolConnectionService(namespace: "com.pdparchitect.noodle.windows"),
                                         tools: ToolProviderRegistry(), assignments: ToolAssignmentStore())
        hub = HubBots(repository: repository, runtime: runtime, access: access, connections: connections,
                       computers: nil, browsers: nil, applets: nil,
                       uploads: root.appendingPathComponent("Uploads", isDirectory: true),
                       readMarks: root.appendingPathComponent("read.json"),
                       pins: root.appendingPathComponent("pins.json"),
                       notifications: root.appendingPathComponent("notifications.json"))
        self.repository = repository
        self.owner = owner
    }

    func start() throws { try hub.start() }
    func stop() { hub.stop() }
}

extension LocalRuntime: ConversationEditing {
    var bots: [LinkBot] { (try? hub.bots(for: owner)) ?? [] }
    var groups: [LinkGroup] { (try? hub.groups(for: owner)) ?? [] }

    func harnesses(keeping draft: LinkBotDraft?) -> [LinkHarness] {
        var providers = hub.installedProviders
        if let draft, let provider = HarnessProvider(rawValue: draft.provider), !providers.contains(provider) {
            providers.append(provider)
        }
        return providers.map { LinkHarness(provider: $0.rawValue, providerName: $0.displayName, profileName: nil) }
    }

    func create(_ draft: LinkBotDraft) async throws -> LinkBot {
        try hub.create(draft, for: owner)
    }

    func update(_ bot: LinkBot, to draft: LinkBotDraft) async throws {
        _ = try hub.update(bot.id, with: draft, for: owner)
    }

    func createGroup(_ draft: LinkGroupDraft) async throws -> LinkGroup {
        try hub.createGroup(draft, for: owner)
    }

    func updateGroup(_ group: LinkGroup, to draft: LinkGroupDraft) async throws {
        _ = try hub.updateGroup(group.id, with: draft, for: owner)
    }
}
