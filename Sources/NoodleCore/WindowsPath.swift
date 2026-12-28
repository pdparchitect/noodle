// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Windows)
/// Windows paths as bots and Foundation write them: C:\Users, C:/Users, or /C:/Users from a file URL.
package enum WindowsPath {
    /// Whether the path starts at a drive.
    package static func isAbsolute(_ path: String) -> Bool {
        let path = Array(normalized(path))
        return path.count >= 3 && path[0].isASCII && path[0].isLetter && path[1] == ":" && path[2] == "/"
    }

    /// Forward slashes, with no slash before the drive.
    package static func normalized(_ path: String) -> String {
        var path = path.replacingOccurrences(of: "\\", with: "/")
        let characters = Array(path)
        if characters.count >= 3, characters[0] == "/", characters[1].isLetter, characters[2] == ":" { path.removeFirst() }
        return path
    }

    /// A folder's path, normalized, without the slash a directory URL may end with.
    package static func folder(_ path: String) -> String {
        var path = normalized(path)
        while path.count > 3, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
#endif
