// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The noodlets a host knows and whose each is, which it keeps where it keeps files.
@MainActor public protocol NoodletLibrary: AnyObject {
    /// Where sessions keep their logs, records, data, captures, thumbnails, archives and locks.
    var root: URL { get }
    var secrets: AppletSecrets { get }
    /// Every noodlet it lists, for a caller acting for its own person: those a bot presented or a person opened.
    var listed: [NoodletPackage] { get }
    /// The package a link names.
    func package(for id: UUID) throws -> NoodletPackage
    /// The link that opens `package`, made the first time it is asked for.
    func linkID(for package: NoodletPackage) throws -> UUID
    /// The bot whose workspace holds `url`; nil for anything else.
    func owner(of url: URL) -> String?
    /// The bot's own name, as its settings give it.
    func botName(of url: URL) -> String?
    /// The noodlets it knows that `bot` made, listed or not.
    func packages(madeBy bot: String) -> [NoodletPackage]
    /// Notes a noodlet a bot builds, validates or opens, so its data is kept.
    func know(_ package: NoodletPackage) throws
    /// Lists a noodlet a person opened, and when.
    func remember(_ package: NoodletPackage, at date: Date)
    /// Notes a noodlet Noodle Hub's bots made or opened.
    func markHub(_ key: String)
    /// Whether `url` is in the workspace of one of Noodle Hub's bots.
    func isHub(_ url: URL) -> Bool
    /// When a person last opened each noodlet, by package key.
    var openedAt: [String: Date] { get }
    /// The noodlets kept out of the person's lists, and those Noodle Hub's bots made or opened, by package key. A host
    /// that keeps no such list has none.
    var hidden: [String] { get }
    var hub: [String] { get }
}

extension NoodletLibrary {
    /// Whether a bot presented the noodlet, which leaves its picture.
    public func isPresented(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("Thumbnails/\(key).png").path)
    }
    public var hidden: [String] { [] }
    public var hub: [String] { [] }
}

/// Where Noodle, Noodle Hub or a server keeps its bots, each bot's own work in `<bot id>/workspace`.
/// Noodlets bots make there are theirs.
public struct BotFolder: Equatable, Sendable {
    public let url: URL
    /// Noodle Hub's bots, whose noodlets are listed under Hub, apart from this Mac's own.
    public let isHub: Bool

    public init(url: URL, isHub: Bool) {
        self.url = url
        self.isHub = isHub
    }

    /// The folder of `folders` whose bot's workspace holds `url`, and that bot, by the name of its folder.
    public static func bot(holding url: URL, in folders: [BotFolder]) -> (folder: BotFolder, owner: String)? {
        let parts = canonical(url).pathComponents
        for folder in folders {
            let base = canonical(folder.url).pathComponents
            guard parts.count > base.count + 2, Array(parts.prefix(base.count)) == base,
                  parts[base.count + 1] == "workspace"
            else { continue }
            return (folder, parts[base.count])
        }
        return nil
    }

    static func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }
}
