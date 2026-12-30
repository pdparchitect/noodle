// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletCore
import NoodletFormat
import SwiftUI
import XCTest

@testable import NoodleApplet
@testable import NoodletRuntime

/// A noodlet's own menus: the page hears which item was chosen, and changes how its items look.
final class MenuTests: XCTestCase {
    /// The Dock menu of a noodlet's own app has only the items marked for it, as the page last changed them, and works
    /// while the window is out of sight.
    @MainActor func testTheDockShowsTheItemsMarkedForIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"version":1,"title":"Player","runtime":"html","entry":"index.html","menus":[{"title":"Playback","items":[{"id":"play","title":"Play","key":"cmd+p","dock":true},"-",{"id":"speed","title":"Speed"},{"id":"mute","title":"Mute","checked":false,"dock":true}]},{"title":"Queue","items":[{"id":"next","title":"Next","dock":true}]}]}"#
        let html = "<title>Player</title><script>window.chosen=[];addEventListener('menu',e=>chosen.push(e.detail.id))</script>"
        let package = try NoodletPackage.install([
            "noodlet.json": Data(manifest.utf8), "index.html": Data(html.utf8),
        ], to: root.appendingPathComponent("Player.noodlet"))
        let runner = WebRunner(
            package: package, dataRoot: root, log: AppletLog(url: root.appendingPathComponent("log.txt")),
            size: CGSize(width: 300, height: 200), storeID: UUID(), rememberFrame: false)
        defer {
            runner.stop()
            try? FileManager.default.removeItem(at: root)
        }
        try await runner.load()
        _ = try await runner.evaluate("await noodle.menu.set('play', {title:'Pause'}); await noodle.menu.set('mute', {checked:true}); return await noodle.menu.set('next', {enabled:false})")

        let menu = try XCTUnwrap(runner.page.dockMenu())
        XCTAssertEqual(menu.items.map(\.title), ["Pause", "Mute", "Next"])
        XCTAssertEqual(menu.items.map(\.state), [.off, .on, .off])
        XCTAssertEqual(menu.items.map(\.isEnabled), [true, true, false])
        XCTAssertFalse(runner.window.isVisible)
        menu.performActionForItem(at: 0)
        var chosen: String? = "[]"
        for _ in 0..<100 where chosen == "[]" {
            chosen = try await runner.evaluate("return window.chosen") as? String
            if chosen == "[]" { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertEqual(chosen, #"["play"]"#)
    }

    /// Items in a submenu are changed, chosen and marked for the Dock as any other.
    @MainActor func testItemsInASubmenuWorkAsAnyOther() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"version":1,"title":"Player","runtime":"html","entry":"index.html","menus":[{"title":"Playback","items":[{"id":"play","title":"Play","dock":true},{"title":"Speed","items":[{"id":"slow","title":"0.5×","dock":true},"-",{"id":"normal","title":"1×","checked":true}]},{"id":"next","title":"Next","dock":true}]}]}"#
        let html = "<title>Player</title><script>window.chosen=[];addEventListener('menu',e=>chosen.push(e.detail.id))</script>"
        let package = try NoodletPackage.install([
            "noodlet.json": Data(manifest.utf8), "index.html": Data(html.utf8),
        ], to: root.appendingPathComponent("Player.noodlet"))
        let runner = WebRunner(
            package: package, dataRoot: root, log: AppletLog(url: root.appendingPathComponent("log.txt")),
            size: CGSize(width: 300, height: 200), storeID: UUID(), rememberFrame: false)
        defer {
            runner.stop()
            try? FileManager.default.removeItem(at: root)
        }
        try await runner.load()
        _ = try await runner.evaluate("await noodle.menu.set('slow', {title:'Half',checked:true}); return await noodle.menu.set('normal', {checked:false})")
        let changed = #"[{"title":"Playback","items":[{"id":"play","title":"Play","dock":true},{"title":"Speed","items":[{"id":"slow","title":"Half","checked":true,"dock":true},"-",{"id":"normal","title":"1×","checked":false}]},{"id":"next","title":"Next","dock":true}]}]"#
        XCTAssertEqual(runner.page.menus, try JSONDecoder().decode([NoodletMenu].self, from: Data(changed.utf8)))

        let shown = NSHostingMenu(rootView: NoodletMenuEntries(entries: runner.page.menus[0].items) { runner.page.choose($0) })
        shown.update()
        XCTAssertEqual(shown.items.map(\.title), ["Play", "Speed", "Next"])
        let speed = try XCTUnwrap(shown.items.first { $0.title == "Speed" }?.submenu)
        speed.update()
        XCTAssertEqual(speed.items.map(\.title), ["Half", "", "1×"])
        XCTAssertEqual(speed.items.map(\.state), [.on, .off, .off])

        let dock = try XCTUnwrap(runner.page.dockMenu())
        XCTAssertEqual(dock.items.map(\.title), ["Play", "Half", "Next"], "Flat, in the order of the menus")
        dock.performActionForItem(at: 1)
        var chosen: String? = "[]"
        for _ in 0..<100 where chosen == "[]" {
            chosen = try await runner.evaluate("return window.chosen") as? String
            if chosen == "[]" { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertEqual(chosen, #"["slow"]"#)
    }

    @MainActor func testWithoutMarkedItemsTheDockHasNone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"version":1,"title":"Player","runtime":"html","entry":"index.html","menus":[{"title":"Playback","items":[{"id":"play","title":"Play"}]}]}"#
        let package = try NoodletPackage.install([
            "noodlet.json": Data(manifest.utf8), "index.html": Data("<title>Player</title>".utf8),
        ], to: root.appendingPathComponent("Player.noodlet"))
        let runner = WebRunner(
            package: package, dataRoot: root, log: AppletLog(url: root.appendingPathComponent("log.txt")),
            size: CGSize(width: 300, height: 200), storeID: UUID(), rememberFrame: false)
        defer {
            runner.stop()
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertNil(runner.page.dockMenu())
    }

    @MainActor func testThePageHearsWhatIsChosenAndChangesItsItems() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"version":1,"title":"Player","runtime":"html","entry":"index.html","menus":[{"title":"Playback","items":[{"id":"play","title":"Play","key":"cmd+p"},"-",{"id":"mute","title":"Mute","checked":false}]}]}"#
        let html = "<title>Player</title><script>window.chosen=[];addEventListener('menu',e=>chosen.push(e.detail.id+':'+(navigator.userActivation?.isActive??'unknown')))</script>"
        let package = try NoodletPackage.install([
            "noodlet.json": Data(manifest.utf8), "index.html": Data(html.utf8),
        ], to: root.appendingPathComponent("Player.noodlet"))
        let runner = WebRunner(
            package: package, dataRoot: root, log: AppletLog(url: root.appendingPathComponent("log.txt")),
            size: CGSize(width: 300, height: 200), storeID: UUID(), rememberFrame: false)
        defer {
            runner.stop()
            try? FileManager.default.removeItem(at: root)
        }
        try await runner.load()
        let page = runner.page
        XCTAssertEqual(page.menus, package.manifest.menus)
        var changes = 0
        runner.castChanged = { changes += 1 }

        page.choose("play")
        var chosen: String? = "[]"
        for _ in 0..<100 where chosen == "[]" {
            chosen = try await runner.evaluate("return window.chosen") as? String
            if chosen == "[]" { try await Task.sleep(for: .milliseconds(20)) }
        }
        // As a click would, so a player may start its sound or its picture in picture.
        XCTAssertEqual(chosen, #"["play:true"]"#)

        _ = try await runner.evaluate("await noodle.menu.set('play', {title:'Pause', enabled:false}); return await noodle.menu.set('mute', {checked:true})")
        let changed = #"[{"title":"Playback","items":[{"id":"play","title":"Pause","key":"cmd+p","enabled":false},"-",{"id":"mute","title":"Mute","checked":true}]}]"#
        XCTAssertEqual(page.menus, try JSONDecoder().decode([NoodletMenu].self, from: Data(changed.utf8)))
        XCTAssertEqual(changes, 2, "the menu bar was not told")
        for (call, message) in [("set('gone', {})", "No menu item has the id gone."), ("set('play', {title:''})", "Menu item play needs a title of 1–60 characters on one line.")] {
            let error = try await runner.evaluate("try { await noodle.menu.\(call); return '' } catch (e) { return String(e.message ?? e) }") as? String
            XCTAssertEqual(error, "\"\(message)\"")
        }
    }
}
