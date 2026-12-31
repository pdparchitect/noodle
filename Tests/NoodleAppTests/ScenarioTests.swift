// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if NOODLE_DEV_HOOKS
import Foundation
import NoodleBrand
import NoodleCore
import NoodleLaunchChecks
import XCTest
@testable import Noodle
@testable import NoodleRuntime

/// Scenarios are loaded by path from `Scenarios/` at the repository root. Every folder there is
/// loaded, seeded and played here, so a scenario that no longer fits the app fails before a capture run does.
@MainActor final class ScenarioTests: XCTestCase {
    private static let scenariosRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Scenarios", isDirectory: true)
    private var directories: [URL] = []
    private var suites: [String] = []
    private var sessions: [ScenarioSession] = []

    override func tearDown() async throws {
        for session in sessions {
            // Recording installs a process-wide event monitor, independent of the store.
            session.takesShots = false
            session.store.stopMonitoring()
        }
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-scenario-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    private func session(_ scenario: Scenario) throws -> ScenarioSession {
        let suite = "Noodle.ScenarioTests.\(UUID())"
        suites.append(suite)
        let session = try ScenarioSession(scenario, root: try directory(), defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        session.sleep = { _ in await Task.yield() }
        sessions.append(session)
        return session
    }

    /// Two bots, one of them stopped at its usage limit, and a short history with the first.
    private func fixture(timeline: String = "[]", extra: String = "", botExtra: String = "", in folder: URL? = nil) throws -> URL {
        let folder = try folder ?? directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = """
        { "version": 1, "title": "Fixture", "clock": "09:41", \(extra)
          "harnesses": { "claude-code": { "models": "builtin" },
                         "grok-build": { "models": [ { "id": "grok-code", "name": "Grok Code", "efforts": ["low", "high"], "defaultEffort": "high", "default": true } ] } },
          "agents": [ { "key": "ada", "name": "Ada", "harness": "claude-code", "model": "opus", "effort": "high", "autoReplies": ["On it."] \(botExtra) },
                      { "key": "rex", "name": "Rex", "harness": "grok-build", "model": "grok-code",
                        "status": { "phase": "failed", "detail": "Usage limit reached", "failure": "usageLimit" } } ],
          "conversations": [ { "key": "ada", "direct": "ada", "messages": [
              { "key": "ask", "at": "-1d 17:05", "from": "user", "text": "Can you look at the parser change?" },
              { "at": "09:30", "from": "ada", "text": "Yes. Two small things, both in the tokenizer." } ] },
            { "key": "rex", "direct": "rex" } ],
          "timeline": \(timeline) }
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("scenario.json"))
        return folder
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out waiting until \(what)")
    }

    /// The scenario, or nothing when it is only waiting for scripts/scenario.sh to fetch media.
    private func loaded(_ folder: URL) throws -> Scenario? {
        do { return try Scenario.load(from: folder) } catch let error as ScenarioError
            where error.needsFetch { return nil }
    }

    func testEveryScenarioFolderLoadsSeedsAndPlays() async throws {
        // A folder is a scenario when it holds one. The cache of what has been fetched,
        // beside them, is not.
        let folders = try FileManager.default.contentsOfDirectory(at: Self.scenariosRoot, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("scenario.json").path) }
        XCTAssertFalse(folders.isEmpty, "Scenarios/ holds no scenarios")

        for folder in folders {
            let name = folder.lastPathComponent
            // Media named by web address is only in the ignored cache scripts/scenario.sh fills,
            // so a fresh checkout plays the scenarios that do not wait on it.
            guard let scenario = try loaded(folder) else { continue }
            let session = try session(scenario)
            let store = try XCTUnwrap(session.store), seeded = session.seeded
            XCTAssertTrue(store.storageReady, name)
            XCTAssertNil(store.errorMessage, name)

            XCTAssertEqual(store.agents.count, scenario.agents.count, name)
            for entry in scenario.agents {
                let agent = try XCTUnwrap(store.agents.first { $0.id == seeded.agents[entry.key]?.id }, "\(name): \(entry.key)")
                XCTAssertEqual(agent.displayName, entry.name, name)
                XCTAssertEqual(agent.harnessIdentifier, entry.harness, name)
                XCTAssertEqual(agent.modelIdentifier, entry.model, name)
                XCTAssertEqual(agent.avatarImageData != nil, entry.avatar?.image != nil, "\(name): \(entry.key)")
                // The sandboxed app cannot ask whether a file in its container is executable, which is how a
                // harness of the user's own is found. One that Noodle installed is found without asking.
                let installation = try XCTUnwrap(store.runtime.installation(for: agent), "\(name): \(entry.harness) should look installed")
                XCTAssertTrue(ManagedHarnessStore(root: store.repository.rootURL.deletingLastPathComponent().appendingPathComponent("Home")).manages(installation), "\(name): \(entry.harness)")
            }

            let entries = scenario.conversations ?? []
            XCTAssertEqual(store.conversations.count, scenario.agents.count + entries.filter { $0.group != nil }.count, name)
            for entry in entries {
                let conversation = try XCTUnwrap(store.conversations.first { $0.id == seeded.conversations[entry.key]?.id }, "\(name): \(entry.key)")
                let messages = store.messages(for: conversation)
                XCTAssertEqual(messages.count, entry.messages?.count ?? 0, "\(name): \(entry.key)")
                for (message, expected) in zip(messages, entry.messages ?? []) {
                    XCTAssertEqual(message.author, expected.from == "user" ? .user : .agent(try XCTUnwrap(seeded.agents[expected.from]).id), "\(name): \(expected.at)")
                    XCTAssertEqual(message.body, expected.text, name)
                    XCTAssertEqual(message.delivery, expected.delivery ?? .delivered, "\(name): \(expected.at)")
                    XCTAssertEqual(message.attachments.count, expected.attachments?.count ?? 0, "\(name): \(expected.at)")
                    for attachment in store.attachments(for: message) {
                        XCTAssertTrue(FileManager.default.fileExists(atPath: store.attachmentFileURL(attachment).path), "\(name): \(attachment.originalFilename)")
                    }
                    XCTAssertEqual(store.attachments(for: message).count, message.attachments.count, "\(name): \(expected.at)")
                    XCTAssertEqual(message.reactions?.map(\.emoji) ?? [], expected.reactions?.map(\.emoji) ?? [], "\(name): \(expected.at)")
                }
                XCTAssertEqual(conversation.updatedAt, messages.last?.createdAt ?? conversation.updatedAt, "\(name): \(entry.key) sorts by its last message")
                let background = store.background(for: conversation)
                XCTAssertEqual(background.preset, entry.background?.preset, "\(name): \(entry.key)")
                let media = entry.background?.image ?? entry.background?.video
                XCTAssertEqual(background.imageFilename != nil, media != nil, "\(name): \(entry.key)")
                XCTAssertEqual(background.mediaKind == .video, entry.background?.video != nil, "\(name): \(entry.key) keeps what it was given")
                if background.imageFilename != nil {
                    let url = try XCTUnwrap(store.repository.backgroundImageURL(background, conversationID: conversation.id))
                    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(name): \(entry.key)")
                }
                XCTAssertEqual(store.hasUnreadMessages(in: conversation), entry.unread == true, "\(name): \(entry.key)")
                XCTAssertEqual(store.isPinned(conversation.id), entry.pinned == true, "\(name): \(entry.key)")
            }
            if let selected = scenario.present?.select {
                XCTAssertEqual(store.selectedConversationID, seeded.conversations[selected]?.id, name)
            }
            if let draft = scenario.present?.draft { XCTAssertEqual(store.draft, draft, name) }
            XCTAssertEqual(store.pendingAttachments.count, scenario.present?.draftAttachments?.count ?? 0, name)

            store.startAgents()
            for entry in scenario.agents {
                let agent = try XCTUnwrap(seeded.agents[entry.key])
                let snapshot = store.runtime.snapshot(for: agent.id)
                XCTAssertEqual(snapshot.phase, entry.status?.phase ?? .ready, "\(name): \(entry.key)")
                if let detail = entry.status?.detail { XCTAssertEqual(snapshot.detail, detail, "\(name): \(entry.key)") }
                XCTAssertEqual(snapshot.failure != nil, entry.status?.failure != nil, "\(name): \(entry.key)")
                XCTAssertEqual(store.runtime.models(for: entry.harness).map(\.id), scenario.models(for: try XCTUnwrap(HarnessProvider(rawValue: entry.harness))).map(\.id), name)
            }

            // Play the whole timeline: no delays, and the owner's part is played for them.
            var typed = 0, shots: [String] = []
            session.pause = { pause in
                switch pause {
                case .key: break
                case .shot(let shot): shots.append(shot)
                case .userMessage(let bot):
                    guard let conversation = seeded.directs[bot] else { return false }
                    store.setDraft("Go ahead.", for: conversation.id)
                    store.sendDraft(to: conversation.id)
                    typed += 1
                }
                return true
            }
            try await session.play()

            let timeline = scenario.timeline ?? []
            XCTAssertEqual(shots, timeline.compactMap(\.capture), name)
            XCTAssertEqual(typed, timeline.filter { $0.waitFor == .userMessage }.count, name)
            let seededMessages = entries.reduce(0) { $0 + ($1.messages?.count ?? 0) }
            let sent = timeline.filter { $0.reply != nil || $0.say != nil || $0.type != nil }.count
            let expected = seededMessages + sent + typed
            let saved = try store.conversations.reduce(0) { $0 + (try store.repository.loadMessages(conversationID: $1.id).count) }
            XCTAssertEqual(saved, expected, "\(name): messages after the timeline")
            XCTAssertEqual(store.messagesByConversation.values.reduce(0) { $0 + $1.count }, expected, "\(name): the store shows what was saved")
            for entry in scenario.agents {
                guard let last = timeline.last(where: { $0.agent == entry.key && $0.status != nil })?.status else { continue }
                XCTAssertEqual(store.runtime.snapshot(for: try XCTUnwrap(seeded.agents[entry.key]).id).phase, last.phase, "\(name): \(entry.key) after the timeline")
            }
            XCTAssertEqual(store.errorMessage, timeline.last { $0.error != nil }?.error, name)
        }
    }

    /// Media a scenario names by web address lives in an ignored cache that only
    /// scripts/scenario.sh fills, so a fresh checkout has none of it. That is a scenario waiting
    /// to be fetched, not a broken one, and it has to be told apart from a real mistake.
    func testAScenarioWaitingToBeFetchedIsNotABrokenOne() throws {
        let folder = try fixture(extra: "\"film\": { \"background\": \"https://example.com/video/1/\" },")
        XCTAssertThrowsError(try Scenario.load(from: folder)) {
            XCTAssertTrue(try! XCTUnwrap($0 as? ScenarioError).needsFetch, $0.localizedDescription)
        }
        let listing = try XCTUnwrap(
            ScenarioSession.listings(in: folder.deletingLastPathComponent())
                .first { $0.folder == folder.standardizedFileURL })
        XCTAssertTrue(listing.needsFetch)
        XCTAssertEqual(listing.title, "Fixture")

        // A genuine mistake stays a plain error.
        XCTAssertThrowsError(try Scenario.load(from: try fixture(extra: "\"clok\": \"10:00\","))) {
            XCTAssertFalse(try! XCTUnwrap($0 as? ScenarioError).needsFetch, $0.localizedDescription)
        }
    }

    func testUnknownKeysAndMissingAssetsFail() throws {
        XCTAssertEqual(try Scenario.load(from: try fixture()).title, "Fixture")

        XCTAssertThrowsError(try Scenario.load(from: try fixture(extra: "\"clok\": \"10:00\","))) {
            XCTAssertTrue($0.localizedDescription.contains("clok"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try Scenario.load(from: try fixture(botExtra: ", \"avatar\": { \"symbl\": \"hammer.fill\" }"))) {
            XCTAssertTrue($0.localizedDescription.contains("agents[0].avatar.symbl"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try Scenario.load(from: try fixture(botExtra: ", \"avatar\": { \"image\": \"assets/nobody.png\" }"))) {
            XCTAssertTrue($0.localizedDescription.contains("assets/nobody.png"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try Scenario.load(from: try fixture(timeline: "[ { \"agent\": \"ada\", \"reply\": { \"text\": \"Done.\", \"attachments\": [ { \"file\": \"../outside.txt\" } ] } } ]"))) {
            XCTAssertTrue($0.localizedDescription.contains("outside.txt"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try Scenario.load(from: try fixture(timeline: "[ { \"agent\": \"grace\", \"status\": { \"phase\": \"ready\" } } ]"))) {
            XCTAssertTrue($0.localizedDescription.contains("grace"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try Scenario.load(from: try fixture(extra: "\"appearance\": \"sepia\",")))
        XCTAssertNoThrow(try Scenario.load(from: try fixture(extra: "\"appearance\": \"light\",")), "light, to see the app as a light Mac shows it")
    }

    func testABotCanWearABuiltInFaceByName() throws {
        let scenario = try Scenario.load(from: try fixture(botExtra: ", \"avatar\": { \"image\": \"face:feminine-03\" }"))
        let session = try session(scenario)
        let agent = try XCTUnwrap(session.store.agents.first { $0.id == session.seeded.agents["ada"]?.id })
        XCTAssertEqual(agent.avatarImageData, BotFaces.url(named: "feminine-03").flatMap { try? Data(contentsOf: $0) })
        XCTAssertNotNil(agent.avatarImageData)

        XCTAssertThrowsError(try Scenario.load(from: try fixture(botExtra: ", \"avatar\": { \"image\": \"face:nobody\" }"))) {
            XCTAssertTrue($0.localizedDescription.contains("face:nobody"), $0.localizedDescription)
        }
    }

    func testPinnedConversationsSitAboveTheRestInTheOrderListed() throws {
        let folder = try fixture()
        let file = folder.appendingPathComponent("scenario.json")
        let json = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "{ \"key\": \"rex\", \"direct\": \"rex\" }", with: "{ \"key\": \"rex\", \"direct\": \"rex\", \"pinned\": true }")
            .replacingOccurrences(of: "\"direct\": \"ada\",", with: "\"direct\": \"ada\", \"pinned\": true,")
        try Data(json.utf8).write(to: file)
        let session = try session(try Scenario.load(from: folder))
        XCTAssertEqual(session.store.pinnedConversations.map(\.id),
                       [session.seeded.conversations["ada"]?.id, session.seeded.conversations["rex"]?.id].compactMap { $0 })
        XCTAssertTrue(session.store.directConversations.isEmpty)
    }

    func testSettingsKeysAreKnownPreferences() throws {
        let settings = "\"settings\": { \"chatAttachmentLayout\": \"stack\", \"Noodle.firstBotSetup.dismissed\": true },"
        let scenario = try Scenario.load(from: try fixture(extra: settings))
        let session = try session(scenario)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: try XCTUnwrap(suites.last)))
        XCTAssertEqual(defaults.string(forKey: ChatAttachmentLayout.defaultsKey), ChatAttachmentLayout.stack.rawValue)
        XCTAssertTrue(defaults.bool(forKey: FirstBotSetup.dismissedKey))
        XCTAssertEqual(MessageDeliveryMode.load(from: defaults), .queue, "Scripted bots never wait for the on-device classifier")
        XCTAssertNil(session.store.errorMessage)

        XCTAssertThrowsError(try Scenario.load(from: try fixture(extra: "\"settings\": { \"chatAttachmentLayuot\": \"stack\" },"))) {
            XCTAssertTrue($0.localizedDescription.contains("chatAttachmentLayuot"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try Scenario.load(from: try fixture(extra: "\"settings\": { \"messageDeliveryMode\": \"automatic\" },")))
    }

    func testSeededHistoryIsNotRedeliveredAtStart() async throws {
        let session = try session(try Scenario.load(from: try fixture()))
        let ada = try XCTUnwrap(session.seeded.agents["ada"])
        XCTAssertEqual(try session.repository.latestMessages(for: ada.id, consuming: false).count, 0)
        session.store.startAgents()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(session.process(for: "ada")?.notifications, 0)
        XCTAssertEqual(session.process(for: "rex")?.notifications, 0)

        // The same start does wake a bot for a message it has not read, and fetching it is what marks it delivered.
        let unread = try self.session(try Scenario.load(from: try fixture()))
        let conversation = try XCTUnwrap(unread.seeded.conversations["ada"])
        let message = try unread.repository.sendUserMessage(conversationID: conversation.id, body: "One more thing.")
        XCTAssertEqual(message.delivery, .queued)
        unread.store.startAgents()
        await waitUntil("the unread message wakes its bot") { unread.process(for: "ada")?.notifications == 1 }
        XCTAssertEqual(try unread.repository.loadMessages(conversationID: conversation.id).last?.delivery, .delivered)
    }

    func testFailedStatusOffersKickConfirmation() async throws {
        let session = try session(try Scenario.load(from: try fixture()))
        let rex = try XCTUnwrap(session.seeded.agents["rex"])
        session.store.startAgents()
        XCTAssertEqual(session.runtime.snapshot(for: rex.id).failure, .usageLimit)
        XCTAssertNil(session.runtime.kick(agent: try XCTUnwrap(session.seeded.agents["ada"]), repository: session.repository), "A ready bot has nothing to confirm")

        let request = try XCTUnwrap(session.runtime.kick(agent: rex, repository: session.repository))
        XCTAssertEqual(request.failure, .usageLimit)
        XCTAssertEqual(request.title, "Usage limit reached")
        XCTAssertEqual(session.runtime.snapshot(for: rex.id).phase, .failed, "Nothing restarts before the confirmation")

        session.runtime.confirmKick(request, repository: session.repository)
        await waitUntil("the kicked bot is ready") { session.runtime.snapshot(for: rex.id).phase == .ready }
        XCTAssertNil(session.runtime.snapshot(for: rex.id).failure)
    }

    /// Opened to look at, a scenario shows its starting state and nothing moves on its own: the timeline is for a
    /// capture run, which photographs or records it.
    @MainActor func testOpeningAScenarioToLookAtItLeavesTheTimelineUnplayed() async throws {
        let timeline = "[ { \"agent\": \"ada\", \"reply\": { \"text\": \"All 42 parser tests pass.\" } } ]"
        let session = try session(try Scenario.load(from: try fixture(timeline: timeline)))
        let conversation = try XCTUnwrap(session.seeded.conversations["ada"])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = NoodleAppIdentity.name
        window.contentViewController = NSViewController()
        window.contentViewController?.view = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.isReleasedWhenClosed = false
        defer { window.close() }

        try await session.start(benchmark: nil)
        XCTAssertEqual(try session.repository.loadMessages(conversationID: conversation.id).map(\.body),
                       ["Can you look at the parser change?", "Yes. Two small things, both in the tokenizer."])
    }

    func testTasksListWaitingOnMeFirstAndTimelineStepsMoveThem() async throws {
        let timeline = """
        [ { "agent": "ada", "task": { "key": "fix", "state": "waiting", "on": "user", "note": "Which branch?" } },
          { "agent": "rex", "task": { "key": "triage", "title": "Triage new reports" } } ]
        """
        let tasks = """
        , "tasks": [ { "key": "fix", "title": "Fix the tokenizer", "at": "09:30" },
                     { "key": "old", "title": "Review the parser", "at": "-1d 17:10", "state": "done" } ]
        """
        let session = try session(try Scenario.load(from: try fixture(timeline: timeline, botExtra: tasks)))
        let store = try XCTUnwrap(session.store)
        XCTAssertEqual(store.openTasks(waitingOnMeOnly: false).map(\.task.title), ["Fix the tokenizer"])
        XCTAssertTrue(store.openTasks(waitingOnMeOnly: true).isEmpty)

        try await session.play()
        XCTAssertEqual(store.openTasks(waitingOnMeOnly: false).map(\.task.title), ["Fix the tokenizer", "Triage new reports"],
                       "Waiting on the person comes first.")
        let waiting = try XCTUnwrap(store.openTasks(waitingOnMeOnly: true).first)
        XCTAssertEqual(waiting.task.note, "Which branch?")
        XCTAssertEqual(waiting.task.conversationID, session.seeded.directs["ada"]?.id)
    }

    func testFeedbackOnATaskGoesToItsConversationWithTheTask() async throws {
        let tasks = """
        , "tasks": [ { "key": "fix", "title": "Fix the tokenizer", "at": "09:30", "state": "waiting", "on": "user" } ]
        """
        let session = try session(try Scenario.load(from: try fixture(botExtra: tasks)))
        let store = try XCTUnwrap(session.store)
        let entry = try XCTUnwrap(store.openTasks(waitingOnMeOnly: true).first)
        try store.sendFeedback("Use main", on: entry.task, of: entry.agent.id)

        let direct = try XCTUnwrap(session.seeded.directs["ada"])
        let sent = try XCTUnwrap(store.repository.loadMessages(conversationID: direct.id).last)
        XCTAssertEqual(sent.body, "Use main")
        XCTAssertEqual(sent.task, TaskReference(entry.task, agentID: entry.agent.id))
        XCTAssertEqual(store.openTasks(waitingOnMeOnly: true).first?.task.state, .waiting, "Only the bot moves its task.")
    }

    func testAMessageToAStoppedBotStaysSent() async throws {
        let timeline = "[ { \"in\": \"rex\", \"say\": { \"text\": \"Are you there?\" } }, { \"in\": \"ada\", \"say\": { \"text\": \"Morning.\" } } ]"
        let session = try session(try Scenario.load(from: try fixture(timeline: timeline)))
        session.store.startAgents()
        try await session.play()
        let rex = try XCTUnwrap(session.seeded.conversations["rex"]), ada = try XCTUnwrap(session.seeded.conversations["ada"])
        XCTAssertEqual(try session.repository.loadMessages(conversationID: rex.id).last?.delivery, .queued)
        XCTAssertEqual(try session.repository.loadMessages(conversationID: ada.id).last?.delivery, .delivered)
        XCTAssertEqual(try session.repository.loadMessages(conversationID: ada.id).count, 3, "The timeline speaks for the bots until it ends")
    }

    func testATypeStepTypesIntoTheComposerAndThenSends() async throws {
        let timeline = """
        [ { "in": "ada", "type": { "key": "ship", "text": "Ship it.", "interval": 0.02 } },
          { "agent": "ada", "react": { "message": "ship", "emoji": "👍" } } ]
        """
        let session = try session(try Scenario.load(from: try fixture(timeline: timeline)))
        let conversation = try XCTUnwrap(session.seeded.conversations["ada"])
        let store = try XCTUnwrap(session.store)
        var drafts: [String] = []
        session.sleep = { _ in drafts.append(store.draft(for: conversation.id)); await Task.yield() }
        store.startAgents()
        try await session.play()
        XCTAssertEqual(Array(drafts.prefix(3)), ["S", "Sh", "Shi"], "The draft grows a character at a time")
        XCTAssertEqual(drafts.last, "Ship it.", "The whole message is on screen before it is sent")
        let messages = try session.repository.loadMessages(conversationID: conversation.id)
        XCTAssertEqual(messages.last?.body, "Ship it.")
        XCTAssertEqual(messages.last?.delivery, .delivered)
        XCTAssertEqual(messages.last?.reactions?.map(\.emoji), ["👍"], "A later step can name the typed message")
        XCTAssertEqual(store.draft(for: conversation.id), "", "The composer is empty once the message is sent")
    }

    func testAutoRepliesAnswerOnceTheTimelineHasFinished() async throws {
        let session = try session(try Scenario.load(from: try fixture()))
        let conversation = try XCTUnwrap(session.seeded.conversations["ada"])
        session.store.startAgents()
        try await session.play()
        session.store.setDraft("Ship it when the tests pass.", for: conversation.id)
        session.store.sendDraft(to: conversation.id)
        await waitUntil("Ada answers") { (try? session.repository.loadMessages(conversationID: conversation.id).last?.body) == "On it." }
        let messages = try session.repository.loadMessages(conversationID: conversation.id)
        XCTAssertEqual(messages.dropLast().last?.delivery, .delivered)
        XCTAssertEqual(session.runtime.snapshot(for: try XCTUnwrap(session.seeded.agents["ada"]).id).phase, .ready)
    }

    /// A scenario shows a file being put in the composer and then sent, the way someone would do
    /// it. What is in the composer has to go with the message and leave the composer empty, or the
    /// attachment is both sent and still sitting there.
    func testTypingSendsWhatIsAlreadyInTheComposerAndLeavesItEmpty() async throws {
        let folder = try directory()
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("clip".utf8).write(to: folder.appendingPathComponent("assets/clip.mp4"))
        let timeline = """
            [ { "present": { "select": "ada", "draftAttachments": ["assets/clip.mp4"] } },
              { "in": "ada", "type": { "text": "Schedule this for tomorrow.", "interval": 0.001 } } ]
            """
        let scenario = try Scenario.load(
            from: try fixture(timeline: timeline, extra: "\"present\": { \"select\": \"ada\" },", in: folder))
        let session = try session(scenario)
        let conversation = try XCTUnwrap(session.seeded.conversations["ada"])
        session.store.startAgents()
        try await session.play()

        let sent = try XCTUnwrap(session.repository.loadMessages(conversationID: conversation.id).last)
        XCTAssertEqual(sent.body, "Schedule this for tomorrow.")
        XCTAssertEqual(sent.attachmentIDs?.count, 1, "The clip in the composer was not sent")
        XCTAssertTrue(
            session.store.pendingAttachments(for: conversation.id).isEmpty,
            "The clip is still sitting in the composer after it was sent")
        XCTAssertEqual(
            session.store.draft(for: conversation.id), "",
            "The typed message is still sitting in the composer after it was sent")
    }

    /// Nobody is meant to be at the keyboard during a capture run, but a stray key or click lands
    /// in the app and is recorded: a half-typed word in the composer, a menu open over the film.
    /// An automated run takes the keyboard and mouse away from whoever is passing by.
    @MainActor func testACaptureRunTakesTheKeyboardAndMouseAwayFromTheApp() throws {
        let session = try session(try Scenario.load(from: try fixture()))
        XCTAssertFalse(session.blocksInput, "An ordinary run is meant to be driven by hand")

        session.takesShots = true
        XCTAssertTrue(session.blocksInput)
        for type in [NSEvent.EventType.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .scrollWheel] {
            XCTAssertTrue(
                ScenarioSession.unwantedInput.contains(NSEvent.EventTypeMask(rawValue: 1 << UInt64(type.rawValue))),
                "\(type) still reaches the app while it is being filmed")
        }

        session.takesShots = false
        XCTAssertFalse(session.blocksInput, "The keyboard comes back when the run is not automated")
    }

    func testNextStepResumesATimelinePausedForAKey() async throws {
        let timeline = "[ { \"waitFor\": \"key\" }, { \"agent\": \"ada\", \"reply\": { \"text\": \"All 42 parser tests pass.\" } } ]"
        let session = try session(try Scenario.load(from: try fixture(timeline: timeline)))
        let conversation = try XCTUnwrap(session.seeded.conversations["ada"])
        session.store.startAgents()
        let playing = Task { try await session.play() }
        await waitUntil("the timeline pauses") { session.isWaitingForKey }
        XCTAssertEqual(try session.repository.loadMessages(conversationID: conversation.id).count, 2)

        session.nextStep()
        try await playing.value
        XCTAssertFalse(session.isWaitingForKey)
        XCTAssertEqual(try session.repository.loadMessages(conversationID: conversation.id).last?.body, "All 42 parser tests pass.")
        session.nextStep()
    }

    func testACaptureRunSendsTheDraftAndDoesNotStopForAKey() async throws {
        let timeline = "[ { \"waitFor\": \"key\" }, { \"waitFor\": \"userMessage\", \"agent\": \"ada\" }, { \"agent\": \"ada\", \"reply\": { \"text\": \"Done.\" } } ]"
        let present = "\"present\": { \"select\": \"ada\", \"draft\": \"Ship it when the tests pass.\" },"
        let session = try session(try Scenario.load(from: try fixture(timeline: timeline, extra: present)))
        let conversation = try XCTUnwrap(session.seeded.conversations["ada"])
        session.takesShots = true
        session.store.startAgents()
        try await session.play()
        XCTAssertEqual(try session.repository.loadMessages(conversationID: conversation.id).suffix(2).map(\.body), ["Ship it when the tests pass.", "Done."])
        XCTAssertEqual(session.store.draft(for: conversation.id), "")
    }

    func testScenarioFlagDigest() {
        XCTAssertEqual(LaunchChecks.digest("--scenario"), DevelopmentHook.scenario)
        XCTAssertEqual(LaunchChecks.digest("--scenario-shots"), DevelopmentHook.scenarioShots)
        XCTAssertEqual(LaunchChecks.digest("--scenario-picker"), DevelopmentHook.scenarioPicker)
        XCTAssertEqual(LaunchChecks.digest("--scenario-size"), DevelopmentHook.scenarioSize)
        XCTAssertEqual(LaunchChecks.digest("--scenario-benchmark"), DevelopmentHook.scenarioBenchmark)
        XCTAssertEqual(LaunchChecks.digest("--scenario-without"), DevelopmentHook.scenarioWithout)
        XCTAssertEqual(LaunchChecks.digest("--scenario-background"), DevelopmentHook.scenarioBackground)
    }

    /// `--scenario-background` lays a picture behind a recording without writing it into the scenario,
    /// even into one that has no film of its own.
    func testALaunchCanPutAPictureBehindTheFilm() throws {
        let picture = try directory().appendingPathComponent("behind.jpeg")
        try Data("picture".utf8).write(to: picture)
        var scenario = try Scenario.load(from: try fixture())
        XCTAssertNil(scenario.film)
        try scenario.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-background", picture.path]))
        XCTAssertEqual(scenario.film?.media, picture.path)
        XCTAssertNil(scenario.film?.intro, "Only the background was asked for")
        XCTAssertEqual(try scenario.media(picture.path).path, picture.path)
        XCTAssertThrowsError(try scenario.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-background", "/nowhere/behind.jpeg"])))

        var bare = try Scenario.load(from: try fixture())
        try bare.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-without", "intro"]))
        XCTAssertNil(bare.film, "Leaving out the titles of a scenario without a film makes none")
    }

    /// `--scenario-margin` widens the backdrop around the window, as a share of its shorter side, for stills that want
    /// more of it than a film.
    func testALaunchCanWidenTheMarginAroundTheWindow() throws {
        var scenario = try Scenario.load(from: try fixture())
        try scenario.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-margin", "0.2"]))
        XCTAssertEqual(scenario.film?.margin, 0.2)
        for wrong in ["wide", "0.9", "-0.1"] {
            var other = try Scenario.load(from: try fixture())
            XCTAssertThrowsError(try other.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-margin", wrong])), wrong)
        }
        // The stage is the window with that share of its shorter side all round, as the screen allows.
        let stage = ScenarioFilmStage.frame(around: NSRect(x: 0, y: 0, width: 1000, height: 600), inset: 0.2,
                                            visible: NSRect(x: 0, y: 0, width: 3000, height: 2000))
        XCTAssertEqual(stage.size, CGSize(width: 1240, height: 840))
    }

    /// `--scenario-without` records a film without its opening or closing card, or both, and keeps its backdrop.
    func testALaunchCanLeaveOutTheFilmsTitles() throws {
        let film = "\"film\": { \"background\": \"white\", \"intro\": { \"title\": \"A morning\" }, \"outro\": { \"tagline\": \"Bots.\" } },"
        for (value, intro, outro) in [("intro", false, true), ("outro", true, false), ("intro,outro", false, false)] {
            var scenario = try Scenario.load(from: try fixture(extra: film))
            try scenario.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-without", value]))
            XCTAssertEqual(scenario.film?.intro != nil, intro, value)
            XCTAssertEqual(scenario.film?.outro != nil, outro, value)
            XCTAssertEqual(scenario.film?.background, "white", value)
        }
        var kept = try Scenario.load(from: try fixture(extra: film))
        try kept.adjustFilm(LaunchChecks(arguments: ["Noodle"]))
        XCTAssertNotNil(kept.film?.intro)
        XCTAssertNotNil(kept.film?.outro)
        XCTAssertThrowsError(try kept.adjustFilm(LaunchChecks(arguments: ["Noodle", "--scenario-without", "credits"])))
    }

    func testALaunchSizeReplacesTheWindowSizeOnly() throws {
        let present = "\"present\": { \"window\": { \"size\": [1240, 860], \"origin\": [10, 20] }, \"select\": \"ada\" },"
        var scenario = try Scenario.load(from: try fixture(extra: present))
        try scenario.resize(LaunchChecks(arguments: ["Noodle", "--scenario-size", "1426x860"]))
        XCTAssertEqual(scenario.present?.window?.size, [1426, 860])
        XCTAssertEqual(scenario.present?.window?.origin, [10, 20])
        XCTAssertEqual(scenario.present?.select, "ada")

        try scenario.resize(LaunchChecks(arguments: ["Noodle"]))
        XCTAssertEqual(scenario.present?.window?.size, [1426, 860])

        var bare = try Scenario.load(from: try fixture())
        try bare.resize(LaunchChecks(arguments: ["Noodle", "--scenario-size", "1000x700"]))
        XCTAssertEqual(bare.present?.window?.size, [1000, 700])

        for value in ["1426", "1426x", "0x860", "wide", "1426x860x2"] {
            XCTAssertThrowsError(try bare.resize(LaunchChecks(arguments: ["Noodle", "--scenario-size", value])), value)
        }
    }

    func testLaunchRefusesOutsideScenariosBundle() {
        XCTAssertTrue(ScenarioSession.isIsolated(bundleIdentifier: "com.pdparchitect.noodle.scenarios"))
        for identifier in ["com.pdparchitect.noodle", "com.pdparchitect.noodle.local", "com.pdparchitect.noodle.scenarios.share", nil] {
            XCTAssertFalse(ScenarioSession.isIsolated(bundleIdentifier: identifier), identifier ?? "nil")
        }
        // The test runner is not that bundle either: without the argument the app simply opens as usual.
        XCTAssertNil(ScenarioSession.launch(LaunchChecks(arguments: ["Noodle"])))
        XCTAssertNil(ScenarioSession.active)
    }

    func testTheChoiceMadeInTheAppIsKeptUntilItIsReplaced() throws {
        let pointer = try directory().appendingPathComponent("state/scenario-selection.txt")
        let none = LaunchChecks(arguments: ["Noodle"])
        XCTAssertNil(ScenarioSession.selection(none, pointer: pointer))

        try ScenarioLauncher.select("group-review", pointer: pointer)
        XCTAssertEqual(ScenarioSession.selection(none, pointer: pointer), "group-review")
        XCTAssertEqual(ScenarioSession.selection(none, pointer: pointer), "group-review", "Reading the choice keeps it, so Reload returns to it")
        try ScenarioLauncher.select("direct-chat", pointer: pointer)
        XCTAssertEqual(ScenarioSession.selection(none, pointer: pointer), "direct-chat")

        try ScenarioLauncher.select(nil, pointer: pointer)
        XCTAssertNil(ScenarioSession.selection(none, pointer: pointer))
        try Data(" \n".utf8).write(to: pointer)
        XCTAssertNil(ScenarioSession.selection(none, pointer: pointer))
    }

    func testTheLaunchArgumentBeatsTheChoiceMadeInTheApp() throws {
        let pointer = try directory().appendingPathComponent("scenario-selection.txt")
        try ScenarioLauncher.select("group-review", pointer: pointer)
        let checks = LaunchChecks(arguments: ["Noodle", "--scenario", "/tmp/Scenarios/direct-chat", "-AppleLocale", "en_US"])
        XCTAssertEqual(ScenarioSession.selection(checks, pointer: pointer), "/tmp/Scenarios/direct-chat")
        XCTAssertEqual(ScenarioSession.selection(LaunchChecks(arguments: ["Noodle", "--scenario"]), pointer: pointer), "group-review")
        XCTAssertNil(ScenarioSession.selection(LaunchChecks(arguments: ["Noodle", "--scenario-picker"]), pointer: pointer), "The script opens the picker whatever was shown last")
        XCTAssertEqual(ScenarioSession.selection(LaunchChecks(arguments: ["Noodle"]), pointer: pointer), "group-review", "Asking for the picker does not forget the choice")

        let root = URL(fileURLWithPath: "/tmp/Scenarios", isDirectory: true)
        XCTAssertEqual(ScenarioLauncher.folder(for: "direct-chat", root: root)?.path, "/tmp/Scenarios/direct-chat")
        XCTAssertEqual(ScenarioLauncher.folder(for: "/elsewhere/demo", root: root)?.path, "/elsewhere/demo")
        XCTAssertNil(ScenarioLauncher.folder(for: "direct-chat", root: nil))
    }

    /// Launch Services will not open a second instance of a sandboxed app, so the bundle reopens once this one is gone.
    func testTheBundleReopensOnlyAfterTheAppHasQuit() throws {
        let reopened = try directory().appendingPathComponent("reopened")
        let reopener = try ScenarioLauncher.reopener(of: reopened, with: "/usr/bin/touch")
        try reopener.process.run()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.path), "The app is still running")

        try reopener.whileRunning.close()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: reopened.path) { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: reopened.path))
    }

    func testListingsKeepAScenarioThatDoesNotLoadAndSayWhy() throws {
        let root = try directory()
        _ = try fixture(in: root.appendingPathComponent("good"))
        _ = try fixture(extra: "\"clok\": \"10:00\",", in: root.appendingPathComponent("broken"))
        try Data("{".utf8).write(to: try fixture(in: root.appendingPathComponent("unreadable")).appendingPathComponent("scenario.json"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("notes"), withIntermediateDirectories: true)

        let listings = ScenarioSession.listings(in: root)
        XCTAssertEqual(listings.map(\.name), ["broken", "good", "unreadable"])
        XCTAssertEqual(listings.map(\.title), ["Fixture", "Fixture", "unreadable"])
        XCTAssertNil(listings[1].error)
        XCTAssertTrue(try XCTUnwrap(listings[0].error).contains("clok"))
        XCTAssertNotNil(listings[2].error)
        XCTAssertTrue(ScenarioSession.listings(in: nil).isEmpty)

        let shipped = ScenarioSession.listings(in: Self.scenariosRoot)
        let folders = try FileManager.default.contentsOfDirectory(atPath: Self.scenariosRoot.path)
            .filter { FileManager.default.fileExists(atPath: Self.scenariosRoot.appendingPathComponent("\($0)/scenario.json").path) }
        XCTAssertEqual(shipped.map(\.name), folders.sorted())
        for listing in shipped where !listing.needsFetch {
            XCTAssertNil(listing.error, listing.name)
        }
    }
}
#endif
