// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleCore
import NoodleRuntime

/// Where the window's bots, groups and messages come from: a Hub this PC joined, or for development a store folder
/// read directly. Each source maps its shared model onto the few values the window draws, so the views hold no
/// business logic and draw either the same way.
@MainActor protocol ChatSource: AnyObject {
    /// Called after anything the window shows changed.
    var changed: (() -> Void)? { get set }
    /// The sidebar's sections, top to bottom.
    var sections: [ChatSection] { get }
    /// The open tasks of its bots, in no particular order.
    var tasks: [ListedTask] { get }
    /// Conversations eligible for search hits, without loading their transcripts.
    var listedChatIDs: Set<String> { get }
    var hasHubs: Bool { get }
    var spaceHubs: [SpaceHub] { get }
    var pinHubs: [String: Bool] { get }
    var firstPins: [CustomSpace.Member] { get }
    func chat(_ id: String) -> ShownChat?
    func readingPosition(_ id: String) -> (TranscriptPositionStore, UUID)?
    /// What the window says while there is no bot or group to show.
    var emptyState: (title: String, detail: String) { get }
    /// The conversation on screen, which loads first and is marked read as it comes while `isOnScreen`.
    func show(_ id: String?)
    /// Whether the window is in the foreground, so what it shows is being read.
    var isOnScreen: Bool { get set }
    func loadEarlier(_ id: String) async throws
    /// Sends words and files; `interrupt` ends the bot's turn so it reads them at once.
    func send(_ text: String, files: [URL], recording: VoiceUpload?, to id: String, interrupt: Bool) async throws
    /// Shares files and secrets with the conversation's bot privately, or answers its request.
    func share(_ items: [(name: String, content: ShareContent)], in id: String, answering request: UUID?, note: String?,
               for expiry: LinkShare.Expiry) async throws
    func toolHost(in id: String) -> (any ToolRequestHost)?
    /// Declines the bot's request, or removes what was shared with it.
    func endShare(_ share: UUID, in id: String) async throws
    /// Tries a message that was not delivered again, or takes it back.
    func tryAgain(_ message: UUID, in id: String) async
    func discard(_ message: UUID, in id: String)
    /// Ends the turn the conversation's bot is working on.
    func stop(_ id: String) async throws
    /// The reactions offered on a message; none where they cannot be changed.
    var reactions: [String] { get }
    /// Adds the person's reaction, or takes it back.
    func keepLonger(_ schedule: LinkGroupArchiveSchedule, warning: UUID, in id: String) async throws
    func setReaction(_ emoji: String, present: Bool, on message: UUID, in id: String, part: ReactionPart?) async throws
    /// A local copy of the attachment, fetched first if need be.
    func file(of attachment: ShownAttachment, in id: String) async throws -> URL
    /// A picture of a file that is not one itself, such as a document's first page, without fetching the file; nil without one.
    func thumbnail(of attachment: ShownAttachment, in id: String) async -> URL?
    /// Archived bots and groups, listed apart.
    var archived: [ChatRow] { get }
    /// Whether bots and groups can be pinned and archived here.
    var canOrganize: Bool { get }
    func setPinned(_ pinned: Bool, _ id: String) async throws
    func setArchived(_ archived: Bool, _ id: String) async throws
    /// How many bots and groups have unread replies.
    var unreadCount: Int { get }
    /// Marks the conversation read, as when a window showing it comes to the front.
    func markRead(_ id: String)
    /// Tries reaching the conversation's Hub again now.
    func retry(_ id: String)
    /// Local or joined bots whose names the composer can complete.
    func mentions(in id: String) -> [MentionCandidate]
    /// Called with each reply that should notify the person, as it arrives.
    var onReply: ((Reply) -> Void)? { get set }
}

/// A matching message and the conversation it opens.
struct MessageResult {
    let chat: String
    let row: ChatRow
    let messageID: UUID
}

extension ChatSource {
    func keepLonger(_ schedule: LinkGroupArchiveSchedule, warning: UUID, in id: String) async throws {
        throw LinkError("This conversation is unavailable.")
    }

    func toolHost(in id: String) -> (any ToolRequestHost)? { nil }

    func send(_ text: String, files: [URL], to id: String, interrupt: Bool) async throws {
        try await send(text, files: files, recording: nil, to: id, interrupt: interrupt)
    }

    /// Check again when the person clicks. The bot can answer, or be archived, while the menu is open.
    func poke(_ id: String) async throws {
        guard chat(id)?.canPoke == true else { return }
        try await send(Poke.message, files: [], to: id, interrupt: false)
    }

    var spaceHubs: [SpaceHub] { [] }
    var pinHubs: [String: Bool] { [:] }
    var firstPins: [CustomSpace.Member] { [] }
    func readingPosition(_ id: String) -> (TranscriptPositionStore, UUID)? { nil }
    func thumbnail(of attachment: ShownAttachment, in id: String) async -> URL? {
        guard let file = try? await file(of: attachment, in: id) else { return nil }
        return await FileThumbnail.picture(of: file, id: attachment.id)
    }

    /// A search can finish after a bot was archived or its Hub was left.
    func pruneMatches(_ matches: inout [MessageResult]) {
        guard !matches.isEmpty else { return }
        let listed = listedChatIDs
        matches.removeAll { !listed.contains($0.chat) }
    }

    /// A Hub can return a match before its first transcript page arrives. Wait only for that
    /// initial sync, then walk back until we have the message or the oldest ID stops advancing.
    func transcript(revealing messageID: UUID, in id: String) async throws -> ShownChat? {
        var visited = Set<UUID>()
        let deadline = ContinuousClock.now + .seconds(15)
        while true {
            try Task.checkCancellation()
            guard listedChatIDs.contains(id), let current = chat(id) else { return nil }
            if current.messages.contains(where: { $0.id == messageID }) { return current }
            if current.loadingHistory {
                guard ContinuousClock.now < deadline else { return nil }
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            guard current.hasEarlier, let first = current.messages.first,
                  visited.insert(first.id).inserted else { return nil }
            try await loadEarlier(id)
            await Task.yield()
        }
    }

    /// A missing or unavailable saved row can fall back to the end. Once the reader scrolls,
    /// cancellation must suppress even that fallback, including when a request throws late.
    func restoreTranscript(at messageID: UUID, in id: String,
                           apply: @escaping @MainActor (ShownChat?) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            let loaded = try? await transcript(revealing: messageID, in: id)
            guard !Task.isCancelled else { return }
            apply(loaded)
        }
    }

    /// A selection event can outlive the row, even after the results have been pruned.
    func selectedChat(_ row: String, matches: [MessageResult]) -> ShownChat? {
        guard row.hasPrefix("match/") else { return chat(row) }
        guard let hit = matches.first(where: { $0.row.id == row }), listedChatIDs.contains(hit.chat) else { return nil }
        return chat(hit.chat)
    }
}

/// Key actions owned by the composer. A nil action leaves the key with the Windows text editor.
enum ComposerAction: Equatable {
    case complete(String), moveEmoji(Int), dismiss, send(interrupt: Bool)

    /// A plain character, Backspace or Delete can narrow or widen a shortcode. A shortcut cannot.
    static func editsShortcode(_ code: Int32, control: Bool, alt: Bool, composing: Bool) -> Bool {
        !composing && !control && !alt && (code == 8 || code == 46 || (0x30...0x5A).contains(code) ||
            (0x60...0x6F).contains(code) || (0xBA...0xE2).contains(code))
    }

    static func key(_ code: Int32, control: Bool, shift: Bool, alt: Bool, composing: Bool,
                    suggestion: String?, choosingEmoji: Bool = false) -> Self? {
        guard !composing, !shift, !alt else { return nil }
        if let suggestion, !control {
            switch code {
            case 0x26, 0x28:
                return choosingEmoji ? .moveEmoji(code == 0x26 ? -1 : 1) : nil
            case 9, 13: return .complete(suggestion)
            case 27: return .dismiss
            default: break
            }
        }
        return code == 13 ? .send(interrupt: control) : nil
    }
}

/// Only public profile fields are available to the name menu.
struct MentionCandidate: Equatable {
    let name: String
    let summary: String?
    let participant: Bool

    private static let key = "Noodle.composer.showBotDescriptions"
    static var showDescriptions: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            UserDefaults.standard.synchronize()
        }
    }

    func label(descriptions: Bool) -> String {
        let title = "@" + name
        guard descriptions, let summary else { return title }
        let text = summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? title : title + "  " + text
    }
}

/// A reply to tell the person about: where it is, who wrote it and what it says.
struct Reply {
    let chat: String
    let title: String
    let author: String
    let body: String
}

/// A picture beside a name: a bot's own image or symbol, a group's, or a person's initials.
enum Picture: Equatable {
    case bot(id: UUID, symbol: String?, colour: Int, image: Data?)
    case group(UUID)
    case person(String)

    init(_ bot: LinkBot) {
        self = .bot(id: bot.id, symbol: bot.draft.avatarSymbolName, colour: bot.draft.avatarColorIndex, image: bot.draft.avatarImageData)
    }
}

struct ChatSection: Equatable {
    let title: String
    let rows: [ChatRow]
    /// Show All or Show Fewer under the rows, for a section that lists only some.
    var more: String? = nil
    var elsewhere: String? = nil

    /// Partition after space filtering and ordering. Search and command
    /// results continue to use the unfiltered source.
    static func sidebar(_ sections: [Self], hideSuspended: Bool, searching: Bool) -> (visible: [Self], suspended: [ChatRow]) {
        guard hideSuspended, !searching else { return (sections, []) }
        var suspended = [ChatRow]()
        let visible = sections.compactMap { section -> Self? in
            let rows = section.rows.filter { row in
                guard SuspendedChats.hides(row.suspendedIndefinitely, enabled: hideSuspended, unread: row.isUnread || row.mutedUnread) else { return true }
                suspended.append(row)
                return false
            }
            guard !rows.isEmpty || section.more != nil || section.elsewhere != nil else { return nil }
            return Self(title: section.title, rows: rows, more: section.more, elsewhere: section.elsewhere)
        }
        return (visible, suspended)
    }

    /// One status change or reply can replace a row and move it toward the
    /// front. Include section headers and footers in the NavigationView offsets.
    struct Edit {
        let from: Int
        let to: Int
        let row: ChatRow
    }

    static func singleEdit(from old: [Self], to new: [Self]) -> Edit? {
        guard old.count == new.count else { return nil }
        var offset = 0
        var edit: Edit?
        for (before, after) in zip(old, new) {
            guard before.title == after.title, before.more == after.more, before.elsewhere == after.elsewhere,
                  before.rows.count == after.rows.count else { return nil }
            let a = before.rows, b = after.rows
            offset += 1
            if let first = a.indices.first(where: { a[$0] != b[$0] }) {
                guard edit == nil, let source = a[first...].firstIndex(where: { $0.id == b[first].id }),
                      a[first..<source].elementsEqual(b[(first + 1)..<(source + 1)]),
                      a[(source + 1)...].elementsEqual(b[(source + 1)...]) else { return nil }
                edit = Edit(from: offset + source, to: offset + first, row: b[first])
            }
            offset += a.count + (after.more == nil ? 0 : 1) + (after.elsewhere == nil ? 0 : 1)
        }
        return edit
    }

    /// A read receipt changes the badge without replacing the row or reloading its picture.
    func canUpdateBadges(from old: ChatSection) -> Bool {
        guard title == old.title, more == old.more, elsewhere == old.elsewhere, rows.count == old.rows.count else { return false }
        return zip(rows, old.rows).allSatisfy { row, previous in
            var updated = previous
            updated.isUnread = row.isUnread
            return updated == row
        }
    }
}

/// One of a bot's open tasks, with its sidebar row, which opens it on the Tasks page.
struct ListedTask: Equatable {
    let row: ChatRow
    let task: LinkTask
}

extension ListedTask {
    init(_ task: LinkTask, of bot: LinkBot, hub: String? = nil) {
        self.init(row: ChatRow(id: "task/\(task.id)", title: MarkdownPlainText.convert(task.title), lastActivity: task.updatedAt,
                               picture: Picture(bot), isUnread: false, isWorking: false, isPinned: false, isArchived: false,
                               isOwned: true, tip: bot.draft.name,
                               work: CustomSpace.Member(hub: hub, id: task.conversationID)),
                  task: task)
    }
}

/// A bot or group in the sidebar.
struct ChatRow: Equatable, Identifiable {
    let id: String
    let title: String
    let lastActivity: Date
    let picture: Picture
    var isUnread: Bool
    let isWorking: Bool
    var isPinned: Bool
    let isArchived: Bool
    /// The person's own, rather than a bot someone shared with them, which they only talk with.
    let isOwned: Bool
    /// What it is for and what it is doing, for its tooltip.
    let tip: String
    /// The line under its name, as the "…" menu's Line chooses.
    var detail = ""
    /// Why its bot, or bots of the group, don't answer for now, which the row says in place of that line, as the Mac's.
    var pause: ShownChat.Pause? = nil
    /// For a task or approval, the conversation it belongs to.
    var work: CustomSpace.Member? = nil
    var listing: LibraryListing? = nil
    struct Shelf: Equatable {
        let section: LibrarySection
        let count: Int
    }
    var shelf: Shelf? = nil
    var suspendedIndefinitely = false
    /// Muted Hub groups still return to the list on a reply, without changing badge counts.
    var mutedUnread = false
}

extension ConversationRowDetail {
    /// The line the sidebar shows under each name, as its "…" menu sets it and the Mac keeps it.
    static var shown: ConversationRowDetail {
        get { ConversationRowDetail(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .standard }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            UserDefaults.standard.synchronize()
        }
    }
}

/// A conversation as the pane shows it.
struct ShownChat: Equatable {
    struct Status: Equatable {
        let line: String
        /// Older than the bot's heartbeat, so it may no longer hold.
        let isStale: Bool
    }

    let id: String
    let title: String
    let detail: String
    let status: Status?
    /// Why nothing can be sent here, shown in place of the composer's prompt.
    let unavailable: String?
    let messages: [ShownMessage]
    var canPoke: Bool { Poke.isOffered(lastMessage: messages.last?.body, unavailable: unavailable != nil) }
    /// Whether earlier messages wait to be loaded.
    let hasEarlier: Bool
    /// The bot is working on a turn; `canStop` when the Hub can end it.
    let isWorking: Bool
    let canStop: Bool
    /// Why the conversation's Hub cannot be reached, with what to try, while it cannot.
    var unreachable: Unreachable? = nil
    /// What is drawn behind the conversation, if anything.
    var background: ShownBackground? = nil
    /// Whether it is the person's own bot, whose icon a picture can become.
    var isOwnBot: Bool = false
    /// Whether files and secrets can be shared with its bot privately.
    var canSharePrivately = false
    /// Why its bot, or bots of the group, don't answer for now, while one does not.
    var pause: Pause? = nil
    var loadingHistory = false
    /// Its bots, whose names show in colour in its messages and open their profiles, as on the Mac.
    var mentionable: [ShownMention] = []

    struct Unreachable: Equatable {
        let title: String
        let advice: [String]
    }

    /// A bot paused, as the Mac's bar over a conversation says it: in a few words, why, and whether signing in to
    /// its harness, unsuspending it or Kick brings it back.
    struct Pause: Equatable {
        let summary: String
        let detail: String?
        /// Waits for a harness sign-in: offered Sign in… and Retry.
        let needsSignIn: Bool
        /// The suspended bot Unsuspend brings back, when no sign-in is offered.
        let unsuspend: UUID?
        /// How it reads: the grey of a suspension, a limit that passes by itself, or a problem waiting for the person.
        let tone: PauseTone
        /// The bot Kick starts again, when neither a sign-in nor Unsuspend is what brings it back.
        var kick: UUID? = nil

        /// It stopped on a problem, rather than being suspended: a warning, not the grey of a suspension.
        var isProblem: Bool { tone != .suspended }
    }
}

struct ShownMessage: Equatable {
    let id: UUID
    let author: String
    let picture: Picture
    let createdAt: Date
    let body: String
    /// From Noodle itself, shown as a notice rather than a message.
    let isNotice: Bool
    let isMine: Bool
    let attachments: [ShownAttachment]
    let reactions: [ShownReaction]
    var showsBody: Bool {
        toolRequest == nil && !(share != nil && isMine)
            && VoiceMessage.showsText(body, recordings: attachments.map { $0.voice != nil })
    }
    /// How far the person's own message got, if there is anything to say.
    let delivery: String?
    let canReact: Bool
    /// Not delivered: it can be tried again while it is the newest, and taken back.
    let canTryAgain: Bool
    let canDiscard: Bool
    /// The bot's task the message was written about, for its label.
    var task: String? = nil
    /// The conversation of the bot that wrote it, whose profile its picture opens.
    var authorChat: String? = nil
    /// The private share its card shows.
    var share: ShownShare? = nil
    var toolRequest: ShownToolRequest? = nil
    var canKeepLonger = false
}

/// A message's private share, as its bot lists it; nil inside once it is no longer listed.
struct ShownShare: Equatable { let share: LinkShare? }

/// A bot a conversation's messages can name, as @Name or by its full name, and the conversation its profile is found by.
struct ShownMention: Equatable {
    let bot: UUID
    let name: String
    let chat: String
}

struct ShownAttachment: Equatable {
    let id: UUID
    let message: UUID
    let filename: String
    let mediaType: String
    let byteCount: Int
    /// For a link, which travels as its address rather than as a file.
    let url: URL?
    let title: String?
    /// What a live link's card says under its title, and its picture, when the Hub has one.
    var detail: String? = nil
    var image: Data? = nil
    /// A comment on another file of the conversation, rather than a file of its own.
    var annotation: Annotation? = nil
    /// A voice message: its transcript, if one was made, how long it plays and its levels across the recording.
    var voice: Voice? = nil

    struct Voice: Equatable {
        let transcript: String?
        let duration: Double
        let waveform: [Float]
    }

    struct Annotation: Equatable {
        let source: String
        let quote: String?
        let comment: String
        /// The message quoted, when the comment is on one rather than on a file.
        let message: UUID?
    }

    var isPicture: Bool { url == nil && annotation == nil && mediaType.hasPrefix("image/") }
    /// Files only: a link and a comment stay where they were made.
    var isFile: Bool { url == nil && annotation == nil }
}

/// One emoji under a message, with everyone who chose it.
struct ShownReaction: Equatable {
    let emoji: String
    let count: Int
    let isMine: Bool
    let names: String
    var part: ReactionPart? = nil
}

/// A local conversation has a bare UUID. HubSource prefixes its IDs with the Hub key and a slash.
/// Always route by the operation's ID, even if the person switches conversations during an upload.
@MainActor final class DesktopSource: ChatSource {
    let local: ChatSource
    let remote: ChatSource
    var changed: (() -> Void)?
    var onReply: ((Reply) -> Void)?

    let spaceEdits: SpaceEdits?
    var spaceList: SpaceList? { spaceEdits?.list }
    private var importing: Set<String>?
    private(set) var pinImport: Task<Void, Never>?
    var importFailed: ((Error) -> Void)?
    let defaults: UserDefaults

    init(local: ChatSource, remote: ChatSource, spaceList: SpaceList? = nil, defaults: UserDefaults = .standard,
         writer: SpaceWriter = SpaceWriter()) {
        spaceEdits = spaceList.map { SpaceEdits($0, writer: writer) }
        self.defaults = defaults
        self.local = local
        self.remote = remote
        // Until the first edit, keep showing the pinned rows Windows had before All kept its own order.
        spaceList?.firstPins = { [weak self] in
            guard let self else { return [] }
            return self.local.firstPins + self.remote.firstPins
        }
        spaceList?.unloadedPinHubs = { [weak self] in
            guard let self else { return [] }
            return Set(self.remote.pinHubs.filter { !$0.value }.keys)
        }
        importHubPins()
        remote.changed = { [weak self] in
            self?.importHubPins()
            self?.changed?()
        }
        local.changed = { [weak self] in self?.changed?() }
        for source in [local, remote] {
            source.onReply = { [weak self] in self?.onReply?($0) }
        }
    }

    private func importHubPins() {
        guard let spaceEdits else { return }
        let loaded = Set(remote.pinHubs.filter { $0.value }.keys)
        guard !loaded.isEmpty, loaded != importing else { return }
        importing = loaded
        // Enqueue before any subsequent unpin. Read the latest Hub state when the edit starts.
        let task = spaceEdits.submit { [remote] list in
            let before = list.kept
            try list.importFirstPins(from: Set(remote.pinHubs.filter { $0.value }.keys))
            return list.kept != before
        }
        pinImport = Task { [weak self] in
            defer { if self?.importing == loaded { self?.importing = nil } }
            do {
                if try await task.value { self?.changed?() }
            } catch { self?.importFailed?(error) }
        }
    }

    static func isLocal(_ id: String) -> Bool { UUID(uuidString: id) != nil }
    private func owner(_ id: String) -> ChatSource { Self.isLocal(id) ? local : remote }

    static func searchSections(_ sections: [ChatSection], messages: [MessageResult], in space: DesktopSpace?, search: ConversationSearch? = nil) -> [ChatSection] {
        let grouped = Dictionary(grouping: sections, by: \.title)
        var result = ["Bots", "Groups"].compactMap { title -> ChatSection? in
            guard let parts = grouped[title] else { return nil }
            let rows = parts.flatMap(\.rows).filter { space?.ids?.contains($0.id) != false }.map { space?.row($0) ?? $0 }
            guard !rows.isEmpty else { return nil }
            return ChatSection(title: title, rows: parts.count == 1 ? rows : rows.sorted { $0.lastActivity > $1.lastActivity })
        }
        if let space, let search {
            for (title, items) in LibrarySection.found(search, in: space.library) {
                result.append(ChatSection(title: title, rows: items.map { $0.row(pinned: space.pins?.contains($0.sidebarID) == true) }))
            }
        }
        let hits = messages.filter { space?.ids?.contains($0.chat) != false }
        if !hits.isEmpty { result.append(ChatSection(title: "Messages", rows: hits.map(\.row))) }
        return result
    }

    static var order: ConversationOrder {
        ConversationOrder(rawValue: UserDefaults.standard.string(forKey: ConversationOrder.key) ?? "") ?? .standard
    }

    /// Which tasks the sidebar lists, as its "…" menu sets it and the Mac keeps it.
    var taskFilter = TaskListFilter(rawValue: UserDefaults.standard.string(forKey: TaskListFilter.key) ?? "") ?? .standard
    /// Whether the sidebar lists every task the filter shows rather than the first few.
    var showsAllTasks = false
    /// Whether the sidebar lists every held call rather than the first few.
    var showsAllApprovals = false

    var tasks: [ListedTask] { local.tasks + remote.tasks }

    /// The tasks the filter shows, of this PC's bots and the Hubs' together: the first few, then Show All, as on the Mac.
    private func taskSection(_ visible: [ListedTask]) -> ChatSection {
        let tasks = taskFilter.list(visible) { $0.task }
        let limit = TaskListFilter.collapsedCount
        return ChatSection(title: "Tasks", rows: (showsAllTasks ? tasks : Array(tasks.prefix(limit))).map(\.row),
                           more: tasks.count > limit ? (showsAllTasks ? "Show Fewer" : "Show All \(tasks.count)") : nil)
    }

    /// The calls this PC's bots and the Hubs' hold, in one section: the first few, then Show More, as on the Mac.
    private func approvalSection(_ rows: [ChatRow]) -> ChatSection {
        let limit = AgentApprovalDesk.collapsedCount
        return ChatSection(title: "Approvals", rows: showsAllApprovals ? rows : Array(rows.prefix(limit)),
                           more: rows.count > limit ? (showsAllApprovals ? "Show Less" : "Show \(rows.count - limit) More") : nil)
    }

    /// Settings and the command palette always see every conversation.
    var sections: [ChatSection] { sections(in: nil) }

    func sections(in space: DesktopSpace?) -> [ChatSection] {
        let all = local.sections + remote.sections
        let visible = space?.ids
        let pins = space?.pins
        let pinned = Set(pins ?? [])
        let chats = all.filter { ["Pinned", "Bots", "Groups"].contains($0.title) }.flatMap(\.rows).compactMap { row -> ChatRow? in
            guard visible?.contains(row.id) != false else { return nil }
            var shown = row
            if pins != nil { shown.isPinned = pinned.contains(row.id) }
            return shown
        }
        let library = space?.library.filter { pinned.contains($0.sidebarID) }.map { $0.row(pinned: true) } ?? []
        let ordered = Self.order.sections(chats + library, pinned: pins ?? chats.filter(\.isPinned).map(\.id),
                                          lastActivity: { $0.lastActivity }, isUnread: { $0.isUnread })
        let groups = Set(chats.compactMap { row -> String? in
            if case .group = row.picture { return row.id }
            return nil
        })
        let held = all.filter { $0.title == "Approvals" }.flatMap(\.rows)
        let here = held.filter { space?.holdsWork($0.work) != false }
        var approvals = approvalSection(here)
        if held.count > here.count { approvals.elsewhere = LinkApproval.elsewhere(held.count - here.count) }
        let tasks = taskSection(self.tasks.filter { space?.holdsWork($0.row.work) != false })
        return [approvals, tasks].filter { !$0.rows.isEmpty || $0.elsewhere != nil }
            + [ChatSection(title: "Pinned", rows: ordered.pinned),
               ChatSection(title: "Unread", rows: ordered.unread),
               ChatSection(title: "Bots", rows: ordered.rest.filter { !groups.contains($0.id) }),
               ChatSection(title: "Groups", rows: ordered.rest.filter { groups.contains($0.id) })].filter { !$0.rows.isEmpty }
    }
    var archived: [ChatRow] { (local.archived + remote.archived).sorted { $0.lastActivity > $1.lastActivity } }
    var unreadCount: Int { local.unreadCount + remote.unreadCount }
    var listedChatIDs: Set<String> { local.listedChatIDs.union(remote.listedChatIDs) }
    var hasHubs: Bool { remote.hasHubs }
    var emptyState: (title: String, detail: String) { hasHubs ? remote.emptyState : local.emptyState }
    var reactions: [String] { local.reactions }
    var canOrganize: Bool { local.canOrganize && remote.canOrganize }
    var isOnScreen = true {
        didSet { local.isOnScreen = isOnScreen; remote.isOnScreen = isOnScreen }
    }

    func show(_ id: String?) {
        // Clear the previous selection before marking the new one read.
        if let id, Self.isLocal(id) {
            remote.show(nil)
            local.show(id)
        } else {
            local.show(nil)
            remote.show(id)
        }
    }

    func chat(_ id: String) -> ShownChat? { owner(id).chat(id) }
    func readingPosition(_ id: String) -> (TranscriptPositionStore, UUID)? { owner(id).readingPosition(id) }
    func markRead(_ id: String) { owner(id).markRead(id) }
    func retry(_ id: String) { owner(id).retry(id) }
    func mentions(in id: String) -> [MentionCandidate] {
        // The owning source wins a name collision. @ completion inserts plain text.
        let first = owner(id)
        let second = Self.isLocal(id) ? remote : local
        var seen = Set<String>()
        return (first.mentions(in: id) + second.mentions(in: id)).filter { seen.insert($0.name).inserted }
    }
    func loadEarlier(_ id: String) async throws { try await owner(id).loadEarlier(id) }
    func send(_ text: String, files: [URL], recording: VoiceUpload?, to id: String, interrupt: Bool) async throws {
        try await owner(id).send(text, files: files, recording: recording, to: id, interrupt: interrupt)
    }
    func share(_ items: [(name: String, content: ShareContent)], in id: String, answering request: UUID?, note: String?,
               for expiry: LinkShare.Expiry) async throws {
        try await owner(id).share(items, in: id, answering: request, note: note, for: expiry)
    }
    func toolHost(in id: String) -> (any ToolRequestHost)? { owner(id).toolHost(in: id) }
    func endShare(_ share: UUID, in id: String) async throws { try await owner(id).endShare(share, in: id) }
    func tryAgain(_ message: UUID, in id: String) async { await owner(id).tryAgain(message, in: id) }
    func discard(_ message: UUID, in id: String) { owner(id).discard(message, in: id) }
    func stop(_ id: String) async throws { try await owner(id).stop(id) }
    func keepLonger(_ schedule: LinkGroupArchiveSchedule, warning: UUID, in id: String) async throws {
        try await owner(id).keepLonger(schedule, warning: warning, in: id)
    }
    func setReaction(_ emoji: String, present: Bool, on message: UUID, in id: String, part: ReactionPart?) async throws {
        try await owner(id).setReaction(emoji, present: present, on: message, in: id, part: part)
    }
    func file(of attachment: ShownAttachment, in id: String) async throws -> URL {
        try await owner(id).file(of: attachment, in: id)
    }
    func thumbnail(of attachment: ShownAttachment, in id: String) async -> URL? { await owner(id).thumbnail(of: attachment, in: id) }
    func setPinned(_ pinned: Bool, _ id: String) async throws {
        let space = shownSpace
        if let custom = space.pinSpace {
            guard let member = space.member(id), space.ids?.contains(id) != false || id.hasPrefix("library/") else { return }
            try await spaceEdits?.edit { list in
                guard let current = list.space(custom.id), current.pins.contains(member) != pinned else { return }
                try list.setPinned(pinned, member, in: custom.id)
            }
            changed?()
        } else {
            guard !id.hasPrefix("library/") else { return }
            try await owner(id).setPinned(pinned, id)
        }
    }
    func setArchived(_ archived: Bool, _ id: String) async throws { try await owner(id).setArchived(archived, id) }
}
