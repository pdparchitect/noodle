// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat

/// An update is built beside the installed copies. Only complete, checked units survive a restart.
/// Their folder is private to the pairing, noodlet and verified index, independent of the grant.
public struct NoodletUpdate: Sendable {
    private struct Source: Sendable {
        let path: String
        let offset: Int
    }

    public let index: NoodletIndex
    public let usedSavedIndex: Bool
    private let previous: URL
    private let parts: URL
    private var files: [String: String] = [:]
    private var sources: [String: Source] = [:]
    public private(set) var missing: [NoodletIndex.Part] = []
    public var bytes: Int { missing.reduce(0) { $0 + $1.byteCount } }

    public init(index: NoodletIndex, previous: URL, parts: URL) throws {
        self.index = index
        self.previous = previous
        self.parts = parts
        let fm = FileManager.default
        try fm.createDirectory(at: parts, withIntermediateDirectories: true)
        let old: [NoodletIndex.File]
        if let saved = Self.savedIndex(for: previous) {
            usedSavedIndex = true
            old = saved.files
        } else {
            usedSavedIndex = false
            old = try Self.names(in: previous).compactMap { path in
                try Task.checkCancellation()
                return try? NoodletIndex.file(path, in: previous)
            }
        }
        for file in old {
            files[file.sha256] = file.path
            var offset = 0
            for part in file.units {
                sources[part.sha256] = Source(path: file.path, offset: offset)
                offset += part.byteCount
            }
        }
        var seen = Set<String>()
        for file in index.files where files[file.sha256] == nil {
            for part in file.units where sources[part.sha256] == nil && seen.insert(part.sha256).inserted {
                try Task.checkCancellation()
                if (try? unit(part)) == nil { missing.append(part) }
            }
        }
    }

    /// Keep the checked local file list outside the package, so it neither changes the
    /// revision nor becomes a resource visible to the page.
    public static func indexURL(for package: URL) -> URL {
        package.deletingLastPathComponent().appendingPathComponent(".index-" + package.lastPathComponent)
    }

    public static let indexLimit = 16 << 20

    public static func saveIndex(_ index: NoodletIndex, for package: URL) throws {
        guard package.lastPathComponent == index.revision else { throw damaged }
        let data = try index.encoded()
        guard data.count <= indexLimit else { return }
        let size = index.files.reduce(0) { $0 + $1.byteCount }
        let header = Data("\(size) \(NoodletIndex.sha256(data))\n".utf8)
        try (header + data).write(to: indexURL(for: package), options: .atomic)
    }

    public static func savedIndex(for package: URL) -> NoodletIndex? {
        guard let file = try? NoodletPath.open(indexURL(for: package).lastPathComponent, in: package.deletingLastPathComponent())
        else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: indexLimit + 128),
              let end = bytes.firstIndex(of: 10), end < 128 else { return nil }
        let header = String(decoding: bytes[..<end], as: UTF8.self).split(separator: " ")
        guard header.count == 2, let size = Int(header[0]) else { return nil }
        return try? NoodletIndex.verified(Data(bytes.dropFirst(end + 1)), digest: String(header[1]),
                                          revision: package.lastPathComponent, byteCount: size)
    }

    public func save(_ data: Data, for part: NoodletIndex.Part) throws {
        guard data.count == part.byteCount, NoodletIndex.sha256(data) == part.sha256 else { throw Self.damaged }
        try data.write(to: NoodletPath.child(part.sha256, in: parts), options: .atomic)
    }

    private func unit(_ part: NoodletIndex.Part) throws -> Data {
        let local = sources[part.sha256]
        let input = try NoodletPath.open(local?.path ?? part.sha256, in: local == nil ? parts : previous)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(local?.offset ?? 0))
        guard let bytes = try input.read(upToCount: part.byteCount), bytes.count == part.byteCount,
              NoodletIndex.sha256(bytes) == part.sha256 else { throw Self.damaged }
        return bytes
    }

    /// The caller provides an empty temporary directory. Clones share blocks on APFS, never
    /// mutable file identities with the running version.
    @discardableResult public func assemble(in folder: URL) throws -> NoodletIndex {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for file in index.files {
            try Task.checkCancellation()
            let target = try NoodletPath.child(file.path, in: folder)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: target.path) else { throw Self.damaged }
            if let path = files[file.sha256] {
                let source = try NoodletPath.child(path, in: previous)
                if clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                    try fm.copyItem(at: source, to: target)
                }
            } else {
                guard fm.createFile(atPath: target.path, contents: nil) else { throw Self.damaged }
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                for part in file.units {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: unit(part))
                }
                try handle.close()
            }
        }
        return try Self.verify(folder, revision: index.revision)
    }

    /// Hash the files actually written, including cloned files. Check the launch manifest and
    /// entry point before publishing the directory, for archives as well as partial updates.
    @discardableResult public static func verify(_ folder: URL, revision: String) throws -> NoodletIndex {
        let files = try names(in: folder).map { try NoodletIndex.file($0, in: folder) }
        let checked = NoodletIndex(files: files)
        guard checked.revision == revision,
              let metadata = files.first(where: { $0.path == "noodlet.json" }), metadata.byteCount <= 65_536 else { throw damaged }
        let input = try NoodletPath.open(metadata.path, in: folder)
        defer { try? input.close() }
        let manifest = try JSONDecoder().decode(NoodletManifest.self, from: input.readToEnd() ?? Data())
        try manifest.validate()
        guard files.contains(where: { $0.path == manifest.entry }) else { throw damaged }
        return checked
    }

    private static let damaged = AppletError("The noodlet arrived damaged.")

    private static func names(in folder: URL) throws -> [String] {
        let root = folder.standardizedFileURL.path + "/"
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var failed = false
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                            errorHandler: { _, _ in failed = true; return false }) else { throw damaged }
        var paths: [String] = []
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { throw damaged }
            guard values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(root) else { throw damaged }
            paths.append(String(path.dropFirst(root.count)))
        }
        guard !failed else { throw damaged }
        return paths.sorted()
    }
}
