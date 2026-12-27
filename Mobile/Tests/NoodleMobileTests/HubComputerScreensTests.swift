import Foundation
import HubLink
@testable import NoodleMobile
import SwiftTerm
import Testing
import UIKit

/// A Hub computer's Files and Terminal on the phone.
@MainActor struct HubComputerScreensTests {
    @MainActor private final class Seen {
        var opened: [Int] = []
        var typed = Data()
    }

    private func file(_ name: String, _ kind: String) -> LinkComputerFile {
        LinkComputerFile(name: name, kind: kind, size: 1, modified: .now, version: "1:1")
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
        let input = ComputerTerminalInput(shell)
        let view = ComputerTerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.show(shell, input: input)
        view.layoutIfNeeded()
        #expect(seen.opened.isEmpty, "Nothing opens before there is room")

        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.layoutIfNeeded()
        hub.yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        for _ in 0..<500 where shell.state != .open { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shell.state == .open)
        #expect(seen.opened == [view.getTerminal().cols, view.getTerminal().rows])
        #expect(seen.opened.allSatisfy { $0 > 10 })
        view.insertText("ls")
        #expect(seen.typed == Data("ls".utf8))
        #expect(input.clipboardRead(source: view) == nil)
    }
}
