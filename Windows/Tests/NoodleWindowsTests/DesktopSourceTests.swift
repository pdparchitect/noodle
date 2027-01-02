// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleBrand
import NoodleCore
import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

@MainActor
struct DesktopSourceTests {
    private let id = UUID().uuidString
    private var remoteID: String { "hub/" + id }

    @Test func hideSuspendedKeepsUnreadSearchAndPinState() throws {
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub, spaceList: nil, defaults: defaults)
        #expect(!desktop.hidesSuspended)
        desktop.hidesSuspended = true
        #expect(DesktopSource(local: pc, remote: hub, spaceList: nil, defaults: defaults).hidesSuspended)
        var pinned = row(id, 5, pinned: true), unread = row(remoteID, 4)
        pinned.suspendedIndefinitely = true
        unread.suspendedIndefinitely = true
        unread.isUnread = true
        let sections = [ChatSection(title: "Pinned", rows: [pinned]), ChatSection(title: "Bots", rows: [unread])]
        let split = ChatSection.sidebar(sections, hideSuspended: true, searching: false)
        #expect(split.visible == [sections[1]])
        #expect(split.suspended == [pinned])
        #expect(ChatSection.sidebar(sections, hideSuspended: true, searching: true).visible == sections)
        #expect(ChatSection.sidebar(sections, hideSuspended: false, searching: false).visible == sections)
        pinned.suspendedIndefinitely = false
        let back = ChatSection.sidebar([ChatSection(title: "Pinned", rows: [pinned])], hideSuspended: true, searching: false)
        #expect(back.suspended.isEmpty && back.visible.first?.rows.first?.isPinned == true)
    }

    @Test func suspendedPinsKeepTheirSlotAndMutedRepliesReturnWithoutABadge() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let pc = Source(), hub = Source()
        let list = SpaceList(file: folder.appendingPathComponent("spaces.json"), save: AtomicFile.write)
        let desktop = DesktopSource(local: pc, remote: hub, spaceList: list, defaults: defaults)
        let space = try list.add(named: "Work")
        let ids = [UUID(), UUID(), UUID()]
        let members = ids.map { CustomSpace.Member(hub: nil, id: $0) }
        for member in members {
            try list.setMember(true, member, of: space.id)
            try list.setPinned(true, member, in: space.id)
        }
        var rows = ids.map { row($0.uuidString, 1) }
        rows[1].suspendedIndefinitely = true
        pc.sections = [ChatSection(title: "Bots", rows: rows)]
        desktop.choose(.custom(space.id))
        desktop.hidesSuspended = true
        try await desktop.movePin(rows[2].id, onto: rows[0].id, in: .custom(space.id))
        #expect(list.space(space.id)?.pins == [members[2], members[1], members[0]])
        rows[1].mutedUnread = true
        pc.sections = [ChatSection(title: "Bots", rows: rows)]
        let sidebar = ChatSection.sidebar(desktop.sections(in: desktop.shownSpace), hideSuspended: true, searching: false)
        #expect(sidebar.suspended.isEmpty)
        #expect(sidebar.visible.first?.rows.map(\.id) == rows.reversed().map(\.id))
        #expect(sidebar.visible.first?.rows.first(where: { $0.id == rows[1].id })?.isUnread == false)
    }

    /// Suspending a bot was its owner's choice, so a Hub's reads quietly, as one on this PC does.
    @Test func aSuspendedBotOfAHubIsNoProblem() {
        let now = Date()
        func tone(_ until: Date?) -> PauseTone? {
            HubSource.pause(of: LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Ada", provider: "codex"), createdAt: now,
                                        pause: LinkBotPause(summary: "Paused"), suspendedUntil: until), now: now)?.tone
        }
        #expect(tone(.distantFuture) == .suspended)
        #expect(tone(now.addingTimeInterval(60)) == .suspended)
        #expect(tone(now.addingTimeInterval(-60)) == .attention)
        #expect(tone(nil) == .attention)
    }

    /// Whether it still works nobody can tell while its Hub is out of reach, nor could Stop reach it.
    @Test func aBotOfALostHubIsNotShownWorking() {
        func thread(_ phase: LinkBotPhase) -> HubThread {
            .bot(LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Ada", provider: "codex"), createdAt: Date(), phase: phase))
        }
        #expect(HubSource.isWorking(thread(.working), connected: true))
        #expect(!HubSource.isWorking(thread(.working), connected: false))
        #expect(!HubSource.isWorking(thread(.ready), connected: true))
    }

    @Test func onlyIndefinitelySuspendedMembersHideAGroup() {
        let suspended = Date.distantFuture
        let timed = Date().addingTimeInterval(3600)
        func hidden(_ members: [Date?], count: Int) -> Bool {
            SuspendedChats.allSuspended(members, expected: count, archived: { $0 == nil },
                                        indefinitely: { $0 == suspended })
        }
        #expect(hidden([suspended, suspended], count: 2))
        #expect(hidden([suspended, nil], count: 2))
        #expect(!hidden([timed, suspended], count: 2))
        #expect(!hidden([suspended], count: 2))
        #expect(!hidden([nil], count: 1))
        #expect(!hidden([], count: 0))
    }

    @Test func onlyReadReceiptsKeepSidebarRowsInPlace() {
        let a = row("a", 2), b = row("b", 1)
        var unread = a
        unread.isUnread = true
        let original = ChatSection(title: "Bots", rows: [a, b])
        #expect(ChatSection(title: "Bots", rows: [unread, b]).canUpdateBadges(from: original))
        #expect(!ChatSection(title: "Bots", rows: [b, a]).canUpdateBadges(from: original))
        #expect(!ChatSection(title: "Bots", rows: [a]).canUpdateBadges(from: original))
        #expect(!ChatSection(title: "Bots", rows: [a, b], more: "Show All").canUpdateBadges(from: original))
        unread.detail = "New reply"
        #expect(!ChatSection(title: "Bots", rows: [unread, b]).canUpdateBadges(from: original))
    }

    @Test func oneReplyMovesOnlyItsOwnRowAndAccountsForHeadersAndFooters() {
        let pinned = ChatSection(title: "Pinned", rows: [row("p", 0)], more: "More", elsewhere: "Other")
        let a = row("a", 3), b = row("b", 2), c = row("c", 1)
        let old = [pinned, ChatSection(title: "Bots", rows: [a, b, c])]
        func edit(_ rows: [ChatRow]) -> ChatSection.Edit? {
            ChatSection.singleEdit(from: old, to: [pinned, ChatSection(title: "Bots", rows: rows)])
        }
        var changed = b
        changed.detail = "Working"
        #expect(edit([a, changed, c])?.from == 6)
        #expect(edit([a, changed, c])?.to == 6)
        let reply = edit([row("c", 4), a, b])
        #expect(reply?.from == 7)
        #expect(reply?.to == 5)
        #expect(reply?.row.id == "c")
        #expect(edit([c, a, changed]) == nil)
        #expect(edit([a, b]) == nil)
        #expect(edit([a, b, row("d", 1)]) == nil)
        #expect(ChatSection.singleEdit(from: old, to: old.reversed()) == nil)
    }

    @Test func clipboardFileKeepsItsNameAndCannotChangeTheOriginal() throws {
        let manager = FileManager.default
        let source = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: source)
        defer { try? manager.removeItem(at: source) }
        let copy = try Clipboard.exportFile(source, named: "Blue lantern.txt")
        defer { try? manager.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(copy.lastPathComponent == "Blue lantern.txt")
        #expect(try Data(contentsOf: copy) == Data([1, 2, 3]))
        try Data([4]).write(to: copy)
        #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
        for (name, expected) in [("..", "__"), ("../escape", ".._escape"), ("a\\b", "a_b"), ("a:stream", "a_stream"),
                                 ("Q4: plan?.txt", "Q4_ plan_.txt"), ("Notes. ", "Notes__"), ("con.txt", "_con.txt"), ("", "Attachment")] {
            let renamed = try Clipboard.exportFile(source, named: name)
            defer { try? manager.removeItem(at: renamed.deletingLastPathComponent()) }
            #expect(renamed.lastPathComponent == expected)
            #expect(renamed.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
                    == manager.temporaryDirectory.standardizedFileURL)
            #expect(try Data(contentsOf: renamed) == Data([1, 2, 3]))
        }
    }

    /// A comment on this PC's bot shows as a comment, as a Hub's does, and says when it quotes a message. A quoted message
    /// and the comment are drawn as messages are, as on the Mac since #671; text quoted from a file is shown as written,
    /// line by line.
    @Test func commentsShowAsCardsAndDrawAQuotedMessage() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: folder) }
        let repository = WorkspaceRepository(rootURL: folder)
        try repository.prepare()
        let ada = try repository.createAgent(named: "Ada")
        let message = ChatMessage(conversationID: ada.conversation.id, author: .agent(ada.agent.id), body: "**#669 is ready**",
                                  delivery: .delivered)
        try repository.append(message)
        let excerpt = try repository.importAttachment(data: Data(message.body.utf8), originalFilename: "Message.txt",
                                                      into: ada.conversation.id, mediaType: "text/plain")
        let note = AttachmentAnnotation(source: excerpt, quote: message.body, comment: "Merged *now*", sourceMessageID: message.id)
        let comment = try repository.importAnnotation(note, content: Data(note.textRepresentation.utf8), on: excerpt)
        _ = try repository.sendUserMessage(conversationID: ada.conversation.id, body: "See", attachmentIDs: [comment.id])

        let shown = StoreSource(folder: folder).chat(ada.conversation.id.uuidString)?.messages.last?.attachments.first?.annotation
        #expect(shown == ShownAttachment.Annotation(source: "Message.txt", quote: "**#669 is ready**", comment: "Merged *now*",
                                                    message: message.id))

        let drawn = AttachmentView.annotationMarkup(try #require(shown))
        #expect(drawn.contains(##"<Bold><Run Text="#669 is ready"/></Bold>"##))
        #expect(drawn.contains(#"<Italic><Run Text="now"/></Italic>"#))
        let file = AttachmentView.annotationMarkup(.init(source: "a.md", quote: "**kept**\nas is", comment: "Why?", message: nil))
        #expect(file.contains(#"<Run Text="**kept**"/><LineBreak/><Run Text="as is"/>"#))
        // A file from Windows ends its lines with CR LF, one line break each.
        let windows = AttachmentView.annotationMarkup(.init(source: "a.txt", quote: "one\r\ntwo", comment: "Why?", message: nil))
        #expect(windows.contains(#"<Paragraph><Run Text="one"/><LineBreak/><Run Text="two"/></Paragraph>"#))
    }

    /// A group's messages can name its bots, as on the Mac: each @Name, whatever its case, and each full name, coloured
    /// and opening the bot's profile, but not inside code or a link. A bot's message says whose conversation its picture
    /// opens, and Reply addresses a member as the Mac's does.
    @Test func mentionsAndPicturesOpenTheBotsProfile() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: folder) }
        let repository = WorkspaceRepository(rootURL: folder)
        try repository.prepare()
        let ada = try repository.createAgent(named: "Ada Lovelace"), bob = try repository.createAgent(named: "Bob")
        let group = try repository.createGroup(named: "Team", participantIDs: [ada.agent.id, bob.agent.id],
                                               existingAgents: [ada.agent, bob.agent])
        try repository.append(ChatMessage(conversationID: group.id, author: .agent(ada.agent.id), body: "Done", delivery: .delivered))

        let chat = try #require(StoreSource(folder: folder).chat(group.id.uuidString))

        let adaMention = ShownMention(bot: ada.agent.id, name: "Ada Lovelace", chat: ada.conversation.id.uuidString)
        #expect(chat.mentionable.sorted { $0.name < $1.name } == [adaMention,
            ShownMention(bot: bob.agent.id, name: "Bob", chat: bob.conversation.id.uuidString)])
        #expect(chat.messages.last?.authorChat == ada.conversation.id.uuidString)
        var found: [ShownMention] = []
        let markup = MessageText.markup("Thanks @ada lovelace, `@Bob` and [Bob](https://example.com). Ada Lovelace agrees.",
                                        mentions: chat.mentionable, found: &found)
        #expect(found == [adaMention, adaMention])
        #expect(markup.contains(#"<Hyperlink x:Name="Mention0" UnderlineStyle="None" Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"><Run Text="@ada lovelace"/></Hyperlink>"#))
        #expect(markup.contains(#"x:Name="Mention1""#))
        #expect(!markup.contains(#"x:Name="Mention2""#))
        #expect(ComposerReply.addressing("Bob", draft: "the tests?") == "Bob, the tests?")
    }

    /// XAML's parser refuses markup with a character XML can't hold, which ends the app where the markup must load: a bot's
    /// table, a file's name or a transcript with one kept Noodle from opening again.
    @Test func markupHoldsOnlyCharactersXMLAllows() {
        let refused = String(String.UnicodeScalarView((Array(UInt32(0)..<0x20) + [0xFFFE, 0xFFFF]).filter { $0 != 9 }.compactMap(Unicode.Scalar.init)))
        #expect(MessageText.escaped("a\(refused)b") == "ab")
        #expect(MessageText.escaped("{a}\t<\u{FFFD}\u{1F600}\u{1FFFF}>") == "{}{a}&#9;&lt;\u{FFFD}\u{1F600}\u{1FFFF}&gt;")
        #expect(MessageText.escaped("\u{FFFF}{a}") == "{}{a}")
    }

    /// The markup of a table, a comment and a message. WinUI's own parser needs a window, so this looks for the character.
    @Test(arguments: ["\u{FFFE}", "\u{FFFF}", "\u{0}", "\u{1B}"]) func markupOfABotsWordsLeavesOut(character: String) throws {
        let words = "**a\(character)b** & <c>"
        let tables = MessageSegment.split("| Name\(character) | Note |\n| --- | --- |\n| \(words) | 1 |").compactMap {
            if case .table(let table) = $0 { table } else { nil }
        }
        let markups = [TableView.markup(try #require(tables.first), rows: 1), MessageText.markup(words),
                       AttachmentView.annotationMarkup(.init(source: words, quote: words, comment: words, message: nil))]
        for markup in markups {
            #expect(markup.contains("ab"))
            #expect(!markup.unicodeScalars.contains(character.unicodeScalars.first!))
        }
    }

    /// New Bot's Harness list says where the bot runs, as the Mac's harness chooser: This PC's harnesses, then each
    /// joined Hub's under its name, a Hub lending none left out. The chosen row gives the place the bot is made in.
    @Test func harnessChoicesListThisPCThenEachHubAndSayWhereTheBotRuns() {
        let claude = LinkHarness(provider: "claude-code", providerName: "Claude Code", profileName: nil)
        let codex = LinkHarness(provider: "codex", providerName: "Codex", profileName: nil)
        let work = LinkHarness(provider: "claude-code", providerName: "Claude Code", profile: UUID(), profileName: "Work")
        let rows = BotEditor.harnessRows([("This PC", [claude, codex]), ("Empty Hub", []), ("Studio", [claude, work])])
        #expect(rows.map(\.title) == ["This PC", "Claude Code", "Codex",
                                      "Studio", "Claude Code (Default) · Studio", "Claude Code (Work) · Studio"])
        #expect(rows.map(\.place) == [0, 0, 0, 2, 2, 2])
        #expect(rows.map(\.harness) == [nil, 0, 1, nil, 0, 1])
        // On this PC alone, or editing a bot where it is, the list has no headings.
        let alone = BotEditor.harnessRows([("This PC", [claude, codex])])
        #expect(alone.map(\.title) == ["Claude Code", "Codex"])
        #expect(alone.map(\.harness) == [0, 1])
        // With no harness on this PC, a Hub's harnesses are still offered under its name.
        #expect(BotEditor.harnessRows([("This PC", []), ("Studio", [codex])]).map(\.title) == ["Studio", "Codex · Studio"])
    }

    /// New Bot's bot wears one of the Mac's faces, one that suits its generated name and that no other bot wears while
    /// any is left. The faces are the Brand package's resources, so this also says they load on Windows, as JPEGs.
    @Test func aNewBotWearsAFaceThatSuitsItsName() throws {
        #expect(BotFaces.all.count == 149)
        #expect(BotFaces.all.allSatisfy { $0.imageData.starts(with: [0xFF, 0xD8]) })
        let men = BotFaces.all.filter { $0.presentation == .masculine }.map(\.imageData)
        let others = men.dropFirst().map {
            LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Leo", provider: "codex", avatarImageData: $0),
                    createdAt: Date())
        }
        #expect(BotEditor.newBot(named: "Oscar", others: others).draft.avatarImageData == men[0])
        let alex = try #require(BotEditor.newBot(named: "Alex", others: []).draft.avatarImageData)
        #expect(BotFaces.face(for: alex) != nil)
    }

    /// A Hub whose plan allows only some models starts a new bot on the first of them, as the Mac and Mobile do, and its
    /// Model list offers no Default, which would leave the bot on a model the plan may not allow.
    @Test func aPlanThatRestrictsModelsStartsOnItsFirstModelAndOffersNoDefault() {
        let models = [LinkModel(id: "gpt-5", name: "GPT-5"), LinkModel(id: "gpt-5-mini", name: "GPT-5 mini")]
        let plan = LinkHarness(provider: "codex", providerName: "Codex", profileName: nil, models: models, restrictsModels: true)
        let open = LinkHarness(provider: "claude-code", providerName: "Claude Code", profileName: nil, models: models)
        var draft = LinkBotDraft(name: "Ada", provider: "")
        BotEditor.take(plan, into: &draft)
        #expect(draft.provider == "codex")
        #expect(draft.model == "gpt-5")
        #expect(BotEditor.modelChoices(on: plan).map(\.name) == ["GPT-5", "GPT-5 mini"])
        BotEditor.take(open, into: &draft)
        #expect(draft.provider == "claude-code")
        #expect(draft.model == nil)
        #expect(BotEditor.modelChoices(on: open).map(\.name) == ["Default", "GPT-5", "GPT-5 mini"])
        #expect(BotEditor.modelChoices(on: open).map(\.id) == [nil, "gpt-5", "gpt-5-mini"])
    }

    /// Each symbol the icon picker offers looks different, so no two of its buttons show the same glyph.
    @Test func everyBotSymbolHasItsOwnGlyph() {
        let glyphs = LinkBotDraft.symbols.map(BotAvatar.glyph)
        #expect(Set(glyphs).count == glyphs.count)
    }

    @Test func draftsSurviveRestartByPairingAndConversation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("local/\(id).json")
        let remote = root.appendingPathComponent("hub/\(id).json")
        let kept = root.appendingPathComponent("Still here.txt")
        let lost = root.appendingPathComponent("Gone.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: kept)
        try Data().write(to: lost)
        let key = id
        let drafts = WindowDrafts { $0 == key ? local : remote }
        drafts[id].draft.text = "Local\n  words "
        drafts[id].files = [kept, lost]
        drafts[remoteID].draft.text = "Hub"
        drafts.flush()
        try FileManager.default.removeItem(at: lost)
        let next = WindowDrafts { $0 == key ? local : remote }
        let changedID = "new-process/" + id
        #expect(next[id].draft.text == "Local\n  words ")
        #expect(next[id].files == [kept])
        #expect(next.takeMissingNotice(id))
        #expect(!next.takeMissingNotice(id))
        #expect(next[changedID].draft.text == "Hub")
        next[changedID].draft.text = ""
        let token = next.beginSend(next[id], in: id)
        let taken = try #require(next.take(id))
        let interrupted = WindowDrafts { _ in local }
        #expect(interrupted[id].draft.text == taken.draft.text)
        next.finishSend(token, in: id)
        #expect(taken.files == [kept])
        let reopened = WindowDrafts { $0 == key ? local : remote }
        #expect(!reopened[id].canSend)
        #expect(!reopened[changedID].canSend)
        next.restore(taken, in: id)
        let failed = WindowDrafts { _ in local }
        #expect(failed[id].draft.text == taken.draft.text)
        #expect(failed[id].files == [kept])
    }

    @Test func lockedDraftFolderRetriesAfterRestartWithoutTouchingRejoinedHub() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "NoodleWindowsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let old = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let next = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for pairing in [old, next] {
            try FileManager.default.createDirectory(at: pairing.appendingPathComponent("Drafts"), withIntermediateDirectories: true)
        }
        let blocked = LeftHubDrafts(root: root, defaults: defaults) { _ in throw CocoaError(.fileWriteNoPermission) }
        blocked.remember(old)
        blocked.retryNow()
        #expect(FileManager.default.fileExists(atPath: old.appendingPathComponent("Drafts").path))
        let restarted = LeftHubDrafts(root: root, defaults: defaults)
        restarted.retryNow()
        #expect(!FileManager.default.fileExists(atPath: old.appendingPathComponent("Drafts").path))
        #expect(FileManager.default.fileExists(atPath: next.appendingPathComponent("Drafts").path))
    }

    @Test func leaveDiscardsOnlyThatHubsQueuedWritesAndLateSendFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = root.appendingPathComponent("hub/Drafts", isDirectory: true)
        let remote = hub.appendingPathComponent("\(id).json")
        let local = root.appendingPathComponent("local/Drafts/\(id).json")
        let key = id
        let drafts = WindowDrafts { $0 == key ? local : remote }
        drafts[remoteID].draft.text = "sending"
        let token = drafts.beginSend(drafts[remoteID], in: remoteID)
        let taken = try #require(drafts.take(remoteID))
        drafts[remoteID].draft.text = "pending"
        drafts[key].draft.text = "local"
        try drafts.forget(in: hub)
        drafts.restore(taken, in: remoteID, ifSending: token)
        drafts.finishSend(token, in: remoteID)
        drafts.flush()
        #expect(!drafts[remoteID].canSend)
        #expect(!FileManager.default.fileExists(atPath: remote.path))
        let loaded = try ConversationDrafts.Saved.load(from: local)
        #expect(loaded.saved.draft.text == "local")
    }

    @Test func sharedDraftCanOnlyBeTakenOnceAndKeepsHubSeparate() throws {
        let drafts = WindowDrafts()
        let note = URL(fileURLWithPath: "C:/fixture/blue-lantern.txt")
        var updates: [String] = []
        drafts.changed = { chat, _ in updates.append(chat) }
        drafts[id].draft.text = "First line\nSecond line"
        drafts[id].draft.text = "First line\nSecond line"
        drafts[id].files = [note]
        drafts[remoteID].draft.text = "Hub draft"
        let sent = try #require(drafts.take(id))
        #expect(sent.draft.text == "First line\nSecond line")
        #expect(sent.files == [note])
        #expect(drafts.take(id) == nil)
        #expect(!drafts[id].canSend)
        #expect(drafts[remoteID].draft.text == "Hub draft")
        #expect(updates == [id, id, remoteID, id])
    }

    @Test func refusedSendRestoresFilesAlongsideNewEdits() throws {
        let drafts = WindowDrafts()
        let a = URL(fileURLWithPath: "C:/fixture/one.txt")
        let b = URL(fileURLWithPath: "C:/fixture/two.txt")
        drafts[id].files = [a]
        let sent = try #require(drafts.take(id))
        drafts[id].draft.text = "New words"
        drafts[id].files = [a, b]
        drafts.restore(sent, in: id)
        #expect(drafts[id].draft.text == "New words")
        #expect(drafts[id].files == [a, b])
    }

    @Test func staleRowGeometryCannotScrollTheReaderToTheBottom() {
        // The list has moved but the row still reports its position from the previous layout.
        let stale = ConversationPane.restoredOffset(current: 4200, rowTop: 4200, rowHeight: 84,
                                                    clipped: 12, maximum: 8000)
        #expect(stale == nil)
        let measured = ConversationPane.restoredOffset(current: 4200, rowTop: 0, rowHeight: 84,
                                                       clipped: 12, maximum: 8000)
        #expect(measured == 4212)
        #expect(ConversationPane.restoredOffset(current: 4200, rowTop: 0, rowHeight: 10,
                                                 clipped: 12, maximum: 8000) == nil)
    }

    @Test func taskRepliesNameTheActualAudienceInEveryGrouping() {
        for (chat, place) in [(id, "This PC"), (remoteID, "Test Hub")] {
            let direct = taskEntry(chat: chat, group: false)
            let group = taskEntry(chat: chat, group: true)
            for grouping in Int32(0)...3 {
                #expect(direct.section(grouping) == ["Alder", "Alder", place, "In Progress"][Int(grouping)])
                #expect(group.section(grouping) == ["Studio", "Alder", place, "In Progress"][Int(grouping)])
                #expect(direct.destination == "Alder · \(place)")
                #expect(group.destination == "everyone in Studio · \(place)")
            }
        }
    }

    private func taskEntry(chat: String, group: Bool, message: UUID? = nil) -> TasksPage.Entry {
        TasksPage.Entry(task: .init(id: UUID(), title: "Review", state: .open,
                                    conversationID: UUID(uuidString: id)!, updatedAt: Date(), messageID: message),
                        botID: UUID(), bot: "Alder", place: chat == id ? "This PC" : "Test Hub", chat: chat,
                        title: group ? "Studio" : "Alder", isGroup: group, status: "In Progress")
    }

    @Test func taskOpensTheLinkedMessageBeyondTheFirstLocalOrHubPage() async throws {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        for (source, chat) in [(pc, id), (hub, remoteID)] {
            source.sections = [ChatSection(title: "Bots", rows: [row(chat, 1)])]
            source.history = (0..<103).map { _ in UUID() }
            let target = UUID()
            source.pages = [[target]]
            var opened: (String, UUID?)?
            taskEntry(chat: chat, group: true, message: target).open { opened = ($0, $1) }
            let destination = try #require(opened)
            #expect(destination.0 == chat)
            let linked = try #require(destination.1)
            desktop.show(destination.0)
            let transcript = try await desktop.transcript(revealing: linked, in: destination.0)
            #expect(transcript?.messages.first?.id == target)
            #expect(source.requests == 1)
            taskEntry(chat: chat, group: false).open { opened = ($0, $1) }
            #expect(opened?.0 == chat && opened?.1 == nil)
        }
    }

    @Test func pokeGoesToTheMenuTargetWithoutSwitchingOrInterrupting() async throws {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        for (source, target, other) in [(pc, id, remoteID), (hub, remoteID, id)] {
            source.sections = [ChatSection(title: "Chats", rows: [row(target, 1)])]
            desktop.show(other)
            #expect(desktop.chat(target)?.canPoke == true)
            try await desktop.poke(target)
            #expect(source.sent == [target])
            #expect(source.lastSend?.text == Poke.message)
            #expect(source.lastSend?.files.isEmpty == true)
            #expect(source.lastSend?.interrupt == false)
            #expect(source.selected == nil)
            source.history = [UUID()]
            source.body = Poke.message
            #expect(desktop.chat(target)?.canPoke == false)
            try await desktop.poke(target)
            source.body = "Working on it"
            #expect(desktop.chat(target)?.canPoke == true)
            source.unavailable = "Archived"
            try await desktop.poke(target)
            source.sections = []
            try await desktop.poke(target)
            #expect(source.sent == [target])
        }
    }

    @Test func onlyAnUnansweredRequestUsesThePendingColour() {
        var share = LinkShare(id: UUID(), requested: true, items: [.init(name: "Map", kind: .file)],
                              state: .waiting, createdAt: Date())
        let waiting = PrivateShareCard.markup(for: share)
        #expect(waiting.contains(#"BorderBrush="{ThemeResource PendingRequestBrush}""#))
        #expect(waiting.components(separatedBy: #"Foreground="{ThemeResource PendingRequestBrush}""#).count == 3)
        #expect(waiting.contains("SystemColorWindowTextColor"))
        #expect(waiting.contains("AccentButtonBackground"))
        let actions = PrivateShareCard.actions(for: share, answer: { _ in }, end: { _ in })
        #expect(actions.map { $0.0 } == ["Share…", "Decline"])
        for state in [LinkShare.State.shared, .used, .expired, .declined, .removed, .withdrawn] {
            share.state = state
            let plain = PrivateShareCard.markup(for: share)
            #expect(!plain.contains("PendingRequestBrush"))
            #expect(!plain.contains("AccentButtonBackground"))
            let remaining = PrivateShareCard.actions(for: share, answer: { _ in }, end: { _ in })
            #expect(remaining.map { $0.0 } == (state == .shared ? ["Remove"] : []))
        }
        share.state = .used
        share.openedUntil = .distantFuture
        #expect(!PrivateShareCard.markup(for: share).contains("PendingRequestBrush"))
        #expect(!PrivateShareCard.markup(for: nil).contains("PendingRequestBrush"))
    }

    @Test func usedPrivateFileCanBeRemovedOnlyWhileOpen() {
        var removed: UUID?
        var share = LinkShare(id: UUID(), requested: false, items: [.init(name: "Map", kind: .file)],
                              state: .used, once: true, createdAt: Date(), openedUntil: .distantFuture)
        let actions = PrivateShareCard.actions(for: share, answer: { _ in }, end: { removed = $0.id })
        #expect(actions.map { $0.0 } == ["Remove"])
        actions.first?.1()
        #expect(removed == share.id)
        func labels() -> [String] {
            PrivateShareCard.actions(for: share, answer: { _ in }, end: { _ in }).map { $0.0 }
        }
        share.openedUntil = .distantPast
        #expect(labels().isEmpty)
        share.openedUntil = nil
        #expect(labels().isEmpty)
        share.state = .shared
        #expect(labels() == ["Remove"])
        share.state = .removed
        #expect(labels().isEmpty)
    }

    @Test func voiceUsesTheOriginalConversationAndOnlyTakesStagedFiles() async throws {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        let drafts = WindowDrafts()
        let clip = try VoiceRecordingTests.sample()
        let note = URL(fileURLWithPath: "notes.txt")
        for target in [id, remoteID] {
            let source = target == id ? pc : hub
            desktop.show(target == id ? remoteID : id)
            drafts[target].draft.text = "Still typing"
            drafts[target].files = [note]
            do {
                try await drafts.sendVoice(clip, files: [], to: target, through: desktop)
                Issue.record("Should refuse files added while recording")
            } catch {}
            #expect(source.sent.isEmpty)
            #expect(drafts[target].files == [note])
            try await drafts.sendVoice(clip, files: [note], to: target, through: desktop)
            #expect(drafts[target].draft.text == "Still typing")
            #expect(drafts[target].files.isEmpty)
            #expect(source.lastVoice == clip.voice)
            #expect(source.lastSend?.text == VoiceMessage.messageBody)
            #expect(source.lastSend?.files == [note])
            #expect(source.sent == [target])
        }
    }

    @Test func routesByIDWhenSelectionChanges() async throws {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        desktop.show(id)
        #expect(pc.selected == id && hub.selected == nil)
        desktop.show(remoteID)
        #expect(pc.selected == nil && hub.selected == remoteID)
        try await desktop.send("draft", files: [], to: id, interrupt: false)
        #expect(pc.sent == [id] && hub.sent.isEmpty)
        desktop.show(nil)
        #expect(pc.selected == nil && hub.selected == nil)
        try await desktop.send("reply", files: [], to: remoteID, interrupt: false)
        #expect(hub.sent == [remoteID] && pc.sent == [id])
    }

    @Test func leavingHubInvalidatesSearchEvenWhenResultsArriveLate() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        pc.sections = [ChatSection(title: "Bots", rows: [row(id, 1)])]
        hub.sections = [ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        hub.hasHubs = true
        desktop.show(id)
        let local = MessageResult(chat: id, row: row("match/local/message", 1), messageID: UUID())
        let remote = MessageResult(chat: remoteID, row: row("match/hub/message", 2), messageID: UUID())
        var hits = [remote, local]
        #expect(desktop.selectedChat(remote.row.id, matches: hits)?.id == remoteID)
        desktop.show(nil) // Settings hides the previously open local composer.
        hub.hasHubs = false
        hub.sections = []
        // A click can arrive before the change notification, or after the sidebar was rebuilt.
        #expect(desktop.selectedChat(remote.row.id, matches: hits) == nil)
        desktop.pruneMatches(&hits)
        #expect(hits.map(\.chat) == [id])
        #expect(desktop.selectedChat(remote.row.id, matches: hits) == nil)
        #expect(desktop.selectedChat(remoteID, matches: hits) == nil)
        hits.append(remote) // Same query, outstanding Hub request just returned.
        desktop.pruneMatches(&hits)
        #expect(hits.map(\.chat) == [id])
        #expect(desktop.selectedChat(local.row.id, matches: hits)?.id == id)
        #expect(pc.selected == nil && hub.selected == nil)
    }

    @Test func revealsExactMessageWithoutConfusingLocalAndHubPages() async throws {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        pc.sections = [ChatSection(title: "Bots", rows: [row(id, 1)])]
        hub.sections = [ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        let hit = UUID(), newest = UUID()
        pc.history = [newest]
        hub.history = [newest]
        pc.pages = [[UUID()], [hit]]
        hub.pages = [[hit]]
        desktop.show(id)
        let local = try await desktop.transcript(revealing: hit, in: id)
        #expect(local?.messages.first?.id == hit)
        #expect(pc.requests == 2 && hub.requests == 0)
        let again = try await desktop.transcript(revealing: newest, in: id)
        #expect(again?.messages.last?.id == newest && pc.requests == 2)

        desktop.show(remoteID)
        hub.loadingHistory = true
        let reveal = Task { try await desktop.transcript(revealing: hit, in: remoteID) }
        await Task.yield()
        hub.loadingHistory = false
        let remote = try await reveal.value
        #expect(remote?.id == remoteID && remote?.messages.first?.id == hit)
        #expect(hub.requests == 1 && pc.requests == 2)
    }

    enum HistoryEnd: CaseIterable, Sendable {
        case missingMessage, unavailable, repeatedPage
    }

    @Test(arguments: HistoryEnd.allCases, [false, true])
    func savedPositionStopsPaging(_ end: HistoryEnd, readerScrolled: Bool) async {
        let hub = Source()
        hub.sections = [ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        let saved = UUID(), first = UUID()
        hub.history = [first, UUID()]
        switch end {
        case .missingMessage:
            hub.pages = [[UUID()]] // Last page arrived without the saved row.
        case .unavailable:
            hub.pages = [[saved]]
            hub.pageError = URLError(.notConnectedToInternet)
        case .repeatedPage:
            hub.pages = [[first], [saved]] // A second request would incorrectly reach the target.
        }

        var applied = 0
        var restore: Task<Void, Never>?
        hub.onPage = {
            // Simulate the pane's scroll handler before the in-flight request returns.
            if readerScrolled { restore?.cancel() }
        }
        restore = hub.restoreTranscript(at: saved, in: remoteID) { chat in
            applied += 1
            #expect(chat == nil)
        }
        await restore?.value
        hub.onPage = nil
        #expect(hub.requests == 1)
        #expect(applied == (readerScrolled ? 0 : 1))
    }

    @Test func stopsRevealWhenRemovedCancelledOrPagingStalls() async throws {
        let hub = Source()
        hub.sections = [ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        hub.loadingHistory = true
        let hit = UUID()
        let reveal = Task { try await hub.transcript(revealing: hit, in: remoteID) }
        reveal.cancel()
        do {
            _ = try await reveal.value
            Issue.record("Cancelled reveal must stop")
        } catch is CancellationError {}
        hub.loadingHistory = false
        hub.history = [UUID()]
        hub.pages = [[], [hit]]
        let stalled = try await hub.transcript(revealing: hit, in: remoteID)
        #expect(stalled == nil && hub.requests == 1)
        hub.onPage = { [weak hub] in hub?.sections = [] }
        let removed = try await hub.transcript(revealing: hit, in: remoteID)
        #expect(removed == nil && hub.requests == 2)
    }

    @Test func emptyDesktopFollowsJoinedHubConnectionState() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        pc.emptyState = ("No Bots", "Local store")
        hub.hasHubs = true
        hub.emptyState = ("Connecting to Home…", "Waiting")
        #expect(desktop.sections.isEmpty && desktop.archived.isEmpty)
        #expect(desktop.emptyState.title == "Connecting to Home…")
        hub.emptyState = ("Can't reach Home", "Connection timed out")
        #expect(desktop.emptyState.title == "Can't reach Home")
        #expect(desktop.emptyState.detail == "Connection timed out")
        hub.hasHubs = false
        #expect(desktop.emptyState.detail == "Local store")
    }

    @Test func editorKeepsLineBreaksAndInputMethodKeystrokes() {
        func key(_ code: Int32, control: Bool = false, shift: Bool = false, alt: Bool = false,
                 composing: Bool = false, suggestion: String? = nil) -> ComposerAction? {
            ComposerAction.key(code, control: control, shift: shift, alt: alt, composing: composing, suggestion: suggestion)
        }
        #expect(key(13) == .send(interrupt: false))
        #expect(key(13, control: true) == .send(interrupt: true))
        #expect(key(13, shift: true) == nil)
        #expect(key(13, alt: true) == nil)
        #expect(key(13, composing: true) == nil)
        #expect(key(13, composing: true, suggestion: "Robin") == nil)
        #expect(key(13, suggestion: "Robin") == .complete("Robin"))
        #expect(key(9, suggestion: "Robin") == .complete("Robin"))
        #expect(key(9) == nil)
        #expect(key(27, suggestion: "Robin") == .dismiss)
        #expect(key(27) == nil)
    }

    @Test func emojiNavigationOnlyTakesUnmodifiedKeysWhileOpen() {
        func key(_ code: Int32, open: Bool = true, shift: Bool = false, composing: Bool = false) -> ComposerAction? {
            ComposerAction.key(code, control: false, shift: shift, alt: false, composing: composing,
                               suggestion: open ? "😄" : nil, choosingEmoji: open)
        }
        #expect(key(0x26) == .moveEmoji(-1))
        #expect(key(0x28) == .moveEmoji(1))
        #expect(key(9) == .complete("😄"))
        #expect(key(13) == .complete("😄"))
        #expect(key(27) == .dismiss)
        #expect(key(13, open: false) == .send(interrupt: false))
        #expect(key(13, shift: true) == nil)
        for code: Int32 in [0x26, 0x28, 9, 27] {
            #expect(key(code, open: false) == nil)
            #expect(key(code, composing: true) == nil)
        }
        #expect(key(13, composing: true) == nil)
        #expect(ComposerAction.key(0x28, control: false, shift: false, alt: false, composing: false, suggestion: "Ada") == nil)
    }

    @Test func pasteUndoAndIMEKeystrokesDoNotTriggerEmoji() {
        for code: Int32 in [0xBA, 0x53, 8, 46] {
            #expect(ComposerAction.editsShortcode(code, control: false, alt: false, composing: false))
            #expect(!ComposerAction.editsShortcode(code, control: false, alt: false, composing: true))
        }
        for code: Int32 in [0x56, 0x5A, 0x59] {
            #expect(!ComposerAction.editsShortcode(code, control: true, alt: false, composing: false))
        }
        #expect(!ComposerAction.editsShortcode(0x2D, control: false, alt: false, composing: false))
    }

    @Test func completionsPreferTheConversationsOwnSource() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        let local = MentionCandidate(name: "Robin", summary: "  Local\n  notes ", participant: true)
        let other = MentionCandidate(name: "Robin", summary: "Hub notes", participant: true)
        let second = MentionCandidate(name: "Kim", summary: nil, participant: false)
        pc.candidates = [local]
        hub.candidates = [other, second]
        #expect(desktop.mentions(in: id) == [local, second])
        #expect(desktop.mentions(in: remoteID) == [other, second])
        #expect(local.label(descriptions: true) == "@Robin  Local notes")
        #expect(local.label(descriptions: false) == "@Robin")
        #expect(second.label(descriptions: true) == "@Kim")
    }

    @Test func allImportsArchivedAndUnlistedLocalPinsBeforeItsFirstEdit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let repository = WorkspaceRepository(rootURL: folder)
        try repository.prepare()
        let ada = try repository.createAgent(named: "Ada"), bob = try repository.createAgent(named: "Bob")
        try repository.setAgentArchived(true, agentID: ada.agent.id)
        let before = [UUID(), ada.conversation.id]
        try repository.savePinnedConversationIDs(before)
        let list = SpaceList(file: folder.appendingPathComponent("spaces.json"), save: AtomicFile.write)
        let desktop = DesktopSource(local: StoreSource(folder: folder), remote: Source(), spaceList: list, defaults: defaults)
        try await desktop.setPinned(true, bob.conversation.id.uuidString)
        #expect(list.space(CustomSpace.allID)?.pins.map(\.id) == before + [bob.conversation.id])
        #expect(try repository.loadPinnedConversationIDs() == before)
        #expect(desktop.sections(in: desktop.shownSpace).first?.rows.map(\.id) == [bob.conversation.id.uuidString])
    }

    @Test func allImportsOfflineHubPinsOnceAcrossRestarts() async throws {
        let pc = Source(), remote = Source()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("spaces.json")
        let local = CustomSpace.Member(hub: nil, id: UUID())
        let home = CustomSpace.Member(hub: "home", id: UUID())
        let away = CustomSpace.Member(hub: "away", id: UUID())
        let work = CustomSpace.Member(hub: "work", id: UUID())
        remote.pinHubs = ["home": true, "away": false, "work": false]
        remote.firstPins = [home]
        let list = SpaceList(file: file, save: AtomicFile.write)
        let desktop = DesktopSource(local: pc, remote: remote, spaceList: list)
        let edits = try #require(desktop.spaceEdits)
        try await edits.edit { try $0.setPinned(false, home, in: CustomSpace.allID) }
        try await edits.edit { try $0.setPinned(true, local, in: CustomSpace.allID) }
        remote.firstPins = [home, away]
        remote.pinHubs["away"] = true
        let saved = SpaceList(file: file, save: AtomicFile.write)
        let reopened = DesktopSource(local: pc, remote: remote, spaceList: saved)
        await reopened.pinImport?.value
        #expect(saved.space(CustomSpace.allID)?.pins == [local, away])
        let reopenedEdits = try #require(reopened.spaceEdits)
        try await reopenedEdits.edit { try $0.setPinned(false, away, in: CustomSpace.allID) }
        remote.firstPins.append(work)
        remote.pinHubs["work"] = true
        remote.changed?()
        await reopened.pinImport?.value
        #expect(reopened.spaceList?.space(CustomSpace.allID)?.pins == [local, work])
        try await reopenedEdits.edit { try $0.setPinned(false, work, in: CustomSpace.allID) }
        let again = DesktopSource(local: pc, remote: remote, spaceList: SpaceList(file: file))
        await again.pinImport?.value
        #expect(again.spaceList?.space(CustomSpace.allID)?.pins == [local])
    }

    @Test func anImportRetryCannotUndoALaterUnpin() async throws {
        let pc = Source(), remote = Source()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("spaces.json")
        let local = CustomSpace.Member(hub: nil, id: UUID())
        let away = CustomSpace.Member(hub: "away", id: UUID())
        let list = SpaceList(file: file, save: AtomicFile.write)
        list.unloadedPinHubs = { ["away"] }
        try list.setPinned(true, local, in: CustomSpace.allID)
        remote.spaceHubs = [SpaceHub(key: "away", name: "Away", rows: [away.id: remoteID])]
        remote.firstPins = [away]
        remote.pinHubs = ["away": true]
        let attempts = SpaceEditsTests.Attempts(1)
        let writer = SpaceWriter(write: { try attempts.write($0, $1) }, wait: { _ in await Task.yield() })
        let desktop = DesktopSource(local: pc, remote: remote, spaceList: list, writer: writer)
        try await desktop.setPinned(false, remoteID)
        await desktop.pinImport?.value
        #expect(attempts.count == 3) // Denial, successful import, unpin.
        #expect(list.space(CustomSpace.allID)?.pins == [local])
        let reopened = DesktopSource(local: pc, remote: remote, spaceList: SpaceList(file: file))
        await reopened.pinImport?.value
        #expect(reopened.spaceList?.space(CustomSpace.allID)?.pins == [local])
    }

    @Test func allKeepsOldPinsAndReordersComputersAmongChatsAcrossRestarts() async throws {
        let pc = Source(), remote = Source(), conversation = UUID()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let file = folder.appendingPathComponent("spaces.json")
        let list = SpaceList(file: file, save: AtomicFile.write)
        let localPin = CustomSpace.Member(hub: nil, id: try #require(UUID(uuidString: id)))
        let remotePin = CustomSpace.Member(hub: "home", id: conversation)
        let computer = LibraryListing(id: UUID(), kind: .computer, title: "Studio PC", hub: "home")
        pc.sections = [ChatSection(title: "Pinned", rows: [row(id, 3, pinned: true)])]
        pc.firstPins = [localPin]
        remote.sections = [ChatSection(title: "Pinned", rows: [row(remoteID, 2, pinned: true)])]
        remote.firstPins = [remotePin]
        remote.spaceHubs = [SpaceHub(key: "home", name: "Home", rows: [conversation: remoteID], library: [computer])]
        let desktop = DesktopSource(local: pc, remote: remote, spaceList: list, defaults: defaults)
        #expect(desktop.shownSpace.pins == [id, remoteID])
        #expect(list.kept.isEmpty)
        try await desktop.setPinned(true, computer.sidebarID)
        #expect(list.space(CustomSpace.allID)?.pins == [localPin, remotePin, computer.pin])
        let hidden = CustomSpace.Member(hub: "away", id: UUID())
        let edits = try #require(desktop.spaceEdits)
        try await edits.edit { try $0.setPinned(true, hidden, in: CustomSpace.allID) }
        try await edits.edit { try $0.arrangePins([localPin, hidden, remotePin, computer.pin], in: CustomSpace.allID) }
        try await desktop.movePin(computer.sidebarID, onto: id, in: .all)
        #expect(list.space(CustomSpace.allID)?.pins == [computer.pin, hidden, localPin, remotePin])
        #expect(desktop.sections(in: desktop.shownSpace).first?.rows.map(\.id) == [computer.sidebarID, id, remoteID])
        try await desktop.setPinned(false, id)
        #expect(desktop.shownSpace.row(row(id, 3, pinned: true)).isPinned == false)
        desktop.choose(.here)
        #expect(desktop.sections(in: desktop.shownSpace).first?.rows.map(\.id) == [id])
        #expect(desktop.sections(in: desktop.shownSpace).first?.title == "Pinned")
        desktop.choose(.all)
        remote.spaceHubs = []
        remote.sections = []
        let saved = SpaceList(file: file, save: AtomicFile.write)
        let reopened = DesktopSource(local: pc, remote: remote, spaceList: saved, defaults: defaults)
        #expect(reopened.shownSpace.pins == [])
        try await reopened.setPinned(true, id)
        #expect(saved.space(CustomSpace.allID)?.pins == [computer.pin, hidden, remotePin, localPin])
        remote.spaceHubs = [SpaceHub(key: "home", name: "Home", rows: [conversation: "new/row"], library: [computer])]
        #expect(reopened.shownSpace.pins == [computer.sidebarID, "new/row", id])
        try await reopened.setPinned(false, computer.sidebarID)
        #expect(saved.space(CustomSpace.allID)?.pins == [hidden, remotePin, localPin])
    }

    @Test func customPinsFollowComputerAssignmentsOnTheRightHubAndIgnoreStaleMoves() async throws {
        let pc = Source(), remote = Source(), conversation = UUID(), bot = UUID()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let list = SpaceList(file: folder.appendingPathComponent("spaces.json"), save: AtomicFile.write)
        let home = LibraryListing(id: UUID(), kind: .computer, title: "Home PC", hub: "home", bots: [bot])
        let work = LibraryListing(id: home.id, kind: .computer, title: "Work PC", hub: "work", bots: [bot])
        remote.sections = [ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        remote.spaceHubs = [SpaceHub(key: "home", name: "Home", rows: [conversation: remoteID], bots: [conversation: [bot]], library: [home]),
                            SpaceHub(key: "work", name: "Work", rows: [:], library: [work])]
        let desktop = DesktopSource(local: pc, remote: remote, spaceList: list, defaults: defaults)
        let space = try list.add(named: "Studio")
        let member = try #require(desktop.shownSpace.member(remoteID))
        try list.setMember(true, member, of: space.id)
        desktop.choose(.custom(space.id))
        try await desktop.setPinned(true, remoteID)
        try await desktop.setPinned(true, home.sidebarID)
        try await desktop.setPinned(true, work.sidebarID)
        #expect(list.space(space.id)?.pins == [member, home.pin])
        let found = DesktopSource.searchSections([], messages: [], in: desktop.shownSpace, search: ConversationSearch("PC"))
        #expect(found.map(\.title) == ["Computers"])
        #expect(found.first?.rows == [home.row(pinned: true)])
        var opened: String?
        let computers = [home, work].map { item in
            PaletteItem.listing(item, bots: item.hub == "home" ? ["Ada"] : []) { opened = $0 }
        }
        #expect(PaletteItem.results(computers, for: "!").count == 2)
        #expect(PaletteItem.results(computers, for: "@").isEmpty)
        PaletteItem.results(computers, for: "!ada").first?.run()
        #expect(opened == home.sidebarID)
        #expect(PaletteItem.conversations(in: found, open: { _ in }).isEmpty)
        try await desktop.movePin(home.sidebarID, onto: remoteID, in: .custom(space.id))
        #expect(list.space(space.id)?.pins == [home.pin, member])
        remote.spaceHubs[0].bots = [:]
        #expect(desktop.shownSpace.pins == [remoteID])
        remote.spaceHubs[0].bots = [conversation: [bot]]
        #expect(desktop.shownSpace.pins == [home.sidebarID, remoteID])
        desktop.choose(.all)
        try await desktop.movePin(remoteID, onto: home.sidebarID, in: .custom(space.id))
        #expect(list.space(space.id)?.pins == [home.pin, member])
        #expect(list.space(CustomSpace.allID)?.pins == [])
    }

    @Test func customSpaceKeepsItsOwnPinsAndResolvesHubConversationsAfterRelaunch() async throws {
        let pc = Source(), hub = Source()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let file = folder.appendingPathComponent("spaces.json")
        let list = SpaceList(file: file, save: AtomicFile.write)
        let desktop = DesktopSource(local: pc, remote: hub, spaceList: list, defaults: defaults)
        let uuid = UUID()
        pc.sections = [ChatSection(title: "Pinned", rows: [row(id, 3, pinned: true)])]
        hub.spaceHubs = [SpaceHub(key: "home", name: "Home", rows: [uuid: remoteID])]
        hub.sections = [ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        let space = try list.add(named: " Friday ")
        let member = try #require(desktop.shownSpace.member(remoteID))
        #expect(member == CustomSpace.Member(hub: "home", id: uuid))
        try list.setMember(true, member, of: space.id)
        try list.setMember(true, try #require(desktop.shownSpace.member(id)), of: space.id)
        desktop.choose(.custom(space.id))
        try await desktop.setPinned(true, remoteID)
        #expect(desktop.sections(in: desktop.shownSpace).flatMap(\.rows).map(\.id) == [remoteID, id])
        #expect(desktop.sections(in: desktop.shownSpace).last?.rows.first?.isPinned == false)
        #expect(desktop.sections.first?.rows.first?.id == id)
        hub.spaceHubs = []
        #expect(desktop.shownSpace.ids == [id])
        hub.spaceHubs = [SpaceHub(key: "home", name: "Home", rows: [uuid: "new/row"])]
        let saved = SpaceList(file: file, save: AtomicFile.write)
        let reopened = DesktopSource(local: pc, remote: hub, spaceList: saved, defaults: defaults)
        #expect(reopened.shownSpace.spaces.shownCustom?.name == "Friday")
        #expect(reopened.shownSpace.pins == ["new/row"])
        try saved.setMember(false, member, of: space.id)
        #expect(reopened.shownSpace.pins == [])
        #expect(reopened.shownSpace.ids == [id])
        try saved.delete(space.id)
        #expect(reopened.shownSpace.spaces.shown == .all)
    }

    @Test func searchFiltersNamesAndMessagesByConversationAndKeepsHitsForOtherSpaces() {
        let names = [ChatSection(title: "Bots", rows: [row(id, 1)]), ChatSection(title: "Groups", rows: [row(remoteID, 2)])]
        let messages = [MessageResult(chat: id, row: row("match/local", 2), messageID: UUID()),
                        MessageResult(chat: remoteID, row: row("match/hub", 1), messageID: UUID())]
        let home = SpaceHub(key: "home", name: "Home", rows: [UUID(): remoteID])
        let space = DesktopSpace(stored: "home", order: HubSpaceOrder(), custom: [], hubs: [home], local: [id])
        let result = DesktopSource.searchSections(names, messages: messages, in: space)
        #expect(result.map(\.title) == ["Groups", "Messages"])
        #expect(result.flatMap(\.rows).map(\.id) == [remoteID, "match/hub"])
        let all = DesktopSource.searchSections(names, messages: messages, in: nil)
        #expect(all.flatMap(\.rows).map(\.id) == [id, remoteID, "match/local", "match/hub"])
    }

    @Test func spaceFiltersTasksAndCountsApprovalsInOtherSpaces() throws {
        let pc = Source(), hub = Source()
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let list = SpaceList(file: FileManager.default.temporaryDirectory.appendingPathComponent(id), save: AtomicFile.write)
        let desktop = DesktopSource(local: pc, remote: hub, spaceList: list, defaults: defaults)
        let uuid = try #require(UUID(uuidString: id))
        pc.sections = [ChatSection(title: "Bots", rows: [row(id, 1)])]
        var approval = row("approval/1", 1)
        approval.work = CustomSpace.Member(hub: "home", id: uuid)
        hub.sections = [ChatSection(title: "Approvals", rows: [approval]), ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        hub.spaceHubs = [SpaceHub(key: "home", name: "Home", rows: [uuid: remoteID]), SpaceHub(key: "work", name: "Work", rows: [:])]
        var localTask = row("task/1", 2)
        localTask.work = CustomSpace.Member(hub: nil, id: uuid)
        pc.tasks = [ListedTask(row: localTask, task: task("Notes", 2).task)]
        desktop.taskFilter = .allOpen
        desktop.choose(.here)
        let here = desktop.sections(in: desktop.shownSpace)
        #expect(here.first?.elsewhere == "1 more in another space")
        #expect(here.flatMap(\.rows).map(\.id) == ["task/1", id])
        desktop.moveHub("home", by: 1)
        #expect(desktop.shownSpace.spaces.choices.map(\.title) == ["All", "This PC", "Work", "Home"])
        desktop.choose(.hub("home"))
        let there = desktop.sections(in: desktop.shownSpace)
        #expect(there.flatMap(\.rows).map(\.id) == ["approval/1", remoteID])
        #expect(there.first?.elsewhere == nil)
        desktop.choose(.all)
        #expect(desktop.sections(in: desktop.shownSpace) == desktop.sections)
    }

    @Test func sidebarCombinesSectionsAndKeepsPins() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        pc.sections = [ChatSection(title: "Bots", rows: [row(id, 1)])]
        hub.sections = [ChatSection(title: "Pinned", rows: [row("hub/pinned", 0, pinned: true)]),
                        ChatSection(title: "Bots", rows: [row(remoteID, 2)])]
        #expect(desktop.sections.map(\.title) == ["Pinned", "Bots"])
        #expect(desktop.sections.flatMap(\.rows).map(\.id) == ["hub/pinned", remoteID, id])
        hub.sections = []
        #expect(desktop.sections == pc.sections)
    }

    /// The sidebar's Tasks section lists the tasks of bots on this PC and on Hubs together, as the "…" menu's choice
    /// says, those waiting on the person first, as the Mac's does; Hidden, or no tasks, shows no section.
    @Test func tasksSectionListsThisPCAndHubTasksAsTheFilterSays() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        pc.sections = [ChatSection(title: "Bots", rows: [row(id, 1)])]
        desktop.taskFilter = .allOpen
        #expect(desktop.sections.map(\.title) == ["Bots"])
        pc.tasks = [task("notes", 3)]
        hub.tasks = [task("plan", 2, waiting: true)]
        #expect(desktop.sections.map(\.title) == ["Tasks", "Bots"])
        #expect(desktop.sections[0].rows.map(\.id) == ["task/plan", "task/notes"])
        desktop.taskFilter = .waitingOnMe
        #expect(desktop.sections[0].rows.map(\.id) == ["task/plan"])
        hub.tasks = []
        #expect(desktop.sections.map(\.title) == ["Bots"])
        desktop.taskFilter = .hidden
        hub.tasks = [task("plan", 2, waiting: true)]
        #expect(desktop.sections.map(\.title) == ["Bots"])
    }

    /// The first five tasks, then Show All with how many there are, and Show Fewer once all are shown, as on the Mac.
    @Test func tasksSectionShowsFiveThenShowAll() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        desktop.taskFilter = .allOpen
        pc.tasks = (1...4).map { task("pc\($0)", Double($0)) }
        hub.tasks = [task("hub", 10)]
        #expect(desktop.sections[0].rows.count == 5)
        #expect(desktop.sections[0].more == nil)
        hub.tasks += [task("hub2", 11), task("hub3", 12)]
        #expect(desktop.sections[0].rows.map(\.id) == ["task/hub3", "task/hub2", "task/hub", "task/pc4", "task/pc3"])
        #expect(desktop.sections[0].more == "Show All 7")
        desktop.showsAllTasks = true
        #expect(desktop.sections[0].rows.count == 7)
        #expect(desktop.sections[0].more == "Show Fewer")
    }

    /// The calls this PC's bots and the Hubs' hold share one Approvals section: this PC's first, then the first five in
    /// all, then Show N More, as on the Mac.
    @Test func heldCallsOfThisPCAndTheHubsShareOneSectionThatFoldsAfterFive() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        pc.sections = [ChatSection(title: "Approvals", rows: (0..<4).map { row("approval/pc\($0)", Double($0)) }),
                       ChatSection(title: "Bots", rows: [row(id, 1)])]
        hub.sections = [ChatSection(title: "Approvals", rows: (0..<3).map { row("approval/hub\($0)", Double($0)) })]
        let section = desktop.sections[0]
        #expect(desktop.sections.filter { $0.title == "Approvals" }.count == 1)
        #expect(section.rows.map(\.id) == ["approval/pc0", "approval/pc1", "approval/pc2", "approval/pc3", "approval/hub0"])
        #expect(section.more == "Show 2 More")
        desktop.showsAllApprovals = true
        #expect(desktop.sections[0].rows.count == 7)
        #expect(desktop.sections[0].more == "Show Less")
        hub.sections = []
        desktop.showsAllApprovals = false
        #expect(desktop.sections[0].rows.count == 4)
        #expect(desktop.sections[0].more == nil)
    }

    @Test func forwardsBothSourcesWithoutSwallowingNotifications() {
        let pc = Source(), hub = Source()
        let desktop = DesktopSource(local: pc, remote: hub)
        var events: [String] = []
        desktop.onReply = { events.append($0.chat) }
        desktop.changed = { events.append("refresh") }
        pc.onReply?(Reply(chat: id, title: "", author: "", body: ""))
        hub.onReply?(Reply(chat: remoteID, title: "", author: "", body: ""))
        pc.changed?()
        hub.changed?()
        #expect(events == [id, remoteID, "refresh", "refresh"])
        desktop.isOnScreen = false
        #expect(!pc.isOnScreen && !hub.isOnScreen)
        #expect(desktop.unreadCount == 2)
    }

    private func task(_ name: String, _ date: TimeInterval, waiting: Bool = false) -> ListedTask {
        ListedTask(row: row("task/" + name, date), task: LinkTask(id: UUID(), title: name, state: waiting ? .waiting : .open,
                                                                  waitingOn: waiting ? .you : nil, conversationID: UUID(),
                                                                  updatedAt: Date(timeIntervalSince1970: date)))
    }

    private func row(_ id: String, _ date: TimeInterval, pinned: Bool = false) -> ChatRow {
        ChatRow(id: id, title: "Bot", lastActivity: Date(timeIntervalSince1970: date), picture: .person("X"),
                isUnread: false, isWorking: false, isPinned: pinned, isArchived: false, isOwned: true, tip: "")
    }
}

@MainActor private final class Source: ChatSource {
    var changed: (() -> Void)?
    var onReply: ((Reply) -> Void)?
    var sections: [ChatSection] = []
    var tasks: [ListedTask] = []
    var archived: [ChatRow] = []
    var isOnScreen = true
    var selected: String?
    var sent: [String] = []
    var lastVoice: LinkVoice?
    var hasHubs = false
    var spaceHubs: [SpaceHub] = []
    var pinHubs: [String: Bool] = [:]
    var firstPins: [CustomSpace.Member] = []
    var listedChatIDs: Set<String> { Set(sections.flatMap(\.rows).map(\.id)) }
    var emptyState = (title: "", detail: "")
    let canOrganize = true
    let reactions: [String] = []
    let unreadCount = 1
    func show(_ id: String?) { selected = id }
    var lastSend: (text: String, files: [URL], interrupt: Bool)?
    var unavailable: String?
    var body = "Duplicate text"
    func send(_ text: String, files: [URL], recording: VoiceUpload?, to id: String, interrupt: Bool) async throws {
        lastVoice = recording?.voice
        sent.append(id)
        lastSend = (text, files, interrupt)
    }
    var shared: [String] = []
    func share(_ items: [(name: String, content: ShareContent)], in id: String, answering request: UUID?, note: String?,
               for expiry: LinkShare.Expiry) async throws { shared.append(id) }
    func endShare(_ share: UUID, in id: String) async throws { shared.append(id) }
    var loadingHistory = false
    var history: [UUID] = []
    var pages: [[UUID]] = []
    var requests = 0
    var onPage: (() -> Void)?
    var pageError: URLError?
    func chat(_ id: String) -> ShownChat? {
        guard listedChatIDs.contains(id) else { return nil }
        let messages = history.map { messageID in
            ShownMessage(id: messageID, author: "Bot", picture: .person("B"), createdAt: Date(), body: body,
                         isNotice: false, isMine: false, attachments: [], reactions: [], delivery: nil,
                         canReact: false, canTryAgain: false, canDiscard: false)
        }
        return ShownChat(id: id, title: "Bot", detail: "", status: nil, unavailable: unavailable, messages: messages,
                         hasEarlier: !pages.isEmpty, isWorking: false, canStop: false, loadingHistory: loadingHistory)
    }
    func loadEarlier(_ id: String) async throws {
        requests += 1
        onPage?()
        if let pageError { throw pageError }
        history.insert(contentsOf: pages.removeFirst(), at: 0)
    }
    func tryAgain(_ message: UUID, in id: String) async {}
    func discard(_ message: UUID, in id: String) {}
    func stop(_ id: String) async throws {}
    func setReaction(_ emoji: String, present: Bool, on message: UUID, in id: String, part: ReactionPart?) async throws {}
    func file(of attachment: ShownAttachment, in id: String) async throws -> URL { throw CocoaError(.fileNoSuchFile) }
    func setPinned(_ pinned: Bool, _ id: String) async throws {}
    func setArchived(_ archived: Bool, _ id: String) async throws {}
    func markRead(_ id: String) {}
    func retry(_ id: String) {}
    var candidates: [MentionCandidate] = []
    func mentions(in id: String) -> [MentionCandidate] { candidates }
}
