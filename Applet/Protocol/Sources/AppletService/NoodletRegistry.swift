// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Link identity is independent of a running session and never written into authored packages. A Mac
/// follows a moved package by its bookmark; Linux has no bookmarks, so there a link follows its path alone.
public final class NoodletRegistry {
    private struct Entry: Codable, Equatable {
        var id: UUID
        var path: String
        var bookmark: Data
    }
    private static func bookmark(_ url: URL) throws -> Data {
        #if canImport(Darwin)
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        Data()
        #endif
    }
    private let file: URL
    private var entries: [Entry]

    public init(file: URL) throws {
        self.file = file
        entries = FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file)) : []
    }

    public func id(for package: URL) throws -> UUID {
        let url = package.resolvingSymlinksInPath().standardizedFileURL
        // Check every stored path before resolving bookmarks. Resolving earlier
        // entries for each known package made library scans quadratic in costly
        // bookmark lookups, even when nothing in the library had changed.
        if let entry = entries.first(where: { $0.path == url.path }) { return entry.id }
        let index = entries.firstIndex { resolved($0) == url }
        let bookmark = try Self.bookmark(url)
        let entry = Entry(id: index.map { entries[$0].id } ?? UUID(), path: url.path, bookmark: bookmark)
        let previous = entries
        if let index { entries[index] = entry } else { entries.append(entry) }
        do { try persist() } catch { entries = previous; throw error }
        return entry.id
    }

    /// Points the link of the package at `from` to the one at `to`, so links already shared open it.
    public func move(_ from: URL, to: URL) throws {
        let old = from.resolvingSymlinksInPath().standardizedFileURL.path
        guard let index = entries.firstIndex(where: { $0.path == old }) else { return }
        let url = to.resolvingSymlinksInPath().standardizedFileURL
        let previous = entries
        entries[index] = Entry(id: entries[index].id, path: url.path,
                               bookmark: try Self.bookmark(url))
        do { try persist() } catch { entries = previous; throw error }
    }

    /// Every linked package where it is now: its stored path while that exists, else where its
    /// bookmark leads, in which case the link follows it there. A package found nowhere is forgotten, unless it is `away`.
    public func packages() -> [URL] {
        let previous = entries
        var found: [URL] = []
        entries = entries.filter { entry in
            guard FileManager.default.fileExists(atPath: entry.path) else { return false }
            found.append(URL(fileURLWithPath: entry.path))
            return true
        } + entries.compactMap { entry -> Entry? in
            guard !FileManager.default.fileExists(atPath: entry.path) else { return nil }
            guard let url = resolved(entry), let bookmark = try? Self.bookmark(url) else { return Self.isAway(entry) ? entry : nil }
            found.append(url)
            return Entry(id: entry.id, path: url.path, bookmark: bookmark)
        }
        if entries != previous { try? persist() }
        return found
    }

    /// Where the packages on drives that are not connected now were, and will be once they are.
    public var away: [URL] { entries.filter(Self.isAway).map { URL(fileURLWithPath: $0.path) } }
    /// Whether the package is on a drive that is not connected now.
    public func isAway(_ id: UUID) -> Bool { entries.contains { $0.id == id && Self.isAway($0) } }
    private static func isAway(_ entry: Entry) -> Bool {
        let parts = URL(fileURLWithPath: entry.path).pathComponents
        return parts.count > 3 && parts[1] == "Volumes" && !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
    }

    /// Forgets the link of the package at `package`; links already shared to it stop opening it.
    public func forget(_ package: URL) throws {
        let path = package.resolvingSymlinksInPath().standardizedFileURL.path
        guard entries.contains(where: { $0.path == path }) else { return }
        let previous = entries
        entries.removeAll { $0.path == path }
        do { try persist() } catch { entries = previous; throw error }
    }

    public func resolve(_ id: UUID) -> URL? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        return resolved(entry)
    }

    private func resolved(_ entry: Entry) -> URL? {
        #if canImport(Darwin)
        var stale = false
        let bookmarked = try? URL(resolvingBookmarkData: entry.bookmark,
            options: [.withoutUI], bookmarkDataIsStale: &stale)
        #else
        let bookmarked: URL? = nil
        #endif
        for candidate in [bookmarked, URL(fileURLWithPath: entry.path)].compactMap({ $0 }) {
            let url = candidate.resolvingSymlinksInPath().standardizedFileURL
            if !url.pathComponents.contains(".Trash"), !url.pathComponents.contains(".Trashes"),
               (try? url.checkResourceIsReachable()) == true { return url }
        }
        return nil
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}
