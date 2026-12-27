import AppKit
import HubLink
import XCTest
@testable import Noodle

/// The windows for a Hub computer's files and terminal, against stand-ins for the computer.
@MainActor final class HubComputerWindowsTests: XCTestCase {
    private func model(_ folders: [String: [String]]) -> HubFilesModel {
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
        let model = model(["/home": [".profile", "a.txt"], "/etc": ["hosts"], "/": []])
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
        func wait(_ what: String, _ predicate: () -> Bool) async throws {
            for _ in 0..<500 where !predicate() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(predicate(), what)
        }
        session.begin()
        try await wait("asked") { hubs.count == 1 }
        hubs[0].yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        try await wait("open") { session.shell.state == .open }

        let before = NSPasteboard.general.changeCount
        session.show(Data("\u{1b}]52;c;aGVsbG8=\u{07}".utf8))
        XCTAssertEqual(NSPasteboard.general.changeCount, before)

        session.openAgain()
        XCTAssertEqual(opened, 1, "A shell that is open stays")
        hubs[0].finish()
        try await wait("ended") { session.shell.state == .ended(nil) }
        session.openAgain()
        try await wait("asked again") { opened == 2 }
        XCTAssertEqual(session.shell.state, .opening)
    }
}
