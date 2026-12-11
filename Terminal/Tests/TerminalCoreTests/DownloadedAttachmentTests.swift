#if os(macOS)
import CoreServices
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
}
