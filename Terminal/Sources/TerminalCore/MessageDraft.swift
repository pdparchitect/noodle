// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink

/// Each item takes one step of the cursor. A filename, including any spaces, is never part of the message text.
package enum DraftItem {
    case letter(Character)
    case attachment(HubDraftFile, label: String)

    package var character: Character? {
        if case .letter(let value) = self { return value }
        return nil
    }

    package var file: HubDraftFile? {
        if case .attachment(let value, _) = self { return value }
        return nil
    }

    package static func chip(_ file: HubDraftFile) throws -> Self {
        let size = try check(file.url)
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        return .attachment(file, label: "📎 \(file.url.lastPathComponent) · \(formatted)")
    }

    /// Recheck when sending as the file may have changed since the drop. The Hub applies its own upload limit.
    @discardableResult package static func check(_ url: URL) throws -> Int {
        var file = url
        file.removeAllCachedResourceValues()
        let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        if values.isDirectory == true { throw LinkError("Drop files instead of folders.") }
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
            throw LinkError("Choose a regular file instead of a link or device.")
        }
        return size
    }

    /// A drop and a paste are indistinguishable. Keep the whole paste as text unless every word names a file.
    package static func dropped(_ text: String) throws -> [Self]? {
        guard let paths = paths(in: text) else { return nil }
        var files: [HubDraftFile] = []
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            files.append(HubDraftFile(url))
        }
        return try files.map(chip)
    }

    /// Accept shell quoting, including adjacent quoted and unquoted fragments, without running a shell.
    /// Backslashes inside quotes and in Windows drive paths are literal separators.
    static func paths(in text: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String]? {
        guard !text.utf8.contains(0) else { return nil }
        var result: [String] = []
        var word = "", quote: Character?, escaped = false, started = false
        func finish() -> Bool {
            guard started else { return true }
            guard !word.isEmpty else { return false }
            if word.lowercased().hasPrefix("file://") {
                guard let parts = URLComponents(string: word), parts.user == nil, parts.password == nil,
                      parts.port == nil, parts.query == nil, parts.fragment == nil,
                      ["", "localhost"].contains(parts.host?.lowercased() ?? ""),
                      parts.path.hasPrefix("/"), !parts.path.hasPrefix("//"), !parts.percentEncodedPath.contains("%00"),
                      let url = parts.url else { return false }
                word = url.path
            } else if word == "~" || word.hasPrefix("~/") {
                word = (home.hasSuffix("/") ? String(home.dropLast()) : home) + word.dropFirst()
            }
            #if os(Windows)
            // Do not probe remote shares or device names in pasted text.
            if word.hasPrefix("\\\\") || word.hasPrefix("//") { return false }
            #endif
            result.append(word)
            word = ""
            started = false
            return true
        }
        for c in text {
            if escaped {
                word.append(c)
                escaped = false
            } else if let delimiter = quote {
                if c == delimiter { quote = nil } else { word.append(c) }
            } else if c.isWhitespace {
                guard finish() else { return nil }
            } else {
                started = true
                if c == "'" || c == "\"" { quote = c }
                else if c == "\\", !word.prefix(2).hasSuffix(":") { escaped = true }
                else { word.append(c) }
            }
        }
        guard quote == nil, !escaped, finish(), !result.isEmpty else { return nil }
        return result
    }
}

extension Array where Element == DraftItem {
    /// Keep the insertion point in the text when a recipient change releases the attached files.
    package mutating func removeAttachments(cursor: inout Int) {
        cursor = prefix(cursor).count { $0.character != nil }
        removeAll { $0.file != nil }
    }
}
