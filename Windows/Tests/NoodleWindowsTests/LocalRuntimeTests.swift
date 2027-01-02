// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import HubLink
import NoodleCore
import NoodleRuntime
import NoodleToolConnections
import Testing
@testable import NoodleWindowsApp

@MainActor
struct LocalRuntimeTests {
    /// A 2 by 2 JPEG.
    private static let jpeg = [
        "/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQA",
        "AAABAAAAAqADAAQAAAABAAAAAgAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmA",
        "CZjs+EJ+/8AAEQgAAgACAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQE",
        "AAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldY",
        "WVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk",
        "5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMR",
        "BAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdo",
        "aWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz",
        "9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMFBgUFBQUGCAYGBgYGCAoICAgICAgKCgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8P",
        "D//bAEMBAgICBAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEP/dAAQA",
        "Af/aAAwDAQACEQMRAD8A/Iv/AISDX/8AoJXP/f5/8aP+Eg1//oJXP/f5/wDGseiv6oP7UP/Z",
    ].joined()

    /// A runtime in a folder of its own, with a stand-in Messenger, which each bot's workspace gets a copy of.
    private func runtime(in folder: URL) throws -> LocalRuntime {
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        return try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                credentialKey: { Data(repeating: 7, count: 32) })
    }

    /// A suspended bot on this PC is held, as Noodle holds one on a Mac: it takes no new turn, and what it failed on
    /// before, such as a harness sign-in, no longer shows. Its pause is the suspension, offering Unsuspend, not Sign in….
    /// The runtime is never started and Ben has no harness, so nothing here starts one.
    @Test func aSuspendedBotIsHeldAndOffersUnsuspend() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let created = try runtime.repository.createAgent(named: "Ben")
        let ben = try #require(runtime.bots.first { $0.id == created.agent.id })

        try await runtime.setSuspended(until: .distantFuture, ben)

        #expect(runtime.coordinator.heldAgents[ben.id] != nil)
        let pause = try #require(runtime.pause(of: created.conversation.id))
        #expect(!pause.needsSignIn)
        #expect(!pause.isProblem)
        #expect(pause.unsuspend == ben.id)

        try await runtime.setSuspended(until: nil, ben)

        #expect(runtime.coordinator.heldAgents[ben.id] == nil)
        #expect(runtime.pause(of: created.conversation.id) == nil)
    }

    /// Set Away… on this PC tells its bots, as Noodle on a Mac does without a Hub: each gets the notice with the note, and
    /// I'm Back tells them the person is back.
    @Test func setAwayTellsThisPCsBots() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        #expect(runtime.ownerAway == nil)

        try runtime.setOwnerAway(LinkOwnerAway(until: Date().addingTimeInterval(3600), note: "At the dentist"))

        #expect(runtime.ownerAway?.note == "At the dentist")
        let bodies = { try runtime.repository.loadMessages(conversationID: ada.conversation.id).map(\.body) }
        #expect(try bodies().contains { $0.contains("away until") && $0.contains("At the dentist") })

        try runtime.setOwnerAway(nil)

        #expect(runtime.ownerAway == nil)
        #expect(try bodies().last == "Your person is back.")
    }

    /// A message on this PC offers the Mac's twelve reactions, and Change Reaction swaps the person's for another, as
    /// on the Mac: the new one is added, then the old one taken back.
    @Test func reactionsOnThisPCOfferTheMacsTwelveAndChange() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        let message = ChatMessage(conversationID: ada.conversation.id, author: .agent(ada.agent.id), body: "Done", delivery: .delivered)
        try runtime.repository.append(message)
        let source = StoreSource(folder: folder, runtime: runtime)
        #expect(source.reactions == ["❤️", "👍", "👎", "😂", "🎉", "❓", "👀", "⏳", "✅", "🙏", "🔥", "💡"])
        let id = ada.conversation.id.uuidString

        try await source.setReaction("❤️", present: true, on: message.id, in: id)
        try await source.setReaction("👍", present: true, on: message.id, in: id)
        try await source.setReaction("❤️", present: false, on: message.id, in: id)

        let groups = try runtime.repository.loadMessages(conversationID: ada.conversation.id).first { $0.id == message.id }?.reactionGroups
        #expect(groups?.map(\.emoji) == ["👍"])
        #expect(groups?.first?.isMine == true)
    }

    @Test func sameReactionOnTwoQuestionsAndWholeMessageIsIndependent() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        let message = ChatMessage(conversationID: ada.conversation.id, author: .agent(ada.agent.id),
                                  body: "Keep it?\n\nSend it?", delivery: .delivered)
        try runtime.repository.append(message)
        let source = StoreSource(folder: folder, runtime: runtime)
        let id = ada.conversation.id.uuidString
        let parts = MessageSegment.reactionParts(in: message.body, layout: MessageBody.layout)
        try #require(parts.count == 2)
        try await source.setReaction("👍", present: true, on: message.id, in: id)
        for part in parts { try await source.setReaction("👍", present: true, on: message.id, in: id, part: part) }
        try await source.setReaction("👍", present: false, on: message.id, in: id, part: parts[0])
        let saved = try #require(try runtime.repository.loadMessages(conversationID: ada.conversation.id).first { $0.id == message.id })
        #expect(saved.reactionGroups.map(\.part) == [nil, parts[1]])
        #expect(saved.reactionChanges?.last?.part == parts[0])
        let reloaded = StoreSource(folder: folder, runtime: runtime)
        let shown = try #require(reloaded.chat(id)?.messages.first { $0.id == message.id })
        #expect(shown.reactions.map(\.part) == [nil, parts[1]])
        #expect(shown.reactions.allSatisfy { $0.count == 1 && $0.isMine })
    }

    @Test func cancelledCardSignInRemovesOnlyItsOwnDraftAndCanRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let repo = runtime.repository
        let ada = try repo.createAgent(named: "Ada").agent.id
        let request = try repo.requestTool(agentID: ada, name: "Airtable", reason: "Review")
        let card = LinkToolRequest(request)
        let endpoint = try #require(URL(string: "https://mcp.example.com/mcp"))
        let existing = try await runtime.saveConnection(LinkConnectionDraft(name: "Airtable", endpoint: endpoint))
        let preset = LinkToolPreset(id: request.catalogueID, name: "Airtable", summary: "", instructions: "", endpoint: endpoint)
        for _ in 0..<2 {
            let draft = ToolRequestCard.newAccount(preset, existing: runtime.connections.map { $0.draft.name })
            #expect(draft.name == "Airtable 2")
            try await ToolRequestCard.connect(card, draft: draft, host: runtime) { account in
                #expect(account.id == draft.id)
                return false
            }
            #expect(runtime.connections.map(\.id) == [existing.id])
            #expect(try repo.toolRequests(agentID: ada).first?.state == .waiting)
            #expect(try repo.listWakes(agentID: ada).due.isEmpty)
        }
    }

    @Test func settingsAndChatAnswerOnlyTheRequestingBot() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let repo = runtime.repository
        #expect(repo.handlesToolRequests)
        let ada = try repo.createAgent(named: "Ada").agent.id
        let ben = try repo.createAgent(named: "Ben").agent.id
        let bot = try #require(runtime.bots.first { $0.id == ada })
        let request = try repo.requestTool(agentID: ada, name: "Airtable", reason: "Read the table")
        let other = try repo.requestTool(agentID: ben, name: "Airtable", reason: "Review the table")
        let card = LinkToolRequest(request)
        #expect(ShownToolRequest(card, bots: runtime.bots).pending)
        let options = try await runtime.options(for: card)
        #expect(options.choices.isEmpty)
        let tool = try #require(ToolCatalog.entries.first { $0.name == "Airtable" })
        var work = try tool.makeConnection(name: "Work")
        try runtime.toolConnections.add(work, for: runtime.owner)
        work.open = true
        try runtime.toolConnections.store.signedIn(work, icon: nil)
        let choices = try await runtime.options(for: card)
        #expect(choices.choices.map(\.id) == [work.id])
        try await runtime.setAssigned(true, .connection, work.id, for: bot)
        // The runtime writes wake notes off the main actor. Listing them consumes them.
        func notes(for id: UUID) async throws -> [String] {
            for _ in 0..<250 {
                if try repo.readWakeSchedule(agentID: id).hasUnread { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try repo.listWakes(agentID: id).due.map(\.note)
        }
        let grantNotes = try await notes(for: ada)
        let messages = try repo.loadMessages(conversationID: request.conversationID)
        let result = try #require(messages.first { $0.id == request.id }?.toolRequest)
        #expect(result.state == .connected)
        let connected = try await runtime.options(for: LinkToolRequest(result))
        #expect(connected.connectionName == "Work")
        #expect(grantNotes == [result.outcomeNote])
        #expect(try repo.toolRequests(agentID: ben).first?.state == .waiting)
        #expect(try repo.listWakes(agentID: ben).due.isEmpty)
        try await runtime.answer(LinkToolRequest(other), connection: nil)
        let declined = try #require(repo.toolRequests(agentID: ben).first)
        #expect(declined.state == .declined)
        let declineNotes = try await notes(for: ben)
        #expect(declineNotes == [declined.outcomeNote])
    }

    /// Settings › Tools signs a tool of this PC out as the Mac's does: offered only while it is signed in, it forgets the
    /// sign-in and keeps the tool, saying when the service offers no way to revoke a key. Bots… chooses the bots that use
    /// it, through the same assignment a bot's Tools tab makes.
    @Test func aToolOfThisPCSignsOutAndChoosesItsBots() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        let saved = try await runtime.saveConnection(LinkConnectionDraft(name: "Linear", endpoint: URL(string: "https://mcp.example.com/mcp")!))
        #expect(!runtime.offersSignOut(saved))
        let record = try #require(runtime.toolConnections.connections(for: runtime.owner).first { $0.id == saved.id })
        try runtime.toolConnections.store.signedIn(record, icon: nil)
        let signedIn = try #require(runtime.connections.first { $0.id == saved.id })
        #expect(signedIn.signedIn)
        #expect(runtime.offersSignOut(signedIn))

        let said = await runtime.signOut(signedIn)

        #expect(said?.hasPrefix("Linear is signed out of Noodle, but the service offers no way to revoke its key") == true)
        #expect(runtime.connections.first { $0.id == saved.id }?.signedIn == false)
        let bot = try #require(runtime.bots.first { $0.id == ada.agent.id })
        try await runtime.setAssigned(true, .connection, saved.id, for: bot)
        #expect(runtime.connections.first { $0.id == saved.id }?.botIDs == [ada.agent.id])
    }

    /// A bot here that needs a sign-in tells the person, even with the window in front, at its own conversation, as the
    /// Mac's notification does. Nothing is started: the runtime is told as its harness would tell it.
    @Test func aSignInThatIsNeededIsToldAtTheBotsConversation() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        var told: [(String, String, UUID?, Bool)] = []
        runtime.onAlert = { told.append(($0, $1, $2, $3)) }

        runtime.coordinator.onSignInRequired?(ada.agent.id)

        #expect(told.count == 1)
        #expect(told.first?.0 == "Ada")
        #expect(told.first?.1 == "The harness needs you to sign in again.")
        #expect(told.first?.2 == ada.conversation.id)
        #expect(told.first?.3 == true)
    }

    /// A call this PC's bot holds shows in the sidebar as on a Mac, the tool and what it is given, then the bot and
    /// provider, and is decided through the desk, which a phone's decision also goes through. The runtime is never
    /// started, so declining claims the call without running any tool.
    @Test func aHeldCallOfThisPCsBotIsListedAndDecidedThroughTheDesk() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        #expect(runtime.hub.approvalGrants === runtime.approvals.grants)
        #expect(runtime.hub.approvalGranting != nil)
        let ben = try runtime.repository.createAgent(named: "Ben")
        func hold(_ user: String) throws -> AgentApproval {
            try runtime.repository.addApproval(AgentApprovalRequest(
                agentID: ben.agent.id, conversationID: nil, provider: "workspace", providerTitle: "Workspace", tool: "suspend",
                input: #"{"user":"\#(user)"}"#, reason: "Signed in from a **known-bad** IP"))
        }
        let first = try hold("m.okafor@kestrel.example"), second = try hold("j.doe@kestrel.example")

        let source = StoreSource(folder: folder, runtime: runtime)
        let section = try #require(source.sections.first)
        #expect(section.title == "Approvals")
        #expect(section.rows.map(\.id) == [first, second].map { HubSource.approvalID($0.id) })
        #expect(section.rows.first?.work == CustomSpace.Member(hub: nil, id: ben.conversation.id))
        #expect(section.rows.first?.title == "suspend m.okafor@kestrel.example")
        #expect(section.rows.first?.detail == "Ben · Workspace")
        #expect(section.rows.first?.tip == "Signed in from a known-bad IP")
        let held = try #require(source.held(HubSource.approvalID(first.id)))
        #expect(held.group.approvals.count == 2)
        #expect(source.allHeld.count == 2)
        #expect(source.conversation(of: held.approval, agentID: ben.agent.id) == ben.conversation.id.uuidString)

        try await runtime.approvals.settle(first.id, of: ben.agent.id, approve: false)
        #expect(try runtime.repository.currentApprovals(agentID: ben.agent.id).first { $0.id == first.id }?.state == .declined)
        #expect(runtime.approvals.pending([ben.agent]).map(\.approval.id) == [second.id])
        // The phone's decision goes through the same desk.
        _ = try await runtime.hub.decideElsewhere?(second.id, ben.agent.id, false)
        #expect(runtime.approvals.pending([ben.agent]).isEmpty)
        #expect(StoreSource(folder: folder, runtime: runtime).sections.first?.title != "Approvals")
    }

    /// One failed read of the workspace, as while Decline All replaces files one after another, keeps what the sidebar
    /// showed rather than emptying it for the welcome page, and the store is read again shortly after on its own.
    @Test func aFailedReadKeepsTheLastGoodStoreAndReadsAgainSoon() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: folder) }
        let repository = WorkspaceRepository(rootURL: folder)
        try repository.prepare()
        _ = try repository.createAgent(named: "Ada")
        let source = StoreSource(folder: folder)
        func names() -> Set<String> { Set(source.sections.flatMap(\.rows).map(\.title)) }
        #expect(names() == ["Ada"])
        var reads = 0
        source.changed = { reads += 1 }
        func waitForRead(_ count: Int) async throws {
            for _ in 0..<250 where reads < count { try await Task.sleep(for: .milliseconds(20)) }
        }
        // A file the read needs, unreadable for a moment.
        let state = folder.appendingPathComponent("conversation-state.json")
        try Data("not json".utf8).write(to: state)
        source.refresh()
        try await waitForRead(1)
        #expect(reads == 1)
        #expect(names() == ["Ada"], "the sidebar keeps what it showed")
        _ = try repository.createAgent(named: "Ben")
        try manager.removeItem(at: state)
        try await waitForRead(2)
        #expect(names() == ["Ada", "Ben"], "read again without another change")
    }

    /// The ⋯ menu offers what the Mac's does: the bot's calls to the tool, approving it for a while, then every call,
    /// and only what applies; a running grant offers Stop Auto-Approving with the minutes left.
    @Test func theSeveralCallsMenuOffersWhatTheMacsDoes() async throws {
        let desk = AgentApprovalDesk()
        let ben = AgentRecord(displayName: "Ben"), ada = AgentRecord(displayName: "Ada")
        desk.agent = { [ben, ada] id in [ben, ada].first { $0.id == id } }
        func held(_ tool: String) -> AgentApproval {
            AgentApproval(conversationID: nil, provider: "workspace", providerTitle: "Workspace", tool: tool, input: "{}", reason: "r",
                          createdAt: Date())
        }
        func titles(_ group: AgentApprovalGroup, all: [(agent: AgentRecord, approval: AgentApproval)]) -> [[String]] {
            WorkViews.severalChoices(desk: desk, group: group, all: all, now: Date()).map { $0.map(\.title) }
        }
        let lengths = ["Approve for 15 Minutes", "Approve for 1 Hour", "Approve for 4 Hours", "Approve for Rest of Today"]
        desk.reload([ben.id: [held("suspend")]])
        let one = try #require(desk.groups([ben]).first)
        #expect(titles(one, all: desk.pending([ben])) == [lengths])

        desk.reload([ben.id: [held("suspend"), held("suspend")], ada.id: [held("delete")]])
        let two = try #require(desk.groups([ben, ada]).first { $0.agent.id == ben.id })
        #expect(titles(two, all: desk.pending([ben, ada])) == [["Approve All 2 from Ben · suspend"], lengths, ["Approve All 3"],
                                                              ["Decline All 2 from Ben · suspend"], ["Decline All 3"]])

        // Approving for a while decides those waiting through `decide`, which here leaves them as they are.
        _ = await desk.allow(one, for: .quarterHour)
        #expect(titles(one, all: [(ben, one.approvals[0])]) == [["Stop Auto-Approving Ben · suspend (15 min left)"]])
        desk.canGrant = { _ in false }
        #expect(titles(one, all: [(ben, one.approvals[0])]).isEmpty)
    }

    /// Each sync leaves a bot's copy of Messenger as it is while the app's program is unchanged, and copies it again once
    /// the program changes. Copying it into every bot at each launch took most of a launch.
    @Test func syncCopiesMessengerOnlyWhenItChanged() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada").agent
        let copy = runtime.repository.storage(for: ada.id).workspace
            .appendingPathComponent(".agents/skills/messenger/\(MessengerCLI.executableName)").path
        try runtime.repository.synchronizeAgentWorkspace(ada)
        let first = try manager.attributesOfItem(atPath: copy)[.modificationDate] as? Date
        // A copy made now would be dated well after the first.
        Thread.sleep(forTimeInterval: 0.1)

        try runtime.repository.synchronizeAgentWorkspace(ada)
        #expect(try manager.attributesOfItem(atPath: copy)[.modificationDate] as? Date == first)

        try Data("MZ 2".utf8).write(to: folder.appendingPathComponent("NoodleWindowsMessenger.exe"))
        try runtime.repository.synchronizeAgentWorkspace(ada)
        #expect(manager.contents(atPath: copy) == Data("MZ 2".utf8))
    }

    /// A bot nobody chose an icon for, still on the default symbol, gets one of Noodle's faces; one whose symbol was
    /// chosen keeps it. Nothing here starts a harness: the runtime is never started.
    @Test func olderBotsOnTheDefaultSymbolGetAFace() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let plain = try runtime.repository.createAgent(named: "Ada").agent
        let chosen = try runtime.repository.createAgent(named: "Bram", avatarSymbolName: "bolt.fill").agent

        await runtime.hub.giveFaces()?.value

        let agents = try runtime.repository.loadAgents()
        #expect(agents.first { $0.id == plain.id }?.avatarImageData != nil)
        #expect(agents.first { $0.id == chosen.id }?.avatarImageData == nil)
    }

    @Test func voiceRecordingGoesOnlyToTheIntendedLocalBot() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada").conversation
        let bob = try runtime.repository.createAgent(named: "Bob").conversation
        let recording = try VoiceRecordingTests.sample()
        let source = StoreSource(folder: folder, runtime: runtime)
        let file = folder.appendingPathComponent("note.txt")
        try Data("Note".utf8).write(to: file)
        try await source.send("", files: [file], recording: recording.upload(), to: ada.id.uuidString, interrupt: false)
        let sent = try #require(runtime.repository.loadMessages(conversationID: ada.id).last)
        #expect(sent.body == VoiceMessage.messageBody)
        #expect(sent.attachmentIDs?.count == 2)
        let files = try runtime.repository.loadAttachments(conversationID: ada.id)
        let voice = try #require(files.first { $0.voice != nil })
        #expect(voice.voice?.waveform == recording.voice.waveform)
        #expect(voice.voice?.duration == recording.voice.duration)
        #expect(try Data(contentsOf: runtime.repository.attachmentFileURL(voice)) == recording.wave)
        #expect(try runtime.repository.loadAttachments(conversationID: bob.id).isEmpty)
    }

    /// Files sent without words say how many went, as the Mac's do, and words still go as they were typed.
    /// Nothing here can start a harness, even on a PC signed in to Claude Code or Codex: Ada has no harness, and the
    /// runtime is never started, so its Hub wakes no bot for a message, as `HubBots.send` only does once running.
    @Test func filesWithoutWordsAreSentAsTheMacSendsThem() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let conversation = try runtime.repository.createAgent(named: "Ada").conversation
        let files = try ["floor-plan-v2.pdf", "floor-plan-v3.pdf"].map { name in
            let file = folder.appendingPathComponent(name)
            try Data("%PDF-1.4\n".utf8).write(to: file)
            return file
        }

        try runtime.send("  ", files: files, to: conversation.id, interrupt: false)
        try runtime.send("", files: [files[0]], to: conversation.id, interrupt: false)
        try runtime.send("Floor plans", files: files, to: conversation.id, interrupt: false)

        let sent = try runtime.repository.loadMessages(conversationID: conversation.id).filter { $0.author == .user }
        #expect(sent.map(\.body) == ["Sent 2 attachments", "Sent 1 attachment", "Floor plans"])
        #expect(sent.map { $0.attachmentIDs?.count ?? 0 } == [2, 1, 2])
    }

    /// The runtime reports a change for every conversation when it first looks after launch. The window is not made to
    /// wait while the store is read again for each: the events return at once, and the store is read off the main thread,
    /// once for them all, before the window is told.
    @Test func aBurstOfChangesIsReadOnceWithoutHoldingTheWindow() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let conversations = try ["Ada", "Ben", "Cy"].map { try runtime.repository.createAgent(named: $0).conversation.id }
        let source = StoreSource(folder: folder, runtime: runtime)
        var changes = 0
        source.changed = { changes += 1 }
        for id in conversations {
            try runtime.repository.append(ChatMessage(conversationID: id, author: .user, body: "Hello", delivery: .delivered))
        }

        runtime.hub.checkForChanges()

        #expect(changes == 0)
        for _ in 0..<500 where changes == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes == 1)
        #expect(conversations.allSatisfy { source.chat($0.uuidString)?.messages.map(\.body) == ["Hello"] })
    }

    @Test func personalHubWithoutClockRejectsSchedulesButAllowsOrdinaryGroupEdits() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        runtime.hub.schedulesPersonalGroups = false
        var draft = LinkGroupDraft(name: "Temporary", botIDs: [ada.agent.id], archiveSchedule: .oneDay)
        await #expect(throws: LinkError.self) { try await runtime.createGroup(draft) }
        #expect(runtime.groups.isEmpty)
        draft.archiveSchedule = nil
        let group = try await runtime.createGroup(draft)
        draft.name = "Renamed"
        draft.archiveSchedule = .oneWeek
        await #expect(throws: LinkError.self) { try await runtime.updateGroup(group, to: draft) }
        #expect(runtime.groups.first?.draft.name == "Temporary")
        draft.archiveSchedule = nil
        try await runtime.updateGroup(group, to: draft)
        #expect(runtime.groups.first?.draft.name == "Renamed")
        #expect(runtime.groups.first?.archiveAt == nil)
        draft.name = "Kept"
        draft.archiveSchedule = .never
        try await runtime.updateGroup(group, to: draft)
        #expect(runtime.groups.first?.draft.name == "Kept")
    }

    @Test func archiveChoicesPreserveSavedSecondsAndRejectInvalidDates() throws {
        let format = GroupEditor.archiveFormat()
        format.timeZone = TimeZone(secondsFromGMT: 0)
        let date = try #require(format.date(from: "2098-01-01 13:30"))
        let saved = date.addingTimeInterval(25)
        func schedule(_ index: Int32, _ text: String = "") throws -> LinkGroupArchiveSchedule? {
            try GroupEditor.schedule(index, text: text, original: saved, format: format)
        }
        #expect(try schedule(0) == LinkGroupArchiveSchedule.never)
        #expect(try schedule(1) == .oneDay)
        #expect(try schedule(2) == .oneWeek)
        #expect(try schedule(3, "2098-01-01 13:30") == nil)
        #expect(try schedule(3, "2098-01-01 13:31") == .at(date.addingTimeInterval(60)))
        #expect(throws: LinkError.self) { try schedule(3, "2098-02-30 12:00") }
        #expect(throws: LinkError.self) { try schedule(3, "2001-02-01 12:00") }
    }

    @Test func personalGroupArchivesOnStartupAndOldReminderCannotExtendIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let ada = try runtime.repository.createAgent(named: "Ada")
        let draft = LinkGroupDraft(name: "Temporary", botIDs: [ada.agent.id], leadID: ada.agent.id,
                                   archiveSchedule: .at(Date().addingTimeInterval(1200)))
        let made = try await runtime.createGroup(draft)
        let warning = try #require(made.archiveWarningID)
        let extended = try made.extending(warning: warning, schedule: .oneWeek)
        #expect(extended.botIDs == draft.botIDs && extended.leadID == draft.leadID)
        try await runtime.updateGroup(made, to: extended)
        let fresh = try #require(runtime.groups.first { $0.id == made.id })
        #expect(fresh.archiveWarningID == nil)
        #expect(throws: LinkError.self) { try fresh.extending(warning: warning, schedule: .never) }
        let past = Date().addingTimeInterval(-600)
        _ = try runtime.repository.setGroupArchiveSchedule(.at(past), conversationID: made.id, now: past.addingTimeInterval(-100))
        runtime.hub.watch()
        defer { runtime.hub.stopWatching() }
        let saved = try runtime.repository.loadConversations()
        let archived = try #require(saved.first { $0.id == made.id })
        #expect(archived.archivedAt != nil)
        #expect(archived.archiveAt == nil)
    }

    /// New Group waits for a bot, as on the Mac: it is offered once this PC or a joined Hub has one.
    @Test func newGroupIsOfferedOnceThereIsABot() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        #expect(!GroupEditor.canStart(in: [CreationPlace(name: "This PC", chats: runtime)]))
        _ = try runtime.repository.createAgent(named: "Ada")
        #expect(GroupEditor.canStart(in: [CreationPlace(name: "This PC", chats: runtime)]))
    }

    /// With no harness, New Bot says why Create waits, and says it under the form, not inside a tab: the General tab is
    /// the one open when New Bot opens, and the Harness tab is hidden.
    @Test func newBotSaysWhyCreateWaitsWhicheverTabIsOpen() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        #expect(runtime.creationHint(for: "") == "Install a harness in Settings to create a bot on this PC.")

        /// The names of each named element's named ancestors, nearest first.
        final class Ancestry: NSObject, XMLParserDelegate {
            var open: [String?] = []
            var ancestors: [String: [String]] = [:]
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                        attributes: [String: String]) {
                let own = attributes["x:Name"]
                if let own { ancestors[own] = open.reversed().compactMap { $0 } }
                open.append(own)
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                open.removeLast()
            }
        }
        let ancestry = Ancestry()
        let parser = XMLParser(data: Data(BotEditor.layout(title: "New Bot", save: "Create").utf8))
        parser.delegate = ancestry
        #expect(parser.parse())
        let hint = try #require(ancestry.ancestors["SignInHint"])
        #expect(!hint.contains("General") && !hint.contains("HarnessTab"))
        #expect(hint == ancestry.ancestors["Problem"])
    }

    /// Each element of some markup, in order, with its attributes.
    private func elements(_ markup: String) -> [(name: String, attributes: [String: String])] {
        final class Elements: NSObject, XMLParserDelegate {
            var all: [(name: String, attributes: [String: String])] = []
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                        attributes: [String: String]) {
                all.append((name, attributes))
            }
        }
        let found = Elements()
        let parser = XMLParser(data: Data(markup.utf8))
        parser.delegate = found
        #expect(parser.parse())
        return found.all
    }

    /// Tab enters each of the icon picker's grids, its symbols and its colours, once, and the arrow keys move between
    /// its buttons, as in a Fluent grid.
    @Test func theIconPickersGridsTakeTabOnceAndTheArrowKeysWithin() throws {
        let grid = try #require(elements(BotEditor.iconGrid).first)
        #expect(grid.attributes["XYFocusKeyboardNavigation"] == "Enabled")
        #expect(grid.attributes["TabFocusNavigation"] == "Once")
    }

    /// Over a background, the message box sits on the same acrylic card as the messages, so its placeholder stays
    /// readable without the focus; with none it is the plain box. The card is behind the box, in its cell.
    @Test func theMessageBoxSitsOnACardOverABackground() throws {
        let all = elements(ConversationPane.layout)
        let card = try #require(all.firstIndex { $0.attributes["x:Name"] == "ComposerCard" })
        let box = try #require(all.firstIndex { $0.attributes["x:Name"] == "Composer" })
        #expect(card < box)
        for key in ["Grid.Row", "Grid.Column"] { #expect(all[card].attributes[key] == all[box].attributes[key]) }
        #expect(all[card].attributes["Visibility"] == "Collapsed")
        #expect(all[card].attributes["Background"] == "{ThemeResource AcrylicInAppFillColorDefaultBrush}")
    }

    /// A picture chosen for a conversation on this PC becomes its background through the workspace store, as a Mac keeps
    /// one, and devices and the pane see it; a gradient chosen next replaces it and removes the picture. The picture is a
    /// JPEG, as BackgroundPicture makes every picture before it is kept.
    @Test func aPictureBecomesALocalConversationsBackground() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let conversation = try runtime.repository.createAgent(named: "Ada").conversation.id
        let ada = try #require(runtime.bots.first { $0.conversationID == conversation })
        let jpeg = try #require(Data(base64Encoded: Self.jpeg))
        let chosen = folder.appendingPathComponent("wallpaper.jpg")
        try jpeg.write(to: chosen)

        try await runtime.apply(.picture(chosen), to: .bot(ada))

        let kept = try #require(runtime.backgroundPicture(of: conversation))
        #expect(try Data(contentsOf: kept) == jpeg)
        #expect(runtime.bots.first { $0.id == ada.id }?.background?.media != nil)
        #expect(StoreSource(folder: folder, runtime: runtime).chat(conversation.uuidString)?.background == ShownBackground(picture: kept))
        let edited = try #require(runtime.bots.first { $0.id == ada.id })
        #expect(BackgroundChoice(.bot(edited), on: runtime) == .kept(kept))

        try await runtime.apply(.preset(.ocean), to: .bot(edited))

        #expect(runtime.hub.background(of: conversation) == LinkBackground(preset: "ocean"))
        #expect(!manager.fileExists(atPath: kept.path))
        #expect(StoreSource(folder: folder, runtime: runtime).chat(conversation.uuidString)?.background == ShownBackground(preset: .ocean))
    }

    /// The line under each name in the sidebar is the one the "…" menu's Line chooses, decided as the Mac decides it: the
    /// latest message, the bot's description, or its status, else the start of its latest reply. The choice is kept
    /// where the Mac keeps it, and is the latest message until one is made.
    @Test func sidebarRowsShowTheLineTheMacWould() throws {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "sidebarRowDetail")
        defer { defaults.removeObject(forKey: "sidebarRowDetail") }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let repository = runtime.repository
        let created = try repository.createAgent(named: "Ada")
        let ada = try repository.updateAgent(created.agent, displayName: "Ada", harnessIdentifier: created.agent.harnessIdentifier,
                                             modelIdentifier: nil, reasoningEffort: nil,
                                             publicDescription: "Writes the release notes")
        let conversation = created.conversation.id
        try repository.append(ChatMessage(conversationID: conversation, author: .agent(ada.id), body: "**Drafted** the notes",
                                          delivery: .delivered))
        try repository.append(ChatMessage(conversationID: conversation, author: .user, body: "Thanks", delivery: .delivered))
        func line() -> String? {
            StoreSource(folder: folder, runtime: runtime).sections.flatMap(\.rows).first { $0.id == conversation.uuidString }?.detail
        }

        #expect(ConversationRowDetail.shown == .latestMessage)
        #expect(line() == "Thanks")
        ConversationRowDetail.shown = .description
        #expect(defaults.string(forKey: "sidebarRowDetail") == "description")
        #expect(line() == "Writes the release notes")
        ConversationRowDetail.shown = .status
        #expect(line() == "Drafted the notes")
        _ = try repository.setAgentStatus("Checking the dates", agentID: ada.id)
        #expect(line() == "Checking the dates")
    }
}
