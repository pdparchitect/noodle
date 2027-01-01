// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodletFormat
import SurfaceWire
import XCTest

@testable import NoodletWeb

/// A store kept in memory that remembers what it was asked.
final class MemoryStore: NoodletStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: String] = [:]
    private(set) var calls: [NoodletStoreCall] = []

    func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
        lock.withLock {
            calls.append(call)
            switch call.operation {
            case "read": return files[call.path ?? ""].map(NoodletValue.text) ?? .null
            case "write": files[call.path ?? ""] = call.data; return .bool(true)
            case "list":
                return .entries(files.filter { $0.key.hasPrefix(call.path ?? "") }.keys.sorted().map {
                    NoodletEntry(path: $0, size: Data(base64Encoded: files[$0] ?? "")?.count ?? 0, modified: "2026-10-01T00:00:00Z")
                })
            default: return .names(["key"])
            }
        }
    }
}

/// What a noodlet's page is given and allowed, whichever web engine runs it.
@MainActor final class PageRulesTests: XCTestCase {
    func testChangeDetailIsDataAndReconnectClearsIt() throws {
        let script = try NoodletBridge.dataChangeScript(path: "storage/a%22%2Fb.json", personal: true)
        XCTAssertTrue(script.contains("noodledatachange"))
        func detail(_ script: String) throws -> [String: Any] {
            let payload = try XCTUnwrap(script.components(separatedBy: "detail: ").last).dropLast(3)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        }
        let fields = try detail(script)
        XCTAssertEqual(fields["key"] as? String, "a\"/b")
        XCTAssertEqual(fields["personal"] as? Bool, true)
        let refresh = try detail(NoodletBridge.dataChangeScript(path: nil, personal: nil))
        XCTAssertEqual(refresh.values.filter { $0 is NSNull }.count, 3)
    }

    private func bridge(localNetwork: Bool = false, features: [String] = []) -> (NoodletBridge, MemoryStore) {
        let store = MemoryStore()
        return (NoodletBridge(store: store, features: features, localNetwork: localNetwork, log: { _, _ in }), store)
    }

    func testDataAndSecretsGoToTheStoreAsThePageAsked() async throws {
        let (bridge, store) = bridge()
        let wrote = await bridge.handle(operation: "write", body: ["operation": "write", "path": "a.txt", "data": "aGk="])
        XCTAssertEqual(wrote.0 as? Bool, true)
        let read = await bridge.handle(operation: "read", body: ["operation": "read", "path": "a.txt"])
        XCTAssertEqual(read.0 as? String, "aGk=")
        let listed = await bridge.handle(operation: "list", body: ["operation": "list", "path": ""])
        XCTAssertEqual((listed.0 as? [[String: Any]])?.map { $0["path"] as? String }, ["a.txt"])
        let names = await bridge.handle(operation: "secret", body: ["operation": "secret", "action": "names"])
        XCTAssertEqual(names.0 as? [String], ["key"])
        XCTAssertEqual(store.calls, [
            NoodletStoreCall(operation: "write", path: "a.txt", data: "aGk="),
            NoodletStoreCall(operation: "read", path: "a.txt"),
            NoodletStoreCall(operation: "list", path: ""),
            NoodletStoreCall(operation: "secret", action: "names"),
        ])
    }

    func testWhatThePageLeavesToItsAppGoesToTheHost() async throws {
        let (bridge, _) = bridge()
        let alone = await bridge.handle(operation: "window", body: ["action": "zoom"])
        XCTAssertNil(alone.0)
        XCTAssertEqual(alone.1, "Unknown bridge operation.")
        bridge.host = { operation, _ in
            guard operation == "window" else { throw NoodletBridge.unknownOperation }
            return "moved"
        }
        let answered = await bridge.handle(operation: "window", body: ["action": "zoom"])
        XCTAssertEqual(answered.0 as? String, "moved")
        let unknown = await bridge.handle(operation: "openFile", body: [:])
        XCTAssertEqual(unknown.1, "Unknown bridge operation.")
    }

    func testFeaturesSayWhatThePageCanUse() throws {
        XCTAssertEqual(bridge().0.features, ["storage", "data", "secrets", "network"])
        XCTAssertEqual(bridge(localNetwork: true, features: ["files"]).0.features,
                       ["storage", "data", "secrets", "network", "local-network", "files"])
    }

    func testTheBridgeScriptListsWhatThePageCanUse() throws {
        let script = bridge(features: ["files"]).0.script(root: URL(fileURLWithPath: "/tmp/Game.noodlet"))
        XCTAssertTrue(script.contains(#"const features = ["storage","data","secrets","network","files"], scriptName = 'noodle', noodleToken = null;"#))
        XCTAssertTrue(script.contains("window.webkit.messageHandlers.noodle.postMessage"), "Bridge.js is bundled")
    }

    /// Where the engine cannot say which frame sent a message, only one carrying the main page's token is answered.
    func testAMessageWithoutTheMainPagesTokenIsRefused() async throws {
        let store = MemoryStore()
        let bridge = NoodletBridge(store: store, tokened: true, log: { _, _ in })
        let token = try XCTUnwrap(bridge.token)
        XCTAssertTrue(bridge.script(root: URL(fileURLWithPath: "/tmp/Game.noodlet")).contains("noodleToken = '\(token)'"))
        XCTAssertTrue(bridge.recordingScripts(testClock: false).allSatisfy { $0.contains(token) })
        let framed = await bridge.receive(["operation": "read", "path": "a.txt"])
        XCTAssertEqual(framed.1, "The bridge is available only to the noodlet's main page.")
        let forged = await bridge.receive(["operation": "read", "path": "a.txt", "token": "guess"])
        XCTAssertNotNil(forged.1)
        let main = await bridge.receive(["operation": "read", "path": "a.txt", "token": token])
        XCTAssertNil(main.1)
        XCTAssertEqual(store.calls, [NoodletStoreCall(operation: "read", path: "a.txt")])
        XCTAssertNil(NoodletBridge(store: store, log: { _, _ in }).token)
    }

    /// A web request's response waits for the page once, and is gone when the page goes.
    func testAResponseIsReadOnceAndDiscardedWithThePage() throws {
        let responses = NoodletResponses()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("body".utf8).write(to: file)
        let url = responses.serve(file)
        XCTAssertTrue(NoodletPackageSite.contains(url))
        XCTAssertEqual(responses.take(url), file)
        XCTAssertNil(responses.take(url))
        let reply = NoodletPackageSite.reply(sending: file)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(try reply.file?.readToEnd(), Data("body".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: other)
        _ = responses.serve(other)
        responses.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }

    /// A package file is served whole or by the range asked, never one outside the package.
    func testPackageFilesAreServedByRange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("0123456789".utf8).write(to: root.appendingPathComponent("tone.wav"))
        let url = try NoodletPackageSite.url("tone.wav")
        let whole = NoodletPackageSite.reply(to: url, method: "GET", range: nil, root: root, offline: false)
        XCTAssertEqual(whole.status, 200)
        XCTAssertEqual(whole.headers["Content-Length"], "10")
        XCTAssertEqual(whole.headers["Accept-Ranges"], "bytes")
        let part = NoodletPackageSite.reply(to: url, method: "GET", range: "bytes=2-4", root: root, offline: false)
        XCTAssertEqual(part.status, 206)
        XCTAssertEqual(part.headers["Content-Range"], "bytes 2-4/10")
        XCTAssertEqual(try part.file?.read(upToCount: part.length), Data("234".utf8))
        XCTAssertEqual(NoodletPackageSite.reply(to: url, method: "GET", range: "bytes=20-", root: root, offline: false).status, 416)
        XCTAssertEqual(NoodletPackageSite.reply(to: try NoodletPackageSite.url("missing.wav"), method: "GET", range: nil,
                                                root: root, offline: false).status, 404)
        XCTAssertEqual(NoodletPackageSite.reply(to: URL(string: "https://example.com/tone.wav"), method: "GET", range: nil,
                                                root: root, offline: false).status, 404)
    }

    nonisolated func testThePageStaysOnItsPackageAndLeavesFilesAndLinksToThePerson() {
        let decide = { (url: String, download: Bool, link: Bool, main: Bool) in
            NoodletNavigation.decide(URL(string: url)!, shouldPerformDownload: download, linkActivated: link, mainFrame: main,
                                     sourceScheme: "noodlet-package")
        }

        // Its own files and a blank page load as before.
        XCTAssertEqual(decide("noodlet-package://noodlet/index.html", false, false, true), .allow)
        XCTAssertEqual(decide("about:blank", false, false, true), .allow)

        // <a download> saves a package file, a blob or a data URL where the person chooses.
        XCTAssertEqual(decide("noodlet-package://noodlet/notes.txt", true, true, true), .download)
        XCTAssertEqual(decide("blob:noodlet-package://noodlet/4a1c2e0b-0000-4000-8000-000000000000", true, true, true), .download)
        XCTAssertEqual(decide("data:text/plain;base64,aGk=", true, true, true), .download)
        // ... but never a file from elsewhere, nor a blob the page merely navigates to.
        XCTAssertEqual(decide("file:///tmp/Some.noodlet/notes.txt", true, true, true), .cancel)
        XCTAssertEqual(decide("blob:noodlet-package://noodlet/4a1c2e0b-0000-4000-8000-000000000000", false, true, true), .cancel)

        // A web link the person follows from the main page opens in their browser.
        XCTAssertEqual(decide("https://example.com/", false, true, true), .openExternally)
        XCTAssertEqual(decide("http://example.com/", false, true, true), .openExternally)
        // Scripted navigation, subframes and other schemes still go nowhere.
        XCTAssertEqual(decide("https://example.com/", false, false, true), .cancel)
        XCTAssertEqual(decide("https://example.com/", false, true, false), .cancel)
        XCTAssertEqual(decide("file:///etc/hosts", false, true, true), .cancel)
        XCTAssertEqual(decide("file:///tmp/Some.noodlet/index.html", false, false, true), .cancel)
        XCTAssertEqual(decide("mailto:someone@example.com", false, true, true), .cancel)
        // The package scheme reaches only the package, under its one host.
        XCTAssertEqual(decide("noodlet-package://other/index.html", false, false, true), .cancel)
    }

    /// A frame inside the page may show a site its manifest lists, and only that: the page itself
    /// stays on its package, and a frame never shows a site it does not list.
    nonisolated func testAFrameShowsOnlyTheSitesItsManifestEmbeds() {
        let embeds = ["https://www.youtube-nocookie.com", "https://player.vimeo.com"]
        let decide = { (url: String, link: Bool, main: Bool, inFrame: Bool) in
            NoodletNavigation.decide(URL(string: url)!, shouldPerformDownload: false, linkActivated: link, mainFrame: main,
                                     sourceScheme: main ? "noodlet-package" : "https", inFrame: inFrame, embeds: embeds)
        }

        // Blake's videos load in their frames, from the page or from a frame inside a listed one.
        XCTAssertEqual(decide("https://www.youtube-nocookie.com/embed/aircAruvnKk?autoplay=1&rel=0", false, true, true), .allow)
        XCTAssertEqual(decide("https://player.vimeo.com/video/76979871", false, true, true), .allow)
        XCTAssertEqual(decide("https://player.vimeo.com/video/76979871", false, false, true), .allow)
        // A site it does not list stays out of frames, including a redirect a listed site makes.
        XCTAssertEqual(decide("https://example.com/", false, true, true), .cancel)
        XCTAssertEqual(decide("https://www.youtube.com/embed/aircAruvnKk", false, false, true), .cancel)
        XCTAssertEqual(decide("http://player.vimeo.com/video/76979871", false, true, true), .cancel)
        // The page itself never leaves its package for a listed site; a click still opens it in the browser.
        XCTAssertEqual(decide("https://player.vimeo.com/video/76979871", false, true, false), .cancel)
        // Nor does a listed site's frame take over the page, or open a window, with one.
        XCTAssertEqual(decide("https://player.vimeo.com/video/76979871", false, false, false), .cancel)
        XCTAssertEqual(decide("https://player.vimeo.com/video/76979871", true, false, false), .cancel)
        XCTAssertEqual(decide("https://player.vimeo.com/video/76979871", true, true, false), .openExternally)
        XCTAssertEqual(decide("https://example.com/", true, true, false), .openExternally)
        // Without embeds, frames stay as empty as before.
        XCTAssertEqual(NoodletNavigation.decide(URL(string: "https://player.vimeo.com/video/1")!, shouldPerformDownload: false,
                                                linkActivated: false, mainFrame: true, sourceScheme: "noodlet-package",
                                                inFrame: true), .cancel)
        // A listed site's file is never saved for it.
        XCTAssertEqual(NoodletNavigation.decide(URL(string: "https://player.vimeo.com/video.mp4")!, shouldPerformDownload: true,
                                                linkActivated: true, mainFrame: false, sourceScheme: "https", inFrame: true,
                                                embeds: embeds), .cancel)
    }

    /// An embedded site's frame neither saves files nor moves the page: what it offers to download
    /// brings up no save panel under a name it picks, it cannot send the page to about:blank or
    /// reload it at an address of its choosing, and it cannot frame the package's own pages, which
    /// would share the page's origin. The package's own page and frames still do all of it.
    nonisolated func testAnEmbeddedSiteNeitherSavesFilesNorMovesThePage() {
        let decide = { (url: String, download: Bool, main: Bool, source: String?, inFrame: Bool) in
            NoodletNavigation.decide(URL(string: url)!, shouldPerformDownload: download, linkActivated: true, mainFrame: main,
                                     sourceScheme: source, inFrame: inFrame, embeds: ["https://player.vimeo.com"])
        }
        let blob = "blob:https://player.vimeo.com/4a1c2e0b-0000-4000-8000-000000000000"
        let data = "data:application/octet-stream;base64,aGk="

        // A listed site's frame offering "Noodle Update.command": no save panel.
        XCTAssertEqual(decide(blob, true, false, "https", true), .cancel)
        XCTAssertEqual(decide(data, true, false, "https", true), .cancel)
        XCTAssertEqual(decide("noodlet-package://noodlet/notes.txt", true, false, "https", true), .cancel)
        XCTAssertEqual(decide(blob, true, false, nil, true), .cancel)
        // The package's page, or a frame of its own, still saves what it offers.
        XCTAssertEqual(decide("blob:noodlet-package://noodlet/4a1c2e0b-0000-4000-8000-000000000000", true, true,
                              "noodlet-package", false), .download)
        XCTAssertEqual(decide(data, true, false, "noodlet-package", true), .download)

        // A listed site's frame cannot empty the page or reload it at an address it picks.
        XCTAssertEqual(decide("about:blank", false, false, "https", false), .cancel)
        XCTAssertEqual(decide("noodlet-package://noodlet/index.html?mode=admin#start", false, false, "https", false), .cancel)
        XCTAssertEqual(decide("noodlet-package://noodlet/index.html", false, false, nil, false), .cancel)
        // The page itself, or a frame of its own, may.
        XCTAssertEqual(decide("about:blank", false, true, "noodlet-package", false), .allow)
        XCTAssertEqual(decide("noodlet-package://noodlet/index.html?level=2", false, true, "noodlet-package", false), .allow)
        XCTAssertEqual(decide("noodlet-package://noodlet/index.html?level=2", false, false, "noodlet-package", false), .allow)

        // A listed site cannot frame the package's pages, in its own frame or one inside it.
        XCTAssertEqual(decide("noodlet-package://noodlet/index.html?x", false, false, "https", true), .cancel)
        XCTAssertEqual(decide("noodlet-package://noodlet/inner.html", false, false, nil, true), .cancel)
        // The package frames its own pages, and any frame may start blank.
        XCTAssertEqual(decide("noodlet-package://noodlet/inner.html", false, true, "noodlet-package", true), .allow)
        XCTAssertEqual(decide("noodlet-package://noodlet/inner.html", false, false, "noodlet-package", true), .allow)
        XCTAssertEqual(decide("about:blank", false, false, "https", true), .allow)
    }

    /// The camera, microphone and screen go only to the package's own pages: a frame of an
    /// embedded site never inherits what the noodlet declares, even with allow="camera".
    nonisolated func testOnlyThePackageItselfMayCapture() {
        let declared = ["camera", "microphone", "screen-capture"]
        let package = NoodletPackageSite.scheme
        XCTAssertTrue(NoodletBridge.mayCapture(["camera", "microphone"], permissions: declared, origin: package, frame: package))
        XCTAssertTrue(NoodletBridge.mayCapture(["screen-capture"], permissions: declared, origin: package, frame: package))
        XCTAssertFalse(NoodletBridge.mayCapture(["camera"], permissions: ["microphone"], origin: package, frame: package))
        XCTAssertFalse(NoodletBridge.mayCapture(["camera"], permissions: declared, origin: "https", frame: "https"))
        XCTAssertFalse(NoodletBridge.mayCapture(["microphone"], permissions: declared, origin: package, frame: "https"))
        XCTAssertFalse(NoodletBridge.mayCapture(["screen-capture"], permissions: declared, origin: "https", frame: package))
        XCTAssertFalse(NoodletBridge.mayCapture(["camera"], permissions: declared, origin: "", frame: ""))
    }

    /// The package's own files are saved when the page cannot show them, but an embedded site
    /// never brings up a save panel: what it cannot show is not loaded.
    nonisolated func testOnlyThePackagesOwnFilesAreSavedFromAResponse() {
        let respond = { (url: String, showable: Bool, disposition: String) in
            NoodletNavigation.respond(to: URL(string: url), canShow: showable, disposition: disposition)
        }
        XCTAssertEqual(respond("noodlet-package://noodlet/index.html", true, ""), .allow)
        XCTAssertEqual(respond("noodlet-package://noodlet/notes.zip", false, ""), .download)
        XCTAssertEqual(respond("noodlet-package://noodlet/notes.txt", true, "attachment; filename=notes.txt"), .download)
        XCTAssertEqual(respond("https://player.vimeo.com/video/76979871", true, ""), .allow)
        XCTAssertEqual(respond("https://player.vimeo.com/setup.zip", false, ""), .cancel)
        XCTAssertEqual(respond("https://player.vimeo.com/notes.txt", true, "Attachment"), .cancel)
    }

    /// An embedded site's frame can see `webkit.messageHandlers.noodle`, as every frame can, but
    /// the bridge answers only the noodlet's own main page.
    nonisolated func testAnEmbeddedSiteIsNeverTrustedByTheBridge() {
        for url in ["https://www.youtube-nocookie.com/embed/aircAruvnKk", "https://player.vimeo.com/video/76979871"] {
            XCTAssertFalse(NoodletBridge.isTrustedSource(isMainFrame: false, url: URL(string: url)), url)
            XCTAssertFalse(NoodletBridge.isTrustedSource(isMainFrame: true, url: URL(string: url)), url)
        }
    }

    /// A game that runs on Shift reads it as a keyboard reports the left one.
    nonisolated func testModifierKeysArriveAsTheLeftOnes() throws {
        let shift = try XCTUnwrap(PageKeys.script(for: .hold(key: "shift", pressed: true)))
        XCTAssertTrue(shift.contains(#""key":"Shift""#) && shift.contains(#""code":"ShiftLeft""#) && shift.contains(#""keyCode":16"#), shift)
        XCTAssertTrue(try XCTUnwrap(PageKeys.script(for: .hold(key: "control", pressed: true))).contains(#""code":"ControlLeft""#))
        XCTAssertTrue(try XCTUnwrap(PageKeys.script(for: .hold(key: "alt", pressed: false))).contains(#""code":"AltLeft""#))
    }

    nonisolated func testOnlyTheNoodletsOwnMainPageIsTrusted() {
        let inside = URL(string: "noodlet-package://noodlet/index.html")

        XCTAssertTrue(NoodletBridge.isTrustedSource(isMainFrame: true, url: inside))

        // Subframes are never trusted, even from inside the package.
        XCTAssertFalse(NoodletBridge.isTrustedSource(isMainFrame: false, url: inside))
        // A missing URL is not trusted.
        XCTAssertFalse(NoodletBridge.isTrustedSource(isMainFrame: true, url: nil))
        // Remote origins, files and other hosts of the scheme are never trusted.
        for url in ["https://example.com/index.html", "file:///tmp/Some.noodlet/index.html", "noodlet-package://other/index.html",
                    "about:blank"] {
            XCTAssertFalse(NoodletBridge.isTrustedSource(isMainFrame: true, url: URL(string: url)), url)
        }
    }

    /// Each script gets SharedArrayBuffer first, without losing its strictness or moving a line;
    /// a range asks for bytes the file has, or for none.
    nonisolated func testPackageScriptsAndRangesAreServedAsAsked() {
        let shim = NoodletPackageSite.sharedArrayBuffer
        let served = { (script: String) in String(decoding: NoodletPackageSite.withSharedArrayBuffer(Data(script.utf8)), as: UTF8.self) }
        XCTAssertEqual(served("let a;\nlet b;"), shim + "let a;\nlet b;")
        XCTAssertEqual(served("\"use strict\";var a;"), "\"use strict\";" + shim + "var a;")
        XCTAssertEqual(served("'use strict'\nvar a;"), "'use strict';" + shim + "\nvar a;")
        XCTAssertEqual(served("#!/usr/bin/env node\nrun();"), "#!/usr/bin/env node\n" + shim + "run();")
        XCTAssertEqual(served("\u{FEFF}\"use strict\";x()"), "\u{FEFF}\"use strict\";" + shim + "x()")

        let range = { NoodletPackageSite.byteRange($0, size: 10) }
        XCTAssertEqual(range("bytes=2-4"), 2..<5)
        XCTAssertEqual(range("bytes=7-"), 7..<10)
        XCTAssertEqual(range("bytes=-3"), 7..<10)
        XCTAssertEqual(range("bytes=8-99"), 8..<10)
        XCTAssertEqual(range("bytes=0-1,4-5"), 0..<10)
        XCTAssertNil(range("bytes=10-"))
        XCTAssertNil(range("bytes=5-2"))
        XCTAssertNil(range("bytes=-0"))
        XCTAssertEqual(NoodletPackageSite.mimeType("game.wasm"), "application/wasm")
        XCTAssertEqual(NoodletPackageSite.mimeType("lib/engine.mjs"), "text/javascript")
        XCTAssertEqual(NoodletPackageSite.mimeType("index.html"), "text/html")
        XCTAssertEqual(NoodletPackageSite.mimeType("game.pck"), "application/octet-stream")
        // Only the package frames its own pages, as testAFrameInsideThePageCannotUseTheBridge does.
        XCTAssertEqual(NoodletPackageSite.isolation["Content-Security-Policy"], "frame-ancestors 'self'")
    }

    /// Before its first frame a page is starting; once drawn it is not responding only while it
    /// leaves the app's question unanswered.
    nonisolated func testAPageIsStartingUntilItDrawsAndNotRespondingWhileItLeavesAQuestionUnanswered() {
        let start = ContinuousClock.now
        var state = NoodletResponsiveness()
        XCTAssertNil(state.notice(at: start))
        state.began = start
        XCTAssertNil(state.notice(at: start + .milliseconds(500)))
        XCTAssertEqual(state.notice(at: start + .seconds(1)), .starting)
        state.asked = start + .seconds(1)
        XCTAssertEqual(state.notice(at: start + .seconds(5)), .starting)
        state.drawn = true
        XCTAssertNil(state.notice(at: start + .milliseconds(2500)))
        XCTAssertEqual(state.notice(at: start + .seconds(3)), .notResponding)
        state.asked = nil
        XCTAssertNil(state.notice(at: start + .seconds(9)))
    }

    /// Five freezes within 30 seconds are too many; the same five spread out are not.
    nonisolated func testAPageThatKeepsFreezingFreezesTooOften() {
        let start = ContinuousClock.now
        var often = NoodletFreezes(), seldom = NoodletFreezes()
        XCTAssertEqual((0..<5).map { often.again(at: start + .seconds($0 * 4)) }, [false, false, false, false, true])
        XCTAssertEqual((0..<5).map { seldom.again(at: start + .seconds($0 * 10)) }, [false, false, false, false, false])
    }
}
