// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import SwiftUI
import Testing

/// The console shows the person's noodlets, games first, and is steered like a games console.
@MainActor @Suite struct ConsoleTests {
    private func title(_ name: String, category: String = "writing") -> ConsoleTitle {
        let hub = HubChats(pairing: HubPairing(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                               deviceName: "iPhone"))
        let item = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: name, symbol: "square.grid.2x2")
        return ConsoleTitle(hub: hub, item: item, detail: "Scout", category: category)
    }

    @Test func onlyRoomyTabletWindowsAndConnectedScreensUseTheGrid() {
        let portrait = CGSize(width: 834, height: 1194)
        let landscape = CGSize(width: 1194, height: 834)
        #expect(ConsoleLayout.grid(size: portrait, phone: false, onTV: false))
        #expect(ConsoleLayout.grid(size: landscape, phone: false, onTV: false))
        #expect(!ConsoleLayout.grid(size: landscape, phone: true, onTV: false))
        #expect(!ConsoleLayout.grid(size: CGSize(width: 599, height: 900), phone: false, onTV: false))
        #expect(!ConsoleLayout.grid(size: CGSize(width: 900, height: 479), phone: false, onTV: false))
        #expect(ConsoleLayout.grid(size: CGSize(width: 600, height: 480), phone: false, onTV: false))
        #expect(ConsoleLayout.grid(size: CGSize(width: 1920, height: 1080), phone: true, onTV: true))
    }

    @Test func previewsStopForGamesBackgroundMotionAndPowerSettings() {
        #expect(ConsolePreview.enabled(active: true, playing: false, reduceMotion: false, lowPower: false))
        #expect(!ConsolePreview.enabled(active: true, playing: true, reduceMotion: false, lowPower: false))
        #expect(!ConsolePreview.enabled(active: false, playing: false, reduceMotion: false, lowPower: false))
        #expect(!ConsolePreview.enabled(active: true, playing: false, reduceMotion: true, lowPower: false))
        #expect(!ConsolePreview.enabled(active: true, playing: false, reduceMotion: false, lowPower: true))
    }

    @Test func downloadsRequireAnOnlineUnconstrainedPathOnAnyNetwork() {
        #expect(!ConsolePreview.canDownload(online: false, constrained: false))
        #expect(!ConsolePreview.canDownload(online: false, constrained: true))
        #expect(!ConsolePreview.canDownload(online: true, constrained: true))
        #expect(ConsolePreview.canDownload(online: true, constrained: false))
    }

    @Test func onlyTheGameWhereTheCarouselRestsLoadsAClip() async throws {
        var fetched: [Int] = []
        let url = URL(fileURLWithPath: "/preview.mp4")
        var selection: Task<URL?, Never>?
        for i in 0..<40 {
            selection?.cancel()
            selection = Task { await ConsolePreview.afterRest { fetched.append(i); return url } }
            await Task.yield()
        }
        #expect(fetched.isEmpty)
        let file = await selection?.value
        #expect(file == url)
        #expect(fetched == [39])
    }

    @Test func aMissingOrLateClipLeavesThePictureAlone() async {
        let missing = await ConsolePreview.afterRest { nil }
        #expect(missing == nil)
        let late = Task {
            await ConsolePreview.afterRest {
                withUnsafeCurrentTask { $0?.cancel() }
                return URL(fileURLWithPath: "/late.mp4")
            }
        }
        let file = await late.value
        #expect(file == nil)
    }

    @Test func lowDataCanReadACachedClipButNeverRequestsOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = NoodletPreview.folder.appendingPathComponent(directory.lastPathComponent)
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: cache)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        let item = LinkKeptNoodlet(id: id, manifest: Data(), clipRevision: "one")
        try JSONEncoder().encode([item]).write(to: directory.appendingPathComponent("noodlets.json"))
        // An unpaired Hub throws if any request reaches it.
        let library = HubLibrary(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let source = LinkSource.own(.noodlet(id))
        #expect(ConsolePreview(library: library, source: source, isGame: true, chosen: true)?.id == id)
        #expect(ConsolePreview(library: library, source: source, isGame: true, chosen: false) == nil)
        #expect(ConsolePreview(library: library, source: source, isGame: false, chosen: true) == nil)
        #expect(ConsolePreview(library: library, source: .own(.noodlet(UUID())), isGame: true, chosen: true) == nil)
        let card = LinkSource.card(conversationID: UUID(), attachmentID: id)
        #expect(ConsolePreview(library: library, source: card, isGame: true, chosen: true) == nil)
        let download = ConsolePreview.canDownload(online: true, constrained: true)
        let missing = try await library.clip(of: id, allowDownload: download)
        #expect(missing == nil)
        let cached = try await NoodletPreview.file(id, revision: "one", kind: "mp4", in: cache) { @Sendable _ in (Data([1]), true) }
        let found = try await library.clip(of: id, allowDownload: download)
        #expect(found == cached && found != nil)
    }

    @Test func narrowSplitViewAndGridRestoreTheSameGameAfterReordering() {
        let console = Console()
        let a = title("A", category: "games"), b = title("B", category: "games")
        let c = title("C", category: "games"), notes = title("Notes")
        console.selection = ConsoleSelection(shelf: 0, item: 1)
        console.updateGrid([a, b, c, notes], restoring: true)
        #expect(console.board.current?.id == b.gridID)
        let reordered = [c, a, b, notes]
        console.updateGrid(reordered, restoring: false)
        let narrow = Console.shelves(reordered)
        #expect(console.selection.title(in: narrow)?.gridID == b.gridID)
        console.selection = console.selection.moved(.left, counts: [3, 1])
        console.updateGrid(reordered, restoring: true)
        #expect(console.board.current?.id == a.gridID)
    }

    @Test func phoneShouldersRememberTitlesAfterReordering() {
        let console = Console()
        let game = title("A", category: "games"), other = title("B", category: "games")
        let notes = title("Notes"), paint = title("Paint")
        let titles = [game, other, notes, paint]
        console.selection = ConsoleSelection(shelf: 0, item: 1)
        console.updateGrid(titles, restoring: true)
        console.switchCategory(.rightShoulder, in: Console.shelves(titles))
        #expect(console.selection.title(in: Console.shelves(titles))?.gridID == notes.gridID)
        console.selection = ConsoleSelection(shelf: 1, item: 1)
        let reordered = [other, game, notes, paint]
        console.updateGrid(reordered, restoring: true)
        console.switchCategory(.leftShoulder, in: Console.shelves(reordered))
        #expect(console.selection.title(in: Console.shelves(reordered))?.gridID == other.gridID)
        console.switchCategory(.rightShoulder, in: Console.shelves(reordered))
        #expect(console.selection.title(in: Console.shelves(reordered))?.gridID == paint.gridID)
    }

    @Test func phoneRemoteUsesGridMovesAndKeepsSteeringWhenDisplaysChange() {
        let console = Console()
        console.board.intro.skip()
        let titles = ["A", "B", "C", "D"].map { title($0, category: "games") }
        console.updateGrid(titles, restoring: true)
        var exits = 0
        console.takeController { exits += 1 }
        defer { console.releaseController() }
        console.showGrid(.tablet)
        console.showGrid(.television)
        console.hideGrid(.tablet)
        console.respond(.down)
        #expect(console.board.current?.id == titles[3].gridID)
        console.respond(.back)
        #expect(exits == 1)
        console.hideGrid(.television)
        console.respond(.back)
        #expect(exits == 2 && !console.hardware.repeatsDirections)
    }

    @Test func backClosesTheCarouselOnlyWhileTheShelvesOwnTheController() {
        let console = Console()
        var exits = 0
        console.takeController { exits += 1 }
        console.hardware.menu?(.back)
        #expect(exits == 0 && console.board.intro.finished)
        console.hardware.menu?(.back)
        #expect(exits == 1)
        console.play(title("Race", category: "games"))
        #expect(console.hardware.menu == nil)
        console.respond(.back)
        #expect(exits == 1)
    }

    @Test func gamesComeBeforeOtherNoodlets() {
        let notes = title("Notes"), racer = title("Racer", category: "games")
        let shelves = Console.shelves([notes, racer])
        #expect(shelves.map(\.id) == ["games", "writing"])
        #expect(shelves.map { $0.titles.map(\.id) } == [[racer.id], [notes.id]])
        #expect(Console.shelves([notes]).map(\.id) == ["writing"])
        #expect(Console.shelves([]).isEmpty)
        let radio = title("Radio", category: "media"), paint = title("Paint", category: "creativity")
        let all = Console.shelves([notes, paint, radio, racer])
        #expect(all.map(\.name) == ["Games", "Media", "Creativity", "Writing"])
        var selection = ConsoleSelection()
        selection.select(paint.gridID, in: all)
        #expect(selection.title(in: all)?.gridID == paint.gridID)
    }

    @Test func theSelectionMovesAlongAShelfAndBetweenShelves() {
        let counts = [3, 2]
        var selection = ConsoleSelection()
        selection = selection.moved(.left, counts: counts)
        #expect(selection == ConsoleSelection(shelf: 0, item: 0))
        selection = selection.moved(.right, counts: counts).moved(.right, counts: counts).moved(.right, counts: counts)
        #expect(selection == ConsoleSelection(shelf: 0, item: 2))
        selection = selection.moved(.down, counts: counts)
        #expect(selection == ConsoleSelection(shelf: 1, item: 1))
        #expect(selection.moved(.down, counts: counts) == selection)
        #expect(selection.moved(.up, counts: counts) == ConsoleSelection(shelf: 0, item: 1))
        #expect(ConsoleSelection(shelf: 4, item: 9).clamped(counts) == ConsoleSelection(shelf: 1, item: 1))
    }

    @Test func aTappedShelfOpensAtItsFirstCard() {
        let counts = [3, 2]
        #expect(ConsoleSelection(shelf: 0, item: 2).showing(shelf: 1, counts: counts) == ConsoleSelection(shelf: 1, item: 0))
        #expect(ConsoleSelection(shelf: 1, item: 1).showing(shelf: 1, counts: counts) == ConsoleSelection(shelf: 1, item: 1))
        #expect(ConsoleSelection().showing(shelf: 5, counts: counts) == ConsoleSelection(shelf: 1, item: 0))
    }

    /// The front card sits in the middle, whole and facing; the others fan out to each side, smaller and turned away.
    @Test func theStackFansOutFromTheFrontCard() {
        let front = ConsoleStack.placement(offset: 0, cardWidth: 100)
        #expect(front.x == 0 && front.scale == 1 && front.angle == 0 && front.opacity == 1)
        let right = ConsoleStack.placement(offset: 1, cardWidth: 100)
        let left = ConsoleStack.placement(offset: -1, cardWidth: 100)
        #expect(right.x > 0 && left.x == -right.x && right.angle == -left.angle && right.angle != 0)
        let further = ConsoleStack.placement(offset: 2, cardWidth: 100)
        #expect(further.x > right.x && further.scale < right.scale)
        #expect(ConsoleStack.placement(offset: 4, cardWidth: 100).opacity == 0)
    }

    @Test func thePhonesControllerStepsOncePerPress() {
        #expect(ConsolePad.input(for: GamepadKeyChange(key: "left", pressed: true)) == .left)
        #expect(ConsolePad.input(for: GamepadKeyChange(key: "left", pressed: false)) == nil)
        #expect(ConsolePad.input(for: GamepadKeyChange(key: "enter", pressed: true)) == .choose)
        #expect(ConsolePad.input(for: GamepadKeyChange(key: "x", pressed: true)) == nil)
    }

    /// A controller starts the chosen noodlet only once the console has started, and moves nothing while one plays.
    @Test func choosingPlaysTheSelectedNoodlet() {
        let console = Console()
        let racer = title("Racer", category: "games")
        console.respond(.choose)
        #expect(console.playing == nil && console.board.intro.finished)
        console.play(racer)
        #expect(console.playing?.id == racer.id)
        console.leave()
        #expect(console.playing == nil)
    }
}
