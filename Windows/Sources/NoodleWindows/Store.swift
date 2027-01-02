// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubCore
import HubLink
import NoodleCore
import NoodleRuntime
import ProductIdentity

/// A Noodle store folder read directly through NoodleCore, for development and scenarios: used only when NOODLE_DATA
/// names one. The person's messages are saved to it; no bot runs here, so nothing is woken by them.
@MainActor final class StoreSource: ChatSource {
    private lazy var positions = TranscriptPositionStore(fileURL: folder.appendingPathComponent("scroll-positions.json"))
    func readingPosition(_ id: String) -> (TranscriptPositionStore, UUID)? {
        UUID(uuidString: id).map { (positions, $0) }
    }
    let folder: URL
    let runtime: LocalRuntime?
    private let repository: WorkspaceRepository
    var changed: (() -> Void)?
    private var store: Store?
    /// The store being read again, while it is, and whether a change came meanwhile that it may have missed.
    private var reading: Task<Void, Never>?
    private var readsAgain = false
    /// Whether a failed read is to be tried again, once, shortly after.
    private var retrying = false
    /// The bots last set aside because they could not be read, as logged.
    private var setAside: [SetAsideAgent] = []
    private var problem: String?
    /// This PC's bots as the Hub lists them, and the conversations whose bot is working, read with the store.
    private var bots: [LinkBot] = []
    private var working: Set<UUID> = []
    /// The conversations with bots' replies the person has not read, read with the store.
    private var unreadIDs: Set<UUID> = []
    /// Each conversation's newest bot reply when last read, so a refresh announces only those after it. Kept for a
    /// conversation the list no longer shows, so one shown again does not announce its replies again.
    private var announced: [UUID: Date] = [:]
    /// When the window first read the workspace: replies from before it are never announced. Nil until then.
    private var announcingSince: Date?
    /// The conversation on screen, which is read as replies come while the window is in front.
    private var shown: String?
    /// Each conversation's oldest message shown, once earlier ones were asked for.
    private var firstShown: [UUID: UUID] = [:]

    /// The folder NOODLE_DATA names, if it names one.
    static var folder: URL? {
        guard let data = ProcessInfo.processInfo.environment["NOODLE_DATA"], !data.isEmpty else { return nil }
        return URL(fileURLWithPath: data, isDirectory: true)
    }

    init(folder: URL, runtime: LocalRuntime? = nil) {
        self.folder = folder
        self.runtime = runtime
        repository = runtime?.repository ?? WorkspaceRepository(rootURL: folder)
        // Read here, so the window opens with the conversations.
        let conversations = (try? repository.loadConversations()) ?? []
        let bots = runtime?.bots(among: (try? repository.loadAgents()) ?? [], conversations: conversations) ?? []
        apply(Result { try Store(repository: repository, pinnedIDs: runtime?.pinnedConversations(among: conversations)) }, bots: bots)
        runtime?.hub.onChange = { [weak self] _, _ in self?.refresh() }
    }

    /// Reads the store again and then tells the window. Every conversation's messages are read, so off the main thread,
    /// where the window would stop answering meanwhile; changes that come during a read, such as the runtime's for every
    /// conversation as it starts, are read together once it is done.
    func refresh() {
        guard reading == nil else {
            readsAgain = true
            return
        }
        reading = Task { [weak self] in
            repeat {
                self?.readsAgain = false
                await self?.readInBackground()
            } while self?.readsAgain == true
            self?.reading = nil
        }
    }

    private func readInBackground() async {
        let repository = repository
        // A read that fails here fails for the store as well, which says so.
        let (agents, conversations) = await Task.detached(priority: .userInitiated) {
            ((try? repository.loadAgents()) ?? [], (try? repository.loadConversations()) ?? [])
        }.value
        let bots = runtime?.bots(among: agents, conversations: conversations) ?? [], pinned = runtime?.pinnedConversations(among: conversations)
        apply(await Task.detached(priority: .userInitiated) { Result { try Store(repository: repository, pinnedIDs: pinned) } }.value,
              bots: bots)
        changed?()
    }

    private func apply(_ read: Result<Store, Error>, bots: [LinkBot]) {
        self.bots = bots
        do {
            let store = try read.get()
            self.store = store
            working = LocalRuntime.working(among: bots)
            if let runtime {
                // Read now rather than with the store: a call decided while the store was read must not come back as new.
                let approvals = runtime.approvals
                approvals.reload(Dictionary(uniqueKeysWithValues: store.agents.map { ($0.id, approvals.load($0.id)) }))
                unreadIDs = Set(store.conversations.filter { runtime.hub.unread(in: $0.id, among: store.messages(in: $0)) > 0 }.map(\.id))
                announce(in: store, through: runtime)
            } else {
                unreadIDs = store.unread
            }
            problem = nil
            retrying = false
            if store.setAside != setAside {
                setAside = store.setAside
                for agent in setAside {
                    StoreSource.log.warning("Set aside \(agent.displayName ?? agent.id?.uuidString ?? "a bot", privacy: .public): \(agent.message, privacy: .public)")
                }
            }
        } catch {
            // A read can fail while files are being replaced, as Decline All replaces several in a row: the sidebar keeps
            // what it showed and reads again shortly after. Only a store never read shows the problem.
            StoreSource.log.error("The workspace could not be read: \(String(describing: error), privacy: .public)")
            guard store != nil else { problem = "\(error)"; return }
            guard !retrying else { return }
            retrying = true
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.refresh()
            }
        }
    }

    private static let log = ProductLog(.app, .lifecycle)

    /// Tells the window of each bot reply that came since the last read and should notify the person.
    private func announce(in store: Store, through runtime: LocalRuntime) {
        let start = announcingSince ?? Date()
        defer { announcingSince = start }
        for conversation in store.conversations {
            let replies = store.messages(in: conversation).filter { if case .agent = $0.author { true } else { false } }
            let since = max(announced[conversation.id] ?? .distantPast, start)
            if let newest = replies.last?.createdAt { announced[conversation.id] = max(newest, announced[conversation.id] ?? newest) }
            guard announcingSince != nil else { continue }
            for reply in replies where reply.createdAt > since && runtime.notifies(reply.body, in: conversation) {
                onReply?(Reply(chat: conversation.id.uuidString, title: conversation.title(among: store.agents),
                               author: store.authorName(reply.author), body: MarkdownPlainText.convert(reply.body)))
            }
        }
        markShownRead()
    }

    private func markShownRead() {
        guard isOnScreen, let shown else { return }
        markRead(shown)
    }

    var firstPins: [CustomSpace.Member] {
        store?.pinOrder.map { CustomSpace.Member(hub: nil, id: $0) } ?? []
    }

    /// The calls this PC's bots hold for approval, one bot's calls to one tool together, then pinned, bots and groups.
    var sections: [ChatSection] {
        guard let store else { return [] }
        let detail = ConversationRowDetail.shown
        return [ChatSection(title: "Approvals", rows: approvalRows(in: store))].filter { !$0.rows.isEmpty }
            + [("Pinned", store.pinned), ("Bots", store.bots), ("Groups", store.groups)].filter { !$0.1.isEmpty }.map { title, list in
                ChatSection(title: title, rows: list.map { row($0, in: store, detail: detail) })
            }
    }

    /// A held call as the Mac's row shows it: the tool, then the first value it is given, and under it the bot and tool.
    private func approvalRows(in store: Store) -> [ChatRow] {
        guard let runtime else { return [] }
        return runtime.approvals.groups(store.agents).flatMap { group in
            group.approvals.map { approval in
                let argument = approval.inputLines.first.map { MarkdownPlainText.convert($0.value) } ?? ""
                return ChatRow(id: HubSource.approvalID(approval.id), title: argument.isEmpty ? approval.tool : "\(approval.tool) \(argument)",
                               lastActivity: approval.createdAt, picture: store.picture(of: .agent(group.agent.id)), isUnread: true,
                               isWorking: false, isPinned: false, isArchived: false, isOwned: true,
                               tip: MarkdownPlainText.convert(approval.reason), detail: "\(group.agent.displayName) · \(approval.providerTitle)",
                               work: approval.conversationID(in: store.conversations + store.archived, agentID: group.agent.id)
                                   .map { CustomSpace.Member(hub: nil, id: $0) })
            }
        }
    }

    /// The held call a sidebar row stands for, with its bot and the calls listed with it, if it is one of this PC's.
    func held(_ id: String) -> (group: AgentApprovalGroup, approval: AgentApproval)? {
        guard let runtime, let store else { return nil }
        for group in runtime.approvals.groups(store.agents) {
            if let approval = group.approvals.first(where: { HubSource.approvalID($0.id) == id }) { return (group, approval) }
        }
        return nil
    }

    /// Every call the sidebar lists of this PC's bots, for Approve All and Decline All.
    var allHeld: [(agent: AgentRecord, approval: AgentApproval)] {
        guard let runtime, let store else { return [] }
        return runtime.approvals.pending(store.agents)
    }

    /// The conversation a held call was asked in.
    func conversation(of approval: AgentApproval, agentID: UUID) -> String? {
        guard let store else { return nil }
        return approval.conversationID(in: store.conversations + store.archived, agentID: agentID)?.uuidString
    }

    /// The open tasks of the bots on this PC.
    var tasks: [ListedTask] {
        bots.filter { $0.archivedAt == nil }.flatMap { bot in bot.tasks.map { ListedTask($0, of: bot) } }
    }

    func forwardTargets(leaving id: String) -> [ChatRow] {
        guard runtime != nil, let store else { return [] }
        return sections.flatMap(\.rows).filter { row in
            guard row.id != id, let chat = UUID(uuidString: row.id).flatMap(store.conversation(withID:)) else { return false }
            return store.composerUnavailableReason(for: chat) == nil
        }
    }

    let hasHubs = false
    /// Include pinned groups, regardless of which space the window is showing.
    func profileDate(_ id: UUID) -> Date? {
        guard let store, let chat = store.conversations.first(where: { $0.id == id }),
              chat.kind == .group, chat.keptOn == nil else { return nil }
        return store.lastMessageDate(of: chat)
    }

    var listedChatIDs: Set<String> { Set(store?.conversations.map { $0.id.uuidString } ?? []) }

    func sections(matching text: String) -> [ChatSection] {
        guard let store, let search = ConversationSearch(text) else { return [] }
        let candidates = store.conversations.map { chat in
            ConversationSearch.Candidate(id: chat.id, isGroup: chat.kind == .group,
                                         name: chat.title(among: store.agents), about: store.about(chat) ?? "",
                                         members: chat.shownParticipants(among: store.agents).map(\.displayName))
        }
        let found = search.sections(candidates)
        return [("Bots", found.bots), ("Groups", found.groups)].filter { !$0.1.isEmpty }.map { title, ids in
            ChatSection(title: title, rows: ids.compactMap(store.conversation(withID:)).map { row($0, in: store) })
        }
    }

    func messages(matching text: String) async -> [MessageResult] {
        guard let runtime, let store else { return [] }
        let matches = try? await runtime.hub.searchMessages(LinkMessageSearch(term: text), for: runtime.owner)
        return (matches ?? []).compactMap { match in
            guard let chat = store.conversation(withID: match.conversationID) else { return nil }
            let result = ChatRow(id: "match/local/\(match.messageID)", title: match.snippet,
                                 lastActivity: match.createdAt, picture: store.picture(of: chat),
                                 isUnread: false, isWorking: false, isPinned: false, isArchived: false,
                                 isOwned: true, tip: chat.title(among: store.agents))
            return MessageResult(chat: chat.id.uuidString, row: result, messageID: match.messageID)
        }
    }

    private func row(_ conversation: BotConversation, in store: Store, detail: ConversationRowDetail = .shown) -> ChatRow {
        let members = conversation.participantIDs.compactMap(store.agent)
        let isArchived = store.archived.contains { $0.id == conversation.id }
        return ChatRow(id: conversation.id.uuidString, title: conversation.title(among: members),
                       lastActivity: store.lastMessageDate(of: conversation), picture: store.picture(of: conversation),
                       isUnread: !isArchived && unreadIDs.contains(conversation.id), isWorking: working.contains(conversation.id),
                       isPinned: store.pinned.contains { $0.id == conversation.id }, isArchived: isArchived, isOwned: true,
                       tip: [store.about(conversation), store.statusText(of: conversation)].compactMap { $0 }.joined(separator: "\n"),
                       detail: store.line(for: conversation, detail: detail),
                       pause: runtime?.pause(of: conversation, among: members, namingSuspended: false),
                       suspendedIndefinitely: SuspendedChats.allSuspended(members, expected: conversation.participantIDs.count,
                           archived: { $0.archivedAt != nil }, indefinitely: \.isSuspendedIndefinitely))
    }

    var emptyState: (title: String, detail: String) {
        if let problem { return ("Noodle could not read its store at \(folder.path).", problem) }
        return ("No Bots", "The bots of the store at \(folder.path) appear here.")
    }

    func toolHost(in id: String) -> (any ToolRequestHost)? { runtime }

    func chat(_ id: String) -> ShownChat? {
        guard let store, let conversation = UUID(uuidString: id).flatMap(store.conversation(withID:)) else { return nil }
        let all = store.messages(in: conversation)
        let first = TranscriptPaging.firstShown(in: all, firstShownID: firstShown[conversation.id], reading: positions.viewport(for: conversation.id).messageID)
        let messages = all.dropFirst(first).map { message in
            ShownMessage(id: message.id, author: store.authorName(message.author), picture: store.picture(of: message.author),
                         createdAt: message.createdAt, body: message.body, isNotice: message.author == .system,
                         isMine: message.author == .user,
                         attachments: store.attachments(of: message).map { attachment in
                             ShownAttachment(id: attachment.id, message: message.id, filename: attachment.originalFilename,
                                             mediaType: attachment.mediaType, byteCount: Int(attachment.byteCount), url: attachment.url,
                                             title: attachment.card?.title,
                                             annotation: attachment.annotation.map {
                                                 .init(source: $0.sourceFilename, quote: $0.quote, comment: $0.comment, message: $0.sourceMessageID)
                                             },
                                             voice: attachment.voice.map { .init(transcript: $0.transcript, duration: $0.duration, waveform: $0.waveform) })
                         },
                         reactions: message.reactionGroups.map { group in
                             ShownReaction(emoji: group.emoji, count: group.reactions.count, isMine: group.isMine,
                                           names: group.reactions.map { store.authorName($0.author) }.joined(separator: ", "), part: group.part)
                         },
                         delivery: message.author == .user ? message.delivery.title : nil,
                         canReact: runtime != nil && message.author != .system,
                         canTryAgain: false, canDiscard: false,
                         authorChat: { if case .agent(let agent) = message.author { store.chat(of: agent) } else { nil } }(),
                         share: message.share.map { id in ShownShare(share: runtime?.shares(in: conversation.id).first { $0.id == id }) },
                         toolRequest: message.toolRequest.map { ShownToolRequest(LinkToolRequest($0), bots: bots) },
                         canKeepLonger: message.author == .system && runtime != nil && conversation.kind == .group
                            && conversation.keptOn == nil && conversation.archivedAt == nil && conversation.archiveAt != nil
                            && conversation.archiveWarningID == message.id)
        }
        var chat = ShownChat(id: id, title: conversation.title(among: store.agents), detail: store.detail(of: conversation) ?? "",
                             status: store.statusLine(of: conversation).map { ShownChat.Status(line: $0.line, isStale: $0.isStale) },
                             unavailable: store.composerUnavailableReason(for: conversation), messages: Array(messages), hasEarlier: first > 0,
                             isWorking: working.contains(conversation.id), canStop: working.contains(conversation.id))
        chat.pause = runtime?.pause(of: conversation, among: store.agents)
        chat.canSharePrivately = runtime != nil && conversation.kind == .direct && conversation.guest == nil
        chat.mentionable = conversation.participants(among: store.agents).compactMap { agent in
            store.chat(of: agent.id).map { ShownMention(bot: agent.id, name: agent.displayName, chat: $0) }
        }
        chat.background = runtime.flatMap { ShownBackground($0.hub.background(of: conversation.id), picture: $0.backgroundPicture(of: conversation.id)) }
        return chat
    }

    func show(_ id: String?) {
        shown = id
        markShownRead()
    }

    var isOnScreen = true {
        didSet { if isOnScreen && !oldValue { markShownRead() } }
    }

    func loadEarlier(_ id: String) async throws {
        guard let store, let conversation = UUID(uuidString: id).flatMap(store.conversation(withID:)) else { return }
        let all = store.messages(in: conversation)
        let first = TranscriptPaging.firstShown(in: all, firstShownID: firstShown[conversation.id], reading: positions.viewport(for: conversation.id).messageID)
        firstShown[conversation.id] = TranscriptPaging.pageBefore(first, in: all)
        changed?()
    }

    /// Saves the message, then reads the store again, which can move its conversation up the list.
    func send(_ text: String, files: [URL], recording: VoiceUpload?, to id: String, interrupt: Bool) async throws {
        guard let store, let conversation = UUID(uuidString: id).flatMap(store.conversation(withID:)) else {
            throw LinkError("This conversation is no longer available.")
        }
        if let runtime {
            try runtime.send(text, files: files, recording: recording, to: conversation.id, interrupt: interrupt)
        } else if let recording {
            try LocalRuntime.withAttachments(files, recording: recording, in: conversation.id, repository: repository) { attachments in
                try PersonMessage.send("", files: attachments, voice: attachments.last?.voice, to: conversation,
                                       members: [], runtime: nil, repository: repository)
            }
        } else {
            guard files.isEmpty else { throw CocoaError(.featureUnsupported) }
            _ = try store.send(text, to: conversation)
        }
        refresh()
    }

    func share(_ items: [(name: String, content: ShareContent)], in id: String, answering request: UUID?, note: String?,
               for expiry: LinkShare.Expiry) async throws {
        guard let runtime, let conversation = UUID(uuidString: id) else { throw CocoaError(.featureUnsupported) }
        try await runtime.share(items, in: conversation, answering: request, note: note, for: expiry)
        refresh()
    }

    func endShare(_ share: UUID, in id: String) async throws {
        guard let runtime, let conversation = UUID(uuidString: id) else { throw CocoaError(.featureUnsupported) }
        try runtime.endShare(share, in: conversation)
        refresh()
    }

    var reactions: [String] { runtime == nil ? [] : ReactionGroup.choices.flatMap { $0 } }

    // What a store read directly does not do: nothing goes undelivered.
    func tryAgain(_ message: UUID, in id: String) async {}
    func discard(_ message: UUID, in id: String) {}

    var archived: [ChatRow] {
        guard let store else { return [] }
        return store.archived.map { row($0, in: store) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Bots run here are pinned and archived here; a store read directly is not reorganized.
    var canOrganize: Bool { runtime != nil }

    func setPinned(_ pinned: Bool, _ id: String) async throws {
        guard let runtime, let conversation = UUID(uuidString: id) else { return }
        try runtime.setPinned(pinned, conversation: conversation)
        refresh()
    }

    func setArchived(_ archived: Bool, _ id: String) async throws {
        guard let runtime, let conversation = UUID(uuidString: id) else { return }
        try runtime.setArchived(archived, conversation: conversation)
        refresh()
    }
    var unreadCount: Int { unreadIDs.count }
    var onReply: ((Reply) -> Void)?
    func mentions(in id: String) -> [MentionCandidate] {
        guard let store else { return [] }
        let chat = UUID(uuidString: id).flatMap(store.conversation(withID:))
        return store.agents.filter { $0.archivedAt == nil }.map { agent in
            MentionCandidate(name: agent.displayName, summary: agent.publicDescription,
                             participant: chat?.participantIDs.contains(agent.id) == true)
        }
    }
    func retry(_ id: String) {}
    func markRead(_ id: String) {
        guard let runtime, let store, let conversation = UUID(uuidString: id).flatMap(store.conversation(withID:)),
              unreadIDs.contains(conversation.id), let last = store.messages(in: conversation).last else { return }
        try? runtime.markRead(conversation.id, upTo: last.id)
    }

    func keepLonger(_ schedule: LinkGroupArchiveSchedule, warning: UUID, in id: String) async throws {
        guard let runtime, let group = runtime.groups.first(where: { $0.id.uuidString == id }) else {
            throw LinkError("This group is unavailable.")
        }
        try await runtime.updateGroup(group, to: group.extending(warning: warning, schedule: schedule))
        refresh()
    }

    func setReaction(_ emoji: String, present: Bool, on message: UUID, in id: String, part: ReactionPart? = nil) async throws {
        guard let runtime, let conversation = UUID(uuidString: id) else { return }
        try runtime.react(emoji, present: present, on: message, in: conversation, part: part)
        refresh()
    }

    func stop(_ id: String) async throws {
        guard let runtime, let conversation = UUID(uuidString: id) else { return }
        try runtime.stop(conversation)
        refresh()
    }

    func file(of attachment: ShownAttachment, in id: String) async throws -> URL {
        guard let store, let file = store.file(ofAttachment: attachment.id) else { throw CocoaError(.fileNoSuchFile) }
        return file
    }
}

/// What a store folder holds, read once through NoodleCore.
struct Store: Sendable {
    let repository: WorkspaceRepository
    let agents: [AgentRecord]
    /// Bots whose folders could not be read, so they are not listed.
    let setAside: [SetAsideAgent]
    /// Keep archived and temporarily unavailable pins when All first saves its own order.
    let pinOrder: [UUID]
    /// The sidebar's sections, ordered as the Mac app orders them by default.
    let pinned: [BotConversation], bots: [BotConversation], groups: [BotConversation]
    /// Archived bots' conversations and archived groups, listed apart.
    let archived: [BotConversation]
    let unread: Set<UUID>
    /// Built with the snapshot, away from the UI thread on refresh.
    private let agentsByID: [UUID: AgentRecord]
    private let directChat: [UUID: String]
    private let messagesByConversation: [UUID: [ChatMessage]]
    private let attachmentsByID: [UUID: ConversationAttachment]

    /// `pinnedIDs`, in order, when pins are kept elsewhere than in the store, as the runtime here keeps them.
    init(repository: WorkspaceRepository, pinnedIDs: [UUID]? = nil) throws {
        self.repository = repository
        let (agents, setAside) = try repository.loadAgentsSettingAside()
        self.agents = agents
        self.setAside = setAside
        let unread = try repository.loadUnreadConversationIDs()
        self.unread = unread
        let all = try repository.loadConversations().filter(\.isShownHere)
        let shown = all.filter { !$0.isArchived(among: agents) }
        archived = all.filter { $0.isArchived(among: agents) }
        let messages = Dictionary(uniqueKeysWithValues: all.map { ($0.id, (try? repository.loadMessages(conversationID: $0.id)) ?? []) })
        messagesByConversation = messages
        attachmentsByID = Dictionary(all.flatMap { (try? repository.loadAttachments(conversationID: $0.id)) ?? [] }.map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
        pinOrder = try pinnedIDs ?? repository.loadPinnedConversationIDs()
        let sections = ConversationOrder.standard.sections(shown, pinned: pinOrder,
                                                           lastActivity: { $0.lastMessageDate(in: messages[$0.id] ?? []) },
                                                           isUnread: { unread.contains($0.id) })
        pinned = sections.pinned
        bots = sections.rest.filter { $0.kind == .direct }
        groups = sections.rest.filter { $0.kind == .group }
        agentsByID = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        directChat = Dictionary((pinned + bots + archived).compactMap { chat -> (UUID, String)? in
            guard chat.kind == .direct, chat.participantIDs.count == 1, let id = chat.participantIDs.first else { return nil }
            return (id, chat.id.uuidString)
        }, uniquingKeysWith: { first, _ in first })
    }

    var conversations: [BotConversation] { pinned + bots + groups }

    func conversation(withID id: UUID) -> BotConversation? {
        conversations.first { $0.id == id } ?? archived.first { $0.id == id }
    }

    func agent(_ id: UUID) -> AgentRecord? { agentsByID[id] }

    /// The bot's own conversation, by the ID the sidebar knows it by.
    func chat(of agent: UUID) -> String? {
        directChat[agent]
    }

    func messages(in conversation: BotConversation) -> [ChatMessage] { messagesByConversation[conversation.id] ?? [] }

    /// A message's attachments still in the store, in the order it lists them.
    func attachments(of message: ChatMessage) -> [ConversationAttachment] { message.attachments.compactMap { attachmentsByID[$0] } }

    func file(ofAttachment id: UUID) -> URL? { attachmentsByID[id].map(repository.attachmentFileURL) }

    func lastMessageDate(of conversation: BotConversation) -> Date { conversation.lastMessageDate(in: messages(in: conversation)) }

    func picture(of conversation: BotConversation) -> Picture {
        guard conversation.kind == .direct else { return .group(conversation.id) }
        return conversation.participantIDs.lazy.compactMap(agent).first.map { picture($0) } ?? .person(conversation.title(among: agents))
    }

    func picture(of author: MessageAuthor) -> Picture {
        if case .agent(let id) = author, let agent = agent(id) { return picture(agent) }
        return .person(authorName(author))
    }

    private func picture(_ agent: AgentRecord) -> Picture {
        .bot(id: agent.id, symbol: agent.avatarSymbolName, colour: agent.avatarColorIndex ?? agent.accentSeed, image: agent.avatarImageData)
    }

    /// A tooltip only needs the text. Read the heartbeat setting for the
    /// stale indicator in the open chat, once instead of for every row.
    func statusText(of conversation: BotConversation) -> String? {
        guard conversation.kind == .direct, let bot = conversation.participantIDs.lazy.compactMap(agent).first,
              let status = bot.status, !status.isEmpty else { return nil }
        return bot.statusSetAt.map { "\(status) \u{00B7} set \($0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))" } ?? status
    }

    /// A direct conversation's bot status and when it was set, stale once older than the bot's heartbeat.
    func statusLine(of conversation: BotConversation, now: Date = Date()) -> (line: String, isStale: Bool)? {
        guard let line = statusText(of: conversation),
              let bot = conversation.participantIDs.lazy.compactMap(agent).first else { return nil }
        let heartbeat = TimeInterval(AgentHeartbeatConfiguration.load(from: .standard).intervalMinutes * 60)
        return (line, bot.isStatusStale(at: now, after: heartbeat))
    }

    /// The line under the conversation's name in the sidebar, as the Mac decides it.
    func line(for conversation: BotConversation, detail: ConversationRowDetail = .shown) -> String {
        let messages = messages(in: conversation)
        return detail.line(for: conversation,
                           agent: conversation.kind == .direct ? conversation.participantIDs.lazy.compactMap(agent).first : nil,
                           messages: messages, latestMessage: ConversationRowDetail.latestMessage(in: messages))
    }

    /// What the bot or group is for.
    func about(_ conversation: BotConversation) -> String? {
        conversation.kind == .direct ? conversation.participantIDs.lazy.compactMap(agent).first?.publicDescription : conversation.publicDescription
    }

    /// What the bot is for, or which bots are in the group.
    func detail(of conversation: BotConversation) -> String? {
        conversation.kind == .direct
            ? conversation.participantIDs.lazy.compactMap(agent).first?.publicDescription
            : conversation.shownParticipants(among: agents).map(\.displayName).joined(separator: ", ")
    }

    func composerUnavailableReason(for conversation: BotConversation) -> String? {
        ComposerAvailability.unavailableReason(for: conversation, members: conversation.participants(among: agents), member: "bot")
    }

    /// Saves the person's message to the conversation, as the Mac sends it, with no bot to wake.
    @MainActor func send(_ text: String, to conversation: BotConversation) throws -> ChatMessage {
        try PersonMessage.send(text, to: conversation, members: conversation.participants(among: agents), runtime: nil,
                               repository: repository)
    }

    func authorName(_ author: MessageAuthor) -> String {
        switch author {
        case .user: "You"
        case .agent(let id): agent(id)?.displayName ?? "Bot"
        case .system: "Noodle"
        }
    }
}
