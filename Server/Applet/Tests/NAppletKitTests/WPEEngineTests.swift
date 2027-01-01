// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import NoodletWeb
import XCTest

@testable import NAppletKit

extension WPEEngine {
    /// WebKit runs once in a process; each test's pages keep their own data folders.
    static let forTests = WPEEngine(data: FileManager.default.temporaryDirectory.appendingPathComponent("nappletd-tests-\(getpid())"))
}

/// Noodlets' pages in WPE WebKit, answered by the dispatcher every host shares.
@MainActor final class WPEEngineTests: XCTestCase {
    private let hub = "uid:900", bot = "4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00"
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func dispatcher() throws -> AppletDispatcher {
        let data = root.appendingPathComponent("Applet")
        let library = try BotLibrary(root: data, folders: [BotFolder(url: root.appendingPathComponent("Bots"), isHub: true)],
                                     secrets: AppletSecrets(storage: FileSecretStorage(file: data.appendingPathComponent("secrets.json"))))
        return AppletDispatcher(library: library, engine: WPEEngine.forTests, callers: .init(hub: hub), authorize: { _ in nil },
                                permissions: { _ in nil }, capabilities: ["inspect", "eval"])
    }

    private func noodlet(_ html: String) throws -> URL {
        let url = root.appendingPathComponent("Bots/\(bot)/workspace/Game.noodlet")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(#"{"version":1,"title":"Game","runtime":"html","entry":"index.html"}"#.utf8).write(to: url.appendingPathComponent("noodlet.json"))
        try Data(html.utf8).write(to: url.appendingPathComponent("index.html"))
        return url
    }

    private func ask(_ dispatcher: AppletDispatcher, _ operation: AppletOperation, session: UUID? = nil,
                     _ change: (inout AppletRequest) -> Void = { _ in }) async -> AppletResponse {
        var request = AppletRequest(operation, sessionID: session)
        request.owner = bot
        change(&request)
        return await dispatcher.perform(request, caller: hub)
    }

    func testANoodletRunsScriptsKeepsItsDataAndIsPictured() async throws {
        let dispatcher = try dispatcher()
        let url = try noodlet("<html><body style='margin:0;background:#ff0000'><script>window.ready = 6 * 7</script></body></html>")
        let opened = await ask(dispatcher, .open) { $0.path = url.path; $0.mode = "headless"; $0.width = 320; $0.height = 200 }
        XCTAssertNil(opened.error)
        XCTAssertEqual(opened.state, "running")
        let session = try XCTUnwrap(opened.sessionID)

        let answer = await ask(dispatcher, .eval, session: session) { $0.text = "return window.ready" }
        XCTAssertNil(answer.error)
        XCTAssertEqual(answer.value, "42")

        // The page's bridge keeps what it stores, in the session's own data.
        let stored = await ask(dispatcher, .eval, session: session) {
            $0.text = "await noodle.storage.set('score', {best: 9}); return await noodle.storage.get('score')"
        }
        XCTAssertNil(stored.error)
        XCTAssertEqual(stored.value, #"{"best":9}"#)

        let shot = await ask(dispatcher, .screenshot, session: session)
        XCTAssertNil(shot.error)
        XCTAssertEqual(shot.mediaType, "image/png")
        let read = await ask(dispatcher, .artifact) { $0.artifactID = shot.artifactID }
        let png = try XCTUnwrap(read.data)
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let closed = await ask(dispatcher, .close, session: session)
        XCTAssertNil(closed.error)
    }

    /// A page made straight from the engine, as the dispatcher makes one.
    private func page(_ html: String, files: [String: Data] = [:]) async throws -> any NoodletEnginePage {
        _ = try dispatcher()
        let url = try noodlet(html)
        for (name, data) in files { try data.write(to: url.appendingPathComponent(name)) }
        let package = try NoodletPackage(url: url)
        let bridge = NoodletBridge(store: AppletDataStore(dataRoot: root.appendingPathComponent("Data"), account: "test",
                                                          secrets: AppletSecrets(storage: FileSecretStorage(file: root.appendingPathComponent("s.json")))),
                                   tokened: true, log: { _, _ in })
        let page = try WPEEngine.forTests.page(NoodletPageSetup(
            package: package, bridge: bridge, size: CGSize(width: 320, height: 200), websiteData: root.appendingPathComponent("Website"),
            foreground: false, testClock: false, scripts: [], log: AppletLog(url: root.appendingPathComponent("log.txt"))))
        try await page.load()
        return page
    }

    /// Waits for `script` to answer something other than null, as the page handles an event in its own time.
    private func settled(_ page: any NoodletEnginePage, _ script: String) async throws -> String {
        for _ in 0..<50 {
            let value = try await page.evaluate(script)
            if value != "null" { return value }
            try await Task.sleep(for: .milliseconds(50))
        }
        return "null"
    }

    func testSecureNoodletHasNoWebRTCTransportOutsideTheProxy() async throws {
        let page = try await page("<p>Ready</p>")
        defer { page.stop() }
        let secure = try await page.evaluate("return window.isSecureContext")
        XCTAssertEqual(secure, "true")
        let unavailable = try await page.evaluate("return typeof RTCPeerConnection === 'undefined' && typeof webkitRTCPeerConnection === 'undefined'")
        XCTAssertEqual(unavailable, "true")
    }

    /// The page's own pixels, red as it is drawn, in the order the shared PNG writer reads.
    func testAPictureIsThePagesPixelsInBlueGreenRedOrder() async throws {
        let page = try await page("<html><body style='margin:0;background:#ff0000'></body></html>")
        defer { page.stop() }
        let picture = try await page.picture(width: nil)
        XCTAssertEqual(picture.width, 320)
        let middle = picture.stride * 100 + 160 * 4
        XCTAssertEqual([UInt8](picture.pixels[middle..<middle + 4]), [0, 0, 255, 255])
        let half = try await page.picture(width: 160)
        XCTAssertEqual([half.width, half.height], [160, 100])
    }

    func testLivePasteTargetsTheFocusedNoodletEditorOnly() async throws {
        let page = try await page("<textarea>abc</textarea>")
        defer { page.stop() }
        _ = try await page.evaluate("const t=document.querySelector('textarea');t.focus();t.setSelectionRange(1,2);return true")
        let text = String(repeating: "é🙂\n", count: 1500)
        try await page.deliver(.paste(text))
        let value = try await page.evaluate("return document.querySelector('textarea').value")
        XCTAssertEqual(try JSONDecoder().decode(String.self, from: Data(value.utf8)), "a" + text + "c")
        _ = try await page.evaluate("document.activeElement.blur();return true")
        do { try await page.deliver(.paste(text)); XCTFail("No editor was focused") } catch {}
    }

    func testPasteIntoEditorsWithTrustedTypes() async throws {
        let page = try await page("""
            <!doctype html><meta http-equiv="Content-Security-Policy" content="require-trusted-types-for 'script'">
            <textarea></textarea><div contenteditable></div>
            """)
        defer { page.stop() }
        // At 2,000 lines insertText used to send 4,000 events and add another LF to the div.
        let multiline = String(repeating: String(repeating: "0123456789", count: 7) + "abcd\n", count: 2_000)
        for selector in ["textarea", "div"] {
            for text in ["A short paste 🌊", multiline] {
                _ = try await page.evaluate("""
                    const editor = document.querySelector('\(selector)');
                    editor.textContent = '';
                    if (editor instanceof HTMLTextAreaElement) editor.value = '';
                    editor.focus();
                    window.edits = [];
                    editor.oninput = event => window.edits.push(event.inputType);
                    return true;
                    """)
                try await page.deliver(.paste(text))
                let value = try await page.evaluate("return document.activeElement.value ?? document.activeElement.innerText")
                let pasted = try JSONDecoder().decode(String.self, from: Data(value.utf8))
                XCTAssertTrue(pasted.utf8.elementsEqual(text.utf8), "\(selector): expected \(text.utf8.count) bytes, got \(pasted.utf8.count)")
                let edits = try await page.evaluate("return window.edits")
                let types = try JSONDecoder().decode([String].self, from: Data(edits.utf8))
                if text == multiline { XCTAssertEqual(types.count, 1, selector) }
                else { XCTAssertEqual(types, ["insertText"], selector) }
            }
        }
    }

    /// What a person watching does reaches the page as real events: a press where they pressed, and a scroll that
    /// moves the content as far as they moved it.
    func testPointersAndScrollingArriveAsRealEvents() async throws {
        let page = try await page("""
            <html><body style='margin:0;height:3000px'><script>
            addEventListener('pointerdown', e => window.pressed = [e.clientX, e.clientY, e.button, e.isTrusted]);
            addEventListener('contextmenu', e => { e.preventDefault(); window.secondary = [e.clientX, e.clientY]; });
            </script></body></html>
            """)
        defer { page.stop() }
        try await page.deliver(.pointer(.down, x: 40, y: 30))
        try await page.deliver(.pointer(.up, x: 40, y: 30))
        let pressed = try await settled(page, "return window.pressed ?? null")
        XCTAssertEqual(pressed, "[40,30,0,true]")
        try await page.deliver(.secondary(.down, x: 12, y: 8))
        try await page.deliver(.secondary(.up, x: 12, y: 8))
        let secondary = try await settled(page, "return window.secondary ?? null")
        XCTAssertEqual(secondary, "[12,8]")
        try await page.deliver(.scroll(x: 100, y: 100, dx: 0, dy: 120))
        let scrolled = try await settled(page, "return scrollY > 0 ? scrollY : null")
        XCTAssertEqual(scrolled, "120")
    }

    func testViewerScrollMovesThePaneUnderThePointer() async throws {
        let page = try await page("""
            <!doctype html><body style="margin:0;height:2000px">
            <div id="pane" style="overflow:auto;width:150px;height:150px"><div style="height:1000px"></div></div>
            </body>
            """)
        defer { page.stop() }
        try await page.deliver(.scroll(x: 50, y: 50, dx: 0, dy: 120))
        let down = try await settled(page, "return pane.scrollTop === 120 ? scrollY : null")
        XCTAssertEqual(down, "0")
        try await page.deliver(.scroll(x: 50, y: 50, dx: 0, dy: -40))
        let up = try await settled(page, "return pane.scrollTop === 80 ? scrollY : null")
        XCTAssertEqual(up, "0")
    }

    /// Media plays from the package itself, which WebKit reads in byte ranges; never from a local web address.
    func testMediaPlaysFromThePackage() async throws {
        let page = try await page("""
            <html><body><audio src='tone.wav' preload='auto' onloadedmetadata='window.duration = this.duration'></audio></body></html>
            """, files: ["tone.wav": Self.silence(seconds: 1)])
        defer { page.stop() }
        let duration = try await settled(page, "return window.duration ?? null")
        XCTAssertEqual(duration, "1")
    }

    /// A WAV of 16-bit mono silence at 8 kHz.
    private static func silence(seconds: Int) -> Data {
        let samples = 8_000 * seconds
        func number<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var wav = Data("RIFF".utf8) + number(UInt32(36 + samples * 2)) + Data("WAVEfmt ".utf8)
        wav += number(UInt32(16)) + number(UInt16(1)) + number(UInt16(1)) + number(UInt32(8_000)) + number(UInt32(16_000))
        wav += number(UInt16(2)) + number(UInt16(16)) + Data("data".utf8) + number(UInt32(samples * 2))
        return wav + Data(count: samples * 2)
    }

    /// The bridge answers only the noodlet's main page, never a frame inside it.
    func testAFrameCannotUseTheBridge() async throws {
        let dispatcher = try dispatcher()
        let url = try noodlet("<html><body><iframe src='frame.html'></iframe></body></html>")
        try Data("<script>window.webkit.messageHandlers.noodle.postMessage({operation:'list', path:''}).then(() => parent.answer = 'answered', e => parent.answer = String(e))</script>".utf8)
            .write(to: url.appendingPathComponent("frame.html"))
        let opened = await ask(dispatcher, .open) { $0.path = url.path; $0.mode = "headless" }
        XCTAssertNil(opened.error)
        var answer = AppletResponse()
        for _ in 0..<50 {
            answer = await ask(dispatcher, .eval, session: opened.sessionID) { $0.text = "return window.answer ?? null" }
            if answer.value != "null" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(answer.value?.contains("main page") == true, answer.value ?? answer.error ?? "")
        _ = await ask(dispatcher, .close, session: opened.sessionID)
    }
}

