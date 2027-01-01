// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import SwiftTerm
import SwiftUI
import Testing
import UIKit

/// A Hub computer's screen on the phone: its desktop, files and terminal.
@MainActor struct HubComputerScreensTests {
    @Test func buttonsAndSwitchNeverOverlap() {
        // Widths inside the safe area, including narrow multitasking and landscape after the camera inset.
        for width: CGFloat in [280, 319, 320, 350, 360, 374, 375, 376, 390, 440, 507, 568, 599, 600, 667, 748, 836, 1024] {
            for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                for parts in [2, 3] {
                    let desktop = LiveBarLayout(width: width, size: size, parts: parts, actions: 3)
                    for actions in 0...7 {
                        let bar = LiveBarLayout(width: width, size: size, parts: parts, actions: actions)
                        #expect(bar.segments == desktop.segments)
                        let frames = [bar.done] + bar.segments + bar.buttons
                        if width >= 320 && actions <= 3 { #expect(!bar.overflow) }
                        for (index, frame) in frames.enumerated() {
                            #expect(frame.width >= 44 && frame.height >= 44)
                            #expect(frame.minX >= 0 && frame.maxX <= width)
                            #expect(!frames.dropFirst(index + 1).contains { $0.intersects(frame) })
                        }
                        // The first action is Keyboard. Paste and Mark Up can move to More.
                        if actions >= 2 { #expect(bar.buttons.count >= 2) }
                        #expect(bar.overflow == (actions > bar.buttons.count))
                    }
                }
            }
        }
    }

    @MainActor private final class Seen {
        var opened: [Int] = []
        var typed = Data()
    }

    private func file(_ name: String, _ kind: String) -> LinkComputerFile {
        LinkComputerFile(name: name, kind: kind, size: 1, modified: .now, version: "1:1")
    }

    private let full = LinkStatus(hubName: "Hub", userName: "Ada", planName: "", harnesses: [], endpoints: [],
                                  browsesComputerFiles: true, opensComputerTerminals: true, hasLibrary: true)

    private func computer(hasDesktop: Bool?) -> LinkComputer {
        LinkComputer(id: UUID(), name: "Bench", kind: "Desktop", state: "Running", symbol: "desktopcomputer", hasDesktop: hasDesktop)
    }

    @Test func theListOpensAComputerOnWhatItHas() {
        #expect(HubComputerPart.offered(card: false, kept: computer(hasDesktop: true), status: full) == [.live, .terminal, .files])
        #expect(HubComputerPart.offered(card: false, kept: computer(hasDesktop: false), status: full) == [.terminal, .files])
        var older = full
        older.hasLibrary = false
        #expect(HubComputerPart.offered(card: false, kept: computer(hasDesktop: nil), status: older) == [.terminal, .files])
        older.browsesComputerFiles = false
        older.opensComputerTerminals = false
        #expect(HubComputerPart.offered(card: false, kept: computer(hasDesktop: nil), status: older).isEmpty, "Nothing to open")
        #expect(HubComputerPart.offered(card: false, kept: nil, status: full).isEmpty)
    }

    /// A card opens live unless the computer has no screen; the rest shows only for the person's own computer.
    @Test func aCardOpensLiveAndAddsFilesAndATerminalForAnOwnComputer() {
        #expect(HubComputerPart.offered(card: true, kept: computer(hasDesktop: false), status: full) == [.terminal, .files], "No screen")
        #expect(HubComputerPart.offered(card: true, kept: nil, status: full) == [.live], "Someone else's, from a shared bot")
        #expect(HubComputerPart.offered(card: true, kept: computer(hasDesktop: true), status: nil) == [.live])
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
