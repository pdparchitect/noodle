import Foundation
#if os(macOS)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// Files a message carried, which a bot or another device may have sent: marked as from the internet once saved,
/// and opened only when they cannot run. Shared by Noodle Terminal and Noodle for Windows.
public enum DownloadedAttachment {
    /// `app` is named in the mark, as the one that saved the file.
    public static func mark(_ file: URL, by app: String) throws {
        #if os(macOS)
        let timestamp = String(Int(Date().timeIntervalSince1970), radix: 16)
        let value = Array("0001;\(timestamp);\(app);".utf8)
        let result = file.path.withCString { path in
            value.withUnsafeBytes { bytes in
                setxattr(path, "com.apple.quarantine", bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
            }
        }
        if result != 0 { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: file]) }
        #elseif os(Windows)
        let path = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
        let stream = URL(fileURLWithPath: path + ":Zone.Identifier")
        try Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8).write(to: stream)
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
