// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// A device's side of the link: the Hub it joined, and what that Hub last said it lends.
@MainActor @Observable public final class HubPairing: Identifiable {
    /// The private share last sent that the Hub has not confirmed: what was in it, as a hash, and its message.
    @ObservationIgnored var unansweredShare: (content: Int, messageID: UUID)?

    public typealias NoodletChange = (path: String?, personal: Bool?, pageID: UUID?)
    @ObservationIgnored private var notices: [UUID: (id: UUID, excluding: UUID?, sink: AsyncStream<NoodletChange>.Continuation)] = [:]

    /// Each running copy gets its own stream. A nil path asks it to refresh both stores.
    public func noodletChanges(for id: UUID, excluding: UUID? = nil) -> AsyncStream<NoodletChange> {
        let key = UUID()
        let (stream, sink) = AsyncStream<NoodletChange>.makeStream(bufferingPolicy: .bufferingNewest(64))
        sink.onTermination = { [weak self] _ in Task { @MainActor in self?.notices[key] = nil } }
        notices[key] = (id, excluding, sink)
        return stream
    }

    public func noodletDataChanged(_ id: UUID, path: String, personal: Bool, pageID: UUID? = nil) {
        for notice in notices.values where notice.id == id {
            if let pageID, notice.excluding == pageID { continue }
            let change: NoodletChange = path.isEmpty ? (nil, nil, nil) : (path, personal, pageID)
            if case .dropped = notice.sink.yield(change) { notice.sink.yield((nil, nil, nil)) }
        }
    }

    public func refreshOpenNoodlets() {
        for notice in notices.values { notice.sink.yield((nil, nil, nil)) }
    }

    @ObservationIgnored private var pathRevision = 0
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var openings: [UUID: HubOpening] = [:]
    @ObservationIgnored private var waiting: Set<UUID> = []
    @ObservationIgnored private var returning: Task<Void, Never>?
    @ObservationIgnored private var trial: Task<Void, Never>?
    @ObservationIgnored private var retryAfter = ContinuousClock.now
    @ObservationIgnored var slowAnswer: Duration = .seconds(3)
    @ObservationIgnored private var followers: [UUID: Task<Bool, Never>] = [:]
    @ObservationIgnored private var checkIn: Task<Void, Never>?

    /// Saved when joining; enough to reach and trust the Hub again.
    public struct Hub: Codable, Equatable, Sendable {
        public var name: String
        public var key: LinkPublicKey
        public var endpoints: [LinkEndpoint]
        public var userName: String
        /// Addresses this device adds for the Hub, such as loopback for a Hub on the same computer, which the
        /// Hub never hands out. Kept when the Hub's own addresses change, and tried along with them.
        public var deviceEndpoints: [LinkEndpoint] = []

        var reachableEndpoints: [LinkEndpoint] {
            deviceEndpoints + endpoints.filter { !deviceEndpoints.contains($0) }
        }
    }

    public let routeHistory = HubRouteHistory()
    public private(set) var hub: Hub?
    /// What the Hub last said it lends, kept across launches so it shows before the Hub answers again.
    public private(set) var status: LinkStatus?
    /// This user's picture, its image filled in once this device has it. Nil shows their initials.
    public private(set) var avatar: LinkAvatar?
    /// The address that answered last.
    public private(set) var endpoint: LinkEndpoint?
    public private(set) var error: String?
    /// Whether `error` is no address of the Hub answering.
    public private(set) var isUnreachable = false
    public private(set) var isWorking = false
    /// Where this pairing keeps its key and what it knows of the Hub.
    @ObservationIgnored public let directory: URL
    @ObservationIgnored private let deviceName: String

    @ObservationIgnored private let lookup: HubAddressLookup
    /// Windows supplies AtomicFile.write so a process started during a save cannot inherit
    /// the temporary file and block its rename. The same writer also saves the address reader.
    @ObservationIgnored private let write: (Data, URL) throws -> Void

    public init(directory: URL, deviceName: String, addressTransport: any LinkPushTransport = LinkPushHTTPS(),
                save: ((Data, URL) throws -> Void)? = nil) {
        write = save ?? { try $0.write(to: $1, options: .atomic) }
        lookup = HubAddressLookup(directory: directory, transport: addressTransport, save: save)
        self.directory = directory
        self.deviceName = deviceName
        hub = try? JSONDecoder().decode(Hub.self, from: Data(contentsOf: hubURL))
        if hub != nil { status = try? LinkProtocol.decoder.decode(LinkStatus.self, from: Data(contentsOf: statusURL)) }
        avatar = keptAvatar
    }

    public var keyFingerprint: String? { try? identity().publicKey.fingerprint }

    /// Pairs with the Hub the invitation names, over the same connection every later request uses.
    /// `deviceEndpoints` are this device's own addresses for the Hub, tried along with the Hub's and kept (see `Hub.deviceEndpoints`);
    /// nil keeps those of a Hub joined again.
    public func join(_ invitationText: String, deviceEndpoints: [LinkEndpoint]? = nil, now: Date = Date()) async {
        await perform {
            let invitation = try LinkInvitation(text: invitationText)
            guard invitation.expires > now else { throw LinkError("This invitation has expired. Ask for a new one.") }
            let device = try self.identity()
            let join = try invitation.joinIdentity(peerTrust: device.peerTrust)
            let enroll = LinkRequest.enroll(deviceKey: device.publicKey, proof: try device.joinProof(for: join.publicKey),
                                            deviceName: self.deviceName)
            let local = deviceEndpoints ?? (self.hub?.key == invitation.hubKey ? self.hub?.deviceEndpoints : nil) ?? []
            let endpoints = local + invitation.endpoints.filter { !local.contains($0) }
            let status = try await self.exchange(enroll, as: join, key: invitation.hubKey, endpoints: endpoints)
            try self.save(Hub(name: status.hubName, key: invitation.hubKey, endpoints: status.endpoints, userName: status.userName,
                              deviceEndpoints: local))
            self.remember(status)
            self.lookup.forget()
            await self.prepareLookup()
        }
    }

    /// Sets this device's own addresses for the joined Hub; see `Hub.deviceEndpoints`.
    public func setDeviceEndpoints(_ endpoints: [LinkEndpoint]) throws {
        guard var hub else { return }
        hub.deviceEndpoints = endpoints
        try save(hub)
        // A connection kept to an address no longer listed would otherwise go on carrying requests.
        networkChanged()
    }

    /// Asks the paired Hub what it lends now. A quiet check leaves `isWorking` alone.
    public func refresh(quietly: Bool = false) async {
        await refresh(quietly: quietly, changedPath: false)
    }

    private func refresh(quietly: Bool, changedPath: Bool) async {
        guard let hub else { return }
        let revision = pathRevision
        await perform(quietly: quietly, changedPath: changedPath) {
            let status: LinkStatus
            do {
                status = try await self.exchange(.status, as: try self.identity(), key: hub.key, endpoints: hub.reachableEndpoints)
            } catch {
                guard revision == self.pathRevision, !Task.isCancelled else { throw CancellationError() }
                throw error
            }
            guard revision == self.pathRevision, !Task.isCancelled else { throw CancellationError() }
            // Left or joined another Hub while this was in flight.
            guard self.hub?.key == hub.key else { return }
            // Only the Hub's own addresses change: what this device added stays, as set now.
            try self.save(Hub(name: status.hubName, key: hub.key, endpoints: status.endpoints, userName: status.userName,
                              deviceEndpoints: self.hub?.deviceEndpoints ?? hub.deviceEndpoints))
            self.remember(status)
            await self.prepareLookup()
            if let me = self.me {
                await self.fetchPictures([me])
                self.avatar = self.keptAvatar
            }
        }
    }

    /// Changes this user's picture on the Hub, or with nil shows their initials.
    public func setAvatar(_ avatar: LinkAvatar?) async throws {
        guard case .status(let status) = try await request(.setAvatar(avatar?.leavingOutKnownImage)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        if let me = Me(status), let image = avatar?.image, status.avatar?.imageDigest == LinkPicture.digest(image) {
            keep(image, for: me)
        }
        remember(status)
    }

    /// Sets how this user's groups that keep the default notify them, for all their devices. It shows at once,
    /// and goes back when the Hub refuses.
    public func setGroupNotifications(_ level: LinkNotifications) async throws {
        let before = status?.groupNotifications
        groupNotificationsChanged(to: level)
        do {
            guard case .status(let status) = try await request(.setGroupNotifications(level)) else {
                throw LinkError("The Hub sent an unexpected answer.")
            }
            remember(status)
        } catch {
            if var status { status.groupNotifications = before; remember(status) }
            throw error
        }
    }

    /// This user changed how their groups notify them, on this device or another.
    public func groupNotificationsChanged(to level: LinkNotifications) {
        guard var status, status.groupNotifications != level else { return }
        status.groupNotifications = level
        remember(status)
    }

    /// The other people on the Hub, with the pictures this device keeps of them.
    public func people() async throws -> [LinkPerson] {
        guard case .people(let people) = try await request(.people) else { throw LinkError("The Hub sent an unexpected answer.") }
        await fetchPictures(people)
        return keptPictures(people)
    }

    /// This user, whose picture is kept apart from other people's, as each list forgets what it no longer shows.
    private struct Me: LinkPictured {
        static let pictureFolder = "Me"
        var person: LinkPerson
        var pictureOwner: LinkPictureOwner { person.pictureOwner }
        var picture: Data? {
            get { person.picture }
            set { person.picture = newValue }
        }
        var pictureDigest: String? {
            get { person.pictureDigest }
            set { person.pictureDigest = newValue }
        }

        init?(_ status: LinkStatus?) {
            guard let status, let id = status.userID else { return nil }
            person = LinkPerson(id: id, name: status.userName, avatar: status.avatar)
        }
    }

    private var me: Me? { Me(status) }

    private var keptAvatar: LinkAvatar? {
        guard let me else { return status?.avatar }
        return keptPictures([me]).first?.person.avatar
    }

    public static let checkInInterval: Duration = .seconds(60)

    /// The addresses this device may reach Hubs at, as whoever manages the device decides. Joining,
    /// every request and stream, and leaving use only the addresses it allows, so the check can't be
    /// gone around; a Hub with none of its addresses allowed is refused with `refusal`.
    public static var allowsEndpoint: (LinkEndpoint) -> Bool = { _ in true }
    public static var refusal = "This Noodle Hub isn't allowed on this device."

    static func allowed(_ endpoints: [LinkEndpoint]) throws -> [LinkEndpoint] {
        let allowed = endpoints.filter(allowsEndpoint)
        guard !allowed.isEmpty || endpoints.isEmpty else { throw LinkError(refusal) }
        return allowed
    }

    /// A change to an external interface leaves a local connection alone.
    func pathChanged() {
        if let hub, let identity = try? identity(),
           let current = LinkSessions.current(device: identity.publicKey, hub: hub.key),
           current.host.lowercased() == "localhost" || LinkInterfaceAddress(interface: "", address: current.host).isLoopback {
            resume()
            return
        }
        networkChanged()
    }

    /// Stop using the old route immediately, including attempts still racing and waits between tries.
    /// Do not interrupt live calls or repeat a request on the person's behalf.
    public func networkChanged() {
        guard hub != nil else { return }
        returning?.cancel()
        trial?.cancel()
        retryAfter = .now
        for opening in openings.values { opening.invalidate() }
        pathRevision &+= 1
        reconnect()
        for task in followers.values { task.cancel() }
        checkIn?.cancel()
        checkIn = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.refresh(quietly: true, changedPath: true)
        }
    }

    /// Follows a Hub's event stream, with an interruptible retry delay. The listener says whether
    /// the Hub took the stream on. A change while listening skips the delay altogether.
    public func follow(backoff: HubBackoff = HubBackoff(),
                       pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                       listen: @escaping @MainActor () async -> Bool) async {
        var backoff = backoff
        let id = UUID()
        defer { followers.removeValue(forKey: id) }
        while !Task.isCancelled, hub != nil {
            let revision = pathRevision
            let attempt = Task { @MainActor in
                guard !Task.isCancelled else { return false }
                return await listen()
            }
            followers[id] = attempt
            let opened = await withTaskCancellationHandler { await attempt.value } onCancel: { attempt.cancel() }
            guard !Task.isCancelled, hub != nil else { break }
            if opened || revision != pathRevision { backoff.reset() }
            if revision != pathRevision { continue }
            // A refused subscription does not invalidate a concurrent check-in on the same path.
            if let hub, let identity = try? identity() {
                LinkSessions.drop(device: identity.publicKey, hub: hub.key, invalidatePending: false)
            }
            let delay = backoff.next()
            let wait = Task {
                try? await pause(delay)
                return false
            }
            waiting.insert(id)
            followers[id] = wait
            await withTaskCancellationHandler { _ = await wait.value } onCancel: { wait.cancel() }
            waiting.remove(id)
            if revision != pathRevision { backoff.reset() }
        }
    }

    /// Checks in with the Hub until cancelled, which is how the Hub knows this device is connected.
    public func stayConnected() async {
        while !Task.isCancelled {
            await refresh(quietly: true)
            try? await Task.sleep(for: Self.checkInInterval)
        }
    }

    /// Forgets the Hub at once, keeping only what telling it takes until `sendLeave` has.
    public func leave() {
        for notice in notices.values { notice.sink.finish() }
        notices.removeAll()
        returning?.cancel()
        for opening in openings.values { opening.invalidate() }
        trial?.cancel()
        lookup.forget()
        routeHistory.clear()
        pathRevision &+= 1
        for task in followers.values { task.cancel() }
        checkIn?.cancel()
        reconnect()
        if let hub { try? write(JSONEncoder().encode(hub), leavingURL) }
        try? FileManager.default.removeItem(at: hubURL)
        try? FileManager.default.removeItem(at: statusURL)
        hub = nil
        status = nil
        avatar = nil
        endpoint = nil
        error = nil
        isUnreachable = false
    }

    /// Whether a device that left the Hub from this folder has yet to tell it.
    public static func isLeaving(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(leavingName).path)
    }

    /// Tells the Hub this device left, from the folder it kept; true once the Hub answered, whatever
    /// it said: a Hub that already forgot the device, or one too old to know the request, will not
    /// answer differently later.
    public static func sendLeave(from folder: URL) async -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(leavingName)),
              let hub = try? JSONDecoder().decode(Hub.self, from: data),
              let identity = try? LinkIdentity.loadOrCreate(at: folder.appendingPathComponent(keyName)),
              let request = try? LinkProtocol.encode(.leave) else { return true }
        do {
            _ = try await LinkClient.exchange(request, identity: identity, hubKey: hub.key, endpoints: try allowed(hub.reachableEndpoints))
            return true
        } catch {
            return false
        }
    }

    private func perform(quietly: Bool = false, changedPath: Bool = false, _ body: () async throws -> Void) async {
        guard !isWorking || changedPath else { return }
        if !quietly { isWorking = true }
        defer { if !quietly { isWorking = false } }
        do {
            try await body()
            error = nil
            isUnreachable = false
        } catch is CancellationError {
            // Given up on, which says nothing about the Hub.
        } catch {
            self.error = error.localizedDescription
            isUnreachable = (error as? LinkError)?.isUnreachable == true
        }
    }

    /// Sends any request to the joined Hub, as this device.
    public func request(_ request: LinkRequest) async throws -> LinkResponse {
        let response = try await response(to: request)
        if case .failure(let message) = response { throw LinkError(message) }
        return response
    }

    /// Preserve an explicit refusal so a persistent sender can distinguish it from no reply.
    public func response(to request: LinkRequest) async throws -> LinkResponse {
        guard let hub else { throw LinkError("This Mac has not joined a Noodle Hub.") }
        return try await send(request, as: try identity(), key: hub.key, endpoints: hub.reachableEndpoints)
    }

    /// How long a sign-in this device started waits for the Hub to send its page.
    public static let signInWait: TimeInterval = 5 * 60
    /// Sign-ins this device started, by connection, until their page arrives or they lapse.
    @ObservationIgnored private var startedSignIns: [UUID: Date] = [:]

    /// Asks the Hub to sign a connection in. The Hub answers by pushing `signInPage`, which
    /// `takeSignInPage` lets open once.
    public func signIn(connectionID: UUID, redirect: URL, now: Date = Date()) async throws {
        // Before asking: the page can arrive before the answer does.
        let earlier = startedSignIns[connectionID], deadline = now.addingTimeInterval(Self.signInWait)
        startedSignIns[connectionID] = deadline
        do {
            _ = try await request(.signIn(connectionID: connectionID, redirect: redirect))
        } catch {
            // A second tap refused as "already signing in" leaves the first one's page able to open.
            if startedSignIns[connectionID] == deadline { startedSignIns[connectionID] = earlier }
            throw error
        }
    }

    /// Whether to open a sign-in page the Hub pushed: only a web page, and only once for a sign-in
    /// this device started, so a Hub cannot open pages, apps or other links on its own.
    public func takeSignInPage(for connectionID: UUID, url: URL, now: Date = Date()) -> Bool {
        guard let deadline = startedSignIns.removeValue(forKey: connectionID), deadline > now else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased())
    }

    /// A one-time invitation for another device of this user, when the Hub lets them pair their own.
    public func invite() async throws -> LinkInvitation {
        guard case .invitation(let invitation) = try await request(.invite) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return invitation
    }

    @ObservationIgnored private var loadingPreviews: [URL: Task<URL?, Error>] = [:]

    /// Views waiting for the same cached thumbnail share one transfer. Its destination includes the conversation, attachment and size.
    public func preview(of attachmentID: UUID, in conversationID: UUID, pixels: Int, savingTo url: URL) async throws -> URL? {
        try await previewTask(of: attachmentID, in: conversationID, pixels: pixels, savingTo: url, request: request).value
    }

    func previewTask(of attachmentID: UUID, in conversationID: UUID, pixels: Int, savingTo url: URL,
                     request: @escaping @MainActor (LinkRequest) async throws -> LinkResponse) -> Task<URL?, Error> {
        if let task = loadingPreviews[url] { return task }
        let task = Task<URL?, Error> {
            defer { loadingPreviews[url] = nil }
            let query = LinkRequest.attachmentPreview(conversationID: conversationID, attachmentID: attachmentID, pixels: pixels)
            guard case .picture(let data) = try await request(query) else { throw LinkError("The Hub sent an unexpected answer.") }
            guard let data else { return nil }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        }
        loadingPreviews[url] = task
        return task
    }

    /// Keeps the newest cached files within the limit. A protected file uses space but stays even if it alone exceeds the limit.
    @discardableResult public nonisolated static func trimCachedFiles(
        _ files: [(url: URL, size: Int64, used: Date, keep: Bool)], over limit: Int64
    ) -> [URL] {
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        guard total > limit else { return [] }
        var dropped: [URL] = []
        for file in files.sorted(by: { $0.used < $1.used }) where total > limit && !file.keep {
            guard (try? FileManager.default.removeItem(at: file.url)) != nil else { continue }
            dropped.append(file.url)
            total -= file.size
        }
        return dropped
    }

    @ObservationIgnored private var downloading: [URL: Task<URL, Error>] = [:]

    /// Opens a file in the client's cache once its download is complete.
    public func cachedFile(_ attachment: LinkAttachment, from conversationID: UUID, savingTo url: URL) async throws -> URL {
        try await cachedFileTask(attachment, from: conversationID, savingTo: url, download: download(_:from:to:)).value
    }

    func cachedFileTask(_ attachment: LinkAttachment, from conversationID: UUID, savingTo url: URL,
                        download: @escaping @MainActor (LinkAttachment, UUID, URL) async throws -> Void) -> Task<URL, Error> {
        if let task = downloading[url] { return task }
        let task = Task<URL, Error> {
            defer { downloading[url] = nil }
            return try await Self.stageFile(at: url) { try await download(attachment, conversationID, $0) }
        }
        downloading[url] = task
        return task
    }

    /// A preview owns its transfer. Cancelling it stops the requests without disturbing anyone
    /// sharing a background download or publishing a partial file.
    public func previewFile(_ attachment: LinkAttachment, from conversationID: UUID, savingTo url: URL,
                            progress: @MainActor (Int) -> Void) async throws -> URL {
        try await Self.stageFile(at: url) { staging in
            try await Self.download(to: staging, byteCount: attachment.byteCount, progress: progress) { offset in
                try await request(.download(conversationID: conversationID, attachmentID: attachment.id, offset: offset))
            }
        }
    }

    static func stageFile(at url: URL, download: (URL) async throws -> Void) async throws -> URL {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try Task.checkCancellation()
        try await download(staging)
        try Task.checkCancellation()
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: staging, to: url)
        }
        return url
    }

    /// Sends a file to one of this user's conversations on the Hub, piece by piece. `progress` hears how many bytes have
    /// arrived after each.
    public func upload(_ file: URL, as attachment: LinkAttachment, to conversationID: UUID,
                       progress: @MainActor (Int) -> Void = { _ in }) async throws {
        try await Self.upload(file, byteCount: attachment.byteCount, progress: progress) { offset, data in
            try await request(.upload(conversationID: conversationID, attachment: attachment, offset: offset, data: data))
        }
    }

    /// Saves one of a conversation's files from the Hub to `destination`.
    public func download(_ attachment: LinkAttachment, from conversationID: UUID, to destination: URL) async throws {
        try await Self.download(to: destination, byteCount: attachment.byteCount) { offset in
            try await request(.download(conversationID: conversationID, attachmentID: attachment.id, offset: offset))
        }
    }

    /// Sends a file for the reply of a bot this device hosts, piece by piece.
    public func upload(_ file: URL, as attachment: LinkAttachment, toHosted conversationID: UUID) async throws {
        try await Self.upload(file, byteCount: attachment.byteCount) { offset, data in
            try await request(.host(.upload(conversationID: conversationID, attachment: attachment, offset: offset, data: data)))
        }
    }

    /// Stopped between pieces when its task is cancelled, once the Hub has answered for the one on its way.
    static func upload(_ file: URL, byteCount: Int, progress: @MainActor (Int) -> Void = { _ in },
                       send: (Int, Data) async throws -> LinkResponse) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = 0
        repeat {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: LinkProtocol.chunkSize) ?? Data()
            guard data.count <= byteCount - offset, !data.isEmpty || byteCount == 0 else {
                throw LinkError("The file size changed during upload. Send the file again.")
            }
            guard case .done = try await send(offset, data) else { throw LinkError("The Hub sent an unexpected answer.") }
            offset += data.count
            await progress(offset)
        } while offset < byteCount
    }

    /// Saves a file someone sent a bot this device hosts to `destination`.
    public func download(_ attachment: LinkAttachment, fromHosted conversationID: UUID, to destination: URL) async throws {
        try await Self.download(to: destination, byteCount: attachment.byteCount) { offset in
            try await request(.host(.download(conversationID: conversationID, attachmentID: attachment.id, offset: offset)))
        }
    }

    /// Sends a picture or video to be a conversation's background on the Hub, piece by piece.
    public func uploadBackground(_ file: URL, to conversationID: UUID) async throws -> LinkBackground {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let byteCount = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        let upload = UUID()
        var offset = 0
        while true {
            let data = try handle.read(upToCount: LinkProtocol.chunkSize) ?? Data()
            let answer = try await request(.uploadBackground(LinkBackgroundPiece(
                conversationID: conversationID, upload: upload, filename: file.lastPathComponent, byteCount: byteCount,
                offset: offset, data: data)))
            offset += data.count
            if case .background(let background) = answer { return background }
            guard case .done = answer, offset < byteCount, !data.isEmpty else { throw LinkError("The Hub sent an unexpected answer.") }
        }
    }

    /// Saves a conversation's background file from the Hub to `destination`: as the Hub keeps it, or its small copy.
    public func downloadBackground(_ media: String, of conversationID: UUID, compact: Bool, to destination: URL) async throws {
        try await Self.download(to: destination, byteCount: nil) {
            try await request(.backgroundMedia(LinkBackgroundFetch(conversationID: conversationID, media: media, compact: compact, offset: $0)))
        }
    }

    /// Where this device keeps the small copies of the Hub's backgrounds, each under its `compactFilename`.
    public var backgroundsFolder: URL { directory.appendingPathComponent("Backgrounds", isDirectory: true) }

    /// Forgets the small copies that none of `backgrounds`, every conversation's, uses any more. The names still used.
    @discardableResult public func forgetBackgrounds(except backgrounds: [LinkBackground]) -> Set<String> {
        let wanted = Set(backgrounds.compactMap(\.compactFilename))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: backgroundsFolder.path)) ?? [] where !wanted.contains(name) {
            try? FileManager.default.removeItem(at: backgroundsFolder.appendingPathComponent(name))
        }
        return wanted
    }

    static func download(to destination: URL, byteCount: Int?, progress: @MainActor (Int) -> Void = { _ in },
                         chunk: (Int) async throws -> LinkResponse) async throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var expected = byteCount
        var offset = 0
        while true {
            try Task.checkCancellation()
            guard case .chunk(let data, let total) = try await chunk(offset) else {
                throw LinkError("The Hub sent an unexpected answer.")
            }
            try Task.checkCancellation()
            // Backgrounds get their size from the first piece. Attachments already have it in their listing.
            guard expected == nil || expected == total, total >= offset, data.count <= total - offset,
                  !data.isEmpty || offset == total else {
                throw LinkError("The downloaded file does not match the size reported by the Hub.")
            }
            expected = total
            try handle.write(contentsOf: data)
            offset += data.count
            progress(offset)
            if offset == total { break }
        }
    }

    /// `items` with the pictures their list left out filled in from those this device keeps.
    public func keptPictures<Item: LinkPictured>(_ items: [Item]) -> [Item] {
        items.map { item in
            guard item.picture == nil, let digest = item.pictureDigest, LinkPicture.isDigest(digest) else { return item }
            var filled = item
            filled.picture = try? Data(contentsOf: picturesURL(Item.self).appendingPathComponent(digest))
            return filled
        }
    }

    /// Fetches the pictures `items`, a whole list, left out that this device does not keep yet,
    /// and forgets those it no longer shows. A picture that cannot be fetched is tried next time.
    public func fetchPictures<Item: LinkPictured>(_ items: [Item]) async {
        let folder = picturesURL(Item.self)
        let wanted = Set(items.compactMap(\.pictureDigest).filter(LinkPicture.isDigest))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !wanted.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        for item in items where item.picture == nil {
            guard let digest = item.pictureDigest, wanted.contains(digest),
                  !FileManager.default.fileExists(atPath: folder.appendingPathComponent(digest).path),
                  case .picture(let data?)? = try? await request(.picture(item.pictureOwner)),
                  LinkPicture.digest(data) == digest else { continue }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appendingPathComponent(digest), options: .atomic)
        }
    }

    private func keep<Item: LinkPictured>(_ picture: Data, for item: Item) {
        let folder = picturesURL(Item.self)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? picture.write(to: folder.appendingPathComponent(LinkPicture.digest(picture)), options: .atomic)
    }

    private func picturesURL<Item: LinkPictured>(_: Item.Type) -> URL {
        directory.appendingPathComponent("Pictures", isDirectory: true).appendingPathComponent(Item.pictureFolder, isDirectory: true)
    }

    /// Opens the stream the joined Hub pushes events down.
    public func subscribe() async throws -> AsyncThrowingStream<LinkEvent, Error> {
        try await stream(.subscribe)
    }

    func setForeground(_ active: Bool) {
        foreground = active
        if !active {
            trial?.cancel()
            returning?.cancel()
        }
    }

    /// Coming back from a brief absence should not tear down an established route.
    public func resume() {
        for id in waiting { followers[id]?.cancel() }
        guard returning == nil, let hub, let identity = try? identity(),
              let old = LinkSessions.current(device: identity.publicKey, hub: hub.key) else { return }
        let revision = pathRevision
        returning = Task {
            defer { returning = nil }
            let alive = await statusOnCurrentConnection(identity, key: hub.key, endpoint: old)
            guard !alive, !Task.isCancelled, pathRevision == revision,
                  LinkSessions.current(device: identity.publicKey, hub: hub.key) == old else { return }
            networkChanged()
        }
    }

    /// A status check on the existing connection only. It must never open a replacement.
    private func statusOnCurrentConnection(_ identity: LinkIdentity, key: LinkPublicKey, endpoint: LinkEndpoint) async -> Bool {
        do {
            _ = try await HubRouteHistory.$current.withValue(routeHistory) {
                try await HubOpening.$existingOnly.withValue(true) {
                    try await LinkClient.exchange(LinkProtocol.encode(LinkRequest.status), identity: identity,
                                                  hubKey: key, endpoints: Self.allowed([endpoint]),
                                                  timeout: .seconds(1), answerWait: .seconds(1))
                }
            }
            return true
        } catch { return false }
    }

    /// A pending answer or overdue keep-alive can trigger one read-only check, never a replay.
    /// Other traffic on the same Hub proves the route is still answering.
    private func watchReply(keepAlive: Bool = false) -> Task<Void, Never>? {
        guard foreground, let hub, hub.reachableEndpoints.count > 1 else { return nil }
        let revision = pathRevision
        let delay = slowAnswer + (keepAlive ? .seconds(LinkLimits.keepAlive) : .zero)
        let start = ContinuousClock.now
        let history = routeHistory
        return Task { [weak self] in
            var deadline = start + delay
            while !Task.isCancelled {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard let self, self.pathRevision == revision else { return }
                let last = history.heardAt
                if last + delay <= .now { self.tryAlternative(to: hub, revision: revision) }
                guard keepAlive else { return }
                deadline = max(last + delay, .now + self.slowAnswer)
            }
        }
    }

    private func tryAlternative(to hub: Hub, revision: Int) {
        guard foreground, trial == nil, ContinuousClock.now >= retryAfter, self.hub == hub,
              let identity = try? identity(),
              let old = LinkSessions.current(device: identity.publicKey, hub: hub.key),
              let candidates = try? Self.allowed(hub.reachableEndpoints.filter { $0 != old }),
              !candidates.isEmpty else { return }
        let last = routeHistory.heardAt
        retryAfter = .now + .seconds(30)
        trial = Task {
            defer { trial = nil }
            let route = HubRouteTrial()
            defer { route.finish(false) }
            do {
                try Task.checkCancellation()
                async let stillAlive = statusOnCurrentConnection(identity, key: hub.key, endpoint: old)
                let (data, endpoint) = try await HubRouteHistory.$current.withValue(routeHistory) {
                    try await HubRouteTrial.$current.withValue(route) {
                        try await LinkClient.exchange(LinkProtocol.encode(LinkRequest.status), identity: identity,
                                                      hubKey: hub.key, endpoints: candidates, timeout: .seconds(4), answerWait: .seconds(4))
                    }
                }
                guard case .status = try LinkProtocol.decodeResponse(data), await !stillAlive,
                      foreground, !Task.isCancelled,
                      revision == pathRevision, self.hub?.key == hub.key, routeHistory.heardAt == last,
                      let allowed = try? Self.allowed(self.hub?.reachableEndpoints ?? []), allowed.contains(endpoint),
                      LinkSessions.current(device: identity.publicKey, hub: hub.key) == old,
                      route.finish(true) else { return }
                routeHistory.heard()
                self.endpoint = endpoint
                pathRevision &+= 1
                for task in followers.values { task.cancel() }
            } catch {
                // A failed alternate leaves both the current streams and the visible error alone.
            }
        }
    }

    /// Sends what comes next on a fresh connection that tries every address of the Hub again, as
    /// after the network changed or the one kept failed. Streams already open on it go on.
    public func reconnect() {
        guard let hub, let identity = try? identity() else { return }
        LinkClient.dropConnection(identity: identity, hubKey: hub.key)
    }

    /// Opens a channel to the Hub for a request it answers with a stream, such as `openSurface`:
    /// frames come down it, and this side sends its own up it. Video takes a connection of its
    /// own, since it can fill the link and answers on the shared one would queue behind it.
    public func channel(_ request: LinkRequest) async throws -> LinkChannel {
        guard let hub else { throw LinkError("This Mac has not joined a Noodle Hub.") }
        let video = switch request {
        case .openSurface, .openOwn: true
        default: false
        }
        let bytes = try LinkProtocol.encode(request)
        let device = try identity()
        let (channel, _) = try await opening(request, key: hub.key, endpoints: hub.reachableEndpoints) { addresses in
            try await LinkClient.channel(bytes, identity: device, hubKey: hub.key, endpoints: addresses, ownConnection: video)
        }
        return channel
    }

    /// Opens a stream for a request the Hub answers with a stream, returning once the Hub has taken
    /// it on.
    public func stream(_ request: LinkRequest) async throws -> AsyncThrowingStream<LinkEvent, Error> {
        guard let hub else { throw LinkError("This Mac has not joined a Noodle Hub.") }
        let bytes = try LinkProtocol.encode(request)
        let device = try identity()
        let (subscription, revision) = try await opening(request, key: hub.key, endpoints: hub.reachableEndpoints) { addresses in
            try await LinkClient.subscribe(bytes, identity: device, hubKey: hub.key, endpoints: addresses)
        }
        do {
            let pending = watchReply()
            defer { pending?.cancel() }
            try await subscription.heard()
            guard self.hub?.key == hub.key, !Task.isCancelled else { throw CancellationError() }
        } catch {
            subscription.cancel()
            throw error
        }
        if revision == pathRevision, endpoint != subscription.endpoint { endpoint = subscription.endpoint }
        return AsyncThrowingStream { continuation in
            let heartbeat = watchReply(keepAlive: true)
            let reader = Task {
                defer { heartbeat?.cancel() }
                do {
                    for try await frame in subscription.frames {
                        if let event = LinkProtocol.decodeEvent(frame) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                subscription.cancel()
            }
        }
    }

    private func exchange(_ request: LinkRequest, as identity: LinkIdentity, key: LinkPublicKey,
                          endpoints: [LinkEndpoint]) async throws -> LinkStatus {
        switch try await send(request, as: identity, key: key, endpoints: endpoints) {
        case .status(let status): return status
        case .failure(let message): throw LinkError(message)
        default: throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    private func send(_ request: LinkRequest, as identity: LinkIdentity, key: LinkPublicKey,
                      endpoints: [LinkEndpoint]) async throws -> LinkResponse {
        let bytes = try LinkProtocol.encode(request)
        let ((data, endpoint), revision) = try await opening(request, key: key, endpoints: endpoints) { addresses in
            let pending = watchReply()
            defer { pending?.cancel() }
            return try await LinkClient.exchange(bytes, identity: identity, hubKey: key, endpoints: addresses)
        }
        if revision == pathRevision, self.endpoint != endpoint { self.endpoint = endpoint }
        return try LinkProtocol.decodeResponse(data)
    }

    /// Lets a device yield bandwidth used for optional previews when a request starts.
    @ObservationIgnored public var requestStarting: ((LinkRequest) -> Void)?

    private func prepareLookup() async {
        guard let hub, status?.addressLookup == true else { lookup.forget(); return }
        guard !lookup.enabled(for: hub.key) || lookup.missed,
              case .addressReader(let reader) = try? await request(.addressReader),
              self.hub?.key == hub.key, status?.addressLookup == true else { return }
        lookup.install(reader, for: hub.key)
    }

    /// Requests, subscriptions and channels all retry at the same boundary. Only the transport
    /// knows that no bytes were handed to QUIC, and only then can it throw HubOpening.Moved.
    private func opening<Value: Sendable>(_ request: LinkRequest, key: LinkPublicKey, endpoints: [LinkEndpoint],
                                         _ start: ([LinkEndpoint]) async throws -> Value) async throws -> (Value, Int) {
        requestStarting?(request)
        var addresses = endpoints
        var triedLookup = false
        while true {
            try Task.checkCancellation()
            let revision = pathRevision
            let id = UUID()
            let opening = HubOpening()
            openings[id] = opening
            let canLookup = !triedLookup && status?.addressLookup == true && hub?.key == key && lookup.enabled(for: key)
            let saved = addresses
            let hint: Task<[LinkEndpoint], Never>? = canLookup ? Task {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return [] }
                guard opening.canTryHint else { return [] }
                let extra = await lookup.hints(for: key).filter { !saved.contains($0) && Self.allowsEndpoint($0) }
                guard !extra.isEmpty, opening.canTryHint, !Task.isCancelled else { return [] }
                opening.invalidate()
                return extra
            } : nil
            defer { hint?.cancel(); openings[id] = nil }
            do {
                let value = try await HubRouteHistory.$current.withValue(routeHistory) {
                    try await HubOpening.$current.withValue(opening) {
                        try await start(Self.allowed(addresses))
                    }
                }
                return (value, revision)
            } catch is HubOpening.Moved {
                guard let hub, hub.key == key else { throw CancellationError() }
                if revision != pathRevision {
                    addresses = hub.reachableEndpoints
                    triedLookup = false
                } else {
                    guard let extra = await hint?.value, !extra.isEmpty else { throw CancellationError() }
                    addresses += extra
                    triedLookup = true
                }
            } catch {
                // A refused handshake can finish before the delay. Never repeat a write.
                guard let hint, opening.canTryHint, let failure = error as? LinkError, failure.isUnreachable else { throw error }
                let extra = await hint.value
                guard !extra.isEmpty, revision == pathRevision, hub?.key == key else { throw error }
                addresses += extra
                triedLookup = true
            }
        }
    }

    func identity() throws -> LinkIdentity {
        try LinkIdentity.loadOrCreate(at: directory.appendingPathComponent(Self.keyName))
    }

    private func save(_ hub: Hub) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(JSONEncoder().encode(hub), hubURL)
        self.hub = hub
    }

    private func remember(_ status: LinkStatus) {
        self.status = status
        avatar = keptAvatar
        try? write(LinkProtocol.encoder.encode(status), statusURL)
    }

    private var hubURL: URL { directory.appendingPathComponent("hub.json") }
    private var statusURL: URL { directory.appendingPathComponent("status.json") }
    private var leavingURL: URL { directory.appendingPathComponent(Self.leavingName) }
    private static let keyName = "device.key"
    private static let leavingName = "leaving.json"
}

/// What a device opens on its Hub, from a card or as the person's own.
extension HubPairing {
    /// Opens it live. Video comes down the channel as `LinkSurface` messages; send the viewer's controls up it with
    /// `LinkSurface.control`.
    public func open(_ source: LinkSource) async throws -> LinkChannel { try await channel(source.surface) }

    /// Opens a noodlet to run on this device.
    public func openNoodlet(_ source: LinkSource) async throws -> LinkNoodletSession {
        try await LinkNoodletSession.open(source) { try await self.request($0) }
    }

    /// The sign-in fields of the page a browser shows, while this device watches it live.
    public func signInForm(_ source: LinkSource) async throws -> LinkSignInForm {
        guard let ask = source.signInForm, case .signInForm(let form) = try await request(ask) else {
            throw LinkError("The Hub did not answer. Try again.")
        }
        return form
    }

    /// Fills the form `signInForm` found with what the person entered, once.
    public func fillSignIn(_ entry: LinkSignInEntry, form: LinkSignInForm, for source: LinkSource) async throws {
        _ = try await request(.fillSignIn(entry.fill(form, for: source)))
    }
}

/// A noodlet a bot shared or one of the person's own, opened to run on this device. The Hub forgets what it opened when it
/// restarts, so this opens it again when the Hub says so, and the person never sees it.
public actor LinkNoodletSession {
    public nonisolated let pageID = UUID()
    public typealias Request = @Sendable (LinkRequest) async throws -> LinkResponse
    private let source: LinkSource
    private let request: Request
    public private(set) var noodlet: LinkNoodlet

    private init(source: LinkSource, request: @escaping Request, noodlet: LinkNoodlet) {
        self.source = source
        self.request = request
        self.noodlet = noodlet
    }

    public static func open(_ source: LinkSource, request: @escaping Request) async throws -> LinkNoodletSession {
        LinkNoodletSession(source: source, request: request, noodlet: try await ready(source, request))
    }

    private static func ready(_ source: LinkSource, _ request: Request) async throws -> LinkNoodlet {
        guard let ask = source.noodlet else { throw LinkError("That is not a noodlet.") }
        guard case .noodlet(let noodlet) = try await request(ask) else { throw LinkError("The Hub sent an unexpected answer.") }
        return noodlet
    }

    /// Opens the noodlet again if `error` says the Hub forgot it: whether it did.
    public func renew(after error: Error) async throws -> Bool {
        guard (error as? LinkError)?.message == LinkProtocol.noodletForgotten else { return false }
        let fresh = try await Self.ready(source, request)
        guard fresh.noodletID == noodlet.noodletID, fresh.shareOwnerID == noodlet.shareOwnerID else {
            throw LinkError("The noodlet changed. Open it again.")
        }
        noodlet = fresh
        return true
    }

    /// A piece of the noodlet's files from `offset`, the same files even if the Hub forgot them, and
    /// the size of them all; nothing and no size while the Hub is still packing them.
    public func archive(from offset: Int) async throws -> (data: Data, total: Int) {
        let revision = noodlet.revision
        do {
            return try await archivePiece(from: offset)
        } catch {
            guard try await renew(after: error), noodlet.revision == revision else { throw error }
            return try await archivePiece(from: offset)
        }
    }

    private func archivePiece(from offset: Int) async throws -> (data: Data, total: Int) {
        guard case .chunk(let data, let total) = try await request(.noodletArchive(grant: noodlet.grant, offset: offset))
        else { throw LinkError("The Hub sent an unexpected answer.") }
        return (data, total)
    }

    /// Never resume a saved index or part across a change of identity, revision or recipe.
    private func indexed(_ ask: (UUID) -> LinkRequest) async throws -> LinkResponse {
        let original = noodlet
        guard original.indexDigest != nil else { throw LinkError("Use the noodlet archive.") }
        func matches() -> Bool {
            noodlet.noodletID == original.noodletID && noodlet.revision == original.revision &&
            noodlet.indexDigest == original.indexDigest
        }
        let response: LinkResponse
        do { response = try await request(ask(original.grant)) }
        catch {
            guard try await renew(after: error), matches() else { throw error }
            response = try await request(ask(noodlet.grant))
        }
        guard matches() else { throw LinkError(LinkProtocol.noodletForgotten) }
        return response
    }

    public func index(from offset: Int) async throws -> (data: Data, total: Int) {
        guard case .chunk(let data, let total) = try await indexed({ .noodletIndex(.init(grant: $0, offset: offset)) })
        else { throw LinkError("The Hub sent an unexpected answer.") }
        return (data, total)
    }

    public func parts(_ parts: [LinkNoodletPart]) async throws -> [LinkNoodletSlice] {
        guard case .noodletSlices(let slices) = try await indexed({ .noodletParts(.init(grant: $0, parts: parts)) })
        else { throw LinkError("The Hub sent an unexpected answer.") }
        return slices
    }

    /// Sends a piece of the call `id` on the noodlet's data and secrets; the last one answers.
    public func call(id: UUID, offset: Int, total: Int, data: Data, pageID: UUID? = nil) async throws -> Data? {
        switch try await request(.noodletCall(LinkNoodletCall(grant: noodlet.grant, id: id, offset: offset, total: total, data: data, pageID: pageID ?? self.pageID))) {
        case .done: return nil
        case .noodletAnswer(let answer): return answer
        default: throw LinkError("The Hub sent an unexpected answer.")
        }
    }
}

extension HubPairing.Hub {
    private enum CodingKeys: String, CodingKey {
        case name, key, endpoints, userName, deviceEndpoints
    }

    /// A Hub saved before devices kept addresses of their own has none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        key = try container.decode(LinkPublicKey.self, forKey: .key)
        endpoints = try container.decode([LinkEndpoint].self, forKey: .endpoints)
        userName = try container.decode(String.self, forKey: .userName)
        deviceEndpoints = try container.decodeIfPresent([LinkEndpoint].self, forKey: .deviceEndpoints) ?? []
    }
}
