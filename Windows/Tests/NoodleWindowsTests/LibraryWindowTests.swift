// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import Testing
@testable import NoodleWindowsApp

@MainActor struct LibraryWindowTests {
    @Test func overviewUsesEveryShelfAndSearchListsEachMatchJustOnce() {
        let game = LibraryListing(id: UUID(), kind: .noodlet, title: "Café", category: "games", isPrivate: true,
                                  hub: "A", openedAt: Date())
        let pc = LibraryListing(id: UUID(), kind: .computer, title: "Cafe PC", hub: "B")
        let browser = LibraryListing(id: UUID(), kind: .browser, title: "Cafe Web", hub: "B")
        let items = [browser, pc, game]
        let shelves = LibraryWindow.groups(in: items, query: " ")
        #expect(shelves.map(\.group) == [.shelf(.recent), .shelf(.category("games")), .shelf(.privates), .shelf(.computers), .shelf(.browsers)])
        let results = LibraryWindow.groups(in: items, query: " CAFE ")
        #expect(results.map(\.group) == [.results("Noodlets"), .results("Computers"), .results("Browsers")])
        #expect(results.flatMap(\.items) == [game, pc, browser])
        #expect(LibraryWindow.groups(in: items, query: "nothing").isEmpty)
        #expect(LibraryWindow.groups(in: [], query: "").isEmpty)
    }

    @Test func spaceLimitsBothTheOverviewAndResults() {
        let first = LibraryListing(id: UUID(), kind: .computer, title: "Studio", hub: "A")
        let second = LibraryListing(id: first.id, kind: .computer, title: "Studio", hub: "B")
        let hubs = [SpaceHub(key: "A", name: "Alpha", rows: [:], library: [first]),
                    SpaceHub(key: "B", name: "Beta", rows: [:], library: [second])]
        let all = DesktopSpace(stored: nil, order: HubSpaceOrder(), custom: [], hubs: hubs, local: [])
        let one = DesktopSpace(stored: all.spaces.stored(.hub("B")), order: HubSpaceOrder(), custom: [], hubs: hubs, local: [])
        for query in ["", "Studio"] {
            #expect(LibraryWindow.groups(in: all.library, query: query).flatMap(\.items).count == 2)
            #expect(LibraryWindow.groups(in: one.library, query: query).flatMap(\.items) == [second])
        }
    }

    @Test func libraryUsesTheSharedConfigurableShortcut() {
        #expect(Shortcuts.offered.contains(.showLibrary))
        #expect(Shortcuts.key(for: NoodleShortcut.showLibrary.definition.defaultBinding)
                == Shortcuts.Key(code: 0x4C, control: true, shift: false, alt: true))
    }
}
