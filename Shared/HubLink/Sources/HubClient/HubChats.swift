// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Observation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// A temporary audio file owned by the composer and, after Send, the outbox until delivery or deletion.
public final class VoiceUpload: Sendable {
    public let url: URL
    public let voice: LinkVoice

    public init(wave: Data, voice: LinkVoice) throws {
        self.voice = voice
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = folder.appendingPathComponent("Voice message.wav")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try wave.write(to: url) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

/// A bot's own conversation or a group's, as the list shows it.
public enum HubThread: Equatable, Sendable {
    case bot(LinkBot), group(LinkGroup)

    public var id: UUID {
        switch self {
        case .bot(let bot): bot.id
        case .group(let group): group.id
        }
    }

    /// A group's ID is its conversation's.
    public var conversationID: UUID {
        switch self {
        case .bot(let bot): bot.conversationID
        case .group(let group): group.id
        }
    }

    public var name: String {
        switch self {
        case .bot(let bot): bot.draft.name
        case .group(let group): group.draft.name
        }
    }

    public var about: String {
        switch self {
        case .bot(let bot): bot.draft.publicDescription
        case .group(let group): group.draft.publicDescription
        }
    }

    public var createdAt: Date {
        switch self {
        case .bot(let bot): bot.createdAt
        case .group(let group): group.createdAt
        }
    }

    public var readUpTo: Date? {
        switch self {
        case .bot(let bot): bot.readUpTo
        case .group(let group): group.readUpTo
        }
    }

    /// When its user pinned it on the Hub, for all their devices.
    public var pinnedAt: Date? {
        switch self {
        case .bot(let bot): bot.pinnedAt
        case .group(let group): group.pinnedAt
        }
    }

    /// The background every device shows behind its conversation, if it has one.
    public var background: LinkBackground? {
        switch self {
        case .bot(let bot): bot.background
        case .group(let group): group.background
        }
    }

    public var isArchived: Bool {
        switch self {
        case .bot(let bot): bot.archivedAt != nil
        case .group(let group): group.archivedAt != nil
        }
    }

    public var bot: LinkBot? {
        if case .bot(let bot) = self { bot } else { nil }
    }

    public var group: LinkGroup? {
        if case .group(let group) = self { group } else { nil }
    }
}

/// One Hub's bots, groups and conversations, as this device last heard them. Nothing is kept on disk but the
/// pairing itself: each launch asks the Hub again, as a window onto it.
@MainActor @Observable public final class HubChats: Identifiable {
    public let pairing: HubPairing
    public internal(set) var bots: [LinkBot] = []
    public internal(set) var groups: [LinkGroup] = []
    /// This user's tool connections, computers and browsers on the Hub, which bots use when assigned.
    public internal(set) var connections: [LinkConnection] = []
    /// Whose list was received, so a previous list cannot authorize showing a saved screen.
    public internal(set) var computerListUserID: UUID?
    public internal(set) var computers: [LinkComputer] = []
    public internal(set) var browsers: [LinkBrowser] = []
    /// A device showing the Library reloads its cached list on this signal and when it reconnects.
    public private(set) var noodletRevision = 0
    /// Each conversation's messages this device has, oldest first.
    public internal(set) var conversations: [UUID: [LinkMessage]] = [:]
    /// Where the earliest message here sits in each conversation; above zero, earlier ones wait on the Hub.
    public private(set) var start: [UUID: Int] = [:]
    /// How far each conversation was read, here or on another device.
    public private(set) var readUpTo: [UUID: Date] = [:]
    /// A failed group request is not evidence that the groups no longer exist.
    public private(set) var completeConversationIDs: Set<UUID>?
    public private(set) var isLoaded = false
    public private(set) var isConnected = false
    public private(set) var error: String?
    /// Your messages the Hub does not have yet, with why the last try failed, if it did.
    public internal(set) var unsent: [UUID: String?] = [:]
    public private(set) var sending: Set<UUID> = []
    /// Called with each bot's message, and each notice from the Hub's admin, as it arrives live: not those already
    /// here when a conversation first loads, nor earlier pages, nor what was read on another device.
    @ObservationIgnored public var onArrival: ((LinkMessage) -> Void)?
    /// Called with a sign-in page this device asked for, to open in the browser.
    @ObservationIgnored public var onSignInPage: ((UUID, URL) -> Void)?
    /// When the person said they would be back, and their note, if they are away.
    public internal(set) var ownerAway: LinkOwnerAway?
    /// The conversation on screen, which loads first when everything syncs.
    @ObservationIgnored public var shownConversation: UUID?
    @ObservationIgnored let reactionSync = HubReactionSync()
    /// Where the next page of each conversation starts: it stops at a message the bot has not taken yet, so that
    /// message comes again until it shows as delivered.
    @ObservationIgnored private var next: [UUID: Int] = [:]
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored var retryPauses: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(15)]
    static let pageSize = 50

    public nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

    public init(pairing: HubPairing, pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.pairing = pairing
        self.pause = pause
    }

    public var hubName: String { pairing.status?.hubName ?? pairing.hub?.name ?? "Hub" }

    public var threads: [HubThread] { bots.map(HubThread.bot) + groups.map(HubThread.group) }

    /// Archived bots and groups are left out until brought back elsewhere.
    public var listedThreads: [HubThread] { threads.filter { !$0.isArchived } }

    public func thread(_ id: UUID) -> HubThread? { threads.first { $0.id == id } }

    public func messages(of thread: HubThread) -> [LinkMessage] { conversations[thread.conversationID] ?? [] }

    public func hasEarlier(_ thread: HubThread) -> Bool { (start[thread.conversationID] ?? 0) > 0 }

    /// When the conversation last moved, or the bot or group was made.
    public func recency(of thread: HubThread) -> Date { messages(of: thread).last?.createdAt ?? thread.createdAt }

    /// Whether a bot has written since the conversation was last read on any of the person's devices.
    public func isUnread(_ thread: HubThread) -> Bool {
        guard let reply = messages(of: thread).last(where: { if case .bot = $0.author { true } else { false } }) else { return false }
        return readUpTo[thread.conversationID].map { reply.createdAt > $0 } ?? true
    }

    /// How a conversation notifies: a group as set on its own or for all groups; a bot's every reply.
    public func notifications(of thread: HubThread) -> LinkNotifications {
        guard let group = thread.group else { return .all }
        return LinkNotifications.effective(group.notifications, inGroups: pairing.status?.groupNotifications ?? .all)
    }

    /// Unread, and not a muted group, whose row only dims its dot.
    public func countsAsUnread(_ thread: HubThread) -> Bool { isUnread(thread) && notifications(of: thread) != .muted }

    /// Why nothing can be sent here, shown in place of the composer's prompt.
    public func composerUnavailableReason(for thread: HubThread) -> String? {
        switch thread {
        case .bot(let bot):
            return bot.archivedAt == nil ? nil : "\(bot.draft.name) is archived"
        case .group(let group):
            if group.archivedAt != nil { return "This group is archived" }
            let members = members(of: group)
            return !members.isEmpty && members.allSatisfy({ $0.archivedAt != nil }) ? "Every bot in this group is archived" : nil
        }
    }

    public func members(of group: LinkGroup) -> [LinkBot] { group.draft.botIDs.compactMap { id in bots.first { $0.id == id } } }

    /// Who wrote a message, as every device names them.
    public func authorName(of message: LinkMessage, in thread: HubThread) -> String {
        LinkAuthorName.of(message, bots: bots, hosted: groups.flatMap { $0.hostedMembers ?? [] }, conversation: thread.name,
                          isGroup: thread.group != nil)
    }

    /// How far your message got.
    public func delivery(of message: LinkMessage) -> String? {
        guard message.author == .you else { return nil }
        if sending.contains(message.id) { return "Sending…" }
        if unsent[message.id] != nil { return "Not delivered" }
        return message.delivered ? nil : "Sent"
    }

    // MARK: Following the Hub

    /// Follows the Hub's changes until cancelled: the live stream opens first and everything loads beside it.
    /// After a failure it waits longer each time.
    public func follow() async {
        await pairing.follow(pause: pause) { await self.listen() }
    }

    public func retryNow() { pairing.networkChanged() }

    private func listen() async -> Bool {
        var opened = false
        do {
            let events = try await pairing.subscribe()
            pairing.refreshOpenNoodlets()
            opened = true
            isConnected = true
            Task { await pairing.refresh(quietly: true) }
            var loading = Task { await catchUp() }
            defer { loading.cancel() }
            for try await event in events {
                do {
                    try await apply(event)
                } catch {
                    self.error = error.localizedDescription
                    loading.cancel()
                    loading = Task { await catchUp() }
                }
            }
            if !Task.isCancelled { throw LinkError("The Hub ended the stream.") }
        } catch let error where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
        isConnected = false
        return opened
    }

    /// Loads what changed while this device was not listening, trying again until the Hub answers.
    private func catchUp() async {
        var backoff = HubBackoff()
        while !Task.isCancelled {
            do {
                try await reload()
                return
            } catch let error where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {
                return
            }
            try? await pause(backoff.next())
        }
    }

    public func apply(_ event: LinkEvent) async throws {
        switch event {
        case .botsChanged:
            try await reload()
        case .groupsChanged:
            let listed = try await listGroups()
            if let failure = await loadChats(groups: listed) { throw failure }
        case .conversationChanged(let id, _):
            try await load(id)
        case .messageChanged(let message):
            // Only a message already here; a new one arrives with its conversation's change.
            guard conversations[message.conversationID]?.contains(where: { $0.id == message.id }) == true else { return }
            reactionSync.changed(message.conversationID)
            settle([message])
            merge([message], into: message.conversationID)
        case .botPhase(let id, let phase):
            if let index = bots.firstIndex(where: { $0.id == id }), bots[index].phase != phase { bots[index].phase = phase }
        case .readChanged(let id, let upTo):
            noteRead(id, upTo: upTo)
        case .pinChanged(let id, let pinnedAt):
            if let index = bots.firstIndex(where: { $0.conversationID == id }) { bots[index].pinnedAt = pinnedAt }
            if let index = groups.firstIndex(where: { $0.id == id }) { groups[index].pinnedAt = pinnedAt }
        case .notificationsChanged(let id, let level):
            if let index = groups.firstIndex(where: { $0.id == id }) { groups[index].notifications = level == .default ? nil : level }
        case .groupNotificationsChanged(let level):
            pairing.groupNotificationsChanged(to: level)
        case .connectionsChanged:
            try await loadConnections()
        case .computersChanged:
            try await loadComputers()
        case .browsersChanged:
            try await loadBrowsers()
        case .signInPage(let id, let url):
            // Only a web page, for a sign-in this device started.
            if pairing.takeSignInPage(for: id, url: url) { onSignInPage?(id, url) }
        case .backgroundChanged(let id, let background):
            keep(background, for: id)
        case .noodletDataChanged(let id, let path, let personal, let pageID):
            pairing.noodletDataChanged(id, path: path, personal: personal, pageID: pageID)
        case .noodletsChanged:
            noodletRevision &+= 1
        case .computerCreated, .surfaceOpened,
             .surfaceFailed, .surfaceControls, .usersChanged, .effectWaiting, .callRinging, .callStopped,
             // Only a device that runs bots gets these.
             .hostedNote, .hostedDecision, .hostedApprovalDecision:
            return
        }
    }

    /// Loads the bots and groups and what is new in their conversations. One conversation that does not load
    /// is left as it was, to load next time, and says why in `error`; the rest still load.
    public func reload() async throws {
        guard case .bots(let listed) = try await pairing.request(.bots) else { throw LinkError("The Hub sent an unexpected answer.") }
        setBots(pairing.keptPictures(listed))
        // How far each was read, here or elsewhere, before what came meanwhile loads: a reply read on another device
        // while this one was away is not new to anyone.
        for bot in listed { if let upTo = bot.readUpTo { noteRead(bot.conversationID, upTo: upTo) } }
        // A Hub from before groups does not know the request; it has none to show.
        let groupResult = try? await listGroups()
        let listedGroups = groupResult ?? []
        let ids = groupResult.map { groups in Set(listed.map(\.conversationID) + groups.map(\.id)) }
        if completeConversationIDs != ids { completeConversationIDs = ids }
        let failure = await loadChats(bots: listed, groups: listedGroups)
        try Task.checkCancellation()
        let kept = Set(threads.map(\.conversationID))
        for gone in conversations.keys where !kept.contains(gone) {
            conversations[gone] = nil
            start[gone] = nil
            next[gone] = nil
            reactionSync.forget(gone)
        }
        if !isLoaded { isLoaded = true }
        forgetUnusedBackgrounds()
        error = failure?.localizedDescription
        // The Hub answers again: a message that did not go through goes now.
        for id in unsent.keys { await deliver(id, pauses: [.zero]) }
        // Chats work even when the Hub cannot list tools.
        await loadTools()
        // Pictures come after the chats show, each fetched once.
        await pairing.fetchPictures(listed)
        if bots.map(\.id) == listed.map(\.id) { setBots(pairing.keptPictures(bots)) }
    }

    /// Only a list that changed is set, so a sync that brings nothing new draws nothing again.
    func setBots(_ list: [LinkBot]) {
        if list != bots { bots = list }
    }

    private func listGroups() async throws -> [LinkGroup] {
        guard case .groups(let listed) = try await pairing.request(.groups) else { throw LinkError("The Hub sent an unexpected answer.") }
        if groups != listed { groups = listed }
        for group in listed { if let upTo = group.readUpTo { noteRead(group.id, upTo: upTo) } }
        return listed
    }

    private func noteRead(_ conversationID: UUID, upTo: Date) {
        guard (readUpTo[conversationID] ?? .distantPast) < upTo else { return }
        readUpTo[conversationID] = upTo
    }

    /// Tells the Hub the conversation is read up to its latest message, so every device shows it read.
    public func markRead(_ thread: HubThread) {
        let id = thread.conversationID
        guard let latest = messages(of: thread).last(where: { unsent[$0.id] == nil }),
              (readUpTo[id] ?? .distantPast) < latest.createdAt else { return }
        noteRead(id, upTo: latest.createdAt)
        let mark = LinkReadMark(conversationID: id, messageID: latest.id)
        Task { _ = try? await pairing.request(.markRead(mark)) }
    }

    // MARK: Messages

    private func load(_ conversationID: UUID) async throws {
        let (pages, failure) = try await fetch(conversationID)
        apply(pages, to: conversationID)
        if let failure { throw failure }
    }

    private static func isPending(_ message: LinkMessage) -> Bool { message.author == .you && !message.delivered }

    /// The newest page of a conversation not loaded before, or every page from where the last load stopped.
    private func fetch(_ conversationID: UUID) async throws -> (pages: [LinkMessages], failure: (any Error)?) {
        guard var at = next[conversationID] else {
            return ([try await page(LinkMessagePage(conversationID: conversationID, limit: Self.pageSize))], nil)
        }
        var pages: [LinkMessages] = []
        while true {
            let page: LinkMessages
            do {
                page = try await self.page(LinkMessagePage(conversationID: conversationID, after: at, limit: 2 * Self.pageSize))
            } catch {
                if pages.isEmpty { throw error }
                return (pages, error)
            }
            pages.append(page)
            at += page.messages.count
            if page.messages.contains(where: Self.isPending) || page.messages.isEmpty || at >= page.count { return (pages, nil) }
        }
    }

    /// Merges what a load brought, and tells `onArrival` of each reply new to a conversation this device had loaded
    /// before and not read past.
    private func apply(_ pages: [LinkMessages], to conversationID: UUID) {
        let known = conversations[conversationID].map { Set($0.map(\.id)) }
        applyPages(pages, to: conversationID)
        guard let known, let onArrival else { return }
        let read = readUpTo[conversationID] ?? .distantPast
        for message in pages.flatMap(\.messages) where !known.contains(message.id) && message.createdAt > read {
            if case .bot = message.author { onArrival(message) } else if message.isAdminNotice, isFirstTelling(message) { onArrival(message) }
        }
    }

    /// The admin's notices announced, by what they say, with when each was sent: one to everyone lands in each
    /// conversation as a message of its own, sent at about the same moment, and is announced once. The Hub gives them
    /// no ID of their own, so the same words sent minutes apart are told apart by when they were sent.
    @ObservationIgnored private var toldNotices: [String: [Date]] = [:]

    private func isFirstTelling(_ notice: LinkMessage) -> Bool {
        let earlier = toldNotices[notice.body] ?? []
        guard !earlier.contains(where: { abs($0.timeIntervalSince(notice.createdAt)) < 120 }) else { return false }
        // Only the latest few of each are kept; a notice repeats rarely.
        toldNotices[notice.body] = Array((earlier + [notice.createdAt]).suffix(8))
        return true
    }

    private func applyPages(_ pages: [LinkMessages], to conversationID: UUID) {
        for page in pages {
            settle(page.messages)
            merge(page.messages, into: conversationID)
            // The newest page of a conversation loaded for the first time says where it starts.
            var at = next[conversationID] ?? page.start ?? 0
            if next[conversationID] == nil { start[conversationID] = at }
            if let pending = page.messages.firstIndex(where: Self.isPending) {
                next[conversationID] = at + pending
                return
            }
            at += page.messages.count
            next[conversationID] = at
        }
    }

    /// How many conversations load at once when everything syncs.
    static let loadingWidth = 4

    private func loadChats(bots: [LinkBot] = [], groups: [LinkGroup]) async -> Error? {
        await reactionSync.load(bots: bots, groups: groups, messages: { conversations[$0] },
                                loadPages: loadConversations, request: pairing.request,
                                replace: { conversations[$1] = $0 })
    }

    /// Loads what is new in each conversation, the one on screen first. Why the first that did not load failed.
    private func loadConversations(_ ids: [UUID]) async -> Error? {
        var failure: Error?
        var rest = ids[...]
        if let shown = shownConversation, let index = rest.firstIndex(of: shown) {
            rest.remove(at: index)
            do { try await load(shown) } catch { failure = error }
        }
        let results = await withTaskGroup(of: Fetched.self) { group in
            var results: [Fetched] = []
            for _ in 0..<Self.loadingWidth {
                guard let id = rest.popFirst() else { break }
                group.addTask { await self.fetched(id) }
            }
            while let result = await group.next() {
                results.append(result)
                if let id = rest.popFirst() { group.addTask { await self.fetched(id) } }
            }
            return results
        }
        for result in results {
            apply(result.pages, to: result.id)
            if let failed = result.failure { failure = failure ?? failed }
        }
        return failure
    }

    /// What one conversation's load brought, and why it stopped short, if it did.
    private struct Fetched: Sendable {
        let id: UUID
        var pages: [LinkMessages] = []
        var failure: (any Error)?
    }

    private func fetched(_ id: UUID) async -> Fetched {
        do {
            let (pages, failure) = try await fetch(id)
            return Fetched(id: id, pages: pages, failure: failure)
        } catch {
            return Fetched(id: id, failure: error)
        }
    }

    /// Loads the page before the earliest message here.
    public func loadEarlier(_ thread: HubThread) async throws {
        let id = thread.conversationID
        guard let first = start[id], first > 0 else { return }
        let page = try await self.page(LinkMessagePage(conversationID: id, before: first, limit: Self.pageSize))
        settle(page.messages)
        merge(page.messages, into: id)
        start[id] = page.start ?? 0
    }

    private func page(_ request: LinkMessagePage) async throws -> LinkMessages {
        guard case .messages(let page) = try await pairing.request(.messagePage(request)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return page
    }

    /// Messages arriving in any order keep the conversation's order.
    func merge(_ messages: [LinkMessage], into conversationID: UUID) {
        let before = conversations[conversationID]
        guard !messages.isEmpty || before == nil else { return }
        var list = before ?? []
        for message in messages {
            if let index = list.firstIndex(where: { $0.id == message.id }) { list[index] = message } else { list.append(message) }
        }
        let merged = list.enumerated()
            .sorted { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) }
            .map(\.element)
        if merged != before { conversations[conversationID] = merged }
    }

    // MARK: Sending

    /// A message waiting for the Hub, with its files, which go up first.
    private struct Outgoing {
        var message: LinkOutgoingMessage
        var recording: VoiceUpload?
        var files: [(file: HubDraftFile, attachment: LinkAttachment)]
    }

    @ObservationIgnored private var outgoing: [UUID: Outgoing] = [:]

    /// Shows the message at once and sends it, files first, trying again after short pauses while nothing newer has
    /// come. A message of files alone says how many, as on the Mac and phone.
    /// `interrupt` ends the turn a bot is working on, so it reads the message at once, as Send Immediately does.
    /// `task` is one of the bot's tasks the message is about.
    public func send(_ text: String, files: [URL] = [], recording: VoiceUpload? = nil, to thread: HubThread, about task: UUID? = nil, interrupt: Bool = false)
        async throws {
        try await send(text, attachments: files.map(HubDraftFile.init), recording: recording, to: thread, about: task, interrupt: interrupt)
    }

    /// Keep temporary files with their message until it goes through or the person discards it, including retries.
    public func send(_ text: String, attachments: [HubDraftFile], recording: VoiceUpload? = nil, to thread: HubThread, about task: UUID? = nil,
                     interrupt: Bool = false)
        async throws {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty || !attachments.isEmpty || recording != nil else { return }
        var attached = try attachments.map { file in
            let url = file.url
            return (file: file, attachment: LinkAttachment(
                id: UUID(), filename: url.lastPathComponent, mediaType: Self.mediaType(of: url),
                byteCount: try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0,
                pixelSize: LinkPixelSize(pictureAt: url)))
        }
        if let recording {
            let url = recording.url
            attached.append((HubDraftFile(url), LinkAttachment(
                id: UUID(), filename: url.lastPathComponent, mediaType: "audio/wav",
                byteCount: try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, voice: recording.voice)))
        }
        let body = !typed.isEmpty ? typed : "Sent \(attached.count) attachment\(attached.count == 1 ? "" : "s")"
        let message = LinkOutgoingMessage(conversationID: thread.conversationID, id: UUID(), body: body,
                                          attachmentIDs: attached.map(\.attachment.id), taskID: task, interrupt: interrupt ? true : nil)
        outgoing[message.id] = Outgoing(message: message, recording: recording, files: attached)
        unsent[message.id] = .some(nil)
        merge([LinkMessage(id: message.id, conversationID: message.conversationID, author: .you, body: body,
                           createdAt: Date(), delivered: false, attachments: attached.map(\.attachment))], into: message.conversationID)
        await deliver(message.id, pauses: retryPauses)
    }

    public static func mediaType(of url: URL) -> String {
        #if canImport(UniformTypeIdentifiers)
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        #else
        mediaTypes[url.pathExtension.lowercased()] ?? "application/octet-stream"
        #endif
    }

    #if !canImport(UniformTypeIdentifiers)
    /// The kinds of file people send most, as the Mac names them, where there are no system file types to ask.
    private static let mediaTypes = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "heic": "image/heic",
        "webp": "image/webp", "svg": "image/svg+xml", "pdf": "application/pdf", "txt": "text/plain",
        "md": "text/markdown", "json": "application/json", "html": "text/html", "htm": "text/html", "csv": "text/csv",
        "xml": "application/xml", "zip": "application/zip", "gz": "application/gzip", "tar": "application/x-tar",
        "mp4": "video/mp4", "mov": "video/quicktime", "m4a": "audio/x-m4a", "mp3": "audio/mpeg", "wav": "audio/wav",
    ]
    #endif

    /// Tries a message that did not go through again, if nothing newer has come since.
    public func tryAgain(_ message: LinkMessage) async {
        guard canTryAgain(message) else { return }
        await deliver(message.id, pauses: [.zero])
    }

    /// Only the newest: out of its place, a message may no longer make sense.
    public func canTryAgain(_ message: LinkMessage) -> Bool {
        unsent[message.id] != nil && !sending.contains(message.id) && conversations[message.conversationID]?.last?.id == message.id
    }

    /// Takes back a message that did not go through.
    public func deleteUnsent(_ message: LinkMessage) {
        guard unsent[message.id] != nil, !sending.contains(message.id) else { return }
        unsent[message.id] = nil
        outgoing[message.id] = nil
        conversations[message.conversationID]?.removeAll { $0.id == message.id }
    }

    /// It goes with the same ID each time, so a Hub that took it already keeps the one copy.
    private func deliver(_ id: UUID, pauses: [Duration]) async {
        guard !sending.contains(id) else { return }
        sending.insert(id)
        defer { sending.remove(id) }
        for delay in pauses {
            try? await pause(delay)
            // Out of its place, a message may no longer make sense.
            guard let waiting = outgoing[id], conversations[waiting.message.conversationID]?.last?.id == id else { return }
            let conversationID = waiting.message.conversationID
            do {
                // Files first: the Hub refuses a message that points at a file it lacks.
                for (file, attachment) in waiting.files { try await pairing.upload(file.url, as: attachment, to: conversationID) }
                guard case .message(let sent) = try await pairing.request(.send(waiting.message)) else {
                    throw LinkError("The Hub sent an unexpected answer.")
                }
                settle([sent])
                merge([sent], into: conversationID)
                return
            } catch {
                unsent[id] = .some(error.localizedDescription)
            }
        }
    }

    /// Your messages the Hub now has need no sending again.
    private func settle(_ messages: [LinkMessage]) {
        for message in messages where unsent[message.id] != nil {
            unsent[message.id] = nil
            outgoing[message.id] = nil
        }
    }

    // MARK: Search

    /// Each message in the person's conversations on this Hub that says the term, newest first. The Hub
    /// searches, so it finds what this device has not fetched.
    public func searchMessages(_ search: ConversationSearch) async throws -> [LinkMessageMatch] {
        guard case .messageMatches(let matches) = try await pairing.request(.searchMessages(LinkMessageSearch(term: search.term))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return matches
    }

    public func searchCandidate<ID>(_ thread: HubThread, id: ID) -> ConversationSearch.Candidate<ID> {
        .init(id: id, isGroup: thread.group != nil, name: thread.name, about: thread.about,
              members: thread.group.map { members(of: $0).map(\.draft.name) } ?? [])
    }
}

/// A file in a draft. Only a pasted picture owns its file; a dropped original always stays where it was.
public final class HubDraftFile: Sendable {
    public let url: URL
    private let temporary: Bool

    public init(_ url: URL) {
        self.url = url
        temporary = false
    }

    public static let pictureLimit = 50 * 1024 * 1024

    public init(png: Data, in directory: URL) throws {
        guard png.count <= Self.pictureLimit else { throw LinkError("The clipboard image is larger than 50 MB.") }
        guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw LinkError("The clipboard has no PNG image.") }
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = folder.appendingPathComponent("Pasted Image.png")
        temporary = true
        do { try png.write(to: url, options: .withoutOverwriting) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit {
        if temporary { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }
}
