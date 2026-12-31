// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import XCTest

/// Browsing and changing a computer's files through a Hub, against a stand-in for it.
@MainActor final class HubComputerFilesTests: XCTestCase {
    @MainActor private final class Computer {
        let id = UUID()
        var folders: [String: [LinkComputerFile]] = ["/home/agent": [], "/": []]
        var contents: [String: Data] = [:]
        var asked: [LinkComputerFileChange] = []
        var refusal: String?
        var beforeAnswer: ((LinkRequest) async -> Void)?

        func file(_ name: String, _ kind: String = "file", size: Int64 = 1) -> LinkComputerFile {
            LinkComputerFile(name: name, kind: kind, size: size, modified: Date(timeIntervalSince1970: 1), version: "\(size):1")
        }

        func answer(_ request: LinkRequest) async throws -> LinkResponse {
            await beforeAnswer?(request)
            switch request {
            case .computerFiles(let folder):
                XCTAssertEqual(folder.computerID, id)
                let path = folder.path == "~" ? "/home/agent" : folder.path
                guard let files = folders[path] else { throw LinkError("No such folder.") }
                return .computerFiles(LinkComputerFolder(path: path, files: files))
            case .changeComputerFile(let change):
                if let refusal { throw LinkError(refusal) }
                asked.append(change)
                return .done
            case .downloadComputerFile(let fetch):
                guard let data = contents[fetch.path] else { throw LinkError("No such file.") }
                return .chunk(data: data.dropFirst(fetch.offset).prefix(3), total: data.count)
            case .uploadComputerFile(let piece):
                XCTAssertEqual(Int64(contents[piece.path]?.count ?? 0), piece.offset)
                contents[piece.path, default: Data()].append(piece.data)
                return .done
            default: throw LinkError("Unexpected request.")
            }
        }
    }

    private func browser(_ computer: Computer) -> HubComputerFiles {
        HubComputerFiles(computer: computer.id) { try await computer.answer($0) }
    }

    func testFoldersOpenFromHomeAndUpToTheTop() async {
        let computer = Computer()
        let notes = computer.file("notes", "directory")
        computer.folders = ["/home/agent": [notes, computer.file("a.txt")], "/home/agent/notes": [], "/home": [], "/": []]
        let files = browser(computer)
        XCTAssertFalse(files.isLoaded)
        await files.open()
        XCTAssertEqual(files.path, "/home/agent")
        XCTAssertEqual(files.files.map(\.name), ["notes", "a.txt"])
        await files.open(files.files[1])
        XCTAssertEqual(files.path, "/home/agent", "A file is not a folder to open")
        await files.open(notes)
        XCTAssertEqual(files.path, "/home/agent/notes")
        for expected in ["/home/agent", "/home", "/", "/"] {
            await files.openParent()
            XCTAssertEqual(files.path, expected)
        }
        XCTAssertTrue(files.isAtTop)
        XCTAssertEqual(files.path(of: "etc"), "/etc")
        await files.open("/gone")
        XCTAssertEqual(files.problem, "No such folder.")
        XCTAssertEqual(files.path, "/", "The folder shown stays when another can't be")
        XCTAssertFalse(files.isLoading)
    }

    /// A slow answer for a folder left again must not replace the one opened since.
    func testTheLastFolderAskedForShows() async {
        let computer = Computer()
        computer.folders = ["/slow": [computer.file("old")], "/fast": [computer.file("new")]]
        let (gate, open) = AsyncStream<Void>.makeStream()
        computer.beforeAnswer = { request in
            if case .computerFiles(let folder) = request, folder.path == "/slow" { for await _ in gate { break } }
        }
        let files = browser(computer)
        let slow = Task { await files.open("/slow") }
        while !files.isLoading { await Task.yield() }
        await files.open("/fast")
        open.yield()
        _ = await slow.value
        XCTAssertEqual(files.path, "/fast")
        XCTAssertEqual(files.files.map(\.name), ["new"])
        XCTAssertFalse(files.isLoading)
    }

    func testChangesNameTheirPathsAndARefusalIsKeptAfterListingAgain() async {
        let computer = Computer()
        let report = computer.file("report.txt", size: 13)
        computer.folders["/home/agent"] = [computer.file("old", "directory"), report, computer.file("report copy.txt"), computer.file(".env")]
        let files = browser(computer)
        await files.open()
        await files.makeFolder(named: " new ")
        await files.rename(report, to: "final.txt")
        await files.rename(report, to: "report.txt")
        await files.duplicate(report)
        await files.delete([files.files[0]])
        XCTAssertEqual(computer.asked, [
            LinkComputerFileChange(computerID: computer.id, path: "/home/agent/new", change: "mkdir"),
            LinkComputerFileChange(computerID: computer.id, path: "/home/agent/report.txt", change: "rename", destination: "/home/agent/final.txt"),
            LinkComputerFileChange(computerID: computer.id, path: "/home/agent/report.txt", change: "copy",
                                   destination: "/home/agent/report copy 2.txt", version: "13:1"),
            LinkComputerFileChange(computerID: computer.id, path: "/home/agent/old", change: "remove"),
        ])
        XCTAssertEqual(files.copyName(of: ".env"), ".env copy")
        computer.refusal = "The folder isn’t empty."
        let deleted = await files.delete([files.files[0]])
        XCTAssertFalse(deleted)
        XCTAssertEqual(files.problem, "The folder isn’t empty.")
        XCTAssertEqual(files.files.count, 4)
    }

    func testNamesAreOnePartOfAPathAndNotTaken() async {
        let computer = Computer()
        let taken = computer.file("a.txt")
        computer.folders["/home/agent"] = [taken]
        let files = browser(computer)
        await files.open()
        for bad in ["", "  ", ".", "..", "a/b", "a\\b", "a.txt", String(repeating: "x", count: 256)] { XCTAssertFalse(files.canName(bad), bad) }
        XCTAssertTrue(files.canName("b.txt"))
        XCTAssertTrue(files.canName("a.txt", renaming: taken))
    }

    func testLostPollRetriesOnlyTheStatus() async throws {
        let computer = Computer()
        var starts = 0, polls = 0
        var copyID: UUID?
        let files = HubComputerFiles(computer: computer.id) { request in
            switch request {
            case .downloadComputerFile(let fetch):
                starts += 1
                copyID = fetch.copyID
                return .copyingComputerFile
            case .computerFileCopy(let id, let cancel):
                XCTAssertEqual(id, copyID)
                XCTAssertFalse(cancel)
                polls += 1
                if polls == 1 { throw LinkError("Connection lost.", isUnreachable: true) }
                return .chunk(data: Data([1]), total: 1)
            default: throw LinkError("Unexpected request.")
            }
        }
        let result = await files.download(computer.file("item"))
        let copy = try XCTUnwrap(result)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(polls, 2)
        XCTAssertEqual(try Data(contentsOf: copy), Data([1]))
    }

    func testFilesMoveInPiecesBothWays() async throws {
        let computer = Computer()
        computer.folders["/home/agent"] = [computer.file("a.txt", size: 8), computer.file("gone.txt")]
        computer.contents["/home/agent/a.txt"] = Data("12345678".utf8)
        let files = browser(computer)
        await files.open()
        let fetched = await files.download(files.files[0])
        let copy = try XCTUnwrap(fetched)
        XCTAssertEqual(copy.lastPathComponent, "a.txt")
        XCTAssertEqual(try Data(contentsOf: copy), Data("12345678".utf8))
        try FileManager.default.removeItem(at: copy.deletingLastPathComponent())
        XCTAssertNil(files.transfer)

        let missing = await files.download(files.files[1])
        XCTAssertNil(missing)
        XCTAssertEqual(files.problem, "No such file.")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in [("b.txt", Data("hello".utf8)), ("empty.txt", Data())] {
            let file = folder.appendingPathComponent(name)
            try data.write(to: file)
            let sent = await files.upload(file)
            XCTAssertTrue(sent, files.problem ?? "")
            XCTAssertEqual(computer.contents["/home/agent/\(name)"], data)
        }
        let sentFolder = await files.upload(folder)
        XCTAssertFalse(sentFolder)
        XCTAssertNotNil(files.problem)
    }

    /// A computer gone wrong cannot choose where on the device its file goes.
    func testAFileNamedLikeAPathIsNotFetched() async {
        let computer = Computer()
        let names = ["../escape.txt", "..", "a/b.txt", "..\\escape.txt", ""]
        computer.folders["/home/agent"] = names.map { computer.file($0) }
        computer.beforeAnswer = { request in if case .downloadComputerFile = request { XCTFail("It was asked for") } }
        let files = browser(computer)
        await files.open()
        for file in files.files {
            files.problem = nil
            let copy = await files.download(file)
            XCTAssertNil(copy, file.name)
            XCTAssertNotNil(files.problem, file.name)
        }
    }

    /// A cancelled download is no problem to show, and leaves nothing behind.
    func testACancelledDownloadEndsQuietly() async {
        let computer = Computer()
        computer.folders["/home/agent"] = [computer.file("a.txt", size: 8)]
        computer.contents["/home/agent/a.txt"] = Data("12345678".utf8)
        let files = browser(computer)
        await files.open()
        computer.beforeAnswer = { [weak files] request in
            if case .downloadComputerFile(let fetch) = request, fetch.offset == 3 { await files?.cancelTransfer() }
        }
        let copy = await files.download(files.files[0])
        XCTAssertNil(copy)
        XCTAssertNil(files.problem)
        XCTAssertNil(files.transfer)
    }
}

extension HubComputerFilesTests {
    func testFilesRequireAnOwnedComputerEvenWhenACardOpensLive() {
        let hub = LinkStatus(hubName: "Hub", userName: "Ada", planName: "", harnesses: [], endpoints: [], browsesComputerFiles: true)
        let shell = LinkComputer(id: UUID(), name: "Box", kind: "linux", state: "Running", symbol: "desktopcomputer", hasDesktop: false)
        XCTAssertEqual(HubComputerPart.offered(card: true, kept: nil, status: hub), [.live])
        XCTAssertEqual(HubComputerPart.offered(card: false, kept: shell, status: hub), [.files])
        XCTAssertEqual(HubComputerPart.offered(card: true, kept: shell, status: hub), [.files])
        XCTAssertEqual(HubComputerPart.offered(card: true, kept: shell, status: nil), [], "Nothing to watch without a screen")
        var full = hub
        full.opensComputerTerminals = true
        XCTAssertEqual(HubComputerPart.offered(card: true, kept: shell, status: full), [.terminal, .files], "The terminal comes first")
    }

    func testFileSelectionAndHistorySurviveFailedNavigation() async {
        let computer = Computer()
        computer.folders["/home/agent"] = [computer.file(".hidden"), computer.file("notes"), computer.file("link", "symlink")]
        let model = HubFilesModel(files: browser(computer))
        await model.go(to: "~")
        model.selection = [".hidden", "notes"]
        XCTAssertEqual(model.files(named: model.selection).map(\.name), ["notes"])
        XCTAssertEqual(model.visible.filter(\.isPlainFile).map(\.name), ["notes"])
        model.showsHidden = true
        await model.go(to: "/missing")
        XCTAssertEqual(model.selection.count, 2)
        XCTAssertTrue(model.history.isEmpty)
        await model.go(to: "/")
        XCTAssertTrue(model.selection.isEmpty)
        await model.goBack()
        XCTAssertEqual(model.files.path, "/home/agent")
        XCTAssertEqual(model.visible.count, 3)
        await model.goForward()
        XCTAssertEqual(model.files.path, "/")
    }

    func testAConflictingUploadStopsTheBatchWithoutReplacingAnything() async throws {
        let computer = Computer()
        let existing = computer.file("taken.txt")
        computer.folders["/home/agent"] = [existing]
        let model = HubFilesModel(files: HubComputerFiles(computer: computer.id) { request in
            if case .uploadComputerFile(let piece) = request, piece.path == "/home/agent/taken.txt" {
                throw LinkError("That name is already in use.")
            }
            return try await computer.answer(request)
        })
        await model.go(to: "~")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let batch = ["first.txt", "taken.txt", "last.txt"].map { folder.appendingPathComponent($0) }
        for file in batch { try Data("hello".utf8).write(to: file) }
        await model.upload(batch)
        XCTAssertEqual(computer.contents, ["/home/agent/first.txt": Data("hello".utf8)])
        XCTAssertEqual(model.files.problem, "That name is already in use.")
        XCTAssertEqual(model.visible, [existing])
        XCTAssertNil(model.files.transfer)
    }

    func testAChangedFileCannotBeDuplicatedFromTheOldListing() async {
        let computer = Computer()
        let listed = computer.file("notes.txt", size: 3)
        computer.folders["/home/agent"] = [listed]
        let files = HubComputerFiles(computer: computer.id) { request in
            if case .changeComputerFile(let change) = request {
                XCTAssertEqual(change.version, listed.version)
                guard change.version == computer.folders["/home/agent"]?.first?.version else {
                    throw LinkError("The file changed.")
                }
            }
            return try await computer.answer(request)
        }
        await files.open()
        let latest = computer.file("notes.txt", size: 7)
        computer.folders["/home/agent"] = [latest]
        let copied = await files.duplicate(listed)
        XCTAssertFalse(copied)
        XCTAssertEqual(files.problem, "The file changed.")
        XCTAssertEqual(files.files, [latest])
        XCTAssertTrue(computer.asked.isEmpty)
    }
}
