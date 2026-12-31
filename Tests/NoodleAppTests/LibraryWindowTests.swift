// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import BrowserBridge
import HubLink
@testable import NoodleRuntime
import NoodleSettingsUI
import NoodleWallpaper
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class LibraryWindowTests: HiddenViewTests {
    private func noodlet(_ title: String) -> AppletItem {
        var item = AppletItem(path: "/\(title).noodlet", title: title, runtime: "html")
        item.noodletID = UUID()
        return item
    }

    /// The window shows every row with its cards though the sidebar shows no Library, and a row's title opens its page.
    func testTheWindowShowsEveryRowAndARowsTitleOpensItsPage() async throws {
        let f = try fixture()
        f.store.applets.noodlets = ["Chess", "Go"].map(noodlet)
        let window = host(LibraryWindow().frame(width: 700, height: 600).environment(f.store))
        try await wait { window.layoutSubtreeIfNeeded(); return self.hasControl("Chess", in: window) }
        XCTAssertTrue(hasControl("Go, noodlet", in: window))
        XCTAssertTrue(hasControl("2 noodlets", in: window))
        press(try await control("2 noodlets", in: window))
        // The page has no titles of rows.
        try await wait { window.layoutSubtreeIfNeeded(); return !self.hasControl("2 noodlets", in: window) && self.hasControl("Chess", in: window) }
        XCTAssertNil(f.store.libraryShown, "The main window stays as it was.")
    }

    func testAnEmptyLibrarySaysSo() async throws {
        let f = try fixture()
        let window = host(LibraryWindow().frame(width: 700, height: 600).environment(f.store))
        try await wait { window.layoutSubtreeIfNeeded(); return self.hasControl("No Noodlets, Computers or Browsers", in: window) }
    }

    /// Arrow keys go along a row and between rows, to the last card of a shorter one, and stop at the edges.
    func testArrowKeysMoveBetweenCards() throws {
        let games = (0..<3).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let computer = LibraryListing(id: UUID(), kind: .computer, title: "Desktop")
        let shelves = LibraryWindow.rows([(.section(.category("games")), games), (.section(.computers), [computer])], columns: nil)
        func at(_ section: LibrarySection, _ item: LibraryListing) -> LibraryWindow.Place { .init(group: .section(section), item: item.pin) }
        let first = at(.category("games"), games[0]), last = at(.category("games"), games[2]), desktop = at(.computers, computer)
        XCTAssertEqual(LibraryWindow.step(from: first, .right, in: shelves), at(.category("games"), games[1]))
        XCTAssertNil(LibraryWindow.step(from: first, .left, in: shelves))
        XCTAssertNil(LibraryWindow.step(from: first, .up, in: shelves))
        XCTAssertNil(LibraryWindow.step(from: last, .right, in: shelves))
        XCTAssertEqual(LibraryWindow.step(from: last, .down, in: shelves), desktop)
        XCTAssertEqual(LibraryWindow.step(from: desktop, .up, in: shelves), first)
        XCTAssertNil(LibraryWindow.step(from: desktop, .down, in: shelves))
        XCTAssertNil(LibraryWindow.step(from: at(.browsers, computer), .up, in: shelves), "A card that has gone")
    }

    func testGridArrowsFollowTheWidthAndEachKindStartsANewRow() {
        let games = (0..<5).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let browser = LibraryListing(id: UUID(), kind: .browser, title: "Work")
        XCTAssertEqual(LibraryGridLayout.columns(in: 417), 1)
        XCTAssertEqual(LibraryGridLayout.columns(in: 418), 2)
        let page = LibraryWindow.rows([(.section(.category("games")), games)], columns: 3)
        XCTAssertEqual(page.map(\.count), [3, 2])
        XCTAssertNil(LibraryWindow.step(from: page[0][2], .right, in: page))
        XCTAssertEqual(LibraryWindow.step(from: page[0][2], .down, in: page), page[1][1])
        let search = LibraryWindow.rows([(.results("Noodlets"), games), (.results("Browsers"), [browser])], columns: 2)
        XCTAssertEqual(search.map(\.count), [2, 2, 1, 1])
        XCTAssertEqual(LibraryWindow.step(from: search[2][0], .down, in: search)?.item, browser.pin)
        XCTAssertEqual(LibraryWindow.step(from: search[3][0], .up, in: search)?.item, games[4].pin)
    }

    func testFocusRecoveryKeepsTheSlotOnlyWhenTheFocusedCardDisappears() {
        let games = (0..<5).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let old = LibraryWindow.rows([(.section(.recent), games)], columns: 2)
        let new = LibraryWindow.rows([(.section(.recent), [games[0], games[2], games[3]])], columns: 2)
        XCTAssertNil(LibraryWindow.replacement(for: nil, from: old, to: new))
        XCTAssertNil(LibraryWindow.replacement(for: old[1][0], from: old, to: new), "The card moved but still exists")
        XCTAssertEqual(LibraryWindow.replacement(for: old[0][1], from: old, to: new)?.item, games[2].pin)
        XCTAssertEqual(LibraryWindow.replacement(for: old[2][0], from: old, to: new)?.item, games[3].pin)
        XCTAssertNil(LibraryWindow.replacement(for: old[0][0], from: old, to: []))
    }

    func testFocusRecoveryPrefersTheNearestRemainingRowAndDistinguishesDuplicateCards() {
        let games = (0..<3).map { LibraryListing(id: UUID(), kind: .noodlet, title: "Game \($0)") }
        let old = LibraryWindow.rows([(.section(.recent), games), (.section(.category("games")), games),
                                      (.section(.privates), [games[1]])], columns: nil)
        let new = [old[0], old[2]]
        XCTAssertEqual(LibraryWindow.replacement(for: old[1][2], from: old, to: new), old[2][0])
        XCTAssertEqual(LibraryWindow.replacement(for: old[1][1], from: old, to: [old[0]]), old[0][1])
        XCTAssertEqual(LibraryWindow.replacement(for: old[0][2], from: old, to: [old[1]]), old[1][2])
    }

    func testBrowserCardUsesOnlyItsOwnProfileAndFallsBackToTheHubName() {
        let id = UUID()
        let local = RemoteBrowser(id: id, name: "Work", description: "  Orders  \nSecond line", symbol: "cart", colour: 2)
        let shared = LinkBrowser(id: id, name: "Design", description: " \n ", colour: 4, icon: Data([1, 2]))
        var item = LibraryListing(id: id, kind: .browser, title: local.name)
        let profile = LibraryBrowserProfile(item, local: [local], hub: [shared])
        XCTAssertEqual(profile.icon, IconAppearance(symbol: "cart", colour: 2))
        XCTAssertEqual(profile.caption, "Orders")
        XCTAssertEqual(LibraryCard.label(for: item, summary: profile.summary), "Work, browser, Orders")

        item = LibraryListing(id: id, kind: .browser, title: shared.name, detail: "Studio", hub: "studio")
        let remote = LibraryBrowserProfile(item, local: [local], hub: [shared])
        XCTAssertEqual(remote.icon.iconImage, shared.icon)
        XCTAssertEqual(remote.icon.iconColour, 4)
        XCTAssertEqual(remote.caption, "Studio")
        XCTAssertEqual(LibraryCard.label(for: item, summary: remote.summary), "Design, browser, Studio")
        var described = shared
        described.description = "Brand assets"
        let detailed = LibraryBrowserProfile(item, local: [local], hub: [described])
        XCTAssertEqual(detailed.caption, "Brand assets")
        XCTAssertEqual(LibraryCard.label(for: item, summary: detailed.summary), "Design, browser, Brand assets, Studio")

        let missing = LibraryBrowserProfile(item, local: [local], hub: [])
        XCTAssertEqual(missing.caption, "Studio")
        XCTAssertNil(missing.icon.iconSymbol)
    }

    func testBrowserCardTextAndSymbolContrastAcrossThePalette() throws {
        for scheme in [ColorScheme.light, .dark] {
            for colour in IconPalette.gradients.indices {
                let view = LibraryBrowserPreview.background(colour, in: scheme)
                    .frame(width: 48, height: 24).environment(\.colorScheme, scheme)
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
                var minimum: CGFloat = 21
                for x in 0..<bitmap.pixelsWide {
                    for y in 0..<bitmap.pixelsHigh {
                        let level = AccentLink.luminance(try XCTUnwrap(bitmap.colorAt(x: x, y: y))) + 0.05
                        minimum = min(minimum, scheme == .dark ? 1.05 / level : level / 0.05)
                    }
                }
                XCTAssertGreaterThanOrEqual(minimum, 4.5, "Palette \(colour), \(scheme)")
            }
        }
    }

    func testVoiceOverNamesTheKindEvenWithoutADetail() {
        XCTAssertEqual(LibraryCard.label(for: .init(id: UUID(), kind: .noodlet, title: "Go", detail: "Ada")), "Go, noodlet, Ada")
        XCTAssertEqual(LibraryCard.label(for: .init(id: UUID(), kind: .computer, title: "Mac", detail: "Running")), "Mac, computer, Running")
        XCTAssertEqual(LibraryCard.label(for: .init(id: UUID(), kind: .browser, title: "Work")), "Work, browser")
    }
}
