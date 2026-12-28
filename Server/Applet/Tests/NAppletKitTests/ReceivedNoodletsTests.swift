// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import XCTest

@testable import NAppletKit

/// noodled sends a bot's noodlet with each request that names it, as nappletd cannot read noodled's files; nappletd
/// runs its own copy, in that bot's folder, and answers in noodled's paths.
final class ReceivedNoodletsTests: XCTestCase {
    private let bot = "4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00"
    private let source = "/var/lib/noodled/Agents/4c1c0e4e-6a0a-4a8e-9b51-5e0c1c1a3f00/workspace/Game.noodlet"
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    /// An archive of a noodlet whose page says `text`, as noodled packs one.
    private func archive(_ text: String) throws -> FileHandle {
        let folder = root.appendingPathComponent("packing/Game.noodlet")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version":1,"title":"Game","runtime":"html","entry":"index.html"}"#.utf8).write(to: folder.appendingPathComponent("noodlet.json"))
        try Data(text.utf8).write(to: folder.appendingPathComponent("index.html"))
        let archive = root.appendingPathComponent("packing/\(UUID().uuidString).archive")
        try NoodletArchive.write(["noodlet.json", "index.html"], from: folder.resolvingSymlinksInPath(), to: archive)
        return try FileHandle(forReadingFrom: archive)
    }

    func testABotsNoodletIsCopiedIntoItsOwnFolderAndAnsweredInNoodledsPaths() throws {
        let received = ReceivedNoodlets(folder: root.appendingPathComponent("Bots"))
        var request = AppletRequest(.open)
        request.path = source
        request.owner = bot
        try received.take(&request, file: try archive("one"))
        let copy = try XCTUnwrap(request.path)
        XCTAssertTrue(copy.hasPrefix(root.appendingPathComponent("Bots/\(bot)/workspace/").path), copy)
        XCTAssertTrue(copy.hasSuffix("/Game.noodlet"))
        XCTAssertEqual(BotFolder.bot(holding: URL(fileURLWithPath: copy), in: [BotFolder(url: root.appendingPathComponent("Bots"), isHub: true)])?.owner, bot)
        XCTAssertEqual(try String(contentsOfFile: copy + "/index.html", encoding: .utf8), "one")

        // Sent again, changed, it replaces the copy where it is.
        var again = AppletRequest(.open)
        again.path = source
        again.owner = bot
        try received.take(&again, file: try archive("two"))
        XCTAssertEqual(again.path, copy)
        XCTAssertEqual(try String(contentsOfFile: copy + "/index.html", encoding: .utf8), "two")

        // Named again without the noodlet, as a card's preview asks, it is the copy already here.
        var preview = AppletRequest(.info)
        preview.path = source
        try received.take(&preview, file: nil)
        XCTAssertEqual(preview.path, copy)

        var response = AppletResponse()
        response.path = copy
        response.sourcePath = copy
        response.items = [AppletItem(path: copy, title: "Game", runtime: "html")]
        received.answer(&response)
        XCTAssertEqual(response.path, source)
        XCTAssertEqual(response.sourcePath, source)
        XCTAssertEqual(response.items?.first?.path, source)
    }

    func testANoodletSentForNobodyOrWithoutItsPathIsRefused() throws {
        let received = ReceivedNoodlets(folder: root.appendingPathComponent("Bots"))
        var local = AppletRequest(.open)
        local.path = source
        XCTAssertThrowsError(try received.take(&local, file: try archive("one")))
        var unnamed = AppletRequest(.open)
        unnamed.owner = bot
        XCTAssertThrowsError(try received.take(&unnamed, file: try archive("one")))
        var relative = AppletRequest(.open)
        relative.owner = bot
        relative.path = "Game.noodlet"
        XCTAssertThrowsError(try received.take(&relative, file: try archive("one")))
    }
}
