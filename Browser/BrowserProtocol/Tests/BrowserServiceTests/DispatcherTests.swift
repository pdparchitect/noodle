// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#endif
import XCTest

@testable import BrowserService

/// A tab that answers as a real engine's would, remembering what it was asked.
@MainActor final class StandInTab: BrowserEngineTab {
    let id: UUID
    let browserID: UUID
    weak var dispatcher: BrowserDispatcher?
    var info: BrowserTabInfo
    var page = BrowserPageState()
    var pageFrames: [String: BrowserFrame] = [:]
    var isStopped = false
    var history: Any?
    var pointerState = BrowserPointerState(x: 0, y: 0, visible: false, pressed: false)
    var dialog: BrowserDialog?
    var watched = false
    var attended = false
    var mediaResting = false
    var isShown = false
    var mustKeepRunning: Bool { dialog != nil || watched }
    /// What it did, in order.
    var did: [String] = []
    /// Each script it ran, and what to answer it with.
    var ran: [(source: String, arguments: [String: Any], frame: BrowserFrame?, world: BrowserScriptWorld)] = []
    var answer: (_ source: String, _ arguments: [String: Any], _ frame: BrowserFrame?) async throws -> Any? = { _, _, _ in nil }
    var attached: [URL] = []
    var delivered: [SurfaceInput] = []
    var muted: Bool?

    init(browserID: UUID, info: BrowserTabInfo, dispatcher: BrowserDispatcher?) {
        id = info.id; self.browserID = browserID; self.info = info; self.dispatcher = dispatcher
    }
    func navigate(_ url: URL) { did.append("navigate \(url.absoluteString)") }
    func goBack() { did.append("back") }
    func goForward() { did.append("forward") }
    func reload() { did.append("reload") }
    func stopLoading() { did.append("stopLoading") }
    func stop() { isStopped = true }
    func run(_ source: String, arguments: [String: Any], in frame: BrowserFrame?, world: BrowserScriptWorld, limit: Duration) async throws -> Any? {
        ran.append((source, arguments, frame, world))
        return try await answer(source, arguments, frame)
    }
    func movePointer(to point: CGPoint) throws { pointerState = .init(x: point.x, y: point.y, visible: true, pressed: false); did.append("move") }
    func pressPointer(count: Int) throws { did.append("press \(count)") }
    func releasePointer(count: Int) throws { did.append("release \(count)") }
    func clearPointer() { pointerState = .init(x: 0, y: 0, visible: false, pressed: false) }
    func press(_ key: String) throws { did.append("key \(key)") }
    func apply(_ input: SurfaceInput) throws { delivered.append(input) }
    func snapshot() async throws -> Data { Data("png".utf8) }
    func preview(of snapshot: Data) throws -> Data? { Data("jpeg".utf8) }
    func answerDialog(accept: Bool, text: String?) { did.append("dialog \(accept) \(text ?? "")"); dialog = nil }
    func attach(_ files: [URL], target: String, frame: String?) async throws { attached = files }
    func mute(_ muted: Bool) { self.muted = muted }
    func attend(for span: Duration) { attended = true }
    func endAttention() { attended = false }
}

@MainActor final class StandInEngine: BrowserEngine {
    weak var dispatcher: BrowserDispatcher?
    var removed: [UUID] = []
    var closed: [UUID] = []
    func makeTab(browserID: UUID, info: BrowserTabInfo) throws -> any BrowserEngineTab {
        StandInTab(browserID: browserID, info: info, dispatcher: dispatcher)
    }
    func removeWebsiteData(of browserID: UUID) async throws { removed.append(browserID) }
    func tabClosed(_ tabID: UUID) { closed.append(tabID) }
}

@MainActor private final class StandInLiveView: BrowserLiveViewing {
    var isWatched = false { didSet { if isWatched != oldValue { watchingChanged?(isWatched) } } }
    var watchingChanged: (@MainActor (Bool) -> Void)?
    func attach(_ socket: SurfaceSocket) { isWatched = true }
    func stop() { isWatched = false }
}

/// Every request is answered here, whatever engine the pages run in.
@MainActor final class DispatcherTests: XCTestCase {
    private static let hub = "hub"
    private let engine = StandInEngine()

    private func folder() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func dispatcher(_ library: BrowserLibrary) -> BrowserDispatcher {
        let dispatcher = BrowserDispatcher(library: library, hub: Self.hub, transferRoot: { library.root })
        dispatcher.engine = engine; engine.dispatcher = dispatcher
        addTeardownBlock { @MainActor in dispatcher.shutdown() }
        return dispatcher
    }
    private func open(_ dispatcher: BrowserDispatcher, name: String = "Work") async throws -> (browser: UUID, tab: StandInTab) {
        let id = try dispatcher.library.create(name: name).id
        let opened = try await dispatcher.perform(.init(.open, browserID: id))
        return (id, try XCTUnwrap(dispatcher.tabs[XCTUnwrap(opened.tabID)] as? StandInTab))
    }
    private func refused(_ dispatcher: BrowserDispatcher, _ request: BrowserRequest, file: StaticString = #filePath, line: UInt = #line) async -> String? {
        do { _ = try await dispatcher.perform(request); XCTFail("\(request.operation) was answered", file: file, line: line); return nil }
        catch { return error.localizedDescription }
    }

    func testABotDrivesATabThroughTheEngine() async throws {
        let dispatcher = dispatcher(BrowserLibrary(root: folder())), (id, tab) = try await open(dispatcher)
        func ask(_ operation: BrowserOperation, _ change: (inout BrowserRequest) -> Void = { _ in }) async throws -> BrowserResponse {
            var request = BrowserRequest(operation, browserID: id, tabID: tab.id); change(&request)
            return try await dispatcher.perform(request)
        }
        _ = try await ask(.navigate) { $0.url = "https://example.com/a" }
        _ = try await ask(.back); _ = try await ask(.forward); _ = try await ask(.reload)
        _ = try await ask(.key) { $0.text = "Enter" }
        XCTAssertEqual(tab.did, ["navigate https://example.com/a", "back", "forward", "reload", "key Enter"])
        tab.did = []
        tab.answer = { _, arguments, _ in arguments["target"] as? String == "#buy" ? ["x": 12, "y": 34.5] as [String: Any] : "[1,2]" }
        let clicked = try await ask(.click) { $0.target = "#buy"; $0.clickCount = 2 }
        XCTAssertEqual(tab.did, ["move", "press 1", "release 1", "press 2", "release 2"])
        XCTAssertEqual(clicked.pointer?.x, 12); XCTAssertEqual(clicked.pointer?.y, 34.5)
        XCTAssertEqual(tab.ran.last?.world, .control, "The page can see what finds a target")
        let value = try await ask(.eval) { $0.text = "return [1, 2]" }
        XCTAssertEqual(value.text, "[1,2]")
        XCTAssertEqual(tab.ran.last?.world, .page)
        _ = try await ask(.fill) { $0.target = "#name"; $0.text = "Ada" }
        XCTAssertEqual(tab.ran.last?.arguments["text"] as? String, "Ada")
        let gone = await refused(dispatcher, { var r = BrowserRequest(.eval, browserID: id, tabID: tab.id); r.text = "1"; r.frame = "gone"; return r }())
        XCTAssertEqual(gone, "Frame is no longer available. Inspect the page again.")
        _ = try await ask(.close)
        XCTAssertTrue(tab.isStopped); XCTAssertTrue(dispatcher.tabs.isEmpty); XCTAssertEqual(engine.closed, [tab.id])
    }

    /// A page that keeps opening windows that each wait on a dialog can't keep more than a browser's pages running, and
    /// a dialog nobody answers doesn't keep its tab open for ever.
    func testDialogsNobodyAnswersHoldNeitherPagesNorTabs() async throws {
        let dispatcher = dispatcher(BrowserLibrary(root: folder())), (id, first) = try await open(dispatcher)
        first.dialog = BrowserDialog(kind: "alert", message: "Hi", origin: "https://example.com")
        var opened = [first]
        for _ in 1..<20 {
            let tab = try XCTUnwrap(dispatcher.makeTab(browserID: id) as? StandInTab)
            tab.dialog = BrowserDialog(kind: "alert", message: "Hi", origin: "https://example.com")
            opened.append(tab)
        }
        XCTAssertLessThanOrEqual(opened.filter { !$0.isStopped }.count, BrowserLimits.runningPages + 1)
        let later = Date().addingTimeInterval(3600)
        dispatcher.expireTabs(unusedFor: 60, now: later)
        dispatcher.expireTabs(unusedFor: 60, now: later.addingTimeInterval(120))
        XCTAssertEqual(try dispatcher.library.profile(id).tabs.count, 0, "Unused tabs close, dialog or not")
    }

    func testOneRequestAtATimeUsesABrowserButADialogCanStillBeAnswered() async throws {
        let dispatcher = dispatcher(BrowserLibrary(root: folder())), (id, tab) = try await open(dispatcher)
        var release: CheckedContinuation<Void, Never>?
        tab.answer = { [unowned tab] _, _, _ in
            await withCheckedContinuation { release = $0; tab.dialog = BrowserDialog(kind: "confirm", message: "Sure?", origin: "example.com") }
            return "true"
        }
        var ask = BrowserRequest(.eval, browserID: id, tabID: tab.id); ask.text = "return confirm('Sure?')"
        let asking = Task { try await dispatcher.perform(ask) }
        while release == nil { await Task.yield() }
        let busy = await refused(dispatcher, .init(.reload, browserID: id, tabID: tab.id))
        XCTAssertEqual(busy, "Another operation is using this browser. Retry after it finishes.")
        let status = try await dispatcher.perform(.init(.status, browserID: id, tabID: tab.id))
        XCTAssertEqual(status.dialog?.message, "Sure?")
        var reply = BrowserRequest(.dialog, browserID: id, tabID: tab.id); reply.accept = true
        _ = try await dispatcher.perform(reply)
        XCTAssertEqual(tab.did.last, "dialog true ")
        release?.resume()
        let answer = try await asking.value
        XCTAssertEqual(answer.text, "true")
        _ = try await dispatcher.perform(.init(.reload, browserID: id, tabID: tab.id))
    }

    func testABrowserAtItsTabLimitTellsTheBotAndRefusesPopups() async throws {
        let library = BrowserLibrary(root: folder()), dispatcher = dispatcher(library), (id, tab) = try await open(dispatcher)
        var full = try library.profile(id)
        full.tabs += (1..<BrowserLimits.tabs).map { _ in BrowserTabInfo() }; try library.update(full)
        let message = await refused(dispatcher, .init(.open, browserID: id))
        XCTAssertEqual(message, BrowserDispatcher.botTabLimit)
        var told: [String] = []
        dispatcher.failed = { told.append($0) }
        func popup(seen: Bool) -> (any BrowserEngineTab)? {
            dispatcher.popup(from: tab, seen: seen) { StandInTab(browserID: id, info: $0, dispatcher: dispatcher) }
        }
        XCTAssertNil(popup(seen: false)); XCTAssertEqual(tab.info.error, BrowserDispatcher.botTabLimit); XCTAssertEqual(told, [])
        XCTAssertNil(popup(seen: true)); XCTAssertEqual(told, [BrowserDispatcher.tabLimitReached])
    }

    /// A tab that a bot's page opens is the bot's to close, and to finish signing in with.
    func testAPopupBelongsToTheBotWhosePageOpenedIt() async throws {
        let library = BrowserLibrary(root: folder()), dispatcher = dispatcher(library), id = try library.create(name: "Work").id, bot = UUID()
        var request = BrowserRequest(.open, browserID: id); request.agentID = bot
        let response = try await dispatcher.perform(request)
        let opened = try XCTUnwrap(dispatcher.tabs[XCTUnwrap(response.tabID)])
        let popup = try XCTUnwrap(dispatcher.popup(from: opened, seen: false) { StandInTab(browserID: id, info: $0, dispatcher: dispatcher) })
        XCTAssertEqual(popup.info.openedBy, bot); XCTAssertTrue(popup.attended)
        XCTAssertEqual(try library.profile(id).tabs.map(\.id), [opened.id, popup.id])
    }

    func testFilesPassThroughTheStagingFolder() async throws {
        let library = BrowserLibrary(root: folder()), dispatcher = dispatcher(library), (id, tab) = try await open(dispatcher), staging = folder()
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        func transfer(_ operation: BrowserOperation, _ change: (inout BrowserRequest) -> Void = { _ in }) throws -> (BrowserRequest, URL) {
            var request = BrowserRequest(operation, browserID: id, tabID: operation == .download ? nil : tab.id)
            request.transferID = UUID(); change(&request)
            return (request, try BrowserTransferFiles.staging(root: staging, id: request.transferID!, create: true))
        }
        let (shot, picture) = try transfer(.screenshot)
        let taken = try await dispatcher.perform(shot, stagingRoot: staging)
        XCTAssertEqual(taken.byteCount, 3); XCTAssertEqual(try Data(contentsOf: picture), Data("png".utf8))

        let (upload, source) = try transfer(.upload) { $0.target = "#file"; $0.filename = "../notes.txt" }
        try Data("hello".utf8).write(to: source)
        let sent = try await dispatcher.perform(upload, stagingRoot: staging)
        XCTAssertEqual(sent.byteCount, 5); XCTAssertEqual(sent.filename, "notes.txt")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(tab.attached.first)), Data("hello".utf8))
        XCTAssertTrue(tab.attached[0].path.hasPrefix(library.root.path), "The page reads the staged copy, which is deleted")

        let token = NSObject(), key = ObjectIdentifier(token)
        dispatcher.track(key, browserID: id)
        try Data("report".utf8).write(to: XCTUnwrap(dispatcher.downloadDestination(for: key, suggestedFilename: "report.pdf")))
        let record = try XCTUnwrap(library.profile(id).downloads.first)
        let (early, _) = try transfer(.download) { $0.fileID = record.id }
        do { _ = try await dispatcher.perform(early, stagingRoot: staging); XCTFail("Handed over a download still arriving") } catch {}
        dispatcher.downloadFinished(key, error: nil)
        let (download, copy) = try transfer(.download) { $0.fileID = record.id }
        let got = try await dispatcher.perform(download, stagingRoot: staging)
        XCTAssertEqual(got.filename, "report.pdf"); XCTAssertEqual(try Data(contentsOf: copy), Data("report".utf8))
    }

    /// Someone watching live signs in; bots are kept off until the password is emptied, and one that cannot be
    /// emptied takes its page with it.
    func testSigningInWhileWatchedKeepsThePasswordFromBots() async throws {
        let dispatcher = dispatcher(BrowserLibrary(root: folder())), (id, tab) = try await open(dispatcher), view = StandInLiveView()
        let unwatched = await refused(dispatcher, .init(.signInForm, browserID: id))
        XCTAssertEqual(unwatched, "Open the browser live to sign in.")
        let without = try await dispatcher.perform(.init(.list))
        XCTAssertNil(without.features, "A host without live views offers them")
        dispatcher.liveView = { _ in view }
        let with = try await dispatcher.perform(.init(.list))
        XCTAssertEqual(with.features, [SurfaceSocket.feature, BrowserSignInForm.feature])
        view.watchingChanged = nil
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Self.stream, 0, &ends), 0)
        defer { close(ends[1]) }
        let socket = SurfaceSocket(fd: ends[0])
        defer { socket.close() }
        _ = try await dispatcher.perform(.init(.surfaceStream, browserID: id, tabID: tab.id), surface: socket)
        XCTAssertTrue(tab.watched)
        let person = await refused(dispatcher, .init(.reload, browserID: id, tabID: tab.id))
        XCTAssertEqual(person, "A person is using this browser right now. Try again when they're done.")

        var cleared = false
        tab.answer = { _, arguments, _ in
            switch arguments["mode"] as? String {
            case "find": return ["origin": "https://login.example.com", "score": 5, "document": "d",
                                 "fields": [["kind": "username", "label": "Email", "length": 0], ["kind": "password"]]] as [String: Any]
            case "fill": return ["submitted": true]
            default:
                guard cleared else { throw BrowserError("Stuck") }
                return true
            }
        }
        let found = try await dispatcher.perform(.init(.signInForm, browserID: id))
        let form = try XCTUnwrap(found.signInForm)
        XCTAssertEqual(form.host, "login.example.com"); XCTAssertTrue(form.secure); XCTAssertEqual(form.fields.map(\.kind), [.username, .password])
        var fill = BrowserRequest(.signInFill, browserID: id)
        fill.signIn = BrowserSignInValues(token: form.token, username: "ada", password: "secret", submit: true)
        let filled = try await dispatcher.perform(fill)
        XCTAssertEqual(filled.submitted, true)
        XCTAssertEqual(tab.ran.last?.world, .control, "The page can read what is filled in")

        view.isWatched = false
        let clearing = await refused(dispatcher, .init(.reload, browserID: id, tabID: tab.id))
        XCTAssertEqual(clearing, "A person is using this browser right now. Try again when they're done.")
        for _ in 0..<1000 where !tab.isStopped { await Task.yield() }
        XCTAssertTrue(tab.isStopped, "A bot gets a page still holding a password")
        cleared = true
        while (try? await dispatcher.perform(.init(.reload, browserID: id, tabID: tab.id))) == nil { await Task.yield() }
        XCTAssertFalse(dispatcher.tabs[tab.id] === tab)
    }
    #if canImport(Darwin)
    private static let stream = SOCK_STREAM
    #else
    private static let stream = Int32(SOCK_STREAM.rawValue)
    #endif

    /// Nobody signs in to a page a bot could have left something in, until it loads again.
    func testAPageABotScriptedIsNotSignedInTo() async throws {
        let dispatcher = dispatcher(BrowserLibrary(root: folder())), (id, tab) = try await open(dispatcher)
        var request = BrowserRequest(.eval, browserID: id, tabID: tab.id); request.text = "return 1"
        _ = try await dispatcher.perform(request)
        do { _ = try await tab.findSignIn(); XCTFail("Signed in to a scripted page") } catch { XCTAssertEqual(error.localizedDescription, StandInTab.signInBotScripted) }
        tab.page.committed()
        do { _ = try await tab.findSignIn(); XCTFail("Found a form") } catch { XCTAssertEqual(error.localizedDescription, "No sign-in fields were found on this page.") }
    }

    func testAVisitIsRecordedOnceAndItsTitleFollows() async throws {
        let library = BrowserLibrary(root: folder()), dispatcher = dispatcher(library), (id, tab) = try await open(dispatcher)
        tab.pageStarted()
        tab.info.url = "https://example.com/"; tab.info.title = "Loading"; tab.info.loading = true; tab.pageChanged()
        XCTAssertEqual(try library.history(id).total, 0, "A page still loading is history")
        tab.page.finishedLoading(); tab.info.loading = false; tab.pageChanged()
        tab.info.title = "Example"; tab.pageChanged(); tab.pageChanged()
        XCTAssertEqual(try library.history(id).entries.map(\.title), ["Example"])
        tab.info.url = "https://example.com/next"; tab.pageChanged()
        XCTAssertEqual(try library.history(id).total, 2)
    }

    func testDeletingABrowserEndsItsPagesDownloadsAndData() async throws {
        let library = BrowserLibrary(root: folder()), dispatcher = dispatcher(library), (id, tab) = try await open(dispatcher)
        var cancelled = false
        let token = NSObject()
        dispatcher.track(ObjectIdentifier(token), browserID: id, cancel: { cancelled = true })
        _ = try await dispatcher.perform(.init(.delete, browserID: id))
        XCTAssertTrue(tab.isStopped); XCTAssertTrue(cancelled); XCTAssertEqual(engine.removed, [id]); XCTAssertEqual(engine.closed, [tab.id])
        XCTAssertTrue(library.profiles.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(id.uuidString.lowercased()).path))
    }

    func testAHostWithoutOutsideAppsServesNone() async throws {
        let dispatcher = dispatcher(BrowserLibrary(root: folder()))
        do {
            _ = try await dispatcher.performExternal(.init(.list), from: "App", stagingRoot: { self.folder() }) { XCTFail("Asked"); return UUID() }
            XCTFail("Served")
        } catch { XCTAssertEqual(error.localizedDescription, "External tools are unavailable.") }
    }

    func testBrowsersTheHubMakesOrUsesAreListedAsHub() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root)
        let dispatcher = dispatcher(library)
        var create = BrowserRequest(.create); create.profile = BrowserDraft(name: "Hub made")
        let made = try await dispatcher.perform(create, caller: Self.hub).browser!
        XCTAssertEqual(try library.profile(made.id).hub, true)
        let own = try await dispatcher.perform(create, caller: "noodle").browser!
        XCTAssertNil(try library.profile(own.id).hub)
        // Made by the Hub before it said so: the Hub only ever uses its own.
        let earlier = try library.create(name: "Earlier")
        _ = try await dispatcher.perform(.init(.bookmarks, browserID: earlier.id), caller: "noodle")
        XCTAssertNil(try library.profile(earlier.id).hub)
        _ = try await dispatcher.perform(.init(.bookmarks, browserID: earlier.id), caller: Self.hub)
        XCTAssertEqual(try library.profile(earlier.id).hub, true)
    }

    func testOnlyTheHubSaysWhomABrowserIsKeptFor() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root)
        let dispatcher = dispatcher(library), made = try library.create(name: "Work")
        var set = BrowserRequest(.setOwner, browserID: made.id)
        set.owner = BrowserOwner(id: UUID(), name: "Eve")
        do { _ = try await dispatcher.perform(set, caller: "noodle"); XCTFail("Noodle said whom a browser is for") } catch {}
        XCTAssertNil(try library.profile(made.id).hubOwner)
        let ada = BrowserOwner(id: UUID(), name: "Ada")
        set.owner = ada
        _ = try await dispatcher.perform(set, caller: Self.hub)
        XCTAssertEqual(try library.profile(made.id).hubOwner, ada)
        let listed = try await dispatcher.perform(.init(.list), caller: Self.hub).browsers
        XCTAssertEqual(listed?.first?.owner, ada)
        set.owner = nil
        _ = try await dispatcher.perform(set, caller: Self.hub)
        XCTAssertNil(try library.profile(made.id).hubOwner)
        let cleared = try await dispatcher.perform(.init(.list), caller: "noodle").browsers
        XCTAssertEqual(cleared?.first?.hub, true, "Still the Hub's, for nobody")
    }

    func testRecordCommandsRespectPauseAndProfileOwnership() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root), a = try library.create(name: "A"), b = try library.create(name: "B")
        let dispatcher = dispatcher(library)
        var add = BrowserRequest(.bookmarkAdd, browserID: a.id); add.url = "https://example.com"; add.title = "Example"
        let response = try await dispatcher.perform(add)
        let bookmark = try XCTUnwrap(response.bookmark)
        var update = BrowserRequest(.bookmarkUpdate, browserID: b.id); update.bookmarkID = bookmark.id; update.title = "Wrong profile"
        do { _ = try await dispatcher.perform(update); XCTFail("Cross-profile bookmark changed") } catch {}
        update.browserID = a.id; update.title = "Saved"
        let edited = try await dispatcher.perform(update); XCTAssertEqual(edited.bookmark?.title, "Saved")
        _ = try library.recordVisit(a.id, url: "https://example.com", title: "Visited")
        try dispatcher.setPaused(true, browserID: a.id)
        for request in [add, update] {
            do { _ = try await dispatcher.perform(request); XCTFail("Paused bookmark mutation") } catch {}
        }
        var remove = BrowserRequest(.bookmarkRemove, browserID: a.id); remove.bookmarkID = bookmark.id
        do { _ = try await dispatcher.perform(remove); XCTFail("Paused bookmark removal") } catch {}
        let saved = try await dispatcher.perform(.init(.bookmarks, browserID: a.id))
        XCTAssertEqual(saved.totalCount, 1); XCTAssertEqual(saved.limit, 50); XCTAssertEqual(saved.offset, 0)
        let visits = try await dispatcher.perform(.init(.history, browserID: a.id))
        XCTAssertEqual(visits.history?.first?.title, "Visited")
        try dispatcher.setPaused(false, browserID: a.id)
        _ = try await dispatcher.perform(remove)
        let empty = try await dispatcher.perform(.init(.bookmarks, browserID: a.id)); XCTAssertEqual(empty.totalCount, 0)
    }

    func testPauseAndTabOwnership() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root)
        var a = try library.create(name: "A"), b = try library.create(name: "B")
        a.tabs = [.init()]; try library.update(a)
        let dispatcher = dispatcher(library)
        do { _ = try dispatcher.tab(browserID: b.id, tabID: a.tabs[0].id); XCTFail("Cross-profile access") } catch {}
        try dispatcher.setPaused(true, browserID: a.id)
        do { _ = try await dispatcher.perform(.init(.open, browserID: a.id)); XCTFail("Paused browser opened") } catch {}
        let response = try await dispatcher.perform(.init(.status, browserID: a.id))
        XCTAssertEqual(response.browser?.paused, true)
        XCTAssertEqual(response.tabs?.first?.id, a.tabs[0].id)
        var download = BrowserRequest(.download, browserID: b.id); download.fileID = UUID()
        do { _ = try await dispatcher.perform(download); XCTFail("Unknown download") } catch {}
    }

    func testTabsNobodyUsedForTheExpiryAreClosed() throws {
        let root = folder()
        let library = BrowserLibrary(root: root), now = Date(), day: TimeInterval = 86_400
        var a = try library.create(name: "A")
        let old = BrowserTabInfo(lastUsed: now - 8 * day), recent = BrowserTabInfo(lastUsed: now - day), unknown = BrowserTabInfo()
        a.tabs = [old, recent, unknown]; a.selectedTabID = old.id; try library.update(a)
        let dispatcher = dispatcher(library)
        dispatcher.expireTabs(unusedFor: 7 * day, now: now)
        let tabs = try library.profile(a.id).tabs
        XCTAssertEqual(tabs.map(\.id), [recent.id, unknown.id])
        XCTAssertEqual(try library.profile(a.id).selectedTabID, recent.id)
        // A tab with no record of use has its time start now rather than being closed.
        XCTAssertEqual(tabs.last?.lastUsed, now)
        dispatcher.expireTabs(unusedFor: 7 * day, now: now + 6.5 * day)
        XCTAssertEqual(try library.profile(a.id).tabs.map(\.id), [unknown.id])
    }

    func testPeopleBotsAndLiveViewersUsingATabKeepItOpen() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root), long = Date() - 30 * 86_400
        var a = try library.create(name: "A")
        let first = BrowserTabInfo(lastUsed: long), second = BrowserTabInfo(lastUsed: long), third = BrowserTabInfo(lastUsed: long)
        a.tabs = [first, second, third]; a.selectedTabID = first.id; try library.update(a)
        let dispatcher = dispatcher(library)
        func used(_ id: UUID) throws -> Date { try XCTUnwrap(library.profile(a.id).tabs.first { $0.id == id }?.lastUsed) }
        // A bot.
        var reload = BrowserRequest(.reload, browserID: a.id); reload.tabID = first.id
        _ = try await dispatcher.perform(reload)
        XCTAssertGreaterThan(try used(first.id), long)
        // A person choosing a tab.
        try dispatcher.selectTab(browserID: a.id, tabID: second.id)
        XCTAssertGreaterThan(try used(second.id), long)
        // Someone watching live, acting on the selected tab.
        try dispatcher.selectTab(browserID: a.id, tabID: third.id)
        var profile = try library.profile(a.id)
        profile.tabs[2].lastUsed = long; try library.update(profile)
        dispatcher.tabs[third.id]?.info.lastUsed = long
        try BrowserLiveControls(browserID: a.id, dispatcher: dispatcher, top: 84, searchEngine: { "duckduckgo" })
            .apply(.scroll(x: 10, y: 400, dx: 0, dy: 10), target: { _ in nil })
        XCTAssertGreaterThan(try used(third.id), long)
        // A new tab starts as used.
        let opened = try await dispatcher.perform(.init(.open, browserID: a.id))
        XCTAssertNotNil(try used(XCTUnwrap(opened.tabID)))
    }

    /// A bot is told once, in one note, about the tabs it opened and then left unused, so it can
    /// close them. Tabs a person opened, and the Hub's tabs when Noodle asks, are never reported.
    func testBotsAreToldOnceAboutTabsTheyOpenedAndLeftUnused() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root)
        let now = Date(), hour: TimeInterval = 3600, bot = UUID(), other = UUID()
        var a = try library.create(name: "Research"), hub = try library.create(name: "Hub"), paused = try library.create(name: "Paused")
        let docs = BrowserTabInfo(title: "Docs", url: "https://example.com/docs", lastUsed: now - 7 * hour, openedBy: bot)
        let news = BrowserTabInfo(title: "News", url: "https://example.com/news", lastUsed: now - 8 * hour, openedBy: bot)
        let recent = BrowserTabInfo(lastUsed: now - hour, openedBy: bot)
        let person = BrowserTabInfo(lastUsed: now - 9 * hour)
        let theirs = BrowserTabInfo(title: "Theirs", url: "https://example.com/theirs", lastUsed: now - 7 * hour, openedBy: other)
        a.tabs = [docs, news, recent, person, theirs]; try library.update(a)
        hub.hub = true; hub.tabs = [BrowserTabInfo(lastUsed: now - 9 * hour, openedBy: bot)]; try library.update(hub)
        paused.paused = true; paused.tabs = [BrowserTabInfo(lastUsed: now - 9 * hour, openedBy: bot)]; try library.update(paused)
        let dispatcher = dispatcher(library)

        let notices = dispatcher.idleNotices(hub: false, at: now)
        XCTAssertEqual(notices.map(\.agentID), [bot, other])
        XCTAssertEqual(notices.first?.tabIDs, [docs.id, news.id])
        let note = try XCTUnwrap(notices.first?.note)
        for part in ["Docs", "https://example.com/docs", docs.id.uuidString, "News", a.id.uuidString, "close"] {
            XCTAssertTrue(note.contains(part), "\(part) missing from: \(note)")
        }
        XCTAssertFalse(note.contains("Theirs"))
        XCTAssertEqual(notices.last?.tabIDs, [theirs.id])
        XCTAssertEqual(dispatcher.idleNotices(hub: false, at: now + hour), [], "Told once per idle stretch")

        // Using a tab starts a new stretch, reported again once it too has gone unused long enough.
        dispatcher.touch(browserID: a.id, tabID: docs.id, now: now + hour)
        XCTAssertEqual(dispatcher.idleNotices(hub: false, at: now + 2 * hour), [])
        XCTAssertEqual(dispatcher.idleNotices(hub: false, at: now + 7 * hour).map(\.tabIDs), [[docs.id, recent.id]])

        // The Hub hears about its own browsers alone, over the connection.
        let answer = try await dispatcher.perform(.init(.idle), caller: Self.hub)
        XCTAssertEqual(answer.idle?.map(\.tabIDs), [[hub.tabs[0].id]])
    }

    /// The bot that opens a tab is recorded with it.
    func testATabRecordsTheBotThatOpenedIt() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root), a = try library.create(name: "A"), bot = UUID()
        let dispatcher = dispatcher(library)
        var open = BrowserRequest(.open, browserID: a.id); open.agentID = bot
        let opened = try await dispatcher.perform(open)
        XCTAssertEqual(opened.tabs?.first?.openedBy, bot)
        let byPerson = try await dispatcher.perform(.init(.open, browserID: a.id))
        XCTAssertEqual(try library.profile(a.id).tabs.map(\.openedBy), [bot, nil])
        XCTAssertNotNil(byPerson.tabID)
    }

    /// Bots opening tab after tab are told to close some before the browser fills up.
    func testOpeningManyTabsAsksToCloseSome() async throws {
        let root = folder()
        let library = BrowserLibrary(root: root)
        var a = try library.create(name: "A")
        a.tabs = (0..<(BrowserDispatcher.manyTabs - 2)).map { BrowserTabInfo(url: "https://example.com/\($0)") }; try library.update(a)
        let dispatcher = dispatcher(library)
        let fewer = try await dispatcher.perform(.init(.open, browserID: a.id))
        XCTAssertNil(fewer.text)
        let many = try await dispatcher.perform(.init(.open, browserID: a.id))
        XCTAssertEqual(many.text, "This browser has \(BrowserDispatcher.manyTabs) open tabs. Close the ones you no longer need.")
    }

    /// Pages change their title and address many times a second; the library shows each change
    /// at once but writes them to disk together, and none is lost when the browser stops.
    func testTabChangesShowAtOnceAndReachDiskTogether() throws {
        let root = folder()
        let library = BrowserLibrary(root: root), dispatcher = dispatcher(library)
        let tab = try dispatcher.makeTab(browserID: try library.create(name: "Work").id)
        let archive = root.appendingPathComponent("browsers.json"), saved = try Data(contentsOf: archive)
        for count in 1...20 { tab.info.title = "(\(count)) Feed"; dispatcher.saveTab(tab) }
        XCTAssertEqual(try library.profile(tab.browserID).tabs.first?.title, "(20) Feed")
        XCTAssertEqual(try Data(contentsOf: archive), saved, "every change rewrote the library")
        dispatcher.shutdown()
        XCTAssertEqual(try BrowserLibrary(root: root).profile(tab.browserID).tabs.first?.title, "(20) Feed")
    }

    /// Typing in a live view's address bar replaces the address, as selecting it first would;
    /// Return goes there and Escape leaves it as it was.
    func testAddressPasteReplacesSelectionAndNeverNavigates() {
        var draft = BrowserAddressDraft(address: "https://old.example")
        XCTAssertNil(draft.take(.paste("é🙂")))
        XCTAssertNil(draft.take(.paste("\nnext")))
        XCTAssertEqual(draft.text, "é🙂\nnext")
        XCTAssertEqual(draft.take(.key(.enter)), .go("é🙂\nnext"))
    }

    func testTheAddressBarTakesTypingAndGoesOnReturn() {
        var draft = BrowserAddressDraft(address: "https://example.com")
        XCTAssertNil(draft.take(.text("news")))
        XCTAssertNil(draft.take(.text(".ycombinator.com")))
        XCTAssertEqual(draft.text, "news.ycombinator.com")
        XCTAssertNil(draft.take(.key(.backspace)))
        XCTAssertEqual(draft.text, "news.ycombinator.co")
        XCTAssertEqual(draft.take(.key(.enter)), .go("news.ycombinator.co"))

        var cleared = BrowserAddressDraft(address: "https://example.com")
        XCTAssertNil(cleared.take(.key(.backspace)))
        XCTAssertEqual(cleared.text, "", "the first backspace kept the old address")
        XCTAssertEqual(BrowserAddressDraft(address: "about:blank").text, "", "a new tab showed about:blank to type over")
        var left = BrowserAddressDraft(address: "https://example.com")
        XCTAssertEqual(left.take(.key(.escape)), .cancel)
        XCTAssertEqual(left.take(.key(.enter)), .go("https://example.com"), "Return on an untouched address stayed put")
    }

    func testResponseOptOutAndOriginIsolation() throws {
        func permitted(_ headers: [String: String]) -> Bool {
            BrowserWebMCP.permits(HTTPURLResponse(url: URL(string: "https://example.com/page")!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        }
        XCTAssertTrue(permitted([:]))
        XCTAssertTrue(permitted(["Permissions-Policy": "camera=(), tools=(self)"]))
        XCTAssertTrue(permitted(["Permissions-Policy": "tools=*"]))
        XCTAssertTrue(permitted(["Permissions-Policy": "tools=(\"https://example.com\")"]))
        XCTAssertFalse(permitted(["Permissions-Policy": "tools=()", "Origin-Agent-Cluster": "?1"]))
        XCTAssertFalse(permitted(["Permissions-Policy": "tools=(\"https://elsewhere.example\")"]))
        XCTAssertFalse(permitted(["Permissions-Policy": "tools=garbage"]))
        XCTAssertFalse(permitted(["Permissions-Policy": "tools=*, tools=()"] ))
        XCTAssertFalse(permitted(["Origin-Agent-Cluster": "?0"]))
    }
}
