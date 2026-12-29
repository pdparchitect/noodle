// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleCore
import SwiftUI
import XCTest
@testable import Noodle

/// A Hub computer's panel, its files and its terminal, against stand-ins for the computer.
@MainActor final class HubComputerWindowsTests: HiddenViewTests {
    private func computer(desktop: Bool?) -> LinkComputer {
        LinkComputer(id: UUID(), name: "Box", kind: "linux", state: "Running", symbol: "desktopcomputer", hasDesktop: desktop)
    }

    private func status(files: Bool = true, terminals: Bool = true, surfaces: Bool = true) -> LinkStatus {
        LinkStatus(hubName: "Hub", userName: "Ada", planName: "", harnesses: [], endpoints: [], browsesComputerFiles: files,
                   opensComputerTerminals: terminals, opensComputerSurfaces: surfaces)
    }

    private let card = HubSurfaceTarget(conversationID: UUID(), attachmentID: UUID(), title: "Box")

    func testWhatAComputerCanShowFromTheListAndFromACard() {
        func offered(_ card: Bool, _ kept: LinkComputer?, _ status: LinkStatus?) -> [HubComputerPart] {
            HubComputerPart.offered(card: card, kept: kept, status: status)
        }
        XCTAssertEqual(offered(false, computer(desktop: true), status()), [.live, .terminal, .files])
        XCTAssertEqual(offered(false, computer(desktop: false), status()), [.terminal, .files], "Nothing to watch without a screen")
        XCTAssertEqual(offered(false, computer(desktop: true), status(surfaces: false)), [.terminal, .files])
        XCTAssertEqual(offered(false, computer(desktop: true), status(files: false, terminals: false, surfaces: false)), [])
        XCTAssertEqual(offered(true, computer(desktop: false), status(surfaces: false)), [.terminal, .files], "No picture of a terminal beside a real one")
        XCTAssertEqual(offered(true, computer(desktop: true), status(files: false)), [.live, .terminal])
        XCTAssertEqual(offered(true, nil, status()), [.live], "Someone else's computer, by a shared bot's card")
        XCTAssertEqual(offered(true, nil, nil), [.live])
    }

    private func model(card: HubSurfaceTarget?, _ computer: LinkComputer?, live: @escaping HubComputerModel.OpenLive = { _ in throw LinkError("No screen.") },
                       status: @escaping () -> LinkStatus?) -> HubComputerModel {
        HubComputerModel(card: card, computer: { computer }, status: status, live: live,
                         files: { HubComputerFiles(computer: UUID()) { _ in .computerFiles(LinkComputerFolder(path: "/home", files: [])) } },
                         shell: { HubComputerTerminal { _, _ in throw LinkError("No shell.") } })
    }

    func testTheSwitchNamesThePartsAndShowsTheOneChosen() {
        let model = self.model(card: card, computer(desktop: true), status: { [status = status()] in status })
        let control = HubComputerSwitch(model: model)
        XCTAssertEqual((0..<control.segmentCount).map { control.label(forSegment: $0) }, ["Desktop", "Terminal", "Files"])
        XCTAssertFalse(control.isHidden)
        XCTAssertEqual(control.selectedSegment, 0)
        control.choose(2)
        control.update()
        XCTAssertEqual(model.part, .files)
        XCTAssertEqual(control.selectedSegment, 2)

        let shell = self.model(card: card, computer(desktop: false), status: { [status = status()] in status })
        XCTAssertEqual(shell.parts, [.terminal, .files])
        XCTAssertEqual(shell.part, .terminal, "A bot's card of a computer without a screen opens a terminal")
        shell.show(.files)
        shell.show(card)
        XCTAssertEqual(shell.part, .terminal, "Opening the card again shows it again")
        let listed = self.model(card: nil, computer(desktop: false), status: { [status = status()] in status })
        XCTAssertEqual(listed.part, .terminal, "Without a screen the list opens its terminal")
        let desktop = self.model(card: nil, computer(desktop: true), status: { [status = status()] in status })
        XCTAssertEqual(desktop.part, .live)
        XCTAssertTrue(HubComputerSwitch(model: self.model(card: card, nil, status: { nil })).isHidden, "One part needs no switch")
        XCTAssertEqual(self.model(card: card, computer(desktop: true), status: { nil }).kindLabel, "Desktop", "Its header names it instead")
        XCTAssertEqual(desktop.kindLabel, "", "The switch names it")
        XCTAssertEqual(self.model(card: card, nil, status: { nil }).kindLabel, "Live", "Someone else's, which may have no screen")
    }

    /// A card can open before this Mac has listed the Hub's computers, which say it has no screen.
    func testACardOpenedBeforeItsComputerIsKnownTurnsToItsTerminal() {
        var known: LinkComputer?
        let model = HubComputerModel(card: card, computer: { known }, status: { [status = status()] in status }, live: { _ in throw LinkError("No screen.") },
                                     files: { HubComputerFiles(computer: UUID()) { _ in .done } }, shell: { HubComputerTerminal { _, _ in throw LinkError("No shell.") } })
        XCTAssertEqual(model.part, .live)
        known = computer(desktop: false)
        XCTAssertEqual(model.parts, [.terminal, .files])
        XCTAssertEqual(model.part, .terminal)
    }

    /// Bots wait while someone watches, so looking at the files ends the live view; the files and the shell stay as they were.
    func testLeavingTheDesktopEndsItsChannelAndComingBackOpensIt() async throws {
        var opened = 0, closed = 0
        let model = self.model(card: nil, computer(desktop: true), live: { card in
            XCTAssertNil(card)
            opened += 1
            return HubLiveStream(frames: AsyncThrowingStream { _ in }, send: { _ in }, close: { closed += 1 })
        }, status: { [status = status()] in status })
        let store = try fixture().store
        let view = host(HubComputerView(model: model).environment(store))
        try await wait { opened == 1 }
        XCTAssertEqual(closed, 0)
        let files = model.files, terminal = model.terminal
        model.show(.files)
        view.layoutSubtreeIfNeeded()
        try await wait { closed > 0 }
        XCTAssertEqual(opened, 1)
        model.show(.live)
        view.layoutSubtreeIfNeeded()
        try await wait { opened == 2 }
        XCTAssertTrue(model.files === files && model.terminal === terminal)
    }

    private func filesModel(_ folders: [String: [String]]) -> HubFilesModel {
        HubFilesModel(files: HubComputerFiles(computer: UUID()) { request in
            guard case .computerFiles(let folder) = request else { return .done }
            let path = folder.path == "~" ? "/home" : folder.path
            guard let names = folders[path] else { throw LinkError("No such folder.") }
            return .computerFiles(LinkComputerFolder(path: path, files: names.map {
                LinkComputerFile(name: $0, kind: "file", size: 1, modified: Date(timeIntervalSince1970: 1), version: "1:1")
            }))
        })
    }

    func testBackAndForwardFollowTheFoldersShown() async {
        let model = filesModel(["/home": [".profile", "a.txt"], "/etc": ["hosts"], "/": []])
        await model.go(to: "~")
        XCTAssertTrue(model.history.isEmpty, "Home is where the window starts")
        XCTAssertEqual(model.visible.map(\.name), ["a.txt"])
        model.showsHidden = true
        XCTAssertEqual(model.visible.count, 2)
        model.selection = ["a.txt"]
        await model.go(to: "/etc")
        XCTAssertTrue(model.selection.isEmpty)
        await model.go(to: "/gone")
        XCTAssertEqual(model.history, ["/home"], "A folder that did not open is no place to go back to")
        await model.goBack()
        XCTAssertEqual(model.files.path, "/home")
        XCTAssertEqual(model.forwardHistory, ["/etc"])
        await model.goForward()
        XCTAssertEqual(model.files.path, "/etc")
        XCTAssertEqual(model.history, ["/home"])
        await model.goBack()
        await model.go(to: "/")
        XCTAssertTrue(model.forwardHistory.isEmpty)
    }

    func testADownloadReplacesWhatThePersonChoseAndLeavesNothingBehind() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-files-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("a.txt"), destination = root.appendingPathComponent("saved.txt")
        try Data("new".utf8).write(to: copy)
        try Data("old".utf8).write(to: destination)
        try HubFilesModel.place(copy, at: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("new".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// A computer cannot put anything on this Mac's clipboard by printing it, and a shell that ended opens again as a new one.
    func testAShellLeavesTheClipboardAloneAndOpensAgain() async throws {
        var opened = 0, hubs: [AsyncThrowingStream<Data, Error>.Continuation] = []
        let session = HubTerminalSession {
            HubComputerTerminal { _, _ in
                opened += 1
                let (frames, hub) = AsyncThrowingStream<Data, Error>.makeStream()
                hubs.append(hub)
                return .init(frames: frames, send: { _ in }, close: {})
            }
        }
        defer { session.close() }
        session.begin()
        try await wait { hubs.count == 1 }
        hubs[0].yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        try await wait { session.shell.state == .open }

        let before = NSPasteboard.general.changeCount
        session.show(Data("\u{1b}]52;c;aGVsbG8=\u{07}".utf8))
        XCTAssertEqual(NSPasteboard.general.changeCount, before)

        session.openAgain()
        XCTAssertEqual(opened, 1, "A shell that is open stays")
        hubs[0].finish()
        try await wait { session.shell.state == .ended(nil) }
        session.openAgain()
        try await wait { opened == 2 }
        XCTAssertEqual(session.shell.state, .opening)
    }
}
