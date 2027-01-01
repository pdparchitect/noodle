// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletWeb

/// Answers every Applet request on a host's own engine and library: who may use which noodlet, its
/// sessions, their data and secrets, captures, archives and live views. Noodle Applet on a Mac and
/// nappletd on a server both answer with it.
@MainActor public final class AppletDispatcher {
    public let library: any NoodletLibrary
    private(set) var viewers: [UUID: NoodletSession] = [:]
    public func localViewer(_ id: UUID) -> NoodletSession? {
        guard let session = viewers[id], session.isLocalViewer, session.isActive else { return nil }
        return session
    }
    public internal(set) var sessions: [UUID: NoodletSession] = [:]
    /// Told whenever a session starts, changes or stops.
    public var changed: (() -> Void)?
    public var now: () -> Date = Date.init
    /// Writes a noodlet's files as one archive at `destination`, off the main thread. Replaced in tests.
    public var pack: @Sendable (NoodletPackage, URL) throws -> Void = { package, destination in
        try NoodletArchive.write(package.names(), from: package.url, to: destination)
    }
    private let checksums: NoodletChecksums
    private let indexes: NoodletIndexes
    /// A session’s source revision is prepared off the main actor. Replaced in tests.
    public var revision: @Sendable (NoodletPackage) async -> String
    /// Why a noodlet may not use the permissions it declares; nil when it may.
    public var authorize: (NoodletPackage) async -> String?
    /// A bot's consent prompt must leave the main actor free to answer the command and handle Close.
    @TaskLocal private static var permissionQuestion: PermissionQuestion?
    public static var askingForBot: Bool { permissionQuestion != nil }

    /// The host can raise this particular question when the person opens its noodlet from Library.
    public static func onPermissionFocus(_ focus: @escaping @MainActor () -> Void) {
        permissionQuestion?.focus = focus
    }

    /// Publish only the text shown to the person. System alerts have no remote action.
    public static func showPermission(_ text: String, answer: (@MainActor (Bool) -> Bool)?) {
        guard let question = permissionQuestion else { return }
        question.visible = .init(id: UUID(), agentID: question.agent, title: question.title, text: text, macOnly: answer == nil)
        question.decide = answer
    }

    public static func hidePermission() {
        permissionQuestion?.visible = nil
        permissionQuestion?.decide = nil
    }

    var permissionSleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private var answers: [String: [AppletIdleNotice]] = [:]
    /// Whether an owner that is no bot may use the noodlet with that link, as a noodlet's own app does.
    public var allows: (_ owner: String, _ noodlet: UUID) -> Bool = { _, _ in false }
    /// Told of a session whose page is made and not yet loaded, for what the host adds to it.
    public var prepared: ((NoodletSession) -> Void)?
    /// The noodlet's preview picture, where the host keeps it apart from the library's thumbnails.
    public var preview: ((NoodletPackage) -> URL?)?
    /// Told of a session about to be presented, whose video a host where noodlets are published gives or films.
    /// Nothing is presented when it throws.
    public var presenting: ((NoodletSession, AppletRequest) async throws -> Void)?
    /// Told the picture a session was presented with, its preview from now on.
    public var presented: ((NoodletSession, Data) throws -> Void)?

    private let engine: any NoodletEngine
    private let callers: Callers
    private let permissions: (NoodletPackage) -> [String: String]?
    private let recorder: ((URL, CGSize, NoodletFilm?) throws -> any NoodletRecording)?
    private let liveView: ((NoodletSession, AppletDispatcher) -> any NoodletLiveView)?
    private let capabilities: [String]
    private struct Archive {
        let package: NoodletPackage
        let revision: String
        let index: NoodletIndexes.Reference?
    }
    private var artifacts: [UUID: (owner: String, url: URL, archive: Archive?)] = [:]
    private var idle = AppletIdleWatch()
    /// Archives still being written, by where they go, and the error of one that could not be.
    private var packing: [URL: Error?] = [:]

    /// The callers that act for the host's own people: Noodle and Noodle Hub on a Mac, noodled on a server.
    public struct Callers: Sendable {
        public var noodle: String?
        public var hub: String?
        public init(noodle: String? = nil, hub: String? = nil) {
            self.noodle = noodle
            self.hub = hub
        }
    }

    /// `authorize` returns why a noodlet may not use the permissions it declares, and `permissions`
    /// says where each stands. `recorder` writes recordings and `liveView` shows sessions live, on a
    /// host that can.
    public init(library: any NoodletLibrary, engine: any NoodletEngine, callers: Callers,
                authorize: @escaping (NoodletPackage) async -> String?,
                permissions: @escaping (NoodletPackage) -> [String: String]?,
                recorder: ((URL, CGSize, NoodletFilm?) throws -> any NoodletRecording)? = nil,
                liveView: ((NoodletSession, AppletDispatcher) -> any NoodletLiveView)? = nil,
                capabilities: [String]) {
        indexes = NoodletIndexes(root: library.root)
        let checksums = NoodletChecksums(root: library.root, indexes: indexes)
        self.checksums = checksums
        self.revision = { (try? await checksums.snapshot($0).revision) ?? "unreadable" }
        self.library = library
        self.engine = engine
        self.callers = callers
        self.authorize = authorize
        self.permissions = permissions
        self.recorder = recorder
        self.liveView = liveView
        self.capabilities = capabilities
        let data = library.root.appendingPathComponent("Data")
        sweep = Task {
            while !Task.isCancelled {
                await AppletDataStore.expireReceipts(in: data, now: Date())
                try? await Task.sleep(for: .seconds(86400))
            }
        }
    }

    // Each host reads from its own cursor. An overflow or Applet restart asks for a full refresh.
    private var cursor = UUID()
    private var recent: [(before: UUID, change: AppletDataChange)] = []
    private var waiting: [UUID: Task<Void, Never>] = [:]

    private func changes(after token: UUID) async -> AppletResponse {
        if token == cursor {
            let id = UUID()
            let delay = Task<Void, Never> { try? await Task.sleep(for: .seconds(10)) }
            waiting[id] = delay
            await delay.value
            waiting[id] = nil
        }
        var reply = AppletResponse()
        reply.activeViewers = Array(viewers.keys)
        reply.changeCursor = cursor
        if token == cursor {
            reply.changes = []
        } else if let index = recent.firstIndex(where: { $0.before == token }) {
            reply.changes = recent[index...].map(\.change)
        }
        return reply
    }

    private func notify(_ package: NoodletPackage, edit: NoodletStoreCall, local: Bool, storeID: UUID?,
                        source: NoodletSession? = nil) {
        guard let path = edit.path, source?.isTest != true, !edit.isPersonal || local || storeID != nil else { return }
        if source != nil, let id = try? library.linkID(for: package) {
            recent.append((cursor, AppletDataChange(noodlet: id, path: path, personal: edit.isPersonal,
                                                    storeID: edit.isPersonal ? storeID : nil)))
            if recent.count > 128 { recent.removeFirst() }
            cursor = UUID()
            for delay in waiting.values { delay.cancel() }
        }
        guard let script = try? NoodletBridge.dataChangeScript(path: path, personal: edit.isPersonal) else { return }
        for target in Array(sessions.values) + viewers.values where target !== source && target.isActive &&
            !target.isTest && target.package.key == package.key {
            if edit.isPersonal {
                guard local ? target.openedLocally && target.personalViewer == nil : target.personalViewer?.storeID == storeID else { continue }
                target.usedPersonal = true
            }
            Task { [weak target] in _ = try? await target?.evaluate(script) }
        }
    }

    private var sweep: Task<Void, Never>?
    deinit { sweep?.cancel() }

    /// The Hub only reaches noodlets of its own bots, so one it opens was made by them.
    private func fromHub(_ identity: String, path: String?) -> Bool {
        identity == callers.hub || path.map { library.isHub(URL(fileURLWithPath: $0)) } == true
    }

    /// Answers `input` from `caller`. A live view's request comes with its connection, `socket`.
    public func perform(_ input: AppletRequest, caller identity: String, surface socket: SurfaceSocket? = nil) async -> AppletResponse {
        let result = await dispatch(input, caller: identity, surface: socket)
        if let owner = input.owner, owner != "local", let id = result.sessionID ?? input.sessionID,
           let session = sessions[id], session.openedLocally, session.usedPersonal,
           ![.status, .restart, .close, .terminate, .info, .open].contains(input.operation) {
            return AppletResponse(error: "Open a separate test session to work with this noodlet.")
        }
        return result
    }

    private func dispatch(_ input: AppletRequest, caller identity: String, surface socket: SurfaceSocket?) async -> AppletResponse {
        var resolvedSession: NoodletSession?
        var archivedResponse: AppletResponse?
        do {
            var request = input
            try request.validate()
            if request.viewer != nil && identity != callers.hub && identity != callers.noodle {
                throw AppletError("Only the host may open a viewer.")
            }
            if request.operation == .permissionQuestions {
                guard identity == callers.noodle || identity == callers.hub else {
                    throw AppletError("Only the host can answer permission questions.")
                }
                let pending = sessions.values.filter { session in
                    guard let question = session.question, question.caller == identity,
                          UUID(uuidString: session.owner) == question.agent else { return false }
                    return request.agentID == nil || request.agentID == question.agent
                }
                if let reply = request.permissionAnswer {
                    let expired = AppletError("This permission question is no longer open.")
                    guard let session = pending.first(where: { $0.question?.visible?.id == reply.id }),
                          let question = session.question, question.decide != nil else { throw expired }
                    if reply.allow {
                        let before = await session.revision.value
                        let current = await revision(session.package)
                        guard session.question === question, question.visible?.id == reply.id else { throw expired }
                        guard before != "unreadable", before == current,
                              (try? NoodletPackage(url: session.package.url).manifest) == session.package.manifest else {
                            session.stop()
                            throw AppletError("The noodlet changed. Ask the bot to open it again.")
                        }
                    }
                    guard question.answer(reply) else { throw expired }
                }
                var response = AppletResponse()
                response.permissionQuestions = pending.compactMap { $0.question?.visible }.sorted { $0.id.uuidString < $1.id.uuidString }
                return response
            }
            if request.operation == .idle {
                if let token = request.changesAfter {
                    guard identity == callers.hub || identity == callers.noodle else { throw AppletError("Only the host can follow changes.") }
                    return await changes(after: token)
                }
                var response = AppletResponse()
                let results = answers.removeValue(forKey: identity) ?? []
                let due = results.filter { sessions[$0.sessionID]?.state != "stopped" } + idleNotices(for: identity)
                if !due.isEmpty { response.idle = due }
                return response
            }
            if let agent = request.cancelPermissionsFor {
                guard identity == callers.noodle || identity == callers.hub else {
                    throw AppletError("Only the bot’s host can withdraw its questions.")
                }
                for session in sessions.values where session.question?.agent == agent && session.question?.caller == identity {
                    session.stop()
                    status(session)
                    changed?()
                }
                answers[identity]?.removeAll { $0.agentID == agent }
                return AppletResponse()
            }
            // Noodle and Noodle Hub each pass a bot's request on for that bot; asking for nobody,
            // they act for their own person.
            let owner = request.owner ?? "local"
            request.owner = owner
            var named: NoodletPackage?
            if let id = request.noodletID {
                let package = try library.package(for: id)
                named = package
                guard owner == "local" || belongs(package, owner: owner) || allows(owner, id) else {
                    throw AppletError("This \(AppletFormat.noun) is unavailable to this caller.", code: "session-unavailable")
                }
                if let sessionID = request.sessionID {
                    // A shared package grant must never become unrestricted local session access.
                    let live = sessions[sessionID].map { $0.package.key == package.key }
                    let saved = savedRecord(sessionID)
                    guard live ?? (saved?.response.noodletID == id) else {
                        throw AppletError("Session is unavailable for this \(AppletFormat.noun).", code: "session-unavailable")
                    }
                }
                if fromHub(identity, path: nil) { library.markHub(package.key) }
                request.path = package.url.path
                request.noodletID = nil
            }
            // The package whose owner was just checked, not its path resolved again: a link swapped in
            // since would lead to another's files, data and secrets.
            if [.archive, .store].contains(request.operation), let package = named {
                if request.forPerson == true { library.remember(package, at: now()) }
                var response = AppletResponse()
                if let call = request.store {
                    let data = try NoodletSession.dataRoot(of: package, test: false, root: library.root)
                    let context = request.storeContext
                    guard context == nil || identity == callers.hub || identity == callers.noodle else {
                        throw AppletError("Only the host may choose a personal store.")
                    }
                    let base = data.deletingLastPathComponent()
                    let personal = context.map { base.appendingPathComponent($0.localOwner == true ? "Local" : "People/\($0.storeID)") }
                    if call.operation == "forgetPersonal", let personal, let context {
                        try await AppletDataStore.remove([personal, base.appendingPathComponent("Receipts/\(context.storeID)")])
                        response.stored = .bool(true)
                        return response
                    }
                    var edit = call
                    if edit.operation == "writeOnce" {
                        guard edit.writeID != nil else { throw AppletError("Missing edit ID.") }
                        edit.operation = "write"
                    }
                    let store = AppletDataStore(
                        dataRoot: data, account: AppletSecrets.account(package, dataRoot: data), secrets: library.secrets,
                        personalRoot: personal)
                    let roots = usageRoots(for: package, context: context)
                    let result = try await store.answer(edit, context: context, now: now(), usage: roots)
                    response.stored = result.value
                    if result.repeated { response.repeatedWrite = true }
                    if edit.isWrite && !result.repeated && result.value == .bool(true) {
                        notify(package, edit: edit, local: context?.localOwner == true, storeID: context?.storeID)
                    }
                } else {
                    // Opening only grants access. The device may already have every file it needs.
                    let checked = try await checksums.snapshot(package)
                    let url = archiveURL(package, revision: checked.revision)
                    let index = await indexes.status(checked)
                    let archive = Archive(package: package, revision: checked.revision, index: index.reference)
                    response.artifactID = register(url, owner: owner, archive: archive)
                    response.indexDigest = index.reference?.digest
                    response.indexPending = index.pending
                    if let failure = packing[url], failure != nil { packing[url] = nil }
                    if packing[url] == nil {
                        response.archiveBytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    }
                    response.features = [AppletResponse.personalFeature, AppletResponse.replayFeature]
                    response.changeCursor = cursor
                    response.revision = checked.revision
                    response.byteCount = checked.byteCount
                    response.manifest = package.manifest
                }
                return response
            }
            if request.operation == .info {
                let package: NoodletPackage
                if let session = find(request, owner: owner) { package = session.package }
                // An ID already resolved to an authorized package, even when it is not listed yet.
                else if let named { package = named }
                else if let path = request.path {
                    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
                    if let listed = library.listed.first(where: { $0.url == url }), owner == "local" || belongs(listed, owner: owner) {
                        package = listed
                    } else if owner != "local", library.owner(of: url) == owner, let own = try? NoodletPackage(url: url) {
                        // A bot's own noodlet it has not opened yet is not listed.
                        package = own
                    } else {
                        throw AppletError("\(AppletFormat.title) not registered. Validate the package first.")
                    }
                } else { throw AppletError("Provide --id, --path, or --session for info.") }
                var response = AppletResponse()
                if request.previewRevision == nil {
                    response = try packageInfo(package)
                    if let session = find(request, owner: owner) { response = status(session) }
                    if named != nil { response.features = [AppletResponse.viewerFeature] }
                }
                if request.includePreview == true {
                    let hub = identity == callers.hub
                    guard owner == "local", identity == callers.noodle || hub else {
                        throw AppletError("Preview access is reserved for the Noodle interface.")
                    }
                    let picture = picture(of: package)
                    let video = library.root.appendingPathComponent("Thumbnails/\(package.key).mp4")
                    let revision = Self.previewRevision(picture, video)
                    if let expected = request.previewRevision {
                        guard expected == revision else { throw AppletError("The preview changed.") }
                        let offset = request.offset ?? 0
                        let reader = try FileHandle(forReadingFrom: video)
                        defer { try? reader.close() }
                        let size = try reader.seekToEnd()
                        guard offset >= 0, offset < size, size <= Int.max else { throw AppletError("Invalid preview offset.") }
                        try reader.seek(toOffset: UInt64(offset))
                        let data = try reader.read(upToCount: 512 * 1024)
                        guard expected == Self.previewRevision(picture, video) else { throw AppletError("The preview changed.") }
                        response.data = data
                        response.byteCount = Int(size)
                        response.mediaType = "video/mp4"
                        response.previewRevision = expected
                        return response
                    }
                    #if canImport(Darwin)
                    // A plain bookmark carries an ephemeral scope for cross-process handoff. Noodle Hub
                    // shows only the picture, on cards on its devices, and gets no way into the package.
                    if !hub {
                        response.previewBookmark = try package.url.bookmarkData(options: [],
                            includingResourceValuesForKeys: nil, relativeTo: nil)
                    }
                    #endif
                    if let picture,
                       let size = try? picture.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1_048_576 {
                        response.data = try? Data(contentsOf: picture)
                        response.mediaType = "image/png"
                        if response.data != nil, revision == Self.previewRevision(picture, video) {
                            response.previewRevision = revision
                        }
                    }
                }
                return response
            }
            if request.operation == .noodletUpdate {
                guard let id = request.artifactID, let artifact = artifacts[id], artifact.owner == owner,
                      let index = artifact.archive?.index else { throw AppletError("Update unavailable to this caller.") }
                return try await indexes.answer(request, for: index)
            }
            if request.operation == .artifact {
                guard let id = request.artifactID, let artifact = artifacts[id], owner == "local" || artifact.owner == owner
                else { throw AppletError("Artifact is unavailable to this caller.") }
                let offset = request.offset ?? 0
                if let archive = artifact.archive, packing[artifact.url] == nil,
                   !FileManager.default.fileExists(atPath: artifact.url.path) {
                    try startPacking(archive, to: artifact.url)
                }
                if let packed = packing[artifact.url] {
                    if let packed { throw packed }
                    var response = AppletResponse()
                    response.data = Data()
                    response.offset = offset
                    response.done = false
                    return response
                }
                let reader = try FileHandle(forReadingFrom: artifact.url)
                defer { try? reader.close() }
                try reader.seek(toOffset: UInt64(offset))
                let data = try reader.read(upToCount: 1_048_576) ?? Data()
                let size = try artifact.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                var response = AppletResponse()
                response.data = data
                response.offset = offset + data.count
                response.done = offset + data.count >= size
                response.byteCount = size
                return response
            }
            if request.operation == .list {
                var response = AppletResponse()
                let own = owner == "local"
                // Noodle's Library shows the person's own; those of Noodle Hub's people come from the Hub.
                let left = identity == callers.noodle ? Set(library.hidden + library.hub) : []
                let packages = own ? library.listed.filter { !left.contains($0.key) } : library.packages(madeBy: owner)
                response.items = try packages.map { package in
                    let session = preferredSession(sessions.values.filter {
                        $0.package.key == package.key && (owner == "local" || $0.owner == owner)
                    })
                    var item = AppletItem(path: package.url.path, title: package.manifest.title, runtime: package.manifest.runtime,
                                          sessionID: session?.id, state: session?.state)
                    item.noodletID = try library.linkID(for: package)
                    item.url = item.noodletID.map(NoodletLink.url)
                    if own {
                        item.manifest = package.manifest
                        item.bot = library.owner(of: package.url)
                        item.openedAt = library.openedAt[package.key]
                        item.pictureRevision = picture(of: package).flatMap(Self.revision(ofFile:))
                        let clip = library.root.appendingPathComponent("Thumbnails/\(package.key).mp4")
                        if let revision = Self.revision(ofFile: clip) {
                            // One already offered keeps its ID, so an unchanged list stays the same.
                            item.clipID = artifacts.first { $0.value.url == clip && $0.value.owner == owner }?.key ?? register(clip, owner: owner)
                            item.clipRevision = revision
                        }
                    }
                    return item
                }
                if liveView != nil { response.features = [SurfaceSocket.feature] }
                return response
            }
            if [.open, .build, .validate].contains(request.operation) {
                guard let path = request.path else {
                    throw AppletError("Provide --path to a .\(AppletBuildIdentity.current.fileExtension) package.")
                }
                // A noodlet is used where it is and never copied: a bot's in its own workspace, anything
                // else once the library lists it.
                let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
                let bot = library.owner(of: canonical)
                guard owner == "local" ? bot != nil || library.listed.contains(where: { $0.url == canonical }) : bot == owner else {
                    throw AppletError(owner == "local"
                        ? "Open this \(AppletFormat.noun) in \(AppletBuildIdentity.current.appName) first."
                        : "Build and open \(AppletFormat.noun)s inside your own workspace.")
                }
                let package = try NoodletPackage(url: canonical)
                if fromHub(identity, path: canonical.path) { library.markHub(package.key) }
                try library.know(package)
                if request.operation == .validate { await checksums.prepare(package) }
                if request.operation == .open, request.forPerson == true { library.remember(package, at: now()) }
                if request.operation == .validate {
                    var response = try packageInfo(package)
                    response.state = "valid"
                    return response
                }
                if let viewer = request.viewer {
                    if let waiting = request.resumeViewers?.compactMap({ viewers[$0] }).first(where: {
                        $0.awaitingReturn && $0.isActive && $0.package.key == package.key && $0.owner == owner
                            && $0.viewer?.storeID == viewer.storeID && $0.viewer?.limit == viewer.limit
                            && $0.streamed == request.streamed
                    }) {
                        waiting.awaitingReturn = false
                        waiting.expireUnwatched(after: .seconds(30))
                        return status(waiting)
                    }
                    return try await launch(package, request: request, caller: identity, owner: owner)
                }
                // Only the user opens a noodlet in the foreground. A test session cannot become the one they
                // see and hear, and its bot may still be using it, so it makes way only once they agree.
                if request.operation == .open, request.mode == "foreground",
                   let test = sessions.values.first(where: { $0.package.key == package.key && $0.isActive && $0.isTest }) {
                    guard request.closeTestSession == true else {
                        let holder = library.botName(of: package.url).map { "\($0) has a test session" } ?? "A test session is"
                        throw AppletError("\(holder) open for this \(AppletFormat.noun). Opening it closes that session.", code: "test-session-open")
                    }
                    test.log.append("lifecycle", "Closed by the user to open this \(AppletFormat.noun) in the foreground.")
                    test.stop()
                    _ = status(test)
                    changed?()
                }
                if request.operation == .open, owner == "local",
                   let bot = sessions.values.first(where: {
                       $0.package.key == package.key && $0.isActive && !$0.openedLocally && $0.usedPersonal
                   }) {
                    bot.stop()
                    _ = status(bot)
                }
                if let existing = preferredSession(sessions.values.filter { $0.package.key == package.key && $0.isActive }) {
                    guard owner == "local" || existing.owner == owner else {
                        throw AppletError("This package is already running for another caller.")
                    }
                    if request.operation == .open, existing.streamed != (request.streamed == true) {
                        throw AppletError("Close the existing session before switching to or from a shared stream.")
                    }
                    resolvedSession = existing
                    idle.used(existing.id, at: now())
                    if request.operation == .open,
                       (request.testClock ?? false) != existing.testClock || (request.mode == "headless") != existing.isTest {
                        throw AppletError("The live session uses different test data or clock settings. Close it before opening another mode.", code: "session-mode-conflict")
                    }
                    if request.operation == .open && owner == "local" { existing.openedLocally = true }
                    if request.operation == .open, let question = existing.question {
                        if request.agentID != nil { return pending(existing, for: request, caller: identity) }
                        if request.mode == "foreground", identity == callers.noodle || identity == callers.hub {
                            if let annotation = request.annotation { existing.annotation = annotation }
                            return await question.joinFromLibrary()
                        }
                    }
                    if request.mode == "foreground" { try show(existing) }
                    if let annotation = request.annotation { existing.annotation = annotation }
                    var response = status(existing)
                    if await existing.revision.value != revision(of: package) {
                        response.text = "Source changed. Use restart to rebuild and reload the live instance."
                    }
                    return response
                }
                return watched(try await launch(
                    package, request: request, caller: identity,
                    owner: owner == "local" ? (library.owner(of: package.url) ?? owner) : owner), for: request, from: identity)
            }
            guard let session = find(request, owner: owner) else {
                if let id = request.sessionID, let record = savedRecord(id), owner == "local" || record.owner == owner {
                    var response = record.response
                    response.sessionID = id
                    if ["running", "building", "starting"].contains(response.state ?? "") { response.state = "interrupted" }
                    response.viewAvailable = false
                    response.rendering = nil
                    archivedResponse = response
                    if request.operation == .logs {
                        let (bytes, next) = try AppletLog(url: library.root.appendingPathComponent("Logs/\(id.uuidString).jsonl"))
                            .read(offset: request.offset ?? 0)
                        response.text = String(decoding: bytes, as: UTF8.self)
                        response.offset = next
                        response.done = true
                    } else if request.operation != .status {
                        let mode = response.mode.map { " (\($0))" } ?? ""
                        response.error = "Session \(id)\(mode) is \(response.state ?? "archived") and has no live runtime. Open the \(AppletFormat.noun) to start a new session."
                        response.errorCode = "session-not-running"
                    }
                    return response
                }
                throw AppletError("Session not found. Use list, then --session UUID or --id.", code: "session-not-found")
            }
            if session.openedLocally && session.usedPersonal && owner != "local" && ![.status, .restart, .close, .terminate].contains(request.operation) {
                throw AppletError("Open a separate test session to work with this noodlet.")
            }
            resolvedSession = session
            idle.used(session.id, at: now())
            switch request.operation {
            case .surfaceStream:
                guard let socket else { throw AppletError("A live view needs a connection of its own.") }
                guard let liveView else { throw AppletError("This host cannot show \(AppletFormat.noun)s live.") }
                let view = session.liveView ?? liveView(session, self)
                session.liveView = view
                view.attach(socket)
                return status(session)
            case .status: return status(session)
            case .logs:
                let (data, next) = try session.log.read(offset: request.offset ?? 0)
                var response = status(session)
                response.text = String(decoding: data, as: UTF8.self)
                response.offset = next
                response.done = ["stopped", "failed", "built"].contains(session.state)
                return response
            case .close, .terminate:
                // A bot closes what it presented as soon as it is done with it.
                if request.operation == .close { await session.previewing?.value }
                session.stop()
                changed?()
                return status(session)
            case .restart:
                if let waiting = sessions.values.first(where: { $0.package.key == session.package.key && $0.question != nil }) {
                    return pending(waiting, for: request, caller: identity)
                }
                var start = request
                start.streamed = session.streamed
                if session.openedLocally { start.owner = "local" }
                start.mode = request.mode ?? (session.isTest ? "headless" : session.mode)
                start.testClock = request.testClock ?? (start.mode == "headless" && session.testClock)
                try validateClock(start)
                // A noodlet the person is watching stays up until its next version takes its place.
                let replaced = start.mode == "foreground" && session.page?.isShown == true ? session.page : nil
                // One the person has closed comes back out of sight: only they bring a noodlet to the front.
                if replaced == nil, start.mode == "foreground" { start.mode = "background" }
                func retire() {
                    session.stop()
                    _ = status(session)
                }
                if let replaced {
                    session.lock = nil
                    replaced.makeWay()
                } else { retire() }
                var waiting: PermissionQuestion?
                defer {
                    if replaced != nil {
                        // The command can return before the replacement is ready to take over.
                        if let waiting {
                            waiting.retirePrevious = { [weak self] in
                                session.stop()
                                self?.status(session)
                                self?.changed?()
                            }
                        } else {
                            retire()
                            changed?()
                        }
                    }
                }
                start.width = request.width ?? Int(session.size.width)
                start.height = request.height ?? Int(session.size.height)
                let restarted = watched(try await launch(
                    NoodletPackage(url: session.package.url), request: start, caller: identity, owner: session.owner, replacing: replaced),
                    for: request, from: identity)
                if let next = restarted.sessionID.flatMap({ sessions[$0] }) {
                    next.annotation = session.annotation
                    waiting = next.question
                }
                return restarted
            case .show:
                try show(session)
                return status(session)
            case .hide:
                session.page?.hide()
                session.mode = session.isTest ? "headless" : "background"
                return status(session)
            case .screenshot, .present:
                let shot: NoodletScreenshot
                if let given = request.picture { shot = try NoodletScreenshot(given: given) }
                else { shot = try await session.runningPage().screenshot() }
                if request.operation == .present { try await presenting?(session, request) }
                let url = try save(shot.png, session: session, preview: request.operation == .present)
                var response = status(session)
                response.artifactID = register(url, owner: owner)
                response.mediaType = "image/png"
                response.width = shot.width
                response.height = shot.height
                response.text = session.package.manifest.title
                return response
            case .recordStart, .record:
                guard let recorder else { throw AppletError("This host cannot record \(AppletFormat.noun)s yet.", code: "unsupported-operation") }
                guard session.recording == nil else { throw AppletError("Recording is already active.") }
                let take = request.operation == .record ? try take(request.text ?? "", in: session) : nil
                await session.stopFilming()
                let directory = library.root.appendingPathComponent("Captures")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let recording = try recorder(directory.appendingPathComponent("\(UUID().uuidString).mp4"), session.size, session.film())
                session.recording = recording
                let width = Int(session.size.width)
                recording.start(picture: { [weak session] in
                    guard let session else { throw AppletError("Session ended.") }
                    return try await session.picture(width: width)
                }, duration: request.duration ?? (take == nil ? AppletOperation.usualRecording : AppletOperation.usualScript), take: take)
                await session.listen(recording)
                session.log.append("recording", "Started capture (MP4, 30 fps, with the \(AppletFormat.noun)'s sound).")
                if take != nil {
                    await recording.played()
                    guard session.recording === recording else { throw AppletError("The recording was stopped.") }
                    return try await finish(recording, in: session, owner: owner)
                }
                var response = status(session)
                response.text = "Recording started. Call record stop to finalize and retrieve the MP4."
                return response
            case .recordStop:
                guard let recording = session.recording else { throw AppletError("No recording is active.") }
                return try await finish(recording, in: session, owner: owner)
            case .inspect, .eval, .click, .type, .key, .scroll, .drag, .step:
                guard session.liveView?.isWatched != true else {
                    throw AppletError("A person is using this \(AppletFormat.noun) right now. Try again when they're done.", code: "session-busy")
                }
                guard session.state == "running" else {
                    throw session.notRunning
                }
                if request.operation == .step, !session.testClock {
                    throw AppletError("step requires an HTML session opened with --mode headless --test-clock.", code: "unsupported-operation")
                }
                let result: String
                if request.operation == .eval {
                    result = try await session.evaluate(request.text ?? "")
                } else {
                    let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
                    result = try await session.evaluate("return await window.__noodletControl(\(json));")
                }
                var response = status(session)
                response.value = result
                return response
            default: throw AppletError("Operation is not valid for this session.")
            }
        } catch {
            var response = resolvedSession.map(status) ?? archivedResponse ?? AppletResponse()
            response.error = error.localizedDescription
            response.errorCode = (error as? AppletError)?.code
            return response
        }
    }

    /// The script a recording is of. Nobody's game is played for them while they are at it.
    public func take(_ script: String, in session: NoodletSession) throws -> PageTake {
        guard session.liveView?.isWatched != true else {
            throw AppletError("A person is using this \(AppletFormat.noun) right now. Try again when they're done.", code: "session-busy")
        }
        return PageTake(script: script) { try await session.evaluate($0) }
    }

    private func finish(_ recording: any NoodletRecording, in session: NoodletSession, owner: String) async throws -> AppletResponse {
        await session.stopListening()
        session.recording = nil
        try await recording.finish()
        var response = status(session)
        response.artifactID = register(recording.url, owner: owner)
        response.mediaType = "video/mp4"
        if let freezes = recording.freezes { session.log.append("recording", freezes) }
        let notes = [recording.isCut ? AppletOperation.cutRecording : nil, recording.freezes].compactMap { $0 }
        if !notes.isEmpty { response.text = notes.joined(separator: " ") }
        return response
    }

    /// What a person watching remotely did, as real events in the noodlet's page.
    public func deliver(_ input: SurfaceInput, to session: NoodletSession) async throws {
        guard session.state == "running", let page = session.page else {
            throw AppletError("Session \(session.id) is \(session.state).", code: "session-not-running")
        }
        if let script = PageKeys.script(for: input) {
            _ = try await page.evaluate(script)
        } else {
            try await page.deliver(input)
        }
    }

    /// Whether any session of the noodlet is up.
    public func isRunning(_ key: String) -> Bool {
        (Array(sessions.values) + viewers.values).contains { $0.package.key == key && $0.isActive }
    }

    /// Ends the noodlet, wherever it is seen.
    public func stop(_ key: String) {
        for session in Array(sessions.values) + viewers.values where session.package.key == key && session.isActive {
            session.stop()
            _ = status(session)
        }
        changed?()
    }

    /// Ends every session, as the host stops.
    public func shutdown() {
        for delay in waiting.values { delay.cancel() }
        for session in Array(sessions.values) + viewers.values {
            session.stop()
            _ = status(session)
        }
    }

    private func revision(of package: NoodletPackage) async -> String {
        let read = revision
        return await Task.detached { await read(package) }.value
    }

    /// A session a bot started, watched so the bot is asked to close it once left unused.
    private func watched(_ response: AppletResponse, for request: AppletRequest, from caller: String) -> AppletResponse {
        if let agent = request.agentID, let id = response.sessionID, response.state == "running" {
            idle.started(id, caller: caller, agentID: agent, at: now())
        }
        return response
    }

    /// What the app at `caller` is told once: sessions its bots opened and then left unused.
    private func idleNotices(for caller: String) -> [AppletIdleNotice] {
        idle.due(for: caller, at: now()) { id in
            guard let session = sessions[id], session.state == "running" else { return nil }
            return .init(name: session.package.manifest.title,
                         watched: session.page?.isShown == true || session.liveView?.isWatched == true)
        }
    }

    private func savedRecord(_ id: UUID) -> SessionRecord? {
        guard let data = try? Data(contentsOf: library.root.appendingPathComponent("Sessions/\(id.uuidString).json")) else { return nil }
        return try? JSONDecoder().decode(SessionRecord.self, from: data)
    }

    private func usageRoots(for package: NoodletPackage, context: AppletStoreContext?) -> [URL] {
        var roots = [URL]()
        if context?.limit != nil {
            let owned = (context?.bots ?? []).flatMap { library.packages(madeBy: $0.uuidString.lowercased()) }
            for key in Set(owned.map(\.key) + [package.key]) {
                for scope in ["User", "People", "Local"] {
                    roots.append(library.root.appendingPathComponent("Data/\(key)/\(scope)"))
                }
            }
        }
        return roots
    }

    private func packageInfo(_ package: NoodletPackage) throws -> AppletResponse {
        var response = AppletResponse()
        response.noodletID = try library.linkID(for: package)
        response.url = response.noodletID.map(NoodletLink.url)
        response.path = package.url.path
        response.sourcePath = package.url.path
        response.title = package.manifest.title
        response.runtime = package.manifest.runtime
        response.permissions = permissions(package)
        response.controls = package.manifest.controls
        response.category = package.manifest.category
        let sites = package.manifest.embeddedSites
        response.embeds = sites.isEmpty ? nil : sites
        response.state = "available"
        return response
    }

    /// The noodlet's preview picture, whether or not there is one yet.
    private func picture(of package: NoodletPackage) -> URL? {
        preview.map { $0(package) } ?? library.root.appendingPathComponent("Thumbnails/\(package.key).png")
    }

    /// What changes whenever the file does; nil when there is none.
    private static func revision(ofFile url: URL) -> String? {
        guard let file = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = file.fileSize, let changed = file.contentModificationDate else { return nil }
        return "\(size)-\(Int(changed.timeIntervalSince1970 * 1000))"
    }

    private static func previewRevision(_ picture: URL?, _ clip: URL) -> String? {
        func stamp(_ file: URL) -> String? {
            guard let info = try? FileManager.default.attributesOfItem(atPath: file.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let inode = info[.systemFileNumber] as? NSNumber, let size = info[.size] as? NSNumber, size.intValue > 0,
                  let changed = info[.modificationDate] as? Date else { return nil }
            return "\(inode)-\(size)-\(changed.timeIntervalSince1970.bitPattern)"
        }
        guard let picture, let still = stamp(picture), let video = stamp(clip) else { return nil }
        return NoodletPackage.digest(Data("\(clip.lastPathComponent)-\(still)-\(video)".utf8))
    }

    private func belongs(_ package: NoodletPackage, owner: String) -> Bool {
        library.owner(of: package.url) == owner
    }

    private func find(_ request: AppletRequest, owner: String) -> NoodletSession? {
        if let id = request.sessionID {
            if owner == "local", [.surfaceStream, .close].contains(request.operation), let viewer = viewers[id] {
                return viewer
            }
            return sessions[id].flatMap { owner == "local" || $0.owner == owner ? $0 : nil }
        }
        if let path = request.path {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            return preferredSession(sessions.values.filter { (owner == "local" || $0.owner == owner) && $0.package.url == url })
        }
        return nil
    }

    private func preferredSession(_ candidates: [NoodletSession]) -> NoodletSession? {
        candidates.sorted {
            if $0.isActive != $1.isActive { return $0.isActive }
            if ($0.question != nil) != ($1.question != nil) { return $0.question != nil }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString > $1.id.uuidString
        }.first
    }

    private func validateClock(_ request: AppletRequest) throws {
        if request.testClock == true, request.mode != "headless" {
            throw AppletError("--test-clock requires --mode headless.", code: "unsupported-operation")
        }
    }

    private func pending(_ session: NoodletSession, for request: AppletRequest, caller: String) -> AppletResponse {
        guard let question = session.question, question.agent == request.agentID, question.caller == caller else {
            return AppletResponse(error: "A permission question is already open.", errorCode: "session-busy")
        }
        question.notify = true
        var response = status(session)
        let manifest = session.package.manifest
        let names = (manifest.permissions ?? []).compactMap { NoodletManifest.permissionNames[$0] }.joined(separator: " and ")
        response.errorCode = "permission-pending"
        response.error = "“\(manifest.title)” is waiting for the person to allow access to \(names). Continue other work. Don’t retry. You’ll be notified when it opens or fails."
        return response
    }

    private func launch(_ package: NoodletPackage, request: AppletRequest, caller: String, owner: String,
                        replacing old: (any NoodletEnginePage)? = nil) async throws -> AppletResponse {
        try validateClock(request)
        let session = try NoodletSession(
            package: package, owner: owner, mode: request.mode ?? "background",
            size: (package.manifest.window ?? NoodletWindowOptions()).size(width: request.width, height: request.height),
            root: library.root, testClock: request.testClock ?? false, viewer: request.viewer, revision: revision)
        session.saved = { [weak self, weak session] call in
            guard let session else { return }
            self?.notify(package, edit: call, local: session.openedLocally, storeID: session.personalViewer?.storeID, source: session)
        }
        session.streamed = request.streamed == true
        session.openedLocally = request.owner == "local"
        if let viewer = request.viewer {
            let id = session.id
            viewers[id] = session
            session.usageRoots = usageRoots(for: package, context: viewer)
            let website = library.root.appendingPathComponent("Viewers/\(id)")
            session.ended = { [weak self] in
                self?.viewers[id] = nil
                Task { try? await AppletDataStore.remove([website]) }
            }
        } else { sessions[session.id] = session }
        changed?()
        session.annotation = request.annotation
        session.log.append("lifecycle", "Opening \(package.manifest.title) (\(package.manifest.runtime), \(session.mode)).")
        guard request.operation != .build, let agent = request.agentID, package.manifest.permissions?.isEmpty == false else {
            let refusal: String? = request.operation == .build ? nil : await authorize(package)
            return await finishLaunch(session, request: request, replacing: old, refusal: refusal)
        }

        // Only the reply has a deadline. The session owns the single question and the lock until
        // the person answers or the session stops. A task group would wait for the dialog on exit.
        let question = PermissionQuestion(agent: agent, caller: caller, title: package.manifest.title)
        session.question = question
        return await withCheckedContinuation { reply in
            question.reply = reply
            question.deadline = Task { [weak self, weak session, permissionSleep] in
                do { try await permissionSleep(.seconds(15)) } catch { return }
                guard let self, let session, session.question === question, !Task.isCancelled else { return }
                question.respond(self.pending(session, for: request, caller: caller))
            }
            question.ask = Task { [weak self, weak session, weak question, authorize] in
                guard !Task.isCancelled else { return }
                // Bind the sheet to the revision as opened, before it becomes actionable.
                _ = await session?.revision.value
                guard !Task.isCancelled else { return }
                let refusal = await Self.$permissionQuestion.withValue(question) { await authorize(package) }
                guard let self, let session, let question, session.question === question, !Task.isCancelled else { return }
                question.deadline?.cancel()
                session.question = nil
                if refusal == nil, question.hasForegroundRequest { session.mode = "foreground" }
                let response = await self.finishLaunch(session, request: request, replacing: old, refusal: refusal)
                question.finish(response)
                if question.notify, session.state != "stopped" {
                    let outcome = response.failure.map { "could not open. \($0)" } ?? "opened. Continue with this session."
                    let note = "“\(package.manifest.title)” (session \(session.id)) \(outcome)"
                    if session.state == "running" { self.idle.started(session.id, caller: caller, agentID: agent, at: self.now()) }
                    self.answers[caller, default: []].append(.init(sessionID: session.id, agentID: agent, note: note))
                }
            }
        }
    }

    private func finishLaunch(_ session: NoodletSession, request: AppletRequest,
                              replacing old: (any NoodletEnginePage)?, refusal: String?) async -> AppletResponse {
        let package = session.package
        do {
            guard session.state == "starting" else { throw session.notRunning }
            if let refusal { throw AppletError(refusal, code: "permission-denied") }
            if request.operation == .build {
                session.state = "built"
                session.lock = nil
                return status(session)
            }
            let log = session.log
            let bridge = NoodletBridge(
                store: SessionStore(session: session, secrets: library.secrets),
                localNetwork: package.manifest.permissions?.contains("local-network") == true,
                // Answered only with the page's own token, as not every engine says which frame asked.
                tokened: true, log: { log.append($0, $1) })
            bridge.host = { [weak session] operation, body in
                guard let session else { throw AppletError("Session ended.") }
                return try Self.answer(operation, body: body, for: session)
            }
            let foreground = session.mode == "foreground"
            let page = try engine.page(NoodletPageSetup(
                package: package, bridge: bridge, size: session.size,
                websiteData: session.viewer != nil ? library.root.appendingPathComponent("Viewers/\(session.id)") : NoodletSession.websiteData(of: package, test: session.isTest, root: library.root),
                foreground: foreground, testClock: session.testClock,
                scripts: bridge.recordingScripts(testClock: session.testClock), log: log, isTest: session.isTest, isViewer: session.viewer != nil,
                remembersPlace: !session.isTest && request.width == nil && request.height == nil))
            page.failed = { [weak self, weak session] message in
                guard let session else { return }
                session.stop()
                session.state = "failed"
                session.failure = message
                _ = self?.status(session)
                self?.changed?()
            }
            page.closed = { [weak self, weak session] in
                guard let session else { return }
                session.stop()
                _ = self?.status(session)
                self?.changed?()
            }
            session.page = page
            prepared?(session)
            page.setMuted(!foreground)
            if !foreground { log.append("audio", "Muted: \(AppletFormat.indefinite) makes sound only while it is in the foreground.") }
            try await page.load(replacing: old)
            guard session.state == "starting" else { throw session.notRunning }
            session.state = "running"
            if session.viewer != nil { session.expireUnwatched(after: .seconds(30)) }
            log.append("lifecycle", "Ready.")
            session.watchForFreezes()
            if foreground { library.remember(package, at: now()) }
            changed?()
            return status(session)
        } catch {
            let cancelled = session.state == "stopped"
            session.log.append("error", error.localizedDescription)
            session.stop()
            session.state = cancelled ? "stopped" : "failed"
            if !cancelled { session.failure = error.localizedDescription }
            changed?()
            var response = status(session)
            response.errorCode = (error as? AppletError)?.code
            response.error = "\(error.localizedDescription) Session: \(session.id.uuidString)."
            return response
        }
    }

    /// What the page asks of the session it runs in: how it draws, and the sound a recording hears.
    private static func answer(_ operation: String, body: [String: Any], for session: NoodletSession) throws -> Any {
        switch operation {
        case "rendering":
            let data = try JSONSerialization.data(withJSONObject: body["state"] ?? [:])
            session.page?.rendering = try JSONDecoder().decode(AppletRenderingState.self, from: data)
            return true
        case "sound":
            guard let sink = session.soundSink else { return false }
            guard let samples = NoodletSound.samples(body["pcm"]), let at = body["at"] as? Double
            else { throw AppletError("Sound must be base64 16-bit stereo within 2 MiB.") }
            sink(samples, at)
            return true
        default: throw NoodletBridge.unknownOperation
        }
    }

    private func show(_ session: NoodletSession) throws {
        guard session.state == "running" else {
            throw session.notRunning
        }
        session.page?.show()
        session.mode = "foreground"
        library.remember(session.package, at: now())
    }

    @discardableResult func status(_ session: NoodletSession) -> AppletResponse {
        var response = (try? packageInfo(session.package)) ?? AppletResponse()
        if session.streamed { response.features = [AppletResponse.sharedStreamFeature] }
        response.sessionID = session.id
        response.state = session.state
        response.failure = session.failure
        response.mode = session.mode
        response.dataScope = session.isTest ? "test" : "user"
        response.testClock = session.testClock
        response.viewAvailable = session.state == "running" && session.page != nil
        response.screenFrame = session.page?.screenFrame
        response.windowFrame = session.page?.windowFrame
        response.rendering = session.page?.rendering
        response.path = session.package.url.path
        response.capabilities = capabilities
        if session.testClock { response.capabilities?.append("step") }
        if session.viewer != nil {
            response.features = [AppletResponse.viewerFeature]
            response.changeCursor = cursor
            return response
        }
        let directory = library.root.appendingPathComponent("Sessions")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(SessionRecord(owner: session.owner, response: response)) {
            try? data.write(to: directory.appendingPathComponent("\(session.id.uuidString).json"), options: .atomic)
        }
        return response
    }

    /// Keeps a capture; a presented one is also the noodlet's preview.
    private func save(_ png: Data, session: NoodletSession, preview: Bool) throws -> URL {
        let directory = library.root.appendingPathComponent("Captures")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(UUID().uuidString).png")
        try png.write(to: url, options: .atomic)
        guard preview else { return url }
        let thumbnails = library.root.appendingPathComponent("Thumbnails")
        try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        try png.write(to: thumbnails.appendingPathComponent("\(session.package.key).png"), options: .atomic)
        try presented?(session, png)
        changed?()
        return url
    }

    private func archiveURL(_ package: NoodletPackage, revision: String) -> URL {
        library.root.appendingPathComponent("Archives")
            .appendingPathComponent("\(package.key).\(revision).deflate.noodletarchive")
    }

    /// Only the first archive read starts work. Older devices poll the same artifact until ready.
    private func startPacking(_ archive: Archive, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        packing[url] = .some(nil)
        let write = pack
        Task {
            do {
                // An old grant may first ask for its archive after the bot has edited the source.
                let package = archive.package
                guard try await checksums.snapshot(package).revision == archive.revision else {
                    throw AppletError("The noodlet has changed. Open it again.")
                }
                let staging = directory.appendingPathComponent(".\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: staging) }
                try await Task.detached { try write(package, staging) }.value
                guard try await checksums.snapshot(package).revision == archive.revision else {
                    throw AppletError("The noodlet changed while packing. Open it again.")
                }
                try FileManager.default.moveItem(at: staging, to: url)
                for old in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                    where old.hasPrefix(package.key + ".") && old != url.lastPathComponent {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(old))
                }
                packing[url] = nil
            } catch { packing[url] = error }
        }
    }

    private func register(_ url: URL, owner: String, archive: Archive? = nil) -> UUID {
        let id = UUID()
        artifacts[id] = (owner, url, archive)
        return id
    }
}

private struct SessionRecord: Codable {
    let owner: String
    var response: AppletResponse
}
