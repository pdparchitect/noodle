// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import BrowserService
import Glibc
import TrustedFiles
import XCTest

@testable import NBrowserKit

/// nbrowserd's browsers in WPE WebKit, asked what noodled asks on a bot's behalf, through the dispatcher every host
/// answers with.
@MainActor final class NBrowserTests: XCTestCase {
    private var root: URL!
    private var transfers: URL { root.appendingPathComponent("transfers") }

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp").appendingPathComponent("b-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: transfers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func host(localNetwork: Bool = false) throws -> NBrowserHost {
        try NBrowserHost(data: root.appendingPathComponent("data"), transfers: transfers, localNetwork: localNetwork)
    }

    /// A browser with a tab showing `html`, which the bot is asked about.
    private func page(_ host: NBrowserHost, _ html: String) async throws -> (browser: UUID, tab: UUID) {
        var create = BrowserRequest(.create)
        create.profile = BrowserDraft(name: "Research")
        let made = try await host.dispatcher.perform(create, caller: NBrowserHost.hub)
        let browser = try XCTUnwrap(made.browser?.id)
        let opened = try await host.dispatcher.perform(BrowserRequest(.open, browserID: browser), caller: NBrowserHost.hub)
        let tab = try XCTUnwrap(opened.tabID)
        try await until("the empty page loads") { try host.dispatcher.library.profile(browser).tabs.first?.loading == false }
        _ = try await ask(host, .eval, browser, tab) { $0.text = "document.open(); document.write(\(String(reflecting: html))); document.close(); return true" }
        return (browser, tab)
    }

    private func ask(_ host: NBrowserHost, _ operation: BrowserOperation, _ browser: UUID, _ tab: UUID? = nil,
                     _ change: (inout BrowserRequest) -> Void = { _ in }) async throws -> BrowserResponse {
        var request = BrowserRequest(operation, browserID: browser, tabID: tab)
        change(&request)
        let response = await host.respond(request, caller: NBrowserHost.hub)
        if let error = response.error { throw BrowserError(error) }
        return response
    }

    private func until(_ what: String, _ done: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Waited ten seconds for \(what).")
    }

    func testABotScriptsClicksTypesAndPicturesAPage() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await page(host, """
            <button id=b style="position:absolute;left:20px;top:20px;width:120px;height:40px" onclick="document.title='clicked'">Go</button>
            <input id=i style="position:absolute;left:20px;top:100px" onkeydown="if(event.key==='Enter')document.title='entered '+this.value">
            """)
        let answer = try await ask(host, .eval, browser, tab) { $0.text = "return [1 + 1, document.querySelectorAll('button').length]" }
        XCTAssertEqual(answer.text, "[2,1]")

        let clicked = try await ask(host, .click, browser, tab) { $0.target = "#b" }
        XCTAssertEqual(clicked.pointer?.visible, true)
        try await until("the click") { try await self.ask(host, .eval, browser, tab) { $0.text = "return document.title" }.text == "\"clicked\"" }

        _ = try await ask(host, .fill, browser, tab) { $0.target = "#i"; $0.text = "Ada" }
        _ = try await ask(host, .click, browser, tab) { $0.target = "#i" }
        _ = try await ask(host, .key, browser, tab) { $0.text = "Enter" }
        try await until("the key") { try await self.ask(host, .eval, browser, tab) { $0.text = "return document.title" }.text == "\"entered Ada\"" }

        let refused = await host.respond({ var r = BrowserRequest(.eval, browserID: browser, tabID: tab); r.text = "throw Error('Nope')"; return r }(),
                                         caller: NBrowserHost.hub)
        XCTAssertEqual(refused.error, "Nope", "A script's own error comes back in its own words")

        let transfer = UUID()
        let file = try BrowserTransferFiles.staging(root: transfers, id: transfer, create: true)
        let shot = try await ask(host, .screenshot, browser, tab) { $0.transferID = transfer }
        let png = try Data(contentsOf: file)
        XCTAssertEqual(shot.byteCount, Int64(png.count))
        XCTAssertEqual(Array(png.prefix(4)), [137, 80, 78, 71])
        // 1280 by 800, as the Mac draws pages for bots.
        XCTAssertEqual(Array(png[16..<24]), [0, 0, 5, 0, 0, 0, 3, 32])
    }

    func testADialogWaitsForTheBotsAnswer() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await page(host, "<p>Hello</p>")
        _ = try await ask(host, .eval, browser, tab) { $0.text = "setTimeout(() => { window.sure = confirm('Delete it?') }, 100); return true" }
        let engineTab = try XCTUnwrap(host.dispatcher.tabs[tab] as? WPETab)
        try await until("the dialog") { engineTab.dialog != nil }
        XCTAssertEqual(engineTab.dialog?.kind, "confirm")
        XCTAssertEqual(engineTab.dialog?.message, "Delete it?")
        let refused = await host.respond({ var r = BrowserRequest(.eval, browserID: browser, tabID: tab); r.text = "return 1"; return r }(),
                                         caller: NBrowserHost.hub)
        XCTAssertEqual(refused.error, "A page dialog is pending. Use dialog before continuing.")
        _ = try await ask(host, .dialog, browser, tab) { $0.accept = true }
        try await until("the answer") { try await self.ask(host, .eval, browser, tab) { $0.text = "return window.sure" }.text == "true" }
    }

    func testADownloadLandsInTheBrowsersDownloads() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await page(host, """
            <a id=d download="notes.txt" href="data:text/plain,hello%20there" style="position:absolute;left:20px;top:20px">Notes</a>
            """)
        _ = try await ask(host, .click, browser, tab) { $0.target = "#d" }
        try await until("the download") { try host.dispatcher.library.profile(browser).downloads.first?.state == "complete" }
        let record = try XCTUnwrap(try host.dispatcher.library.profile(browser).downloads.first)
        XCTAssertEqual(record.filename, "notes.txt")
        let file = try host.dispatcher.downloadURL(browserID: browser, record: record)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "hello there")
    }

    func testADownloadStopsOnceItIsTooLarge() async throws {
        let data = root.appendingPathComponent("data")
        let host = try NBrowserHost(data: data, transfers: transfers, engine: WPEBrowserEngine(data: data.appendingPathComponent("Engine"), largestDownload: 10))
        defer { host.shutdown() }
        let (browser, tab) = try await page(host, """
            <a id=d download="big.txt" href="data:text/plain,\(String(repeating: "x", count: 4096))" style="position:absolute;left:20px;top:20px">Big</a>
            """)
        _ = try await ask(host, .click, browser, tab) { $0.target = "#d" }
        try await until("the download to stop") { try host.dispatcher.library.profile(browser).downloads.first.map { $0.state != "downloading" } == true }
        let record = try XCTUnwrap(try host.dispatcher.library.profile(browser).downloads.first)
        XCTAssertNotEqual(record.state, "complete")
        XCTAssertTrue(record.error?.contains("larger than") == true, record.error ?? "")
    }

    func testPagesStayOffThisMachinesNetworkUnlessItAllows() async throws {
        // Nothing listens on this port here.
        for (address, allowed) in [("http://127.0.0.1:61234/", false), ("http://localhost.:61234/", false), ("http://127.0.0.1:61234/", true)] {
            let host = try host(localNetwork: allowed)
            defer { host.shutdown() }
            let (browser, tab) = try await page(host, "<p>Hello</p>")
            _ = try await ask(host, .navigate, browser, tab) { $0.url = address }
            try await until("the load to fail") { try host.dispatcher.library.profile(browser).tabs.first?.error != nil }
            let error = try XCTUnwrap(try host.dispatcher.library.profile(browser).tabs.first?.error)
            XCTAssertEqual(error == WPETab.localAddress, !allowed, "\(address): \(error)")
        }
    }

    func testAScriptInANewTabCannotGoToALocalAddressFirst() async throws {
        let host = try host()
        defer { host.shutdown() }
        var create = BrowserRequest(.create)
        create.profile = BrowserDraft(name: "Research")
        let made = try await host.dispatcher.perform(create, caller: NBrowserHost.hub)
        let browser = try XCTUnwrap(made.browser?.id)
        let opened = try await host.dispatcher.perform(BrowserRequest(.open, browserID: browser), caller: NBrowserHost.hub)
        let tab = try XCTUnwrap(opened.tabID)
        _ = try await ask(host, .eval, browser, tab) { $0.text = "location.href = 'http://127.0.0.1:61234/'; return true" }
        try await until("the refusal") { try host.dispatcher.library.profile(browser).tabs.first?.error == WPETab.localAddress }
        XCTAssertFalse(try XCTUnwrap(host.dispatcher.library.profile(browser).tabs.first?.url).contains("127.0.0.1"))
    }

    private func dataPage(_ host: NBrowserHost, _ html: String) async throws -> (UUID, UUID) {
        let (browser, tab) = try await page(host, "")
        let view = try host.dispatcher.tab(browserID: browser, tabID: tab)
        let url = try XCTUnwrap(URL(string: "data:text/html;base64," + Data(html.utf8).base64EncodedString()))
        view.navigate(url)
        try await until("the data page") { view.info.url == url.absoluteString && !view.info.loading }
        return (browser, tab)
    }

    func testEmbeddedDocumentsHaveTheirOwnScriptWorldsAndTargets() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await dataPage(host, """
            <iframe srcdoc="<input id=i><button onclick='document.title=document.querySelector(&quot;input&quot;).value'>Go</button>"></iframe>
            <iframe src="data:text/html,%3Cp%3E%45lsewhere%3C/p%3E"></iframe>
            """)
        let view = try host.dispatcher.tab(browserID: browser, tabID: tab)
        try await until("two child documents") { view.pageFrames.count == 3 }
        let frame = try XCTUnwrap(view.pageFrames.first { $0.value.url == "about:srcdoc" }?.key)
        let other = try XCTUnwrap(view.pageFrames.first { !$0.value.isMain && $0.key != frame }?.key)
        let inspected = try await ask(host, .inspect, browser, tab) { $0.frame = other }
        XCTAssertTrue(inspected.text?.contains("Elsewhere") == true)
        _ = try await ask(host, .eval, browser, tab) { $0.frame = frame; $0.text = "window.pageOnly = true; return true" }
        let isolated = try await view.evaluate("return typeof window.pageOnly", frame: frame, world: .control)
        XCTAssertEqual(isolated as? String, "undefined")
        do {
            _ = try await view.evaluate("throw Error('Inside the frame')", frame: other)
            XCTFail("The embedded script should have failed.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Inside the frame")
        }
        _ = try await ask(host, .fill, browser, tab) { $0.frame = frame; $0.target = "#i"; $0.text = "Ada" }
        _ = try await ask(host, .click, browser, tab) { $0.frame = frame; $0.target = "button" }
        try await until("the button in the frame") {
            try await view.evaluate("return document.title", frame: frame) as? String == "Ada"
        }
        _ = try await view.evaluate("document.querySelector('iframe').srcdoc = '<p>Replacement</p>'; return true")
        try await until("a new frame identity") { view.pageFrames.count == 3 && view.pageFrames[frame] == nil }
        let replacement = try XCTUnwrap(view.pageFrames.first { $0.value.url == "about:srcdoc" }?.key)
        let text = try await view.evaluate("return await Promise.resolve(document.body.innerText)", frame: replacement)
        XCTAssertEqual(text as? String, "Replacement")
        _ = try await view.evaluate("document.querySelector('iframe').remove(); return true")
        try await until("the removed frame to disappear") { view.pageFrames[replacement] == nil }
        XCTAssertNotNil(view.pageFrames[other])
    }

    func testRelatedWindowsCanPostBackAndCloseWithoutStoppingTheirOpener() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await dataPage(host, """
            <a target="_blank" rel="opener" href="about:blank">Open</a>
            <script>onmessage = event => document.title = event.data</script>
            """)
        let view = try host.dispatcher.tab(browserID: browser, tabID: tab)
        for (index, source) in ["window.open('about:blank')", "document.querySelector('a').click()"].enumerated() {
            _ = try await view.evaluate("\(source); return true")
            try await until("a related tab") { try host.dispatcher.library.profile(browser).tabs.count == 2 }
            let child = try XCTUnwrap(host.dispatcher.library.profile(browser).tabs.last?.id)
            let popup = try host.dispatcher.tab(browserID: browser, tabID: child)
            _ = try await popup.evaluate("window.opener.postMessage('reply \(index)', '*'); return true")
            try await until("a message to the opener") { view.info.title == "reply \(index)" }
            try host.dispatcher.closeTab(browserID: browser, tabID: child)
            let title = try await view.evaluate("return document.title")
            XCTAssertEqual(title as? String, "reply \(index)")
        }
    }

    func testRelatedWindowsRespectNoOpenerAndLocalNetworkRestrictions() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await dataPage(host, """
            <a target="_blank" rel="noopener" href="about:blank">Open</a>
            """)
        let view = try host.dispatcher.tab(browserID: browser, tabID: tab)
        _ = try await view.evaluate("document.querySelector('a').click(); return true")
        try await until("a separate tab") { try host.dispatcher.library.profile(browser).tabs.count == 2 }
        let child = try XCTUnwrap(host.dispatcher.library.profile(browser).tabs.last?.id)
        let popup = try host.dispatcher.tab(browserID: browser, tabID: child)
        let separate = try await popup.evaluate("return window.opener === null")
        XCTAssertEqual(separate as? Bool, true)
        _ = try await popup.evaluate("location.href = 'http://127.0.0.1:61234/'; return true")
        try await until("the popup's local address refusal") { popup.info.error == WPETab.localAddress }
    }

    func testLiveToolbarDrawsAndTargetsEveryControlInACrowdedStrip() throws {
        let tabs = (0..<30).map { BrowserTabInfo(title: "Page \($0)") }
        let bar = BrowserToolbar(width: 1280, tabs: tabs, selected: tabs[10].id, address: "https://example.com",
                                 editing: false, note: "A message from the browser")
        let pixels = try bar.render()
        XCTAssertEqual(pixels.count, 1280 * bar.rows * 4)
        XCTAssertGreaterThan(Set(pixels).count, 10)
        XCTAssertGreaterThan(CGFloat(bar.rows), BrowserToolbar.height)
        let hits = Set([22, 62].flatMap { y in
            stride(from: 0, to: 1280, by: 4).compactMap { bar.target(at: CGPoint(x: $0, y: y)) }
        })
        for target in [BrowserTabStripTarget.tab(tabs[10].id), .close(tabs[10].id), .newTab, .address, .back, .forward, .reload] {
            XCTAssertTrue(hits.contains(target))
        }
        XCTAssertTrue(hits.contains(.tab(tabs[8].id)), "The previous group should be reachable")
        XCTAssertTrue(hits.contains(.tab(tabs[18].id)), "The next group should be reachable")
        XCTAssertNil(bar.target(at: CGPoint(x: 400, y: bar.rows)))
    }

    func testLiveAddressLimitsLayoutWithoutChangingTheAddressOrDraft() {
        func toolbar(_ address: String, editing: Bool) -> BrowserToolbar {
            BrowserToolbar(width: 1280, tabs: [], selected: nil, address: address, editing: editing, note: nil)
        }
        let limit = String(repeating: "λ", count: 2_000)
        XCTAssertEqual(toolbar(limit, editing: false).addressLabel, limit)
        let long = "https://example.org/" + String(repeating: "x", count: 1_000_000) + "/τέλος"
        for editing in [false, true] {
            let bar = toolbar(long, editing: editing)
            XCTAssertEqual(bar.address, long)
            XCTAssertEqual(bar.addressLabel.unicodeScalars.count, 2_000)
            XCTAssertTrue(bar.addressLabel.hasPrefix("https://example.org/"))
            XCTAssertTrue(bar.addressLabel.hasSuffix("/τέλος"))
        }
    }

    func testLivePasteUsesSelectedPageAndAddressDraft() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, _) = try await page(host, "<textarea>abc</textarea>")
        let view = BrowserLiveView(browserID: browser, dispatcher: host.dispatcher)
        let tab = try view.controls.selectedTab(view.controls.profile())
        _ = try await tab.evaluate("const t=document.querySelector('textarea');t.focus();t.setSelectionRange(1,2);return true")
        let text = String(repeating: "é🙂\n", count: 1500)
        try await view.deliver(.paste(text))
        _ = try await view.picture()
        try view.apply(.pointer(.down, x: 400, y: 62, clickCount: 1))
        try view.apply(.pointer(.up, x: 400, y: 62, clickCount: 1))
        try await view.deliver(.paste("example.com"))
        XCTAssertEqual(view.controls.draft?.text, "example.com")
        let value = try await tab.evaluate("return document.querySelector('textarea').value")
        XCTAssertEqual(value as? String, "a" + text + "c")
    }

    func testLiveToolbarRoutesInputAndLeavesThePageAtItsOwnCoordinates() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await page(host, """
            <title>First page</title>
            <button style="position:fixed;inset:0" onclick="document.title='Page '+event.clientY">Press</button>
            """)
        let view = BrowserLiveView(browserID: browser, dispatcher: host.dispatcher)
        func click(_ x: Double, _ y: Double) throws {
            try view.apply(.pointer(.down, x: x, y: y, clickCount: 1))
            try view.apply(.pointer(.up, x: x, y: y, clickCount: 1))
        }
        let first = try await view.picture()
        XCTAssertEqual(first?.width, 1280)
        XCTAssertEqual(first?.height, 800 + Int(BrowserToolbar.height))
        try click(300, BrowserToolbar.height + 60)
        try await until("the page click below the toolbar") {
            try view.controls.profile().tabs.first?.title == "Page 60"
        }
        try click(400, 62)
        try view.apply(.text("http://127.0.0.1/"))
        try view.apply(.key(.enter))
        XCTAssertNil(view.controls.draft)
        XCTAssertEqual(try view.controls.profile().tabs.first?.error, WPETab.localAddress)
        let refusal = try await view.picture()
        XCTAssertEqual(refusal?.height, 800 + Int(BrowserToolbar.height) + 30)
        try click(300, BrowserToolbar.height + 30 + 80)
        try await until("the page click below the taller toolbar") {
            try view.controls.profile().tabs.first?.title == "Page 80"
        }
        try click(1260, 22)
        let second = try XCTUnwrap(view.controls.profile().selectedTabID)
        XCTAssertNotEqual(second, tab)
        XCTAssertEqual(view.controls.draft?.text, "")
        try view.apply(.text("example.com"))
        XCTAssertEqual(try view.controls.address(in: view.controls.profile()), "example.com")
        let edited = try await view.picture()
        XCTAssertEqual(edited?.changed, true)
        try view.apply(.key(.escape))
        XCTAssertNil(view.controls.draft)
        try click(100, 22)
        XCTAssertEqual(try view.controls.profile().selectedTabID, tab)
        _ = try await view.picture()
        try click(450, 22)
        XCTAssertEqual(try view.controls.profile().tabs.map(\.id), [tab])
        _ = try await view.picture()
        try click(224, 22)
        XCTAssertTrue(try view.controls.profile().tabs.isEmpty)
        let empty = try await view.picture()
        XCTAssertEqual(empty?.changed, true, "The last page should disappear when its tab closes")
        try click(1260, 22)
        XCTAssertEqual(try view.controls.profile().tabs.count, 1)
    }

    func testLiveToolbarNavigatesHistoryAndReloads() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, id) = try await page(host, "")
        let tab = try host.dispatcher.tab(browserID: browser, tabID: id)
        let view = BrowserLiveView(browserID: browser, dispatcher: host.dispatcher)
        for name in ["One", "Two"] {
            let html = Data("<title>\(name)</title>".utf8).base64EncodedString()
            tab.navigate(try XCTUnwrap(URL(string: "data:text/html;base64," + html)))
            try await until("the page named \(name)") { tab.info.title == name && !tab.info.loading }
        }
        _ = try await view.picture()
        func click(_ x: Double) throws {
            try view.apply(.pointer(.down, x: x, y: 62, clickCount: 1))
            try view.apply(.pointer(.up, x: x, y: 62, clickCount: 1))
        }
        try click(24)
        try await until("back to One") { tab.info.title == "One" && !tab.info.loading }
        try click(58)
        try await until("forward to Two") { tab.info.title == "Two" && !tab.info.loading }
        _ = try await tab.evaluate("document.title = 'Changed'; return true")
        try await until("the changed title") { tab.info.title == "Changed" }
        try click(92)
        try await until("the original title after a reload") { tab.info.title == "Two" && !tab.info.loading }
    }

    func testAPageThatOpensAWindowGetsATab() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, tab) = try await page(host, "<p>Hello</p>")
        _ = try await ask(host, .eval, browser, tab) { $0.text = "window.open('https://example.invalid/next'); return true" }
        try await until("the tab") { try host.dispatcher.library.profile(browser).tabs.count == 2 }
        let opened = try XCTUnwrap(try host.dispatcher.library.profile(browser).tabs.last)
        XCTAssertNotEqual(opened.id, tab)
    }

    func testUnconfirmedProcessStartupKeepsWebsiteDataUntilRetry() async throws {
        let data = root.appendingPathComponent("data")
        let engine = WPEBrowserEngine(data: data.appendingPathComponent("Engine"))
        let host = try NBrowserHost(data: data, transfers: transfers, engine: engine)
        defer { host.shutdown() }
        let (browser, _) = try await page(host, "<p>Starting</p>")
        let kept = data.appendingPathComponent("Engine/\(browser.uuidString.lowercased())")
        let wait = engine.waitForLaunches
        engine.waitForLaunches = { _, _ in false }
        do {
            _ = try await ask(host, .delete, browser)
            XCTFail("Deleted a browser whose process might still need its files.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("confirmed startup"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertNoThrow(try host.dispatcher.library.profile(browser))
        engine.waitForLaunches = wait
        _ = try await ask(host, .delete, browser)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
    }

    func testDeleteWhileARelatedPageStartsKeepsOtherBrowsersWorking() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (other, tab) = try await page(host, "<p>Still open</p>")
        let survivor = try host.dispatcher.tab(browserID: other, tabID: tab)
        for _ in 0..<3 {
            let (browser, opener) = try await dataPage(host, """
                <a target="_blank" rel="noopener" href="about:blank">Open</a>
                """)
            let view = try host.dispatcher.tab(browserID: browser, tabID: opener)
            _ = try await view.evaluate("document.querySelector('a').click(); return true")
            let deadline = ContinuousClock.now + .seconds(5)
            while try host.dispatcher.library.profile(browser).tabs.count < 2 && ContinuousClock.now < deadline {
                await Task.yield()
            }
            XCTAssertEqual(try host.dispatcher.library.profile(browser).tabs.count, 2)
            _ = try await ask(host, .delete, browser)
            let kept = root.appendingPathComponent("data/Engine/\(browser.uuidString.lowercased())")
            XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
            let text = try await survivor.evaluate("return document.body.textContent")
            XCTAssertEqual(text as? String, "Still open")
        }
    }

    func testDeletingABrowserDeletesWhatItsPagesKept() async throws {
        let host = try host()
        defer { host.shutdown() }
        let (browser, _) = try await page(host, "<p>Hello</p>")
        let kept = root.appendingPathComponent("data/Engine/\(browser.uuidString.lowercased())")
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        _ = try await ask(host, .delete, browser)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertThrowsError(try host.dispatcher.library.profile(browser))
    }

    func testTheFileSaysWhereAndWhatIsAllowed() throws {
        let places = ServicePlaces(service: "nbrowserd", account: "nbrowserd", user: 990, home: "/var/lib/nbrowserd", environment: [:])
        let defaults = try NBrowserConfiguration(yaml: "", defaults: places)
        XCTAssertEqual(defaults.socket.path, "/run/nbrowserd/nbrowserd.sock")
        XCTAssertEqual(defaults.data.path, "/var/lib/nbrowserd")
        XCTAssertEqual(defaults.clients, ["noodled"])
        XCTAssertFalse(defaults.localNetwork, "Pages are kept to the internet unless the file says otherwise")
        XCTAssertTrue(defaults.openH264)
        let set = try NBrowserConfiguration(yaml: "data: /srv/browsers\nsocket: /run/b.sock\nclients: [hub]\nlocal-network: true\nopenh264: false\n",
                                            defaults: places)
        XCTAssertEqual(set.data.path, "/srv/browsers")
        XCTAssertEqual(set.socket.path, "/run/b.sock")
        XCTAssertEqual(set.clients, ["hub"])
        XCTAssertTrue(set.localNetwork)
        XCTAssertFalse(set.openH264)
        XCTAssertThrowsError(try NBrowserConfiguration(yaml: "local-network: sometimes", defaults: places)) {
            XCTAssertEqual($0.localizedDescription, "nbrowserd.yaml: local-network: expected true or false.")
        }
        XCTAssertThrowsError(try NBrowserConfiguration(yaml: "colour: blue", defaults: places)) {
            XCTAssertEqual($0.localizedDescription, "nbrowserd.yaml: nbrowserd has no setting colour.")
        }
    }
}
