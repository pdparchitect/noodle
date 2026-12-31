// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import Testing
@testable import TerminalCore

struct MessageDraftTests {
    @Test func terminalDropFormats() {
        #expect(DraftItem.paths(in: #"/tmp/one\ file.pdf /tmp/\(draft\)\ &\ \$3.txt "#) == ["/tmp/one file.pdf", "/tmp/(draft) & $3.txt"])
        #expect(DraftItem.paths(in: #""C:\My Files\a.txt" "D:\two\notes.md""#) == [#"C:\My Files\a.txt"#, #"D:\two\notes.md"#])
        #expect(DraftItem.paths(in: #"C:\Files\a.txt"#) == [#"C:\Files\a.txt"#])
        #expect(DraftItem.paths(in: #"'/tmp/it's safe' /tmp/a"#) == nil)
        #expect(DraftItem.paths(in: #"'/tmp/it'\''s safe' '/tmp/$HOME'"#) == ["/tmp/it's safe", "/tmp/$HOME"])
        #expect(DraftItem.paths(in: "file:///tmp/a%20b%23c%25.png\r\nfile://localhost/tmp/hi+1\n") == ["/tmp/a b#c%.png", "/tmp/hi+1"])
        #expect(DraftItem.paths(in: "~/a ~/b", home: "/home/user/") == ["/home/user/a", "/home/user/b"])
    }

    @Test func invalidOrRemotePathsStayText() {
        for text in ["", "   ", "''", "/tmp/trailing\\", "'/broken", "/tmp/a\0x", "file://server/a", "file:///a%00b",
                     "file:////server/a", "file:///tmp/name?query=1", "file:///tmp/notes#foo"] {
            #expect(DraftItem.paths(in: text) == nil)
        }
    }

    @Test func dropIsAllOrNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("one space.txt"), second = folder.appendingPathComponent("二.txt")
        try Data("A".utf8).write(to: first)
        try Data("B".utf8).write(to: second)
        let paste = first.absoluteString + " " + second.absoluteString
        let chips = try #require(try DraftItem.dropped(paste))
        #expect(chips.compactMap(\.file?.url).map(\.lastPathComponent) == ["one space.txt", "二.txt"])
        #expect(chips.compactMap(\.character).isEmpty)
        #expect(try DraftItem.dropped("See " + paste) == nil)
        #expect(try DraftItem.dropped(paste + " " + folder.appendingPathComponent("missing.txt").absoluteString) == nil)
        #expect(throws: (any Error).self) { _ = try DraftItem.dropped(paste + " " + folder.absoluteString) }
        #if !os(Windows)
        let link = folder.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        #expect(throws: (any Error).self) { _ = try DraftItem.dropped(link.absoluteString) }
        #endif
        #expect(throws: (any Error).self) { try DraftItem.check(folder) }
    }

    @Test func sendingScriptsDoesNotOpenThem() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).sh")
        defer { try? FileManager.default.removeItem(at: script) }
        let data = Data("#!/bin/sh\n".utf8)
        try data.write(to: script)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        #endif
        let items = try #require(try DraftItem.dropped(script.absoluteString))
        #expect(items.compactMap(\.file?.url) == [script])
        #expect(try DraftItem.check(script) == data.count)
        #expect(try !DownloadedAttachment.canOpen(script))
    }

    @Test func changingConversationKeepsTextAndInsertionPointButReleasesPictures() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = Data(AvatarDrawing.png(AvatarDrawing.picture(colours: [1], dimmed: false, scale: 1)))
        var draft = try [DraftItem.letter("a"), .chip(HubDraftFile(png: png, in: folder)), .letter("b")]
        let temporary = try #require(draft[1].file?.url)
        let original = folder.appendingPathComponent("original.png")
        try png.write(to: original)
        draft.append(try .chip(HubDraftFile(original)))
        var cursor = 2
        draft.removeAttachments(cursor: &cursor)
        #expect(cursor == 1)
        #expect(draft.count == 2)
        #expect(String(draft.compactMap(\.character)) == "ab")
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(try Data(contentsOf: original) == png)
    }

    @Test func removingAnImageChipDeletesOnlyItsTemporaryFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = Data(AvatarDrawing.png(AvatarDrawing.picture(colours: [1], dimmed: false, scale: 1)))
        var draft = try [DraftItem.letter("a"), .chip(HubDraftFile(png: png, in: folder)), .letter("b")]
        let url = try #require(draft[1].file?.url)
        #expect(try Data(contentsOf: url) == png)
        draft.remove(at: 1)
        #expect(String(draft.compactMap(\.character)) == "ab")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
