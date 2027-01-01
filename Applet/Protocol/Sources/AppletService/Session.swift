// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletWeb

/// A single permission decision can outlive the command that opened this session.
@MainActor final class PermissionQuestion {
    let title: String
    let agent: UUID
    let caller: String
    var ask: Task<Void, Never>?
    var deadline: Task<Void, Never>?
    var reply: CheckedContinuation<AppletResponse, Never>?
    var notify = false
    var visible: AppletPermissionQuestion?
    var decide: (@MainActor (Bool) -> Bool)?

    /// Consume the answer on the same actor as the Mac sheet, before any suspension.
    func answer(_ reply: AppletPermissionAnswer) -> Bool {
        guard visible?.id == reply.id, let decide else { return false }
        self.decide = nil
        visible = nil
        return decide(reply.allow)
    }
    var focus: (@MainActor () -> Void)?
    private var foregroundReplies: [CheckedContinuation<AppletResponse, Never>] = []
    var hasForegroundRequest: Bool { !foregroundReplies.isEmpty }
    var retirePrevious: (() -> Void)?

    init(agent: UUID, caller: String, title: String) {
        self.title = title
        self.agent = agent
        self.caller = caller
    }

    /// Only the bot has a deadline. Every Library open waits for the same final result.
    func joinFromLibrary() async -> AppletResponse {
        await withCheckedContinuation {
            foregroundReplies.append($0)
            focus?()
        }
    }

    func respond(_ response: AppletResponse) {
        reply?.resume(returning: response)
        reply = nil
    }

    func finish(_ response: AppletResponse) {
        retirePrevious?()
        retirePrevious = nil
        respond(response)
        for waiting in foregroundReplies { waiting.resume(returning: response) }
        foregroundReplies.removeAll()
        visible = nil
        decide = nil
        focus = nil
    }

    func cancel() {
        deadline?.cancel()
        ask?.cancel()
        finish(AppletResponse(error: "Session closed before permission was given.", errorCode: "session-not-running"))
    }
}

/// One run of a noodlet: its page in the host's engine, its log, and whose it is.
@MainActor public final class NoodletSession {
    public let id = UUID(), package: NoodletPackage, owner: String, log: AppletLog, dataRoot: URL
    var streamed = false
    let viewer: AppletStoreContext?
    var usageRoots = [URL]()
    var saved: ((NoodletStoreCall) -> Void)?
    var ended: (() -> Void)?
    var attachmentDeadline: Task<Void, Never>?
    var awaitingReturn = false
    var gracePeriod: Duration = .seconds(120)
    var openedLocally = false
    /// A separate, offline page opened by the embedding app for the Mac owner's device.
    public var isLocalViewer: Bool { openedLocally && viewer?.localOwner == true }
    var personalViewer: AppletStoreContext? { isLocalViewer ? nil : viewer }
    var usedPersonal = false
    var lock: InstanceLock?
    var question: PermissionQuestion?
    public internal(set) var state = "starting"
    public internal(set) var mode: String
    /// Read from every file off the main thread, so a big noodlet comes up at once.
    let revision: Task<String, Never>
    public internal(set) var failure: String?
    let createdAt = Date()
    public let testClock: Bool
    public var isActive: Bool { ["starting", "running"].contains(state) }
    /// A test session's data is fixed when it starts.
    var isTest: Bool { dataRoot.lastPathComponent == "Testing" }
    public let size: CGSize
    public internal(set) var page: (any NoodletEnginePage)?
    public internal(set) var recording: (any NoodletRecording)? { didSet { updateWatched() } }
    /// The short video a host films of the noodlet since it was presented.
    public var previewing: Task<Void, Never>? { didSet { updateWatched() } }
    /// The live view, and while one is watched bots cannot drive this session.
    public internal(set) var liveView: (any NoodletLiveView)? { didSet { updateWatched() } }
    /// Where the page's sound goes while a recording listens, and when it was heard.
    var soundSink: (([Int16], Double) -> Void)?
    var responsiveness = NoodletResponsiveness()
    private var frozen = false
    private var freezes = NoodletFreezes()
    /// Asks a headless page every second whether it still answers.
    private(set) var watching: Task<Void, Never>?
    /// Set when Noodle opened it from a conversation, which its annotations go to.
    public var annotation: AppletAnnotation?

    init(package: NoodletPackage, owner: String, mode: String, size: CGSize, root: URL,
         testClock: Bool = false, viewer: AppletStoreContext? = nil, revision: @escaping @Sendable (NoodletPackage) async -> String = { $0.revision }) throws {
        self.package = package
        self.owner = owner
        self.mode = mode
        self.testClock = testClock
        self.viewer = viewer
        self.size = size
        self.revision = Task.detached { await revision(package) }
        dataRoot = try Self.dataRoot(of: package, test: mode == "headless", root: root)
        log = AppletLog(url: root.appendingPathComponent("Logs/\(id.uuidString).jsonl"))
        if viewer == nil { lock = try InstanceLock(location: package.url, directory: root.appendingPathComponent("Locks")) }
    }

    /// Where a noodlet keeps its data: its test runs apart from everything else.
    public static func dataRoot(of package: NoodletPackage, test: Bool, root: URL) throws -> URL {
        let url = root.appendingPathComponent("Data/\(package.key)/\(test ? "Testing" : "User")")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Where the engine keeps the page's web storage, apart for test runs as its data is.
    static func websiteData(of package: NoodletPackage, test: Bool, root: URL) -> URL {
        root.appendingPathComponent("Website/\(package.key)/\(test ? "Testing" : "User")")
    }

    /// Has a headless page that keeps freezing stopped: nobody sees it, and what it does to the graphics chip or a
    /// processor slows everything else down. One on the person's own data may hold what they have not saved, so it is
    /// left alone.
    func watchForFreezes() {
        guard isTest else { return }
        responsiveness.began = .now
        responsiveness.drawn = true
        watching = Task { [weak self] in
            while !Task.isCancelled, self?.check(at: .now) != nil { try? await Task.sleep(for: .seconds(1)) }
        }
    }

    /// Asks the page a question unless one is still unanswered, and counts it frozen once it leaves that too long.
    func check(at now: ContinuousClock.Instant) {
        guard state == "running", let page else { return }
        guard responsiveness.asked != nil else {
            responsiveness.asked = now
            Task { [weak self] in
                await page.answer()
                self?.responsiveness.asked = nil
                self?.frozen = false
            }
            return
        }
        guard !frozen, responsiveness.notice(at: now) == .notResponding else { return }
        frozen = true
        // A recording goes on whatever happens, and says itself that the page froze.
        guard recording == nil, previewing == nil else { return freezes = NoodletFreezes() }
        if freezes.again(at: now) {
            page.failed?("""
                Stopped: this \(AppletFormat.noun) froze \(NoodletFreezes.limit) times in \(NoodletFreezes.window.components.seconds) seconds, \
                which can slow down the whole computer. Keep every GPU draw and stretch of script short, wait for each \
                draw to finish, and leave a gap before the next.
                """)
        }
    }

    /// Why the page can no longer be used, with what ended it.
    var notRunning: AppletError {
        AppletError("Session \(id) (\(mode)) is \(state).\(failure.map { " \($0)" } ?? "")", code: "session-not-running")
    }

    private func updateWatched() {
        page?.watched = recording != nil || previewing != nil || liveView?.isWatched == true
    }

    /// A live view's viewers came or went.
    public func watchingChanged() {
        updateWatched()
        if viewer != nil && isActive {
            attachmentDeadline?.cancel()
            awaitingReturn = liveView?.isWatched != true
            if awaitingReturn { expireUnwatched(after: gracePeriod) }
        }
    }

    func expireUnwatched(after duration: Duration) {
        attachmentDeadline?.cancel()
        attachmentDeadline = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            if !Task.isCancelled, self?.liveView?.isWatched != true { self?.stop() }
        }
    }

    /// What the noodlet shows, with its latest changes drawn, `width` pixels wide or at its own size.
    public func picture(width: Int? = nil) async throws -> NoodletPicture {
        try await runningPage().picture(width: width)
    }

    /// The page, once it is up.
    public func runningPage() throws -> any NoodletEnginePage {
        guard state == "running" else { throw notRunning }
        guard let page else { throw AppletError("The \(AppletFormat.noun) has no running view.") }
        return page
    }

    func evaluate(_ source: String) async throws -> String {
        guard let page else { throw AppletError("No runner is attached.") }
        do { return try await page.evaluate(source) } catch {
            // Stopped while it ran the script, it says why rather than only that it stopped.
            throw state == "failed" ? notRunning : error
        }
    }

    /// How a recording films this noodlet frame by frame on a clock of its own. A test clock
    /// belongs to step, so a noodlet on one is recorded as it runs.
    /// `slowed` times slower than it runs, with every frame still its own.
    public func film(slowed: Int32 = 1) -> NoodletFilm? {
        guard !testClock else {
            log.append("recording", "Recording in real time: the \(AppletFormat.noun) runs on a test clock.")
            return nil
        }
        return NoodletFilm(
            begin: { [weak self] framesPerSecond in
                guard let self, self.page != nil else { return false }
                do {
                    _ = try await self.evaluate("return await window.__noodletAnimation.film.begin(\(framesPerSecond * slowed))")
                    self.log.append("recording", "Filming frame by frame on the \(AppletFormat.noun)'s own clock.")
                    return true
                } catch {
                    self.log.append("recording", "Recording in real time: \(error.localizedDescription)")
                    return false
                }
            },
            advance: { [weak self] in
                guard let self else { throw AppletError("Session ended.") }
                _ = try await self.evaluate("return await window.__noodletAnimation.film.frame()")
            },
            end: { [weak self] in
                guard let self else { return }
                do { _ = try await self.evaluate("return window.__noodletAnimation.film.end()") } catch {
                    self.log.append("recording", "The \(AppletFormat.noun) may not have its own clock back: \(error.localizedDescription)")
                }
            })
    }

    /// Hands the noodlet's sound to the recording. A noodlet that cannot be heard still records a
    /// video; the log says why it has no sound. Its mute stays: the engine still renders what a muted
    /// page plays, so a recording hears it while nobody else does.
    func listen(_ recording: any NoodletRecording) async {
        soundSink = { [weak recording] samples, at in recording?.appendAudio(samples, at: at) }
        do { _ = try await evaluate("return window.__noodletSound?.start() ?? false") } catch {
            log.append("recording", "Recording without sound: \(error.localizedDescription)")
        }
    }

    /// Returns once the page has handed over everything it played.
    func stopListening() async {
        defer { soundSink = nil }
        do { _ = try await evaluate("return await window.__noodletSound?.stop() ?? false") } catch {
            log.append("recording", "The end of the sound may be missing: \(error.localizedDescription)")
        }
    }

    /// Ends the video being filmed since the noodlet was presented, if any, which leaves it without one.
    public func stopFilming() async {
        previewing?.cancel()
        await previewing?.value
    }

    func stop() {
        if viewer != nil { state = "stopped" }
        attachmentDeadline?.cancel()
        watching?.cancel()
        previewing?.cancel()
        recording?.cancel()
        recording = nil
        page?.stop()
        page = nil
        liveView?.stop()
        liveView = nil
        lock = nil
        state = "stopped"
        question?.cancel()
        question = nil
        log.append("lifecycle", "Stopped.")
        ended?()
        ended = nil
    }
}

/// How a recording takes over a page's clock: `begin` with the film's frames a second, whether it
/// could; `advance` by one frame; `end` gives the page its own clock back.
public struct NoodletFilm {
    public var begin: @MainActor (Int32) async -> Bool
    public var advance: @MainActor () async throws -> Void
    public var end: @MainActor () async -> Void

    public init(begin: @escaping @MainActor (Int32) async -> Bool, advance: @escaping @MainActor () async throws -> Void,
                end: @escaping @MainActor () async -> Void) {
        self.begin = begin
        self.advance = advance
        self.end = end
    }
}

/// A recording of a session as a host writes it, as an MP4 with the page's sound.
@MainActor public protocol NoodletRecording: AnyObject {
    var url: URL { get }
    /// The time ran out before its script did.
    var isCut: Bool { get }
    /// What to tell whoever asked for it when the page froze while it was filmed.
    var freezes: String? { get }
    /// Starts filming, taking each frame with `picture`, for `duration` seconds, or at most that when `take` says
    /// when to stop.
    func start(picture: @escaping @MainActor () async throws -> NoodletPicture, duration: Double, take: PageTake?)
    /// Waits for it to end by itself: with its script, or once its time is up.
    func played() async
    /// Interleaved stereo samples the page played, and when it played them.
    func appendAudio(_ samples: [Int16], at: Double)
    func finish() async throws
    func cancel()
}

/// A live view of a session a host shows to people watching it from their devices.
@MainActor public protocol NoodletLiveView: AnyObject {
    var isWatched: Bool { get }
    func attach(_ socket: SurfaceSocket)
    func stop()
}

/// A person can adopt a running bot page before it has accessed its sandbox.
@MainActor final class SessionStore: NoodletStore {
    weak var session: NoodletSession?
    let secrets: AppletSecrets
    nonisolated let supportsPersonalStore: Bool

    init(session: NoodletSession, secrets: AppletSecrets) {
        self.session = session
        self.secrets = secrets
        supportsPersonalStore = session.viewer != nil || !session.streamed
    }

    func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
        guard let session, session.isActive else { throw AppletError("Session ended.") }
        if call.isPersonal && supportsPersonalStore { session.usedPersonal = true }
        let slot = session.personalViewer.map { "People/\($0.storeID)" } ?? (session.openedLocally ? "Local" : "Bots/" + NoodletPackage.digest(Data(session.owner.utf8)))
        let base = session.dataRoot.deletingLastPathComponent()
        let store = AppletDataStore(dataRoot: session.dataRoot,
            account: AppletSecrets.account(session.package, dataRoot: session.dataRoot), secrets: secrets,
            personalRoot: supportsPersonalStore ? base.appendingPathComponent(slot) : nil,
            allowsSecrets: !session.streamed)
        let answer = try await store.answer(call, context: session.viewer, usage: session.usageRoots)
        if call.isWrite, answer.value == .bool(true), !answer.repeated { session.saved?(call) }
        return answer.value
    }
}
