// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import CoreServices
#elseif os(Windows)
import WinSDK
#endif
import Foundation
import HubLink
import Testing
@testable import TerminalCore

struct DownloadedAttachmentTests {
    @Test func openAllowsDocumentsAndRefusesExecutables() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let document = directory.appendingPathComponent("notes.txt")
        try Data("Notes".utf8).write(to: document)
        #expect(try DownloadedAttachment.canOpen(document))

        let script = directory.appendingPathComponent("run.CMD")
        try Data("echo hello".utf8).write(to: script)
        #expect(try !DownloadedAttachment.canOpen(script))

        // Windows Script Host runs JavaScript on a double-click.
        let javascript = directory.appendingPathComponent("invoice.pdf.js")
        try Data("WScript.Echo(1)".utf8).write(to: javascript)
        #expect(try !DownloadedAttachment.canOpen(javascript))

        let renamed = directory.appendingPathComponent("renamed.txt")
        try Data([0x4d, 0x5a, 0x00, 0x00]).write(to: renamed)
        #expect(try !DownloadedAttachment.canOpen(renamed))
    }

    #if os(macOS)
    /// Gatekeeper checks a file macOS knows was downloaded, and names the app that saved it.
    @Test func markedFileIsQuarantinedAsDownloadedByTheApp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("run.command")
        try Data("echo hello".utf8).write(to: file)

        try DownloadedAttachment.mark(file, by: "Noodle Terminal")

        #expect(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0)
        let quarantine = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        #expect(quarantine?[kLSQuarantineAgentNameKey as String] as? String == "Noodle Terminal")
        #expect(quarantine?[kLSQuarantineTypeKey as String] as? String == kLSQuarantineTypeOtherDownload as String)
    }

    /// A file macOS has already marked, which it may refuse to mark again, is still saved.
    @Test func markingAnAlreadyQuarantinedLockedFileKeepsItsMark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("statement.pdf")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data("statement".utf8).write(to: file)
        let mark = Array("0081;6936aa00;Noodle;".utf8)
        #expect(mark.withUnsafeBytes { setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) } == 0)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)

        #expect(throws: Never.self) { try DownloadedAttachment.mark(file, by: "Noodle Terminal") }
        #expect(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0)
    }
    #endif

    #if os(Windows)
    /// Windows' Attachment Manager and SmartScreen check a file whose Zone.Identifier says it came from the internet.
    @Test func markedFileCarriesTheInternetZone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("run.cmd")
        try Data("echo hello".utf8).write(to: file)

        try DownloadedAttachment.mark(file, by: "Noodle Terminal")

        let zone = try String(contentsOf: URL(fileURLWithPath: Self.zoneStream(of: file)), encoding: .utf8)
        #expect(zone.contains("[ZoneTransfer]"))
        #expect(zone.contains("ZoneId=3"))
    }

    /// A read-only file Windows has already marked keeps its mark, and one it cannot mark is still saved.
    @Test func markingAReadOnlyFileDoesNotThrow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marked = directory.appendingPathComponent("statement.pdf"), unmarked = directory.appendingPathComponent("notes.txt")
        defer {
            for file in [marked, unmarked] { Self.setReadOnly(file, false) }
            try? FileManager.default.removeItem(at: directory)
        }
        try Data("statement".utf8).write(to: marked)
        try Data("[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=noodle\r\n".utf8).write(to: URL(fileURLWithPath: Self.zoneStream(of: marked)))
        try Data("notes".utf8).write(to: unmarked)
        for file in [marked, unmarked] { Self.setReadOnly(file, true) }
        // mark tells the two apart by whether the stream exists, not the file it belongs to.
        #expect(FileManager.default.fileExists(atPath: Self.zoneStream(of: marked)))
        #expect(!FileManager.default.fileExists(atPath: Self.zoneStream(of: unmarked)))

        #expect(throws: Never.self) { try DownloadedAttachment.mark(marked, by: "Noodle Terminal") }
        #expect(throws: Never.self) { try DownloadedAttachment.mark(unmarked, by: "Noodle Terminal") }
        let zone = try String(contentsOf: URL(fileURLWithPath: Self.zoneStream(of: marked)), encoding: .utf8)
        #expect(zone.contains("ReferrerUrl=noodle"))
    }

    private static func zoneStream(of file: URL) -> String {
        (file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path) + ":Zone.Identifier"
    }

    private static func setReadOnly(_ file: URL, _ readOnly: Bool) {
        let path = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
        _ = path.withCString(encodedAs: UTF16.self) {
            SetFileAttributesW($0, DWORD(readOnly ? FILE_ATTRIBUTE_READONLY : FILE_ATTRIBUTE_NORMAL))
        }
    }
    #endif
}
