// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import CoreSpotlight
import XCTest

@testable import NoodleApplet

/// Finding and opening noodlets from outside Applet: Spotlight, Shortcuts and the Dock.
@MainActor final class SpotlightTests: XCTestCase {
    /// Stands in for the Mac's own index, which no test writes to.
    private final class Index {
        var items: [String: CSSearchableItem] = [:]
        var written: [[String]] = []
        var fails = false
        func write(_ added: [CSSearchableItem], _ removed: [String]) throws {
            if fails { throw CocoaError(.fileWriteUnknown) }
            written.append(added.map { $0.attributeSet.title ?? "" }.sorted())
            for id in removed { items[id] = nil }
            for item in added { items[item.uniqueIdentifier] = item }
        }
        var titles: [String] { items.values.compactMap(\.attributeSet.title).sorted() }
    }

    private var root: URL!
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "AppletSpotlightTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func library(_ titles: [String], hub: [String] = []) throws -> AppletLibrary {
        let library = botLibrary(root: root, defaults: defaults)
        for title in titles + hub {
            library.remember(try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet(
                try htmlNoodlet(title), named: title, owner: "bot", root: root, hub: hub.contains(title)))))
        }
        return library
    }
    private func key(_ title: String, _ library: AppletLibrary) throws -> String {
        try XCTUnwrap(library.entries.first { $0.title == title }).id
    }
    private func spotlight(_ library: AppletLibrary, _ index: Index) -> AppletSpotlight {
        AppletSpotlight(library: library, defaults: defaults) { try index.write($0, $1) }
    }

    /// Its app is found by the same name, so the noodlet would show twice.
    func testANoodletWithItsOwnAppIsLeftToThatApp() async throws {
        let library = try library(["Chess", "Notes"])
        let index = Index(), spotlight = spotlight(library, index)
        await spotlight.sync()
        library.installed = [try key("Chess", library)]
        await spotlight.sync()
        XCTAssertEqual(index.titles, ["Notes"])
        library.installed = []
        await spotlight.sync()
        XCTAssertEqual(index.titles, ["Chess", "Notes"])
    }

    /// As in the menu bar, neither what the person hid nor what a Hub's bots made for others.
    func testSpotlightFindsThisMacsOwnNoodletsThatAreNotHidden() async throws {
        let library = try library(["Chess", "Notes", "Secret"], hub: ["Theirs"])
        library.hide(try key("Secret", library))
        let index = Index(), spotlight = spotlight(library, index)
        await spotlight.sync()
        XCTAssertEqual(index.titles, ["Chess", "Notes"])

        library.hide(try key("Secret", library))
        library.hide(try key("Chess", library))
        await spotlight.sync()
        XCTAssertEqual(index.titles, ["Notes", "Secret"])
        XCTAssertEqual(index.written, [["Chess", "Notes"], ["Secret"]], "Wrote again what had not changed.")
    }

    /// One removed while Applet was closed, or that could not be taken out at the time, still goes.
    func testANoodletThatIsGoneLeavesSpotlight() async throws {
        let library = try library(["Chess", "Notes"])
        let index = Index(), first = spotlight(library, index)
        await first.sync()
        let chess = try XCTUnwrap(library.entries.first { $0.title == "Chess" })
        index.fails = true
        try await library.remove(chess.package, secrets: AppletSecrets(storage: MemorySecrets()))
        await first.sync()
        XCTAssertEqual(index.titles, ["Chess", "Notes"])

        index.fails = false
        await spotlight(library, index).sync()
        XCTAssertEqual(index.titles, ["Notes"])
    }

    /// A result carries what opens the noodlet, the same as its link, and stays until it is taken out.
    func testAResultShowsTheNoodletAndOpensIt() async throws {
        let library = botLibrary(root: root, defaults: defaults)
        var manifest = NoodletManifest(title: "Chess")
        manifest.summary = "Play against the Mac."
        manifest.category = "games"
        var files = try htmlNoodlet("Chess")
        files["noodlet.json"] = try JSONEncoder().encode(manifest)
        let package = try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet(files, named: "Chess", owner: "bot", root: root)))
        library.remember(package)
        let index = Index()
        await spotlight(library, index).sync()
        let item = try XCTUnwrap(index.items.values.first)
        XCTAssertEqual(item.attributeSet.contentDescription, "Play against the Mac.")
        XCTAssertEqual(item.attributeSet.keywords, ["noodlet", "games"])
        XCTAssertEqual(item.expirationDate, .distantFuture)
        let shown = try XCTUnwrap(item.attributeSet.thumbnailData.flatMap(NSBitmapImageRep.init))
        XCTAssertEqual([shown.pixelsWide, shown.pixelsHigh], [256, 256], "not its icon")

        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: item.uniqueIdentifier]
        let id = try XCTUnwrap(AppletSpotlight.noodlet(in: activity))
        XCTAssertEqual(try library.package(for: id).key, package.key)
        XCTAssertNil(AppletSpotlight.noodlet(in: NSUserActivity(activityType: "com.example.other")))
    }

    /// Shortcuts offers what Spotlight does, but a shortcut made for one hidden since still opens it.
    func testShortcutsOffersTheSameNoodlets() throws {
        let library = try library(["Chess", "Notes"], hub: ["Theirs"])
        let chess = try NoodletEntity(try XCTUnwrap(library.entries.first { $0.title == "Chess" }), in: library)
        library.hide(try key("Chess", library))
        XCTAssertEqual(NoodletQuery.noodlets(in: library).map(\.name), ["Notes"])
        XCTAssertEqual(NoodletQuery.noodlets(in: library, matching: " not").map(\.name), ["Notes"])
        XCTAssertEqual(NoodletQuery.noodlets(in: library, matching: "zzz").map(\.name), [])
        XCTAssertEqual(NoodletQuery.noodlets(in: library, identifiers: [chess.id]).map(\.name), ["Chess"])
    }

    /// The Dock's menu lists what the menu bar's does.
    func testTheDocksMenuListsPinnedThenRecentNoodlets() throws {
        let library = try library(["Chess", "Notes", "Paint"])
        XCTAssertEqual(AppletDelegate.dockMenu(for: library, target: nil, action: nil)?.items.map(\.title), ["Paint", "Notes", "Chess"])
        library.pin(try key("Chess", library))
        let menu = AppletDelegate.dockMenu(for: library, target: nil, action: nil)
        XCTAssertEqual(menu?.items.map(\.title), ["Chess", "", "Paint", "Notes"])
        XCTAssertNotNil(menu?.items.first?.image)
        XCTAssertEqual(menu?.items.first?.representedObject as? String, try key("Chess", library))
        for entry in library.entries { library.hide(entry.id) }
        XCTAssertNil(AppletDelegate.dockMenu(for: library, target: nil, action: nil))
    }
}
