// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if os(macOS)
import CoreServices
import Darwin
import os
#elseif os(Windows)
import WinSDK
#endif

/// Files a message carried, which a bot or another device may have sent: marked as from the internet once saved,
/// and opened only when they cannot run. Shared by Noodle Terminal and Noodle for Windows.
public enum DownloadedAttachment {
    /// `app` is named in the mark, as the one that saved the file. On a Mac, Gatekeeper then checks the file before
    /// it runs. A file macOS has already marked keeps its mark, and one that cannot be marked is still saved, with
    /// the failure logged: it is still refused when it could run. On Windows the mark is the Zone.Identifier stream,
    /// and a failure goes to the debugger output, so it does not disturb the Terminal's screen.
    public static func mark(_ file: URL, by app: String) throws {
        #if os(macOS)
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: app,
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        var marked = file
        do {
            try marked.setResourceValues(values)
        } catch {
            // In the App Sandbox macOS quarantines every file the app writes, and may refuse a second mark.
            guard getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) <= 0 else { return }
            let failure = error as NSError, name = file.lastPathComponent
            let log = Logger(subsystem: "com.pdparchitect.noodle", category: "Downloads")
            log.error("Could not mark \(name) as downloaded: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
        }
        #elseif os(Windows)
        let path = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
        let stream = path + ":Zone.Identifier"
        do {
            try Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8).write(to: URL(fileURLWithPath: stream))
        } catch {
            // A read-only file, or a volume without alternate data streams such as FAT32, cannot take the mark. One
            // Windows has already marked keeps its mark; either way the file is still saved.
            guard !FileManager.default.fileExists(atPath: stream) else { return }
            let failure = error as NSError, name = file.lastPathComponent
            "Noodle: could not mark \(name) as downloaded: \(failure.domain) \(failure.code)\n"
                .withCString(encodedAs: UTF16.self) { OutputDebugStringW($0) }
        }
        #endif
    }

    /// Kinds of file that run, or hand themselves to something that does, when opened: on any platform, so a file
    /// saved on one and opened on another is refused too.
    static let blockedExtensions: Set<String> = [
        "app", "application", "appref-ms", "bat", "chm", "cmd", "com", "command", "cpl", "desktop", "dll", "exe",
        "hta", "inf", "jar", "js", "jse", "lnk", "msc", "msi", "msp", "pif", "pkg", "ps1", "psm1", "reg", "scf",
        "scr", "settingcontent-ms", "sh", "terminal", "url", "vb", "vbe", "vbs", "workflow", "ws", "wsc", "wsf", "wsh",
    ]

    public static func canOpen(_ file: URL) throws -> Bool {
        let trimmed = file.lastPathComponent.reversed().drop(while: { $0 == "." || $0 == " " })
        let name = String(trimmed.reversed()).lowercased()
        if let dot = name.lastIndex(of: ".") {
            if blockedExtensions.contains(String(name[name.index(after: dot)...])) { return false }
            #if os(Windows)
            // Windows' own list of types that are unsafe to open, which also covers what installed apps registered.
            if String(name[dot...]).withCString(encodedAs: UTF16.self, { AssocIsDangerous($0) }) { return false }
            #endif
        }
        #if !os(Windows)
        guard !FileManager.default.isExecutableFile(atPath: file.path) else { return false }
        #endif
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let prefix = Array(try handle.read(upToCount: 4) ?? Data())
        let signatures: [[UInt8]] = [
            [0x4d, 0x5a], [0x23, 0x21], [0x7f, 0x45, 0x4c, 0x46],
            [0xfe, 0xed, 0xfa, 0xce], [0xce, 0xfa, 0xed, 0xfe],
            [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe],
            [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca],
            [0xca, 0xfe, 0xba, 0xbf], [0xbf, 0xba, 0xfe, 0xca],
        ]
        return !signatures.contains { prefix.starts(with: $0) }
    }
}
