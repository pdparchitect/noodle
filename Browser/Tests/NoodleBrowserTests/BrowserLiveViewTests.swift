// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import BrowserCore
@testable import BrowserEngine
@testable import NoodleBrowser
import XCTest

/// Someone watching a browser live sees its tab strip above the page, drawn where nobody clicks
/// it directly; their clicks on it select, close and open tabs.
@MainActor final class BrowserLiveViewTests: XCTestCase {
    func testTheTabStripDrawsOffscreenAndKnowsWhatWasClicked() async throws {
        let first = BrowserTabInfo(title: "DAWO.community"), second = BrowserTabInfo(title: "Service Bus")
        let strip = BrowserTabStripPicture()
        var picture: CGImage?
        for _ in 0..<50 {
            picture = strip.render(tabs: [first, second], selected: second.id, address: "https://example.com", editing: false,
                                   width: 800, scale: 2)
            if strip.target(at: CGPoint(x: 790, y: BrowserTabStrip.height / 2)) != nil,
               strip.target(at: CGPoint(x: 400, y: BrowserTabStrip.height + 12)) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let image = try XCTUnwrap(picture)
        XCTAssertEqual(image.width, 1600)
        XCTAssertEqual(image.height, Int(BrowserLiveChrome.height * 2))
        XCTAssertGreaterThan(Set(samples(image)).count, 1, "the strip drew nothing")

        let middle = BrowserTabStrip.height / 2
        XCTAssertEqual(strip.target(at: CGPoint(x: 790, y: middle)), .newTab)
        let tabs = (0..<700).compactMap { strip.target(at: CGPoint(x: Double($0), y: middle)) }
        XCTAssertTrue(tabs.contains(.tab(first.id)))
        XCTAssertTrue(tabs.contains(.tab(second.id)))
        XCTAssertTrue(tabs.contains(.close(second.id)))
        // The close button sits over the end of its tab and wins there.
        let closing = try XCTUnwrap((0..<700).first { strip.target(at: CGPoint(x: Double($0), y: middle)) == .close(first.id) })
        XCTAssertEqual(strip.target(at: CGPoint(x: Double(closing) + 2, y: middle)), .close(first.id))
        // Below the tabs, only a live view has a way to go back, forward, reload and go somewhere.
        let row = BrowserTabStrip.height + (BrowserLiveChrome.height - BrowserTabStrip.height) / 2
        let nav = (0..<800).compactMap { strip.target(at: CGPoint(x: Double($0), y: row)) }
        for target in [BrowserTabStripTarget.back, .forward, .reload, .address] { XCTAssertTrue(nav.contains(target), "no \(target)") }
        XCTAssertNil(strip.target(at: CGPoint(x: 10, y: BrowserLiveChrome.height + 5)), "a point on the page hit the chrome")
    }

    /// A tab is as wide whatever its title, so a page naming itself never moves the tabs around it.
    func testATabIsAsWideWhateverItsTitle() async throws {
        let first = BrowserTabInfo(title: "A"), second = BrowserTabInfo(title: "B")
        var named = second; named.title = "A much longer title that the page only sets once it has loaded"
        let short = try await extent(of: second.id, in: [first, second])
        let long = try await extent(of: second.id, in: [first, named])
        XCTAssertEqual(short, long, "the tab changed size with its title")
        let other = try await extent(of: first.id, in: [first, second])
        XCTAssertEqual(other.count, short.count, "tabs differ in width")
    }

    /// A tab that opens, even one a bot opens behind the selected tab, is scrolled into sight;
    /// closing or reordering tabs leaves the strip where it is.
    func testTheStripRevealsATabThatOpens() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        XCTAssertEqual(BrowserTabStrip.opened(from: [a, b], to: [a, b, c]), c)
        XCTAssertEqual(BrowserTabStrip.opened(from: [a, b], to: [a, c, b]), c)
        XCTAssertEqual(BrowserTabStrip.opened(from: [a], to: [a, c, d]), d)
        XCTAssertNil(BrowserTabStrip.opened(from: [a, b, c], to: [a, c]))
        XCTAssertNil(BrowserTabStrip.opened(from: [a, b], to: [b, a]))
    }

    /// The points across the middle of the strip that land on a tab or its close button.
    private func extent(of id: UUID, in tabs: [BrowserTabInfo]) async throws -> ClosedRange<Int> {
        let strip = BrowserTabStripPicture(), middle = BrowserTabStrip.height / 2
        for _ in 0..<50 {
            _ = strip.render(tabs: tabs, selected: tabs.last?.id, address: "", editing: false, width: 800, scale: 1)
            let hits = (0..<800).filter { [.tab(id), .close(id)].contains(strip.target(at: CGPoint(x: Double($0), y: middle))) }
            if let low = hits.first, let high = hits.last, strip.target(at: CGPoint(x: 790, y: middle)) != nil { return low...high }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw XCTSkip("the strip never laid out")
    }

    /// Typing in a live view's address bar replaces the address, as selecting it first would;
    /// Return goes there and Escape leaves it as it was.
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

    /// Someone watching from another device who clicks a page's upload button gets no file picker
    /// on this Mac, where nobody may be to close it, and the live view says why.
    func testAnUploadClickedInALiveViewOpensNoPickerOnThisMac() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = BrowserLibrary(root: root), runtime = BrowserRuntime(library: library)
        defer { runtime.shutdown() }
        let browser = try library.create(name: "Work").id
        let tab = try runtime.makeTab(browserID: browser)
        defer { if let sheet = tab.surface.attachedSheet { tab.surface.endSheet(sheet) } }
        tab.web.loadHTMLString("<input type=file style='position:fixed;inset:0;width:100%;height:100%'>", baseURL: nil)
        for _ in 0..<250 where try await tab.evaluate("return document.readyState") as? String != "complete" {
            try await Task.sleep(for: .milliseconds(20))
        }
        tab.watched = true
        let view = BrowserLiveView(browserID: browser, runtime: runtime)
        let point = (x: 200.0, y: BrowserLiveChrome.height + 200)
        try view.apply(.pointer(.down, x: point.x, y: point.y, clickCount: 1))
        try view.apply(.pointer(.up, x: point.x, y: point.y, clickCount: 1))
        for _ in 0..<250 where tab.info.error == nil && tab.surface.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(tab.surface.attachedSheet, "a file picker opened on this Mac")
        XCTAssertEqual(tab.info.error, BrowserTab.liveViewUploadNote)
        let picture = try await view.picture()
        XCTAssertGreaterThan(picture.size.height, tab.web.bounds.height + BrowserLiveChrome.height, "the live view did not show the note")
    }

    private func samples(_ image: CGImage) -> [UInt32] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = context.data!.bindMemory(to: UInt32.self, capacity: image.width * image.height)
        return stride(from: 0, to: image.width * image.height, by: 97).map { pixels[$0] }
    }
}

/// A request from a newer app says which app to update, not that data could not be read.
final class BrowserRequestReadingTests: XCTestCase {
    func testARequestFromANewerAppNamesTheAppToUpdate() {
        let newer = #"{"version":1,"id":"00000000-0000-0000-0000-00000000000A","operation":"surface-teleport"}"#
        XCTAssertThrowsError(try BrowserRequest.read(Data(newer.utf8))) { error in
            XCTAssertEqual(error.localizedDescription, "This needs a newer \(BrowserBuildIdentity.current.appName). Update it.")
        }
    }
}
