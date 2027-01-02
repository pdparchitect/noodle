// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleCore
import NoodleRuntime
import Observation
import ProductIdentity

/// The Hubs this PC joined, through the shared HubClient: their bots, groups and conversations as the Hub has them,
/// followed live. Reading positions are stored alongside the pairing.
@MainActor final class HubSource: ChatSource {
    let hubs = HubList(directory: HubSource.directory, deviceName: HubSource.deviceName, save: AtomicFile.write)
    var changed: (() -> Void)?
    let leftDrafts = LeftHubDrafts(root: HubSource.directory)
    private var positions: [URL: TranscriptPositionStore] = [:]
    func readingPosition(_ id: String) -> (TranscriptPositionStore, UUID)? {
        guard let row = row(id) else { return nil }
        // The sidebar's Hub key is process-local. Use the pairing's own directory across launches.
        let file = row.chats.pairing.directory.appendingPathComponent("scroll-positions.json")
        let store = positions[file] ?? TranscriptPositionStore(fileURL: file)
        positions[file] = store
        return (store, row.thread.conversationID)
    }

    private var libraries: [ObjectIdentifier: JoinedLibrary] = [:]

    func library(on chats: HubChats) -> JoinedLibrary {
        if let kept = libraries[chats.id], kept.chats === chats { return kept }
        let library = JoinedLibrary(chats)
        libraries[chats.id] = library
        return library
    }

    private var shown: String?
    private var running: Task<Void, Never>?
    private var changeScheduled = false
    private let downloads = AttachmentDownloads()
    private var thumbnails: [UUID: Task<URL?, Never>] = [:]
    /// Background pictures being fetched, by the name each is kept under.
    private var fetchingBackgrounds: Set<String> = []

    private static let log = ProductLog(.app, .link)

    /// What files opened here are marked as downloaded by.
    static let appName = "Noodle for Windows"

    /// Where Windows keeps an app's own data for this computer, under the person's profile.
    static var folder: URL {
        (ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppData/Local", isDirectory: true))
            .appendingPathComponent("Noodle", isDirectory: true)
    }

    /// Each Hub's folder and this PC's key for it, readable only under the person's profile.
    static var directory: URL { folder.appendingPathComponent("Hubs", isDirectory: true) }

    /// What the Hub lists this PC as among the person's devices.
    static var deviceName: String {
        ProcessInfo.processInfo.environment["COMPUTERNAME"].flatMap { $0.isEmpty ? nil : $0 } ?? ProcessInfo.processInfo.hostName
    }

    var hasHubs: Bool { !hubs.chats.isEmpty }
    var computerHubs: [HubChats] { hubs.chats.filter(\.offersComputers) }

    /// Checks in with every Hub and follows each one's changes for as long as the app runs.
    func start() {
        guard running == nil else { return }
        leftDrafts.retryNow()
        let hubs = hubs
        running = Task { await hubs.run() }
        announceReplies()
        track()
    }

    func stop() {
        running?.cancel()
        running = nil
    }

    /// Joins the Hub an invitation names, over loopback when it runs on this PC, which works whatever network the PC
    /// is on. Why it failed, if it did.
    func join(_ invitation: String) async -> String? {
        await hubs.joinTryingLoopback(invitation)
        if let error = hubs.memberships.joinError { return error }
        return hasHubs ? nil : "Noodle could not join this Hub."
    }

    // MARK: Following

    /// Reads what the window draws, and tells it once any of that changes. Changes that come together are drawn once.
    private func track() {
        withObservationTracking {
            _ = sections
            _ = archived
            _ = ownerAway
            let joined = Set(hubs.chats.map(\.id))
            for (id, library) in libraries where !joined.contains(id) {
                library.screens.update(status: nil, computers: [])
            }
            libraries = libraries.filter { joined.contains($0.key) }
            for chats in hubs.chats {
                _ = chats.completeConversationIDs
                _ = (chats.isLoaded, chats.error, chats.computers, chats.browsers, chats.pairing.status)
                let joined = library(on: chats)
                _ = joined.cache.noodlets
                joined.followChanges()
            }
            if let shown { _ = chat(shown) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleChange() }
        }
    }

    private func scheduleChange() {
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            changeScheduled = false
            track()
            announceReplies()
            changed?()
            markShownRead()
        }
    }

    /// While the window is in the background, the conversation on screen is not read; it is once the window is back.
    var isOnScreen = true {
        didSet { if isOnScreen && !oldValue { markShownRead() } }
    }

    private func markShownRead() {
        guard isOnScreen, let row = shown.flatMap(row), row.chats.isUnread(row.thread) else { return }
        row.chats.markRead(row.thread)
    }

    // MARK: What the window shows

    static func id(_ key: HubList.Row.Key) -> String { "\(UInt(bitPattern: key.hub.hashValue))/\(key.thread)" }

    var pinHubs: [String: Bool] {
        var loaded: [String: Bool] = [:]
        for chats in hubs.chats {
            if let key = chats.spaceKey { loaded[key] = chats.isLoaded }
        }
        return loaded
    }

    var firstPins: [CustomSpace.Member] {
        let archived = hubs.chats.flatMap { chats in chats.archivedThreads.map { HubList.Row(chats: chats, thread: $0) } }
        return (hubs.rows + archived).compactMap { row in
            guard row.thread.pinnedAt != nil, let key = row.chats.spaceKey else { return nil }
            return CustomSpace.Member(hub: key, id: row.thread.conversationID)
        }
    }

    var spaceHubs: [SpaceHub] {
        hubs.chats.compactMap { chats in
            guard let key = chats.spaceKey else { return nil }
            let rows = chats.threads.map { ($0.conversationID, Self.id(HubList.Row(chats: chats, thread: $0).id)) }
            let computers = chats.computers.filter { ComputerWindow.action(for: $0, status: chats.pairing.status) != nil }
            let library = self.library(on: chats).listings(computers: computers)
            var bots: [UUID: Set<UUID>] = [:]
            if !library.isEmpty {
                for bot in chats.bots { bots[bot.conversationID] = [bot.id] }
                for group in chats.groups { bots[group.id] = Set(group.draft.botIDs) }
            }
            return SpaceHub(key: key, name: chats.hubName, rows: Dictionary(rows, uniquingKeysWith: { first, _ in first }),
                            bots: bots, library: library)
        }
    }

    /// A bot or group listed or archived.
    func row(_ id: String) -> HubList.Row? {
        for chats in hubs.chats {
            for thread in chats.threads where Self.id(HubList.Row(chats: chats, thread: thread).id) == id {
                return HubList.Row(chats: chats, thread: thread)
            }
        }
        return nil
    }

    /// The bots and groups whose name, description or members say what was typed, bots first.
    func sections(matching text: String) -> [ChatSection] {
        guard let search = ConversationSearch(text) else { return sections }
        let found = hubs.rows(matching: search)
        return [("Bots", found.filter { $0.thread.bot != nil }), ("Groups", found.filter { $0.thread.group != nil })]
            .filter { !$0.1.isEmpty }
            .map { ChatSection(title: $0.0, rows: $0.1.map(chatRow)) }
    }

    var listedChatIDs: Set<String> { Set(hubs.rows.map { Self.id($0.id) }) }

    /// The messages on every Hub that say what was typed, newest first, each as a row under its bot's or group's
    /// picture. The Hubs search, so they find what this PC has not fetched.
    func messages(matching text: String) async -> [MessageResult] {
        guard let search = ConversationSearch(text) else { return [] }
        return await hubs.messages(matching: search).map { found in
            let chat = Self.id(found.row.id)
            return MessageResult(chat: chat, row: ChatRow(
                id: "match/\(chat)/\(found.match.messageID)", title: found.match.snippet, lastActivity: found.match.createdAt,
                picture: picture(of: found.row.thread), isUnread: false, isWorking: false, isPinned: false, isArchived: false,
                isOwned: true, tip: found.row.thread.name), messageID: found.match.messageID)
        }
    }

    /// The calls bots hold for approval, then pinned, bots and groups, each newest first, across every Hub.
    var sections: [ChatSection] {
        let rows = hubs.rows
        let pinned = rows.filter { $0.thread.pinnedAt != nil }, rest = rows.filter { $0.thread.pinnedAt == nil }
        return [ChatSection(title: "Approvals", rows: approvalRows)].filter { !$0.rows.isEmpty }
            + [("Pinned", pinned), ("Bots", rest.filter { $0.thread.bot != nil }), ("Groups", rest.filter { $0.thread.group != nil })]
            .filter { !$0.1.isEmpty }
            .map { ChatSection(title: $0.0, rows: $0.1.map(chatRow)) }
    }

    // MARK: What bots work with

    /// A call a bot holds, with its Hub.
    struct Held {
        let chats: HubChats
        let bot: LinkBot
        let approval: LinkApproval
    }

    private var allHeld: [Held] {
        hubs.chats.flatMap { chats in chats.approvals.map { Held(chats: chats, bot: $0.bot, approval: $0.approval) } }
    }

    private var approvalRows: [ChatRow] {
        allHeld.map { item in
            ChatRow(id: Self.approvalID(item.approval.id), title: item.approval.action, lastActivity: item.approval.createdAt,
                    picture: picture(of: item.bot), isUnread: true, isWorking: false, isPinned: false, isArchived: false,
                    isOwned: true, tip: MarkdownPlainText.convert(item.approval.reason),
                    detail: "\(item.bot.draft.name) · \(item.approval.providerTitle)",
                    work: item.chats.spaceKey.map { CustomSpace.Member(hub: $0, id: item.approval.conversationID) })
        }
    }

    /// The approval a sidebar row stands for, if it is one.
    func held(_ id: String) -> Held? { allHeld.first { Self.approvalID($0.approval.id) == id } }

    /// The sidebar ID of a held call, of this PC's bots or a Hub's.
    static func approvalID(_ id: UUID) -> String { "approval/\(id)" }

    /// The open tasks of the bots on every Hub.
    var tasks: [ListedTask] {
        hubs.tasks(.allOpen).compactMap { item in
            guard let bot = item.row.thread.bot, let key = item.row.chats.spaceKey else { return nil }
            return ListedTask(item.task, of: bot, hub: key)
        }
    }

    /// Whether the person said they are away, on any Hub.
    var ownerAway: LinkOwnerAway? { hubs.chats.compactMap(\.ownerAway).first }

    /// Away, or back with nil, on every Hub, as it is the person who is away.
    func setOwnerAway(_ away: LinkOwnerAway?) async throws {
        for chats in hubs.chats { try await chats.setOwnerAway(away) }
    }

    private func chatRow(_ row: HubList.Row) -> ChatRow {
        let unread = row.chats.isUnread(row.thread)
        let mutedUnread = unread && row.chats.notifications(of: row.thread) == .muted
        let tip = [row.chats.hubName, row.thread.about, row.thread.bot?.activity].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        return ChatRow(id: Self.id(row.id), title: row.thread.name, lastActivity: row.chats.recency(of: row.thread),
                       picture: picture(of: row.thread), isUnread: unread && !mutedUnread,
                       isWorking: row.thread.bot?.isWorking == true, isPinned: row.thread.pinnedAt != nil,
                       isArchived: row.thread.isArchived, isOwned: row.thread.bot?.owner == nil, tip: tip,
                       detail: ConversationRowDetail.shown.line(isGroup: row.thread.group != nil, about: row.thread.about,
                                                                status: row.thread.bot?.status, messages: row.chats.messages(of: row.thread)),
                       pause: row.thread.bot.flatMap { Self.pause(of: $0) },
                       suspendedIndefinitely: row.thread.bot?.isSuspendedIndefinitely ?? row.thread.group.map {
                           SuspendedChats.allSuspended(in: $0, members: row.chats.members(of: $0))
                       } ?? false, mutedUnread: mutedUnread)
    }

    /// Why a bot of the Hub doesn't answer for now, as its Hub says it: over its conversation and in its row, with Kick
    /// for the person's own bot when Kick can start it again, as its profile offers it.
    static func pause(of bot: LinkBot, now: Date = Date()) -> ShownChat.Pause? {
        guard let pause = bot.pause else { return nil }
        let suspended = bot.suspendedUntil.map { $0 > now } ?? false
        return ShownChat.Pause(summary: pause.shown(), detail: pause.detail, needsSignIn: false, unsuspend: nil, tone: suspended ? .suspended : .attention,
                               kick: pause.kickable && bot.owner == nil ? bot.id : nil)
    }

    private func picture(of thread: HubThread) -> Picture {
        switch thread {
        case .bot(let bot): picture(of: bot)
        case .group(let group): .group(group.id)
        }
    }

    private func picture(of bot: LinkBot) -> Picture { Picture(bot) }

    /// While nothing is listed: whether the Hubs are still being reached, cannot be, or have no bots yet.
    var emptyState: (title: String, detail: String) {
        if let chats = hubs.chats.first(where: { !$0.isLoaded }) {
            if let error = chats.error, !chats.isConnected { return ("Can't reach \(chats.hubName)", error) }
            return ("Connecting to \(chats.hubName)…", "Your bots and groups will appear here.")
        }
        return ("No Bots Yet", "Bots made for you on your Hub appear here.")
    }

    func chat(_ id: String) -> ShownChat? {
        guard let row = row(id) else { return nil }
        let chats = row.chats, thread = row.thread
        let detail: String
        var status: ShownChat.Status?
        switch thread {
        case .bot(let bot):
            detail = [bot.owner.map { "\($0)'s bot" }, bot.draft.publicDescription].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
            status = bot.activity.map { ShownChat.Status(line: $0, isStale: bot.phase == .offline) }
        case .group(let group):
            detail = chats.members(of: group).map(\.draft.name).joined(separator: ", ")
        }
        if !chats.isConnected, chats.isLoaded {
            status = ShownChat.Status(line: "Reconnecting to \(chats.hubName)…", isStale: true)
        }
        let messages = chats.messages(of: thread).map { message(for: $0, in: row) }
        let bots = thread.bot.map { [$0] } ?? thread.group.map { chats.members(of: $0) } ?? []
        let working = thread.bot?.isWorking == true
        return ShownChat(id: id, title: thread.name, detail: detail, status: status,
                         unavailable: chats.composerUnavailableReason(for: thread), messages: messages,
                         hasEarlier: chats.hasEarlier(thread), isWorking: working, canStop: thread.bot.map(chats.canStop) ?? false,
                         unreachable: unreachable(chats), background: background(of: thread, on: chats),
                         isOwnBot: thread.bot.map { $0.owner == nil } ?? false, canSharePrivately: thread.bot.map { $0.owner == nil } ?? false,
                         pause: thread.bot.flatMap { Self.pause(of: $0) },
                         loadingHistory: !chats.isLoaded && chats.error == nil,
                         mentionable: bots.map { ShownMention(bot: $0.id, name: $0.draft.name, chat: Self.chat(of: $0, on: chats)) })
    }

    /// The bot's own conversation, by the ID the sidebar knows it by.
    static func chat(of bot: LinkBot, on chats: HubChats) -> String { id(HubList.Row(chats: chats, thread: .bot(bot)).id) }

    /// The conversation's gradient, or its picture once it is here: one not here yet is fetched, as a phone fetches it,
    /// and shown when it arrives.
    private func background(of thread: HubThread, on chats: HubChats) -> ShownBackground? {
        let picture = chats.backgroundPicture(of: thread)
        if picture == nil, let kept = thread.background, let media = kept.media, let name = kept.compactFilename,
           name.hasSuffix(".jpg"), !fetchingBackgrounds.contains(name) {
            fetchingBackgrounds.insert(name)
            // Kept with the Hub's other files, which forget the copies its conversations no longer use. It comes down
            // beside the folder first, so a copy cut short is never taken for a whole one.
            let folder = chats.pairing.backgroundsFolder, target = folder.appendingPathComponent(name)
            Task { @MainActor [weak self] in
                let staging = chats.pairing.directory.appendingPathComponent(".background-\(Foundation.UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: staging) }
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try await chats.pairing.downloadBackground(media, of: thread.conversationID, compact: true, to: staging)
                    try FileManager.default.moveItem(at: staging, to: target)
                    self?.scheduleChange()
                } catch {
                    Self.log.error("A background could not be fetched: \(error.localizedDescription, privacy: .public)")
                }
                // Tried again when the conversation is next drawn.
                self?.fetchingBackgrounds.remove(name)
            }
        }
        return ShownBackground(thread.background, picture: picture)
    }

    /// While a Hub that answered before does not, what HubTroubleshooting suggests, in words for a PC.
    private func unreachable(_ chats: HubChats) -> ShownChat.Unreachable? {
        guard !chats.isConnected, chats.error != nil, let hub = chats.pairing.hub else { return nil }
        // A PC is taken to be online: Windows tells an app little about its networks without asking it more.
        let device = HubTroubleshooting.Device(isOnline: true, isOnWiFi: false, isOnTailnet: false, isLocalNetworkDenied: false)
        let advice = HubTroubleshooting.advice(for: hub.endpoints + hub.deviceEndpoints, on: device).map { advice -> String in
            switch advice {
            case .goOnline: "This PC is offline. Connect it to a network."
            case .allowLocalNetwork: "Let Noodle through Windows Firewall on this network."
            case .joinSameWiFi: "Make sure this PC is on the same network as the computer your Hub runs on."
            case .connectTailscale: "Away from that network? Connect Tailscale."
            case .wakeHubMac: "Make sure the computer your Hub runs on is awake and its Hub is running."
            case .tryAgain: "Your Hub answers now. Try again."
            }
        }
        return ShownChat.Unreachable(title: "Can't reach \(chats.hubName)", advice: advice)
    }

    private func message(for message: LinkMessage, in row: HubList.Row) -> ShownMessage {
        let chats = row.chats
        let author = chats.authorName(of: message, in: row.thread)
        let picture: Picture
        if case .bot(let id) = message.author, let bot = chats.bots.first(where: { $0.id == id }) {
            picture = self.picture(of: bot)
        } else {
            picture = .person(author)
        }
        var reactions: [ShownReaction] = []
        for reaction in message.reactions {
            guard !reactions.contains(where: { $0.emoji == reaction.emoji && $0.part == reaction.part }) else { continue }
            let chosen = message.reactions.filter { $0.emoji == reaction.emoji && $0.part == reaction.part }
            reactions.append(ShownReaction(emoji: reaction.emoji, count: chosen.count, isMine: chosen.contains { $0.author == .you },
                                           names: chosen.map { name(of: $0.author, in: chats) }.joined(separator: ", "), part: reaction.part))
        }
        let status = chats.pairing.status
        let attachments = message.attachments.filter { file in
            guard file.isShown(on: status) else { return false }
            if case .noodlet(let id) = LiveCard.item(in: file.url) {
                return !library(on: chats).isShared(.noodlet(id))
            }
            return true
        }.map {
            ShownAttachment(id: $0.id, message: message.id, filename: $0.filename, mediaType: $0.mediaType, byteCount: $0.byteCount,
                            url: $0.url, title: $0.card?.title, detail: $0.card?.detail, image: $0.card?.image,
                            annotation: $0.annotation.map { .init(source: $0.sourceFilename, quote: $0.quote, comment: $0.comment, message: $0.sourceMessageID) },
                            voice: $0.voice.map { .init(transcript: $0.transcript, duration: $0.duration, waveform: $0.waveform) })
        }
        return ShownMessage(id: message.id, author: author, picture: picture, createdAt: message.createdAt, body: message.body,
                            isNotice: message.author == .system, isMine: message.author == .you, attachments: attachments,
                            reactions: reactions, delivery: chats.delivery(of: message),
                            canReact: message.author != .system && chats.unsent[message.id] == nil,
                            canTryAgain: chats.canTryAgain(message),
                            canDiscard: chats.unsent[message.id] != nil && !chats.sending.contains(message.id),
                            task: message.task?.title,
                            authorChat: { if case .bot(let id) = message.author, let bot = chats.bots.first(where: { $0.id == id }) {
                                Self.chat(of: bot, on: chats) } else { nil } }(),
                            share: message.share.map { id in
                                ShownShare(share: chats.bots.first { $0.conversationID == message.conversationID }?.shares.first { $0.id == id })
                            }, toolRequest: message.toolRequest.map { ShownToolRequest($0, bots: chats.bots) },
                            canKeepLonger: message.author == .system && chats.canSchedule(row.thread.group)
                                && row.thread.group?.archiveAt != nil && row.thread.group?.archiveWarningID == message.id)
    }

    func keepLonger(_ schedule: LinkGroupArchiveSchedule, warning: UUID, in id: String) async throws {
        guard let target = row(id), let group = target.thread.group, target.chats.canSchedule(group),
              case .groups(let latest) = try await target.chats.pairing.request(.groups),
              let current = row(id), current.chats === target.chats, current.thread.group?.id == group.id,
              let fresh = latest.first(where: { $0.id == group.id }), current.chats.canSchedule(fresh) else {
            throw LinkError("This group is unavailable.")
        }
        try await current.chats.updateGroup(fresh, to: fresh.extending(warning: warning, schedule: schedule))
    }

    func toolHost(in id: String) -> (any ToolRequestHost)? { row(id)?.chats }

    private func name(of author: LinkMessage.Author, in chats: HubChats) -> String {
        switch author {
        case .you: "You"
        case .bot(let id): chats.bots.first { $0.id == id }?.draft.name ?? "Bot"
        case .system: "Noodle"
        }
    }

    // MARK: Acting

    func show(_ id: String?) {
        guard id != shown else { return }
        if let previous = shown.flatMap(row) { previous.chats.shownConversation = nil }
        shown = id
        if let row = id.flatMap(row) { row.chats.shownConversation = row.thread.conversationID }
        markShownRead()
        track()
    }

    func loadEarlier(_ id: String) async throws {
        guard let row = row(id) else { return }
        try await row.chats.loadEarlier(row.thread)
    }

    func send(_ text: String, files: [URL], recording: VoiceUpload?, to id: String, interrupt: Bool) async throws {
        guard let row = row(id) else { throw LinkError("This conversation is no longer available.") }
        try await row.chats.send(recording == nil ? text : VoiceMessage.messageBody, files: files, recording: recording,
                                 to: row.thread, interrupt: interrupt)
    }

    func share(_ items: [(name: String, content: ShareContent)], in id: String, answering request: UUID?, note: String?,
               for expiry: LinkShare.Expiry) async throws {
        guard let row = row(id), let bot = row.thread.bot else { return }
        try await row.chats.pairing.share(items, with: bot.id, answering: request, note: note, for: expiry)
    }

    func endShare(_ share: UUID, in id: String) async throws {
        guard let row = row(id), let bot = row.thread.bot else { return }
        try await row.chats.pairing.endShare(share, of: bot.id)
    }

    private func message(_ id: UUID, in chat: String) -> (HubList.Row, LinkMessage)? {
        guard let row = row(chat), let message = row.chats.messages(of: row.thread).first(where: { $0.id == id }) else { return nil }
        return (row, message)
    }

    func tryAgain(_ message: UUID, in id: String) async {
        guard let (row, message) = self.message(message, in: id) else { return }
        await row.chats.tryAgain(message)
    }

    func discard(_ message: UUID, in id: String) {
        guard let (row, message) = self.message(message, in: id) else { return }
        row.chats.deleteUnsent(message)
    }

    func stop(_ id: String) async throws {
        guard let row = row(id), let bot = row.thread.bot else { return }
        try await row.chats.stop(bot)
    }

    var archived: [ChatRow] {
        hubs.chats.flatMap { chats in chats.archivedThreads.map { chatRow(HubList.Row(chats: chats, thread: $0)) } }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var canOrganize: Bool { true }

    func setPinned(_ pinned: Bool, _ id: String) async throws {
        guard let row = row(id) else { return }
        try await row.chats.setPinned(pinned, row.thread)
    }

    func setArchived(_ archived: Bool, _ id: String) async throws {
        guard let row = row(id) else { return }
        try await row.chats.setArchived(archived, row.thread)
    }

    var unreadCount: Int { hubs.unreadCount }

    var onReply: ((Reply) -> Void)?

    func retry(_ id: String) { row(id)?.chats.retryNow() }

    func markRead(_ id: String) {
        guard let row = row(id), row.chats.isUnread(row.thread) else { return }
        row.chats.markRead(row.thread)
    }

    // MARK: Files and backgrounds

    private func message(of attachment: ShownAttachment, in id: String) -> (HubList.Row, LinkMessage, LinkAttachment)? {
        guard let row = row(id), let message = row.chats.messages(of: row.thread).first(where: { $0.id == attachment.message }),
              let file = message.attachments.first(where: { $0.id == attachment.id }), file.isShown(on: row.chats.pairing.status) else { return nil }
        return (row, message, file)
    }

    func openLiveCard(_ attachment: ShownAttachment, in id: String) throws {
        guard let (row, message, file) = message(of: attachment, in: id),
              message.conversationID == row.thread.conversationID, file.url == attachment.url,
              let item = LiveCard.item(in: file.url), row.chats.offers(item), !library(on: row.chats).isShared(item) else {
            throw LinkError("This live view is no longer available.")
        }
        let card = LinkSource.card(conversationID: message.conversationID, attachmentID: file.id)
        ComputerWindow.show(on: row.chats, item: item, title: file.card?.title ?? file.filename, card: card.surface)
    }

    /// The posted picture can be old. Fetch the current still and revision together, then let the Hub
    /// authorize the clip for this conversation and attachment, including on a cache hit.
    func noodletPreview(of attachment: ShownAttachment, in id: String) async -> NoodletCardPreview? {
        guard let (row, message, file) = message(of: attachment, in: id),
              case .noodlet? = LiveCard.item(in: file.url), file.url == attachment.url,
              message.conversationID == row.thread.conversationID else { return nil }
        let chats = row.chats, pairing = chats.pairing, conversation = message.conversationID
        guard let user = pairing.status?.userID, let hub = pairing.hub?.key else { return nil }
        let generation = chats.noodletRevision
        let current = { [weak self] in
            chats.isConnected && chats.noodletRevision == generation && pairing.hub?.key == hub &&
            pairing.status?.userID == user && pairing.status?.offersNoodlets == true &&
            self?.hubs.chats.contains(where: { $0 === chats }) == true
        }
        guard current(), case .linkCard(let card?) = try? await pairing.request(.linkCard(
            conversationID: conversation, attachmentID: file.id)), let image = card.image,
              !Task.isCancelled, current(), self.message(of: attachment, in: id)?.2.url == file.url else { return nil }
        let cache = library(on: chats).cache
        return NoodletCardPreview(title: card.title, image: image, revision: card.previewRevision, current: current) { revision in
            try await cache.cardClip(conversationID: conversation, attachmentID: file.id, revision: revision)
        }
    }

    /// Where a file can be forwarded: every bot and group that takes messages now, but its own conversation.
    func forwardTargets(leaving id: String) -> [ChatRow] {
        sections.filter { $0.title != "Approvals" }.flatMap(\.rows).filter { row in
            row.id != id && self.row(row.id).map { $0.chats.composerUnavailableReason(for: $0.thread) == nil } == true
        }
    }

    func forward(_ attachment: ShownAttachment, in id: String, saying words: String, to target: String) async throws {
        guard let (row, message, file) = message(of: attachment, in: id), let to = self.row(target) else { return }
        try await row.chats.forward(file, of: message, saying: words, to: to.thread, in: to.chats)
    }

    /// A picture as the icon of the bot whose conversation it is in.
    func useAsIcon(_ attachment: ShownAttachment, in id: String) async throws {
        guard let row = row(id), let bot = row.thread.bot else { return }
        let data = try Data(contentsOf: try await file(of: attachment, in: id))
        guard data.count <= BotEditor.pictureLimit else { throw LinkError("Choose a picture under 1 MB.") }
        var draft = bot.draft
        draft.avatarImageData = data
        draft.avatarImageDigest = nil
        try await row.chats.update(bot, to: draft)
    }

    func mentions(in id: String) -> [MentionCandidate] {
        let selected = row(id)
        var preferred = Set<UUID>()
        if let selected {
            switch selected.thread {
            case .bot(let bot): preferred.insert(bot.id)
            case .group(let group): preferred = Set(group.draft.botIDs)
            }
        }
        let ordered = (selected.map { [$0.chats] } ?? []) + hubs.chats.filter { $0 !== selected?.chats }
        return ordered.flatMap { chats in
            chats.bots.filter { $0.archivedAt == nil }.map { bot in
                MentionCandidate(name: bot.draft.name, summary: bot.draft.publicDescription,
                                 participant: chats === selected?.chats && preferred.contains(bot.id))
            }
        }
    }

    /// Each Hub reports the replies arriving live; those that should notify go on to `onReply`.
    private func announceReplies() {
        for chats in hubs.chats where chats.onSignInPage == nil {
            // The page of a sign-in this PC started opens in the person's browser.
            chats.onSignInPage = { _, url in
                Self.log.debug("Opening a sign-in page on \(url.host ?? "", privacy: .public)")
                Browser.open(url)
            }
            Task { @MainActor in
                // Whether the person is away, once the Hub answers; a Hub from before Set Away does not know it.
                for _ in 0..<12 where !chats.isLoaded { try? await Task.sleep(for: .seconds(5)) }
                try? await chats.loadOwnerAway()
            }
        }
        for chats in hubs.chats where chats.onArrival == nil {
            chats.onArrival = { [weak self, weak chats] message in
                guard let self, let chats,
                      let thread = chats.threads.first(where: { $0.conversationID == message.conversationID }),
                      chats.notifies(message, in: thread) else { return }
                self.onReply?(Reply(chat: Self.id(HubList.Row(chats: chats, thread: thread).id), title: thread.name,
                               author: chats.authorName(of: message, in: thread), body: MarkdownPlainText.convert(message.body)))
            }
        }
    }

    var reactions: [String] { ReactionGroup.choices.flatMap { $0 } }

    /// The Hub takes a reaction as a change from what the message has, so only one that differs is sent.
    func setReaction(_ emoji: String, present: Bool, on messageID: UUID, in id: String, part: ReactionPart?) async throws {
        guard let row = row(id), let message = row.chats.messages(of: row.thread).first(where: { $0.id == messageID }),
              message.reactions.contains(LinkReaction(author: .you, emoji: emoji, part: part)) != present else { return }
        try await row.chats.toggleReaction(emoji, on: message, part: part)
    }

    /// Fetched once into the app's own folder, one folder per file, and opened from there after. A file comes down
    /// beside it first and moves in once whole, so one cut short, as by quitting, is fetched again.
    /// The Hub's small picture of the file, asked for once while Noodle runs, but again when the Hub did not answer.
    func thumbnail(of shown: ShownAttachment, in id: String) async -> URL? {
        if let task = thumbnails[shown.id] { return await task.value }
        guard let row = row(id), let message = row.chats.messages(of: row.thread).first(where: { $0.id == shown.message }),
              let attachment = message.attachments.first(where: { $0.id == shown.id }) else { return nil }
        let chats = row.chats
        let task = Task { @MainActor () -> URL? in
            do {
                return try await chats.preview(of: attachment, in: message, pixels: 640).flatMap { FileThumbnail.keep($0, id: shown.id) }
            } catch {
                self.thumbnails[shown.id] = nil
                return nil
            }
        }
        thumbnails[shown.id] = task
        return await task.value
    }

    static func cachedAttachment(_ id: UUID) -> URL? {
        let folder = Self.folder.appendingPathComponent("Attachments/\(id.uuidString)", isDirectory: true)
        let kept = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        return kept?.first { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    func file(of shown: ShownAttachment, in id: String) async throws -> URL {
        if let whole = Self.cachedAttachment(shown.id) { return whole }
        guard let row = row(id), let message = row.chats.messages(of: row.thread).first(where: { $0.id == shown.message }),
              let attachment = message.attachments.first(where: { $0.id == shown.id }) else {
            throw LinkError("This file is no longer in the conversation.")
        }
        let chats = row.chats
        let folder = Self.folder.appendingPathComponent("Attachments/\(shown.id.uuidString)", isDirectory: true)
        return try await downloads.file(shown.id) {
            let partial = folder.appendingPathComponent("Downloading-\(UUID())", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: partial) }
            let downloaded = try await chats.download(attachment, of: message, into: partial, by: Self.appName)
            try Task.checkCancellation()
            let whole = folder.appendingPathComponent(downloaded.lastPathComponent)
            try FileManager.default.moveItem(at: downloaded, to: whole)
            return whole
        }
    }
}

/// A preview, Save As and Copy can be reading the same attachment. Closing
/// the preview cancels the Hub read only when it loses its last reader.
@MainActor final class AttachmentDownloads {
    private struct Transfer {
        let task: Task<URL, Error>
        var readers: Set<UUID> = []
    }
    private var running: [UUID: Transfer] = [:]

    func file(_ id: UUID, read: @escaping @MainActor () async throws -> URL) async throws -> URL {
        try Task.checkCancellation()
        let reader = UUID()
        var transfer = running[id] ?? Transfer(task: Task {
            try Task.checkCancellation()
            return try await read()
        })
        transfer.readers.insert(reader)
        running[id] = transfer
        let task = transfer.task
        defer { release(reader, from: id) }
        return try await withTaskCancellationHandler {
            let file = try await task.value
            try Task.checkCancellation()
            return file
        } onCancel: {
            Task { @MainActor in self.release(reader, from: id) }
        }
    }

    private func release(_ reader: UUID, from id: UUID) {
        guard running[id]?.readers.remove(reader) != nil, running[id]?.readers.isEmpty == true else { return }
        running.removeValue(forKey: id)?.task.cancel()
    }
}

extension LinkAttachment {
    /// Only hide live cards the Hub excludes. A pending status or an older Hub leaves them in place.
    func isShown(on status: LinkStatus?) -> Bool {
        guard let status, !status.offersComputers || !status.offersNoodlets, let url else { return true }
        switch CompanionLink(url) {
        case .computer: return status.offersComputers
        case .noodlet: return status.offersNoodlets
        case .browser, nil: return true
        }
    }
}

extension HubChats {
    var offersComputers: Bool { pairing.status?.offersComputers != false }
    var spaceKey: String? { pairing.hub?.key.spaceKey }
}
