// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
@testable import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

/// What Settings changes for this PC's bots does something here: each reaches the shared runtime that acts on it.
@MainActor
struct BotSettingsTests {
    /// Runs `test` on a runtime of its own whose one bot, on a stand-in for Codex, last did something an hour ago.
    private func withBot(_ test: (LocalRuntime, StandInBot) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("settings-\(UUID().uuidString)", isDirectory: true)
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
        let memory = RuntimeMemory(file: root.appendingPathComponent("runtime-memory.json"))
        memory.set([ada.id: Date().addingTimeInterval(-3600)], for: "Noodle.heartbeat.lastActivityDates")
        memory.writeNow()
        let bots = StandInBots()
        let runtime = try LocalRuntime(root: root, messenger: messenger, credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults,
                                       discovery: HarnessDiscovery(fixed: [.codex: #"C:\Stand-in\codex.exe"#]), makeProcess: { bots.make($0) })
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

    /// A bot that used up its spending budget is held here until the budget is reset, as on the Mac; its tokens are kept in
    /// this PC's usage.
    @Test func aBotOverItsBudgetIsHeldUntilItIsReset() throws {
        try withBot { runtime, bot in
            let id = bot.configuration.id
            try runtime.setBudget(TokenLimit(tokens: 1000, length: 1, unit: .weeks), for: id)
            #expect(runtime.budgets.used(by: id) == 0)
            runtime.coordinator.onUsage?(UsageSample(date: Date(), agentID: id, agentName: "Ada", harness: "codex", model: "gpt",
                                                     tokens: UsageTokens(input: 900, output: 200), costUSD: nil))
            #expect(runtime.coordinator.heldAgents[id] != nil)
            #expect(runtime.budgets.used(by: id) == 1100)
            let conversation = try #require(try runtime.repository.loadConversations().first { $0.participantIDs == [id] })
            let pause = try #require(runtime.pause(of: conversation.id))
            #expect(pause.summary == "Spending budget reached")
            #expect(pause.detail?.contains("Continues") == true)
            #expect(pause.kick == nil)

            try runtime.resetBudget(for: id)

            #expect(runtime.coordinator.heldAgents[id] == nil)
            try runtime.setBudget(nil, for: id)
            #expect(try runtime.repository.loadAgentBudget(runtime.repository.loadAgents()[0]) == nil)
        }
        #expect(BudgetSection.limit(tokens: "1,000,000", length: "2", unit: .days) == .some(TokenLimit(tokens: 1_000_000, length: 2, unit: .days)))
        #expect(BudgetSection.limit(tokens: " ", length: "", unit: .days) == .some(nil))
        #expect(BudgetSection.limit(tokens: "many", length: "1", unit: .days) == nil)
        #expect(BudgetSection.limit(tokens: "5", length: "0", unit: .days) == nil)
        #expect(BudgetSection.limit(tokens: "1.000.000", length: "1.5", unit: .weeks) == nil, "Not 15 weeks")
        #expect(BudgetSection.limit(tokens: "1.000.000", length: " 1 ", unit: .weeks) == .some(TokenLimit(tokens: 1_000_000, length: 1, unit: .weeks)))
    }

    /// Usage of this PC's bots: the ledger keeps what each used, one bot's alone when asked, and the chart has a column for
    /// every day of the period under a round number.
    @Test func thisPCsBotsHaveUsage() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let usage = UsageHistory(url: folder.appendingPathComponent("usage.sqlite")), ada = UUID(), now = Date()
        for (bot, name, tokens) in [(ada, "Ada", 300), (UUID(), "Ben", 100)] {
            usage.record(UsageSample(date: now, agentID: bot, agentName: name, harness: "codex", model: "", tokens: UsageTokens(input: tokens), costUSD: nil))
        }
        let range = UsageReport.range(.week, now: now)
        let all = await usage.loadDays(from: range.lowerBound, to: range.upperBound, agentID: nil)
        #expect(UsageReport(days: all, span: .week, grouping: .agent, metric: .tokens, now: now).rows.map(\.group) == ["Ada", "Ben"])
        let one = await usage.loadDays(from: range.lowerBound, to: range.upperBound, agentID: ada)
        #expect(UsageReport(days: one, span: .week, grouping: .agent, metric: .tokens, now: now).tokens.total == 300)

        #expect(LocalUsageView.buckets(range, by: .day).count == 7)
        #expect(LocalUsageView.buckets(UsageReport.range(.year, now: now), by: .month).count == 12)
        #expect([0, 1, 3, 40, 100, 5001].map(LocalUsageView.ceiling) == [1, 1, 5, 50, 100, 10_000])
    }

    /// A bot of this PC can run on a named login of its harness, offered after the default one; deleting the login puts the
    /// bot back on the default, never on another account.
    @Test func aBotRunsOnAProfileOfItsHarnessUntilTheProfileIsDeleted() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("profiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        let runtime = try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                       credentialKey: { Data(repeating: 7, count: 32) }, discovery: HarnessDiscovery(fixed: [.codex: #"C:\Stand-in\codex.exe"#]),
                                       makeProcess: { StandInBots().make($0) })
        let work = try runtime.harnessProfiles.create(provider: .codex, named: "Work")
        #expect(throws: (any Error).self) { try runtime.harnessProfiles.create(provider: .codex, named: " ") }
        let codex = runtime.harnesses(keeping: nil).filter { $0.provider == "codex" }
        #expect(codex.map(\.profile) == [nil, work.id])
        #expect(BotEditor.harnessRows([("This PC", codex)]).map(\.title).last == "Codex (Work)")

        let ada = try await runtime.create(LinkBotDraft(name: "Ada", provider: "codex", profile: work.id))
        let agent = try #require(try runtime.repository.loadAgents().first { $0.id == ada.id })
        #expect(try runtime.repository.loadAgentHarnessProfile(agent) == work.id)
        #expect(runtime.bots.first?.draft.profile == work.id)

        try runtime.deleteProfile(work)

        #expect(try runtime.repository.loadAgentHarnessProfile(agent) == nil)
        #expect(runtime.harnessProfiles.profiles(for: .codex).isEmpty)
        #expect(HarnessProfileRows.status(.authenticated, waiting: true, account: "a@example.com", failed: false) == "Sign-in required")
    }

    /// The welcome makes the starter team and its group on the account just signed in, once: someone with bots gets none.
    @Test func theWelcomeMakesTheStarterTeamForSomeoneWithNoBots() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("welcome-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        let runtime = try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                       credentialKey: { Data(repeating: 7, count: 32) }, discovery: HarnessDiscovery(fixed: [:]), makeProcess: { StandInBots().make($0) })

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
