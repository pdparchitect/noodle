// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodletWeb
import XCTest

@testable import AppletService

/// A page that answers as a real one would, remembering what it was asked.
@MainActor final class StandInPage: NoodletEnginePage {
    var failed: ((String) -> Void)?
    var rendering: AppletRenderingState?
    var watched = false
    var muted: Bool?
    var evaluated: [String] = []
    var beforeReturning: (() async -> Void)?
    var delivered: [SurfaceInput] = []
    var stopped = false
    var closed: (() -> Void)?
    /// Whether it is in a window the person sees, on a host that has them.
    var isShown = false
    var madeWay = false
    /// The page it took the place of, and whether that one was still up then.
    var replaced: (page: StandInPage, stopped: Bool)?
    let setup: NoodletPageSetup
    init(_ setup: NoodletPageSetup) { self.setup = setup }
    func load() async throws {}
    func load(replacing old: (any NoodletEnginePage)?) async throws {
        replaced = (old as? StandInPage).map { ($0, $0.stopped) }
        isShown = setup.foreground
    }
    func show() { setMuted(false); isShown = true }
    func hide() { setMuted(true); isShown = false }
    func makeWay() { madeWay = true }
    /// Stuck in its script: what it is asked waits until it is let go.
    var frozen = false { didSet { if !frozen { waiting.forEach { $0.resume() }; waiting = [] } } }
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func evaluate(_ source: String) async throws -> String {
        evaluated.append(source)
        await beforeReturning?()
        if frozen { await withCheckedContinuation { waiting.append($0) } }
        return "42"
    }
    func picture(width: Int?) async throws -> NoodletPicture {
        // Half-transparent red, premultiplied.
        NoodletPicture(width: 2, height: 1, stride: 8, pixels: Data([0, 0, 128, 128, 0, 0, 128, 128]))
    }
    func deliver(_ input: SurfaceInput) async throws { delivered.append(input) }
    func setMuted(_ muted: Bool) { self.muted = muted }
    func stop() { stopped = true }
}

@MainActor final class StandInEngine: NoodletEngine {
    var pages: [StandInPage] = []
    func page(_ setup: NoodletPageSetup) throws -> any NoodletEnginePage {
        let page = StandInPage(setup)
        pages.append(page)
        return page
    }
}

final class MemorySecrets: AppletSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: String]] = [:]
    func load(_ account: String) throws -> [String: String] { lock.withLock { items[account] ?? [:] } }
    func save(_ values: [String: String], account: String) throws { lock.withLock { items[account] = values.isEmpty ? nil : values } }
    func accounts() throws -> [String] { lock.withLock { Array(items.keys) } }
}

/// A recording that films nothing, of a page that froze.
@MainActor private final class StandInRecording: NoodletRecording {
    let url = URL(fileURLWithPath: "/tmp/x.mp4")
    let isCut = true
    let freezes: String? = "It froze."
    func start(picture: @escaping @MainActor () async throws -> NoodletPicture, duration: Double, take: PageTake?) {}
    func played() async {}
    func appendAudio(_ samples: [Int16], at: Double) {}
    func finish() async throws {}
    func cancel() {}
}

/// How any host answers Applet requests, on an engine of its own.
@MainActor final class DispatcherTests: XCTestCase {
    private let hub = "uid:900", bot = "4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00", other = "9d0e5b1a-0000-4000-8000-000000000001"
    private var root: URL!, agents: URL!, engine: StandInEngine!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        agents = root.appendingPathComponent("Agents")
        engine = StandInEngine()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func dispatcher(permissions: [String]? = nil, recording: StandInRecording? = nil) throws -> AppletDispatcher {
        let library = try BotLibrary(root: root.appendingPathComponent("Applet"), folders: [BotFolder(url: agents, isHub: true)],
                                     secrets: AppletSecrets(storage: MemorySecrets()))
        return AppletDispatcher(library: library, engine: engine, callers: .init(noodle: "library", hub: hub),
                                authorize: { $0.manifest.permissions?.isEmpty == false ? "Servers give noodlets no permissions." : nil },
                                permissions: { _ in nil }, recorder: recording.map { recording in { _, _, _ in recording } },
                                capabilities: ["inspect", "eval"])
    }

    /// A noodlet in `owner`'s workspace.
    private func noodlet(_ name: String = "Game", of owner: String? = nil, manifest: String? = nil) throws -> URL {
        let url = agents.appendingPathComponent("\(owner ?? bot)/workspace/\(name).noodlet")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data((manifest ?? #"{"version":1,"title":"\#(name)","runtime":"html","entry":"index.html"}"#).utf8)
            .write(to: url.appendingPathComponent("noodlet.json"))
        try Data("<p>hi</p>".utf8).write(to: url.appendingPathComponent("index.html"))
        return url
    }

    private func open(_ dispatcher: AppletDispatcher, _ url: URL, as owner: String? = nil) async -> AppletResponse {
        var request = AppletRequest(.open)
        request.path = url.path
        request.owner = owner ?? bot
        request.mode = "headless"
        return await dispatcher.perform(request, caller: hub)
    }

    func testABotOpensDrivesAndClosesItsOwnNoodlet() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        XCTAssertNil(opened.error)
        XCTAssertEqual(opened.state, "running")
        XCTAssertEqual(opened.dataScope, "test")
        let page = try XCTUnwrap(engine.pages.first)
        XCTAssertEqual(page.muted, true, "A page nobody opened is silent")
        XCTAssertTrue(page.setup.websiteData.path.hasSuffix("/Testing"))

        var eval = AppletRequest(.eval, sessionID: opened.sessionID)
        eval.owner = bot
        eval.text = "return 6 * 7"
        let evaluated = await dispatcher.perform(eval, caller: hub)
        XCTAssertEqual(evaluated.value, "42")
        XCTAssertEqual(page.evaluated.last, "return 6 * 7")

        var click = AppletRequest(.click, sessionID: opened.sessionID)
        click.owner = bot
        click.target = "#start"
        _ = await dispatcher.perform(click, caller: hub)
        XCTAssertTrue(page.evaluated.last?.hasPrefix("return await window.__noodletControl(") == true)

        var close = AppletRequest(.close, sessionID: opened.sessionID)
        close.owner = bot
        let closed = await dispatcher.perform(close, caller: hub)
        XCTAssertEqual(closed.state, "stopped")
        XCTAssertTrue(page.stopped)
    }

    func testAnotherBotNeitherOpensNorSeesItsSession() async throws {
        let dispatcher = try dispatcher()
        let url = try noodlet()
        let refused = await open(dispatcher, url, as: other)
        XCTAssertEqual(refused.error, "Build and open noodlets inside your own workspace.")
        let opened = await open(dispatcher, url)
        var status = AppletRequest(.status, sessionID: opened.sessionID)
        status.owner = other
        let seen = await dispatcher.perform(status, caller: hub)
        XCTAssertEqual(seen.errorCode, "session-not-found")
        var list = AppletRequest(.list)
        list.owner = other
        let listed = await dispatcher.perform(list, caller: hub)
        XCTAssertEqual(listed.items?.count, 0)
    }

    /// The person's own list says enough to show each noodlet; a bot's does not carry it.
    func testTheHostsOwnListDescribesEachNoodlet() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet(manifest: #"{"version":1,"title":"Chess","runtime":"html","entry":"index.html","category":"games"}"#))
        _ = await dispatcher.perform(AppletRequest(.present, sessionID: opened.sessionID), caller: hub)
        let own = await dispatcher.perform(AppletRequest(.list), caller: hub)
        let item = try XCTUnwrap(own.items?.first)
        XCTAssertNotNil(item.pictureRevision)
        XCTAssertEqual(item.manifest?.category, "games")
        XCTAssertEqual(item.bot, bot)
        var asked = AppletRequest(.list)
        asked.owner = bot
        let forBot = await dispatcher.perform(asked, caller: hub)
        XCTAssertEqual(forBot.items?.count, 1)
        XCTAssertNil(forBot.items?.first?.manifest)
        XCTAssertNil(forBot.items?.first?.bot)
    }

    /// What a bot only tried is nobody's yet: the list holds what a bot presented or a person opened, and says when.
    func testTheHostsOwnListHoldsWhatWasPresentedOrOpenedByAPerson() async throws {
        let dispatcher = try dispatcher()
        dispatcher.now = { Date(timeIntervalSince1970: 1000) }
        let opened = await open(dispatcher, try noodlet())
        let tried = await dispatcher.perform(AppletRequest(.list), caller: hub)
        XCTAssertEqual(tried.items?.count, 0)

        var archive = AppletRequest(.archive)
        archive.noodletID = opened.noodletID
        archive.owner = bot
        _ = await dispatcher.perform(archive, caller: hub)
        let unasked = await dispatcher.perform(AppletRequest(.list), caller: hub)
        XCTAssertEqual(unasked.items?.count, 0)
        archive.forPerson = true
        _ = await dispatcher.perform(archive, caller: hub)
        let listed = await dispatcher.perform(AppletRequest(.list), caller: hub)
        XCTAssertEqual(listed.items?.map(\.noodletID), [opened.noodletID])
        XCTAssertEqual(listed.items?.first?.openedAt, Date(timeIntervalSince1970: 1000))
        let kept = try BotLibrary(root: root.appendingPathComponent("Applet"), folders: [], secrets: AppletSecrets(storage: MemorySecrets()))
        XCTAssertEqual(Array(kept.openedAt.values), [Date(timeIntervalSince1970: 1000)], "Kept past a restart")
    }

    func testTheHostsOwnListOffersAPreviewVideo() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        _ = await dispatcher.perform(AppletRequest(.present, sessionID: opened.sessionID), caller: hub)
        let silent = await dispatcher.perform(AppletRequest(.list), caller: hub)
        XCTAssertNil(silent.items?.first?.clipID)
        var card = AppletRequest(.info)
        card.includePreview = true
        card.noodletID = opened.noodletID
        let still = await dispatcher.perform(card, caller: hub)
        XCTAssertNil(still.previewRevision)

        let key = try XCTUnwrap(dispatcher.library.listed.first?.key), video = Data("video".utf8)
        let folder = root.appendingPathComponent("Applet/Thumbnails")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try video.write(to: folder.appendingPathComponent("\(key).mp4"))
        let listed = await dispatcher.perform(AppletRequest(.list), caller: hub)
        let item = try XCTUnwrap(listed.items?.first)
        XCTAssertNotNil(item.clipRevision)
        let preview = await dispatcher.perform(card, caller: hub)
        card.previewRevision = try XCTUnwrap(preview.previewRevision)
        card.offset = 1
        let piece = await dispatcher.perform(card, caller: hub)
        XCTAssertEqual(piece.data, video.dropFirst())
        XCTAssertEqual(piece.byteCount, video.count)
        var read = AppletRequest(.artifact)
        read.artifactID = try XCTUnwrap(item.clipID)
        let answered = await dispatcher.perform(read, caller: hub)
        XCTAssertEqual(answered.data, video)
        let again = await dispatcher.perform(AppletRequest(.list), caller: hub)
        XCTAssertEqual(again.items, listed.items, "Nothing changed, so the list is the same")

        try Data("another".utf8).write(to: folder.appendingPathComponent("\(key).png"), options: .atomic)
        let changed = await dispatcher.perform(card, caller: hub)
        XCTAssertNil(changed.data)
        card.previewRevision = nil
        let new = await dispatcher.perform(card, caller: hub)
        card.previewRevision = try XCTUnwrap(new.previewRevision)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("\(key).mp4"))
        let deleted = await dispatcher.perform(card, caller: hub)
        XCTAssertNil(deleted.data)
    }

    func testAScreenshotIsAPNGOfWhatThePageShows() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        var shot = AppletRequest(.present, sessionID: opened.sessionID)
        shot.owner = bot
        let taken = await dispatcher.perform(shot, caller: hub)
        XCTAssertNil(taken.error)
        XCTAssertEqual(taken.mediaType, "image/png")
        XCTAssertEqual(taken.width, 2)
        var read = AppletRequest(.artifact)
        read.owner = bot
        read.artifactID = taken.artifactID
        let answered = await dispatcher.perform(read, caller: hub)
        let png = try XCTUnwrap(answered.data)
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // Presented, it is the noodlet's picture, for the Hub's cards.
        var info = AppletRequest(.info)
        info.noodletID = opened.noodletID
        info.includePreview = true
        let preview = await dispatcher.perform(info, caller: hub)
        XCTAssertEqual(preview.data, png)
        XCTAssertNil(preview.previewBookmark, "The Hub gets the picture and no way into the package")

        // One the bot gives takes its place.
        shot.picture = png + Data([1])
        let given = await dispatcher.perform(shot, caller: hub)
        XCTAssertNil(given.error)
        let own = await dispatcher.perform(info, caller: hub)
        XCTAssertEqual(own.data, png + Data([1]))
        shot.picture = Data("not a picture".utf8)
        let refused = await dispatcher.perform(shot, caller: hub)
        XCTAssertNotNil(refused.error)
        shot.picture = nil
        shot.video = Data("not a video at all".utf8)
        let unseen = await dispatcher.perform(shot, caller: hub)
        XCTAssertNotNil(unseen.error)
        shot.operation = .screenshot
        shot.video = nil
        shot.picture = png
        let misplaced = await dispatcher.perform(shot, caller: hub)
        XCTAssertNotNil(misplaced.error)
    }

    func testAPictureKeepsItsColoursAsAPNG() throws {
        let png = try NoodletPicture(width: 1, height: 1, stride: 4, pixels: Data([0, 0, 128, 128])).png()
        // The IDAT holds one row: filter 0, then straight red at half alpha.
        XCTAssertTrue(png.count > 50)
        XCTAssertEqual(png[16..<24], Data([0, 0, 0, 1, 0, 0, 0, 1]), "1 by 1")
    }

    /// An engine that pictures a page only at its own size gives a narrower one by averaging what each pixel covers.
    func testAPictureScalesToTheWidthAsked() {
        // Two columns of 2×2 blocks: white left, black right; a white left half after halving.
        var pixels = Data()
        for _ in 0..<2 { pixels.append(contentsOf: [255, 255, 255, 255, 255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255, 9, 9, 9, 9]) }
        let picture = NoodletPicture(width: 4, height: 2, stride: 20, pixels: pixels).scaled(width: 2)
        XCTAssertEqual([picture.width, picture.height, picture.stride], [2, 1, 8])
        XCTAssertEqual([UInt8](picture.pixels), [255, 255, 255, 255, 0, 0, 0, 255])
        XCTAssertEqual(NoodletPicture(width: 4, height: 2, stride: 20, pixels: pixels).scaled(width: 8).height, 4)
    }

    func testSeparateSavesAndReplayAcrossRelaunch() async throws {
        var service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        let id = try service.library.linkID(for: package)
        let a = UUID(), b = UUID()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        service.now = { clock }
        func ask(_ operation: String, _ caller: UUID?, _ data: String? = nil, edit: UUID? = nil,
                 age: Double? = nil, limit: Int? = nil, path: String = "storage/key.json") async -> AppletResponse {
            var request = AppletRequest(.store)
            request.noodletID = id
            request.owner = bot
            request.storeContext = caller.map { AppletStoreContext(storeID: $0, limit: limit) }
            request.store = .init(operation: operation, path: path, data: data, writeID: edit, writeAge: age)
            return await service.perform(request, caller: hub)
        }
        let noContext = await ask("personalWrite", nil, "YQ==")
        XCTAssertNotNil(noContext.error)
        let oldID = UUID()
        for personal in [false, true] {
            let write = personal ? "personalWrite" : "writeOnce"
            let read = personal ? "personalRead" : "read"
            let first = await ask(write, a, "YQ==", edit: oldID, age: 100)
            XCTAssertEqual(first.stored, .bool(true), first.error ?? "")
            let visible = await ask(read, b)
            XCTAssertEqual(visible.stored, personal ? .null : .text("YQ=="))
            let yesterday = UUID()
            let stale = await ask(write, a, "Yw==", edit: yesterday, age: 86400)
            XCTAssertEqual(stale.stored, .text("overtaken"))
            let later = await ask(write, a, "Yg==", edit: UUID(), age: 50)
            XCTAssertEqual(later.stored, .bool(true))
            let between = await ask(write, a, "ZA==", edit: UUID(), age: 75)
            XCTAssertEqual(between.stored, .text("overtaken"))
            clock.addTimeInterval(100000)
            service = try dispatcher()
            service.now = { clock }
            let replay = await ask(write, a, "YQ==", edit: oldID, age: 100100)
            XCTAssertEqual(replay.stored, .bool(true))
            XCTAssertEqual(replay.repeatedWrite, true)
            let repeated = await ask(write, a, "Yw==", edit: yesterday, age: 0)
            XCTAssertEqual(repeated.stored, .text("overtaken"))
            XCTAssertEqual(repeated.repeatedWrite, true)
            let wrong = await ask(write, a, "ZQ==", edit: oldID)
            XCTAssertNotNil(wrong.error)
            let wrongKey = await ask(write, a, "YQ==", edit: oldID, path: "other")
            XCTAssertNotNil(wrongKey.error)
            let current = await ask(read, a)
            XCTAssertEqual(current.stored, .text("Yg=="))
        }
        let own = await ask("personalWrite", b, "Yw==", edit: oldID, age: 0)
        XCTAssertEqual(own.stored, .bool(true))
        let rejected = await ask("personalWrite", b, "YWJj", limit: 3)
        XCTAssertEqual(rejected.error, "The owner's storage is full. Your change wasn't saved.")
        let preserved = await ask("personalRead", b)
        XCTAssertEqual(preserved.stored, .text("Yw=="))
        let removed = await ask("forgetPersonal", b)
        XCTAssertEqual(removed.stored, .bool(true))
        let empty = await ask("personalRead", b)
        XCTAssertEqual(empty.stored, .null)
        let shared = await ask("read", a)
        XCTAssertEqual(shared.stored, .text("Yg=="))
        let list = await ask("personalList", a, path: "")
        guard case .entries(let visible) = list.stored else { return XCTFail("No list") }
        XCTAssertEqual(visible.map(\.path), ["storage/key.json"])
        let escape = await ask("personalRead", a, path: "../User/storage/key.json")
        XCTAssertNotNil(escape.error)
        let botRun = await open(service, package.url)
        XCTAssertNil(botRun.error)
        let bridge = try XCTUnwrap(engine.pages.last?.setup.bridge)
        XCTAssertTrue(bridge.features.contains("personal"))
        let saved = await bridge.handle(operation: "personalRead", body: ["path": "storage/key.json", "storeID": a.uuidString])
        XCTAssertTrue(saved.0 is NSNull)
    }

    func testLocalOwnerUsesPhoneStoreAndAdoptsOnlyUnusedBotPage() async throws {
        let service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        let id = try service.library.linkID(for: package)
        var phone = AppletRequest(.store)
        phone.noodletID = id
        phone.owner = bot
        phone.storeContext = .init(storeID: UUID(), localOwner: true)
        phone.store = .init(operation: "personalWrite", path: "book", data: "YQ==")
        let saved = await service.perform(phone, caller: hub)
        XCTAssertEqual(saved.stored, .bool(true))
        var run = AppletRequest(.open)
        run.owner = bot
        run.noodletID = id
        run.mode = "background"
        let first = await service.perform(run, caller: hub)
        let sandbox = try XCTUnwrap(engine.pages.last?.setup.bridge)
        let missing = await sandbox.handle(operation: "personalRead", body: ["path": "book"])
        XCTAssertTrue(missing.0 is NSNull)
        var view = run
        view.owner = nil
        let person = await service.perform(view, caller: hub)
        XCTAssertNil(person.error)
        XCTAssertNotEqual(person.sessionID, first.sessionID)
        var logs = AppletRequest(.logs, sessionID: person.sessionID)
        logs.owner = bot
        let available = await service.perform(logs, caller: hub)
        XCTAssertNil(available.error)
        let bridge = try XCTUnwrap(engine.pages.last?.setup.bridge)
        let read = await bridge.handle(operation: "personalRead", body: ["path": "book"])
        XCTAssertEqual(read.0 as? String, "YQ==")
        let blocked = await service.perform(logs, caller: hub)
        XCTAssertNotNil(blocked.error)
        _ = await service.perform(AppletRequest(.close, sessionID: person.sessionID), caller: hub)
        let unused = await service.perform(run, caller: hub)
        let adopted = await service.perform(view, caller: hub)
        XCTAssertEqual(adopted.sessionID, unused.sessionID)
        let reused = try XCTUnwrap(engine.pages.last?.setup.bridge)
        let updated = await reused.handle(operation: "personalWrite", body: ["path": "book", "data": "Yg=="])
        XCTAssertNil(updated.1)
        phone.store = .init(operation: "personalRead", path: "book")
        let onPhone = await service.perform(phone, caller: hub)
        XCTAssertEqual(onPhone.stored, .text("Yg=="))
    }

    func testFirstBotEvaluationUsingThePersonsStoreReturnsNoAnswer() async throws {
        let service = try dispatcher()
        var start = AppletRequest(.open)
        start.path = try noodlet().path
        start.mode = "foreground"
        let opened = await service.perform(start, caller: "library")
        let page = try XCTUnwrap(engine.pages.last)
        let bridge = page.setup.bridge
        page.beforeReturning = {
            let answer = await bridge.handle(operation: "personalRead", body: ["path": "book"])
            XCTAssertNil(answer.1)
        }
        var evaluate = AppletRequest(.eval, sessionID: opened.sessionID)
        evaluate.owner = bot
        evaluate.text = "return 42"
        let blocked = await service.perform(evaluate, caller: hub)
        XCTAssertEqual(page.evaluated, ["return 42"])
        XCTAssertNil(blocked.value)
        XCTAssertNotNil(blocked.error)
    }

    func testHostedChangesReachOtherPagesAndHostWithoutEchoes() async throws {
        let service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        let id = try service.library.linkID(for: package)
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "background"
        open.owner = bot
        let slot = UUID()
        open.viewer = .init(storeID: slot)
        open.streamed = true
        let first = await service.perform(open, caller: hub)
        let from = try XCTUnwrap(engine.pages.last)
        _ = await service.perform(open, caller: hub)
        let sibling = try XCTUnwrap(engine.pages.last)
        open.viewer = .init(storeID: UUID())
        _ = await service.perform(open, caller: hub)
        let guest = try XCTUnwrap(engine.pages.last)
        var wait = AppletRequest(.idle)
        wait.changesAfter = try XCTUnwrap(first.changeCursor)
        let notice = Task { await service.perform(wait, caller: hub) }
        await Task.yield()
        func save(_ page: StandInPage, _ kind: String, _ path: String) async {
            let result = await page.setup.bridge.handle(operation: kind, body: ["path": path, "data": "YQ=="])
            XCTAssertNil(result.1)
        }
        await save(from, "personalWrite", "private")
        let privateChange = await notice.value
        XCTAssertEqual(privateChange.changes?.first?.storeID, slot)
        XCTAssertEqual(privateChange.changes?.first?.path, "private")
        XCTAssertEqual(privateChange.activeViewers?.count, 3)
        await save(from, "write", "shared")
        var local = AppletRequest(.open)
        local.noodletID = id
        local.owner = bot
        local.mode = "background"
        _ = await service.perform(local, caller: hub)
        let botPage = try XCTUnwrap(engine.pages.last)
        await save(botPage, "write", "bot")
        await save(botPage, "personalWrite", "sandbox")
        local.owner = nil
        _ = await service.perform(local, caller: "library")
        let mac = try XCTUnwrap(engine.pages.last)
        await save(mac, "write", "Mac")
        await save(mac, "personalWrite", "local")
        wait.changesAfter = privateChange.changeCursor
        let next = await service.perform(wait, caller: hub)
        XCTAssertEqual(next.changes?.map(\.path), ["shared", "bot", "Mac", "local"])
        XCTAssertEqual(next.changes?.last?.personal, true)
        XCTAssertNil(next.changes?.last?.storeID)
        XCTAssertTrue(sibling.evaluated.contains { $0.contains("private") })
        XCTAssertFalse(guest.evaluated.contains { $0.contains("private") })
        XCTAssertFalse(from.evaluated.contains { $0.contains("private") || $0.contains("shared") })
        XCTAssertTrue(guest.evaluated.contains { $0.contains("shared") })
        XCTAssertFalse(guest.evaluated.contains { $0.contains("local") || $0.contains("sandbox") })
        var remote = AppletRequest(.store)
        remote.noodletID = id
        remote.owner = bot
        remote.storeContext = .init(storeID: slot)
        remote.store = .init(operation: "personalWrite", path: "phone", data: "YQ==", writeID: UUID())
        _ = await service.perform(remote, caller: hub)
        _ = await service.perform(remote, caller: hub)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(sibling.evaluated.filter { $0.contains("phone") }.count, 1)
        XCTAssertFalse(guest.evaluated.contains { $0.contains("phone") })
        service.shutdown()
    }

    func testViewerResumesOnlyItsOwnPageAndExpiresAfterTwoMinutes() async throws {
        let service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        var start = AppletRequest(.open)
        start.noodletID = try service.library.linkID(for: package)
        start.owner = bot
        start.mode = "background"
        start.viewer = .init(storeID: UUID())
        start.streamed = true
        let first = await service.perform(start, caller: hub)
        let id = try XCTUnwrap(first.sessionID)
        let session = try XCTUnwrap(service.viewers[id])
        XCTAssertEqual(session.gracePeriod, .seconds(120))
        session.watchingChanged()
        XCTAssertTrue(session.awaitingReturn)
        start.resumeViewers = [id]
        var other = start
        other.viewer = .init(storeID: UUID())
        let stranger = await service.perform(other, caller: hub)
        XCTAssertNotEqual(stranger.sessionID, id)
        XCTAssertTrue(session.awaitingReturn)
        let resumed = await service.perform(start, caller: hub)
        XCTAssertEqual(resumed.sessionID, id)
        XCTAssertFalse(session.awaitingReturn)
        XCTAssertEqual(engine.pages.count, 2)
        session.gracePeriod = .zero
        session.watchingChanged()
        for _ in 0..<100 where session.isActive { await Task.yield() }
        XCTAssertFalse(session.isActive)
        XCTAssertNil(service.viewers[id])
        let afterExpiry = await service.perform(start, caller: hub)
        XCTAssertNotEqual(afterExpiry.sessionID, id)
        service.shutdown()
    }

    func testViewerSavesAreOnPhoneAndIndependentOfOtherViewersAndBot() async throws {
        let service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        let id = try service.library.linkID(for: package)
        let test = await open(service, package.url)
        let botPage = try XCTUnwrap(engine.pages.last)
        var start = AppletRequest(.open)
        start.noodletID = id
        start.owner = bot
        start.mode = "background"
        start.viewer = .init(storeID: UUID())
        start.streamed = false
        XCTAssertThrowsError(try start.checkedForBot())
        let owner = await service.perform(start, caller: hub)
        XCTAssertNil(owner.error)
        XCTAssertEqual(owner.features, [AppletResponse.viewerFeature])
        let page = try XCTUnwrap(engine.pages.last)
        XCTAssertTrue(page.setup.isViewer)
        let bridge = page.setup.bridge
        let result = await bridge.handle(operation: "personalWrite", body: ["path": "book", "data": "YQ=="])
        XCTAssertNil(result.1)
        var phone = AppletRequest(.store)
        phone.noodletID = id
        phone.owner = bot
        phone.storeContext = start.viewer
        phone.store = .init(operation: "personalRead", path: "book")
        let read = await service.perform(phone, caller: hub)
        XCTAssertEqual(read.stored, .text("YQ=="))
        start.viewer = .init(storeID: UUID())
        start.streamed = true
        let guest = await service.perform(start, caller: hub)
        let other = try XCTUnwrap(engine.pages.last)
        XCTAssertNil(guest.error)
        XCTAssertNotEqual(guest.sessionID, owner.sessionID)
        XCTAssertNotEqual(page.setup.websiteData, other.setup.websiteData)
        XCTAssertFalse(botPage.stopped)
        XCTAssertEqual(service.sessions.count, 1)
        XCTAssertNotNil(service.sessions[try XCTUnwrap(test.sessionID)])
        let empty = await other.setup.bridge.handle(operation: "personalRead", body: ["path": "book"])
        XCTAssertTrue(empty.0 is NSNull)
        var evaluate = AppletRequest(.eval, sessionID: owner.sessionID)
        evaluate.owner = bot
        let blocked = await service.perform(evaluate, caller: hub)
        XCTAssertNotNil(blocked.error)
        _ = await service.perform(AppletRequest(.close, sessionID: guest.sessionID), caller: hub)
        XCTAssertTrue(other.stopped)
        XCTAssertFalse(page.stopped)
        service.shutdown()
        XCTAssertTrue(page.stopped)
    }

    func testReceiptsExpireAndOldWritesCannotReturn() async throws {
        let service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        let id = UUID()
        var request = AppletRequest(.store)
        request.noodletID = try service.library.linkID(for: package)
        request.owner = bot
        request.storeContext = .init(storeID: UUID())
        request.store = .init(operation: "writeOnce", path: "book", data: "YQ==", writeID: id, writeAge: 1)
        let saved = await service.perform(request, caller: hub)
        XCTAssertEqual(saved.stored, .bool(true))
        let data = service.library.root.appendingPathComponent("Data")
        func exists() -> Bool {
            (FileManager.default.enumerator(atPath: data.path)?.allObjects as? [String])?.contains { $0.hasSuffix(id.uuidString) } == true
        }
        await AppletDataStore.expireReceipts(in: data, now: Date().addingTimeInterval(29 * 86400))
        XCTAssertTrue(exists())
        await AppletDataStore.expireReceipts(in: data, now: Date().addingTimeInterval(31 * 86400))
        XCTAssertFalse(exists())
        request.store?.writeAge = 31 * 86400
        let stale = await service.perform(request, caller: hub)
        XCTAssertNotNil(stale.error)
    }

    func testConcurrentDuplicateRetriesHaveOneCommitAndASharedStreamHasNoPersonalStore() async throws {
        let service = try dispatcher()
        let package = try NoodletPackage(url: noodlet())
        let id = try service.library.linkID(for: package)
        var request = AppletRequest(.store)
        request.noodletID = id
        request.owner = bot
        request.storeContext = .init(storeID: UUID())
        request.store = .init(operation: "writeOnce", path: "book", data: "YQ==", writeID: UUID(), writeAge: 1)
        let attempts = (0..<12).map { _ in Task { await service.perform(request, caller: hub) } }
        var committed = 0
        for task in attempts {
            let result = await task.value
            XCTAssertEqual(result.stored, .bool(true))
            if result.repeatedWrite != true { committed += 1 }
        }
        XCTAssertEqual(committed, 1)
        var view = AppletRequest(.open)
        view.noodletID = id
        view.owner = bot
        view.streamed = true
        view.mode = "background"
        let local = await open(service, package.url)
        let inUse = await service.perform(view, caller: hub)
        XCTAssertNotNil(inUse.error)
        XCTAssertNil(inUse.features)
        _ = await service.perform(AppletRequest(.close, sessionID: local.sessionID), caller: hub)
        let opened = await service.perform(view, caller: hub)
        XCTAssertNil(opened.error)
        XCTAssertEqual(opened.features, [AppletResponse.sharedStreamFeature])
        let bridge = try XCTUnwrap(engine.pages.last?.setup.bridge)
        XCTAssertFalse(bridge.features.contains("personal"))
        let answer = await bridge.handle(operation: "personalRead", body: ["path": "book"])
        XCTAssertNotNil(answer.1)
        let secrets = await bridge.handle(operation: "secret", body: ["action": "names"])
        XCTAssertNil(secrets.1)
        XCTAssertEqual(secrets.0 as? [String], [])
        let empty = await bridge.handle(operation: "secret", body: ["action": "get", "name": "key"])
        XCTAssertTrue(empty.0 is NSNull)
        for action in ["set", "delete"] {
            let denied = await bridge.handle(operation: "secret", body: ["action": action, "name": "key", "value": "value"])
            XCTAssertNotNil(denied.1)
        }
    }

    func testPersonalEntryAndByteLimitsAllowReplacement() async throws {
        let person = root.appendingPathComponent("Person")
        try FileManager.default.createDirectory(at: person, withIntermediateDirectories: true)
        let store = AppletDataStore(dataRoot: root.appendingPathComponent("User"), account: "test",
                                    secrets: .init(storage: MemorySecrets()), personalRoot: person)
        for i in 0..<1024 { try Data().write(to: person.appendingPathComponent(String(i))) }
        let edit = NoodletStoreCall(operation: "personalWrite", path: "0", data: "YQ==")
        let response1 = try await store.perform(edit)
        XCTAssertEqual(response1, .bool(true))
        do { _ = try await store.perform(.init(operation: "personalWrite", path: "storage/new", data: "Yg==")); XCTFail() } catch {}
        for i in 1...4 {
            let file = try FileHandle(forWritingTo: person.appendingPathComponent(String(i)))
            try file.truncate(atOffset: i == 1 ? 16777215 : 16777216)
            try file.close()
        }
        let response2 = try await store.perform(edit)
        XCTAssertEqual(response2, .bool(true))
        do { _ = try await store.perform(.init(operation: "personalWrite", path: "0", data: "YWI=")); XCTFail() } catch {}
        let saved = try await store.perform(.init(operation: "personalRead", path: "0"))
        XCTAssertEqual(saved, .text("YQ=="))
    }

    func testThePageKeepsItsDataAndSecretsThroughItsBridge() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        let bridge = try XCTUnwrap(engine.pages.first?.setup.bridge)
        let wrote = await bridge.handle(operation: "write", body: ["path": "save.json", "data": Data("{}".utf8).base64EncodedString()])
        XCTAssertEqual(wrote.0 as? Bool, true)
        let session = try XCTUnwrap(dispatcher.sessions[XCTUnwrap(opened.sessionID)])
        XCTAssertEqual(try Data(contentsOf: session.dataRoot.appendingPathComponent("save.json")), Data("{}".utf8))
        let secret = await bridge.handle(operation: "secret", body: ["action": "set", "name": "token", "value": "abc"])
        XCTAssertEqual(secret.0 as? Bool, true)
        let rendering = await bridge.handle(operation: "rendering", body: ["state": [
            "readyState": "complete", "visibilityState": "visible", "nativeVisibilityState": "hidden",
            "synthetic": false, "animationFrameCount": 3]])
        XCTAssertEqual(rendering.0 as? Bool, true)
        XCTAssertEqual(engine.pages.first?.rendering?.animationFrameCount, 3)
        // A malformed state is reported, and never overwrites the last good one.
        let malformed = await bridge.handle(operation: "rendering", body: ["state": ["mode": "idle"]])
        XCTAssertNotNil(malformed.1)
        XCTAssertEqual(engine.pages.first?.rendering?.readyState, "complete")
        let window = await bridge.handle(operation: "window", body: ["action": "zoom"])
        XCTAssertEqual(window.1, "Unknown bridge operation.")
    }

    /// A device running the noodlet itself gets its files as an archive, and keeps its data here.
    /// NOODLET_UPDATE_BENCHMARK=1 runs the same immediate opening with a 1 GiB asset.
    func testSmallEditImmediatelyOpenedTransfersOnlyTheChangedFile() async throws {
        let large = ProcessInfo.processInfo.environment["NOODLET_UPDATE_BENCHMARK"] == "1"
        let dispatcher = try dispatcher()
        dispatcher.pack = { _, _ in XCTFail("An indexed update should never start packing") }
        let folder = try noodlet()
        let game = folder.appendingPathComponent("game.bin")
        let block = Data(repeating: 42, count: 1 << 20)
        try Data().write(to: game)
        let handle = try FileHandle(forWritingTo: game)
        for _ in 0..<(large ? 1024 : 3) { try handle.write(contentsOf: block) }
        try handle.close()
        if large { try await Task.sleep(for: .milliseconds(2100)) } // Let the original asset settle.
        let opened = await open(dispatcher, folder)
        var request = AppletRequest(.archive)
        request.owner = bot
        request.noodletID = try XCTUnwrap(opened.noodletID)

        func index(previous: Bool) async throws -> (NoodletIndex, UUID, Int, Int) {
            var pending = 0
            var result = try await dispatcher.perform(request, caller: hub).checked()
            while result.indexPending == true && pending < 1200 {
                XCTAssertNil(result.indexDigest)
                pending += 1
                try await Task.sleep(for: .milliseconds(large && previous ? 250 : 10))
                result = try await dispatcher.perform(request, caller: hub).checked()
            }
            XCTAssertNil(result.archiveBytes)
            let grant = try XCTUnwrap(result.artifactID)
            var page = AppletRequest(.noodletUpdate)
            page.owner = bot
            page.artifactID = grant
            page.offset = 0
            let response = try await dispatcher.perform(page, caller: hub).checked()
            let data = try XCTUnwrap(response.data)
            let index = try NoodletIndex.verified(data, digest: XCTUnwrap(result.indexDigest),
                                                revision: XCTUnwrap(result.revision), byteCount: XCTUnwrap(result.byteCount))
            return (index, grant, data.count, pending)
        }

        let (old, _, _, _) = try await index(previous: true)
        let known = Set(old.files.flatMap { $0.units.map(\.sha256) })
        let change = Data(repeating: 65, count: 4096)
        try change.write(to: folder.appendingPathComponent("index.html"))
        let start = ContinuousClock.now
        let (new, grant, indexBytes, pending) = try await index(previous: false)
        let elapsed = start.duration(to: .now)
        XCTAssertNotEqual(old.revision, new.revision)
        let missing = new.files.flatMap(\.units).filter { !known.contains($0.sha256) }
        XCTAssertEqual(missing.map(\.byteCount), [change.count])
        var parts = AppletRequest(.noodletUpdate)
        parts.owner = bot
        parts.artifactID = grant
        parts.partRequests = missing.map { .init(id: $0.sha256, offset: 0) }
        let response = try await dispatcher.perform(parts, caller: hub).checked()
        let slices = try XCTUnwrap(response.partSlices)
        XCTAssertEqual(slices.map(\.data), [change])
        let payload = slices.reduce(0) { $0 + $1.data.count }
        if large {
            print("Immediate update in \(elapsed), \(pending) pending, \(indexBytes) index bytes, \(payload) payload bytes")
        }
    }

    func testUpdateRequiresTheIndexedArtifactAndItsOwner() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        var archive = AppletRequest(.archive)
        archive.noodletID = opened.noodletID
        archive.owner = bot
        var packed = await dispatcher.perform(archive, caller: hub)
        for _ in 0..<200 where packed.indexDigest == nil {
            try await Task.sleep(for: .milliseconds(10))
            packed = await dispatcher.perform(archive, caller: hub)
        }
        XCTAssertNotNil(packed.indexDigest)
        XCTAssertNil(packed.archiveBytes)
        XCTAssertNil(packed.indexPending)
        var update = AppletRequest(.noodletUpdate)
        update.owner = bot
        update.artifactID = packed.artifactID
        XCTAssertThrowsError(try update.checkedForBot())
        update.offset = 0
        let page = await dispatcher.perform(update, caller: hub)
        XCTAssertNotNil(page.data)
        update.owner = other
        let denied = await dispatcher.perform(update, caller: hub)
        XCTAssertNotNil(denied.error)
        update.owner = bot
        update.artifactID = UUID()
        let missing = await dispatcher.perform(update, caller: hub)
        XCTAssertNotNil(missing.error)
    }

    func testLateArchiveReadCannotPackANewerRevisionUnderAnOldGrant() async throws {
        let dispatcher = try dispatcher()
        let folder = try noodlet()
        let opened = await open(dispatcher, folder)
        var archive = AppletRequest(.archive)
        archive.noodletID = opened.noodletID
        archive.owner = bot
        let original = try await dispatcher.perform(archive, caller: hub).checked()
        try Data("new game".utf8).write(to: folder.appendingPathComponent("index.html"))
        var piece = AppletRequest(.artifact)
        piece.owner = bot
        piece.artifactID = original.artifactID
        var answer = await dispatcher.perform(piece, caller: hub)
        for _ in 0..<200 where answer.done == false && answer.data?.isEmpty == true {
            try await Task.sleep(for: .milliseconds(10))
            answer = await dispatcher.perform(piece, caller: hub)
        }
        XCTAssertNotNil(answer.error)
        XCTAssertNil(answer.data)
    }

    func testADeviceGetsTheArchiveAndKeepsItsDataOnTheHost() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        var archive = AppletRequest(.archive)
        archive.noodletID = opened.noodletID
        archive.owner = bot
        let packed = await dispatcher.perform(archive, caller: hub)
        XCTAssertNil(packed.error)
        XCTAssertEqual(packed.manifest?.title, "Game")
        var piece = AppletRequest(.artifact)
        piece.owner = bot
        piece.artifactID = packed.artifactID
        var answer = await dispatcher.perform(piece, caller: hub)
        XCTAssertEqual(answer.done, false)
        XCTAssertEqual(answer.data, Data())
        XCTAssertNil(answer.byteCount)
        for _ in 0..<200 where answer.done == false && answer.data?.isEmpty == true {
            try await Task.sleep(for: .milliseconds(10))
            answer = await dispatcher.perform(piece, caller: hub)
        }
        let cached = await dispatcher.perform(archive, caller: hub)
        XCTAssertEqual(cached.archiveBytes, answer.data?.count)
        let file = root.appendingPathComponent("a.noodletarchive")
        try XCTUnwrap(answer.data).write(to: file)
        let out = root.appendingPathComponent("Out.noodlet")
        try NoodletArchive.extract(file, to: out)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("index.html"), encoding: .utf8), "<p>hi</p>")

        var store = AppletRequest(.store)
        store.noodletID = opened.noodletID
        store.owner = bot
        store.store = NoodletStoreCall(operation: "write", path: "a.txt", data: Data("x".utf8).base64EncodedString())
        let stored = await dispatcher.perform(store, caller: hub)
        XCTAssertEqual(stored.stored, .bool(true))
    }

    /// The dialog and deadline advance independently. The dialog can still reply after Close.
    @MainActor private final class PermissionPrompt {
        var asks = 0
        var focuses = 0
        let raised = AsyncStream<Void>.makeStream()
        var answer: CheckedContinuation<String?, Never>?
        let alarm = AsyncStream<Void>.makeStream()
        let ready = AsyncStream<Void>.makeStream()

        init(_ dispatcher: AppletDispatcher, offer: Bool = false, macOnly: Bool = false) {
            dispatcher.permissionSleep = { [self] duration in
                XCTAssertEqual(duration, .seconds(15))
                for await _ in alarm.stream { return }
            }
            dispatcher.authorize = { [self] _ in
                XCTAssertTrue(AppletDispatcher.askingForBot)
                asks += 1
                AppletDispatcher.onPermissionFocus { [self] in
                    focuses += 1
                    raised.continuation.yield()
                }
                return await withCheckedContinuation {
                    answer = $0
                    if offer {
                        if macOnly {
                            AppletDispatcher.showPermission("Photo wants the camera", answer: nil)
                        } else {
                            AppletDispatcher.showPermission("Photo wants the camera") { [weak self] allow in
                                guard let self, let answer = self.answer else { return false }
                                self.answer = nil
                                answer.resume(returning: allow ? nil : "Declined")
                                return true
                            }
                        }
                    }
                    ready.continuation.yield()
                }
            }
        }

        func openFromLibrary(_ request: AppletRequest, on dispatcher: AppletDispatcher) async -> Task<AppletResponse, Never> {
            var person = request
            person.agentID = nil
            person.mode = "foreground"
            let opening = Task {
                let result = await dispatcher.perform(person, caller: "library")
                // Wake the test even on an unexpected immediate error.
                raised.continuation.yield()
                return result
            }
            for await _ in raised.stream { break }
            XCTAssertGreaterThan(focuses, 0)
            return opening
        }

        func waitForQuestion() async {
            for await _ in ready.stream { return }
        }
    }

    private func cameraRequest(for owner: String? = nil) throws -> AppletRequest {
        var request = AppletRequest(.open)
        request.path = try noodlet(of: owner, manifest: #"{"version":1,"title":"Photo","runtime":"html","entry":"index.html","permissions":["camera"]}"#).path
        request.owner = owner ?? bot
        request.agentID = UUID(uuidString: owner ?? bot)
        return request
    }

    func testOnlyTheHostCanRequestBotPermissionDecisions() async throws {
        let encoded = Data(#"{"operation":"permissionQuestions","version":1,"id":"07f02f95-74b1-4fd9-b372-7795142872ab","agentID":"4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00"}"#.utf8)
        let request = try AppletRequest.read(encoded)
        XCTAssertTrue(request.operation.isAppOnly)
        XCTAssertThrowsError(try request.checkedForBot())
        let result = try await dispatcher().perform(request, caller: hub)
        XCTAssertNil(result.error)
    }

    func testDevicePermissionAnswersArePrivateSingleUseAndBoundToTheLiveSheet() async throws {
        for allow in [true, false] {
            let dispatcher = try dispatcher()
            let request = try cameraRequest()
            let prompt = PermissionPrompt(dispatcher, offer: true)
            let opening = Task { await dispatcher.perform(request, caller: hub) }
            await prompt.waitForQuestion()
            var read = AppletRequest(.permissionQuestions)
            read.agentID = request.agentID
            let shown = await dispatcher.perform(read, caller: hub)
            let question = try XCTUnwrap(shown.permissionQuestions?.first)
            XCTAssertEqual(question.text, "Photo wants the camera")
            XCTAssertFalse(question.macOnly)
            let otherHost = await dispatcher.perform(read, caller: "library")
            XCTAssertEqual(otherHost.permissionQuestions, [])
            var reply = read
            reply.permissionAnswer = .init(id: question.id, allow: allow)
            let wrongHost = await dispatcher.perform(reply, caller: "library")
            XCTAssertNotNil(wrongHost.error)
            reply.agentID = UUID()
            let wrongAgent = await dispatcher.perform(reply, caller: hub)
            XCTAssertNotNil(wrongAgent.error)
            reply.agentID = request.agentID
            reply.owner = bot
            XCTAssertThrowsError(try reply.checkedForBot())
            let botAttempt = await dispatcher.perform(reply, caller: hub)
            XCTAssertNotNil(botAttempt.error)
            reply.owner = nil
            let sent = reply
            async let one = dispatcher.perform(sent, caller: hub)
            async let two = dispatcher.perform(sent, caller: hub)
            let results = await [one, two]
            XCTAssertEqual(results.filter { $0.error == nil }.count, 1)
            let final = await opening.value
            XCTAssertEqual(final.state == "running", allow)
            let replay = await dispatcher.perform(reply, caller: hub)
            XCTAssertNotNil(replay.error)
            let gone = await dispatcher.perform(read, caller: hub)
            XCTAssertEqual(gone.permissionQuestions, [])
            dispatcher.shutdown()
        }
    }

    func testStoppingWithdrawsDeviceAnswerAndSystemPromptsCannotBeAnswered() async throws {
        for macOnly in [true, false] {
            let dispatcher = try dispatcher()
            let request = try cameraRequest()
            let prompt = PermissionPrompt(dispatcher, offer: true, macOnly: macOnly)
            let opening = Task { await dispatcher.perform(request, caller: hub) }
            await prompt.waitForQuestion()
            var read = AppletRequest(.permissionQuestions)
            read.agentID = request.agentID
            let shown = await dispatcher.perform(read, caller: hub)
            let question = try XCTUnwrap(shown.permissionQuestions?.first)
            XCTAssertEqual(question.macOnly, macOnly)
            var reply = read
            reply.permissionAnswer = .init(id: question.id, allow: true)
            if macOnly {
                let blocked = await dispatcher.perform(reply, caller: hub)
                XCTAssertNotNil(blocked.error)
            }
            var stop = AppletRequest(.close)
            stop.cancelPermissionsFor = request.agentID
            _ = await dispatcher.perform(stop, caller: hub)
            let stale = await dispatcher.perform(reply, caller: hub)
            XCTAssertNotNil(stale.error)
            let gone = await dispatcher.perform(read, caller: hub)
            XCTAssertEqual(gone.permissionQuestions, [])
            prompt.answer?.resume(returning: nil)
            _ = await opening.value
            XCTAssertTrue(engine.pages.isEmpty)
        }
    }

    func testChangedNoodletCannotUseAnEarlierDeviceDecision() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher, offer: true)
        let opening = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        var read = AppletRequest(.permissionQuestions)
        read.agentID = request.agentID
        let shown = await dispatcher.perform(read, caller: hub)
        let question = try XCTUnwrap(shown.permissionQuestions?.first)
        try Data("changed".utf8).write(to: URL(fileURLWithPath: request.path!).appendingPathComponent("index.html"))
        read.permissionAnswer = .init(id: question.id, allow: true)
        let refused = await dispatcher.perform(read, caller: hub)
        XCTAssertNotNil(refused.error)
        prompt.answer?.resume(returning: "Changed")
        _ = await opening.value
        XCTAssertTrue(engine.pages.isEmpty)
    }

    func testPermissionAnsweredBeforeDeadlineAndPersonOpening() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let opening = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        prompt.answer?.resume(returning: nil)
        let opened = await opening.value
        XCTAssertNil(opened.error)
        XCTAssertEqual(opened.state, "running")
        prompt.alarm.continuation.yield()
        let idle = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertNil(idle.idle)
        dispatcher.shutdown()

        // The person can still open a bot's package without the bot's deadline.
        var person = request
        person.agentID = nil
        person.mode = "foreground"
        dispatcher.permissionSleep = { _ in XCTFail("Timed the person’s question") }
        dispatcher.authorize = { _ in
            XCTAssertFalse(AppletDispatcher.askingForBot)
            return nil
        }
        let foreground = await dispatcher.perform(person, caller: hub)
        XCTAssertEqual(foreground.state, "running")
        XCTAssertTrue(engine.pages.last?.isShown == true)
    }

    func testPendingPermissionOpensOnceAndWakesOnlyItsBot() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let opening = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        prompt.alarm.continuation.yield()
        let pending = await opening.value
        XCTAssertEqual(pending.errorCode, "permission-pending")
        XCTAssertTrue(pending.error?.contains("Photo") == true)
        XCTAssertTrue(pending.error?.contains("camera") == true)
        XCTAssertEqual(pending.viewAvailable, false)
        let session = try XCTUnwrap(dispatcher.sessions[XCTUnwrap(pending.sessionID)])
        XCTAssertNotNil(session.lock)
        XCTAssertTrue(engine.pages.isEmpty)
        let ask = try XCTUnwrap(session.question?.ask)
        let joined = await dispatcher.perform(request, caller: hub)
        XCTAssertEqual(joined.sessionID, session.id)
        XCTAssertEqual(joined.errorCode, pending.errorCode)
        var restart = AppletRequest(.restart, sessionID: session.id)
        restart.owner = bot
        restart.agentID = request.agentID
        let again = await dispatcher.perform(restart, caller: hub)
        XCTAssertEqual(again.errorCode, pending.errorCode)
        XCTAssertEqual(prompt.asks, 1)
        XCTAssertEqual(dispatcher.sessions.count, 1)
        var list = AppletRequest(.list)
        list.owner = bot
        let waiting = await dispatcher.perform(list, caller: hub)
        XCTAssertEqual(waiting.items?.map(\.sessionID), [session.id])
        XCTAssertEqual(waiting.items?.first?.state, "starting")
        let early = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertNil(early.idle)

        prompt.answer?.resume(returning: nil)
        await ask.value
        XCTAssertEqual(engine.pages.count, 1)
        XCTAssertNil(session.question)
        XCTAssertNotNil(session.lock)
        XCTAssertEqual(session.state, "running")
        let wrong = await dispatcher.perform(AppletRequest(.idle), caller: "another")
        XCTAssertNil(wrong.idle)
        let answer = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertEqual(answer.idle?.map(\.agentID), [request.agentID!])
        XCTAssertEqual(answer.idle?.first?.sessionID, session.id)
        XCTAssertTrue(answer.idle?.first?.note.contains("opened") == true)
        let repeatCheck = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertNil(repeatCheck.idle)
    }

    func testLibraryRaisesOnlyItsQuestionAndOpensTheSameSessionInFront() async throws {
        let dispatcher = try dispatcher()
        let first = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let botOpen = Task { await dispatcher.perform(first, caller: hub) }
        await prompt.waitForQuestion()
        prompt.alarm.continuation.yield()
        let pending = await botOpen.value
        XCTAssertEqual(pending.errorCode, "permission-pending")

        let second = try cameraRequest(for: other)
        let unrelated = PermissionPrompt(dispatcher)
        let otherOpen = Task { await dispatcher.perform(second, caller: hub) }
        await unrelated.waitForQuestion()
        var foreign = first
        foreign.mode = "foreground"
        XCTAssertThrowsError(try foreign.checkedForBot())
        foreign.agentID = nil
        let untrusted = await dispatcher.perform(foreign, caller: "another")
        XCTAssertNotNil(untrusted.error)
        foreign.owner = other
        let denied = await dispatcher.perform(foreign, caller: "library")
        XCTAssertNotNil(denied.error)
        XCTAssertEqual(prompt.focuses, 0)
        let library = await prompt.openFromLibrary(first, on: dispatcher)
        let repeated = await prompt.openFromLibrary(first, on: dispatcher)
        XCTAssertEqual(prompt.asks, 1)
        XCTAssertEqual(prompt.focuses, 2)
        XCTAssertEqual(unrelated.focuses, 0)
        XCTAssertTrue(engine.pages.isEmpty)
        unrelated.answer?.resume(returning: nil)
        let background = await otherOpen.value
        XCTAssertEqual(background.state, "running")
        XCTAssertEqual(engine.pages.first?.isShown, false)
        XCTAssertEqual(engine.pages.first?.muted, true)

        prompt.answer?.resume(returning: nil)
        for opening in [library, repeated] {
            let result = await opening.value
            XCTAssertNil(result.error)
            XCTAssertEqual(result.sessionID, pending.sessionID)
            XCTAssertEqual(result.mode, "foreground")
            XCTAssertEqual(result.state, "running")
        }
        XCTAssertEqual(engine.pages.count, 2)
        XCTAssertEqual(engine.pages.last?.isShown, true)
        XCTAssertEqual(engine.pages.last?.muted, false)
        let idle = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertEqual(idle.idle?.map(\.agentID), [first.agentID!])
    }

    func testLibraryJoiningBeforeDeadlineWaitsForRefusal() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let botOpen = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        let library = await prompt.openFromLibrary(request, on: dispatcher)
        prompt.alarm.continuation.yield()
        let pending = await botOpen.value
        XCTAssertEqual(pending.errorCode, "permission-pending")
        prompt.answer?.resume(returning: "Camera access refused.")
        let result = await library.value
        XCTAssertEqual(result.sessionID, pending.sessionID)
        XCTAssertEqual(result.errorCode, "permission-denied")
        XCTAssertEqual(result.state, "failed")
        XCTAssertNil(dispatcher.sessions[result.sessionID!]?.lock)
        XCTAssertTrue(engine.pages.isEmpty)
    }

    func testRestartKeepsTheWindowUntilPermissionIsAnswered() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        var person = request
        person.mode = "foreground"
        person.agentID = nil
        dispatcher.authorize = { _ in nil }
        let foreground = await dispatcher.perform(person, caller: hub)
        let old = try XCTUnwrap(engine.pages.first)
        let prompt = PermissionPrompt(dispatcher)
        var restart = AppletRequest(.restart, sessionID: foreground.sessionID)
        restart.owner = bot
        restart.agentID = request.agentID
        let opening = Task { await dispatcher.perform(restart, caller: hub) }
        await prompt.waitForQuestion()
        prompt.alarm.continuation.yield()
        let pending = await opening.value
        XCTAssertEqual(pending.errorCode, "permission-pending")
        XCTAssertFalse(old.stopped)
        let joined = await dispatcher.perform(request, caller: hub)
        XCTAssertEqual(joined.sessionID, pending.sessionID)
        let session = try XCTUnwrap(dispatcher.sessions[XCTUnwrap(pending.sessionID)])
        let ask = try XCTUnwrap(session.question?.ask)
        prompt.answer?.resume(returning: nil)
        await ask.value
        XCTAssertEqual(engine.pages.last?.replaced?.stopped, false)
        XCTAssertTrue(old.stopped)
        XCTAssertEqual(session.state, "running")
    }

    func testLatePermissionRefusalReleasesTheLockAndWakesOnce() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let opening = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        prompt.alarm.continuation.yield()
        let pending = await opening.value
        let session = try XCTUnwrap(dispatcher.sessions[XCTUnwrap(pending.sessionID)])
        let ask = try XCTUnwrap(session.question?.ask)
        prompt.answer?.resume(returning: "Camera permission refused.")
        await ask.value
        XCTAssertEqual(session.state, "failed")
        XCTAssertNil(session.lock)
        XCTAssertNil(session.question)
        XCTAssertTrue(engine.pages.isEmpty)
        XCTAssertFalse(dispatcher.isRunning(session.package.key))
        let answer = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertTrue(answer.idle?.first?.note.contains("Camera permission refused.") == true)
        let next = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertNil(next.idle)
        dispatcher.authorize = { _ in "Still refused." }
        let immediate = await dispatcher.perform(request, caller: hub)
        XCTAssertEqual(immediate.errorCode, "permission-denied")
        XCTAssertNotEqual(immediate.sessionID, session.id)
    }

    func testClosingAPendingSessionDiscardsEvenALateGrant() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let opening = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        prompt.alarm.continuation.yield()
        let pending = await opening.value
        let session = try XCTUnwrap(dispatcher.sessions[XCTUnwrap(pending.sessionID)])
        let ask = try XCTUnwrap(session.question?.ask)
        let library = await prompt.openFromLibrary(request, on: dispatcher)
        var close = AppletRequest(.close, sessionID: session.id)
        close.owner = bot
        let closed = await dispatcher.perform(close, caller: hub)
        XCTAssertEqual(closed.state, "stopped")
        let cancelled = await library.value
        XCTAssertEqual(cancelled.errorCode, "session-not-running")
        XCTAssertNil(session.lock)
        XCTAssertTrue(ask.isCancelled)
        dispatcher.authorize = { _ in nil }
        let next = await dispatcher.perform(request, caller: hub)
        XCTAssertEqual(next.state, "running")
        prompt.answer?.resume(returning: nil)
        await ask.value
        XCTAssertEqual(session.state, "stopped")
        XCTAssertEqual(engine.pages.count, 1)
        XCTAssertEqual(dispatcher.sessions.values.filter(\.isActive).map(\.id), [next.sessionID!])
        let idle = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertNil(idle.idle)
    }

    func testOnlyTheRightHostCanWithdrawItsStoppedBotsQuestion() async throws {
        let dispatcher = try dispatcher()
        let request = try cameraRequest()
        let prompt = PermissionPrompt(dispatcher)
        let opening = Task { await dispatcher.perform(request, caller: hub) }
        await prompt.waitForQuestion()
        let session = try XCTUnwrap(dispatcher.sessions.values.first)
        let ask = try XCTUnwrap(session.question?.ask)
        let library = await prompt.openFromLibrary(request, on: dispatcher)
        var withdraw = AppletRequest(.close)
        withdraw.cancelPermissionsFor = request.agentID
        withdraw.owner = bot
        XCTAssertThrowsError(try withdraw.validate())
        withdraw.owner = nil
        let wrong = await dispatcher.perform(withdraw, caller: "another")
        XCTAssertNotNil(wrong.error)
        withdraw.cancelPermissionsFor = UUID(uuidString: other)
        _ = await dispatcher.perform(withdraw, caller: hub)
        XCTAssertNotNil(session.lock)
        withdraw.cancelPermissionsFor = request.agentID
        _ = await dispatcher.perform(withdraw, caller: hub)
        let ended = await opening.value
        XCTAssertEqual(ended.errorCode, "session-not-running")
        let cancelled = await library.value
        XCTAssertEqual(cancelled.errorCode, "session-not-running")
        XCTAssertNil(session.lock)
        XCTAssertTrue(ask.isCancelled)
        prompt.answer?.resume(returning: nil)
        await ask.value
        XCTAssertTrue(engine.pages.isEmpty)
        XCTAssertFalse(session.isActive)
    }

    func testANoodletAskingForPermissionsIsRefused() async throws {
        let dispatcher = try dispatcher()
        let url = try noodlet(manifest: #"{"version":1,"title":"Cam","runtime":"html","entry":"index.html","permissions":["camera"]}"#)
        let opened = await open(dispatcher, url)
        XCTAssertEqual(opened.state, "failed")
        XCTAssertTrue(opened.error?.hasPrefix("Servers give noodlets no permissions.") == true)
        XCTAssertTrue(engine.pages.isEmpty)
    }

    func testRecordingNeedsAHostThatRecords() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        var record = AppletRequest(.recordStart, sessionID: opened.sessionID)
        record.owner = bot
        let refused = await dispatcher.perform(record, caller: hub)
        XCTAssertEqual(refused.errorCode, "unsupported-operation")
    }

    /// Freezes the session's page `times` times, four seconds apart, on a clock of the test's own.
    private func freeze(_ session: NoodletSession, _ page: StandInPage, times: Int) async throws {
        session.watching?.cancel()
        for _ in 0..<100 where session.responsiveness.asked != nil { await Task.yield() }
        let start = ContinuousClock.now + .seconds(3600)
        for time in 0..<times {
            let asked = start + .seconds(time * 4)
            page.frozen = true
            session.check(at: asked)
            for second in 1...3 { session.check(at: asked + .seconds(second)) }
            page.frozen = false
            for _ in 0..<1000 where session.responsiveness.asked != nil { await Task.yield() }
            XCTAssertNil(session.responsiveness.asked)
        }
    }

    /// A noodlet running unseen for a bot that freezes over and over is stopped, and the bot is told why.
    func testAHeadlessNoodletThatKeepsFreezingIsStopped() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        let session = try XCTUnwrap(dispatcher.sessions[try XCTUnwrap(opened.sessionID)]), page = engine.pages[0]
        try await freeze(session, page, times: 4)
        XCTAssertEqual(session.state, "running")
        try await freeze(session, page, times: 5)
        XCTAssertEqual(session.state, "failed")
        XCTAssertTrue(page.stopped)
        var eval = AppletRequest(.eval, sessionID: session.id)
        eval.owner = bot
        let refused = await dispatcher.perform(eval, caller: hub)
        XCTAssertEqual(refused.errorCode, "session-not-running")
        XCTAssertTrue(refused.error?.contains("froze") == true, refused.error ?? "Nothing said")
    }

    /// One on the person's own data may hold what they have not saved, so it is left running.
    func testABackgroundNoodletThatKeepsFreezingIsLeftRunning() async throws {
        let dispatcher = try dispatcher()
        var request = AppletRequest(.open)
        request.path = try noodlet().path
        request.owner = bot
        request.mode = "background"
        let opened = await dispatcher.perform(request, caller: hub)
        let session = try XCTUnwrap(dispatcher.sessions[try XCTUnwrap(opened.sessionID)])
        XCTAssertNil(session.watching)
    }

    /// A recording is never cut off for freezing; the bot hears of it with the video instead.
    func testARecordingGoesOnThroughFreezesAndSaysSo() async throws {
        let recording = StandInRecording(), dispatcher = try dispatcher(recording: recording)
        let opened = await open(dispatcher, try noodlet())
        let session = try XCTUnwrap(dispatcher.sessions[try XCTUnwrap(opened.sessionID)])
        var record = AppletRequest(.recordStart, sessionID: session.id)
        record.owner = bot
        let started = await dispatcher.perform(record, caller: hub)
        XCTAssertNil(started.error)
        try await freeze(session, engine.pages[0], times: 6)
        XCTAssertEqual(session.state, "running")
        record.operation = .recordStop
        let stopped = await dispatcher.perform(record, caller: hub)
        XCTAssertEqual(stopped.text, "\(AppletOperation.cutRecording) It froze.")
    }

    /// A video lasts up to five minutes, and whoever asks for one waits long enough to get it.
    func testAVideoCanLastFiveMinutes() throws {
        for operation in [AppletOperation.record, .recordStart] {
            var request = AppletRequest(operation, sessionID: UUID())
            request.text = operation == .record ? "return 1" : nil
            request.duration = 300
            XCTAssertNoThrow(try request.validate())
            request.duration = 301
            XCTAssertThrowsError(try request.validate())
        }
        XCTAssertEqual(AppletOperation.filmingGrace(for: 30), 10)
        XCTAssertEqual(AppletOperation.filmingGrace(for: 300), 50)
        let late = AppletOperation.filmingGrace(for: AppletOperation.longestRecording)
        XCTAssertGreaterThan(Double(AppletOperation.record.timeout), AppletOperation.longestRecording + late)
        XCTAssertGreaterThan(Double(AppletOperation.recordStop.timeout), late)
    }

    /// A noodlet the person has in front of them stays up until its next version has taken its place.
    func testRestartingANoodletThePersonSeesReplacesItsWindow() async throws {
        let dispatcher = try dispatcher()
        var open = AppletRequest(.open)
        open.path = try noodlet().path
        open.mode = "foreground"
        let opened = await dispatcher.perform(open, caller: hub)
        XCTAssertNil(opened.error)
        let restarted = await dispatcher.perform(AppletRequest(.restart, sessionID: opened.sessionID), caller: hub)
        XCTAssertNil(restarted.error)
        XCTAssertEqual(restarted.mode, "foreground")
        let (old, new) = (engine.pages[0], engine.pages[1])
        XCTAssertTrue(old.madeWay)
        XCTAssertTrue(new.replaced?.page === old)
        XCTAssertEqual(new.replaced?.stopped, false, "It was gone before the next one came up")
        XCTAssertTrue(old.stopped)

        // Once the person has closed it, it comes back out of sight.
        new.isShown = false
        let again = await dispatcher.perform(AppletRequest(.restart, sessionID: restarted.sessionID), caller: hub)
        XCTAssertEqual(again.mode, "background")
        XCTAssertNil(engine.pages[2].replaced)
    }

    func testClosingItsWindowEndsTheSession() async throws {
        let dispatcher = try dispatcher()
        var open = AppletRequest(.open)
        open.path = try noodlet().path
        open.mode = "foreground"
        let opened = await dispatcher.perform(open, caller: hub)
        var changes = 0
        dispatcher.changed = { changes += 1 }
        engine.pages.first?.closed?()
        XCTAssertEqual(changes, 1)
        let status = await dispatcher.perform(AppletRequest(.status, sessionID: opened.sessionID), caller: hub)
        XCTAssertEqual(status.state, "stopped")
        XCTAssertEqual(status.viewAvailable, false)
    }

    /// A noodlet's own app is no bot, and uses only its own noodlet.
    func testAHostMayAllowAnOwnerThatIsNoBotOneNoodlet() async throws {
        let dispatcher = try dispatcher()
        let mine = await open(dispatcher, try noodlet()), another = await open(dispatcher, try noodlet("Other"))
        dispatcher.allows = { owner, noodlet in owner == "app" && noodlet == mine.noodletID }
        func archive(_ id: UUID?) async -> AppletResponse {
            var request = AppletRequest(.archive)
            request.noodletID = id
            request.owner = "app"
            return await dispatcher.perform(request, caller: "app")
        }
        let given = await archive(mine.noodletID)
        XCTAssertNil(given.error)
        let refused = await archive(another.noodletID)
        XCTAssertEqual(refused.errorCode, "session-unavailable")
    }

    /// A bot that leaves a session running unused is asked, through its app, to close it.
    func testTheAppIsToldOfASessionItsBotLeftUnused() async throws {
        let dispatcher = try dispatcher()
        var clock = Date(timeIntervalSince1970: 1_000_000)
        dispatcher.now = { clock }
        var request = AppletRequest(.open)
        request.path = try noodlet().path
        request.owner = bot
        request.mode = "headless"
        request.agentID = UUID(uuidString: bot)
        let opened = await dispatcher.perform(request, caller: hub)
        clock = clock.addingTimeInterval(AppletIdleWatch.running + 1)
        let notices = await dispatcher.perform(AppletRequest(.idle), caller: hub).idle
        XCTAssertEqual(notices?.map(\.sessionID), [try XCTUnwrap(opened.sessionID)])
        let again = await dispatcher.perform(AppletRequest(.idle), caller: hub)
        XCTAssertNil(again.idle, "Told once")
    }

    func testKeysFromAViewerAreScriptAndPointersAreEvents() async throws {
        let dispatcher = try dispatcher()
        let opened = await open(dispatcher, try noodlet())
        let session = try XCTUnwrap(dispatcher.sessions[XCTUnwrap(opened.sessionID)])
        let page = try XCTUnwrap(engine.pages.first)
        try await dispatcher.deliver(.key(.space), to: session)
        XCTAssertTrue(page.evaluated.last?.contains("KeyboardEvent") == true)
        try await dispatcher.deliver(.pointer(.down, x: 0.5, y: 0.5), to: session)
        XCTAssertEqual(page.delivered.count, 1)
    }
}
