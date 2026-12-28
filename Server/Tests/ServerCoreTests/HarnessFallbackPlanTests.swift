// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import NoodleHarnessExecution
@testable import ServerCore
import NoodleCore
@testable import NoodleRuntime
import NoodleToolConnections
import XCTest

/// A bot whose login runs out of usage continues only on a login its owner's plan lends: the Hub's fallback list
/// is the Hub's, and a person's bot never reaches past their plan through it (#456).
@MainActor final class HarnessFallbackPlanTests: XCTestCase {
    /// A harness that starts at once and fails when told to.
    @MainActor final class StandInProcess: AgentRuntimeProcess {
        let launch: AgentRuntimeLaunch
        var configuration: AgentRecord { launch.agent }
        var snapshot: AgentRuntimeSnapshot
        var isAlive = false
        var hasInterruptedWork = false
        var canReceiveHeartbeat = false
        init(_ launch: AgentRuntimeLaunch) {
            self.launch = launch
            snapshot = .init(agentID: launch.agent.id, phase: .offline, detail: "Stand-in")
        }
        func fail(_ failure: AgentRuntimeFailure) {
            snapshot.phase = .failed
            snapshot.failure = failure
            launch.onSnapshot(snapshot)
        }
        func start() {
            isAlive = true
            snapshot.phase = .ready
            launch.onSnapshot(snapshot)
        }
        func stop(completion: @escaping (Bool) -> Void) { isAlive = false; completion(true) }
        func notify(immediately: Bool) -> UUID { UUID() }
        func promoteNotification(_ id: UUID) {}
        func heartbeat() {}
        func wake() {}
        func organize() {}
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("fallback-\(UUID().uuidString)")
    private var processes: [StandInProcess] = []
    /// The Hub's people and plans, from the last `hub`.
    private var access: HubAccess!

    /// A Hub whose fallback list is Claude Code, and Ada's bot on Codex; her plan lends Codex, and Claude Code
    /// when `lendsClaude`.
    private func hub(lendsClaude: Bool, primary: HarnessProvider = .codex) throws -> (bots: HubBots, runtime: AgentRuntimeCoordinator, repository: WorkspaceRepository, bot: AgentRecord) {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        var harnesses: [HarnessProvider: String] = [:]
        for (provider, name) in [(HarnessProvider.codex, "codex"), (.claudeCode, "claude")] {
            let program = root.appendingPathComponent("bin/\(name)")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: program)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            harnesses[provider] = program.path
        }
        // Its own defaults: the runtime remembers used-up logins there, and another test's must not carry over.
        let suite = "Noodle.HarnessFallbackPlanTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let selection = HarnessSelection(defaults: defaults)
        selection.setFallbackTargets([HarnessFallbackTarget(provider: .claudeCode)])
        selection.setFallback(on: true)
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: harnesses), defaults: defaults, harnesses: selection,
                                              makeProcess: { [unowned self] launch in
            let process = StandInProcess(launch)
            processes.append(process)
            return process
        }, inspectHost: { _ in throw CancellationError() })
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("data"))
        try repository.prepare()
        let access = HubAccess(url: root.appendingPathComponent("data/access.json"))
        self.access = access
        let plan = try access.addPlan(named: "Codex")
        access.set(HubHarness(provider: .codex, profile: nil), included: true, in: plan)
        if lendsClaude { access.set(HubHarness(provider: .claudeCode, profile: nil), included: true, in: plan) }
        let ada = try access.addUser(named: "Ada")
        access.move(ada, to: plan)
        let bot = try repository.createAgent(named: "Alfred", harnessIdentifier: primary.rawValue).agent
        access.setOwner(ada, ofBot: bot.id)
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        let bots = HubBots(repository: repository, runtime: runtime, access: access,
                           connections: HubConnections(root: root, access: access, service: ToolConnectionService(namespace: "test"),
                                                       tools: tools, assignments: assignments),
                           computers: nil, browsers: nil, applets: nil, uploads: root.appendingPathComponent("Uploads"),
                           readMarks: root.appendingPathComponent("read.json"), pins: nil, notifications: nil)
        return (bots, runtime, repository, bot)
    }

    func testABotDoesNotFallBackToALoginItsOwnersPlanDoesNotLend() throws {
        let (bots, runtime, repository, bot) = try hub(lendsClaude: false)
        runtime.start(agent: bot, repository: repository)
        try XCTUnwrap(processes.last).fail(.usageLimit)

        XCTAssertNil(runtime.runningHarness(for: bot.id), "Ada's plan lends no Claude Code, so her bot waits for Codex")
        XCTAssertFalse(processes.contains { $0.launch.provider == .claudeCode })
        withExtendedLifetime(bots) {}
    }

    func testABotFallsBackToALoginItsOwnersPlanLends() throws {
        let (bots, runtime, repository, bot) = try hub(lendsClaude: true)
        runtime.start(agent: bot, repository: repository)
        try XCTUnwrap(processes.last).fail(.usageLimit)

        XCTAssertEqual(runtime.runningHarness(for: bot.id), .claudeCode)
        XCTAssertEqual(processes.last?.launch.provider, .claudeCode)
        withExtendedLifetime(bots) {}
    }

    /// Each plan says where its people's bots fall back, on every Hub: a bot follows its owner's plan's list, in
    /// place of the Hub's own, and a plan whose list is empty falls back nowhere. A plan with no list of its own
    /// leaves the Hub's in charge, as the first tests here show.
    func testABotFallsBackAlongItsOwnersPlansList() throws {
        let (bots, runtime, repository, bot) = try hub(lendsClaude: true)
        runtime.harnesses.setFallback(on: false)
        let plan = try XCTUnwrap(access.plans.first { $0.name == "Codex" })
        access.setFallback([HubHarness(provider: .claudeCode, profile: nil)], in: plan)
        runtime.start(agent: bot, repository: repository)
        try XCTUnwrap(processes.last).fail(.usageLimit)
        XCTAssertEqual(runtime.runningHarness(for: bot.id), .claudeCode, "The plan's list, though the Hub's is off")

        runtime.harnesses.setFallback(on: true)
        access.setFallback([], in: plan)
        let other = try repository.createAgent(named: "Jeeves", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        access.setOwner(try XCTUnwrap(access.users.first { $0.name == "Ada" }), ofBot: other.id)
        runtime.start(agent: other, repository: repository)
        try XCTUnwrap(processes.last).fail(.usageLimit)
        XCTAssertNil(runtime.runningHarness(for: other.id), "An empty list falls back nowhere, whatever the Hub's says")
        withExtendedLifetime(bots) {}
    }

    /// As on the Mac, a bot first tries another login on its own harness, then the others: entries on its own
    /// harness come first, in the list's order, whatever their place in it.
    func testABotTriesItsOwnHarnessesLoginsBeforeOthers() throws {
        let (bots, runtime, repository, bot) = try hub(lendsClaude: true)
        let work = try repository.harnessProfiles.create(provider: .codex, named: "Work")
        runtime.harnessProfiles = repository.harnessProfiles
        access.plans.first { $0.name == "Codex" }.map { access.set(HubHarness(provider: .codex, profile: work.id), included: true, in: $0) }
        access.setFallback([HubHarness(provider: .claudeCode, profile: nil), HubHarness(provider: .codex, profile: work.id)],
                           in: try XCTUnwrap(access.plans.first { $0.name == "Codex" }))
        runtime.start(agent: bot, repository: repository)
        try XCTUnwrap(processes.last).fail(.usageLimit)

        XCTAssertEqual(runtime.runningHarness(for: bot.id), .codex, "Codex's Work login comes before Claude Code")
        XCTAssertEqual(processes.last?.launch.profileOverride, work.id)
        withExtendedLifetime(bots) {}
    }

    func testRefusedClaudeAccountsTryBothPlanProfilesBeforeCodex() throws {
        let (bots, runtime, repository, bot) = try hub(lendsClaude: true, primary: .claudeCode)
        defer { withExtendedLifetime(bots) {} }
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code: { path: /bin/sh, profiles: [First, Second] }
          codex: /bin/sh
        plans:
          Codex:
            harnesses: [claude-code, claude-code/First, claude-code/Second, codex]
            fallback: [codex, claude-code/First, claude-code/Second]
        """)
        let profiles = repository.harnessProfiles
        try ServerAccess.apply(configuration, to: access, profiles: profiles)
        runtime.harnessProfiles = profiles
        let logins = ServerLogins(configuration: configuration, profiles: profiles)
        runtime.start(agent: bot, repository: repository)
        for name in ["First", "Second"] {
            try XCTUnwrap(processes.last).fail(.authenticationRequired)
            let launch = try XCTUnwrap(processes.last?.launch)
            XCTAssertEqual(launch.provider, .claudeCode)
            XCTAssertEqual(launch.profileOverride, try logins.login(.claudeCode, profile: name).id)
        }
        XCTAssertEqual(processes.map(\.launch.provider), [.claudeCode, .claudeCode, .claudeCode])
        try XCTUnwrap(processes.last).fail(.authenticationRequired)
        XCTAssertEqual(processes.map(\.launch.provider), [.claudeCode, .claudeCode, .claudeCode, .codex])
    }

    #if os(macOS) || os(Linux)
    func testServerRetriesTheInterruptedTurnWithEachProfilesActualClaudeCredential() async throws {
        if let problem = PlatformHarnessIsolation().problem() { throw XCTSkip(problem) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let program = root.appendingPathComponent("claude")
        let script = #"""
        #!/bin/sh
        # A locally signed-in account can still be refused when it attempts a turn.
        if [ "$1" = auth ] && [ "$2" = status ]; then
          echo '{"loggedIn":true}'
          exit 0
        fi
        while IFS= read -r line; do
          case "$line" in
            *'"user"'*)
              credential=
              IFS= read -r credential < "$CLAUDE_CONFIG_DIR/.credentials.json"
              case "$credential" in
                *accepted-second*) account=second ;;
                *refused-first*) account=first ;;
                *refused-default*) account=default ;;
                *) account=unexpected ;;
              esac
              echo "$account" >> attempts
              if [ "$account" = second ]; then
                echo '{"type":"result","is_error":false,"result":"done"}'
              else
                echo '{"type":"result","is_error":true,"result":"API Error: 401 OAuth access token has expired."}'
              fi ;;
          esac
        done
        """#
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let configuration = try ServerConfiguration(yaml: """
        data: \(root.path)/data
        harnesses:
          claude-code: { path: \(program.path), profiles: [First, Second] }
          codex: /bin/false
        plans:
          Work:
            harnesses: [claude-code, claude-code/First, claude-code/Second, codex]
            fallback: [codex, claude-code/First, claude-code/Second]
        """)
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("unused") })
        defer { hub.runtime.stopAll() }
        let repository = hub.repository
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        for (name, token) in [(nil as String?, "refused-default"), ("First", "refused-first"), ("Second", "accepted-second")] {
            let folder = logins.profiles.accountHome(try logins.login(.claudeCode, profile: name))
            try Data(#"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":4102444800000}}"#.utf8)
                .write(to: folder.appendingPathComponent(".credentials.json"))
        }
        let person = try hub.access.addUser(named: "Ada")
        hub.access.move(person, to: try XCTUnwrap(hub.access.plans.first { $0.name == "Work" }))
        let bot = try repository.createAgent(named: "Alfred", harnessIdentifier: "claude-code").agent
        hub.access.setOwner(person, ofBot: bot.id)
        var turn = AgentTurnRecovery(sessionStateURL: repository.storage(for: bot.id).sessionState(provider: .claudeCode, extendedAccess: false))
        try turn.begin()
        hub.runtime.start(agent: bot, repository: repository)
        let deadline = ContinuousClock.now + .seconds(15)
        while turn.hasUnfinishedTurn, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let activity = hub.runtime.activity.log(for: bot.id)
        XCTAssertFalse(activity.entries.contains { $0.title == "Starting Codex" }, activity.text)
        let attempts = repository.directory(for: bot).appendingPathComponent("attempts")
        XCTAssertEqual(try String(contentsOf: attempts, encoding: .utf8).split(separator: "\n"), ["default", "first", "second"])
        XCTAssertEqual(hub.runtime.runningProfile(for: bot, repository: repository), try logins.login(.claudeCode, profile: "Second").id)
        XCTAssertEqual(hub.runtime.snapshot(for: bot.id).phase, .ready)
        XCTAssertFalse(turn.hasUnfinishedTurn, activity.text)
    }
    #endif

    /// noodled fills each plan's list from its file, each entry the Hub's login for the harness or profile it names;
    /// a plan whose file has none has no list of its own.
    func testTheFileFillsEachPlansFallback() throws {
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("logins"))
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code: /bin/sh
          codex: { path: /bin/sh, profiles: [Work] }
        plans:
          Family:
            harnesses: [claude-code, codex/Work]
            fallback: [codex/Work, claude-code]
          Guests:
            harnesses: [claude-code]
        """)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        try ServerAccess.apply(configuration, to: access, profiles: repository.harnessProfiles)
        let work = try ServerLogins(configuration: configuration, profiles: repository.harnessProfiles).login(.codex, profile: "Work").id
        XCTAssertEqual(access.plans.first { $0.name == "Family" }?.fallback,
                       [HubHarness(provider: .codex, profile: work), HubHarness(provider: .claudeCode, profile: nil)])
        XCTAssertNil(access.plans.first { $0.name == "Guests" }?.fallback)
    }
}
