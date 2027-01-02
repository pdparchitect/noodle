// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import HubLink
import NoodleBrand
import NoodlePatch
import NoodletRuntime
import NoodleWallpaperCore
import PhotosUI
import SwiftUI

/// A conversation this phone shows: a bot's own, or a group's.
protocol HubConversation: Identifiable where ID == UUID {
    var conversationID: UUID { get }
    var createdAt: Date { get }
    var readUpTo: Date? { get }
    var name: String { get }
    var about: String { get }
    var background: LinkBackground? { get }
}

extension LinkBot: HubConversation {
    var name: String { draft.name }
    var about: String { draft.publicDescription }
}

extension LinkGroup: HubConversation {
    /// A group's ID is its conversation's.
    var conversationID: UUID { id }
    var name: String { draft.name }
    var about: String { draft.publicDescription }
}

/// A row of the list and the conversation it opens.
enum HubThread: HubConversation, Equatable {
    case bot(LinkBot), group(LinkGroup)

    private var conversation: any HubConversation {
        switch self {
        case .bot(let bot): bot
        case .group(let group): group
        }
    }

    var id: UUID { conversation.id }
    var conversationID: UUID { conversation.conversationID }
    var createdAt: Date { conversation.createdAt }
    var readUpTo: Date? { conversation.readUpTo }
    var name: String { conversation.name }
    var about: String { conversation.about }
    var background: LinkBackground? { conversation.background }

    var bot: LinkBot? {
        if case .bot(let bot) = self { bot } else { nil }
    }

    var group: LinkGroup? {
        if case .group(let group) = self { group } else { nil }
    }
}

/// A change count observed on its own, for state kept per conversation or per bot or group.
@MainActor @Observable final class ObservedRevision {
    var value = 0
}

/// A Hub's last sync, kept on the phone so its chats show at once on the next launch while the Hub is asked again.
struct ChatsCache: Codable, Sendable {
    var agents: [LinkBot]
    var groups: [LinkGroup]?
    var conversations: [UUID: [LinkMessage]]
    var read: [UUID: Int]
    var start: [UUID: Int]?
    var computers: [LinkComputer]?
    var browsers: [LinkBrowser]?
    var reactionCursors: [UUID: LinkReactionCursor]?

    /// Apply only this window's edits to the shared copy. Messages and their paging positions belong together.
    func applyingChanges(since previous: ChatsCache, to latest: ChatsCache) -> ChatsCache {
        var result = latest
        if agents != previous.agents { result.agents = agents }
        if groups != previous.groups { result.groups = groups }
        if computers != previous.computers { result.computers = computers }
        if browsers != previous.browsers { result.browsers = browsers }
        for id in Set(previous.conversations.keys).union(conversations.keys)
        where previous.conversations[id] != conversations[id] || previous.read[id] != read[id] || previous.start?[id] != start?[id]
            || previous.reactionCursors?[id] != reactionCursors?[id] {
            if result.reactionCursors == nil { result.reactionCursors = [:] }
            result.reactionCursors?[id] = reactionCursors?[id]
            result.conversations[id] = conversations[id]
            result.read[id] = read[id]
            if result.start == nil { result.start = [:] }
            result.start?[id] = start?[id]
        }
        return result
    }

    /// The messages kept of each conversation; earlier ones load again as the person scrolls back.
    static let keptMessages = 200

    /// Each conversation's latest messages alone, starting that much later.
    func trimmed(to limit: Int = keptMessages) -> ChatsCache {
        var trimmed = self
        var start = self.start ?? [:]
        for (id, messages) in conversations where messages.count > limit {
            trimmed.conversations[id] = Array(messages.suffix(limit))
            start[id] = (start[id] ?? 0) + messages.count - limit
        }
        trimmed.start = start
        return trimmed
    }
}

/// Reads and writes a Hub's `chats.json` off the main thread. A save keeps only the newest copy and writes it once a
/// moment later, so a burst of changes, as when the app comes back, costs one write; reading first writes a copy still
/// waiting, so it never misses the latest.
final class ChatsCacheFile: @unchecked Sendable {
    /// How long a save waits for more changes before writing.
    static let delay: TimeInterval = 2
    let url: URL
    private let queue = DispatchQueue(label: "Noodle chats cache", qos: .utility)
    private var waiting: ChatsCache?
    private var scheduled = false
    private var preloaded: ChatsCache??
    private var lastWriter: UUID?
    private var hasMultipleWriters = false

    private init(url: URL) { self.url = url }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [URL: ChatsCacheFile] = [:]

    /// One for each file, so whatever reads it sees what was saved there, however recently.
    static func at(_ url: URL) -> ChatsCacheFile {
        lock.withLock {
            if let file = files[url] { return file }
            let file = ChatsCacheFile(url: url)
            files[url] = file
            return file
        }
    }

    /// Starts reading at once, off the main thread, so the chats are ready by the time the list asks for them.
    func preload() {
        queue.async { [self] in
            guard preloaded == nil, waiting == nil else { return }
            preloaded = .some(Self.read(url))
        }
    }

    /// What was last saved: as `preload` read it, or read now.
    func load() -> ChatsCache? {
        queue.sync {
            writeWaiting()
            defer { preloaded = nil }
            if let preloaded { return preloaded }
            return Self.read(url)
        }
    }

    func save(_ chats: ChatsCache, since previous: ChatsCache? = nil, writer: UUID? = nil) {
        queue.async { [self] in
            if let lastWriter, lastWriter != writer { hasMultipleWriters = true }
            lastWriter = writer
            if hasMultipleWriters, let previous, let latest = waiting ?? Self.read(url) {
                waiting = chats.applyingChanges(since: previous, to: latest)
            } else {
                waiting = chats
            }
            preloaded = nil
            guard !scheduled else { return }
            scheduled = true
            queue.asyncAfter(deadline: .now() + Self.delay) { [self] in writeWaiting() }
        }
    }

    /// Writes a copy still waiting now, as when the app goes to the background.
    func flush() {
        queue.async { [self] in writeWaiting() }
    }

    /// On the queue.
    private func writeWaiting() {
        guard let chats = waiting else { return }
        waiting = nil
        scheduled = false
        try? JSONEncoder().encode(chats.trimmed()).write(to: url, options: .atomic)
        preloaded = nil
    }

    private static func read(_ url: URL) -> ChatsCache? {
        try? JSONDecoder().decode(ChatsCache.self, from: Data(contentsOf: url))
    }
}

extension SpaceList {
    /// The spaces the person made and All's pins, as this phone keeps them.
    static let phone = SpaceList(file: URL.applicationSupportDirectory.appendingPathComponent("spaces.json"))
}

/// A phone has no local conversations. A member is already the ID the phone needs, including its Hub key.
extension Spaces {
    var phoneMembers: Set<CustomSpace.Member>? {
        guard shownCustom != nil else { return nil }
        return conversationIDs(all: [], onHubs: [], onHub: { _ in [] }, resolve: CustomSpace.Member.init)
    }

    var phonePins: [CustomSpace.Member]? { customPins(resolve: CustomSpace.Member.init) }

    @MainActor func selectedHub(in chats: [HubChats]) -> HubChats? {
        guard case .hub(let key) = shown else { return nil }
        return chats.first { CurrentHub.space(of: $0.pairing) == key }
    }
}

enum WidgetLibraryState {
    case loading, loaded, unreachable

    /// Only the first Library response may still satisfy a tap on a missing item.
    func discardMissingNoodlet(_ route: inout NotificationRoute?) -> String? {
        guard route?.noodlet != nil, self != .loading else { return nil }
        route = nil
        return self == .unreachable ? "Couldn’t reach the Hub for this noodlet." : "This noodlet is no longer available."
    }
}

/// The bots and groups this phone's user keeps on the Hub and their conversations, kept current from the Hub's events.
@MainActor @Observable final class HubChats: HubPins {
    let pairing: HubPairing
    /// The person's own noodlets there.
    let library: HubLibrary
    @ObservationIgnored var localStores: [URL: NoodletSaves] = [:]
    var saveStatus: [URL: NoodletSaves.Status] = [:]
    @ObservationIgnored let linkPreviews: LinkPreviews
    private(set) var agents: [LinkBot] = [] { didSet { indexThreads(); toolCards.ownersChanged(agents) } }
    private(set) var groups: [LinkGroup] = [] { didSet { indexThreads() } }
    /// The user's bots that their devices run and keep on the Hub, which may join their groups there.
    private(set) var hostedMembers: [LinkHostedMember] = []
    /// The bots and groups by ID, each observed on its own through `thread(_:)` and `agent(_:)`, so a bot's status
    /// changing draws its own conversation again and no other, as on the Mac.
    @ObservationIgnored private var threadsByID: [UUID: HubThread] = [:]
    /// Each bot's or group's ID by its conversation's.
    @ObservationIgnored private var threadIDs: [UUID: UUID] = [:]
    @ObservationIgnored private var threadRevisions: [UUID: ObservedRevision] = [:]
    var error: String?
    /// Whether the list is known: from the last sync saved on this phone, or from the Hub itself.
    private(set) var isLoaded = false
    // Cached chats can be loaded before the first Library response, even when both lists are empty.
    private(set) var libraryState = WidgetLibraryState.loading
    private var toolsArrived = false
    @ObservationIgnored private var fetchingList: Task<Void, Error>?
    var loadingGames: Bool { libraryState == .loading && library.noodlets.isEmpty }
    var loadingLibrary: Bool {
        loadingGames || (!isLoaded && !toolsArrived && libraryState != .unreachable)
    }
    /// Keeps All's pins; those of the Hub's own space are its bots' and groups' `pinnedAt`.
    @ObservationIgnored private let spaceList: SpaceList
    /// When each conversation was last read on this phone. Nil until the first sync after installing, which
    /// starts from the Hub's read marks and counts the rest of what is already there as read.
    private var seen: [UUID: Date]? { didSet { messageRevision &+= 1 } }
    private(set) var messageRevision = 0
    private(set) var listRevision = 0
    private(set) var threadRevision = 0
    /// Unsent text, by conversation, kept on this phone.
    private var drafts: [UUID: String] = [:]
    /// The small copies of backgrounds this phone fetched, by name.
    private var fetchedBackgrounds: Set<String> = []
    /// Each conversation's messages, observed one conversation at a time through `messages(of:)`, so a conversation on
    /// screen is not drawn again when another one changes, as on the Mac. Changed only through `setMessages`.
    @ObservationIgnored private var conversations: [UUID: [LinkMessage]] = [:]
    @ObservationIgnored private var conversationRevisions: [UUID: ObservedRevision] = [:]
    @ObservationIgnored let toolCards = ToolCardSession()
    /// This user's tool connections, computers and browsers on the Hub, which bots use when assigned.
    var connections: [LinkConnection] = []
    var computers: [LinkComputer] = []
    var browsers: [LinkBrowser] = []
    var keptComputers = HubKept()
    var keptBrowsers = HubKept()
    /// Counts the Hub saying its users changed, which it tells admins only, so their Users screen can follow.
    private(set) var usersChanges = 0
    /// Conversations where a chat effect may wait on the Hub: it said so, or this phone was away when it might have.
    private(set) var waitingEffects: Set<UUID> = []
    /// Computers being made, waiting for the Hub to say they are ready.
    @ObservationIgnored var making: [UUID: CheckedContinuation<LinkComputer, Error>] = [:]
    /// How far each conversation has been read. It stops at a message the bot has not taken yet,
    /// so that message is read again until it shows as delivered.
    @ObservationIgnored private var read: [UUID: Int] = [:]
    /// Where the earliest message this phone has sits in each conversation; earlier ones load as
    /// the person scrolls back. None means it has them all. Observed with the conversation's messages; changed only
    /// through `setStart`.
    @ObservationIgnored private var start: [UUID: Int] = [:]
    /// Shared cards with their pictures, as fetched when they come into view or read back from this
    /// phone. Dropped under memory pressure, a card is read back again.
    @ObservationIgnored let knownCards: NSCache<NSURL, KnownCard> = {
        let cache = NSCache<NSURL, KnownCard>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    /// Messages in one page: small enough to come quickly, however long the conversation.
    private static let pageSize = 50

    /// The last sync, shown at launch while the Hub is asked again.
    @ObservationIgnored private let cacheFile: ChatsCacheFile

    @ObservationIgnored private let cacheWriter = UUID()
    @ObservationIgnored private var reactionSync = HubReactionSync()
    @ObservationIgnored private var previousCache = ChatsCache(agents: [], groups: [], conversations: [:], read: [:])

    /// Voice calls with this Hub's bots, which the Hub runs.
    @ObservationIgnored private(set) lazy var calls = PhoneCalls(open: { [pairing] start in
        try await pairing.channel(.startCall(start))
    }, decline: { [pairing] id in
        _ = try await pairing.request(.declineCall(id: id))
    })
    /// Which files of each patch the person has viewed, kept on this phone only.
    @ObservationIgnored private lazy var patchReviews = PatchReviewStore(fileURL: pairing.directory.appendingPathComponent("patch-reviews.json"))
    /// Comments waiting above each conversation's composer, kept on this phone until they go with a message.
    @ObservationIgnored private(set) lazy var annotationDrafts = AnnotationDrafts(folder: pairing.directory.appendingPathComponent("Annotation Drafts", isDirectory: true))

    /// Whether the Hub keeps what a comment refers to; an older one would pass on a bare file.
    var canAnnotate: Bool { pairing.status?.keepsAnnotations == true }
    /// Whether the Hub lets the person run noodlets on it and watch them live.
    var streamsNoodlets: Bool { pairing.status?.streamsNoodlets != false }
    /// Whether the Hub and the person's plan include computers; a Hub from before it could say includes them.
    var offersComputers: Bool { pairing.status?.offersComputers != false }
    /// Whether the Hub and the person's plan include browsers; a Hub from before it could say includes them.
    var offersBrowsers: Bool { pairing.status?.offersBrowsers != false }
    /// Whether the Hub and the person's plan include noodlets; a Hub from before it could say includes them.
    var offersNoodlets: Bool { pairing.status?.offersNoodlets != false && library.disabled != true }

    /// Whether the live stream from the Hub is open.
    private(set) var isConnected = false
    /// Whether a try at opening it is under way, rather than a pause before the next.
    private(set) var isConnecting = false
    /// Why the live stream is down, from its last failure until it opens again.
    private(set) var connectionProblem: String?
    private(set) var outage = HubOutage()
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?

    func dismissBanner() {
        outage.dismiss()
        scheduleBanner()
    }

    private func streamChanged(connected: Bool) {
        var updated = outage
        updated.observe(connected: connected, at: Date())
        guard updated != outage else { return }
        outage = updated
        scheduleBanner()
    }

    /// An outage can start or expire in the middle of a long reconnect attempt.
    private func scheduleBanner() {
        bannerTimer?.cancel()
        bannerTimer = nil
        guard let next = outage.nextChange else { return }
        bannerTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            self.outage.advance(to: Date())
            self.scheduleBanner()
        }
    }

    @ObservationIgnored private let networkChanges: @Sendable () -> AsyncStream<Void>
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let backoff: HubBackoff
    /// The conversation on screen, which loads first when everything syncs.
    @ObservationIgnored var shownConversation: UUID?
    /// The message each conversation is to show when it opens, as a task's, until it has. Observed, so a conversation
    /// already open goes there too.
    private var landings: [UUID: UUID] = [:]
    init(pairing: HubPairing, networkChanges: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
         pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         backoff: HubBackoff = HubBackoff(), spaceList: SpaceList = .phone) {
        self.pairing = pairing
        library = HubLibrary(pairing: pairing)
        pairing.requestStarting = { LibraryPictures.shared.requestStarting($0) }
        self.spaceList = spaceList
        self.networkChanges = networkChanges
        self.pause = pause
        self.backoff = backoff
        cacheFile = ChatsCacheFile.at(pairing.directory.appendingPathComponent("chats.json"))
        linkPreviews = LinkPreviews(folder: pairing.directory.appendingPathComponent("Link Previews", isDirectory: true))
        seen = try? JSONDecoder().decode([UUID: Date].self, from: Data(contentsOf: seenURL))
        drafts = (try? JSONDecoder().decode([UUID: String].self, from: Data(contentsOf: draftsURL))) ?? [:]
        fetchedBackgrounds = Set((try? FileManager.default.contentsOfDirectory(atPath: backgroundsFolder.path)) ?? [])
        if let cache = cacheFile.load() {
            previousCache = cache
            agents = cache.agents
            groups = cache.groups ?? []
            conversations = cache.conversations
            read = cache.read
            reactionSync = HubReactionSync(cursors: cache.reactionCursors ?? [:])
            start = cache.start ?? [:]
            computers = pairing.keptPictures(cache.computers ?? [])
            browsers = pairing.keptPictures(cache.browsers ?? [])
            isLoaded = true
        }
        try? refreshUnsent()
        indexThreads()
        dropOldFiles()
        library.onShareRevoked = { [weak self] id in self?.revokeSharedCopy(id) }
        discardLocalCopies(library.streamedIDs)
        Task { [weak self] in await self?.recoverSaves(reconnected: false) }
    }

    /// The live subscription refreshes each Hub on connection and on changes.
    /// Opening another surface joins the initial request, never a second pass.
    func ensureLibrary() async {
        guard libraryState == .loading, !isConnected, !isConnecting else { return }
        await loadLibrary()
    }

    private func loadLibrary(reconnecting: Bool = false) async {
        do {
            try await refreshNoodlets(reconnecting: reconnecting)
            libraryState = .loaded
        } catch {
            if !Task.isCancelled { libraryState = .unreachable }
        }
    }

    private func loadListings() async {
        async let games: Void = loadLibrary(reconnecting: true)
        try? await loadTools()
        toolsArrived = true
        // Reconnect retries a cancelled setup. Loading the connection list alone never triggers cleanup.
        try? await toolCards.discardAbandonedDrafts(in: self)
        await games
    }

    /// An interrupted refresh keeps the last list and its downloads. Only the
    /// Hub's answer can retire an item, including one removed while we were away.
    func refreshNoodlets(reconnecting: Bool = false, force: Bool = false) async throws {
        guard pairing.status?.hasLibrary == true else { return }
        let known = Set(library.noodlets.map(\.id))
        let streamed = library.streamedIDs
        let resuming = library.unavailable == true || library.disabled == true
        if force {
            try await library.refresh()
        } else if let fetchingList {
            try await fetchingList.value
        } else {
            let request = Task { [library] in try await library.refresh() }
            fetchingList = request
            defer { fetchingList = nil }
            try await request.value
        }
        let listed = Set(library.noodlets.map(\.id))
        guard offersNoodlets, NoodletSaves.authoritative(unavailable: library.unavailable, disabled: library.disabled, empty: listed.isEmpty) else { return }
        let newlyStreamed = library.streamedIDs.subtracting(streamed)
        discardLocalCopies(newlyStreamed)
        // Opening a grant also sends noodletsChanged. Do not let it trigger an
        // endless cycle of grant requests if a save was refused for quota.
        if reconnecting || resuming || known != listed || !newlyStreamed.isEmpty {
            Task { await recoverSaves(reconnected: true) }
        }
        let cache = NoodletCache(root: noodletCache)
        for id in known.subtracting(listed) {
            Task { try? await NoodletDownload.discard(id, from: cache) }
        }
    }

    private func discardLocalCopies(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let cache = NoodletCache(root: noodletCache)
        Task {
            for id in ids where library.streamsOnly(id) {
                try? await NoodletDownload.discard(id, from: cache)
            }
        }
        var changed = false
        for (conversation, messages) in conversations {
            var clips = Set<UUID>()
            var cleaned = messages
            for (index, message) in messages.enumerated() {
                for (offset, attachment) in message.attachments.enumerated() {
                    guard let id = attachment.cardNoodletID, ids.contains(id) else { continue }
                    let url = cacheFolder(for: attachment, in: conversation).appendingPathComponent(".card.json")
                    knownCards.removeObject(forKey: url as NSURL)
                    try? FileManager.default.removeItem(at: url)
                    clips.insert(attachment.id)
                    guard var card = attachment.card else { continue }
                    card.image = nil
                    card.icon = nil
                    card.previewRevision = nil
                    card.streamOnly = true
                    cleaned[index].attachments[offset].card = card
                }
            }
            if !clips.isEmpty {
                library.discardCardPreviews(clips, conversationID: conversation)
                if cleaned != messages { setMessages(cleaned, of: conversation); changed = true }
            }
        }
        if changed { saveCache() }
    }

    private var seenURL: URL { pairing.directory.appendingPathComponent("read.json") }
    private var draftsURL: URL { pairing.directory.appendingPathComponent("drafts.json") }
    private var unsentURL: URL { pairing.directory.appendingPathComponent("unsent.json") }

    /// A conversation's background, as its Hub keeps it for every device.
    func background(for conversation: some HubConversation) -> ConversationBackground {
        guard let kept = thread(of: conversation.conversationID)?.background else { return ConversationBackground() }
        return ConversationBackground(preset: kept.preset.flatMap(ConversationBackgroundPreset.init(rawValue:)),
                                      imageFilename: kept.compactFilename,
                                      mediaKind: kept.compactFilename == nil ? nil : kept.mediaKind.flatMap(BackgroundMediaKind.init(rawValue:)) ?? .image)
    }

    /// The small copy of its picture or video, once this phone has it.
    func backgroundImageURL(for conversation: some HubConversation) -> URL? {
        guard let name = thread(of: conversation.conversationID)?.background?.compactFilename, fetchedBackgrounds.contains(name) else { return nil }
        return backgroundsFolder.appendingPathComponent(name)
    }

    /// A gradient or none, for every device.
    func setBackground(_ background: ConversationBackground, for conversation: some HubConversation) async throws {
        guard case .background(let kept) = try await pairing.request(.setBackground(LinkBackgroundChoice(
            conversationID: conversation.conversationID, preset: background.preset?.rawValue))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        keep(kept, for: conversation.conversationID)
    }

    /// A photo, converted as Noodle converts every still background, for every device.
    func setBackground(photo: Data, for conversation: some HubConversation) async throws {
        let jpeg = try BackgroundMedia.jpegData(from: photo)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        try jpeg.write(to: staging, options: .atomic)
        defer { try? FileManager.default.removeItem(at: staging) }
        let kept = try await pairing.uploadBackground(staging, to: conversation.conversationID)
        // The phone already has what it sent.
        if kept.mediaKind == BackgroundMediaKind.image.rawValue, let name = kept.compactFilename {
            try FileManager.default.createDirectory(at: backgroundsFolder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: backgroundsFolder.appendingPathComponent(name))
            try FileManager.default.copyItem(at: staging, to: backgroundsFolder.appendingPathComponent(name))
            fetchedBackgrounds.insert(name)
        }
        keep(kept, for: conversation.conversationID)
    }

    /// A Metal shader file, checked and compiled here first, for every device.
    func setBackground(shader file: URL, for conversation: some HubConversation) async throws {
        try await setBackground(file: PreparedBackgroundFile.prepare(file), for: conversation)
    }

    /// A picture, video or Metal shader, checked and converted here as the Mac does, for every device.
    func setBackground(file prepared: PreparedBackgroundFile, for conversation: some HubConversation) async throws {
        let kept = try await pairing.uploadBackground(prepared.url, to: conversation.conversationID)
        // The phone already has a picture or shader it sent; a video comes down as the Hub's small copy.
        if [BackgroundMediaKind.image, .shader].contains(prepared.kind), kept.mediaKind == prepared.kind.rawValue,
           let name = kept.compactFilename {
            try FileManager.default.createDirectory(at: backgroundsFolder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: backgroundsFolder.appendingPathComponent(name))
            try FileManager.default.copyItem(at: prepared.url, to: backgroundsFolder.appendingPathComponent(name))
            fetchedBackgrounds.insert(name)
        }
        keep(kept, for: conversation.conversationID)
    }

    /// Use as Background: a picture or Metal shader sent in a conversation becomes the background of each one given,
    /// on any joined Hub, as if set in each one's Background settings. A shader is checked and compiled once; the
    /// first that cannot be set stops the rest and says why.
    func useAsBackground(_ attachment: LinkAttachment, in thread: HubThread, for targets: [(HubChats, HubThread)]) async throws {
        let file = try await self.file(for: attachment, in: thread)
        if ShaderSourceFile.isShader(URL(fileURLWithPath: attachment.filename)) {
            let shader = try await PreparedBackgroundFile.prepare(file)
            for (chats, target) in targets { try await chats.setBackground(file: shader, for: target) }
        } else {
            let photo = try Data(contentsOf: file)
            for (chats, target) in targets { try await chats.setBackground(photo: photo, for: target) }
        }
    }

    private func thread(of conversationID: UUID) -> HubThread? {
        // One not listed yet is looked for in, and observed with, the whole list, so it shows once it is.
        guard let id = threadIDs[conversationID] else { return threads.first { $0.conversationID == conversationID } }
        return thread(id)
    }

    private func keep(_ background: LinkBackground, for conversationID: UUID) {
        if let index = agents.firstIndex(where: { $0.conversationID == conversationID }) { agents[index].background = background }
        if let index = groups.firstIndex(where: { $0.id == conversationID }) { groups[index].background = background }
        saveCache()
        forgetOtherBackgrounds()
        Task { await fetchBackgrounds() }
    }

    /// Fetches the small copy of each background this phone does not have yet. One that cannot be
    /// fetched is tried again with the next list.
    private func fetchBackgrounds() async {
        for thread in threads {
            guard let background = thread.background, let media = background.media, let name = background.compactFilename,
                  !fetchedBackgrounds.contains(name) else { continue }
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staging) }
            do {
                try await pairing.downloadBackground(media, of: thread.conversationID, compact: true, to: staging)
                try FileManager.default.createDirectory(at: backgroundsFolder, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: backgroundsFolder.appendingPathComponent(name))
                try FileManager.default.moveItem(at: staging, to: backgroundsFolder.appendingPathComponent(name))
                fetchedBackgrounds.insert(name)
            } catch {}
        }
        forgetOtherBackgrounds()
    }

    private func forgetOtherBackgrounds() {
        let wanted = pairing.forgetBackgrounds(except: threads.compactMap(\.background))
        if !fetchedBackgrounds.isSubset(of: wanted) { fetchedBackgrounds.formIntersection(wanted) }
    }

    private var backgroundsFolder: URL { pairing.backgroundsFolder }

    /// A draft of nothing but blank lines or spaces is no draft: the field comes back empty, at its usual size.
    func draft(for conversation: some HubConversation) -> String {
        let draft = drafts[conversation.conversationID] ?? ""
        return draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draft
    }

    func setDraft(_ text: String, for conversation: some HubConversation) {
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        guard drafts[conversation.conversationID] != kept else { return }
        drafts[conversation.conversationID] = kept
        try? JSONEncoder().encode(drafts).write(to: draftsURL, options: .atomic)
    }

    /// Files waiting above the message field, by conversation, while the app runs: a conversation shown again,
    /// as when an iPad window is resized between one column and two, still has them.
    @ObservationIgnored private var pendingFiles: [UUID: [OutgoingFile]] = [:]

    func pendingFiles(for conversation: some HubConversation) -> [OutgoingFile] { pendingFiles[conversation.conversationID] ?? [] }

    func setPendingFiles(_ files: [OutgoingFile], for conversation: some HubConversation) {
        pendingFiles[conversation.conversationID] = files.isEmpty ? nil : files
    }

    /// The bot's phase as its dot shows it: offline while its Hub does not answer.
    func phase(of agent: LinkBot) -> LinkBotPhase? {
        let status: HubConnection = outage.isOffline ? .notConnected : .connected
        return status.phase(of: agent.phase)
    }

    /// Whether a call can start now. A call needs the bot running, unlike a message, which it picks up later: not
    /// stopped, starting or failed, not paused, and its Hub in reach. A Hub that does not say lets it be tried.
    func canCallNow(_ bot: LinkBot) -> Bool {
        guard bot.canCall, pause(of: bot) == nil else { return false }
        switch phase(of: bot) {
        case .offline, .starting, .failed: return false
        default: return true
        }
    }

    /// Why a bot does not answer for now, as its Hub last listed it while it answers. Nil from a Hub that does not say.
    func pause(of agent: LinkBot) -> LinkBotPause? {
        guard pairing.status?.explainsPauses == true, HubConnection(pairing) != .notConnected else { return nil }
        return self.agent(agent.id)?.pause
    }

    /// Why a conversation's bots do not answer, in its row and over it; nil while they run.
    func pauseSummary(for thread: HubThread, now: Date = Date()) -> String? {
        let paused = Self.pauseSummary(for: thread, members: thread.group.map(members(of:)) ?? [], pause: pause(of:), now: now)
        // A member one of the user's devices runs does not answer while that device is away.
        let offline = (thread.group?.hostedMembers ?? []).filter { !$0.available }.map(\.draft.name)
        guard !offline.isEmpty else { return paused }
        return [paused, "Offline: " + offline.joined(separator: ", ")].compactMap { $0 }.joined(separator: " · ")
    }

    /// Orange for a bot that waits, as in the Mac's sidebar; gray for one somebody suspended, which was deliberate.
    func pauseColor(for thread: HubThread, now: Date = Date()) -> Color {
        thread.bot.map { isSuspended($0, now: now) } == true ? .secondary : .orange
    }

    /// What a conversation's row says. Suspending a bot was deliberate, so only its own row mentions it, not a group's.
    func rowPauseSummary(for thread: HubThread, now: Date = Date()) -> String? {
        let members = thread.group.map(members(of:))?.filter { !isSuspended($0, now: now) } ?? []
        return Self.pauseSummary(for: thread, members: members, pause: pause(of:), now: now)
    }

    /// A bot's own conversation says why it waits and when it continues; a group names the bots that wait.
    static func pauseSummary(for thread: HubThread, members: [LinkBot], pause: (LinkBot) -> LinkBotPause?,
                             now: Date = Date()) -> String? {
        switch thread {
        case .bot(let bot):
            return pause(bot)?.shown(now: now)
        case .group:
            let paused = members.filter { $0.archivedAt == nil && pause($0) != nil }
            return paused.isEmpty ? nil : "Paused: " + paused.map(\.draft.name).joined(separator: ", ")
        }
    }

    /// Whether a bot has written since the conversation was last opened here.
    func isUnread(_ conversation: some HubConversation) -> Bool {
        guard let seen, let reply = messages(of: conversation).last(where: { if case .bot = $0.author { true } else { false } }) else {
            return false
        }
        return seen[conversation.conversationID].map { reply.createdAt > $0 } ?? true
    }

    /// The conversations the app's icon counts: those listed with a reply not read yet, muted groups left out, and
    /// groups in Mentions only once a reply names the user. Nil while the live stream is down, since replies may have
    /// come that this phone has not heard of.
    var badgedConversations: Set<UUID>? {
        isConnected ? Set(listedThreads.filter { countsOnIcon($0) }.map(\.conversationID)) : nil
    }

    /// Whether a conversation counts on the app's icon, as it is set to notify.
    func countsOnIcon(_ conversation: some HubConversation) -> Bool {
        isUnread(conversation) && notifications(of: conversation).countsUnread(mentioned: hasUnreadMention(conversation))
    }

    /// Whether a bot named the user since the conversation was last opened here.
    func hasUnreadMention(_ conversation: some HubConversation) -> Bool {
        guard let seen else { return false }
        let since = seen[conversation.conversationID] ?? .distantPast, name = mentionName
        return messages(of: conversation).contains {
            if case .bot = $0.author { $0.createdAt > since && LinkMention.mentions($0.body, name: name) } else { false }
        }
    }

    /// The name that mentions the user, as the Hub lists them.
    var mentionName: String { pairing.status?.userName ?? pairing.hub?.userName ?? "" }

    /// Whether a conversation shows in Unread and counts on the icon: unread, and not a muted group, whose row only dims its dot.
    func countsAsUnread(_ conversation: some HubConversation) -> Bool {
        isUnread(conversation) && !isMuted(conversation)
    }

    /// Whether a group notifies nothing, for all the user's devices. Bots' own conversations always notify.
    func isMuted(_ conversation: some HubConversation) -> Bool { notifications(of: conversation) == .muted }

    /// How a conversation notifies, for all the user's devices: a group as set on its own, or else as set for all
    /// groups. Bots' own conversations notify every reply.
    func notifications(of conversation: some HubConversation) -> LinkNotifications {
        guard let group = groups.first(where: { $0.id == conversation.conversationID }) else { return .all }
        return LinkNotifications.effective(group.notifications, inGroups: groupNotifications)
    }

    /// How a group was set to notify on its own; nil keeps the default.
    func chosenNotifications(of conversation: some HubConversation) -> LinkNotifications? {
        groups.first { $0.id == conversation.conversationID }?.notifications
    }

    /// Whether the Hub keeps mutes; an older one does not.
    var mutesGroups: Bool { pairing.status?.mutesGroups == true }

    /// Whether the Hub knows Mentions only; an older one only mutes.
    var notifiesMentions: Bool { pairing.status?.notifiesMentions == true }

    /// Whether the Hub can suspend bots, so the menu offers it.
    var suspendsBots: Bool { pairing.status?.suspendsBots == true }

    /// Whether the bot is suspended now, as its Hub last listed it; one whose time ran out no longer is.
    func isSuspended(_ bot: LinkBot, now: Date = Date()) -> Bool {
        (agent(bot.id)?.suspendedUntil ?? bot.suspendedUntil).map { $0 > now } ?? false
    }

    /// Suspends a bot on the Hub until then, or unsuspends it when nil, for every device. It stays listed, grayed.
    func setSuspended(until: Date?, _ bot: LinkBot) async throws {
        guard case .done = try await pairing.request(.suspend(LinkSuspension(id: bot.id, until: until))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        if let index = agents.firstIndex(where: { $0.id == bot.id }) { agents[index].suspendedUntil = until }
        saveCache()
    }

    /// Whether the menu offers Stop for the bot: one of the person's own, working, on a Hub that can stop bots.
    func canStop(_ bot: LinkBot) -> Bool {
        Self.offersStop(bot, phase: phase(of: bot), stopsBots: pairing.status?.stopsBots == true)
    }

    static func offersStop(_ bot: LinkBot, phase: LinkBotPhase?, stopsBots: Bool) -> Bool {
        stopsBots && bot.owner == nil && phase == .working
    }

    /// Whether the menu and profile offer Show Activity for the bot: one of the person's own, on a Hub that shows it.
    func showsActivity(of bot: LinkBot) -> Bool { bot.showsActivity(on: pairing.status) }

    /// Ends the turn the bot is working on, on the Hub. It says so in the bot's conversation.
    func stop(_ bot: LinkBot) async throws {
        guard case .done = try await pairing.request(.stop(botID: bot.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    /// How the user's groups that keep the default notify them.
    var groupNotifications: LinkNotifications { pairing.status?.groupNotifications ?? .all }

    /// Mutes or unmutes a group on the Hub, for every device. It shows at once, and goes back when the Hub refuses.
    func toggleMute(_ conversation: some HubConversation) async throws {
        try await setNotifications(isMuted(conversation) ? .default : .muted, of: conversation)
    }

    /// Sets how a group notifies, `default` keeping the level for all groups, on the Hub, for every device. It shows at
    /// once, and goes back when the Hub refuses. A Hub that only mutes takes All Messages for unmuting.
    func setNotifications(_ level: LinkNotifications, of conversation: some HubConversation) async throws {
        let id = conversation.conversationID
        guard let group = groups.first(where: { $0.id == id }) else { return }
        let sent = !notifiesMentions && level != .muted ? .all : level
        let before = group.notifications ?? .default
        setNotifications(sent, of: id)
        // The Hub takes back what it showed too; this clears it at once.
        if notifications(of: conversation) != .all { await HubNotifications.clearDelivered(conversation: id) }
        do {
            _ = try await pairing.request(.setNotifications(LinkNotificationsChange(conversationID: id, notifications: sent)))
        } catch {
            setNotifications(before, of: id)
            throw error
        }
    }

    /// Sets how the user's groups that keep the default notify them, for every device.
    func setGroupNotifications(_ level: LinkNotifications) async throws {
        try await pairing.setGroupNotifications(level)
        for group in groups where notifications(of: HubThread.group(group)) != .all {
            await HubNotifications.clearDelivered(conversation: group.id)
        }
    }

    private func setNotifications(_ level: LinkNotifications, of conversationID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == conversationID }) else { return }
        groups[index].notifications = level == .default ? nil : level
        saveCache()
    }

    /// Also tells the Hub, up to the latest message it has, so the person's other devices show it read.
    func markRead(_ conversation: some HubConversation) {
        let messages = messages(of: conversation)
        guard let latest = messages.last?.createdAt, (seen?[conversation.conversationID] ?? .distantPast) < latest else { return }
        seen = (seen ?? [:]).merging([conversation.conversationID: latest]) { $1 }
        saveSeen(updating: conversation.conversationID)
        // Off the icon at once, connected or not.
        AppBadge.read(conversation.conversationID, in: pairing.directory)
        let hubs = pairing.directory.deletingLastPathComponent()
        Task {
            await AppBadge.show(AppBadge.count(hubs: hubs))
            await HubNotifications.clearDelivered(conversation: conversation.conversationID)
        }
        guard let kept = messages.last(where: { unsent[$0.id] == nil }) else { return }
        let mark = LinkReadMark(conversationID: conversation.conversationID, messageID: kept.id)
        // A Hub from before read state was shared does not know the request; this phone keeps its own.
        Task { _ = try? await pairing.request(.markRead(mark)) }
    }

    /// Read as far as the Hub says, on this phone or another device. Never unreads what was read here.
    /// What the first sync after joining counts as read: as far as the person has read on their other devices,
    /// by the Hub's marks, and everything already there where the Hub has none.
    static func firstSeen(latest: [UUID: Date], readOnHub: [(UUID, Date)]) -> [UUID: Date] {
        latest.merging(readOnHub) { _, mark in mark }
    }

    private func noteRead(_ conversationID: UUID, upTo: Date) {
        guard var seen, (seen[conversationID] ?? .distantPast) < upTo else { return }
        seen[conversationID] = upTo
        self.seen = seen
        saveSeen(updating: conversationID)
    }

    private func saveSeen(updating id: UUID? = nil) {
        guard let seen else { return }
        var saved = (try? JSONDecoder().decode([UUID: Date].self, from: Data(contentsOf: seenURL))) ?? seen
        if let id {
            if let mark = seen[id] { saved[id] = max(saved[id] ?? .distantPast, mark) }
            else { saved[id] = nil }
        } else {
            saved.merge(seen, uniquingKeysWith: max)
        }
        self.seen = saved
        try? JSONEncoder().encode(saved).write(to: seenURL, options: .atomic)
    }

    /// Starts reading a Hub's last sync off the main thread as the app launches, before its chats are made.
    static func preload(_ pairing: HubPairing) {
        ChatsCacheFile.at(pairing.directory.appendingPathComponent("chats.json")).preload()
    }

    /// Writes the last sync now rather than a moment later, as the app goes to the background.
    func flushCache() { cacheFile.flush() }

    /// Cheap enough for every change: the file is written a moment later, once for a burst, off the main thread.
    func saveCache() {
        // Only the Hub’s current list can offer a permission decision. Never restore one from disk.
        let saved = agents.map { bot in
            var copy = bot
            copy.permissionQuestions = nil
            return copy
        }
        let snapshot = ChatsCache(agents: saved, groups: groups, conversations: conversations, read: read, start: start,
                                  computers: computers.map(\.withoutPicture), browsers: browsers.map(\.withoutPicture),
                                  reactionCursors: reactionSync.cursors)
        cacheFile.save(snapshot, since: previousCache, writer: cacheWriter)
        previousCache = snapshot
        let targets = shareTargets
        guard targets != savedShareTargets else { return }
        ShareTargets.save(targets, in: pairing.directory)
        // Siri hears the names Shortcuts actions offer.
        NoodleShortcuts.updateAppShortcutParameters()
        savedShareTargets = targets
    }

    /// What the share sheet offers from this Hub: what the list shows and can be written to, in its order.
    var shareTargets: [ShareTarget] {
        let hubName = pairing.hub?.name ?? ""
        return sortedThreads.filter { !isArchived($0) && composerUnavailableReason(for: $0) == nil }.map { thread in
            var target = switch thread {
            case .bot(let bot): ShareTarget(bot: bot, hub: pairing.directory, hubName: hubName)
            case .group(let group): ShareTarget(group: group, members: members(of: group), hub: pairing.directory, hubName: hubName)
            }
            target.pinned = isPinned(thread)
            target.recency = recency(of: thread)
            return target
        }
    }

    @ObservationIgnored private var savedShareTargets: [ShareTarget]?

    var threads: [HubThread] { agents.map(HubThread.bot) + groups.map(HubThread.group) }

    /// What the list shows: archived bots and groups are only in Settings, until brought back.
    var listedThreads: [HubThread] { threads.filter { !isArchived($0) } }

    var archivedThreads: [HubThread] { threads.filter(isArchived) }

    func isArchived(_ thread: HubThread) -> Bool {
        switch thread {
        case .bot(let bot): bot.archivedAt != nil
        case .group(let group): group.archivedAt != nil
        }
    }

    /// Why nothing can be sent here, shown in place of the composer's prompt, as on the Mac.
    func composerUnavailableReason(for thread: HubThread) -> String? {
        switch thread {
        case .bot(let bot):
            return bot.archivedAt == nil ? nil : "\(bot.draft.name) is archived"
        case .group(let group):
            if group.archivedAt != nil { return "This group is archived" }
            let members = members(of: group)
            return !members.isEmpty && members.allSatisfy({ $0.archivedAt != nil }) ? "Every bot in this group is archived" : nil
        }
    }

    /// Archives or brings back a bot or group on the Hub, for every device. It keeps everything.
    func setArchived(_ archived: Bool, _ thread: HubThread) async throws {
        guard case .done = try await pairing.request(.archive(LinkArchiveChange(id: thread.id, archived: archived))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        let date: Date? = archived ? Date() : nil
        if let index = agents.firstIndex(where: { $0.id == thread.id }) { agents[index].archivedAt = date }
        if let index = groups.firstIndex(where: { $0.id == thread.id }) { groups[index].archivedAt = date }
        saveCache()
    }

    var sortedThreads: [HubThread] { Self.sorted(threads.map { (self, $0) }).map(\.1) }

    /// Pinned first, in their order, then newest conversation first, as in Messages, across however many Hubs: All's
    /// pins unless others are given.
    static func sorted(_ threads: [(HubChats, HubThread)], pins: [CustomSpace.Member]? = nil) -> [(HubChats, HubThread)] {
        let pins = pins ?? threads.first?.0.allPins ?? []
        return inOrder(threads, pins: pins, member: { $0.0.spaceMember(of: $0.1) }, latest: { $0.0.recency(of: $0.1) })
    }

    nonisolated static func inOrder<Row>(_ threads: [Row], pins: [CustomSpace.Member], member: (Row) -> CustomSpace.Member,
                                         latest: (Row) -> Date) -> [Row] {
        let places = Dictionary(pins.enumerated().map { ($1, $0) }) { first, _ in first }
        return threads.sorted { lhs, rhs in
            let left = places[member(lhs)], right = places[member(rhs)]
            if left != right { return (left ?? .max) < (right ?? .max) }
            return latest(lhs) > latest(rhs)
        }
    }

    /// The pins of the space shown: All's, a Hub's own, or those of one the person made.
    static func pins(in spaces: Spaces, of hubs: [HubChats]) -> [CustomSpace.Member] {
        spaces.phonePins ?? spaces.selectedHub(in: hubs)?.hubPins ?? hubs.first?.allPins ?? []
    }

    /// A bot or group as the search sees it, as the Mac's sidebar does: a group is found by its bots' names too.
    func searchCandidate<ID>(_ thread: HubThread, id: ID) -> ConversationSearch.Candidate<ID> {
        .init(id: id, isGroup: thread.group != nil, name: thread.name, about: thread.about,
              members: thread.group.map { members(of: $0).map(\.draft.name) } ?? [])
    }

    /// Each message in the person's conversations on this Hub that says the term, newest first. The Hub
    /// searches, so it finds what this phone has not fetched.
    func searchMessages(_ search: ConversationSearch) async throws -> [LinkMessageMatch] {
        guard case .messageMatches(let matches) = try await pairing.request(.searchMessages(LinkMessageSearch(term: search.term))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return matches
    }

    static func spaces(_ stored: String, of hubs: [HubChats], custom: [CustomSpace], order: String = "") -> Spaces {
        Spaces(stored: stored, hubs: hubs.map { (CurrentHub.space(of: $0.pairing), $0.pairing.hubName) },
               order: HubSpaceOrder(stored: order), custom: custom)
    }

    /// Widgets show each custom space even when a different one is selected in the app.
    static func threads(in space: CustomSpace, of hubs: [HubChats]) -> [(HubChats, HubThread)] {
        threads(in: spaces(space.id.uuidString, of: hubs, custom: [space]), of: hubs)
    }

    /// Each space keeps its own pins. Unpinned conversations stay in recency order.
    static func threads(in spaces: Spaces, of hubs: [HubChats]) -> [(HubChats, HubThread)] {
        let pins = pins(in: spaces, of: hubs), members = spaces.phoneMembers
        let shown = spaces.selectedHub(in: hubs).map { [$0] } ?? hubs
        return sorted(shown.flatMap { hub in
            hub.listedThreads.filter { members?.contains(hub.spaceMember(of: $0)) != false }.map { (hub, $0) }
        }, pins: pins)
    }

    /// How a space names the bot or group: by this Hub's key and its conversation here, as the Mac does.
    func spaceMember(of conversation: some HubConversation) -> CustomSpace.Member {
        CustomSpace.Member(hub: CurrentHub.space(of: pairing), id: conversation.conversationID)
    }

    /// When the conversation last moved, or the bot or group was made.
    private func recency(of conversation: some HubConversation) -> Date {
        latestMessage(of: conversation)?.createdAt ?? conversation.createdAt
    }

    /// Only this person's conversations on this Hub, regardless of the selected space or pins.
    func groups(for bot: UUID) -> [LinkGroup] {
        ProfileGroups.list(for: bot, in: groups, members: { $0.draft.botIDs }, archivedAt: { $0.archivedAt },
                       lastMessageDate: { recency(of: $0) })
    }

    /// All's pin, or with `onHub` the one the Hub keeps for all the user's devices.
    func isPinned(_ conversation: some HubConversation, onHub: Bool = false) -> Bool {
        onHub ? pinDates[conversation.conversationID] != nil : allPins.contains(spaceMember(of: conversation))
    }

    /// When the person pinned each thing in the Hub's own space, by its ID there.
    var pinDates: [UUID: Date] {
        Self.pinDates(agents: agents, groups: groups, computers: computers, browsers: browsers, noodlets: library.noodlets)
    }

    nonisolated static func pinDates(agents: [LinkBot], groups: [LinkGroup], computers: [LinkComputer], browsers: [LinkBrowser],
                                     noodlets: [LinkKeptNoodlet]) -> [UUID: Date] {
        let dates = agents.map { ($0.conversationID, $0.pinnedAt) } + groups.map { ($0.id, $0.pinnedAt) }
            + computers.map { ($0.id, $0.pinnedAt) } + browsers.map { ($0.id, $0.pinnedAt) } + noodlets.map { ($0.id, $0.pinnedAt) }
        return Dictionary(dates.compactMap { id, date in date.map { (id, $0) } }) { first, _ in first }
    }

    func setPinnedAt(_ date: Date?, of id: UUID) {
        if let index = agents.firstIndex(where: { $0.conversationID == id }) { agents[index].pinnedAt = date }
        if let index = groups.firstIndex(where: { $0.id == id }) { groups[index].pinnedAt = date }
        if let index = computers.firstIndex(where: { $0.id == id }) { computers[index].pinnedAt = date }
        if let index = browsers.firstIndex(where: { $0.id == id }) { browsers[index].pinnedAt = date }
        library.setPinnedAt(date, of: id)
        saveCache()
    }

    /// All's pins, on every Hub, in order.
    var allPins: [CustomSpace.Member] { spaceList.space(CustomSpace.allID)?.pins ?? [] }

    /// What the Hub keeps pinned in its own space, in order.
    var hubPins: [CustomSpace.Member] {
        let hub = CurrentHub.space(of: pairing)
        return pins.map { CustomSpace.Member(hub: hub, id: $0) }
    }

    /// Pins or unpins in All, for all the person's devices.
    func togglePin(_ conversation: some HubConversation) throws {
        try spaceList.setPinned(!isPinned(conversation), spaceMember(of: conversation), in: CustomSpace.allID)
    }

    /// What this phone had pinned while All's pins were each device's own.
    // TODO(Mobile 0.73.0): remove with firstPins being set in AgentsView and the end of
    // HubChatsTests.pinnedAgentsComeFirstAndStayPinned. The App Store has no milestones: kept for three releases from 0.70.0.
    var pinsFromBefore: [CustomSpace.Member] {
        Self.legacyPins(in: pairing.directory, threads: threads, latest: recency(of:), member: spaceMember(of:))
    }

    var storedAllPins: [CustomSpace.Member]? { spaceList.kept.first { $0.id == CustomSpace.allID }?.pins }

    nonisolated static func legacyPins(in directory: URL, threads: [HubThread], latest: (HubThread) -> Date,
                                       member: (HubThread) -> CustomSpace.Member) -> [CustomSpace.Member] {
        let ids = (try? JSONDecoder().decode([UUID].self, from: Data(contentsOf: directory.appendingPathComponent("pins.json")))) ?? []
        return ids.compactMap { id in threads.first { $0.id == id } }.sorted { latest($0) > latest($1) }.map(member)
    }

    /// Makes a bot on the Hub, which checks that the user's plan lends its harness.
    func create(_ draft: LinkBotDraft) async throws -> LinkBot {
        guard case .bot(let bot) = try await pairing.request(.createBot(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        agents.append(bot)
        saveCache()
        return bot
    }

    func update(_ agent: LinkBot) async throws {
        guard case .bot(let bot) = try await pairing.request(.updateBot(id: agent.id, agent.draft.leavingOutKnownPicture)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        if let index = agents.firstIndex(where: { $0.id == bot.id }) { agents[index] = bot }
        saveCache()
    }

    /// The other people on the Hub, to share a bot with.
    func people() async throws -> [LinkPerson] {
        try await pairing.people()
    }

    /// Shares one of this user's bots with someone on the Hub, or stops sharing it with them.
    func toggleSharing(_ agent: LinkBot, with person: UUID) async throws {
        var people = Set(self.agent(agent.id)?.sharedWith ?? agent.sharedWith)
        if people.remove(person) == nil { people.insert(person) }
        guard case .bot(let bot) = try await pairing.request(.shareBot(id: agent.id, people: Array(people))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        if let index = agents.firstIndex(where: { $0.id == bot.id }) { agents[index] = bot }
        saveCache()
    }

    /// On the owner's own Mac: the Noodle Hubs it joined that one of its bots can be shared on, with who is on each.
    /// None from a Noodle Hub, which shares its bots itself, or from a Mac that cannot.
    func hubSharing(_ agent: LinkBot) async -> [LinkHubSharing] {
        guard pairing.status?.canShareBots != true,
              case .hubSharing(let sharing)? = try? await pairing.request(.hubSharing(botID: agent.id)) else { return [] }
        return sharing
    }

    /// Shares a bot on the owner's own Mac with someone on one of the Hubs it joined, or stops sharing it with them.
    func toggleSharing(_ agent: LinkBot, with person: UUID, on hub: LinkHubSharing) async throws -> [LinkHubSharing] {
        var people = Set(hub.sharedWith)
        if people.remove(person) == nil { people.insert(person) }
        guard case .hubSharing(let sharing) = try await pairing.request(.shareOnHub(botID: agent.id, hub: hub.id, people: Array(people))) else {
            throw LinkError("This Mac sent an unexpected answer.")
        }
        return sharing
    }

    func hasWaitingEffect(in conversation: UUID) -> Bool { waitingEffects.contains(conversation) }

    /// Takes the chat effect waiting on the Hub in a conversation, now that it is on screen, so it plays on no other
    /// device. Nil when none waits or the Hub cannot be asked now; it is asked again once it says one waits.
    func takeEffect(in conversation: UUID) async -> LinkEffect? {
        guard waitingEffects.remove(conversation) != nil,
              case .effect(let effect)? = try? await pairing.request(.takeEffect(conversationID: conversation)) else { return nil }
        return effect
    }

    /// The chat effect to play now in a conversation on screen. Nothing is taken while the app is in the background, so
    /// it still waits; one this phone cannot draw is taken all the same, so it does not wait for ever, and plays nothing.
    func effectToPlay(in conversation: UUID, appInFront: Bool) async -> (effect: ChatEffect, id: UUID)? {
        guard appInFront, let effect = await takeEffect(in: conversation), let known = ChatEffect(rawValue: effect.kind) else { return nil }
        return (known, effect.id)
    }

    /// Deletes the bot and its conversation on the Hub, for every device.
    func delete(_ agent: LinkBot) async throws {
        guard case .done = try await pairing.request(.deleteBot(id: agent.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        agents.removeAll { $0.id == agent.id }
        forget(agent)
        saveCache()
    }

    /// Makes a group of this user's bots on the Hub.
    var schedulesGroupArchive: Bool { pairing.status?.schedulesGroupArchive == true }

    func canScheduleArchive(_ group: LinkGroup?) -> Bool {
        schedulesGroupArchive && group?.archivedAt == nil && group?.draft.keptAs == nil
    }

    func archiveReminder(_ message: LinkMessage) -> LinkGroup? {
        guard message.author == .system, let group = thread(of: message.conversationID)?.group,
              canScheduleArchive(group), group.archiveAt != nil, group.archiveWarningID == message.id else { return nil }
        return group
    }

    func keepLonger(_ message: LinkMessage, schedule: LinkGroupArchiveSchedule) async throws {
        guard archiveReminder(message) != nil else { return }
        // Saving sends the whole draft. Refresh members and name, and recheck the warning
        // in case another device changed the group while the menu was open.
        _ = try await listGroups()
        guard var group = archiveReminder(message) else {
            throw LinkError("This group’s time limit has changed. Check Group Info.")
        }
        group.draft.archiveSchedule = schedule
        try await updateGroup(group)
    }

    func createGroup(_ draft: LinkGroupDraft) async throws -> LinkGroup {
        guard draft.archiveSchedule == nil || schedulesGroupArchive else {
            throw LinkError("This Hub doesn’t support automatic archiving.")
        }
        guard case .group(let group) = try await pairing.request(.createGroup(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        groups.append(group)
        saveCache()
        return group
    }

    func updateGroup(_ group: LinkGroup) async throws {
        guard group.draft.archiveSchedule == nil || canScheduleArchive(thread(group.id)?.group ?? group) else {
            throw LinkError("Automatic archiving isn’t available for this group.")
        }
        guard case .group(let updated) = try await pairing.request(.updateGroup(id: group.id, group.draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        if let index = groups.firstIndex(where: { $0.id == updated.id }) { groups[index] = updated }
        saveCache()
    }

    /// Deletes the group and its messages on the Hub, for every device. Its bots stay.
    func deleteGroup(_ group: LinkGroup) async throws {
        guard case .done = try await pairing.request(.deleteGroup(id: group.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        groups.removeAll { $0.id == group.id }
        forget(group)
        saveCache()
    }

    /// What this phone keeps of a conversation that is gone.
    private func forget(_ conversation: some HubConversation) {
        let key = ShareTarget.Key(hub: pairing.directory.lastPathComponent, conversation: conversation.conversationID)
        Task { await ConversationSuggestions.forget([key]) }
        setMessages(nil, of: conversation.conversationID)
        read[conversation.conversationID] = nil
        reactionSync.forget(conversation.conversationID)
        linkPreviews.forget(conversation.conversationID)
        if seen?.removeValue(forKey: conversation.conversationID) != nil { saveSeen(updating: conversation.conversationID) }
        if isPinned(conversation) { try? togglePin(conversation) }
    }

    /// Starts a failed bot again, as Kick does on the Mac: at once, or after the question the Hub returns.
    func kick(_ agent: LinkBot) async throws -> LinkKickConfirmation? {
        switch try await pairing.request(.kick(botID: agent.id)) {
        case .done: return nil
        case .kickConfirmation(let confirmation): return confirmation
        default: throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    func confirmKick(_ confirmation: LinkKickConfirmation, for agent: LinkBot) async throws {
        guard case .done = try await pairing.request(.confirmKick(botID: agent.id, confirmationID: confirmation.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    /// Starts the bot with a fresh context; its workspace, memory and messages are kept.
    func startNewSession(_ agent: LinkBot) async throws {
        guard case .done = try await pairing.request(.newSession(botID: agent.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    /// Asks the bots in a conversation to introduce themselves there.
    func introduce(in conversationID: UUID) async throws {
        guard case .done = try await pairing.request(.introduce(conversationID: conversationID)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    /// Asks the bot to tidy its own workspace files; the Hub refuses while it is busy.
    func organize(_ agent: LinkBot) async throws {
        guard case .done = try await pairing.request(.organize(botID: agent.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    func agent(_ id: UUID) -> LinkBot? { thread(id)?.bot }

    /// A bot or group, observed on its own: a view that shows one is not drawn again when another changes.
    func thread(_ id: UUID) -> HubThread? {
        _ = revision(of: id, in: &threadRevisions).value
        return threadsByID[id]
    }

    /// Bots first, as `threads` lists them, so a group never stands in for a bot.
    private func indexThreads() {
        let before = threadsByID
        var index: [UUID: HubThread] = [:], ids: [UUID: UUID] = [:]
        var changed = false
        for thread in threads where index[thread.id] == nil {
            if !changed {
                let old = before[thread.id]
                changed = old?.conversationID != thread.conversationID || old.map(isArchived) != isArchived(thread)
            }
            index[thread.id] = thread
            ids[thread.conversationID] = ids[thread.conversationID] ?? thread.id
        }
        threadRevision &+= 1
        if changed || before.count != index.count { listRevision &+= 1 }
        threadsByID = index
        threadIDs = ids
        for (id, revision) in threadRevisions where before[id] != index[id] { revision.value &+= 1 }
    }

    /// The change count observed for one conversation or one bot or group, made the first time it is asked for.
    private func revision(of id: UUID, in revisions: inout [UUID: ObservedRevision]) -> ObservedRevision {
        if let revision = revisions[id] { return revision }
        let revision = ObservedRevision()
        revisions[id] = revision
        return revision
    }

    /// A conversation's messages, observed on their own, with where the earliest of them sits.
    private func observedMessages(of conversationID: UUID) -> [LinkMessage]? {
        _ = revision(of: conversationID, in: &conversationRevisions).value
        return conversations[conversationID]
    }

    /// Only a conversation whose messages changed is drawn again.
    private func setMessages(_ messages: [LinkMessage]?, of conversationID: UUID) {
        guard conversations[conversationID] != messages else { return }
        conversations[conversationID] = messages
        messageRevision &+= 1
        conversationRevisions[conversationID]?.value &+= 1
    }

    private func setStart(_ position: Int, of conversationID: UUID) {
        guard start[conversationID] != position else { return }
        start[conversationID] = position
        conversationRevisions[conversationID]?.value &+= 1
    }

    /// Whether it waits for someone to unsuspend it: a suspended bot's conversation, or a group whose bots all are.
    func isSuspendedIndefinitely(_ thread: HubThread) -> Bool {
        if let bot = thread.bot { return bot.isSuspendedIndefinitely }
        return thread.group.map { SuspendedChats.allSuspended(in: $0, members: members(of: $0)) } ?? false
    }

    /// The group's bots this phone knows, in the group's order, those one of the user's devices runs among them.
    func members(of group: LinkGroup) -> [LinkBot] { group.draft.botIDs.compactMap { agent($0) ?? hostedBot($0) } }

    /// A bot one of the user's devices runs, as its groups show it: as the Hub's bots are shown, stopped while its device
    /// is not connected.
    func hostedBot(_ id: UUID) -> LinkBot? {
        hostedMember(id).map { LinkBot(id: $0.id, conversationID: $0.id, draft: $0.draft, createdAt: .distantPast,
                                       phase: $0.available ? .ready : .offline) }
    }

    func hostedMember(_ id: UUID) -> LinkHostedMember? {
        groups.lazy.compactMap { $0.hostedMembers?.first { $0.id == id } }.first ?? hostedMembers.first { $0.id == id }
    }

    /// The members a group's picture shows: archived bots leave it.
    func activeMembers(of group: LinkGroup) -> [LinkBot] { members(of: group).filter { $0.archivedAt == nil } }

    func messages(of conversation: some HubConversation) -> [LinkMessage] { observedMessages(of: conversation.conversationID) ?? [] }

    /// Who wrote a message, as its preview and a comment on it say, as every device names them.
    func authorName(of message: LinkMessage, in thread: HubThread) -> String {
        LinkAuthorName.of(message, bots: agents, hosted: groups.flatMap { $0.hostedMembers ?? [] } + hostedMembers,
                          conversation: thread.name, isGroup: thread.group != nil)
    }

    static let departedBotName = LinkAuthorName.departedBot

    func latestMessage(of conversation: some HubConversation) -> LinkMessage? { messages(of: conversation).last }

    func canPoke(_ thread: HubThread) -> Bool {
        Poke.isOffered(lastMessage: latestMessage(of: thread)?.body, unavailable: composerUnavailableReason(for: thread) != nil)
    }

    /// Asks a bot, or a group, how it is getting on, without opening the conversation.
    func poke(_ thread: HubThread) {
        guard canPoke(thread) else { return }
        Task {
            do { try await send(Poke.message, to: thread) } catch { self.error = error.localizedDescription }
        }
    }

    /// The line under a name in the list, as the person chose, the same as on the Mac.
    func line(for thread: HubThread, showing detail: ConversationRowDetail) -> String {
        if let question = permissionNotice(thread) { return question }
        return detail.line(isGroup: thread.group != nil, about: thread.about, status: thread.bot?.status, messages: messages(of: thread),
                    preview: { MessageRendering.previewText($0) })
    }

    private func permissionNotice(_ thread: HubThread) -> String? {
        guard isConnected, offersNoodlets, let bot = thread.bot, bot.owner == nil,
              let question = bot.permissionQuestions?.first else { return nil }
        return question.macOnly ? "Answer on the Mac · " + question.title : "Permission needed · " + question.title
    }

    /// What the bubble over a pinned circle says: the start of an unread reply, or else the bot's status.
    func note(for thread: HubThread) -> PinnedNote? {
        if let question = permissionNotice(thread) { return .status(question) }
        if isUnread(thread), let reply = messages(of: thread).last(where: { if case .bot = $0.author { true } else { false } }) {
            let text = MarkdownPlainText.convert(reply.requestedTool?.rowPreview ?? MessageRendering.previewText(reply.body))
            if !text.isEmpty { return .unread(text) }
        }
        return thread.bot?.status.flatMap {
            let text = MarkdownPlainText.convert($0)
            return text.isEmpty ? nil : .status(text)
        }
    }

    /// In a group, the bot's name heading each run of its messages, by message.
    static func authorLabels(in messages: [LinkMessage], name: (UUID) -> String?) -> [UUID: String] {
        var labels: [UUID: String] = [:]
        var previous: LinkMessage.Author?
        for message in messages {
            if case .bot(let id) = message.author, message.author != previous { labels[message.id] = name(id) ?? departedBotName }
            previous = message.author
        }
        return labels
    }

    /// The picture beside a group message: its bot's, or a stand-in once the bot is no longer on this Hub.
    static func authorAvatar(_ id: UUID?, bot: (UUID) -> LinkBot?) -> AuthorAvatar? {
        id.map { id in bot(id).map(AuthorAvatar.bot) ?? .departed }
    }

    /// In a group, the bot whose picture sits beside the last of each run of its messages, by message.
    static func authorAvatars(in messages: [LinkMessage]) -> [UUID: UUID] {
        var avatars: [UUID: UUID] = [:]
        for (message, next) in zip(messages, messages.dropFirst().map(Optional.some) + [nil]) {
            if case .bot(let id) = message.author, next?.author != message.author { avatars[message.id] = id }
        }
        return avatars
    }

    /// Follows the Hub's changes until cancelled. The live stream opens first and everything loads
    /// beside it, so what the Hub pushes arrives even while a slow link is still loading. After a
    /// failure it waits longer each time, and not at all once the network changes or `reconnect`
    /// is called.
    func follow() async {
        let watching = Task { [networkChanges, pairing] in
            for await _ in networkChanges() { pairing.networkChanged() }
        }
        defer { watching.cancel() }
        await pairing.follow(backoff: backoff, pause: pause) {
            self.isConnecting = true
            defer { self.isConnecting = false }
            return await self.listen()
        }
    }

    func reconnect() { pairing.networkChanged() }

    /// Connects at once if the live stream is down and no try is under way, as when the app comes back to the front.
    /// A try under way, such as the one started as the app came back, is left to finish rather than started over.
    func resume() {
        guard !isConnected, !isConnecting else { return }
        pairing.resume()
    }

    /// Connects again if the live stream is down, or else loads everything again.
    func tryAgain() {
        if isConnected { Task { try? await reload() } } else { reconnect() }
    }

    private func listen() async -> Bool {
        var opened = false
        do {
            let events = try await pairing.subscribe()
            pairing.refreshOpenNoodlets()
            opened = true
            isConnected = true
            isConnecting = false
            connectionProblem = nil
            streamChanged(connected: true)
            // The check-in says so at once, so the bots no longer show offline, and brings the Hub's addresses up to date.
            Task { await pairing.refresh(quietly: true) }
            var loading = Task { await catchUp() }
            defer { loading.cancel() }
            for try await event in events {
                do {
                    try await apply(event)
                } catch {
                    // What this missed is caught up on with the rest, on the same stream.
                    self.error = error.localizedDescription
                    loading.cancel()
                    loading = Task { await catchUp() }
                }
            }
            if !Task.isCancelled { throw LinkError("The Hub ended the stream.") }
        } catch let error where !Task.isCancelled {
            streamChanged(connected: false)
            self.error = error.localizedDescription
            connectionProblem = error.localizedDescription
            libraryState = .unreachable
        } catch {}
        isConnected = false
        return opened
    }

    /// Loads what changed while this phone was not listening, trying again until the Hub answers.
    private func catchUp() async {
        var backoff = backoff
        while !Task.isCancelled {
            do {
                try await reload()
                // Effects sent while this phone was away were heard of by nobody here.
                let all = Set(agents.map(\.conversationID) + groups.map(\.id))
                if !all.isSubset(of: waitingEffects) { waitingEffects.formUnion(all) }
                return
            } catch let error where !Task.isCancelled {
                self.error = error.localizedDescription
                libraryState = .unreachable
            } catch {
                return
            }
            // Not `wait`: `reconnect` is for the live stream, which is open.
            try? await pause(backoff.next())
        }
    }

    func apply(_ event: LinkEvent) async throws {
        switch event {
        case .botsChanged:
            try await reload()
        case .groupsChanged:
            if let failure = try await loadGroups() { throw failure }
            forgetGone()
            Task { await fetchBackgrounds() }
        case .conversationChanged(let id, _):
            try await load(id)
        case .messageChanged(let message):
            toolCards.changed(message)
            // Only a message already here; a new one arrives with its conversation's change.
            guard conversations[message.conversationID]?.contains(where: { $0.id == message.id }) == true else { return }
            reactionSync.changed(message.conversationID)
            settle([message])
            merge([message], into: message.conversationID)
        case .botPhase(let id, let phase):
            // Live state, which the next sync brings again, so it is not saved on its own.
            guard let index = agents.firstIndex(where: { $0.id == id }), agents[index].phase != phase else { return }
            agents[index].phase = phase
            return
        case .connectionsChanged:
            try await loadConnections()
        case .computersChanged:
            try await loadComputers()
        case .browsersChanged:
            try await loadBrowsers()
        case .signInPage(let id, let url):
            // The person may take minutes in the browser; other events keep flowing meanwhile.
            Task { await signIn(id, page: url) }
        case .computerCreated(let id, let computer, let error):
            if let computer { making.removeValue(forKey: id)?.resume(returning: computer) }
            else { making.removeValue(forKey: id)?.resume(throwing: LinkError(error ?? "The Hub could not make the computer.")) }
        // Live views have their own channels.
        case .surfaceOpened, .surfaceFailed, .surfaceControls:
            return
        case .noodletDataChanged(let id, let path, let personal, let pageID):
            pairing.noodletDataChanged(id, path: path, personal: personal, pageID: pageID)
            return
        case .noodletsChanged:
            // A change can arrive after a list request has already left.
            if let fetchingList { _ = try? await fetchingList.value }
            try await refreshNoodlets(force: true)
            libraryState = .loaded
            return
        case .usersChanged:
            usersChanges += 1
            return
        case .readChanged(let id, let upTo):
            noteRead(id, upTo: upTo)
            return
        case .pinChanged(let id, let pinnedAt):
            setPinnedAt(pinnedAt, of: id)
            return
        case .notificationsChanged(let id, let level):
            setNotifications(level, of: id)
            return
        case .groupNotificationsChanged(let level):
            pairing.groupNotificationsChanged(to: level)
            return
        case .backgroundChanged(let id, let background):
            keep(background, for: id)
            return
        case .effectWaiting(let id):
            waitingEffects.insert(id)
            return
        case .callRinging(let call):
            calls.ring(call, name: agents.first { $0.id == call.botID }?.draft.name ?? "Bot")
            return
        case .callStopped(let id):
            calls.stopRinging(id)
            return
        case .hostedNote, .hostedDecision, .hostedApprovalDecision:
            // Only a device that runs bots gets these.
            return
        }
        saveCache()
    }

    /// Adds your reaction, or takes it back if it is there.
    func toggleReaction(_ emoji: String, on message: LinkMessage, in conversation: some HubConversation, part: ReactionPart? = nil) async throws {
        let present = !message.reactions.contains(LinkReaction(author: .you, emoji: emoji, part: part))
        guard case .message(let changed) = try await pairing.request(.react(LinkReactionChange(
            conversationID: conversation.conversationID, messageID: message.id, emoji: emoji, present: present, part: part))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        reactionSync.changed(conversation.conversationID)
        merge([changed], into: conversation.conversationID)
        saveCache()
    }

    /// Loads the bots and groups and what is new in their conversations. One conversation that does
    /// not load is left as it was, to load next time, and says why in `error`; the rest still load.
    func reload() async throws {
        async let listings: Void = loadListings()
        guard case .bots(let bots) = try await pairing.request(.bots) else { throw LinkError("The Hub sent an unexpected answer.") }
        setAgents(pairing.keptPictures(bots))
        // A Hub from before groups does not know the request; it has none to show.
        let listed = (try? await listGroups()) ?? []
        // As the Hub lists them now, not as kept from before. After the bots on the person's Mac, which have questions too.
        ApprovalNotifications.sync(self)
        async let faces: Void = fillPictures()
        let failure = await loadChats(bots: bots, groups: listed)
        for group in listed { if let upTo = group.readUpTo { noteRead(group.id, upTo: upTo) } }
        try Task.checkCancellation()
        forgetGone()
        if seen == nil {
            seen = Self.firstSeen(latest: conversations.compactMapValues { $0.last?.createdAt },
                                  readOnHub: threads.compactMap { thread in thread.readUpTo.map { (thread.conversationID, $0) } })
            saveSeen()
        }
        for thread in threads { if let upTo = thread.readUpTo { noteRead(thread.conversationID, upTo: upTo) } }
        if !isLoaded { isLoaded = true }
        if error != failure?.localizedDescription { error = failure?.localizedDescription }
        saveCache()
        // The Hub answers again: a message that did not go through goes now, if nothing newer has come.
        // One whose upload the person stopped waits for them. Started in their order, so what was written behind a voice
        // message waits for it again, as when the app ended during its upload.
        let waiting = unsent.filter { $0.value.stopped != true }
            .sorted { ($0.value.createdAt ?? .distantPast) < ($1.value.createdAt ?? .distantPast) }
            .map { entry in Task { await deliver(entry.key, pauses: [.zero]) } }
        for delivery in waiting { await delivery.value }
        await listings
        await faces
        try Task.checkCancellation()
        // Pictures come after the chats show, each fetched once.
        await fetchBackgrounds()
        await pairing.fetchPictures(bots)
        guard agents.map(\.id) == bots.map(\.id) else { return }
        if setAgents(pairing.keptPictures(agents)) { saveCache() }
        if isConnected && offersNoodlets && library.unavailable != true && !Task.isCancelled {
            LibraryPictures.shared.prepare(library)
        }
    }

    /// Only a list that changed is set, so a sync that brings nothing new draws nothing again.
    @discardableResult private func setAgents(_ list: [LinkBot]) -> Bool {
        guard list != agents else { return false }
        agents = list
        return true
    }

    /// Throws if the groups cannot be listed; returns why the first conversation that did not load failed.
    private func loadGroups() async throws -> Error? {
        let listed = try await listGroups()
        async let faces: Void = fillPictures()
        let failure = await loadChats(groups: listed)
        await faces
        for group in listed { if let upTo = group.readUpTo { noteRead(group.id, upTo: upTo) } }
        return failure
    }

    private func listGroups() async throws -> [LinkGroup] {
        guard case .groups(let listed) = try await pairing.request(.groups) else { throw LinkError("The Hub sent an unexpected answer.") }
        // The bots the user's Mac runs show at once with the pictures this phone keeps, as the Hub's bots do.
        let shown = listed.map(withKeptPictures)
        if groups != shown { groups = shown }
        // The bots the user's Mac runs and keeps here may join a group too; a Hub from before has none.
        if pairing.status?.hostsGroupMembers == true, case .hostedMembers(let members)? = try? await pairing.request(.hostedMembers) {
            let offered = pairing.keptPictures(members)
            if hostedMembers != offered { hostedMembers = offered }
        }
        return listed
    }

    /// Fetch group faces alongside messages. Keep the ones still in a group
    /// even when the bot itself is archived.
    private func fillPictures() async {
        await pairing.fetchPictures(hostedMembers + groups.flatMap { $0.hostedMembers ?? [] })
        let filled = groups.map(withKeptPictures)
        if groups != filled { groups = filled }
        let pictured = pairing.keptPictures(hostedMembers)
        if hostedMembers != pictured { hostedMembers = pictured }
    }

    /// `group` with the pictures this phone keeps of its bots the user's devices run.
    private func withKeptPictures(_ group: LinkGroup) -> LinkGroup {
        guard let members = group.hostedMembers else { return group }
        var pictured = group
        pictured.hostedMembers = pairing.keptPictures(members)
        return pictured
    }

    /// Conversations of bots and groups that are gone.
    private func forgetGone() {
        let kept = Set(threads.map(\.conversationID))
        // A conversation gone from here, as when its bot is no longer shared, leaves no notification to tap.
        for gone in conversations.keys where !kept.contains(gone) {
            Task { await HubNotifications.clearDelivered(conversation: gone) }
        }
        let hub = pairing.directory.lastPathComponent
        let gone = conversations.keys.filter { !kept.contains($0) }.map { ShareTarget.Key(hub: hub, conversation: $0) }
        if !gone.isEmpty { Task { await ConversationSuggestions.forget(gone) } }
        for gone in conversations.keys.filter({ !kept.contains($0) }) {
            setMessages(nil, of: gone)
            read[gone] = nil
            reactionSync.forget(gone)
            conversationRevisions[gone] = nil
        }
        linkPreviews.keep(only: kept)
        try? patchReviews.retainConversations(kept)
        annotationDrafts.retain(kept)
    }

    /// Your messages the Hub has not confirmed, kept on this phone with their files to send again.
    private var unsent: [UUID: UnsentMessage] = [:]
    /// Messages being sent, or tried again.
    private(set) var sending: Set<UUID> = []
    /// The pauses before each try at sending a message. It is tried again only while nothing newer has come.
    var retryPauses: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(15)]

    private struct UnsentMessage: Codable, Equatable {
        var outgoing: LinkOutgoingMessage
        var attachments: [LinkAttachment]
        /// What was typed, without the words a message of files alone gets.
        var typed: String
        /// Restores the queued bubble even if the phone stopped before the conversation cache was written.
        var createdAt: Date?
        var task: LinkTaskReference?
        /// Why the last try failed.
        var reason: String?
        /// Whether the person stopped its upload, so it goes only when they try again.
        var stopped: Bool?
    }

    /// Voice messages on their way, and what was written behind them, each waiting for those before it, so everything
    /// arrives in its order.
    @ObservationIgnored private var line: [UUID: (conversationID: UUID, task: Task<Void, Never>)] = [:]
    /// The voice messages whose upload can be stopped.
    private var uploadingVoice: Set<UUID> = []
    /// How much of a voice message the Hub has received, which only grows, also when an upload starts over.
    private var voiceProgress: [UUID: Double] = [:]

    /// How far a voice message has gone up, while the Hub does not have it yet.
    struct VoiceMessageUpload {
        let progress: Double
        /// Nil once it can no longer be stopped, or nothing is uploading.
        let stop: (@MainActor () -> Void)?
    }

    func voiceUpload(of attachment: LinkAttachment) -> VoiceMessageUpload? {
        guard attachment.voice != nil,
              let id = unsent.first(where: { $0.value.outgoing.attachmentIDs.contains(attachment.id) })?.key else { return nil }
        let progress = voiceProgress[id] ?? 0
        guard uploadingVoice.contains(id) else { return VoiceMessageUpload(progress: progress, stop: nil) }
        return VoiceMessageUpload(progress: progress) { [weak self] in self?.stopUpload(id) }
    }

    /// The message stays, marked as not sent. The piece on its way is answered first, so trying again starts cleanly.
    private func stopUpload(_ id: UUID) {
        guard uploadingVoice.remove(id) != nil else { return }
        line[id]?.task.cancel()
    }

    /// How far your message got, in the Mac's words.
    func delivery(of message: LinkMessage) -> String {
        if sending.contains(message.id) { return "Sending…" }
        if unsent[message.id] != nil { return "Not delivered" }
        return message.delivered ? "Delivered" : "Sent"
    }

    /// Whether the Hub does not have your message yet, while it is sent or after it failed.
    func isUnsent(_ message: LinkMessage) -> Bool { unsent[message.id] != nil }

    /// Whether your message did not go through and nothing is trying it now.
    func hasFailed(_ message: LinkMessage) -> Bool { unsent[message.id] != nil && !sending.contains(message.id) }

    func unsentReason(of message: LinkMessage) -> String? { unsent[message.id]?.reason }

    /// Only while nothing newer has come: out of its place, a message may no longer make sense.
    func canTryAgain(_ message: LinkMessage) -> Bool { hasFailed(message) && isNewest(message) }

    private func isNewest(_ message: LinkMessage) -> Bool { observedMessages(of: message.conversationID)?.last?.id == message.id }

    /// `task` is one of the bots' tasks the message is about; the Hub carries it to the bot.
    func ownerAway() async throws -> LinkOwnerAway? {
        guard case .ownerAway(let away) = try await pairing.request(.ownerAway) else {
            throw LinkError("The Hub could not read Away mode.")
        }
        return away
    }

    func setOwnerAway(_ away: LinkOwnerAway?) async throws {
        guard case .ownerAway = try await pairing.request(.setOwnerAway(away)) else {
            throw LinkError("The Hub could not change Away mode.")
        }
    }

    func send(_ body: String, files: [OutgoingFile] = [], to conversation: some HubConversation,
              task: LinkTaskReference? = nil, interrupt: Bool = false) async throws {
        let id = try queue(body, files: files, to: conversation, task: task, interrupt: interrupt)
        await deliver(id)
    }

    /// Sends a message `queue` or `forward` left waiting, trying again after short pauses.
    func deliver(_ id: UUID) async { await deliver(id, pauses: retryPauses) }

    /// Sends a file of `thread` on to a bot or group, which may be another Hub's, as if the person had
    /// attached it there: one message from them with the file, and the comment as its words. A Hub keeps
    /// each conversation's files to itself, so the file comes down to this phone if it is not here yet and
    /// goes up again with the message. The message shows at once and waits for `deliver`.
    func forward(_ attachment: LinkAttachment, from source: HubChats, in thread: HubThread, saying comment: String,
                 to conversation: HubThread) async throws -> UUID {
        guard AttachmentForwarding.canForward(attachment) else { throw LinkError("Only files can be forwarded.") }
        let url = try await source.file(for: attachment, in: thread)
        return try queue(comment.trimmingCharacters(in: .whitespacesAndNewlines),
                         files: [OutgoingFile(url: url, filename: attachment.filename, mediaType: attachment.mediaType)],
                         to: conversation)
    }

    /// Shows a message at once and keeps it, files included, until it is delivered.
    func queue(_ body: String, files: [OutgoingFile], to conversation: some HubConversation,
               task: LinkTaskReference? = nil, interrupt: Bool = false) throws -> UUID {
        try refreshUnsent()
        var (outgoing, attachments) = try OutgoingMessages.make(body, files: files, to: conversation.conversationID)
        outgoing.taskID = task?.id
        outgoing.interrupt = interrupt ? true : nil
        let entry = UnsentMessage(outgoing: outgoing, attachments: attachments, typed: body, createdAt: Date(), task: task)
        // Kept first, files included, so a message that does not go through can go later.
        var added: [URL] = []
        do {
            for (file, attachment) in zip(files, attachments) {
                let copy = outgoingFileURL(for: attachment)
                guard !FileManager.default.fileExists(atPath: copy.path) else { continue }
                try prepareFolder(for: copy)
                added.append(copy)
                try FileManager.default.copyItem(at: file.url, to: copy)
            }
            unsent[outgoing.id] = entry
            try saveUnsent(unsent)
        } catch {
            unsent[outgoing.id] = nil
            for copy in added {
                try? FileManager.default.removeItem(at: copy)
                removeEmptyFolder(of: copy)
            }
            throw error
        }
        // Shown at once; the Hub's copy replaces it.
        showIfMissing(entry)
        saveCache()
        return outgoing.id
    }

    func tryAgain(_ message: LinkMessage) async {
        // Another window may have deleted it: saving what this one remembers would bring it back.
        guard (try? refreshUnsent()) != nil, canTryAgain(message), unsent[message.id] != nil else { return }
        unsent[message.id]?.stopped = nil
        try? saveUnsent(unsent)
        await deliver(message.id, pauses: [.zero])
    }

    /// Tries after each pause until the Hub has the message, and stops once something newer has come.
    /// It goes with the same ID each time, so a Hub that took it already keeps the one copy.
    private func deliver(_ id: UUID, pauses: [Duration]) async {
        guard !sending.contains(id), let message = unsent[id] else { return }
        sending.insert(id)
        defer { sending.remove(id) }
        let conversationID = message.outgoing.conversationID
        let before = line.filter { $0.value.conversationID == conversationID }
        let isVoice = message.attachments.contains { $0.voice != nil }
        guard isVoice || !before.isEmpty else { return await attempt(id, pauses: pauses) }
        // Only what was just written joins the line, never one that did not go through before something newer came.
        guard let messages = conversations[conversationID], let index = messages.firstIndex(where: { $0.id == id }),
              index == messages.count - 1 || (isUntried(id) && messages[(index + 1)...].allSatisfy { isUntried($0.id) }) else { return }
        // A task of its own, which × can stop for a voice message.
        let task = Task {
            for earlier in before.values { await earlier.task.value }
            await attempt(id, pauses: pauses, behind: Set(before.keys))
        }
        line[id] = (conversationID, task)
        if isVoice { uploadingVoice.insert(id) }
        await task.value
        line[id] = nil
        uploadingVoice.remove(id)
    }

    /// Whether nothing newer has come. In the line, what waits behind a message is not newer, nor is what went before it,
    /// which the Hub may date later than this one was written.
    private func isNext(_ id: UUID, in conversationID: UUID, behind earlier: Set<UUID>) -> Bool {
        guard let messages = conversations[conversationID], let index = messages.firstIndex(where: { $0.id == id }) else { return false }
        return messages[(index + 1)...].allSatisfy {
            earlier.contains($0.id) || (line[id] != nil && (line[$0.id] != nil || isUntried($0.id)))
        }
    }

    /// Written, but not tried yet: it joins the line a moment later.
    private func isUntried(_ id: UUID) -> Bool { unsent[id].map { $0.reason == nil } ?? false }

    private func attempt(_ id: UUID, pauses: [Duration], behind earlier: Set<UUID> = []) async {
        var asked = false
        // Written in time and only held up by the line, it goes once whatever came meanwhile, such as the bot's answer.
        var waited = !earlier.isEmpty
        for pause in pauses {
            try? await Task.sleep(for: pause)
            // Stopped in another window, it waits for the person here too; Try Again takes that back first.
            guard (try? refreshUnsent()) != nil, let message = unsent[id], message.stopped != true else { return }
            let conversationID = message.outgoing.conversationID
            let isVoice = message.attachments.contains { $0.voice != nil }
            if isVoice, Task.isCancelled { return stopped(id, in: conversationID, asked: asked) }
            guard waited || isNext(id, in: conversationID, behind: earlier) else { return }
            waited = false
            do {
                if isVoice { uploadingVoice.insert(id) }
                // Files first: the Hub refuses a message that points at a file it lacks.
                for attachment in message.attachments {
                    try await pairing.upload(outgoingFileURL(for: attachment), as: attachment, to: conversationID) { arrived in
                        if isVoice { voiceProgress[id] = max(voiceProgress[id] ?? 0, Double(arrived) / Double(max(1, attachment.byteCount))) }
                    }
                    try refreshUnsent()
                    guard let kept = unsent[id], kept.stopped != true else { return }
                }
                if isVoice {
                    try Task.checkCancellation()
                    // Asked for now, the message can no longer be held back.
                    uploadingVoice.remove(id)
                    asked = true
                }
                guard case .message(let sent) = try await pairing.request(.send(message.outgoing)) else {
                    throw LinkError("The Hub sent an unexpected answer.")
                }
                settle([sent])
                merge([sent], into: conversationID)
                try? await load(conversationID)
                saveCache()
                if let target = shareTargets.first(where: { $0.key.conversation == conversationID }) {
                    await ConversationSuggestions.donate(ConversationSuggestions.intent(sentTo: target), .outgoing, of: target)
                }
                return
            } catch {
                guard (try? refreshUnsent()) != nil, unsent[id] != nil else { return }
                if isVoice, Task.isCancelled { return stopped(id, in: conversationID, asked: asked) }
                unsent[id]?.reason = error.localizedDescription
                try? saveUnsent(unsent)
            }
        }
    }

    private func stopped(_ id: UUID, in conversationID: UUID, asked: Bool) {
        unsent[id]?.reason = "You stopped the upload."
        unsent[id]?.stopped = true
        try? saveUnsent(unsent)
        // An earlier try may have got through with its answer lost: then it is sent, and the Hub's copy says so.
        if asked { Task { try? await load(conversationID) } }
    }

    /// Your messages the Hub now has, as when it took one whose answer was lost, need no sending again.
    private func settle(_ messages: [LinkMessage]) {
        guard !messages.isEmpty, (try? refreshUnsent()) != nil else { return }
        let arrived = messages.filter { unsent[$0.id]?.outgoing.conversationID == $0.conversationID }
        guard !arrived.isEmpty else { return }
        var remaining = unsent
        for message in arrived { remaining[message.id] = nil }
        guard (try? saveUnsent(remaining)) != nil else { return }
        for message in arrived {
            guard let sent = unsent.removeValue(forKey: message.id) else { continue }
            voiceProgress[message.id] = nil
            let stillQueued = unsentFileIDs
            for attachment in sent.attachments {
                let source = outgoingFileURL(for: attachment)
                let cached = cachedFileURL(for: attachment, in: message.conversationID)
                do {
                    try prepareFolder(for: cached)
                    if stillQueued.contains(attachment.id.uuidString) {
                        try FileManager.default.copyItem(at: source, to: cached)
                    } else {
                        try FileManager.default.moveItem(at: source, to: cached)
                        removeEmptyFolder(of: source)
                    }
                    leaveOutOfBackups(cached.deletingLastPathComponent())
                } catch { continue } // The Hub has the file and can supply it when opened.
            }
        }
    }

    /// A message that did not go through, taken off the conversation to be edited: what was typed,
    /// and its files as if picked again.
    func takeBack(_ message: LinkMessage, in conversation: some HubConversation) throws -> (text: String, files: [OutgoingFile]) {
        try refreshUnsent()
        guard let kept = unsent[message.id], kept.outgoing.conversationID == conversation.conversationID, hasFailed(message) else {
            throw LinkError("The message is being sent.")
        }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var takenBack = false
        defer { if !takenBack { try? FileManager.default.removeItem(at: staging) } }
        let files = try kept.attachments.map { attachment in
            let url = staging.appendingPathComponent(attachment.id.uuidString, isDirectory: true)
                .appendingPathComponent(outgoingFileURL(for: attachment).lastPathComponent)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: outgoingFileURL(for: attachment), to: url)
            return OutgoingFile(url: url, filename: attachment.filename, mediaType: attachment.mediaType, voice: attachment.voice,
                                annotation: attachment.annotation)
        }
        try delete(message, in: conversation)
        takenBack = true
        return (kept.typed, files)
    }

    /// Removes a message that did not go through, and the copies of its files kept to send it.
    func delete(_ message: LinkMessage, in conversation: some HubConversation) throws {
        try refreshUnsent()
        guard hasFailed(message), let kept = unsent[message.id], kept.outgoing.conversationID == conversation.conversationID else { return }
        var remaining = unsent
        remaining[message.id] = nil
        try saveUnsent(remaining)
        unsent = remaining
        voiceProgress[message.id] = nil
        let stillQueued = unsentFileIDs
        for attachment in kept.attachments where !stillQueued.contains(attachment.id.uuidString) {
            let file = outgoingFileURL(for: attachment)
            try? FileManager.default.removeItem(at: file)
            removeEmptyFolder(of: file)
        }
        setMessages(conversations[conversation.conversationID]?.filter { $0.id != message.id }, of: conversation.conversationID)
        saveCache()
    }

    /// All writers run on the main actor. Read the latest outbox before changing it, including after a Hub request.
    private func refreshUnsent() throws {
        let saved = try readUnsent()
        guard saved != unsent else { return }
        let removed = unsent.filter { saved[$0.key] == nil }
        unsent = saved
        if !removed.isEmpty, let latest = cacheFile.load() {
            // Another window may have deleted the draft or received its message from the Hub.
            for (id, entry) in removed {
                let conversationID = entry.outgoing.conversationID
                if let message = latest.conversations[conversationID]?.first(where: { $0.id == id }) {
                    merge([message], into: conversationID)
                } else {
                    setMessages(conversations[conversationID]?.filter { $0.id != id }, of: conversationID)
                }
            }
        }
        for entry in saved.values { showIfMissing(entry) }
    }

    private func showIfMissing(_ entry: UnsentMessage) {
        let outgoing = entry.outgoing
        guard let createdAt = entry.createdAt,
              conversations[outgoing.conversationID]?.contains(where: { $0.id == outgoing.id }) != true else { return }
        let message = LinkMessage(id: outgoing.id, conversationID: outgoing.conversationID, author: .you, body: outgoing.body,
                                  createdAt: createdAt, delivered: false, attachments: entry.attachments, task: entry.task)
        merge([message], into: outgoing.conversationID)
    }

    private func readUnsent() throws -> [UUID: UnsentMessage] {
        do {
            return try JSONDecoder().decode([UUID: UnsentMessage].self, from: Data(contentsOf: unsentURL))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
    }

    private func saveUnsent(_ messages: [UUID: UnsentMessage]) throws {
        try prepareFolder(for: unsentURL)
        try JSONEncoder().encode(messages).write(to: unsentURL, options: .atomic)
    }

    /// A recording, as the Mac sends one: the audio with its transcript, under "Voice message". It shows at once and
    /// waits for `deliver`.
    func queueVoice(_ audio: URL, voice: LinkVoice, to conversation: some HubConversation) throws -> UUID {
        try queue("", files: [OutgoingFile(url: audio, filename: "Voice message.caf", mediaType: "audio/x-caf",
                                           voice: voice)], to: conversation)
    }

    /// The file on this phone, downloaded from the Hub the first time it is asked for.
    func file(for attachment: LinkAttachment, in conversation: some HubConversation) async throws -> URL {
        if let kept = downloadedFile(for: attachment, in: conversation) {
            markUsed(cacheFolder(for: attachment, in: conversation.conversationID))
            return kept
        }
        let url = cachedFileURL(for: attachment, in: conversation.conversationID)
        let kept = try await pairing.cachedFile(attachment, from: conversation.conversationID, savingTo: url)
        leaveOutOfBackups(url.deletingLastPathComponent())
        return kept
    }

    /// The preview, unlike a shared cache fill, must be able to stop at Done.
    func previewFile(_ attachment: LinkAttachment, in thread: HubThread, progress: @MainActor (Int) -> Void) async throws -> URL {
        if let kept = downloadedFile(for: attachment, in: thread) { return kept }
        let url = cachedFileURL(for: attachment, in: thread.conversationID)
        let kept = try await pairing.previewFile(attachment, from: thread.conversationID, savingTo: url, progress: progress)
        leaveOutOfBackups(url.deletingLastPathComponent())
        return kept
    }

    /// How much room downloaded files take on this phone for each Hub before the least recently shown go.
    static let keptFilesLimit = 512 * 1024 * 1024

    /// Drops the least recently shown files past the limit; the Hub still has them, so they come down
    /// again if shown. Files of messages not yet sent are the only copies: they stay, and stay in the
    /// phone's backups, which every other file is left out of, including those kept by earlier versions.
    @discardableResult func dropOldFiles(over limit: Int = HubChats.keptFilesLimit) -> Task<Void, Never> {
        let files = filesFolder
        return Task {
            let folders = await Task.detached(priority: .utility) { Self.measureFolders(in: files) }.value
            trimMeasuredFolders(folders, over: limit)
        }
    }

    func trimMeasuredFolders(_ folders: [(url: URL, size: Int64)], over limit: Int) {
        guard !folders.isEmpty else { return }
        // Queueing and deletion run on the main actor. Consult the current journal here as another
        // chat model can share it, then finish without yielding between checking ownership and eviction.
        let saved = (try? readUnsent()).map(Self.fileIDs)
        let pending = unsentFileIDs
        let candidates = folders.compactMap { folder -> (url: URL, size: Int64, used: Date, keep: Bool)? in
            // Folders can be removed or opened again while the scan is away.
            var url = folder.url
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isExcludedFromBackupKey]),
                  let used = values.contentModificationDate else { return nil }
            let name = url.lastPathComponent
            // Only the bare attachment-ID folders can hold outgoing files. Keep those if the journal is unreadable.
            let keep = pending.contains(name) || (saved?.contains(name) ?? (UUID(uuidString: name) != nil))
            if values.isExcludedFromBackup != !keep { setBackupExclusion(!keep, for: url) }
            return (url, folder.size, used, keep)
        }
        forgetCards(of: HubPairing.trimCachedFiles(candidates, over: Int64(limit)))
    }

    private static func fileIDs(in messages: [UUID: UnsentMessage]) -> Set<String> {
        Set(messages.values.flatMap { $0.attachments.map(\.id.uuidString) })
    }

    private var unsentFileIDs: Set<String> { Self.fileIDs(in: unsent) }

    nonisolated private static func measureFolders(in filesFolder: URL) -> [(url: URL, size: Int64)] {
        let keys: [URLResourceKey] = [.fileSizeKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: filesFolder, includingPropertiesForKeys: [])) ?? []
        return folders.map { folder in
            let size = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.allObjects as? [URL] ?? [])
                .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return (folder, size)
        }
    }

    private func forgetCards(of folders: [URL]) {
        for folder in folders { knownCards.removeObject(forKey: folder.appendingPathComponent(".card.json") as NSURL) }
    }

    /// Pixels on the long side of the Hub's previews, enough for a picture's bubble.
    static let previewPixels = 720

    /// The Hub's small picture of a file, so its bubble shows without the file coming down; kept on
    /// this phone where the file would go. Nil when the Hub has nothing to show for it.
    func preview(of attachment: LinkAttachment, in conversation: some HubConversation) async throws -> URL? {
        if let kept = keptPreview(for: attachment, in: conversation) {
            markUsed(cacheFolder(for: attachment, in: conversation.conversationID))
            return kept
        }
        let url = previewURL(for: attachment, in: conversation)
        let preview = try await pairing.preview(of: attachment.id, in: conversation.conversationID, pixels: Self.previewPixels,
                                                savingTo: url)
        if preview != nil { leaveOutOfBackups(url.deletingLastPathComponent()) }
        return preview
    }

    func keptPreview(for attachment: LinkAttachment, in conversation: some HubConversation) -> URL? {
        let url = previewURL(for: attachment, in: conversation)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func previewURL(for attachment: LinkAttachment, in conversation: some HubConversation) -> URL {
        cacheFolder(for: attachment, in: conversation.conversationID).appendingPathComponent(".preview-\(Self.previewPixels)")
    }

    func viewedPatchFiles(_ attachment: LinkAttachment, in conversation: some HubConversation) -> Set<String> {
        patchReviews.viewed(attachment: attachment.id, in: conversation.conversationID)
    }

    func saveViewedPatchFiles(_ paths: Set<String>, for attachment: LinkAttachment, in conversation: some HubConversation) {
        try? patchReviews.save(paths, attachment: attachment.id, in: conversation.conversationID)
    }

    /// Comments on a file, sent or still waiting above the composer, as far back as the conversation has loaded.
    func annotations(on attachment: LinkAttachment, in conversation: some HubConversation) -> [LinkAnnotation] {
        let sent = messages(of: conversation).flatMap(\.attachments).compactMap(\.annotation)
        let waiting = annotationDrafts.drafts(in: conversation.conversationID).map(\.annotation)
        return (sent + waiting).filter { $0.sourceAttachmentID == attachment.id }
    }

    /// The file on this phone if it is already downloaded.
    func downloadedFile(for attachment: LinkAttachment, in conversation: some HubConversation) -> URL? {
        let url = cachedFileURL(for: attachment, in: conversation.conversationID)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        // Only the owning conversation can open a file that is still waiting to be sent.
        let outgoing = outgoingFileURL(for: attachment)
        guard FileManager.default.fileExists(atPath: outgoing.path),
              unsent.values.contains(where: { $0.outgoing.conversationID == conversation.conversationID
                  && $0.outgoing.attachmentIDs.contains(attachment.id) }) else { return nil }
        return outgoing
    }

    private func cacheFolder(for attachment: LinkAttachment, in conversationID: UUID) -> URL {
        filesFolder.appendingPathComponent("\(conversationID.uuidString)-\(attachment.id.uuidString)", isDirectory: true)
    }

    func cachedFileURL(for attachment: LinkAttachment, in conversationID: UUID) -> URL {
        cacheFolder(for: attachment, in: conversationID).appendingPathComponent("content", isDirectory: true)
            .appendingPathComponent(outgoingFileURL(for: attachment).lastPathComponent)
    }

    private var filesFolder: URL { pairing.directory.appendingPathComponent("Files", isDirectory: true) }

    /// Files live under their ID, keeping their name so Quick Look and sharing show it.
    private func outgoingFileURL(for attachment: LinkAttachment) -> URL {
        let name = URL(fileURLWithPath: attachment.filename).lastPathComponent
        return filesFolder.appendingPathComponent(attachment.id.uuidString, isDirectory: true)
            .appendingPathComponent(name.isEmpty ? "Attachment" : name)
    }

    /// A shared card's last picture, kept beside its attachment's file so both go together.
    func cardURL(for attachment: LinkAttachment, in conversation: some HubConversation) -> URL {
        cacheFolder(for: attachment, in: conversation.conversationID).appendingPathComponent(".card.json")
    }

    func keep(_ card: LinkCardInfo, for attachment: LinkAttachment, in conversation: some HubConversation) {
        let url = cardURL(for: attachment, in: conversation)
        if card.streamOnly == true || attachment.streamsOnly(in: library) {
            knownCards.removeObject(forKey: url as NSURL)
            try? FileManager.default.removeItem(at: url)
            library.discardCardPreviews([attachment.id], conversationID: conversation.conversationID)
            return
        }
        guard (try? prepareFolder(for: url)) != nil else { return }
        try? JSONEncoder().encode(card).write(to: url, options: .atomic)
        leaveOutOfBackups(url.deletingLastPathComponent())
    }

    private func removeEmptyFolder(of file: URL) {
        // rmdir succeeds only for an empty folder, even if another file is added meanwhile.
        _ = rmdir(file.deletingLastPathComponent().path)
    }

    private func prepareFolder(for url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    /// A copy the Hub has stays out of the phone's backups; restored, it downloads again when shown.
    private func leaveOutOfBackups(_ folder: URL) { setBackupExclusion(true, for: folder) }

    private func setBackupExclusion(_ excluded: Bool, for folder: URL) {
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? url.setResourceValues(values)
    }

    /// Notes a file as just shown, so it is among the last to go past the limit.
    private func markUsed(_ folder: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()],
                                               ofItemAtPath: folder.path)
    }

    /// The first time, the newest page only; after that, what is new, a page at a time. A message
    /// the bot has not taken yet is read again until it shows as delivered.
    private func load(_ conversationID: UUID) async throws {
        let fetched = try await fetch(conversationID)
        apply(fetched)
        if let failure = fetched.failure { throw failure }
    }

    /// The pages `fetch` brought of a conversation, for `apply` to show in one go.
    private struct Fetched: Sendable {
        let conversationID: UUID
        /// Where the pages start; nil for the newest page of a conversation not loaded before.
        let after: Int?
        var pages: [LinkMessages]
        /// Why the pages stop short, when a later one did not come.
        var failure: (any Error)?
    }

    private static func isPending(_ message: LinkMessage) -> Bool { message.author == .you && !message.delivered }

    private func fetch(_ conversationID: UUID) async throws -> Fetched {
        guard let after = read[conversationID] else {
            let page = try await self.page(LinkMessagePage(conversationID: conversationID, limit: Self.pageSize))
            return Fetched(conversationID: conversationID, after: nil, pages: [page])
        }
        var fetched = Fetched(conversationID: conversationID, after: after, pages: [])
        var at = after
        while true {
            let page: LinkMessages
            do {
                page = try await self.page(LinkMessagePage(conversationID: conversationID, after: at, limit: 2 * Self.pageSize))
            } catch {
                // What came is kept; the rest loads next time.
                if fetched.pages.isEmpty { throw error }
                fetched.failure = error
                return fetched
            }
            fetched.pages.append(page)
            at += page.messages.count
            if page.messages.contains(where: Self.isPending) || page.messages.isEmpty || at >= page.count { return fetched }
        }
    }

    private func apply(_ fetched: Fetched) {
        let conversationID = fetched.conversationID
        guard var at = fetched.after else {
            guard let page = fetched.pages.first else { return }
            settle(page.messages)
            merge(page.messages, into: conversationID)
            let first = page.start ?? 0
            setStart(first, of: conversationID)
            let pending = page.messages.firstIndex(where: Self.isPending)
            read[conversationID] = pending.map { first + $0 } ?? page.count
            return
        }
        for page in fetched.pages {
            settle(page.messages)
            merge(page.messages, into: conversationID)
            if let pending = page.messages.firstIndex(where: Self.isPending) {
                read[conversationID] = at + pending
                return
            }
            at += page.messages.count
            read[conversationID] = at
        }
    }

    /// How many conversations load at once when everything syncs: enough to hide the Hub's round trips, few enough
    /// not to crowd a slow link.
    static let loadingWidth = 4

    private func loadChats(bots: [LinkBot] = [], groups: [LinkGroup]) async -> Error? {
        await reactionSync.load(bots: bots, groups: groups, messages: { conversations[$0] },
                                loadPages: loadConversations, request: pairing.request,
                                replace: { setMessages($0, of: $1) })
    }

    /// Publish the open conversation immediately and the first few recent
    /// ones together, without redrawing for each of the remaining pages.
    private func loadConversations(_ ids: [UUID]) async -> Error? {
        var failure: Error?
        var rest = LibrarySync.recent(ids) { id in
            conversations[id]?.last?.createdAt ?? thread(of: id)?.createdAt ?? .distantPast
        }[...]
        if let shown = shownConversation, let index = rest.firstIndex(of: shown) {
            rest.remove(at: index)
            do { try await load(shown) } catch { failure = error }
        }
        func show(_ result: Result<Fetched, any Error>) {
            switch result {
            case .success(let fetched):
                apply(fetched)
                if let failed = fetched.failure { failure = failure ?? failed }
            case .failure(let error):
                failure = failure ?? error
            }
        }
        let first = Set(rest.prefix(Self.loadingWidth))
        let results = await withTaskGroup(of: Result<Fetched, any Error>.self) { group in
            var results: [Result<Fetched, any Error>] = []
            for _ in 0..<Self.loadingWidth {
                guard let id = rest.popFirst() else { break }
                group.addTask { await self.fetchResult(id) }
            }
            while let result = await group.next() {
                if case .success(let page) = result, first.contains(page.conversationID) { show(result) }
                else { results.append(result) }
                if !Task.isCancelled, let id = rest.popFirst() {
                    group.addTask(priority: .utility) { await self.fetchResult(id) }
                }
            }
            return results
        }
        results.forEach(show)
        return failure
    }

    private func fetchResult(_ conversationID: UUID) async -> Result<Fetched, any Error> {
        do { return .success(try await fetch(conversationID)) } catch { return .failure(error) }
    }

    /// Opens the conversation at a message, as opening a task does: the next time it shows, or now if it is open.
    func land(on messageID: UUID, in conversation: some HubConversation) { landings[conversation.conversationID] = messageID }

    /// The message the conversation is to show, until `landed(in:)`.
    func landing(in conversation: some HubConversation) -> UUID? { landings[conversation.conversationID] }

    func landed(in conversation: some HubConversation) { landings[conversation.conversationID] = nil }

    /// Loads earlier pages until this phone has the message, so the conversation can show it, at most `pages` of them.
    /// Whether it has it.
    func loadUntil(_ messageID: UUID, in conversation: some HubConversation, pages: Int = 20) async -> Bool {
        for _ in 0..<pages {
            if messages(of: conversation).contains(where: { $0.id == messageID }) { return true }
            guard hasEarlier(conversation), (try? await loadEarlier(conversation)) != nil else { return false }
        }
        return messages(of: conversation).contains { $0.id == messageID }
    }

    /// Whether earlier messages wait on the Hub, to load as the person scrolls back.
    func hasEarlier(_ conversation: some HubConversation) -> Bool {
        _ = observedMessages(of: conversation.conversationID)
        return (start[conversation.conversationID] ?? 0) > 0
    }

    func loadEarlier(_ conversation: some HubConversation) async throws {
        let id = conversation.conversationID
        guard let first = start[id], first > 0 else { return }
        let page = try await self.page(LinkMessagePage(conversationID: id, before: first, limit: Self.pageSize))
        settle(page.messages)
        let known = Set((conversations[id] ?? []).map(\.id))
        setMessages(page.messages.filter { !known.contains($0.id) } + (conversations[id] ?? []), of: id)
        setStart(page.start ?? 0, of: id)
        saveCache()
    }

    /// Where the earliest message this phone has sits in a conversation; nil until it first loads.
    func loadedStart(of conversation: some HubConversation) -> Int? {
        observedMessages(of: conversation.conversationID) == nil ? nil : start[conversation.conversationID] ?? 0
    }

    /// A page of messages before position `before`, leaving what the conversation shows alone.
    func messages(of conversation: some HubConversation, before: Int) async throws -> LinkMessages {
        try await page(LinkMessagePage(conversationID: conversation.conversationID, before: before, limit: Self.pageSize))
    }

    /// A disconnected phone can miss messageChanged. Fetch only the row we answered and
    /// check its ID in case the transcript has shifted since this window first loaded it.
    func refreshToolCard(_ request: LinkToolRequest, in thread: HubThread) async {
        let id = thread.conversationID
        guard let index = conversations[id]?.firstIndex(where: { $0.requestedTool == request }),
              let response = try? await page(LinkMessagePage(conversationID: id, after: (start[id] ?? 0) + index, limit: 1)),
              let row = response.messages.first, row.id == request.id, row.conversationID == id,
              let current = row.requestedTool, current.state != .waiting else { return }
        try? await apply(.messageChanged(row))
    }

    private func page(_ request: LinkMessagePage) async throws -> LinkMessages {
        guard case .messages(let page) = try await pairing.request(.messagePage(request)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return page
    }

    /// Messages arriving in any order, such as a page landing after one sent from here, keep the
    /// conversation's order. Nothing new changes nothing, so the conversation is not drawn again for it.
    private func merge(_ messages: [LinkMessage], into conversationID: UUID) {
        let before = conversations[conversationID]
        guard !messages.isEmpty || before == nil else { return }
        var list = before ?? []
        for message in messages {
            if let index = list.firstIndex(where: { $0.id == message.id }) {
                // A page requested before messageChanged must not reopen an answered card.
                if let tool = list[index].requestedTool, tool.state != .waiting, message.requestedTool?.state == .waiting { continue }
                list[index] = message
            } else { list.append(message) }
        }
        let merged = list.enumerated()
            .sorted { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) }
            .map(\.element)
        guard merged != before else { return }
        setMessages(merged, of: conversationID)
    }
}

/// The home screen once paired: the bots and groups of the Hubs shown, newest conversation first.
struct AgentsView: View {
    let pairings: [HubPairing]
    /// A tapped notification's conversation, until it opens.
    @Binding var opening: NotificationRoute?
    @Environment(\.scenePhase) private var phase
    /// The conversation open, over the list or beside it.
    @State private var navigation = HomeNavigation()
    /// Handed to the conversation open, which opens others with it. The same one throughout, so the conversation is
    /// not drawn again each time the list is.
    @State private var opener = ThreadOpener()
    /// The room the screen has, which decides between one column and two.
    @State private var size = CGSize.zero
    /// Kept per Hub, so what each Hub loaded stays while others join or leave.
    @State private var chats: [HubChats] = []
    /// The space shown: a Hub's by `CurrentHub.space`, or one the person made by its ID; empty for All.
    @AppStorage("space") private var space = ""
    /// The joined Hubs' spaces in the person's order, after All.
    @AppStorage(HubSpaceOrder.key) private var hubOrder = ""
    @AppStorage(ConversationOrder.key) private var conversationOrder = ConversationOrder.standard.rawValue
    @AppStorage(ConversationRowDetail.key) private var rowDetail = ConversationRowDetail.standard.rawValue
    @AppStorage(ConversationListStyle.key) private var listStyle = ConversationListStyle.standard.rawValue
    @AppStorage(SuspendedChats.key) private var hidesSuspended = false
    @State private var showsSuspended = false
    /// The spaces the person made, kept on this phone.
    private let spaceList = SpaceList.phone
    /// Carries them to the person's other devices through iCloud.
    @State private var spaceSync: SpaceCloudSync?
    /// A new space, starting with the bot or group it was made from, if any.
    @State private var naming: SpaceNaming?
    @State private var spaceName = ""
    @State private var editingSpaces = false
    @State private var showingMore = false
    /// What was picked in the … sheet; it opens once that sheet has gone.
    @State private var chosen: MoreChoice?
    @State private var showingProfile = false
    @Environment(\.accessibilityReduceMotion) private var reduceBannerMotion
    @State private var showingSettings = false
    @AppStorage(TaskListFilter.key) private var taskFilter = TaskListFilter.standard
    /// The task being written about, from the Tasks section.
    @State private var feedbackTask: TaskEntry?
    /// The held call being decided, from the Approvals section.
    @State private var decidingApproval: ApprovalChoice?
    /// Several held calls being decided from the section's menu, and what went wrong with some.
    @State private var decidingSeveral = false
    @State private var approvalProblem: String?
    @State private var showsAllTasks = false
    @State private var player = FloatingPlayer()
    @State private var showingLibrary = false
    /// The row of the Library tapped in the list, whose page the Library opens on.
    @State private var librarySection: LibrarySection?
    @State private var librarySearch = ""
    @State private var returns: [(stack: [ChatLink], source: ProfileSource)] = []
    @AppStorage(LibraryInChats.key) private var showsLibrary = false
    @State private var arrangingPins = false
    /// Something pinned or found from the Library, open over the whole screen.
    @State private var sharingItem: LibraryItem?
    @State private var openingItem: LibraryItem?
    @State private var widgetNotice: String?
    @State private var creation = ChatCreation()
    @State private var composeIn: ChatLink?
    @State private var search = ""
    /// Messages that say what was searched for, as the Hubs found them, for the search they belong to.
    @State private var mentions: (term: String, found: [Mention])?
    /// Show All under the mentions, until the search changes.
    @State private var showsAllMentions = false
    /// Whether the search field has the keyboard, as Search Conversations gives it.
    @FocusState private var searchFocused: Bool
    @State private var editing: Row?
    /// The bot whose activity is open from its menu.
    @State private var showingActivity: Row?
    /// Where the system's vertical bar is, as on the iPhone Duo's cover screen; nil without one.
    @State private var verticalBar: HorizontalEdge?

    private var layout: HomeLayout { HomeLayout.choose(size: size, verticalBar: verticalBar) }

    private struct Row: Identifiable {
        let chats: HubChats
        let thread: HubThread
        let id: ChatLink
        var restoredDraft: LinkGroupDraft?
    }

    /// A message found by a search, in the row of its conversation.
    private struct Mention: Identifiable {
        let row: Row
        let match: LinkMessageMatch
        var id: UUID { match.messageID }
    }

    private struct SpaceNaming {
        var adding: Row?
    }

    private var spaces: Spaces { HubChats.spaces(space, of: chats, custom: spaceList.spaces, order: hubOrder) }
    private var customSpace: CustomSpace? { spaces.shownCustom }
    private var spaceChats: HubChats? { spaces.selectedHub(in: chats) }
    private var libraryHubs: [HubChats] { spaceChats.map { [$0] } ?? chats }

    /// The joined Hubs in the order the person put their spaces in.
    private var spaceHubs: [HubChats] { HubSpaceOrder(stored: hubOrder).sorted(chats) { CurrentHub.space(of: $0.pairing) } }

    private var rows: [Row] {
        HubChats.threads(in: spaces, of: chats).map { hub, thread in
            Row(chats: hub, thread: thread, id: ChatLink(hub: CurrentHub.name(of: hub.pairing), thread: thread.id))
        }
    }

    private var home: some View {
        let rows = rows
        opener.open = { hub, thread in
            guard chats.contains(where: { $0 === hub }), hub.thread(thread) != nil else { return }
            navigation.openFromConversation(ChatLink(hub: CurrentHub.name(of: hub.pairing), thread: thread), in: layout)
        }
        opener.fromSheet = { hub, thread, source in
            let link = ChatLink(hub: CurrentHub.name(of: hub.pairing), thread: thread)
            guard chats.contains(where: { $0 === hub }), hub.thread(thread) != nil else { return }
            navigation.path.append(link)
            returns.append((navigation.stack, source))
        }
        opener.library = { section, search in
            librarySection = section
            librarySearch = search
            showingLibrary = true
        }
        return presentations(Group {
            if layout == .split {
                split(rows)
            } else {
                NavigationStack(path: $navigation.path) {
                    list(rows)
                        .navigationDestination(for: ChatLink.self) { conversation($0) }
                }
            }
        })
        .environment(\.openThread, opener)
        .onChange(of: navigation.stack) { old, new in
            let source = returns.last.flatMap { old == $0.stack && new == old.dropLast() ? $0.source : nil }
            returns.removeAll { !new.starts(with: $0.stack) }
            switch source {
            case .library(let section, let search):
                librarySection = section
                librarySearch = search
                showingLibrary = true
            case .members(let link, let draft):
                if let hub = chats.first(where: { CurrentHub.name(of: $0.pairing) == link.hub }),
                   let thread = hub.thread(link.thread), thread.group != nil {
                    editing = Row(chats: hub, thread: thread, id: link, restoredDraft: draft)
                }
            case nil: break
            }
        }
        .modifier(PlayerLayer(player: player, hubs: chats))
        // Choose navigation from the window, not the keyboard-compressed SwiftUI proposal.
        .background { HomeViewportReader(size: $size) }
        // A hardware keyboard's commands, in the menus holding ⌘ lists.
        .focusedSceneValue(\.homeCommands, commands(rows))
        // Unfolding the iPhone Duo or resizing an iPad window keeps the conversation that was open.
        .onChange(of: layout) { old, new in
            navigation.adapt(from: old, to: new, returningToSheet: returns.first?.stack.count == 1)
        }
        .onChange(of: navigation.current) { if composeIn != navigation.current { composeIn = nil } }
        .onChange(of: opening, initial: true, open)
        .onChange(of: opening?.noodlet.map { id in chats.map { $0.library.noodlets.contains { $0.id == id } } }) {
            if opening?.noodlet != nil { open() }
        }
        .onChange(of: chats.map(\.libraryState)) { if opening?.noodlet != nil { open() } }
        .alert(widgetNotice ?? "", isPresented: Binding(get: { widgetNotice != nil }, set: { if !$0 { widgetNotice = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    var body: some View {
        home
            .modifier(PhoneSearchSource(chats: chats, ready: chats.map { ObjectIdentifier($0.pairing) } == pairings.map(ObjectIdentifier.init),
                                        open: openResult))
        // Pushes bring changes while the app runs; coming to the front asks as well.
        .task(id: phase == .active) {
            if phase == .active { await spaceSync?.fetch() }
        }
        .onChange(of: chats.map { ListChange(hub: ObjectIdentifier($0), revision: $0.listRevision, loaded: $0.isLoaded) }) {
            open()
            forgetGone()
        }
        .onChange(of: hubOrder) { BotWidgetPublisher.shared.observer.updateOrder(hubOrder) }
        // Recount once after a burst of replies or read marks, outside the drawing pass.
        .task(id: chats.map(ObjectIdentifier.init)) { await AppBadge.follow(chats) }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            LibraryPictures.shared.checkConditions()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            LibraryPictures.shared.checkConditions()
        }
        // Back in front, as after switching airplane mode off in Control Center, a Hub not connected is tried at once.
        .onChange(of: phase) {
            // Going away, what was last synced is written now rather than a moment later, which may not come.
            LibraryPictures.shared.setActive(phase == .active)
            if phase == .background { for hub in chats { hub.flushCache() } }
            guard phase == .active else { return }
            for hub in chats { hub.resume() }
        }
        // Not while the phone is away, so the Hub knows at once to notify it instead.
        .task(id: FollowKey(hubs: pairings.map(CurrentHub.name), away: phase == .background)) {
            chats = pairings.map { pairing in chats.first { $0.pairing === pairing } ?? HubChats(pairing: pairing) }
            let hubs = chats
            spaceList.firstPins = { hubs.flatMap(\.pinsFromBefore) }
            if spaceSync == nil {
                spaceSync = SpaceCloudSync.ifEntitled(list: spaceList,
                                                      stateFile: URL.applicationSupportDirectory.appendingPathComponent("spaces-sync.json"))
            }
            guard phase != .background else { return }
            BotWidgetPublisher.shared.observer.watch(chats, spaces: spaceList, order: hubOrder)
            await withTaskGroup(of: Void.self) { group in
                for hub in chats { group.addTask { await hub.follow() } }
            }
        }
    }

    /// As on the Mac: the list in a column on the left, pinned bots on top, and the open conversation beside it.
    private func split(_ rows: [Row]) -> some View {
        GeometryReader { proxy in
            let columns = SplitColumns.layout(width: proxy.size.width, divisions: SplitColumns.divisions(in: proxy))
            HStack(spacing: 0) {
                NavigationStack { list(rows) }
                    .frame(width: columns.list)
                // Across a crease, the screen's own fold divides the columns.
                if columns.gap > 0 {
                    Color(.systemBackground).frame(width: columns.gap).ignoresSafeArea()
                } else {
                    Divider().ignoresSafeArea()
                }
                NavigationStack(path: $navigation.path) {
                    Group {
                        if let link = navigation.selection {
                            conversation(link).id(link)
                        } else {
                            ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                    .navigationDestination(for: ChatLink.self) { conversation($0) }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func conversation(_ link: ChatLink) -> some View {
        if let hub = chats.first(where: { CurrentHub.name(of: $0.pairing) == link.hub }) {
            ChatView(chats: hub, threadID: link.thread)
                .environment(\.joinedHubs, chats)
                .environment(\.focusNewMessage, composeIn == link ? Binding(get: {
                    composeIn == link && navigation.current == link
                }, set: { focused in
                    if !focused && composeIn == link { composeIn = nil }
                }) : .constant(false))
        }
    }

    /// A conversation deleted here or on another device, or whose Hub was left, closes, once its Hub has loaded.
    private func forgetGone() {
        navigation.remove { link in
            guard let hub = chats.first(where: { CurrentHub.name(of: $0.pairing) == link.hub }) else { return true }
            return hub.isLoaded && hub.thread(link.thread) == nil
        }
    }

    /// The rows as the list shows them, in its sections.
    private struct Listing {
        /// While searching, as on the Mac: the bots and groups that match, then each message that does.
        var search: ConversationSearch?
        var bots: [Row] = []
        var groups: [Row] = []
        /// What the Library has by that name, each kind under its title.
        var library: [(title: String, items: [LibraryItem])] = []
        var pinned: [HomePin<Row>] = []
        var unread: [Row] = []
        var rest: [Row] = []
        /// Out of the way at the end, while the person hides them.
        var suspended: [Row] = []

        var searching: Bool { search != nil }
        /// Top to bottom, as Next and Previous Conversation go through them.
        var order: [ChatLink] { (searching ? bots + groups : pinnedRows + unread + rest).map(\.id) }
        var pinnedRows: [Row] { pinned.compactMap { if case .conversation(_, let row) = $0 { row } else { nil } } }
    }

    private func listing(_ rows: [Row]) -> Listing {
        var listing = Listing(search: ConversationSearch(search))
        if let search = listing.search {
            let newest = rows.sorted { recency($0) > recency($1) }
            let byID = Dictionary(newest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let sections = search.sections(newest.map { $0.chats.searchCandidate($0.thread, id: $0.id) })
            listing.bots = sections.bots.compactMap { byID[$0] }
            listing.groups = sections.groups.compactMap { byID[$0] }
            let items = libraryItems, known = Dictionary(items.map { ($0.id, $0) }) { first, _ in first }
            listing.library = LibrarySection.found(search, in: items.map(\.listing)).map { ($0.title, $0.items.compactMap { known[$0.pin] }) }
            return listing
        }
        // As in Messages: pins in circles above the rest.
        let order = ConversationOrder(rawValue: conversationOrder) ?? .standard
        let isUnread = { (row: Row) in row.chats.countsAsUnread(row.thread) }
        // A new message brings one back, also in a muted group.
        let isHidden = { [hidesSuspended] (row: Row) in
            SuspendedChats.hides(row.chats.isSuspendedIndefinitely(row.thread), enabled: hidesSuspended, unread: row.chats.isUnread(row.thread))
        }
        listing.suspended = order.arranged(rows.filter(isHidden), isUnread: isUnread)
        let rows = rows.filter { !isHidden($0) }
        listing.pinned = pinned(rows)
        let isPinned = isPinned
        let others = rows.filter { !isPinned($0) }
        let unread = order.unread(others, isUnread: isUnread)
        listing.unread = unread
        listing.rest = order.arranged(others.filter { row in !unread.contains { $0.id == row.id } }, isUnread: isUnread)
        return listing
    }

    private func pinned(_ rows: [Row]) -> [HomePin<Row>] {
        HomePin.resolved(HubChats.pins(in: spaces, of: chats), rows: rows.map { ($0.chats.spaceMember(of: $0.thread), $0) }, library: libraryItems)
    }

    /// What the shown space holds of the Library.
    private var libraryItems: [LibraryItem] { HubChats.library(in: spaces, of: chats) }

    private func recency(_ row: Row) -> Date {
        row.chats.latestMessage(of: row.thread)?.createdAt ?? row.thread.createdAt
    }

    /// The mentions to list for this search, once its Hubs have answered; nil while they have not.
    private func shownMentions(_ listing: Listing, rows: [Row]) -> (shown: [Mention], hidden: Int)? {
        guard let search = listing.search, let mentions, mentions.term == search.term else { return nil }
        let besideNames = rows.contains { search.matches($0.thread.name) }
        return search.shown(mentions.found, besideNames: besideNames, showingAll: showsAllMentions)
    }

    /// Asks each Hub shown for the messages that say the term once typing pauses; a newer search cancels this one.
    private func findMentions(_ rows: [Row]) async {
        showsAllMentions = false
        guard let search = ConversationSearch(search) else { mentions = nil; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let hubs = Dictionary(grouping: rows) { ObjectIdentifier($0.chats) }
        var found: [Mention] = []
        await withTaskGroup(of: [Mention].self) { group in
            for hubRows in hubs.values {
                guard let chats = hubRows.first?.chats else { continue }
                let byConversation = Dictionary(hubRows.map { ($0.thread.conversationID, $0) }, uniquingKeysWith: { first, _ in first })
                group.addTask {
                    // A Hub out of reach finds nothing; the others still answer.
                    let matches = (try? await chats.searchMessages(search)) ?? []
                    return matches.compactMap { match in byConversation[match.conversationID].map { Mention(row: $0, match: match) } }
                }
            }
            for await mentions in group { found += mentions }
        }
        guard !Task.isCancelled else { return }
        mentions = (search.term, found.sorted { $0.match.createdAt > $1.match.createdAt })
    }

    /// What the keyboard's commands do here.
    private func commands(_ rows: [Row]) -> HomeCommands {
        let order = listing(rows).order
        let canCreate = !chats.isEmpty
        return HomeCommands(
            newBot: canCreate ? { creation.editor = .init(.bot) } : nil,
            newGroup: canCreate ? { creation.editor = .init(.group) } : nil,
            search: rows.isEmpty ? nil : {
                // In one column the list is under the open conversation.
                if layout != .split { navigation.path = [] }
                searchFocused = true
            },
            next: order.isEmpty ? nil : { navigation.step(1, through: order, in: layout) },
            previous: order.isEmpty ? nil : { navigation.step(-1, through: order, in: layout) },
            close: navigation.current == nil ? nil : { navigation.close() },
            settings: { showingSettings = true },
            spaces: chats.isEmpty ? [] : spaceCommands,
            newSpace: chats.isEmpty ? nil : { name(SpaceNaming(adding: nil)) },
            editSpaces: !spaceList.spaces.isEmpty || chats.count > 1 ? { editingSpaces = true } : nil)
    }

    private func list(_ rows: [Row]) -> some View {
        let banners = rows.isEmpty ? [] : chats.filter { $0.outage.showsBanner }
        let listing = listing(rows)
        let (searching, pinned, unread, rest) = (listing.searching, listing.pinned, listing.unread, listing.rest)
        let mentions = shownMentions(listing, rows: rows)
        let shownThreads = rows.map { (chats: $0.chats, thread: $0.thread) }
        let tasks = TaskEntry.listed(in: shownThreads, filter: taskFilter)
        let showsAllSpaces = spaces.shown == .all
        let (approvals, elsewhere) = ApprovalEntry.shown(ApprovalEntry.listed(in: chats), in: showsAllSpaces ? nil : shownThreads)
        let grants = ApprovalGrantEntry.running(in: chats, threads: showsAllSpaces ? nil : shownThreads)
        // In every space, as the noodlet waits for the person and its bot is in none of them.
        let questions = HostedQuestionEntry.listed(in: chats)
        let showsApprovals = !approvals.isEmpty || elsewhere > 0 || !grants.isEmpty || !questions.isEmpty
        let libraryShelves = showsLibrary ? LibraryItem.shelves(libraryItems) : []
        let waiting = showsLibrary ? libraryHubs.filter(\.loadingLibrary) : []
        return Group {
            if ConversationListStyle(rawValue: listStyle) == .icons {
                // As on the Mac: each section a grid of pictures, with what each bot is doing under its name. Not a
                // list: in a list a section's grid is one row, which lifts as a whole and gives every picture the
                // first one's menu and preview.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if showsApprovals {
                            ApprovalsHeader(listed: approvals, isDeciding: decidingSeveral, decide: decideSeveral)
                                .font(.headline)
                                .padding(.horizontal, 8)
                                .padding(.top, 8)
                            VStack(alignment: .leading, spacing: 10) {
                                approvalRows(approvals, questions: questions, elsewhere: elsewhere, grants: grants)
                            }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                        }
                        if !tasks.isEmpty {
                            Text("Tasks")
                                .font(.headline)
                                .padding(.horizontal, 8)
                                .padding(.top, 8)
                            VStack(spacing: 10) { taskRows(tasks) }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                        }
                        if layout.pinsInList { pinnedIcons(unread.isEmpty && rest.isEmpty ? nil : "Pinned", pinned) }
                        if unread.isEmpty {
                            iconSection(nil, rest)
                        } else {
                            iconSection("Unread", unread)
                            iconSection("Others", rest)
                        }
                        if !listing.suspended.isEmpty {
                            let isOpen = showsSuspended(holding: listing.suspended)
                            iconHeading { suspendedHeading(listing.suspended) }
                            if isOpen.wrappedValue {
                                ConversationIconGrid { ForEach(listing.suspended) { icon($0, underSuspended: true) } }.padding(.vertical, 4)
                            }
                        }
                        if !libraryShelves.isEmpty || !waiting.isEmpty {
                            iconTitle("Library")
                            LibraryProgress(hubs: waiting)
                            ConversationIconGrid {
                                ForEach(libraryShelves, id: \.section) { shelf in
                                    Button { openLibrary(at: shelf.section) } label: { LibrarySectionTile(section: shelf.section, count: shelf.items.count) }
                                        .buttonStyle(.plain)
                                        .hoverEffect(.lift)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
            } else {
                List {
                    if showsApprovals {
                        Section {
                            approvalRows(approvals, questions: questions, elsewhere: elsewhere, grants: grants)
                        } header: {
                            ApprovalsHeader(listed: approvals, isDeciding: decidingSeveral, decide: decideSeveral)
                        }
                    }
                    if !tasks.isEmpty { Section("Tasks") { taskRows(tasks) } }
                    if !pinned.isEmpty, layout.pinsInList {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
                            ForEach(pinned) { pin in
                                // A menu held on each circle: context menus in one list row all lift the row
                                // and show the first circle's menu, whichever was pressed.
                                Menu { menu(for: pin) } label: {
                                    switch pin {
                                    case .conversation(_, let row):
                                        PinnedAgent(chats: row.chats, thread: row.thread, unread: row.chats.isUnread(row.thread))
                                    case .item(let item): PinnedItem(item: item)
                                    }
                                } primaryAction: { open(pin) }
                                .buttonStyle(.plain)
                                .menuIndicator(.hidden)
                                .hoverEffect(.lift)
                            }
                        }
                        .padding(.vertical, 8)
                        // Room above the first row for its bubbles.
                        .padding(.top, listing.pinned.prefix(3).contains { if case .conversation(_, let row) = $0 { row.chats.note(for: row.thread) != nil } else { false } } ? 8 : 0)
                        .listRowSeparator(.hidden)
                    }
                    if unread.isEmpty {
                        agentRows(rest)
                    } else {
                        Section("Unread") { agentRows(unread) }
                        if !rest.isEmpty { Section("Others") { agentRows(rest) } }
                    }
                    if !listing.suspended.isEmpty {
                        Section {
                            if showsSuspended(holding: listing.suspended).wrappedValue { agentRows(listing.suspended, underSuspended: true) }
                        } header: {
                            suspendedHeading(listing.suspended)
                        }
                    }
                    if !libraryShelves.isEmpty || !waiting.isEmpty {
                        Section("Library") {
                            LibraryProgress(hubs: waiting)
                            ForEach(libraryShelves, id: \.section) { shelf in
                                Button { openLibrary(at: shelf.section) } label: { LibrarySectionRow(section: shelf.section, items: shelf.items) }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.highlight)
                                    .listRowInsets(.leading, AgentRow.dotGap * 2 + AgentRow.dotSize)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        // Emptied while searching, the list would shrink, and the results over it with it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Over the list rather than in its place, so the search field keeps the list it belongs to.
        .overlay {
            if let search = listing.search {
                // One list, whichever style is chosen, as on the Mac.
                List {
                    if !listing.bots.isEmpty { Section("Bots") { agentRows(listing.bots) } }
                    if !listing.groups.isEmpty { Section("Groups") { agentRows(listing.groups) } }
                    ForEach(listing.library, id: \.title) { kind in
                        Section(kind.title) {
                            ForEach(kind.items) { item in
                                Button { openingItem = item } label: { LibraryRow(item: item) }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.highlight)
                                    .contextMenu { menu(for: item) }
                            }
                        }
                    }
                    if let mentions, !mentions.shown.isEmpty {
                        Section("Messages") {
                            ForEach(mentions.shown) { mention in
                                rowLink(mention.row, MentionRow(chats: mention.row.chats, thread: mention.row.thread,
                                                                match: mention.match, snippet: search.highlighted(mention.match.snippet)))
                                .contextMenu { menu(for: mention.row) } preview: { ConversationPeek(chats: mention.row.chats, thread: mention.row.thread) }
                            }
                            if mentions.hidden > 0 {
                                Button("Show All \(mentions.shown.count + mentions.hidden)") { showsAllMentions = true }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemBackground))
            }
        }
        .readingVerticalBar($verticalBar)
        // The saved chats still show while a Hub cannot be reached, so this says so above them.
        .wordmarkRefreshable {
            try? await LibrarySync.together(chats.map { hub in
                { if hub.isConnected { try await hub.reload() } else { hub.reconnect() } }
            })
        } banners: {
            ConnectionBanners(visible: banners) { showingProfile = true }
            ForEach(chats.filter { $0.hasExpiredSaves }, id: \.pairing.directory) { hub in
                Button { hub.dismissExpiredSaves() } label: {
                    Label("Some noodlet changes for \(hub.pairing.hubName) couldn’t sync for 30 days and were discarded. Dismiss",
                          systemImage: "exclamationmark.triangle")
                }
            }
        }
        // Animate both siblings together so that adding a row never snaps the list to its new position.
        .animation(reduceBannerMotion ? nil : .easeInOut(duration: 0.22), value: banners.map(\.pairing.directory))
        .searchField(text: $search, focus: $searchFocused)
        .task(id: search) { await findMentions(rows) }
        .overlay {
            if searching && listing.bots.isEmpty && listing.groups.isEmpty && listing.library.isEmpty && mentions?.shown.isEmpty == true && !rows.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if rows.isEmpty {
                if chats.isEmpty || chats.contains(where: { !$0.isLoaded && $0.error == nil }) {
                    ProgressView()
                } else if let error = chats.lazy.compactMap(\.error).first {
                    ContentUnavailableView {
                        Label("Not Connected", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { for hub in chats { hub.tryAgain() } }
                    }
                } else {
                    ContentUnavailableView("No Bots", systemImage: "bubble.left.and.bubble.right")
                        // Calls held in other spaces may be listed under it.
                        .allowsHitTesting(false)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !chats.isEmpty {
                ToolbarItem(placement: .principal) { spaceMenu }
            }
            // A plain button, as in Messages, not the round glass default.
            ToolbarItem(placement: .topBarTrailing) {
                if MoreChoice.inMenu(layout) {
                    Menu {
                        ForEach(MoreChoice.sections, id: \.self) { section in
                            Section {
                                ForEach(section, id: \.self) { choice in
                                    Button(choice.title, systemImage: choice.systemImage) {
                                        chosen = choice
                                        openChosen()
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .foregroundStyle(.tint)
                    .accessibilityLabel("More")
                } else {
                    Button { showingMore = true } label: { Image(systemName: "ellipsis") }
                        .foregroundStyle(.tint)
                        .accessibilityLabel("More")
                }
            }
            .sharedBackgroundVisibility(.hidden)
            // Beside the vertical bar, the pinned bots are in it, under the time, as a column of pictures.
            // What does not fit goes in the bar's own overflow menu, by name.
            if #available(iOS 27.1, *) {
                if !layout.pinsInList, !pinned.isEmpty {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        ForEach(pinned) { pin in
                            Menu { menu(for: pin) } label: {
                                Label {
                                    Text(title(of: pin))
                                } icon: {
                                    switch pin {
                                    case .conversation(_, let row):
                                        BarPin(chats: row.chats, thread: row.thread, unread: row.chats.isUnread(row.thread))
                                    case .item(let item): LibraryIcon(item: item, size: BarPin.size)
                                    }
                                }
                            } primaryAction: { open(pin) }
                            .menuIndicator(.hidden)
                        }
                    }
                    .axisBehavior(.verticalPreferred)
                }
            }
        }
    }

    /// The sheets and covers the list opens. They are on the screen as a whole, not on the list, which is built
    /// again when an iPad window is resized between one column and two, so one that is open stays open, with
    /// what was typed in it.
    private func presentations(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showingMore, onDismiss: openChosen) {
                MoreSheet { choice in
                    chosen = choice
                    showingMore = false
                }
            }
            .sheet(isPresented: $showingProfile) { HubsView(chats: chats).formSheetSizing() }
            .sheet(isPresented: $showingSettings) { SettingsView(chats: chats).formSheetSizing() }
            .sheet(item: $feedbackTask) { entry in
                TaskFeedbackSheet(entry: entry) {
                    entry.landOnItsMessage()
                    navigation.open(ChatLink(hub: CurrentHub.name(of: entry.chats.pairing), thread: entry.thread.id), in: layout)
                }
            }
            .sheet(item: $decidingApproval) { choice in
                ApprovalSheet(choice: choice) {
                    guard let thread = choice.entry.thread else { return }
                    navigation.open(ChatLink(hub: CurrentHub.name(of: choice.entry.chats.pairing), thread: thread.id), in: layout)
                }
            }
            .approvalProblem($approvalProblem)
            .onChange(of: openingItem?.id) {
                guard let item = openingItem else { return }
                openingItem = nil
                player.open(item.chats, item.live) { LibraryItemScreen(item: item, beside: libraryItems) }
            }
            .onChange(of: player.active?.id) { if player.active != nil { showingProfile = false } }
            .onChange(of: player.pending?.id) { if player.pending != nil { showingProfile = false } }
            .sheet(item: $sharingItem) { item in item.sharingSheet(hubs: chats) { sharingItem = nil } }
            .sheet(isPresented: $showingLibrary, onDismiss: { librarySection = nil; librarySearch = "" }) {
                LibraryScreen(title: spaces.shown == .all ? "Library" : "\(spaceTitle) Library", items: libraryItems,
                              hubs: libraryHubs, actions: libraryActions, section: librarySection, search: librarySearch)
            }
            .sheet(isPresented: $arrangingPins) {
                PinArranger(pins: pinned(rows).map { pin in
                    switch pin {
                    case .conversation(let id, let row):
                        PinArranger.Pin(id: id, title: row.thread.name, icon: AnyView(ThreadAvatar(chats: row.chats, thread: row.thread, size: 32)))
                    case .item(let item): PinArranger.Pin(id: item.id, title: item.listing.title, icon: AnyView(LibraryIcon(item: item, size: 32)))
                    }
                }, arrange: arrangePins).formSheetSizing()
            }
            // On the Hub whose space is shown, so the new bot or group shows there; its Hub picker still offers the others.
            .sheet(item: $creation.editor, onDismiss: openCreatedChat) { editor in
                if let hub = spaceChats ?? chats.first {
                    switch editor.kind {
                    case .bot:
                        AgentEditor(chats: hub, agent: nil, hubs: chats) { created($0, $1, in: editor) }
                            .formSheetSizing()
                    case .group:
                        GroupEditor(chats: hub, group: nil, hubs: chats) { created($0, $1, in: editor) }
                            .formSheetSizing()
                    }
                }
            }
            .alert("New Space", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: $spaceName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { saveSpace() }
                    .disabled(spaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .sheet(isPresented: $editingSpaces) {
                SpaceEditor(list: spaceList,
                            hubs: spaceHubs.map { SpaceEditor.Hub(key: CurrentHub.space(of: $0.pairing), name: $0.pairing.hubName) },
                            moveHubs: moveHubs, change: { changeSpaces($0) })
                    .formSheetSizing()
            }
            .sheet(item: $editing) { row in ThreadEditor(chats: row.chats, thread: row.thread, restoredDraft: row.restoredDraft).formSheetSizing() }
            .sheet(item: $showingActivity) { row in
                if let bot = row.thread.bot { BotActivityScreen(chats: row.chats, bot: bot).formSheetSizing() }
            }
    }

    /// The keyboard and the title menu offer the same choices in the same order.
    private var spaceCommands: [SpaceCommand] {
        Self.commands(for: spaces) { space = $0 }
    }

    static func commands(for spaces: Spaces, show: @escaping (String) -> Void) -> [SpaceCommand] {
        spaces.choices.map { choice, title in
            let key = spaces.stored(choice) ?? ""
            return SpaceCommand(id: key, title: title, isShown: spaces.shown == choice) { show(key) }
        }
    }

    private var spaceTitle: String { spaceCommands.first(where: \.isShown)?.title ?? "All" }

    private var spaceMenu: some View {
        let commands = spaceCommands
        let title = spaceTitle
        let ticked = Binding(get: {
            let current = spaces
            return current.stored(current.shown) ?? ""
        }, set: { space = $0 })
        let builtIn = 1 + chats.count
        return Menu {
            Picker("Space", selection: ticked) {
                ForEach(commands.prefix(builtIn)) { Text($0.title).tag($0.id) }
            }
            if commands.count > builtIn {
                Picker("Space", selection: ticked) {
                    ForEach(commands.dropFirst(builtIn)) { Text($0.title).tag($0.id) }
                }
            }
            Divider()
            Button { name(SpaceNaming(adding: nil)) } label: { Label("New Space…", systemImage: "plus") }
            if !spaceList.spaces.isEmpty || chats.count > 1 {
                Button { editingSpaces = true } label: { Label("Edit Spaces…", systemImage: "pencil") }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title).font(.headline)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
        .accessibilityLabel("Space")
        .accessibilityValue(title)
    }

    private func name(_ naming: SpaceNaming) {
        spaceName = ""
        self.naming = naming
    }

    /// A new space is shown at once, holding the bot or group it was made from.
    private func saveSpace() {
        guard let naming, let made = changeSpaces({ try spaceList.add(named: spaceName) }) else { return }
        if let row = naming.adding { changeSpaces { try spaceList.setMember(true, row.chats.spaceMember(of: row.thread), of: made.id) } }
        space = made.id.uuidString
    }

    private func created(_ hub: HubChats, _ conversation: some HubConversation, in editor: ChatCreation.Editor) {
        guard creation.completed(editor, hub: CurrentHub.name(of: hub.pairing), conversation: conversation) else { return }
        if let customSpace {
            changeSpaces { try spaceList.setMember(true, hub.spaceMember(of: conversation), of: customSpace.id) }
        }
    }

    /// Let the form give up its keyboard before pushing the chat or replacing the selected detail.
    private func openCreatedChat() {
        guard let link = creation.dismissed(),
              let hub = chats.first(where: { CurrentHub.name(of: $0.pairing) == link.hub }),
              hub.thread(link.thread) != nil else { return }
        if spaceChats != nil { space = CurrentHub.space(of: hub.pairing) }
        searchFocused = false
        search = ""
        navigation.open(link, in: layout)
        composeIn = link
    }

    private func moveHubs(fromOffsets source: IndexSet, toOffset destination: Int) {
        var order = HubSpaceOrder(stored: hubOrder)
        order.move(spaceHubs.map { CurrentHub.space(of: $0.pairing) }, fromOffsets: source, toOffset: destination)
        hubOrder = order.stored
    }

    @discardableResult
    private func changeSpaces<T>(_ change: () throws -> T) -> T? {
        do { return try change() } catch {
            chats.first?.error = error.localizedDescription
            return nil
        }
    }

    /// A row pushes its conversation over the list in one column; in two it selects it, shown beside the list
    /// and marked in it, as on the Mac.
    @ViewBuilder
    private func rowLink(_ row: Row, _ label: some View & Equatable) -> some View {
        if layout == .split {
            let selected = navigation.current == row.id
            Button { navigation.open(row.id, in: layout) } label: { label.equatable().contentShape(.rect) }
                .buttonStyle(.plain)
                // The pointer marks the row it is over, as in the Mac's list.
                .hoverEffect(.highlight)
                .listRowBackground(selected ? Color.accentColor.opacity(0.15) : nil)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            NavigationLink(value: row.id) { label.equatable() }
        }
    }

    /// A section of the icon view: its title, set like a list's, over its pictures. A tap opens a conversation;
    /// holding one shows its latest messages over its menu.
    @ViewBuilder
    private func iconSection(_ title: String?, _ rows: [Row]) -> some View {
        if !rows.isEmpty {
            iconTitle(title)
            ConversationIconGrid { ForEach(rows) { icon($0) } }
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func pinnedIcons(_ title: String?, _ pins: [HomePin<Row>]) -> some View {
        if !pins.isEmpty {
            iconTitle(title)
            ConversationIconGrid {
                ForEach(pins) { pin in
                    switch pin {
                    case .conversation(_, let row): icon(row)
                    case .item(let item):
                        Button { openingItem = item } label: { LibraryTile(item: item) }
                            .buttonStyle(.plain)
                            .hoverEffect(.lift)
                            .contextMenu { menu(for: item) }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func iconHeading(@ViewBuilder _ heading: () -> some View) -> some View {
        heading()
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 8)
            .padding(.top, 12)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func iconTitle(_ title: String?) -> some View {
        if let title { iconHeading { Text(title) } }
    }

    private func icon(_ row: Row, underSuspended: Bool = false) -> some View {
        Button { navigation.open(row.id, in: layout) } label: {
            AgentIcon(chats: row.chats, thread: row.thread,
                      line: row.chats.line(for: row.thread, showing: ConversationRowDetail(rawValue: rowDetail) ?? .standard),
                      unread: row.chats.isUnread(row.thread), muted: row.chats.isMuted(row.thread),
                      selected: layout == .split && navigation.current == row.id, underSuspended: underSuspended)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .contextMenu { menu(for: row) } preview: { ConversationPeek(chats: row.chats, thread: row.thread) }
    }

    private func openLibrary(at section: LibrarySection) {
        librarySection = section
        showingLibrary = true
    }

    /// The shown space's held calls, never cut short, then how many wait in others, which shows All, and the tools approved
    /// for a while, each to stop. Tapping a call shows it in full to decide.
    @ViewBuilder
    private func approvalRows(_ approvals: [ApprovalEntry], questions: [HostedQuestionEntry], elsewhere: Int,
                              grants: [ApprovalGrantEntry]) -> some View {
        ForEach(questions) { HostedQuestionRow(entry: $0) }
        ForEach(approvals) { entry in
            Button { decidingApproval = ApprovalChoice(entry: entry, listed: approvals) } label: { ApprovalListRow(entry: entry) }
                .buttonStyle(.plain)
        }
        if elsewhere > 0 {
            Button(LinkApproval.elsewhere(elsewhere)) { space = "" }
        }
        ForEach(grants) { entry in
            ApprovalGrantRow(entry: entry) { approvalProblem = $0 }
        }
    }

    /// Several of the listed calls, from the section's menu.
    private func decideSeveral(_ entries: [ApprovalEntry], _ approve: Bool) {
        guard !decidingSeveral else { return }
        decidingSeveral = true
        Task {
            approvalProblem = await ApprovalEntry.decideAll(entries, approve: approve)
            decidingSeveral = false
        }
    }

    /// A few tasks, then a button for the rest. Tapping one writes to its bot about it.
    @ViewBuilder
    private func taskRows(_ tasks: [TaskEntry]) -> some View {
        let collapsed = 5
        ForEach(showsAllTasks ? tasks : Array(tasks.prefix(collapsed))) { entry in
            Button { feedbackTask = entry } label: { TaskListRow(entry: entry) }
                .buttonStyle(.plain)
        }
        if tasks.count > collapsed {
            Button(showsAllTasks ? "Show Fewer" : "Show All \(tasks.count)") { showsAllTasks.toggle() }
        }
    }

    /// Open while it holds the conversation shown beside the list.
    private func showsSuspended(holding rows: [Row]) -> Binding<Bool> {
        let holdsSelection = layout == .split && rows.contains { $0.id == navigation.selection }
        return Binding(get: { showsSuspended || holdsSelection }, set: { showsSuspended = $0 })
    }

    private func suspendedHeading(_ rows: [Row]) -> some View {
        FoldingHeading("Suspended (\(rows.count))", isOpen: showsSuspended(holding: rows))
    }

    private func agentRows(_ rows: [Row], underSuspended: Bool = false) -> some View {
        ForEach(rows) { row in
            rowLink(row,
                    AgentRow(chats: row.chats, thread: row.thread, latest: row.chats.latestMessage(of: row.thread),
                             line: row.chats.line(for: row.thread, showing: ConversationRowDetail(rawValue: rowDetail) ?? .standard),
                             unread: row.chats.isUnread(row.thread),
                             muted: row.chats.isMuted(row.thread),
                             hub: chats.count > 1 && spaceChats == nil ? row.chats.pairing.hubName : nil,
                             underSuspended: underSuspended))
            // As in Messages: dividers between rows, none above the first.
            .listRowSeparator(row.id == rows.first?.id ? .hidden : .visible, edges: .top)
            // Room for the unread dot, as far from the edge as from the picture.
            .listRowInsets(.leading, AgentRow.dotGap * 2 + AgentRow.dotSize)
            .swipeActions(edge: .leading) {
                Button { togglePin(row) } label: { Label("Pin", systemImage: "pin.fill") }
                    .tint(.orange)
            }
            .contextMenu { menu(for: row) } preview: { ConversationPeek(chats: row.chats, thread: row.thread) }
        }
    }

    /// Whether the space shown has it pinned.
    private var isPinned: (Row) -> Bool {
        let pins = Set(HubChats.pins(in: spaces, of: chats))
        return { pins.contains($0.chats.spaceMember(of: $0.thread)) }
    }

    private func togglePin(_ row: Row) { setPinned(!isPinned(row), row.chats.spaceMember(of: row.thread)) }

    /// Pins in the shown space, last.
    private func setPinned(_ pinned: Bool, _ pin: CustomSpace.Member) {
        changePins { try spaceList.setPinned(pinned, pin, in: $0) } onHub: { try await $0.setPinned(pinned, pin.id) }
    }

    private func arrangePins(_ shown: [CustomSpace.Member]) {
        changePins { try spaceList.arrangePins(shown, in: $0) } onHub: { try await $0.arrangePins(shown.map(\.id)) }
    }

    /// A Hub's space keeps its pins on that Hub; All and the person's own spaces keep theirs in iCloud.
    private func changePins(_ inSpace: (UUID) throws -> Void, onHub: @escaping (HubChats) async throws -> Void) {
        guard let hub = spaceChats else { return changeSpaces { try inSpace(customSpace?.id ?? CustomSpace.allID) } ?? () }
        Task {
            do { try await onHub(hub) } catch { hub.error = error.localizedDescription }
        }
    }

    private var libraryActions: LibraryActions {
        let pins = Set(HubChats.pins(in: spaces, of: chats))
        return LibraryActions(askForControllerSupport: { item, conversation in
            guard let link = item.prepareControllerSupportRequest(for: conversation, in: libraryItems) else { return }
            showingLibrary = false
            navigation.open(link, in: layout)
        }, destinations: chats, share: { sharingItem = $0 }, isPinned: pins.contains, setPinned: setPinned)
    }

    private func open(_ pin: HomePin<Row>) {
        switch pin {
        case .conversation(_, let row): navigation.open(row.id, in: layout)
        case .item(let item): openingItem = item
        }
    }

    private func title(of pin: HomePin<Row>) -> String {
        switch pin {
        case .conversation(_, let row): row.thread.name
        case .item(let item): item.listing.title
        }
    }

    @ViewBuilder
    private func menu(for pin: HomePin<Row>) -> some View {
        switch pin {
        case .conversation(_, let row): menu(for: row)
        case .item(let item): menu(for: item)
        }
    }

    @ViewBuilder
    private func menu(for item: LibraryItem) -> some View {
        LibraryMenu(item: item, actions: libraryActions) { openingItem = item }
        if libraryActions.isPinned(item.id) { arrangePinsButton }
    }

    private var arrangePinsButton: some View {
        Button { arrangingPins = true } label: { Label("Arrange Pins…", systemImage: "arrow.up.arrow.down") }
    }

    /// A conversation's touch-and-hold menu, the same for its row and its pinned circle.
    @ViewBuilder
    private func menu(for row: Row) -> some View {
        if row.chats.canPoke(row.thread) {
            Button { row.chats.poke(row.thread) } label: { Label(Poke.title, systemImage: Poke.symbol) }
        }
        if isPinned(row) {
            Button { togglePin(row) } label: { Label("Unpin", systemImage: "pin.slash.fill") }
            arrangePinsButton
        } else {
            Button { togglePin(row) } label: { Label("Pin", systemImage: "pin.fill") }
        }
        if row.thread.group != nil, row.chats.notifiesMentions {
            Picker(selection: Binding(get: { row.chats.chosenNotifications(of: row.thread) ?? .default },
                                      set: { level in setNotifications(level, row) })) {
                Text(row.chats.groupNotifications == .mentions ? "Default (Mentions Only)" : "Default (All Messages)")
                    .tag(LinkNotifications.default)
                Text("All Messages").tag(LinkNotifications.all)
                Text("Mentions Only").tag(LinkNotifications.mentions)
                Text("Muted").tag(LinkNotifications.muted)
            } label: {
                Label("Notifications", systemImage: row.chats.isMuted(row.thread) ? "bell.slash.fill" : "bell.fill")
            }
            .pickerStyle(.menu)
        } else if row.thread.group != nil, row.chats.mutesGroups {
            if row.chats.isMuted(row.thread) {
                Button { toggleMute(row) } label: { Label("Unmute", systemImage: "bell.fill") }
            } else {
                Button { toggleMute(row) } label: { Label("Mute", systemImage: "bell.slash.fill") }
            }
        }
        Menu {
            let member = row.chats.spaceMember(of: row.thread)
            ForEach(spaceList.spaces) { space in
                Toggle(space.name, isOn: Binding(get: { space.members.contains(member) },
                                                 set: { on in changeSpaces { try spaceList.setMember(on, member, of: space.id) } }))
            }
            if !spaceList.spaces.isEmpty { Divider() }
            Button { name(SpaceNaming(adding: row)) } label: { Label("New Space…", systemImage: "plus") }
        } label: {
            Label("Spaces", systemImage: "square.stack")
        }
        // A bot someone shared is only talked with.
        if row.thread.bot?.owner == nil {
            Button { editing = row } label: { Label(row.thread.group == nil ? "Edit Bot…" : "Edit Group…", systemImage: "pencil") }
            if let bot = row.thread.bot, row.chats.canStop(bot) {
                Button { stop(bot, row) } label: { Label("Stop", systemImage: "stop.circle") }
            }
            if let bot = row.thread.bot, row.chats.showsActivity(of: bot) {
                Button { showingActivity = row } label: { Label("Show Activity", systemImage: "list.bullet.rectangle") }
            }
            if let bot = row.thread.bot, row.chats.suspendsBots {
                if row.chats.isSuspended(bot) {
                    Button { suspend(bot, until: nil, row) } label: { Label("Unsuspend Bot", systemImage: "play.circle") }
                } else {
                    Menu {
                        ForEach(LinkSuspensionChoice.allCases, id: \.self) { choice in
                            Button(choice.title) { suspend(bot, until: choice.until(), row) }
                        }
                    } label: {
                        Label("Suspend Bot", systemImage: "pause.circle")
                    }
                }
            }
            Button { archive(row) } label: { Label(row.thread.group == nil ? "Archive Bot" : "Archive Group", systemImage: "archivebox") }
        } else {
            Button { editing = row } label: { Label("Change Background…", systemImage: "photo") }
        }
    }

    private func toggleMute(_ row: Row) {
        Task {
            do { try await row.chats.toggleMute(row.thread) }
            catch { row.chats.error = error.localizedDescription }
        }
    }

    private func setNotifications(_ level: LinkNotifications, _ row: Row) {
        Task {
            do { try await row.chats.setNotifications(level, of: row.thread) }
            catch { row.chats.error = error.localizedDescription }
        }
    }

    private func stop(_ bot: LinkBot, _ row: Row) {
        Task {
            do { try await row.chats.stop(bot) }
            catch { row.chats.error = error.localizedDescription }
        }
    }

    private func suspend(_ bot: LinkBot, until: Date?, _ row: Row) {
        Task {
            do { try await row.chats.setSuspended(until: until, bot) }
            catch { row.chats.error = error.localizedDescription }
        }
    }

    private func archive(_ row: Row) {
        Task {
            do { try await row.chats.setArchived(true, row.thread) }
            catch { row.chats.error = error.localizedDescription }
        }
    }

    private func openResult(_ route: NotificationRoute) {
        searchFocused = false
        search = ""
        showingSettings = false
        showingProfile = false
        showingLibrary = false
        opening = route
    }

    /// Opens a tapped notification's or widget's conversation once its Hub's bots have loaded, whichever space is shown.
    /// A widget's call button calls the bot as well, as the chat's Call button does.
    private func open() {
        guard let route = opening,
              let hub = chats.first(where: { PushTopic.topic(for: $0.pairing) == route.topic }) else { return }
        if let id = route.noodlet {
            if let item = HubChats.library(of: [hub]).first(where: { $0.listing.kind == .noodlet && $0.listing.id == id }) {
                opening = nil
                openingItem = item
            } else if let notice = hub.libraryState.discardMissingNoodlet(&opening) {
                widgetNotice = notice
            }
            return
        }
        if hub.hostedMembers.contains(where: { $0.id == route.conversation }) {
            // A question of a bot on the person's Mac, answered in the list's Approvals.
            opening = nil
            navigation.close()
            return
        }
        guard let original = hub.listedThreads.first(where: { $0.conversationID == route.conversation }) else { return }
        // Resolve the request against the current bot, so a stale link only opens its chat.
        let request = original.bot?.waitingForYou.flatMap { $0.id == route.widgetRequest ? $0 : nil }
        let thread = hub.listedThreads.first { $0.conversationID == request?.conversationID } ?? original
        if let message = request?.messageID {
            hub.land(on: message, in: thread)
        } else if let request, request.kind == .share, let message = hub.messages(of: thread).last(where: { $0.share == request.id }) {
            hub.land(on: message.id, in: thread)
        } else if let request, request.kind == .permission {
            hub.land(on: request.id, in: thread)
        }
        navigation.open(ChatLink(hub: CurrentHub.name(of: hub.pairing), thread: thread.id), in: layout)
        opening = nil
        if let approval = route.approval ?? (request?.kind == .approval ? request?.id : nil) {
            decidingApproval = ApprovalEntry.listed(in: [hub]).first { $0.id == approval }.map { ApprovalChoice(entry: $0, listed: [$0]) }
        }
        if Self.startsCall(route, to: thread, calling: hub.calls.call?.threadID,
                           canCallNow: thread.bot.map { hub.canCallNow(hub.agent($0.id) ?? $0) } ?? false) {
            hub.calls.start(threadID: thread.id, conversationID: thread.conversationID, name: thread.name)
        }
    }

    /// Whether opening a conversation calls its bot: only for a call button, while the bot takes calls, is running
    /// now and is not on one already. Otherwise its chat just opens.
    static func startsCall(_ route: NotificationRoute, to thread: HubThread, calling: UUID?, canCallNow: Bool) -> Bool {
        route.call && thread.bot?.canCall == true && canCallNow && calling != thread.id
    }

    private struct ListChange: Equatable {
        let hub: ObjectIdentifier
        let revision: Int
        let loaded: Bool
    }

    private func openChosen() {
        switch chosen {
        case .createBot: creation.editor = .init(.bot)
        case .createGroup: creation.editor = .init(.group)
        case .profiles: showingProfile = true
        case .settings: showingSettings = true
        case .library: showingLibrary = true
        case .console:
            player.open(nil, nil) { ConsoleView(hubs: chats) { showingLibrary = true } }
        case nil: break
        }
        chosen = nil
    }
}

private struct ConnectionBanners: View {
    let visible: [HubChats]
    let openHubs: () -> Void

    var body: some View {
        let ids = visible.map(\.pairing.directory)
        VStack(spacing: 0) {
            if HubOutage.summarize(visible.count) {
                HubSummary(count: visible.count, openHubs: openHubs)
                    .dismissibleBanner { for hub in visible { hub.dismissBanner() } }
            } else {
                ForEach(visible, id: \.pairing.directory) { hub in
                    ConnectionBanner(hubName: hub.pairing.hubName, isConnecting: hub.isConnecting, retry: hub.tryAgain)
                        .dismissibleBanner(hub.dismissBanner)
                }
            }
        }
        .onChange(of: ids) { previous, _ in
            let lost = visible.filter { !previous.contains($0.pairing.directory) }
            guard UIAccessibility.isVoiceOverRunning, !lost.isEmpty else { return }
            let names = lost.map(\.pairing.hubName).formatted(.list(type: .and))
            let notice = HubOutage.summarize(visible.count) ? HubSummary.title(visible.count) : "Can’t reach \(names)"
            UIAccessibility.post(notification: .announcement, argument: notice)
        }
    }
}

private extension View {
    func dismissibleBanner(_ dismiss: @escaping () -> Void) -> some View {
        contentShape(.rect)
            .highPriorityGesture(DragGesture(minimumDistance: 16).onEnded { value in
                let delta = value.translation
                if abs(delta.width) > max(48, abs(delta.height)) { dismiss() }
            })
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Dismiss") { dismiss() }
    }
}

struct HubSummary: View {
    let count: Int
    let openHubs: () -> Void

    static func title(_ count: Int) -> String { "\(count) Hubs can’t be reached" }

    var body: some View {
        Button(action: openHubs) {
            HStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange).accessibilityHidden(true)
                Text(Self.title(count)).font(.subheadline)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(.bar)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Show Hubs")
    }
}

struct OfflineChatNotice: View {
    let hubName: String
    var body: some View {
        Label {
            Text("\(hubName) is offline. Messages wait here until it reconnects.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// A Hub whose live connection is down, above the chats saved from it, with a way to try again at once.
struct ConnectionBanner: View {
    let hubName: String
    let isConnecting: Bool
    let retry: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let message = "Can’t reach \(hubName)"
        let wraps = typeSize.isAccessibilitySize
        let layout = wraps ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange).accessibilityHidden(true)
                Text(message)
                    .font(.subheadline)
                    .lineLimit(wraps ? nil : 1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(message))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Try Again", action: retry)
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .opacity(isConnecting ? 0 : 1)
                .disabled(isConnecting)
                .allowsHitTesting(!isConnecting)
                .accessibilityHidden(isConnecting)
                .overlay(alignment: wraps ? .leading : .trailing) {
                    if isConnecting { ProgressView().accessibilityLabel("Retrying") }
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

private struct FollowKey: Equatable {
    let hubs: [String]
    let away: Bool
}

/// A conversation in the list: the Hub, by the name of its folder, and the bot or group.
struct ChatLink: Hashable {
    let hub: String
    let thread: UUID

    /// Opens a conversation from another, as a bot's profile in a group does: on top, or back to it when it is already open beneath.
    static func path(_ path: [ChatLink], opening link: ChatLink) -> [ChatLink] {
        guard let index = path.firstIndex(of: link) else { return path + [link] }
        return Array(path[...index])
    }
}

/// Only the editor still presented can request navigation. A slow response can arrive
/// after cancellation, even after another editor for the same kind of conversation opened.
struct ChatCreation {
    struct Editor: Identifiable {
        enum Kind { case bot, group }
        let id = UUID()
        let kind: Kind
        init(_ kind: Kind) { self.kind = kind }
    }

    var editor: Editor?
    private var destination: ChatLink?

    mutating func completed(_ source: Editor, hub: String, conversation: some HubConversation) -> Bool {
        guard source.id == editor?.id else { return false }
        destination = ChatLink(hub: hub, thread: conversation.id)
        return true
    }

    mutating func dismissed() -> ChatLink? {
        defer { destination = nil }
        return destination
    }
}

/// Opens another of a Hub's conversations by its thread, from one on screen.
@MainActor final class ThreadOpener {
    var open: (HubChats, UUID) -> Void = { _, _ in }
    var fromSheet: (HubChats, UUID, ProfileSource) -> Void = { _, _, _ in }
    var library: (LibrarySection?, String) -> Void = { _, _ in }
}

enum ProfileSource {
    case library(LibrarySection?, String)
    case members(ChatLink, LinkGroupDraft?)
}

extension EnvironmentValues {
    /// Opens another of a Hub's conversations by its thread; nil where no conversation list is there to open it.
    @Entry var openThread: ThreadOpener? = nil
    /// Shows a bot's profile, from its picture beside its messages in a group.
    @Entry var showAgent: @MainActor (LinkBot) -> Void = { _ in }
}

/// The rarely used actions, behind the list's … button.
enum MoreChoice: CaseIterable {
    case createBot, createGroup, library, console, profiles, settings

    var title: String {
        switch self {
        case .createBot: "New Bot"
        case .createGroup: "New Group"
        case .library: "Library"
        case .console: "Play"
        case .profiles: "Hubs"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .createBot: "person.badge.plus"
        case .createGroup: "person.2"
        case .library: "square.grid.2x2"
        case .console: "gamecontroller"
        case .profiles: "server.rack"
        case .settings: "gear"
        }
    }

    /// The menu's groups, a line between each: making bots and groups, the Library and playing, then the Hubs and Settings.
    static let sections: [[MoreChoice]] = [[.createBot, .createGroup], [.library, .console], [.profiles, .settings]]

    /// On a phone they are in a short sheet from the bottom; on iPad and the unfolded iPhone Duo, in a menu
    /// from the button, as on the Mac.
    static func inMenu(_ layout: HomeLayout) -> Bool { layout == .split }
}

/// The rarely used actions, in a short sheet from the bottom.
struct MoreSheet: View {
    let choose: (MoreChoice) -> Void

    var body: some View {
        VStack(spacing: 12) {
            ForEach(MoreChoice.allCases, id: \.self) { option($0) }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(24)
        .centredInSheet()
        .presentationDetents([.height(418)])
        .shortSheetSizing()
        .presentationDragIndicator(.visible)
    }

    private func option(_ choice: MoreChoice) -> some View {
        Button { choose(choice) } label: {
            Label(choice.title, systemImage: choice.systemImage).frame(maxWidth: .infinity)
        }
    }
}

/// Equatable, as the Mac's sidebar rows are: a message or a status change draws again only the rows it changes.
/// What it reads of `chats` itself it observes on its own.
/// A message found by a search: the conversation it is in, when it was said and the words around the term.
private struct MentionRow: View, Equatable {
    let chats: HubChats
    let thread: HubThread
    let match: LinkMessageMatch
    let snippet: AttributedString

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.chats === b.chats && a.thread == b.thread && a.match == b.match && a.snippet == b.snippet
    }

    var body: some View {
        HStack(spacing: 12) {
            ThreadAvatar(chats: chats, thread: thread, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.name).font(.headline).lineLimit(1)
                    Spacer()
                    Text(match.createdAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Text(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AgentRow: View, Equatable {
    let chats: HubChats
    let thread: HubThread
    let latest: LinkMessage?
    let line: String
    let unread: Bool
    /// A muted group dims its dot: new replies show, but do not ask for attention.
    var muted = false
    /// The conversation's Hub, when several are shown together.
    var hub: String?
    /// In the section of suspended bots, whose heading says so for all of them.
    var underSuspended = false
    static let dotSize: CGFloat = 10, dotGap: CGFloat = 8

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.chats === b.chats && a.thread == b.thread && a.latest == b.latest && a.line == b.line && a.unread == b.unread && a.muted == b.muted
            && a.hub == b.hub && a.underSuspended == b.underSuspended
    }

    var body: some View {
        HStack(spacing: 12) {
            ThreadAvatar(chats: chats, thread: thread, size: 48)
                // In the margin left of the picture, as in Messages.
                .overlay(alignment: .leading) {
                    if unread {
                        Circle().fill(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                            .frame(width: Self.dotSize, height: Self.dotSize).offset(x: -(Self.dotSize + Self.dotGap))
                            .accessibilityLabel(muted ? "Unread, muted" : "Unread")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.name).font(.headline).lineLimit(1)
                    if thread.bot?.waitingForYou != nil {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.purple).accessibilityLabel("Waiting for you")
                    }
                    if let hub {
                        Text(hub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let latest {
                        Text(latest.createdAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                // Why its bots do not answer takes the preview's first line, as on the Mac, so the row keeps its height.
                let pause = underSuspended ? nil : chats.rowPauseSummary(for: thread)
                if let pause {
                    Text(pause).font(.subheadline).foregroundStyle(chats.pauseColor(for: thread)).lineLimit(1)
                }
                Text(line)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(pause == nil ? 2 : 1)
            }
        }
        .padding(.vertical, 4)
    }
}

enum PinnedNote: Equatable {
    case unread(String), status(String)
}

/// What holding a conversation shows over its menu, as Messages does: its picture and name, then its latest
/// messages, to read without opening it.
private struct ConversationPeek: View {
    let chats: HubChats
    let thread: HubThread

    var body: some View {
        // What was said, without the Hub's own notices.
        let recent = chats.messages(of: thread).filter { $0.author != .system }.suffix(4)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ThreadAvatar(chats: chats, thread: thread, size: 36)
                Text(thread.name).font(.headline).lineLimit(1)
            }
            .padding(.bottom, 4)
            if recent.isEmpty {
                Text(thread.about.isEmpty ? "No messages yet" : thread.about).font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(recent), id: \.id) { message in
                let mine = message.author == .you
                VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
                    if thread.group != nil, !mine {
                        Text(chats.authorName(of: message, in: thread)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(message.requestedTool?.rowPreview ?? MessageRendering.previewText(message.body))
                        .font(.subheadline)
                        .lineLimit(4)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(mine ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.fill.tertiary),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .topLeading)
    }
}

/// A bot or group in the icon view, as on the Mac: its picture, its name and a short line, which says why its bots
/// wait when they do.
private struct AgentIcon: View {
    let chats: HubChats
    let thread: HubThread
    let line: String
    let unread: Bool
    let muted: Bool
    let selected: Bool
    var underSuspended = false

    var body: some View {
        let pause = underSuspended ? nil : chats.rowPauseSummary(for: thread)
        VStack(spacing: 4) {
            ThreadAvatar(chats: chats, thread: thread, size: 60)
                .overlay(alignment: .topLeading) {
                    if unread {
                        Circle().fill(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint)).frame(width: 12, height: 12)
                            .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 2) }
                            .offset(x: -2, y: -2)
                    }
                }
                .padding(.top, 4)
            Text(thread.name).font(.footnote.weight(.semibold)).lineLimit(1)
            Text(pause ?? line)
                .font(.caption2.weight(pause == nil ? .regular : .medium))
                .foregroundStyle(pause == nil ? Color.secondary : chats.pauseColor(for: thread))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background {
            if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.15)) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([unread ? "Unread" : nil, thread.name, pause ?? line].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A pinned bot or group: a large picture with its name beneath, as Messages shows pinned conversations.
private struct PinnedAgent: View {
    let chats: HubChats
    let thread: HubThread
    let unread: Bool

    var body: some View {
        VStack(spacing: 6) {
            ThreadAvatar(chats: chats, thread: thread, size: 76)
                // Over the picture's top, as Instagram shows notes; the circle keeps its place without one.
                .overlay(alignment: .top) {
                    if let note = chats.note(for: thread) { NoteBubble(note: note).offset(y: -14) }
                }
                .overlay(alignment: .topLeading) {
                    if unread {
                        Circle().fill(.tint).frame(width: 14, height: 14)
                            .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 2) }
                            .accessibilityLabel("Unread")
                    }
                }
            Text(thread.name).font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Something pinned from the Library, among those circles.
private struct PinnedItem: View {
    let item: LibraryItem

    var body: some View {
        VStack(spacing: 6) {
            LibraryIcon(item: item, size: 76)
            Text(item.listing.title).font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityValue(item.controllerNote ?? "")
    }
}

/// Something pinned from the Library in the icon view.
private struct LibraryTile: View {
    let item: LibraryItem

    var body: some View {
        VStack(spacing: 4) {
            LibraryIcon(item: item, size: 60).padding(.top, 4)
            Text(item.listing.title).font(.footnote.weight(.semibold)).lineLimit(1)
            Text(item.line).font(.caption2).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.controllerNote ?? "")
    }
}

/// A pinned bot or group in the system's vertical bar: its picture alone, as narrow as the bar, with the
/// unread dot the large circle has. Its name is its label, for VoiceOver and the bar's overflow menu.
struct BarPin: View {
    static let size: CGFloat = 40
    let chats: HubChats
    let thread: HubThread
    let unread: Bool

    var body: some View {
        ThreadAvatar(chats: chats, thread: thread, size: Self.size)
            .overlay(alignment: .topLeading) {
                if unread {
                    Circle().fill(.tint).frame(width: 12, height: 12)
                        .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 2) }
                        .offset(x: -2, y: -2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(thread.name)
            .accessibilityValue(unread ? "Unread" : "")
    }
}

/// A short line over a pinned circle: an unread reply in bold, or the bot's status.
private struct NoteBubble: View {
    let note: PinnedNote

    var body: some View {
        let (text, unread) = switch note {
        case .unread(let text): (text, true)
        case .status(let text): (text, false)
        }
        Text(text)
            .font(.caption2.weight(unread ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: 104)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            .accessibilityLabel(unread ? "Unread: \(text)" : "Status: \(text)")
    }
}

/// Where a conversation moves when a message lands at its end.
enum ConversationScroll {
    /// Follows new messages until the person starts reading further up. Layout can report a temporary
    /// gap at the bottom while lazy rows are measured, even before a drag starts.
    struct Following {
        var atBottom = true
        private(set) var scrolling = false
        private var bottom = true

        // Lazy rows can leave a gap even at rest. Sample before the first movement,
        // and keep that reference across further drags while reading older messages.
        // A growing reply can temporarily put the measured end far below the last row.
        private static let maximumRestingGap: CGFloat = 60
        private var restingGap: CGFloat = 0
        private var trackingGap: CGFloat?
        private var measuringDrag = false
        private var jumping = false
        var endThreshold: CGFloat { restingGap + 8 }

        mutating func jumpToLatest() {
            jumping = true
            measuringDrag = false
            trackingGap = nil
            atBottom = true
        }

        mutating func phaseChanged(_ phase: ScrollPhase, distanceFromEnd: CGFloat? = nil) {
            scrolling = phase != .idle
            if phase == .tracking { trackingGap = atBottom && !jumping ? distanceFromEnd : nil }
            if phase == .interacting {
                if let distanceFromEnd, atBottom && !jumping {
                    restingGap = min(trackingGap ?? distanceFromEnd, Self.maximumRestingGap)
                }
                jumping = false
                measuringDrag = distanceFromEnd != nil
                atBottom = false
            }
            if phase == .idle {
                // The Boolean geometry observer may never have fired during this drag.
                if let distanceFromEnd, measuringDrag || jumping {
                    if jumping { restingGap = min(distanceFromEnd, Self.maximumRestingGap) }
                    bottom = jumping || distanceFromEnd <= endThreshold
                }
                trackingGap = nil
                measuringDrag = false
                jumping = false
                atBottom = bottom
            }
        }

        mutating func bottomChanged(_ bottom: Bool) {
            self.bottom = bottom
            if !measuringDrag && !jumping && (scrolling || bottom) { atBottom = bottom }
        }

        /// Whether the end is further below than Scroll to Latest waits for.
        var farFromEnd = false

        /// Whether to offer the way back to the latest message: once the person has left the end and is
        /// more than `scrollToLatestDistance` above it. Not for a gap while lazy rows are measured, nor for
        /// a drag that starts at the end, nor for a few lines short of it.
        var awayFromEnd: Bool { !atBottom && farFromEnd }
    }

    /// How far above the end the person must be for Scroll to Latest to show, as on the Mac: about half
    /// an iPhone's conversation, so a few lines short of the end do not bring it up.
    static let scrollToLatestDistance: CGFloat = 300

    /// Measured together so a correction never uses an offset from the previous layout pass.
    struct Bounds: Equatable {
        let content: CGSize
        let viewport: CGSize
        let insets: EdgeInsets

        init(_ geometry: ScrollGeometry) {
            content = geometry.contentSize
            viewport = geometry.containerSize
            insets = geometry.contentInsets
        }

        /// Where to scroll for the end, exactly. `ScrollPosition` measures a point from below the top inset, where
        /// `contentOffset` measures it from the top of the content: on the iPhone simulator, under an 82-point bar,
        /// a scroll to the end by `contentOffset` stopped 82 points short. Aimed past the end by the bottom inset,
        /// the scroll view stopped at the end, until the keyboard took the bottom inset to more than the room left
        /// above it, and the conversation went blank.
        var end: CGPoint {
            CGPoint(x: -insets.leading, y: max(content.height - viewport.height, 0))
        }
    }

    /// Your own message always shows, down at the bottom. Anyone else's shows from its top, so a
    /// long reply reads from its start, and only when you were at the bottom: reading further up,
    /// you stay where you are.
    static func target(for message: LinkMessage, wasAtBottom: Bool) -> UnitPoint? {
        if message.author == .you { return .bottom }
        return wasAtBottom ? .top : nil
    }

    /// How far short of the end still counts as at the bottom. SwiftUI's sizes can be a few points out from
    /// the scroll view's: on the iPhone simulator, a conversation resting at its very end measured 6 points
    /// above it, a row's spacing. Less than a line of text.
    static let bottomSlack: CGFloat = 24

    /// Whether the end shows above the composer. A conversation shorter than the screen always is.
    static func isAtBottom(contentOffset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat, bottomInset: CGFloat) -> Bool {
        contentOffset + viewportHeight - bottomInset >= contentHeight - bottomSlack
    }

    /// The scroll view's whole size, under the bars and the composer too. SwiftUI's `containerSize` leaves
    /// out the content insets, which put the end their height further down than it is: a conversation
    /// resting at its end never counted as at the bottom. On the iPhone simulator, a 540-point
    /// `containerSize` with 68 and 98 points of insets came with a 706-point `visibleRect`.
    static func viewport(of geometry: ScrollGeometry) -> CGSize {
        let insets = geometry.contentInsets
        return CGSize(width: geometry.containerSize.width + insets.leading + insets.trailing,
                      height: geometry.containerSize.height + insets.top + insets.bottom)
    }

    static func isAtBottom(_ geometry: ScrollGeometry) -> Bool {
        isAtBottom(contentOffset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height,
                   viewportHeight: viewport(of: geometry).height, bottomInset: geometry.contentInsets.bottom)
    }

    /// How far the conversation is above its end, none at or past it.
    static func distanceFromEnd(_ geometry: ScrollGeometry) -> CGFloat {
        let end = max(geometry.contentSize.height + geometry.contentInsets.bottom - viewport(of: geometry).height,
                      -geometry.contentInsets.top)
        return max(end - geometry.contentOffset.y, 0)
    }

    static func isFarFromEnd(_ geometry: ScrollGeometry) -> Bool {
        distanceFromEnd(geometry) > scrollToLatestDistance
    }

    /// Whether the conversation has gone so far beyond its end that little or none of it shows above the
    /// composer. A row's worth past, as for a moment while a new row is measured, is not. A conversation
    /// shorter than the screen ends where it starts.
    static func isPastEnd(contentOffset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat, topInset: CGFloat,
                          bottomInset: CGFloat) -> Bool {
        let end = max(contentHeight + bottomInset - viewportHeight, -topInset)
        return contentOffset - end > (viewportHeight - topInset - bottomInset) / 3
    }

    static func isPastEnd(_ geometry: ScrollGeometry) -> Bool {
        isPastEnd(contentOffset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height,
                  viewportHeight: viewport(of: geometry).height, topInset: geometry.contentInsets.top,
                  bottomInset: geometry.contentInsets.bottom)
    }
}

/// A conversation's scroll view: it opens at the end, and keeps to the end as it grows while the end shows.
/// Its rows carry their messages' IDs.
struct ConversationScrolling: ViewModifier {
    let latest: LinkMessage?
    /// A message to go to, as on opening at a task's; the latest is the end, which keeps following.
    var landing: UUID? = nil
    /// Starts with no place of its own and leaves the opening to the initial-offset anchor: one starting
    /// at the bottom edge lands past the end and to the side, until first scrolled.
    @State private var position = ScrollPosition(idType: UUID.self)
    /// Whether the end of the conversation shows. Only then does it keep to the end as it grows.
    @State private var following = ConversationScroll.Following()
    /// Whether the conversation sits beyond its end, with nothing showing above the composer.
    @State private var pastEnd = false
    /// Whether it is on its way back from beyond the end.
    @State private var returning = false
    /// Whether it is on its way to the end after your own message, aimed while the new row's height was a guess.
    @State private var settling = false
    @State private var end: CGPoint?
    /// Whether nothing of any message is in view.
    @State private var isBlank = false
    @State private var timesBlank = 0
    /// While lost rows are brought back, the moves themselves lose and show them.
    @State private var isBringingRowsBack = false

    func body(content: Content) -> some View {
        content
            .scrollPosition($position, anchor: .top)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(following.atBottom ? .bottom : .top, for: .sizeChanges)
            .onScrollPhaseChange { _, phase, context in
                following.phaseChanged(phase, distanceFromEnd: ConversationScroll.distanceFromEnd(context.geometry))
                if phase == .interacting {
                    settling = false
                    returning = false
                }
                if phase == .idle, pastEnd {
                    backToEnd()
                } else if phase == .idle, settling {
                    // The row is laid out by now, so the end is where it really is: on iOS 27.1 the scroll
                    // to it stopped a couple of points short, by how far the guess was out.
                    settling = false
                    scrollToEnd()
                }
            }
            // A scroll worked out before the conversation's height and the keyboard's room settle can stop
            // beyond the end, which stays blank until scrolled by hand: it goes back to the end instead.
            .onScrollGeometryChange(for: Bool.self) { ConversationScroll.isPastEnd($0) } action: { _, past in
                pastEnd = past
                if past, !following.scrolling {
                    backToEnd()
                } else if !past, returning {
                    // Back at the last row, which sits just short of the end: the bottom edge is a new place now.
                    returning = false
                    // Asked for in the same update as the scroll back to the row, iOS 27.1 drops it, leaving
                    // the conversation short of its end by the padding under the row: it waits for the next.
                    Task { if following.atBottom { scrollToEnd() } }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { [threshold = following.endThreshold] in
                ConversationScroll.distanceFromEnd($0) <= threshold
            } action: { _, bottom in
                following.bottomChanged(bottom)
            }
            .onScrollGeometryChange(for: Bool.self) { ConversationScroll.isFarFromEnd($0) } action: { _, far in
                following.farFromEnd = far
            }
            // Short of the end while following it, as when the last row is measured in the same update as the scroll
            // to the end before it: the scroll to the new end is dropped, and asking for the same point again does
            // nothing. Opened under no title, a conversation stopped a row short of its end. By the scroll view's own
            // bottom edge instead, in the next update. By how far, so each change is heard, not only the first.
            .onScrollGeometryChange(for: CGFloat.self) { ConversationScroll.distanceFromEnd($0).rounded() } action: { _, distance in
                guard distance > 0, following.atBottom, !following.scrolling, !settling, !returning else { return }
                Task { if following.atBottom, !following.scrolling { position.scrollTo(edge: .bottom) } }
            }
            // The edge-based scroll can count the composer's inset twice on iOS 27.1. Use the actual
            // bounds instead, and follow changes in lazy row measurements only while following the end.
            .onScrollGeometryChange(for: ConversationScroll.Bounds.self) { ConversationScroll.Bounds($0) } action: { _, bounds in
                guard bounds.viewport.height > 0, bounds.content.height > 0 else { return }
                end = bounds.end
                if following.atBottom { scrollToEnd() }
            }
            // SwiftUI can lose a lazy stack's rows when several at its end grow after they showed, as loading pictures and
            // cards do: the conversation is at its end, and nothing is drawn until it is scrolled (#951). So it is scrolled,
            // and back. Only then: one that shows any part of a message, or was scrolled away from its end, never moves here.
            .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.0001) { shown in
                guard isBlank != shown.isEmpty else { return }
                isBlank = shown.isEmpty
                if shown.isEmpty, !isBringingRowsBack { timesBlank += 1 }
            }
            .task(id: timesBlank) { await bringRowsBack() }
            .onChange(of: landing) { _, id in
                guard let id, id != latest?.id else { return }
                // Reading there now, so new replies no longer pull the conversation to the end.
                following.atBottom = false
                position.scrollTo(id: id, anchor: .center)
            }
            // Read before the new row is laid out, so atBottom still says where the person was.
            .onChange(of: latest?.id) { _, _ in
                guard let latest, let anchor = ConversationScroll.target(for: latest, wasAtBottom: following.atBottom) else { return }
                // A new row's height is a guess until it is laid out, so going to its bottom lands short or
                // past the end; the end itself is where your own message is.
                if #available(iOS 27, *), anchor == .bottom {
                    following.atBottom = true
                    settling = true
                    withAnimation { scrollToEnd() }
                } else {
                    // A long reply should stay at its beginning as its rows are measured.
                    if anchor == .top { following.atBottom = false }
                    withAnimation { position.scrollTo(id: latest.id, anchor: anchor) }
                }
            }
            // Above the composer and the keyboard, whose room the conversation's safe area keeps.
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    if following.awayFromEnd {
                        Button(action: jumpToEnd) {
                            Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .accessibilityLabel("Scroll to Latest")
                        .padding(.trailing, 12)
                        .padding(.bottom, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                // Only the button fades: animating the conversation with it would move its rows too.
                .animation(.easeOut(duration: 0.2), value: following.awayFromEnd)
            }
    }

    /// Back to the latest message, following new ones again.
    private func jumpToEnd() {
        following.jumpToLatest()
        if #available(iOS 27, *), end != nil {
            withAnimation { scrollToEnd() }
        } else if let latest {
            withAnimation { position.scrollTo(id: latest.id, anchor: .bottom) }
        }
    }

    private var mayReturnToEnd: Bool { following.atBottom && !following.scrolling && !Task.isCancelled }

    /// A move of some distance makes the stack build its rows again. Which distance does varies, so the next one is tried
    /// while nothing shows. On a busy phone rows also come and go in between, and a try can end before they are built: all
    /// of it is one run, which starts only once, and a conversation that stays blank is tried again ever more seldom.
    private func bringRowsBack() async {
        guard timesBlank > 0 else { return }
        isBringingRowsBack = true
        defer { isBringingRowsBack = false }
        // Opening a conversation passes through a moment without rows.
        try? await Task.sleep(for: .milliseconds(60))
        let distances: [CGFloat] = [300, 1_200, 500, 2_400, 900, 200]
        for tries in 0..<15 where isBlank {
            if tries >= distances.count { try? await Task.sleep(for: .milliseconds(min(4_000, 250 << (tries - distances.count)))) }
            guard latest != nil, mayReturnToEnd, let end else { return }
            position.scrollTo(y: max(0, end.y - distances[tries % distances.count]))
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, !following.scrolling else { return }
            if #available(iOS 27, *) { scrollToEnd() } else { position.scrollTo(edge: .bottom) }
            try? await Task.sleep(for: .milliseconds(80))
            // Rows that only showed on the way are lost again a moment later.
            if !isBlank { try? await Task.sleep(for: .milliseconds(200)) }
        }
    }

    private func scrollToEnd() {
        // iOS 26's initial and size-change anchors already keep the end in view.
        if #available(iOS 27, *), let end { position.scrollTo(point: end) }
    }

    /// By then the last row is laid out. Going to it always moves the conversation, where the bottom edge
    /// may be the place it holds already, having stopped past it.
    private func backToEnd() {
        guard let latest else { return }
        following.atBottom = true
        returning = true
        position.scrollTo(id: latest.id, anchor: .bottom)
    }
}

/// A bot's or a group's conversation, laid out like Messages.
/// The chat effect waiting for this conversation, played once it is on screen with the app in front.
private struct ChatEffectsOverlay: View {
    let chats: HubChats
    let conversationID: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var playing: (effect: ChatEffect, seed: UUID, startedAt: Date)?

    var body: some View {
        ZStack {
            if let playing { ChatEffectView(effect: playing.effect, seed: playing.seed, startedAt: playing.startedAt) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear(perform: take)
        .onChange(of: scenePhase) { take() }
        .onChange(of: chats.hasWaitingEffect(in: conversationID)) { take() }
        .task(id: playing?.seed) {
            guard playing != nil else { return }
            try? await Task.sleep(for: .seconds(ChatEffect.duration))
            playing = nil
        }
    }

    /// Taking the effect clears what says it waits, so the request runs on its own rather than in a task that ends with it.
    private func take() {
        guard scenePhase == .active, playing == nil, chats.hasWaitingEffect(in: conversationID) else { return }
        Task {
            guard let effect = await chats.effectToPlay(in: conversationID, appInFront: scenePhase == .active) else { return }
            playing = (effect.effect, effect.id, Date())
        }
    }
}

/// Over a conversation while its bot does not answer: why, when it continues, and Kick for its owner where Kick helps.
/// In a group, Kick starts the first bot that waits; the next one shows once it is back.
private struct PauseBar: View {
    let chats: HubChats
    let thread: HubThread
    let summary: String
    let onProblem: (String) -> Void
    @State private var kickConfirmation: LinkKickConfirmation?
    @State private var kicking = false

    private var kickable: LinkBot? {
        let bots = thread.group.map(chats.members(of:)) ?? thread.bot.flatMap { chats.agent($0.id) }.map { [$0] } ?? []
        return bots.first { $0.owner == nil && chats.pause(of: $0)?.kickable == true }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(summary)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(chats.pauseColor(for: thread))
                .lineLimit(2)
            Spacer(minLength: 0)
            if let bot = kickable {
                Button("Kick") { run { kickConfirmation = try await chats.kick(bot) } }
                    .disabled(kicking)
                    .accessibilityLabel("Kick \(bot.draft.name)")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .alert(kickConfirmation?.title ?? "Recover Bot", isPresented: Binding(
            get: { kickConfirmation != nil }, set: { if !$0 { kickConfirmation = nil } }
        ), presenting: kickConfirmation) { confirmation in
            if let bot = kickable {
                Button(confirmation.confirmTitle) { run { try await chats.confirmKick(confirmation, for: bot) } }
                if confirmation.offersNewSession {
                    Button("New Session") { run { try await chats.startNewSession(bot) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        kicking = true
        Task {
            do { try await action() } catch { onProblem(error.localizedDescription) }
            kicking = false
        }
    }
}

struct ChatView: View {
    /// The height of a one-line message field, which the buttons beside it match.
    static let controlHeight: CGFloat = 48

    /// How far the composer's bottom sits above the screen's, given the home bar's room under it: as low
    /// as the system's search field, partly over the home bar. From iOS 27.1 the search field sits 4 points lower.
    static func composerGap(homeBar: CGFloat) -> CGFloat {
        if #available(iOS 27.1, *) { return max(8, homeBar - 10) }
        return max(8, homeBar - 6)
    }
    let chats: HubChats
    let threadID: UUID
    @AppStorage(WebLinkPreview.key) private var previewsLinks = true
    #if NOODLE_KEYBOARD_TRIAL
    @AppStorage(PinnedChat.key) private var pinnedChat = false
    #endif
    @State private var previewing: PreviewedLink?
    @State private var draft = ""
    @State private var caret = 0
    @State private var files: [OutgoingFile] = []
    /// The waiting file open in a preview, with the others waiting to swipe to.
    @State private var previewingPending: URL?
    @State private var problem: String?
    @State private var editing = false
    @State private var showingShared = false
    @State private var openingShared: LinkAttachment?
    @State private var pickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @State private var importing = false
    /// Files and secrets being shared with the bot privately, or its request being answered.
    @State private var sharing: PrivateShareRequest?
    @Environment(\.floatingPlayer) private var player
    /// The patch open for review, held here for the same reason.
    @State private var reviewing: PatchReviewRequest?
    /// The file being forwarded, held here for the same reason.
    @State private var forwarding: AttachmentForwardRequest?
    @Environment(\.joinedHubs) private var joinedHubs
    /// The message lifted by a long press, with its reactions and actions.
    @State private var focused: MessageFocus?
    /// A comment being written over the conversation, and one asked for from a lifted message, which
    /// opens once the message has gone back.
    @State private var commenting: AnnotationRequest?
    @State private var commentingNext: AnnotationRequest?
    /// The files open in the preview that comments on them, held here while their rows may be unloaded.
    @State private var downloading: AttachmentDownload?
    @State private var previewingFiles: AttachmentPreviewRequest?
    /// The note open over the conversation.
    @State private var readingNote: AttachmentPreviewRequest?
    /// Whether the panel of things to attach is open over the conversation.
    @State private var attaching = false
    @Namespace private var attachGlass
    @State private var recorder: VoiceRecorder
    /// The home bar's room under the composer.
    @State private var homeBar: CGFloat = 0
    @State private var noticeHeight: CGFloat = 0
    /// Whether the keyboard is up, when the composer sits just above it rather than as low as search.
    @State private var keyboardUp = false
    /// How wide the conversation is, which in a wide one holds messages to a readable width.
    @State private var width: CGFloat = 0
    /// The bot whose profile is open from its picture in a group, and what was picked there, done once the profile has gone.
    @State private var profile: LinkBot?
    /// The message the conversation went to on opening, as a task's, tinted for a moment.
    @State private var landedOn: UUID?
    @Environment(\.openThread) private var openThread
    @Environment(\.dismiss) private var dismiss

    init(chats: HubChats, threadID: UUID) {
        self.chats = chats
        self.threadID = threadID
        _recorder = State(initialValue: VoiceRecorder(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("Recordings", isDirectory: true).appendingPathComponent(threadID.uuidString, isDirectory: true)))
    }

    var body: some View {
        Group {
            if let thread = chats.thread(threadID) { conversation(in: thread) }
        }
        .overlay {
            if let thread = chats.thread(threadID) { ChatEffectsOverlay(chats: chats, conversationID: thread.conversationID) }
        }
        // Deleted here or on another device.
        .onChange(of: chats.thread(threadID) == nil) { _, gone in if gone { dismiss() } }
    }

    private func conversation(in thread: HubThread) -> some View {
        let messages = chats.messages(of: thread)
        // As in Messages, only your latest message says how far it got.
        let latestOwn = messages.last { $0.author == .you }?.id
        let authors = thread.group == nil ? [:] : HubChats.authorLabels(in: messages) {
            chats.agent($0)?.draft.name ?? chats.hostedMember($0)?.draft.name
        }
        let avatars = thread.group == nil ? [:] : HubChats.authorAvatars(in: messages)
        // The Hub's card for a call in progress arrives once it connects: the newest call still going.
        let call = chats.calls.call?.threadID == thread.id ? chats.calls.call : nil
        let liveCard = call == nil ? nil : messages.last { $0.call != nil && $0.call?.endedAt == nil }?.id
        let blocks = CallLayout.blocks(in: messages, live: liveCard.map { ($0, call?.lines ?? []) })
        // In parts, which the compiler checks in reasonable time.
        func row(_ message: LinkMessage, at index: Int) -> some View {
            VStack(spacing: Bubble.rowSpacing) {
                // Part of the message's row, so a row kept in place by ID keeps its time with it.
                if let caption = TranscriptTimestamp.caption(for: message.createdAt,
                                                             after: index > 0 ? messages[index - 1].createdAt : nil) {
                    Text(caption)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 6)
                }
                // Written from one of the bot's tasks.
                if let task = message.task {
                    Label(task.title, systemImage: "checklist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: message.author == .you ? .trailing : .leading)
                }
                if let record = message.call {
                    CallCardRow(name: thread.name, message: message, record: record, live: liveCard == message.id ? call : nil)
                } else {
                    Bubble(chats: chats, thread: thread, message: message, author: authors[message.id],
                           avatar: HubChats.authorAvatar(avatars[message.id]) { chats.agent($0) ?? chats.hostedBot($0) },
                           besideAvatars: thread.group != nil,
                           delivery: message.id == latestOwn || chats.isUnsent(message) ? chats.delivery(of: message) : nil,
                           sideRoom: ReadableWidth.sideRoom(rowWidth: width - 24))
                }
                // What was said on a call after this message and before the next.
                if let block = blocks[message.id] { CallBlockRow(name: thread.name, block: block) }
            }
            .background {
                if message.id == landedOn {
                    RoundedRectangle(cornerRadius: 16).fill(Color.accentColor.opacity(0.16))
                }
            }
        }
        let scrolling = ScrollView {
            LazyVStack(spacing: Bubble.rowSpacing) {
                // Reaching the top loads the page before.
                if chats.hasEarlier(thread) {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
                        .task(id: messages.first?.id) { try? await chats.loadEarlier(thread) }
                }
                // Indices give each row the message before it, which decides whether its time shows.
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    row(message, at: index)
                    // Keep each scroll target as wide as the viewport. Padding the target layout itself
                    // lets a programmatic scroll adopt its 12-point horizontal origin until the next drag.
                    .padding(.horizontal, 12)
                    .id(message.id)
                }
                if let bot = thread.bot, bot.owner == nil, chats.isConnected, chats.offersNoodlets {
                    ForEach(bot.permissionQuestions ?? []) { question in
                        NoodletPermissionCard(chats: chats, botID: bot.id, question: question)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                    }
                }
            }
            // Rows keep their place by ID, so earlier messages loading above do not move the one being read.
            .scrollTargetLayout()
            .padding(.vertical, 8)
        }
        .modifier(ConversationScrolling(latest: messages.last, landing: landedOn))
        #if NOODLE_KEYBOARD_TRIAL
        let questions = thread.bot.flatMap { $0.owner == nil && chats.isConnected && chats.offersNoodlets ? $0.permissionQuestions : nil } ?? []
        let indices = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let loading = chats.hasEarlier(thread) ? thread.id : nil
        let list = Group {
            if pinnedChat {
                PinnedConversation(ids: (loading.map { [$0] } ?? []) + messages.map(\.id) + questions.map(\.id), loading: loading,
                                   latest: messages.last, landing: landedOn, spacing: Bubble.rowSpacing) { id in
                    if let index = indices[id] {
                        row(messages[index], at: index).padding(.horizontal, 12)
                    } else if let bot = thread.bot, let question = questions.first(where: { $0.id == id }) {
                        NoodletPermissionCard(chats: chats, botID: bot.id, question: question)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
                            .task(id: messages.first?.id) { try? await chats.loadEarlier(thread) }
                    }
                }
            } else {
                scrolling
            }
        }
        #else
        let list = scrolling
        #endif
        let conversation = list
        .scrollDismissesKeyboard(.interactively)
        // Opened at a message, as from a task: earlier pages load until it is here, then it shows, tinted for a moment.
        // One no longer in the conversation leaves it at the end.
        .task(id: chats.landing(in: thread)) {
            guard let target = chats.landing(in: thread) else { return }
            if thread.bot?.permissionQuestions?.contains(where: { $0.id == target }) == true {
                landedOn = target
            } else if await chats.loadUntil(target, in: thread) { landedOn = target }
            chats.landed(in: thread)
        }
        .task(id: landedOn) {
            guard landedOn != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.6)) { landedOn = nil }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background { ConversationBackdrop(background: chats.background(for: thread), imageURL: chats.backgroundImageURL(for: thread)) }
        // Open means read, including replies that arrive while it is open.
        .onAppear {
            chats.markRead(thread)
            chats.shownConversation = thread.conversationID
            draft = chats.draft(for: thread)
            files = chats.pendingFiles(for: thread)
        }
        .onDisappear { if chats.shownConversation == thread.conversationID { chats.shownConversation = nil } }
        .onChange(of: draft) { chats.setDraft(draft, for: thread) }
        // On iPad the Library can add a request to a conversation that stayed open underneath it.
        .onChange(of: chats.draft(for: thread)) { old, new in
            if draft == old { draft = new }
        }
        .onChange(of: files) { chats.setPendingFiles(files, for: thread) }
        .onChange(of: messages.last?.id) { chats.markRead(thread) }
        // Behind the attach panel, as in Messages: the conversation blurs, and tapping it closes the panel.
        .overlay {
            if attaching {
                Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                    .onTapGesture { setAttaching(false) }
                    .transition(.opacity)
            }
        }
        // The conversation keeps room for a one-line composer at its end. A longer message grows the
        // composer over the conversation, as in Messages, instead of moving it.
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: Self.controlHeight + 8 + composerLift + noticeHeight) }
        .overlay(alignment: .bottom) {
            // Moved down past the safe area's edge rather than ignoring it, which iOS 26 does not let an
            // overlay do.
            composer
                .anchorPreference(key: ChatBounds.self, value: .top) { .init(bottom: $0, typing: keyboardUp) }
                .padding(.bottom, composerLift)
                .background {
                    Color.clear
                        .ignoresSafeArea(.container, edges: .bottom)
                        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { homeBar = $0 }
                }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .navigationBarTitleDisplayMode(.inline)
        // The conversation stays usable during a call; the call is only this bar.
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                if let call = chats.calls.call, call.threadID == thread.id { CallBar(calls: chats.calls, call: call) }
                // Why its bots do not answer, in place of chat messages saying so.
                if let pause = chats.pauseSummary(for: thread) {
                    PauseBar(chats: chats, thread: thread, summary: pause) { problem = $0 }
                }
            }
            .anchorPreference(key: ChatBounds.self, value: .bottom) { .init(top: $0) }
        }
        .onChange(of: chats.calls.problem) { _, reason in
            guard let reason else { return }
            problem = reason
            chats.calls.problem = nil
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    if let bot = thread.bot {
                        Button { profile = bot } label: { ThreadAvatar(chats: chats, thread: thread, size: 32) }
                            .accessibilityLabel("Show profile for \(bot.name)")
                    }
                    Button { editing = true } label: {
                        HStack(spacing: 8) {
                            if thread.group != nil { ThreadAvatar(chats: chats, thread: thread, size: 28) }
                            Text(thread.name).font(.headline).foregroundStyle(.primary)
                        }
                    }
                    .accessibilityHint(thread.bot?.owner == nil ? "Edit" : "Change Background")
                }
            }
            if let bot = thread.bot, bot.canCall, chats.calls.call?.threadID != thread.id {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { chats.calls.start(threadID: thread.id, conversationID: thread.conversationID, name: thread.name) } label: {
                        Image(systemName: "phone")
                    }
                    .accessibilityLabel("Call \(thread.name)")
                    // A message waits for the bot; a call needs it running now.
                    .disabled(!chats.canCallNow(chats.agent(bot.id) ?? bot))
                }
            }
            // As the Mac's Shared button: the computers, browser tabs and noodlets shared here, newest first.
            let shared = chats.shared(in: messages)
            if !shared.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingShared = true } label: {
                        Image(systemName: "square.stack")
                    }
                    .accessibilityLabel("Shared")
                }
            }
        }
        let presenting = conversation
        .sheet(isPresented: $showingShared, onDismiss: {
            if let attachment = openingShared {
                openingShared = nil
                watch(attachment, in: thread)
            }
        }) {
            SharedAttachments(chats: chats, thread: thread,
                              attachments: chats.shared(in: messages)) {
                openingShared = $0
                showingShared = false
            }
            .formSheetSizing()
        }
        .sheet(isPresented: $editing) { ThreadEditor(chats: chats, thread: thread).formSheetSizing() }
        .modifier(AgentProfileSheet(chats: chats, profile: $profile,
                                    open: openThread.map { opener in { opener.open(chats, $0) } },
                                    reply: thread.group == nil ? nil : { draft = AgentProfile.replying(to: $0, draft: draft) },
                                    current: thread.id))
        .environment(\.showAgent) { profile = $0 }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 10,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task { await add(items) }
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker { image in
                guard let data = image.jpegData(compressionQuality: 0.9) else { return }
                attach { try PickedFiles.store(data, named: "Photo.jpg", type: .jpeg) }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            attach { try result.get().map { try PickedFiles.copy($0) } }
        }
        .environment(\.watchLive) { watch($0, in: thread, at: $1) }
        .environment(\.reviewPatch) { reviewing = $0 }
        .environment(\.forwardAttachment) { forwarding = $0 }
        .environment(\.sharePrivately) { sharing = $0 }
        .sheet(item: $sharing) { PrivateShareSheet(chats: chats, request: $0).formSheetSizing() }
        .sheet(item: $forwarding) { ForwardSheet(request: $0, hubs: joinedHubs.isEmpty ? [chats] : joinedHubs).formSheetSizing() }
        .sheet(item: $reviewing) { request in
            PatchReviewScreen(request: request, viewed: chats.viewedPatchFiles(request.attachment, in: thread),
                              annotating: annotating(in: thread),
                              notes: { chats.annotations(on: request.attachment, in: thread) }) {
                chats.saveViewedPatchFiles($0, for: request.attachment, in: thread)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let link = WebLinkPreview.previewed(url, enabled: previewsLinks) else { return .systemAction }
            Task { await WebLinkPreview.open(link) { previewing = PreviewedLink(url: $0) } }
            return .handled
        })
        .sheet(item: $previewing) { WebPreview(url: $0.url).ignoresSafeArea() }
        .environment(\.unsentActions) { unsentActions(for: $0, in: thread) }
        .environment(\.focusMessage) { focus in
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { focused = focus }
        }
        // Over the whole screen, bars included, as in Messages; the overlay animates itself in and out.
        .fullScreenCover(item: $focused, onDismiss: {
            if let next = commentingNext {
                commentingNext = nil
                commenting = next
            }
        }) { focus in
            MessageActions(focus: focus, unsent: unsentActions(for: focus.message, in: thread),
                           comment: commentAction(for: focus, in: thread)) { emoji in
                Task { try? await chats.toggleReaction(emoji, on: focus.message, in: thread, part: focus.part) }
            } close: {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { focused = nil }
            }
            .presentationBackground(.clear)
        }
        return withComments(presenting, in: thread)
    }

    private func watch(_ attachment: LinkAttachment, in thread: HubThread, at place: NoodletManifest.Placement? = nil) {
        guard let item = attachment.live(in: thread) else { return }
        player?.open(chats, item) {
            if item.kind == .noodlet {
                let shared = chats.shared(in: chats.messages(of: thread)).filter { $0.liveKind == .noodlet }
                NoodletPlayer(chats: chats, choices: shared.compactMap { $0.live(in: thread) }, playing: item, requested: place) { [chats] choice in
                    guard let card = shared.first(where: { $0.live(in: thread)?.id == choice.id }) else { return choice }
                    return await chats.sharedAttachment(card, in: thread).live(in: thread) ?? choice
                }
            } else if let computer = attachment.computerID {
                ComputerScreen(chats: chats, id: computer, name: attachment.card?.title ?? "Computer", card: item, annotating: annotating(in: thread))
            } else {
                LiveSurfaceScreen(chats: chats, item: item, annotating: annotating(in: thread))
            }
        }
    }

    /// How far the composer sits above the safe area's bottom edge, which the keyboard moves up.
    private var composerLift: CGFloat { keyboardUp ? 8 : Self.composerGap(homeBar: homeBar) - homeBar }

    private var composer: some View {
        VStack(spacing: 6) {
            if chats.outage.isOffline {
                OfflineChatNotice(hubName: chats.pairing.hubName)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticeHeight = $0 + 6 }
                    .onDisappear { noticeHeight = 0 }
            }
            if recorder.phase != .idle, let thread = chats.thread(threadID) {
                VoiceRecordingBar(recorder: recorder) { audio, voice in
                    let id = try chats.queueVoice(audio, voice: voice, to: thread)
                    Task { await chats.deliver(id) }
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                // A tap that misses a control must not reach the conversation underneath.
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                messageComposer
            }
        }
        .padding(.horizontal, 12).padding(.top, 8)
        // On the composer, which stays when the last waiting file is taken out.
        .quickLookPreview($previewingPending, in: PendingFileChip.gallery(of: files))
        // No bar behind the composer: the conversation's background runs to the bottom, as in Messages.
        .onChange(of: VoiceRecorder.keepsAwake(recorder.phase), initial: true) { _, awake in KeepAwake.dictating = awake }
        .onDisappear {
            KeepAwake.dictating = false
            Task { await recorder.discard() }
        }
    }

    private var messageComposer: some View {
        VStack(spacing: 6) {
            mentions
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
                    // It goes by itself; a message that did not go through says so on the message instead.
                    .task(id: problem) {
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled { self.problem = nil }
                    }
            }
            if !files.isEmpty || !notes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(notes) { note in
                            AnnotationDraftChip(draft: note, file: chats.annotationDrafts.url(of: note)) {
                                commenting = chats.annotationDrafts.request(editing: note)
                            } remove: {
                                if let thread = chats.thread(threadID) { chats.annotationDrafts.remove(note.id, in: thread.conversationID) }
                            }
                        }
                        ForEach(files) { file in
                            PendingFileChip(file: file) {
                                previewingPending = file.url
                            } remove: {
                                files.removeAll { $0.id == file.id }
                            }
                        }
                    }
                }
            }
            GlassEffectContainer {
                HStack(alignment: .bottom, spacing: 8) {
                    attachButton
                        // Above the field, which the open panel covers.
                        .zIndex(1)
                    messageField
                }
            }
            .disabled(unavailableReason != nil)
        }
    }

    private var unavailableReason: String? { chats.thread(threadID).flatMap(chats.composerUnavailableReason) }

    /// Comments waiting to go with the next message.
    private var notes: [AnnotationDrafts.Draft] {
        chats.thread(threadID).map { chats.annotationDrafts.drafts(in: $0.conversationID) } ?? []
    }

    /// Comments on files and messages: the preview that marks files up, and the sheet comments are written in.
    private func withComments(_ content: some View, in thread: HubThread) -> some View {
        let annotating = annotating(in: thread)
        var preview: (@MainActor (AttachmentPreviewRequest) -> Void)?
        if annotating != nil { preview = { if $0.note == nil { previewingFiles = $0 } else { readingNote = $0 } } }
        return content
            .environment(\.annotating, annotating)
            .environment(\.previewAttachments, preview)
            .environment(\.downloadAttachment) { if downloading == nil { downloading = $0 } }
            .sheet(item: $downloading) { request in
                AttachmentDownloadScreen(request: request, chats: chats, thread: thread, annotating: annotating)
            }
            .fullScreenCover(item: $previewingFiles) { request in
                if let annotating { AttachmentPreviewScreen(request: request, annotating: annotating) }
            }
            .sheet(item: $readingNote) { request in
                if let note = request.note, let item = request.items.first {
                    AnnotationSheet(note: note, file: item.url, subtitle: request.subtitle)
                }
            }
            .sheet(item: $commenting) { request in
                AnnotationCommentSheet(request: request) { comment in try annotating?.save(request, comment) }
            }
    }

    /// Comment… on a lifted message, which opens the sheet once the message has gone back.
    private func commentAction(for focus: MessageFocus, in thread: HubThread) -> (() -> Void)? {
        guard annotating(in: thread) != nil else { return nil }
        let request = AnnotationRequest.message(focus.message, quote: focus.quote, author: chats.authorName(of: focus.message, in: thread),
                                                in: thread.name)
        return { commentingNext = request }
    }

    /// How comments are written here, while the Hub keeps what they refer to.
    private func annotating(in thread: HubThread) -> Annotating? {
        guard chats.canAnnotate else { return nil }
        let chats = chats, conversationID = thread.conversationID
        return Annotating(begin: { commenting = $0 },
                          save: { request, comment in try chats.annotationDrafts.save(request, comment: comment, in: conversationID) })
    }

    /// The plus, which grows into the panel of things to attach, as in Messages.
    private var attachButton: some View {
        ZStack(alignment: .bottomLeading) {
            if attaching {
                attachPanel
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .glassEffectID("attach", in: attachGlass)
                    .fixedSize()
            } else {
                Button { setAttaching(true) } label: {
                    Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.controlHeight, height: Self.controlHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .glassEffect(.regular.interactive(), in: Circle())
                .glassEffectID("attach", in: attachGlass)
                .accessibilityLabel("Add")
            }
        }
        // The open panel spills over the conversation without moving the field.
        .frame(width: Self.controlHeight, height: Self.controlHeight, alignment: .bottomLeading)
    }

    private var attachPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            if CameraPicker.isAvailable {
                attachOption("Camera", systemImage: "camera.fill", tint: .gray) { takingPhoto = true }
            }
            attachOption("Photos", systemImage: "photo.on.rectangle.angled", tint: .blue) { pickingPhotos = true }
            attachOption("Files", systemImage: "folder.fill", tint: .cyan) { importing = true }
            if let bot = chats.thread(threadID)?.bot, bot.owner == nil {
                attachOption("Share Privately", systemImage: "lock.fill", tint: .indigo) { sharing = PrivateShareRequest(bot: bot, share: nil) }
            }
        }
        .padding(8)
        .frame(width: 230, alignment: .leading)
        .accessibilityAction(.escape) { setAttaching(false) }
    }

    private func attachOption(_ title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            setAttaching(false)
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tint.gradient, in: Circle())
                Text(title).font(.body).foregroundStyle(.primary)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }

    private func setAttaching(_ open: Bool) {
        // As in Messages, the keyboard goes while the panel is open.
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        withAnimation(.bouncy(duration: 0.4, extraBounce: 0.05)) { attaching = open }
    }

    /// The field, with the microphone or send button inside it, as in Messages.
    private var messageField: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ComposerField(text: $draft, caret: $caret, placeholder: unavailableReason ?? "Message", submit: send) { attachPasted($0) }
            // As in Messages: the microphone until there is something to send.
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty && notes.isEmpty {
                Button { recorder.start() } label: {
                    Image(systemName: "mic").font(.system(size: 18, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: Self.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Record Voice Message")
            } else {
                Button(action: send) {
                    // A white arrow on the accent, as on the Mac, rather than one cut out of it that shows the glass.
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .frame(width: 30, height: Self.controlHeight)
                }
                // Explicit colours are not dimmed when the composer is disabled, so it is dimmed here.
                .opacity(unavailableReason == nil ? 1 : 0.5)
                .hoverEffect(.lift)
                .accessibilityLabel("Send")
                .contextMenu {
                    Button("Send Immediately") { send(interrupt: true) }
                }
            }
        }
        .padding(.trailing, 5)
        .frame(minHeight: Self.controlHeight)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.controlHeight / 2, style: .continuous))
        // Tapping the field while the panel is open closes the panel first.
        .overlay {
            if attaching {
                Color.clear.contentShape(Rectangle()).onTapGesture { setAttaching(false) }
            }
        }
    }

    /// Bots matching an @ being typed: this bot first, or a group's own bots only.
    @ViewBuilder private var mentions: some View {
        if let request = MentionCompletion.request(in: draft, caret: caret) {
            let group = chats.thread(threadID)?.group
            let bots = request.matches((group.map(chats.members) ?? chats.agents).filter { $0.archivedAt == nil }, preferred: threadID)
            if !bots.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(bots) { bot in
                            Button {
                                // After the name, and after the space added when it ends the message.
                                let atEnd = NSMaxRange(request.range) == draft.utf16.count
                                caret = request.range.location + bot.draft.name.utf16.count + (atEnd ? 1 : 0)
                                draft = request.replacing(with: bot.draft.name, in: draft)
                            } label: {
                                HStack(spacing: 6) {
                                    AgentAvatar(draft: bot.draft, size: 22)
                                    Text(bot.draft.name).font(.subheadline)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(Color(.secondarySystemBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                        }
                    }
                }
            }
        }
    }

    private func attach(_ pick: () throws -> OutgoingFile) { attach { [try pick()] } }

    private func attach(_ pick: () throws -> [OutgoingFile]) {
        do { files += try pick() } catch { problem = error.localizedDescription }
    }

    /// Pictures, files and long text pasted into the field wait above it, as on the Mac.
    private func attachPasted(_ paste: ComposerPaste) {
        switch paste {
        case .images(let images):
            for image in images {
                attach { try PickedFiles.store(image.pngData() ?? Data(), named: "Image.png", type: .png) }
            }
        case .text(let text):
            attach { try ComposerPaste.textFile(text) }
        case .files(let providers):
            Task {
                let pasted = await ComposerPaste.load(providers)
                if pasted.isEmpty { problem = "The copied file could not be attached." }
                files += pasted
            }
        }
    }

    private func add(_ items: [PhotosPickerItem]) async {
        for item in items {
            do {
                if let file = try await PickedFiles.photo(item, number: files.count + 1) { files.append(file) }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// A message that did not go through: tried again only while it is the newest, or taken back to edit.
    private func unsentActions(for message: LinkMessage, in thread: HubThread) -> UnsentActions? {
        guard chats.hasFailed(message) else { return nil }
        return UnsentActions(reason: chats.unsentReason(of: message),
                             tryAgain: chats.canTryAgain(message) ? { Task { await chats.tryAgain(message) } } : nil,
                             edit: {
                                 do {
                                     let (text, picked) = try chats.takeBack(message, in: thread)
                                     draft = [text, draft].filter { !$0.isEmpty }.joined(separator: "\n")
                                     // Its comments wait above the composer again, to edit like any other.
                                     chats.annotationDrafts.restore(picked.filter { $0.annotation != nil }, in: thread.conversationID)
                                     files += picked.filter { $0.annotation == nil }
                                 } catch {
                                     problem = error.localizedDescription
                                 }
                             },
                             delete: {
                                 do { try chats.delete(message, in: thread) }
                                 catch { problem = error.localizedDescription }
                             })
    }

    private func send() { send(interrupt: false) }

    private func send(interrupt: Bool) {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !files.isEmpty || !notes.isEmpty, let thread = chats.thread(threadID) else { return }
        // Waiting comments go with the message, after its files.
        let comments = chats.annotationDrafts.take(in: thread.conversationID)
        do {
            let id = try chats.queue(body, files: files + comments, to: thread, interrupt: interrupt)
            draft = ""
            files = []
            problem = nil
            chats.annotationDrafts.discard(comments)
            Task { await chats.deliver(id) }
        } catch {
            chats.annotationDrafts.restore(comments, in: thread.conversationID)
            problem = error.localizedDescription
        }
    }
}

/// Long replies fold so they do not take over the conversation. The limits are the Mac's.
enum MessageFolding {
    static let foldedLines = 8

    static func isLong(_ text: String) -> Bool {
        var lines = 1
        for (index, character) in text.enumerated() {
            if index >= 1_200 { return true }
            if character.isNewline {
                lines += 1
                if lines > 12 { return true }
            }
        }
        return false
    }
}

/// Run the selected action once the card is gone, including when its presenter is itself a sheet.
struct AgentProfileSheet: ViewModifier {
    let chats: HubChats
    @Binding var profile: LinkBot?
    let open: ((UUID) -> Void)?
    var reply: ((String) -> Void)?
    var current: UUID?
    @State private var pending: (() -> Void)?
    @State private var editing: LinkBot?
    @State private var activity: LinkBot?

    func body(content: Content) -> some View {
        content
            .sheet(item: $profile, onDismiss: {
                let perform = pending
                pending = nil
                perform?()
            }) { bot in
                let direct = chats.agent(bot.id)
                let actions = AgentProfile.actions(for: direct ?? bot, canOpen: direct != nil && open != nil,
                                                   inCall: chats.calls.call?.threadID == bot.id,
                                                   canCallNow: chats.canCallNow(direct ?? bot),
                                                   showsActivity: chats.showsActivity(of: bot))
                    .filter { action in
                        switch action {
                        case .reply: reply != nil
                        case .message: current != bot.id
                        case .call: true
                        case .edit, .activity: direct != nil
                        }
                    }
                AgentProfile(chats: chats, bot: direct ?? bot, actions: actions, canOpen: open != nil) { action in
                    pending = {
                        switch action {
                        case .reply: reply?(bot.name)
                        case .message: if chats.agent(bot.id) != nil { open?(bot.id) }
                        case .call:
                            guard let live = chats.agent(bot.id), chats.canCallNow(live) else { return }
                            chats.calls.start(threadID: live.id, conversationID: live.conversationID, name: live.name)
                            if current != live.id { open?(live.id) }
                        case .edit: editing = chats.agent(bot.id)
                        case .activity: activity = chats.agent(bot.id)
                        }
                    }
                    profile = nil
                } openGroup: { id in
                    pending = {
                        if chats.groups(for: bot.id).contains(where: { $0.id == id }) { open?(id) }
                    }
                    profile = nil
                }
            }
            .sheet(item: $editing) { ThreadEditor(chats: chats, thread: .bot($0)).formSheetSizing() }
            .sheet(item: $activity) { BotActivityScreen(chats: chats, bot: $0).formSheetSizing() }
    }
}

struct AgentProfile: View {
    enum Action: Hashable { case reply, message, call, edit, activity }
    let chats: HubChats
    let bot: LinkBot
    let actions: [Action]
    let canOpen: Bool
    let choose: (Action) -> Void
    let openGroup: (UUID) -> Void
    @State private var expanded = false
    @State private var selection: UUID?
    @FocusState private var focused: Bool

    /// Its conversation and a call need somewhere to open them; a bot someone shared is only talked with, and one
    /// not running now is not called. Its activity shows for its owner, on a Hub that shows it.
    static func actions(for bot: LinkBot, canOpen: Bool, inCall: Bool, canCallNow: Bool, showsActivity: Bool = false) -> [Action] {
        var actions: [Action] = [.reply]
        if canOpen { actions.append(.message) }
        if canOpen, bot.canCall, canCallNow, !inCall { actions.append(.call) }
        if bot.owner == nil { actions.append(.edit) }
        if bot.owner == nil, showsActivity { actions.append(.activity) }
        return actions
    }

    /// Names the bot at the start of the message, as the Mac's Reply does.
    static func replying(to name: String, draft: String) -> String { "\(name), " + draft }

    static func moved(_ selection: UUID?, by step: Int, in ids: [UUID]) -> UUID? {
        guard let selection, let index = ids.firstIndex(of: selection) else { return step > 0 ? ids.first : ids.last }
        return ids[min(max(index + step, 0), ids.count - 1)]
    }

    var body: some View {
        let groups = canOpen ? chats.groups(for: bot.id) : []
        let inline = ProfileGroups.showsInline(count: groups.count)
        let showingList = expanded && !inline && !groups.isEmpty
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 16) {
                    if showingList {
                        Button("Back", systemImage: "chevron.left") { expanded = false; selection = nil }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(bot.name).font(.headline)
                    } else {
                        details
                    }
                    if !groups.isEmpty {
                        if inline || showingList {
                            HStack {
                                Text("Groups").font(.headline)
                                Spacer()
                                Text(groups.count, format: .number).foregroundStyle(.secondary)
                            }
                            LazyVStack(spacing: 4) {
                                ForEach(groups) { group in
                                    Button { openGroup(group.id) } label: {
                                        HStack {
                                            ThreadAvatar(chats: chats, thread: .group(group), size: 36)
                                            Text(group.name).lineLimit(1)
                                            Spacer()
                                            if let date = chats.latestMessage(of: group)?.createdAt {
                                                Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 6).frame(minHeight: 48).contentShape(.rect)
                                        .background(selection == group.id ? Color.accentColor.opacity(0.15) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 10))
                                    }
                                    .id(group.id)
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selection == group.id ? .isSelected : [])
                                }
                            }
                        } else {
                            Button { expanded = true } label: {
                                HStack {
                                    Label("Groups", systemImage: "person.3")
                                    Spacer()
                                    Text(groups.count, format: .number)
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                            }
                            .buttonStyle(.bordered).controlSize(.large)
                        }
                    }
                }
                .padding(24)
            }
            .focusable(!groups.isEmpty)
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = !groups.isEmpty }
            .onKeyPress(keys: [.upArrow, .downArrow]) { event in
                guard !groups.isEmpty else { return .ignored }
                expanded = !inline
                selection = Self.moved(selection, by: event.key == .downArrow ? 1 : -1, in: groups.map(\.id))
                return .handled
            }
            .onChange(of: selection) { if let selection { reader.scrollTo(selection) } }
            .onKeyPress(.return) {
                guard let selection, groups.contains(where: { $0.id == selection }) else { return .ignored }
                openGroup(selection)
                return .handled
            }
        }
        .centredInSheet()
        .presentationDetents(groups.isEmpty ? [.medium] : [.large])
        .formSheetSizing()
        .presentationDragIndicator(.visible)
    }

    private var details: some View {
        VStack(spacing: 16) {
            AgentAvatar(draft: bot.draft, size: 88)
            Text(bot.draft.name)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            if let note = bot.archivedAt == nil ? bot.status : "Archived" {
                VStack(spacing: 4) {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(bot.archivedAt == nil && bot.isStatusStale() ? .secondary : .primary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.quaternary, in: Capsule())
                    if bot.archivedAt == nil, let setAt = bot.statusSetAt {
                        Text(setAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            let about = bot.draft.publicDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            let description = Text(about.isEmpty ? "No description yet." : about)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            // A short description takes only its own height, so the buttons sit beneath it; a long one scrolls.
            ViewThatFits(in: .vertical) {
                description
                ScrollView { description }
            }
            .frame(maxHeight: 120)
            HStack(spacing: 12) {
                ForEach(actions, id: \.self) { action in
                    let (title, symbol, label) = switch action {
                    case .reply: ("Reply", "arrowshape.turn.up.left", "Reply in Group")
                    case .message: ("Message", "bubble.left", "Direct Message")
                    case .call: ("Call", "phone", "Call \(bot.draft.name)")
                    case .edit: ("Edit", "pencil", "Edit Bot")
                    case .activity: ("Activity", "list.bullet.rectangle", "Show Activity")
                    }
                    Button { choose(action) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: symbol).font(.system(size: 18)).frame(height: 20)
                            // One line each, so no title breaks into "Mes-sage" and every button is the same height.
                            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(label)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 16))
            .controlSize(.large)
        }
    }
}

/// The picture beside a bot's messages in a group.
enum AuthorAvatar: Equatable {
    case bot(LinkBot)
    /// The bot is no longer on this Hub.
    case departed
}

private struct GroupNotice: View {
    let chats: HubChats
    let message: LinkMessage
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 4) {
            Text(message.body).foregroundStyle(.secondary)
            if chats.archiveReminder(message) != nil {
                Menu("Keep Longer") {
                    Button("After 1 Day") { keep(.oneDay) }
                    Button("After 1 Week") { keep(.oneWeek) }
                    Button("Never Archive Automatically") { keep(.never) }
                }
                .disabled(saving)
                if let problem { Text(problem).foregroundStyle(.red) }
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func keep(_ schedule: LinkGroupArchiveSchedule) {
        saving = true
        problem = nil
        Task {
            defer { saving = false }
            do { try await chats.keepLonger(message, schedule: schedule) }
            catch { problem = error.localizedDescription }
        }
    }
}

private struct Bubble: View {
    let chats: HubChats
    let thread: HubThread
    let message: LinkMessage
    /// In a group, the bot's name above the first of its messages in a row.
    let author: String?
    /// In a group, the bot's picture beside the last of its messages in a row, which opens its profile.
    let avatar: AuthorAvatar?
    /// Whether bot messages keep room for a picture beside them, so a run of them lines up.
    let besideAvatars: Bool
    /// Shown under your latest message, and under any that did not go through.
    let delivery: String?
    /// The room kept beside the message, on the side away from its author.
    var sideRoom = ReadableWidth.sideRoom
    @State private var expanded = false
    /// The bubble being pressed, and where each of the message's bubbles is on screen.
    @State private var pressing: Int?
    @State private var segmentFrames: [Int: CGRect] = [:]
    @Environment(\.focusMessage) private var focusMessage
    @Environment(\.unsentActions) private var unsentActions
    @Environment(\.showAgent) private var showAgent
    @AppStorage(AttachmentLayout.key) private var attachmentLayout = AttachmentLayout.standard.rawValue
    @AppStorage(MessageTextLayout.key) private var textLayout = MessageTextLayout.standard.rawValue

    /// The gap between messages in the conversation.
    static let rowSpacing: CGFloat = 6
    /// A bot's picture beside its messages in a group.
    private static let avatarSize: CGFloat = 28
    /// How far a reaction badge hangs above the top of what it marks.
    private static let reactionOverhang: CGFloat = 16

    var body: some View {
        switch message.author {
        case .system:
            GroupNotice(chats: chats, message: message)
        case .you:
            let failed = unsentActions(message)
            HStack {
                Spacer(minLength: sideRoom)
                // As in Messages, a message that did not go through has a red mark beside it, offering what to do.
                if let failed {
                    Menu { failed.menu } label: {
                        Image(systemName: "exclamationmark.circle").font(.title2).foregroundStyle(.red)
                    }
                    .accessibilityLabel("Not Delivered")
                }
                VStack(alignment: .trailing, spacing: 4) {
                    content(foreground: .white, background: .accentColor)
                    if let delivery {
                        Text(delivery).font(.caption2).foregroundStyle(failed == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    }
                }
            }
            // As on the Mac, every message keeps the badge's clearance, reactions or not, so
            // reacting never moves the conversation. The row gap covers the rest of it.
            .padding(.top, Self.reactionOverhang - Self.rowSpacing)
        case .bot:
            HStack(alignment: .bottom, spacing: 6) {
                switch avatar {
                case .bot(let bot):
                    Button { showAgent(bot) } label: { AgentAvatar(face: BotFace(bot), size: Self.avatarSize) }
                        .buttonStyle(.plain)
                        .hoverEffect(.lift)
                        .accessibilityLabel("Show profile for \(bot.draft.name)")
                case .departed:
                    PersonAvatar.departed(size: Self.avatarSize)
                case nil:
                    if besideAvatars { Color.clear.frame(width: Self.avatarSize, height: 0) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let author {
                        Text(author).font(.caption).foregroundStyle(.secondary).padding(.leading, 12).padding(.top, 4)
                    }
                    content(foreground: .primary, background: Color(.secondarySystemBackground))
                }
                Spacer(minLength: sideRoom)
            }
            .padding(.top, Self.reactionOverhang - Self.rowSpacing)
        }
    }

    private func react(_ emoji: String, part: ReactionPart?) {
        Task { try? await chats.toggleReaction(emoji, on: message, in: thread, part: part) }
    }

    private func attachmentMenu(part: ReactionPart?) -> AttachmentReactionMenu? {
        guard unsentActions(message) == nil else { return nil }
        let selected = message.reactions.filter { $0.author == .you && $0.part == part }.map(\.emoji)
        return AttachmentReactionMenu(selected: Set(selected)) { react($0, part: part) }
    }

    /// Two quotes may fall on one bubble here. Keep their badges independently tappable.
    private struct Badge: Hashable {
        let emoji: String
        let part: ReactionPart?
    }

    private func reactions(_ items: [LinkReaction]) -> some View {
        let counts = Dictionary(grouping: items) { Badge(emoji: $0.emoji, part: $0.part) }
        let badges = items.reduce(into: [Badge]()) { result, item in
            let badge = Badge(emoji: item.emoji, part: item.part)
            if !result.contains(badge) { result.append(badge) }
        }
        return HStack(spacing: -6) {
            ForEach(badges, id: \.self) { badge in
                let emoji = badge.emoji
                let count = counts[badge]?.count ?? 0
                let mine = counts[badge]?.contains { $0.author == .you } == true
                Button { react(emoji, part: badge.part) } label: {
                    Text(count > 1 ? "\(emoji) \(count)" : emoji).font(.footnote)
                        .foregroundStyle(mine ? .white : .primary)
                        .padding(.horizontal, 6).frame(minWidth: 28, minHeight: 28)
                        .background(mine ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.tertiarySystemBackground)), in: Capsule())
                        .overlay(Capsule().stroke(Color(.systemBackground), lineWidth: 2))
                }
                .buttonStyle(.plain)
                .hoverEffect(.lift)
            }
        }
    }

    @ViewBuilder private func content(foreground: Color, background: Color) -> some View {
        let layout = MessageTextLayout(rawValue: textLayout) ?? .standard
        let hasText = message.requestedTool == nil && showsText
        let pieces = hasText ? MessageRendering.segments(message.body, layout: layout) : []
        let segments = hasText && pieces.isEmpty ? [MessageSegment.text(message.body)] : pieces
        let bubbles = ReactionBubbles(body: message.body, layout: layout, segmentCount: segments.count,
                                      attachments: message.attachments.map(\.id))
        let badges = Dictionary(grouping: message.reactions) { bubbles.position(for: $0.part) }
        if let request = message.requestedTool {
            ToolRequestCard(chats: chats, thread: thread, request: request)
                .id(request.id)
                .modifier(Reactions(badges: badges[.files].map(reactions)))
        } else if hasText {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                segmentBubble(segment, at: index, part: bubbles.target(at: .segment(index)), foreground: foreground, background: background)
                    .scaleEffect(pressing == index ? 0.96 : 1)
                    .animation(.spring(duration: 0.25), value: pressing)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { segmentFrames[index] = $0 }
                    .accessibilityAction(named: "Copy") { UIPasteboard.general.string = message.body }
                    .modifier(Reactions(badges: badges[.segment(index)].map(reactions)))
                    .padding(.top, index == 0 ? 0 : Self.reactionOverhang - 4)
            }
        }
        if let id = message.share, let bot = thread.bot {
            PrivateShareCard(chats: chats, bot: bot, share: bot.shares.first { $0.id == id })
        }
        if message.requestedTool == nil, let url = MessageRendering.firstURL(in: message.body) {
            LinkPreviewCard(url: url, previews: chats.linkPreviews, conversationID: thread.conversationID)
        }
        if !message.attachments.isEmpty {
            let mode = AttachmentLayout(rawValue: attachmentLayout) ?? .standard
            let marked = message.attachments.contains { badges[.attachment($0.id)] != nil }
            MessageAttachments(attachments: message.attachments, mode: mode == .stack && marked ? .wrap : mode,
                               trailing: message.author == .you) { attachment, compact in
                let target = bubbles.target(at: .attachment(attachment.id))
                AttachmentView(chats: chats, thread: thread, attachment: attachment, group: message.attachments, compact: compact,
                               sentBy: chats.authorName(of: message, in: thread), sentAt: message.createdAt,
                               reactionMenu: attachmentMenu(part: target))
                    .modifier(Reactions(badges: badges[.attachment(attachment.id)].map(reactions)))
                    .padding(.top, segments.isEmpty && message.attachments.count == 1 ? 0 : Self.reactionOverhang - 4)
            }
            // Keep a legacy message badge clear of a badge on the top file.
            .padding(.top, marked && badges[.files] != nil && message.requestedTool == nil ? 28 : 0)
            .modifier(Reactions(badges: message.requestedTool == nil ? badges[.files].map(reactions) : nil))
        }
    }

    /// Prose folds on its own; a table is a card that opens it in a sheet. Either lifts on a long press.
    private func segmentBubble(_ segment: MessageSegment, at index: Int, part: ReactionPart?,
                               foreground: Color, background: Color) -> some View {
        let folded: Bool
        if case .text(let text) = segment { folded = !expanded && MessageFolding.isLong(text) }
        else { folded = false }
        let lift = {
            focusMessage(MessageFocus(message: message, segment: segment, part: part,
                                      frame: segmentFrames[index] ?? .zero, folded: folded))
        }
        return Group {
            switch segment {
            case .text(let text):
                MessageText(text: text, folded: folded, foreground: foreground, background: background) { expanded = true }
            case .table(let table):
                MessageTableCard(table: table, foreground: foreground, background: background)
            }
        }
        .onLongPressGesture(minimumDuration: 0.35, perform: lift, onPressingChanged: { pressing = $0 ? index : nil })
        .onSecondaryClick(perform: lift)
        .accessibilityAction(named: "React", lift)
    }

    /// Hangs the badges over the top right corner, whoever wrote the message, as on the Mac, into the
    /// room every message keeps above it.
    private struct Reactions<Badges: View>: ViewModifier {
        let badges: Badges?

        func body(content: Content) -> some View {
            content.overlay(alignment: .topTrailing) {
                if let badges { badges.offset(x: 10, y: -Bubble.reactionOverhang) }
            }
        }
    }

    /// A message of files alone carries a body like "Sent 2 attachments", which the files already show.
    private var showsText: Bool {
        // What you shared shows as its card; a bot's request says why in its own words above one.
        !(message.share != nil && message.author == .you)
            && !(message.attachments.count > 0 && message.body.wholeMatch(of: /Sent \d+ attachments?/) != nil)
            && !(message.attachments.contains { $0.voice != nil } && message.body == OutgoingMessages.voiceBody)
    }
}

/// Makes a new agent on the Hub, or edits one: its name, colour and the harness it runs on.
struct AgentEditor: View {
    /// The Hub the agent is on, or is made on.
    @State private var chats: HubChats
    /// Nil makes a new agent.
    let agent: LinkBot?
    /// The Hubs a new agent can be made on.
    private let hubs: [HubChats]
    /// Told of a new bot once the Hub has made it.
    private let created: (HubChats, LinkBot) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LinkBotDraft
    @State private var saving = false
    @State private var cancelled = false
    @State private var confirmingDelete = false
    /// What the Hub asked before a Kick, and whether New Session is being confirmed, as on the Mac.
    @State private var kickConfirmation: LinkKickConfirmation?
    @State private var confirmingNewSession = false
    @State private var problem: String?
    /// On the owner's own Mac: the Hubs it joined that the bot can be shared on.
    @State private var hubSharing: [LinkHubSharing] = []
    @State private var face = AutomaticFace()
    @State private var named = false
    @State private var editingPicture = false

    init(chats: HubChats, agent: LinkBot?, hubs: [HubChats] = [], created: @escaping (HubChats, LinkBot) -> Void = { _, _ in }) {
        _chats = State(initialValue: chats)
        self.agent = agent
        self.hubs = hubs
        self.created = created
        _draft = State(initialValue: agent?.draft ?? LinkBotDraft(name: "", provider: "", avatarSymbolName: "sparkles",
                                                                  avatarColorIndex: Int.random(in: 0..<AgentAvatar.colourCount)))
    }

    /// The harnesses the editor offers, under the Hub that lends them.
    private var harnessChoices: [HubHarnesses] {
        let offered = agent == nil && !hubs.isEmpty ? hubs : [chats]
        return HubHarnesses.choices(offered.map { hub in
            HubHarnesses(hub: CurrentHub.name(of: hub.pairing), name: hub.pairing.hubName,
                         harnesses: hub.pairing.status?.harnesses ?? [])
        }, botOn: CurrentHub.name(of: chats.pairing), existing: agent?.draft)
    }

    /// What the agent's Hub lends, plus the agent's current harness if the plan no longer lends it.
    private var harnesses: [LinkHarness] {
        harnessChoices.first { $0.hub == CurrentHub.name(of: chats.pairing) }?.harnesses ?? []
    }

    private var hub: Binding<String> {
        Binding {
            CurrentHub.name(of: chats.pairing)
        } set: { name in
            guard let hub = hubs.first(where: { CurrentHub.name(of: $0.pairing) == name }) else { return }
            chats = hub
            // A harness another Hub lends can't be taken along.
            if !harnesses.contains(where: { $0.provider == draft.provider && $0.profile == draft.profile }) { harness.wrappedValue = nil }
        }
    }

    private var harness: Binding<LinkHarness?> {
        Binding {
            harnesses.first { $0.provider == draft.provider && $0.profile == draft.profile }
        } set: { harness in
            draft.provider = harness?.provider ?? ""
            draft.profile = harness?.profile
            draft.reasoningEffort = nil
            draft.setModel(harness?.initialModel, on: harness)
            if let voice = draft.voice, harness?.voices.contains(where: { $0.id == voice }) != true { draft.voice = nil }
        }
    }

    private var model: Binding<String?> {
        Binding { draft.model } set: { draft.setModel($0, on: harness.wrappedValue) }
    }

    /// The efforts the chosen model offers, plus the agent's current one if the model no longer offers it.
    private var efforts: [LinkEffort] {
        var efforts = models.first { $0.id == draft.model }?.efforts ?? []
        if let effort = draft.reasoningEffort, !efforts.isEmpty, !efforts.contains(where: { $0.id == effort }) {
            efforts.insert(LinkEffort(id: effort, name: effort.capitalized), at: 0)
        }
        return efforts
    }

    /// The models the chosen harness offers, plus the agent's current one if the plan no longer lends it.
    private var models: [LinkModel] {
        var models = harness.wrappedValue?.models ?? []
        if let model = draft.model, !models.contains(where: { $0.id == model }) {
            models.insert(LinkModel(id: model, name: model), at: 0)
        }
        return models
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // A button rather than a link, so the picture gets no row chevron beside it.
                    Button {
                        editingPicture = true
                    } label: {
                        VStack(spacing: 8) {
                            AgentAvatar(draft: draft, size: 88)
                            Text("Edit").font(.subheadline).foregroundStyle(.tint)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .accessibilityLabel("Edit Picture")
                }
                Section {
                    HStack {
                        TextField("Name", text: $draft.name)
                        if agent == nil {
                            Button {
                                draft.name = BotNameGenerator.random(style: .real, excluding: draft.name, avoiding: chats.agents.map(\.draft.name))
                                face.follow(name: draft.name, picture: &draft.avatarImageData, isWorn: LinkPicture.shown(by: chats.agents), fresh: true)
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Generate Another Name")
                        }
                    }
                    TextField("Description", text: $draft.publicDescription, axis: .vertical)
                        .lineLimit(2...4)
                }
                Section("Backstory") {
                    TextField("Who this bot is, its role, tone or priorities", text: $draft.backstory, axis: .vertical)
                        .lineLimit(4...12)
                }
                Section {
                    if agent == nil, hubs.count > 1 {
                        Picker("Hub", selection: hub) {
                            ForEach(hubs, id: \.pairing.directory) { hub in
                                Text(hub.pairing.hubName).tag(CurrentHub.name(of: hub.pairing))
                            }
                        }
                    }
                    if harnessChoices.isEmpty {
                        Text("Your plan lends no harnesses").foregroundStyle(.secondary)
                    } else {
                        NavigationLink {
                            HarnessList(choices: harnessChoices, hub: CurrentHub.name(of: chats.pairing),
                                        chosen: harness.wrappedValue) { hub, chosen in
                                if let other = hubs.first(where: { CurrentHub.name(of: $0.pairing) == hub }) { chats = other }
                                harness.wrappedValue = chosen
                            }
                        } label: {
                            LabeledContent("Harness") {
                                Text(harness.wrappedValue?.chosenName ?? "Choose")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        if let lent = harness.wrappedValue, !models.isEmpty {
                            Picker("Model", selection: model) {
                                if !lent.restrictsModels || draft.model == nil {
                                    Text(lent.restrictsModels ? "Choose" : "Default").tag(String?.none)
                                }
                                ForEach(models) { Text($0.name).tag(String?.some($0.id)) }
                            }
                        }
                        if !efforts.isEmpty {
                            Picker("Effort", selection: $draft.reasoningEffort) {
                                Text("Default").tag(String?.none)
                                ForEach(efforts) { Text($0.name).tag(String?.some($0.id)) }
                            }
                        }
                        if let lent = harness.wrappedValue, !lent.voices.isEmpty {
                            NavigationLink {
                                VoicePicker(provider: lent.provider, voices: lent.voices, selection: $draft.voice)
                            } label: {
                                // Until one is chosen, the Hub picks a voice that suits the bot's name.
                                LabeledContent("Voice", value: lent.voices.first { $0.id == draft.voice }?.name ?? "Automatic")
                            }
                        }
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red) }
                }
                if let agent {
                    Section {
                        BotActivityLink(chats: chats, bot: agent)
                        NavigationLink("Tools") {
                            HubToolsScreen(chats: chats, agent: agent, kind: .connection, imageGeneration: $draft.imageGeneration)
                        }
                        if chats.offersComputers {
                            NavigationLink("Computers") { HubToolsScreen(chats: chats, agent: agent, kind: .computer) }
                        }
                        if chats.offersBrowsers {
                            NavigationLink("Browsers") { HubToolsScreen(chats: chats, agent: agent, kind: .browser) }
                        }
                    }
                    // Someone's own Mac is only theirs; its bots are shared through the Hubs it joined.
                    if chats.pairing.status?.canShareBots == true {
                        Section {
                            NavigationLink { BotSharingScreen(chats: chats, agent: agent) } label: {
                                LabeledContent("Sharing", value: Self.sharing((chats.agent(agent.id)?.sharedWith ?? agent.sharedWith).count))
                            }
                        }
                    } else if let summary = BotSharingSummary(hubSharing, people: { $0.sharedWith.count }) {
                        Section {
                            NavigationLink {
                                if let hub = summary.direct {
                                    BotSharingScreen(chats: chats, agent: agent, hub: hub.id)
                                } else {
                                    List(hubSharing) { hub in
                                        NavigationLink { BotSharingScreen(chats: chats, agent: agent, hub: hub.id) } label: {
                                            LabeledContent(hub.name, value: Self.sharing(hub.sharedWith.count))
                                        }
                                    }
                                    .navigationTitle("Sharing")
                                    .task { hubSharing = await chats.hubSharing(agent) }
                                }
                            } label: {
                                LabeledContent("Sharing", value: Self.sharing(summary.count))
                            }
                        }
                    }
                    Section {
                        NavigationLink("Background") { BackgroundEditor(chats: chats, thread: .bot(agent)) }
                    }
                    Section {
                        Button("Organize") { run(thenClose: true) { try await chats.organize(agent) } }
                            .disabled(chats.agent(agent.id)?.phase != .ready)
                    }
                    .disabled(saving)
                    // Kept out of the way, as people should rarely need them: Kick only for a failed bot.
                    Section {
                        if chats.agent(agent.id)?.phase == .failed {
                            Button("Kick") { run { kickConfirmation = try await chats.kick(agent) } }
                        }
                        Button("New Session") { confirmingNewSession = true }
                    }
                    .disabled(saving)
                    Section {
                        Button("Delete Bot", role: .destructive) { confirmingDelete = true }
                            .disabled(saving)
                    }
                }
            }
            .editingForm()
            .navigationDestination(isPresented: $editingPicture) { BotPictureEditor(draft: $draft) }
            .confirmationDialog("Delete \(agent?.draft.name ?? "")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("The bot and its conversation are deleted from the Hub for all your devices.")
            }
            .alert("Start a new session for \(agent?.draft.name ?? "")?", isPresented: $confirmingNewSession) {
                Button("New Session") { run(thenClose: true) { if let agent { try await chats.startNewSession(agent) } } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(agent?.draft.name ?? "") will start with a fresh context. Its workspace, memory and messages are kept.")
            }
            .alert(kickConfirmation?.title ?? "Recover Bot", isPresented: Binding(
                get: { kickConfirmation != nil }, set: { if !$0 { kickConfirmation = nil } }
            ), presenting: kickConfirmation) { confirmation in
                Button(confirmation.confirmTitle) { run(thenClose: true) { if let agent { try await chats.confirmKick(confirmation, for: agent) } } }
                if confirmation.offersNewSession {
                    Button("New Session") { run(thenClose: true) { if let agent { try await chats.startNewSession(agent) } } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancelled = true; dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button(agent == nil ? "Create" : "Save", action: save)
                            .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty || draft.provider.isEmpty
                                      || (harness.wrappedValue?.restrictsModels == true && draft.model == nil))
                    }
                }
            }
            .task(id: CurrentHub.name(of: chats.pairing)) {
                if chats.pairing.status == nil { await chats.pairing.refresh(quietly: true) }
                // A new bot can start on any Hub, so the harness list shows what each lends.
                if agent == nil {
                    for hub in hubs where hub.pairing.status == nil { await hub.pairing.refresh(quietly: true) }
                }
            }
            // A new bot starts with a generated name and, until a picture is chosen, a face that suits its name.
            .onChange(of: draft.name) {
                if agent == nil { face.follow(name: draft.name, picture: &draft.avatarImageData, isWorn: LinkPicture.shown(by: chats.agents)) }
            }
            // Again on coming back from a Hub's sharing, so its count follows.
            .onAppear {
                if agent == nil, !named {
                    named = true
                    if draft.name.isEmpty { draft.name = BotNameGenerator.random(style: .real, avoiding: chats.agents.map(\.draft.name)) }
                    face.follow(name: draft.name, picture: &draft.avatarImageData, isWorn: LinkPicture.shown(by: chats.agents))
                }
                guard let agent else { return }
                Task { hubSharing = await chats.hubSharing(agent) }
            }
        }
    }

    private static func sharing(_ count: Int) -> String { count == 0 ? "None" : count == 1 ? "1 Person" : "\(count) People" }

    /// Asks the Hub for something, showing what went wrong in the editor.
    private func run(thenClose: Bool = false, _ request: @escaping () async throws -> Void) {
        saving = true
        problem = nil
        Task {
            defer { saving = false }
            do {
                try await request()
                if thenClose { dismiss() }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func delete() {
        guard let agent else { return }
        saving = true
        problem = nil
        Task {
            defer { saving = false }
            do {
                try await chats.delete(agent)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespaces)
        saving = true
        problem = nil
        Task { [chats, draft] in
            defer { saving = false }
            do {
                if var agent {
                    agent.draft = draft
                    try await chats.update(agent)
                } else {
                    let bot = try await chats.create(draft)
                    // The greeting can arrive after the chat opens.
                    Task { try? await chats.introduce(in: bot.conversationID) }
                    guard !cancelled else { return }
                    created(chats, bot)
                }
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// The editor for a bot or a group.
struct ThreadEditor: View {
    let chats: HubChats
    let thread: HubThread
    var restoredDraft: LinkGroupDraft?

    var body: some View {
        switch thread {
        case .bot(let bot) where bot.owner != nil: SharedBotBackground(chats: chats, thread: thread)
        case .bot(let bot): AgentEditor(chats: chats, agent: bot)
        case .group(let group): GroupEditor(chats: chats, group: group, restoredDraft: restoredDraft)
        }
    }
}

/// All someone a bot is shared with sets of it: their own conversation's background.
private struct SharedBotBackground: View {
    let chats: HubChats
    let thread: HubThread
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BackgroundEditor(chats: chats, thread: thread)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
                }
        }
    }
}

/// Makes a group of bots on the Hub, or edits one: its name, description and bots.
struct GroupEditor: View {
    /// The Hub the group is on, or is made on. Its bots are the ones to choose from.
    @State private var chats: HubChats
    /// Nil makes a new group.
    let group: LinkGroup?
    /// The Hubs a new group can be made on.
    private let hubs: [HubChats]
    /// Told of a new group once the Hub has made it.
    private let created: (HubChats, LinkGroup) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LinkGroupDraft
    @State private var archive: GroupArchiveChoice
    @State private var saving = false
    @State private var cancelled = false
    @State private var confirmingDelete = false
    @State private var problem: String?
    /// The group's bots as the sheet opened, listed first; ticking one leaves every row where it is.
    @State private var listedFirst: Set<UUID>
    /// The space shown in the title menu, whose bots come next.
    @AppStorage("space") private var space = ""
    private let spaceList = SpaceList.phone

    @Environment(\.openThread) private var opener
    @State private var profile: LinkBot?

    init(chats: HubChats, group: LinkGroup?, hubs: [HubChats] = [], restoredDraft: LinkGroupDraft? = nil, created: @escaping (HubChats, LinkGroup) -> Void = { _, _ in }) {
        _chats = State(initialValue: chats)
        self.group = group
        self.hubs = hubs
        self.created = created
        _archive = State(initialValue: GroupArchiveChoice(group?.archiveAt, restoring: restoredDraft?.archiveSchedule))
        _draft = State(initialValue: restoredDraft ?? group?.draft ?? LinkGroupDraft(name: "", botIDs: []))
        _listedFirst = State(initialValue: Set(group?.draft.botIDs ?? []))
    }

    /// A group is all one Hub's bots, so choosing another Hub clears the choice.
    private var hub: Binding<String> {
        Binding {
            CurrentHub.name(of: chats.pairing)
        } set: { name in
            guard let hub = hubs.first(where: { CurrentHub.name(of: $0.pairing) == name }), hub !== chats else { return }
            chats = hub
            if !hub.schedulesGroupArchive { archive = GroupArchiveChoice() }
            draft.botIDs = []
        }
    }

    /// Archived bots stay members until removed, but are never added.
    private var bots: [LinkBot] {
        let bots = chats.agents.filter { $0.owner == nil && ($0.archivedAt == nil || draft.botIDs.contains($0.id)) }
        let spaces = HubChats.spaces(space, of: hubs.isEmpty ? [chats] : hubs, custom: spaceList.spaces)
        return Self.ordered(bots, members: listedFirst, lead: group?.draft.leadID,
                            inSpace: Self.inSpace(spaces, hub: CurrentHub.space(of: chats.pairing)))
    }

    /// The group's lead as the sheet opened, then its other bots, so one is removed without hunting, then those in the
    /// space shown, then the rest, each by name.
    static func ordered(_ bots: [LinkBot], members: Set<UUID>, lead: UUID? = nil, inSpace: (LinkBot) -> Bool) -> [LinkBot] {
        func tier(_ bot: LinkBot) -> Int { bot.id == lead ? -1 : members.contains(bot.id) ? 0 : inSpace(bot) ? 1 : 2 }
        return bots.sorted { lhs, rhs in
            tier(lhs) != tier(rhs) ? tier(lhs) < tier(rhs)
                : lhs.draft.name.localizedStandardCompare(rhs.draft.name) == .orderedAscending
        }
    }

    /// Whether the space shown holds a bot on the Hub keyed `hub`: All, and that Hub's own space, hold them all.
    static func inSpace(_ spaces: Spaces, hub: String) -> (LinkBot) -> Bool {
        guard let members = spaces.phoneMembers else {
            let holdsAll = spaces.shown == .all || spaces.shown == .hub(hub)
            return { _ in holdsAll }
        }
        return { members.contains(CustomSpace.Member(hub: hub, id: $0.conversationID)) }
    }

    private var currentGroup: LinkGroup? {
        group.flatMap { chats.thread($0.id)?.group } ?? group
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                    TextField("Description", text: $draft.publicDescription, axis: .vertical)
                        .lineLimit(2...4)
                }
                if group == nil, hubs.count > 1 {
                    Section {
                        Picker("Hub", selection: hub) {
                            ForEach(hubs, id: \.pairing.directory) { hub in
                                Text(hub.pairing.hubName).tag(CurrentHub.name(of: hub.pairing))
                            }
                        }
                    }
                }
                if chats.canScheduleArchive(currentGroup) {
                    Section {
                        GroupArchivePicker(choice: $archive)
                    } footer: {
                        if let date = currentGroup?.archiveAt, archive.schedule == nil {
                            Text(GroupArchiveChoice.detail(date))
                        }
                    }
                    .onChange(of: currentGroup?.archiveAt) { _, date in
                        if archive.schedule == nil { archive = GroupArchiveChoice(date) }
                    }
                }
                Section("Members") {
                    if bots.isEmpty, hosted.isEmpty {
                        Text("No Bots").foregroundStyle(.secondary)
                    }
                    let origins = origins
                    ForEach(bots) { bot in
                        let detail = [origins[bot.id].map { "On \($0)" }, bot.about.isEmpty ? nil : bot.about].compactMap { $0 }
                        row(bot.id, draft: bot.draft, detail: detail.isEmpty ? nil : detail.joined(separator: " · "))
                    }
                    // The user's bots their Mac runs take part from there, and answer only while it is connected.
                    ForEach(hosted) { member in
                        let mac = member.deviceName.isEmpty ? "your Mac" : member.deviceName
                        row(member.id, draft: member.draft,
                            detail: member.available ? origins[member.id].map { "On \($0)" } : "Offline: \(mac) is not connected")
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red) }
                }
                if let group {
                    Section {
                        NavigationLink("Background") { BackgroundEditor(chats: chats, thread: .group(group)) }
                    }
                    Section {
                        Button("Delete Group", role: .destructive) { confirmingDelete = true }
                            .disabled(saving)
                    }
                }
            }
            .editingForm()
            .navigationTitle(group == nil ? "New Group" : "Group Info")
            .modifier(AgentProfileSheet(chats: chats, profile: $profile, open: { id in
                guard let group, let opener else { return }
                dismiss()
                var pending = draft
                pending.archiveSchedule = archive.schedule
                if id != group.id || pending != group.draft {
                    let origin = ChatLink(hub: CurrentHub.name(of: chats.pairing), thread: group.id)
                    opener.fromSheet(chats, id, .members(origin, pending == group.draft ? nil : pending))
                } else {
                    opener.open(chats, id)
                }
            }))
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete \(group?.draft.name ?? "")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("The group and its messages are deleted from the Hub for all your devices. Its bots stay.")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancelled = true; dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button(group == nil ? "Create" : "Save", action: save)
                            .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty || members.isEmpty)
                    }
                }
            }
        }
    }

    /// The chosen bots still on the Hub; one deleted meanwhile is left out.
    private var members: [UUID] { draft.botIDs.filter { chats.agent($0) != nil || chats.hostedMember($0) != nil } }

    /// Where each bot offered runs, the Hub or one of the user's Macs, named only when they run in more than one place.
    private var origins: [UUID: String] {
        var places = Dictionary(bots.map { ($0.id, chats.pairing.hubName) }) { first, _ in first }
        for member in hosted { places[member.id] = member.deviceName.isEmpty ? "your Mac" : member.deviceName }
        return BotOrigins.labels(places)
    }

    /// The user's bots their devices run that the Hub keeps: those in the group, then those that may join it.
    private var hosted: [LinkHostedMember] {
        let inGroup = group?.hostedMembers ?? []
        return inGroup + chats.hostedMembers.filter { member in !inGroup.contains { $0.id == member.id } }
    }

    /// A bot to tick, and to make lead once ticked.
    private func row(_ id: UUID, draft bot: LinkBotDraft, detail: String?) -> some View {
        let chosen = draft.botIDs.contains(id), leads = draft.leadID == id
        let picture = AgentAvatar(draft: bot, size: 32)
                    .overlay(alignment: .bottomTrailing) {
                        // As in Noodle's Group Info: the lead hears your messages first.
                        if leads {
                            Image(systemName: "star.circle.fill")
                                .font(.system(size: 15))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .offset(x: 5, y: 4)
                                .accessibilityHidden(true)
                        }
                    }
        return HStack(spacing: 12) {
            if group != nil, let member = chats.agent(id) ?? chats.hostedBot(id) {
                Button { profile = member } label: { picture.frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("Show profile for \(bot.name)")
            } else {
                picture
            }
            Button {
                if chosen {
                    draft.botIDs.removeAll { $0 == id }
                    if leads { draft.leadID = nil }
                } else {
                    draft.botIDs.append(id)
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bot.name).foregroundStyle(.primary)
                        if let detail {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    if chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
            }
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityValue(leads ? "Lead" : "")
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if chosen {
                if leads {
                    Button("Remove as Lead", systemImage: "star.slash") { draft.leadID = nil }
                } else {
                    Button("Make Lead", systemImage: "star") { draft.leadID = id }
                }
            }
        }
    }

    private func delete() {
        guard let group else { return }
        saving = true
        problem = nil
        Task {
            defer { saving = false }
            do {
                try await chats.deleteGroup(group)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespaces)
        draft.botIDs = members
        draft.archiveSchedule = archive.schedule
        if let lead = draft.leadID, !members.contains(lead) { draft.leadID = nil }
        saving = true
        problem = nil
        Task { [chats, draft] in
            defer { saving = false }
            do {
                if var group {
                    group.draft = draft
                    try await chats.updateGroup(group)
                } else {
                    let group = try await chats.createGroup(draft)
                    guard !cancelled else { return }
                    created(chats, group)
                }
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

extension LinkHarness {
    /// One line for the chosen harness: the provider, then the profile when it is not the harness's own login.
    var chosenName: String {
        profileName.map { "\(providerName) · \($0)" } ?? providerName
    }
}

/// The harnesses one Hub lends, which the bot editor lists under the Hub's name, as the Mac does.
struct HubHarnesses: Equatable {
    /// The Hub, as `CurrentHub.name(of:)` names it.
    let hub: String
    let name: String
    var harnesses: [LinkHarness]

    /// The line below each harness: its profile once any harness here has one, Default for a harness's own login.
    var profiles: [String?] { LinkHarness.profileLabels(harnesses) }

    /// What the bot editor offers. A new bot can start on any Hub that lends a harness; one already made keeps
    /// to its own Hub, since its workspace and history stay there, and keeps its harness if the plan no longer lends it.
    static func choices(_ hubs: [HubHarnesses], botOn hub: String, existing draft: LinkBotDraft?) -> [HubHarnesses] {
        guard let draft else { return hubs.filter { !$0.harnesses.isEmpty } }
        guard var own = hubs.first(where: { $0.hub == hub }) else { return [] }
        if !own.harnesses.contains(where: { $0.provider == draft.provider && $0.profile == draft.profile }) {
            // Named as the Hub names it, when it still lends the harness under another profile.
            let name = own.harnesses.first { $0.provider == draft.provider }?.providerName ?? draft.provider
            own.harnesses.insert(LinkHarness(provider: draft.provider, providerName: name,
                                             profile: draft.profile, profileName: nil), at: 0)
        }
        return [own]
    }
}

/// The bot editor's harnesses, under the Hub that lends each, with each harness's profile below it once any has one.
private struct HarnessList: View {
    let choices: [HubHarnesses]
    /// The Hub the bot is on, or is made on.
    let hub: String
    let chosen: LinkHarness?
    let choose: (String, LinkHarness) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(choices, id: \.hub) { section in
                let profiles = section.profiles
                Section(section.name) {
                    ForEach(Array(section.harnesses.enumerated()), id: \.element) { index, harness in
                        let selected = section.hub == hub && harness == chosen
                        Button {
                            choose(section.hub, harness)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(harness.providerName).foregroundStyle(.primary)
                                    if let profile = profiles[index] {
                                        Text(profile).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .navigationTitle("Harness")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A bot's picture, or a group's: its first bots together, as Noodle on the Mac shows a group.
struct ThreadAvatar: View {
    let chats: HubChats
    let thread: HubThread
    let size: CGFloat

    /// A suspended bot is grayed, as a stopped one is, while it does not finish a turn.
    private func shownPhase(of bot: LinkBot) -> LinkBotPhase? {
        let phase = chats.phase(of: bot)
        return chats.isSuspended(bot) && phase != .working ? .offline : phase
    }

    var body: some View {
        switch thread {
        case .bot(let bot):
            AgentAvatar(face: BotFace(bot), size: size, phase: shownPhase(of: bot))
        case .group(let group):
            let active = chats.activeMembers(of: group)
            let members = active.isEmpty ? chats.members(of: group) : active
            GroupAvatar(faces: members.map(BotFace.init), size: size, phase: GroupAvatar.phase(of: members.map(shownPhase(of:))),
                        grayFaces: Set(members.filter { chats.isSuspended($0) }.map(\.id)))
        }
    }
}

/// The spaces the person made, to put in order, rename and delete.
struct SpaceEditor: View {
    /// A joined Hub's space, which can only be moved.
    struct Hub: Identifiable {
        let key: String
        let name: String
        var id: String { key }
    }

    let list: SpaceList
    /// In the person's order; with one, there is nothing to put in order.
    let hubs: [Hub]
    let moveHubs: (IndexSet, Int) -> Void
    let change: (() throws -> Void) -> Void
    @Environment(\.dismiss) private var dismiss
    /// The space a swipe or Delete asks about before deleting it.
    @State private var deleting: CustomSpace?

    var body: some View {
        NavigationStack {
            List {
                // All stays first, so it is not listed.
                if hubs.count > 1 {
                    Section {
                        ForEach(hubs) { Text($0.name) }
                            .onMove(perform: moveHubs)
                    }
                }
                Section {
                    ForEach(list.spaces) { space in
                        SpaceEditorRow(space: space) { name in change { try list.rename(space.id, to: name) } }
                    }
                    .onMove { source, destination in change { try list.move(fromOffsets: source, toOffset: destination) } }
                    .onDelete { deleting = Self.asked($0, in: list.spaces) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Spaces")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .onChange(of: list.spaces.isEmpty) { _, isEmpty in
            if isEmpty, hubs.count < 2 { dismiss() }
        }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { space in
            Button("Delete", role: .destructive) { change { try list.delete(space.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only the space is deleted. Its bots and groups stay in All.")
        }
    }

    /// The one space a swipe or Delete asks about; nothing is deleted until the person confirms.
    static func asked(_ offsets: IndexSet, in spaces: [CustomSpace]) -> CustomSpace? {
        offsets.first.flatMap { spaces.indices.contains($0) ? spaces[$0] : nil }
    }
}

private struct SpaceEditorRow: View {
    let space: CustomSpace
    let rename: (String) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $name)
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(save)
            .onAppear { name = space.name }
            .onChange(of: space.name) { _, renamed in if !focused { name = renamed } }
            .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
            .onDisappear(perform: save)
    }

    /// An empty name puts the old one back.
    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return name = space.name }
        if trimmed != space.name { rename(trimmed) }
    }
}
