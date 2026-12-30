// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import SwiftUI
import Testing

/// The console shows the person's noodlets, games first, and is steered like a games console.
@MainActor @Suite struct ConsoleTests {
    private func title(_ name: String, game: Bool = false) -> ConsoleTitle {
        let hub = HubChats(pairing: HubPairing(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                               deviceName: "iPhone"))
        let item = LiveItem(source: .own(.noodlet(UUID())), kind: .noodlet, title: name, symbol: "square.grid.2x2")
        return ConsoleTitle(hub: hub, item: item, detail: "Scout", isGame: game)
    }

    @Test func gamesComeBeforeOtherNoodlets() {
        let notes = title("Notes"), racer = title("Racer", game: true)
        let shelves = Console.shelves([notes, racer])
        #expect(shelves.map(\.kind) == [.games, .noodlets])
        #expect(shelves.map { $0.titles.map(\.id) } == [[racer.id], [notes.id]])
        #expect(Console.shelves([notes]).map(\.kind) == [.noodlets])
        #expect(Console.shelves([]).isEmpty)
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
        let racer = title("Racer", game: true)
        console.respond(.choose)
        #expect(console.playing == nil)
        console.booted = true
        console.play(racer)
        #expect(console.playing?.id == racer.id)
        console.leave()
        #expect(console.playing == nil)
    }
}
