import Foundation
import NoodleCore
@testable import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

/// What Settings changes for this PC's bots does something here: each reaches the shared runtime that acts on it.
@MainActor
struct BotSettingsTests {
    /// Runs `test` on a runtime of its own whose one bot, on a stand-in for Codex, last did something an hour ago.
    private func withBot(_ test: (LocalRuntime, StandInBot) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "NoodleWindowsTests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        let root = folder.appendingPathComponent("Workspace", isDirectory: true)
        let made = WorkspaceRepository(rootURL: root, launcherExecutableURL: messenger)
        try made.prepare()
        let ada = try made.createAgent(named: "Ada", harnessIdentifier: HarnessProvider.codex.rawValue).agent
        defaults.set([ada.id.uuidString: Date().addingTimeInterval(-3600).timeIntervalSince1970], forKey: "Noodle.heartbeat.lastActivityDates")
        let bots = StandInBots()
        let runtime = try LocalRuntime(root: root, messenger: messenger, credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults,
                                       findOwn: { [.codex: #"C:\Stand-in\codex.exe"#] }, makeProcess: { bots.make($0) })
        runtime.coordinator.start(agent: ada, repository: runtime.repository)
        let bot = try #require(bots.started.last)
        bot.takesHeartbeats = true
        try test(runtime, bot)
    }

    /// Wake idle bots: on, a bot idle for longer than Wake after gets one heartbeat; off, none comes.
    @Test func idleBotsAreWokenOnlyWhileSettingsSaySo() throws {
        try withBot { runtime, bot in
            runtime.coordinator.checkHeartbeats()
            #expect(bot.heartbeats == 1)
            runtime.coordinator.checkHeartbeats()
            #expect(bot.heartbeats == 1)
        }
        try withBot { runtime, bot in
            runtime.coordinator.configureHeartbeats(enabled: false)
            runtime.coordinator.checkHeartbeats()
            #expect(bot.heartbeats == 0)
        }
    }

    /// Keep PC awake while bots work holds Windows awake only while it is on and a bot is at work.
    @Test func thePCIsKeptAwakeOnlyWhileABotWorks() throws {
        try withBot { runtime, bot in
            let awake = { runtime.coordinator.sleepController.isPreventingIdleSleep }
            bot.work()
            #expect(!awake())
            runtime.coordinator.configurePreventIdleSleepWhileWorking(true)
            #expect(awake())
            bot.finishTurn()
            #expect(!awake())
            bot.work()
            #expect(awake())
            runtime.coordinator.configurePreventIdleSleepWhileWorking(false)
            #expect(!awake())
        }
    }

    /// The welcome makes the starter team and its group on the account just signed in, once: someone with bots gets none.
    @Test func theWelcomeMakesTheStarterTeamForSomeoneWithNoBots() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("welcome-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        let runtime = try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                       credentialKey: { Data(repeating: 7, count: 32) }, findOwn: { [:] }, makeProcess: { StandInBots().make($0) })

        let made = try #require(try runtime.makeStarterTeamIfFirst(on: .claudeCode, style: .real))

        #expect(made.team.count == 3)
        #expect(Set(runtime.bots.map(\.id)) == Set(made.team.map(\.id)))
        #expect(made.team.allSatisfy { $0.draft.provider == HarnessProvider.claudeCode.rawValue && $0.draft.avatarImageData != nil })
        #expect(runtime.groups.map(\.draft.name) == ["Team"])
        #expect(Set(made.group.draft.botIDs) == Set(made.team.map(\.id)))
        #expect(try runtime.makeStarterTeamIfFirst(on: .codex, style: .real) == nil)
        #expect(runtime.bots.count == 3)
    }

    /// The reply sound is None, Windows' own choice, or a sound this PC has; earlier versions kept only whether one plays.
    @Test func theReplySoundIsChosenAndKept() {
        let defaults = UserDefaults.standard, keys = ["PlaysReplySound", "ReplySound"], kept = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, kept) { defaults.set(value, forKey: key) } }
        for key in keys { defaults.removeObject(forKey: key) }
        #expect(Sound.chosen == Sound.standard)
        defaults.set(false, forKey: "PlaysReplySound")
        #expect(Sound.chosen == Sound.none)
        #expect(Sound.choices.contains("Chimes"))
        Sound.chosen = "Chimes"
        #expect(Sound.chosen == "Chimes")
        Sound.chosen = Sound.none
        #expect(Sound.chosen == Sound.none)
    }
}
