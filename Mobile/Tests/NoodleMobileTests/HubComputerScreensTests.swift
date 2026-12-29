// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import SwiftTerm
import Testing
import UIKit

/// A Hub computer's screen on the phone: its desktop, files and terminal.
@MainActor struct HubComputerScreensTests {
    @MainActor private final class Seen {
        var opened: [Int] = []
        var typed = Data()
    }

    private func file(_ name: String, _ kind: String) -> LinkComputerFile {
        LinkComputerFile(name: name, kind: kind, size: 1, modified: .now, version: "1:1")
    }

    private let full = LinkStatus(hubName: "Hub", userName: "Ada", planName: "", harnesses: [], endpoints: [],
                                  browsesComputerFiles: true, opensComputerTerminals: true, opensComputerSurfaces: true)

    private func computer(hasDesktop: Bool?) -> LinkComputer {
        LinkComputer(id: UUID(), name: "Bench", kind: "Desktop", state: "Running", symbol: "desktopcomputer", hasDesktop: hasDesktop)
    }

    @Test func theListOpensAComputerOnWhatItHas() {
        #expect(ComputerPart.offered(computer(hasDesktop: true), on: full, fromCard: false) == [.desktop, .files, .terminal])
        #expect(ComputerPart.offered(computer(hasDesktop: false), on: full, fromCard: false) == [.files, .terminal])
        var older = full
        older.opensComputerSurfaces = false
        #expect(ComputerPart.offered(computer(hasDesktop: nil), on: older, fromCard: false) == [.files, .terminal])
        older.browsesComputerFiles = false
        older.opensComputerTerminals = false
        #expect(ComputerPart.offered(computer(hasDesktop: nil), on: older, fromCard: false).isEmpty, "Nothing to open")
        #expect(ComputerPart.offered(nil, on: full, fromCard: false).isEmpty)
    }

    /// A card opens live as it always did; the rest shows only for the person's own computer.
    @Test func aCardOpensLiveAndAddsFilesAndATerminalForAnOwnComputer() {
        #expect(ComputerPart.offered(computer(hasDesktop: false), on: full, fromCard: true) == [.desktop, .files, .terminal])
        #expect(ComputerPart.offered(nil, on: full, fromCard: true) == [.desktop], "Someone else's, from a shared bot")
        #expect(ComputerPart.offered(computer(hasDesktop: true), on: nil, fromCard: true) == [.desktop])
        #expect(ComputerPart.desktop.title(hasDesktop: false) == "Bot’s Terminal")
        #expect(ComputerPart.desktop.title(hasDesktop: true) == "Desktop")
        #expect(ComputerPart.desktop.title(hasDesktop: nil) == "Desktop")
    }

    @Test func onlyAFileIsSharedOrDuplicated() {
        #expect(ComputerFilesScreen.actions(for: file("a.txt", "file")) == [.share, .duplicate, .rename, .delete])
        for kind in ["directory", "symlink"] {
            #expect(ComputerFilesScreen.actions(for: file("a", kind)) == [.rename, .delete])
        }
        #expect(ComputerFilesScreen.deletionWarning(file("old", "directory")).contains("empty"))
        #expect(!ComputerFilesScreen.deletionWarning(file("a.txt", "file")).contains("empty"))
    }

    @Test func theTopOfAComputersFilesHasItsName() {
        #expect(ComputerFilesScreen.title(of: "/home/agent", on: "Bench") == "agent")
        #expect(ComputerFilesScreen.title(of: "/", on: "Bench") == "Bench")
    }

    /// The shell opens once the emulator has a size, takes what is typed, and what it prints can't reach the clipboard.
    @Test func theTerminalOpensAtItsSizeAndTypes() async throws {
        let (frames, hub) = AsyncThrowingStream<Data, Error>.makeStream()
        let seen = Seen()
        let shell = HubComputerTerminal { columns, rows in
            seen.opened = [columns, rows]
            return .init(frames: frames, send: { if case .keys(let data)? = TerminalInput($0) { seen.typed.append(data) } }, close: {})
        }
        // Held as the open computer holds it: the emulator does not keep what passes on its typing.
        let session = ComputerTerminalSession(shell), view = session.view
        view.layoutIfNeeded()
        #expect(seen.opened.isEmpty, "Nothing opens before there is room")

        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.layoutIfNeeded()
        hub.yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        for _ in 0..<500 where shell.state != .open { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shell.state == .open)
        #expect(seen.opened == [view.getTerminal().cols, view.getTerminal().rows])
        #expect(seen.opened.allSatisfy { $0 > 10 })
        withExtendedLifetime(session) { view.insertText("ls") }
        #expect(seen.typed == Data("ls".utf8))
    }
}
