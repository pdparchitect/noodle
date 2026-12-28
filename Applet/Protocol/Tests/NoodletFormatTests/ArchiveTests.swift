// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import NoodletFormat
import XCTest

final class ArchiveTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        // As a package gives its folder: already resolved.
        return url.resolvingSymlinksInPath()
    }

    /// The last bytes of some archives are still inside the decompressor once all of the file has been
    /// read; that is not an archive cut short. Which ones depends on their contents, so try many.
    func testEverySmallNoodletComesBackWhole() throws {
        let work = try folder(), archive = work.appendingPathComponent("a"), out = work.appendingPathComponent("Out.noodlet")
        var failed: [Int] = []
        for number in 0..<300 {
            let page = Data("<h1>\(String(number &* 2_654_435_761, radix: 36))</h1>".utf8)
            try NoodletArchive.write(entries: [("noodlet.json", Data(#"{"title":"\#(number)"}"#.utf8)), ("index.html", page)], to: archive)
            do {
                try NoodletArchive.extract(archive, to: out)
                XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("index.html")), page)
            } catch { failed.append(number) }
        }
        XCTAssertEqual(failed, [], "refused as incomplete")
        // One really cut short still is.
        let whole = try Data(contentsOf: archive)
        try whole.dropLast(8).write(to: archive)
        XCTAssertThrowsError(try NoodletArchive.extract(archive, to: out))
    }

    /// A Mac's Hub sends what apps already on people's devices open; a device opens that and a Linux server's alike.
    func testADeviceOpensEveryFormatAndAMacSendsTheOneOlderAppsOpen() throws {
        let work = try folder(), archive = work.appendingPathComponent("a"), out = work.appendingPathComponent("Out.noodlet")
        let page = Data("<h1>Hello</h1>".utf8) + Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        for format in NoodletArchive.Format.allCases {
            for (index, page) in [page, Data()].enumerated() {
                try NoodletArchive.write(entries: [("index.html", page)], to: archive, as: format)
                XCTAssertEqual(NoodletArchive.Format.of(try Data(contentsOf: archive)), format)
                try NoodletArchive.extract(archive, to: out)
                XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("index.html")), page, "\(format) \(index)")
            }
            // Cut short, neither opens.
            try NoodletArchive.write(entries: [("index.html", page)], to: archive, as: format)
            try Data(contentsOf: archive).dropLast(100).write(to: archive)
            XCTAssertThrowsError(try NoodletArchive.extract(archive, to: out), "\(format)")
        }
        try NoodletArchive.write(entries: [("index.html", page)], to: archive)
        #if canImport(Compression)
        XCTAssertEqual(try Data(contentsOf: archive).prefix(3), Data("bvx".utf8), "LZFSE, which older apps open")
        #endif
    }

    /// A noodlet travels to a device as one compressed file and comes out as the same files.
    func testFilesComeBackAsTheyWent() throws {
        let source = try folder()
        let files = ["noodlet.json": Data("{}".utf8), "index.html": Data(repeating: 65, count: 300_000),
                     "art/sprite.png": Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), "empty.txt": Data()]
        for (name, data) in files {
            let url = source.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let archive = try folder().appendingPathComponent("a.noodletarchive")
        try NoodletArchive.write(files.keys.sorted(), from: source, to: archive)
        let size = try XCTUnwrap(archive.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThan(size, 2_400_000, "The archive is compressed")

        let destination = try folder().appendingPathComponent("Out.noodlet")
        try NoodletArchive.extract(archive, to: destination)
        for (name, data) in files {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), data, name)
        }
    }

    /// An archive naming a path outside its folder is refused, and nothing lands there.
    func testPathsCannotLeaveTheFolder() throws {
        let archive = try folder().appendingPathComponent("bad.noodletarchive")
        try NoodletArchive.write(entries: [("../escaped.txt", Data("x".utf8))], to: archive)
        let destination = try folder().appendingPathComponent("Out.noodlet")
        XCTAssertThrowsError(try NoodletArchive.extract(archive, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.deletingLastPathComponent()
            .appendingPathComponent("escaped.txt").path))
    }

    /// The folder is named as it was when its owner was checked. Swapped for a link since, or
    /// moved under one, it no longer leads to the files that were checked, and nothing is read.
    func testAFolderSwappedForALinkIsNotFollowed() throws {
        let elsewhere = try folder()
        try Data("secret".utf8).write(to: elsewhere.appendingPathComponent("index.html"))
        let base = try folder()
        let package = base.appendingPathComponent("Game.noodlet")
        try FileManager.default.createSymbolicLink(at: package, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try NoodletArchive.write(["index.html"], from: package,
                                                      to: try folder().appendingPathComponent("a.noodletarchive")))

        let parent = base.appendingPathComponent("Games")
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: base.deletingLastPathComponent())
        let moved = parent.appendingPathComponent(elsewhere.lastPathComponent)
        XCTAssertThrowsError(try NoodletArchive.write(["index.html"], from: moved,
                                                      to: try folder().appendingPathComponent("b.noodletarchive")))
    }

    /// The stream is plain raw DEFLATE, so every device's own zlib reads what any other wrote: this one
    /// was written by Python's.
    func testAnArchiveWrittenByAnotherZlibComesOut() throws {
        let archive = try folder().appendingPathComponent("python.noodletarchive")
        try XCTUnwrap(Data(base64Encoded: "8/P3d/FxDTFkYGDgycvPT8lJLdHLKs7PY4AA3mqlstSi4sz8PCUrw1qgAGdiUYl+ol5JRQlEAaNORmpOTr7CKEkMCQoxAA=="))
            .write(to: archive)
        let destination = try folder().appendingPathComponent("Out.noodlet")
        try NoodletArchive.extract(archive, to: destination)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("noodlet.json"), encoding: .utf8), #"{"version":1}"#)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("art/a.txt")), Data(String(repeating: "hello ", count: 50).utf8))
    }

    /// A stream cut short is refused, rather than unpacked as far as it goes.
    func testATruncatedArchiveIsRefused() throws {
        let source = try folder()
        try Data(repeating: 7, count: 100_000).write(to: source.appendingPathComponent("index.html"))
        let archive = try folder().appendingPathComponent("a.noodletarchive")
        try NoodletArchive.write(["index.html"], from: source, to: archive)
        let whole = try Data(contentsOf: archive)
        try whole.prefix(whole.count / 2).write(to: archive)
        let destination = try folder().appendingPathComponent("Out.noodlet")
        XCTAssertThrowsError(try NoodletArchive.extract(archive, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testSomethingElseIsNotReadAsAnArchive() throws {
        let file = try folder().appendingPathComponent("junk")
        try Data("not an archive".utf8).write(to: file)
        XCTAssertThrowsError(try NoodletArchive.extract(file, to: try folder().appendingPathComponent("Out.noodlet"))) {
            XCTAssertEqual($0.localizedDescription, "This is not a noodlet sent from a Hub.")
        }
    }
}
