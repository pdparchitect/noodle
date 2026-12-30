// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import HubLink
import NoodletRuntime
import NoodleRuntimeSettings
@testable import NoodleRuntime
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class LibraryPageTests: HiddenViewTests {
    /// A card opens the noodlet; the picture of the bot that made it opens the bot's profile.
    func testABotsPictureOnACardOpensItsProfile() async throws {
        let f = try fixture()
        var item = AppletItem(path: "/Chess.noodlet", title: "Chess", runtime: "html")
        item.noodletID = UUID()
        item.bot = f.a.id.uuidString
        f.store.applets.noodlets = [item]
        f.store.showLibrary(.category(LibrarySection.other))
        let page = host(LibraryPage(section: .category(LibrarySection.other)).frame(width: 720, height: 400).environment(f.store))
        try await wait { page.layoutSubtreeIfNeeded(); return self.hasControl("Chess", in: page) }
        XCTAssertTrue(hasControl("Show profile for Ada", in: page))
        guard hasControl("Show profile for Ada", in: page) else { return }
        // A popover needs its window on screen.
        let window = try XCTUnwrap(page.window)
        window.orderFront(nil)
        press(try await control("Show profile for Ada", in: page))
        var profile: NSWindow?
        try await wait {
            profile = NSApp.windows.first { $0.isVisible && $0 !== window && $0.contentView.map { self.hasControl("Direct Message", in: $0) } == true }
            return profile != nil
        }
        profile?.close()
    }

    /// Rows beside each other are told apart by their colour as well as their symbol.
    func testNeighbouringRowsHaveDifferentColours() {
        let rows = [LibrarySection.recent] + (NoodletManifest.knownCategories + [LibrarySection.other]).map(LibrarySection.category) + [.computers, .browsers]
        let colours = rows.map { $0.colour % BotAvatarPalette.gradients.count }
        for (one, next) in zip(colours, colours.dropFirst()) { XCTAssertNotEqual(one, next) }
        XCTAssertEqual(Set(rows.map(\.colour)).count, rows.count)
    }

    /// In the icon grid a category is a picture with its name and how much it holds, and a click opens its page.
    func testACategoryInTheIconGridOpensItsPage() async throws {
        let f = try fixture()
        f.store.applets.noodlets = ["Chess", "Go"].map { title in
            var item = AppletItem(path: "/\(title).noodlet", title: title, runtime: "html")
            item.noodletID = UUID()
            return item
        }
        let sidebar = host(VStack { SidebarLibrary(inList: false) }.frame(width: 360, height: 300).environment(f.store))
        try await wait { sidebar.layoutSubtreeIfNeeded(); return self.hasControl("Other, 2 noodlets", in: sidebar) }
        press(try await control("Other, 2 noodlets", in: sidebar))
        XCTAssertEqual(f.store.libraryShown, .category(LibrarySection.other))
    }
}
