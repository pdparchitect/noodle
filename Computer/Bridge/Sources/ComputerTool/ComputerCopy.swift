// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2


import ComputerBridge
import Foundation

/// What `ncomputer cp` moves: a file between this machine and one computer, named on its side as
/// `<computer>:<full path>`, the computer by its name or its ID. A Windows path may be written as Windows writes it.
public struct ComputerCopy: Equatable, Sendable {
    /// A path in a computer as transfers write it: a Windows one written as Windows writes it, `C:\\Users\\agent` or
    /// `C:/Users/agent`, becomes `/C/Users/agent`; any other stays as it is.
    public static func guestPath(_ written: String) -> String {
        let characters = Array(written)
        guard characters.count >= 3, characters[0].isLetter, characters[0].isASCII, characters[1] == ":",
              characters[2] == "\\" || characters[2] == "/" else { return written }
        return "/" + String(characters[0]).uppercased() + "/" + String(characters[3...]).replacingOccurrences(of: "\\", with: "/")
    }

    public enum Direction: Sendable { case up, down }
    public var direction: Direction
    public var local: String
    public var computer: String
    public var path: String

    public init(direction: Direction, local: String, computer: String, path: String) {
        self.direction = direction; self.local = local; self.computer = computer; self.path = path
    }

    public init(_ from: String, _ to: String) throws {
        switch (Self.remote(from), Self.remote(to)) {
        case (nil, let end?): self.init(direction: .up, local: from, computer: end.computer, path: end.path)
        case (let end?, nil): self.init(direction: .down, local: to, computer: end.computer, path: end.path)
        case (_?, _?): throw ComputerBridgeError("Copy between this machine and one computer.")
        case (nil, nil): throw ComputerBridgeError("Name the computer on one side, as Build box:file, Build box:~/file or Build box:/full/path.")
        }
    }

    /// A computer's side, as scp writes a host's: a name without slashes, a colon, then a full path, one in the computer's
/// home (`~/…`, or no leading slash, or nothing for the home itself), or a Windows drive's (`C:\…`, `C:/…`),
    /// which becomes the `/C/…` form computers take.
    private static func remote(_ argument: String) -> (computer: String, path: String)? {
        guard let colon = argument.firstIndex(of: ":") else { return nil }
        let name = String(argument[..<colon]), rest = String(argument[argument.index(after: colon)...])
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let path = guestPath(rest)
        if path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") { return (name, path) }
        // As with scp: the name alone is the home, and a path without a leading slash is in it.
        return (name, rest.isEmpty ? "~" : "~/" + rest)
    }
}
