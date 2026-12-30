// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The library of a host that runs only bots' noodlets, such as a server: each in its bot's own
/// workspace, known once a bot has built, validated or opened it, and linked from then on.
@MainActor public final class BotLibrary: NoodletLibrary {
    public let root: URL
    public let secrets: AppletSecrets
    public let folders: [BotFolder]
    public private(set) var openedAt: [String: Date]
    private let links: NoodletRegistry
    private var openedFile: URL { root.appendingPathComponent("Opened.json") }

    public init(root: URL, folders: [BotFolder], secrets: AppletSecrets) throws {
        self.root = root
        self.folders = folders
        self.secrets = secrets
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        links = try NoodletRegistry(file: root.appendingPathComponent("NoodletLinks.json"))
        openedAt = (try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: root.appendingPathComponent("Opened.json")))) ?? [:]
    }

    public var listed: [NoodletPackage] { known.filter { openedAt[$0.key] != nil || isPresented($0.key) } }

    /// Every noodlet a bot made that it knows, outside hidden folders.
    private var known: [NoodletPackage] {
        links.packages().filter { owner(of: $0) != nil && !$0.pathComponents.contains { $0.hasPrefix(".") } }
            .compactMap { try? NoodletPackage(url: $0) }
    }

    public func package(for id: UUID) throws -> NoodletPackage {
        guard let url = links.resolve(id), owner(of: url) != nil else {
            throw AppletError("This \(AppletFormat.noun) is no longer available.")
        }
        return try NoodletPackage(url: url)
    }

    public func linkID(for package: NoodletPackage) throws -> UUID { try links.id(for: package.url) }

    public func owner(of url: URL) -> String? { BotFolder.bot(holding: url, in: folders)?.owner }

    public func botName(of url: URL) -> String? {
        struct Configuration: Decodable { let displayName: String? }
        guard let bot = BotFolder.bot(holding: url, in: folders),
              let data = try? Data(contentsOf: bot.folder.url.appendingPathComponent(bot.owner).appendingPathComponent("agent.json"))
        else { return nil }
        return (try? JSONDecoder().decode(Configuration.self, from: data))?.displayName
    }

    public func packages(madeBy bot: String) -> [NoodletPackage] {
        known.filter { owner(of: $0.url) == bot }
    }

    public func know(_ package: NoodletPackage) throws { _ = try linkID(for: package) }

    public func remember(_ package: NoodletPackage, at date: Date) {
        _ = try? linkID(for: package)
        openedAt[package.key] = date
        try? JSONEncoder().encode(openedAt).write(to: openedFile, options: .atomic)
    }

    /// Everything here is a bot's, so nothing is listed apart.
    public func markHub(_ key: String) {}

    public func isHub(_ url: URL) -> Bool { BotFolder.bot(holding: url, in: folders)?.folder.isHub == true }
}

/// Every noodlet's secrets in one file only the host's own account may read, for a host without a
/// keychain, such as a server.
public final class FileSecretStorage: AppletSecretStorage, @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()

    public init(file: URL) { self.file = file }

    public func load(_ account: String) throws -> [String: String] { try lock.withLock { try read()[account] ?? [:] } }

    public func save(_ values: [String: String], account: String) throws {
        try lock.withLock {
            var all = try read()
            all[account] = values.isEmpty ? nil : values
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partial = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
            // Made private before anything is written to it.
            guard FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw AppletError("The \(AppletFormat.noun)'s secrets could not be saved.")
            }
            do {
                try JSONEncoder().encode(all).write(to: partial)
                // rename(2) replaces the old file at once, so a reader sees one or the other.
                guard rename(partial.path, file.path) == 0 else { throw AppletError("The \(AppletFormat.noun)'s secrets could not be saved.") }
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }
    }

    public func accounts() throws -> [String] { try lock.withLock { Array(try read().keys) } }

    private func read() throws -> [String: [String: String]] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: file))
    }
}
