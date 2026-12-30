// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

/// Bots and groups packed in one bundle to move to another Mac, Hub or Server, each under its own ID: a bot with its own
/// files and its own conversation, a group with its messages and attachments. A bot's harness's logins, sessions and
/// caches stay behind, as do a group's folders on this machine and what Noodle writes again where they land.
public enum NoodleExport {
    public static let fileExtension = "noodleexport"

    /// What a bundle says of itself.
    public struct Manifest: Codable, Equatable, Sendable {
        public static let currentVersion = 1
        public var version: Int
        public var bots: [Bot]
        public var groups: [Group]
        public var exportedAt: Date

        public struct Bot: Codable, Equatable, Sendable {
            public var id: UUID
            public var name: String
            /// The bot's own conversation, which goes with it.
            public var conversationID: UUID?
        }

        public struct Group: Codable, Equatable, Sendable {
            public var id: UUID
            public var name: String
        }
    }

    /// What an import brought.
    public struct Contents: Equatable, Sendable {
        public var bots: [AgentRecord]
        public var groups: [BotConversation]

        public init(bots: [AgentRecord], groups: [BotConversation]) {
            self.bots = bots
            self.groups = groups
        }

        /// What came, as the apps and noodlectl say it: "Theo and Diego, with the group CBK Dev".
        public var summary: String {
            let bots = Self.list(bots.map(\.displayName)), groups = groups.map(\.displayName)
            guard !groups.isEmpty else { return bots }
            return "\(bots), with \(groups.count == 1 ? "the group" : "the groups") \(Self.list(groups))"
        }

        private static func list(_ names: [String]) -> String {
            names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    /// The groups an export can take: not archived, not a copy another device keeps, and every bot in it among
    /// `movable`, the bots that can go.
    public static func groups(in conversations: [BotConversation], movable: Set<UUID>) -> [BotConversation] {
        conversations.filter { $0.kind == .group && $0.archivedAt == nil && $0.keptOn == nil && Set($0.participantIDs).isSubset(of: movable) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static let manifestName = "export.json"
    static let botsFolder = "bots"
    static let groupsFolder = "groups"
    static let agentFolder = "agent"
    static let conversationFolder = "conversation"

    /// Paths in a bot's folder that stay behind: the runtime's state, the harness's home and scratch files, what its
    /// person shared privately and it has open, the bridges and locks of a running bot, and the instructions Noodle
    /// writes again.
    static func staysBehind(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == ".DS_Store" || name.hasSuffix(".lock") { return true }
        return ["runtime", "skills.sha256", "workspace/AGENTS.md", "workspace/CLAUDE.md", "workspace/.agents",
                "workspace/.noodle/home", "workspace/.noodle/tmp", "workspace/" + ShareFiles.path, "workspace/.noodle/messenger-bridge",
                "workspace/.noodle/tool-bridge"].contains(path)
    }

    /// Copies `source` to `destination`, leaving out what `skip` names by its path below `source`.
    static func copy(_ source: URL, to destination: URL, skipping skip: (String) -> Bool = { _ in false }) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in try files.contentsOfDirectory(atPath: source.path) {
            try copy(name, from: source, to: destination, skipping: skip)
        }
    }

    private static func copy(_ path: String, from source: URL, to destination: URL, skipping skip: (String) -> Bool) throws {
        guard !skip(path) else { return }
        let files = FileManager.default
        let from = source.appendingPathComponent(path), to = destination.appendingPathComponent(path)
        let values = try from.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isDirectory == true, values.isSymbolicLink != true {
            try files.createDirectory(at: to, withIntermediateDirectories: true)
            for name in try files.contentsOfDirectory(atPath: from.path) {
                try copy(path + "/" + name, from: source, to: destination, skipping: skip)
            }
        } else {
            try files.copyItem(at: from, to: to)
        }
    }

    static func folder(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// The longest name a bundle takes, in bytes of UTF-8, before " 2" and the extension: well inside the 255 that
    /// the Mac, Linux and Windows each allow in a file name, with room left for the folder in Windows' paths.
    static let fileNameLimit = 120

    /// `name` as a bundle's file name, without the extension, the same everywhere so an export made on one machine
    /// can be saved and moved to any other: what Windows does not allow in a file name (`\ / : * ? " < > |` and
    /// control characters) becomes a hyphen between two words, as in "A-B", and a space anywhere else, as in
    /// "Research Q4"; dots and spaces at either end go; a name Windows keeps for a device, such as CON or com1, even
    /// with an extension after it, takes an underscore; a long one is cut short; and one with nothing left is "Export".
    public static func safeFileName(_ name: String) -> String {
        let forbidden: Set<Unicode.Scalar> = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]
        var cleaned = ""
        var skipped = false
        for character in name {
            let scalars = character.unicodeScalars
            if scalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                cleaned.append(" ")
                skipped = false
            } else if scalars.contains(where: { forbidden.contains($0) }) {
                skipped = true
            } else {
                if skipped {
                    let joinsWords = !(cleaned.last?.isWhitespace ?? true) && !character.isWhitespace
                    cleaned.append(joinsWords ? "-" : " ")
                    skipped = false
                }
                cleaned.append(character)
            }
        }
        var text = Substring(cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        func trim() {
            while let first = text.first, first == "." || first == " " { text = text.dropFirst() }
            while let last = text.last, last == "." || last == " " { text = text.dropLast() }
        }
        trim()
        var bytes = 0
        var end = text.startIndex
        while end < text.endIndex, bytes + text[end].utf8.count <= fileNameLimit {
            bytes += text[end].utf8.count
            end = text.index(after: end)
        }
        text = text[..<end]
        trim()
        guard !text.isEmpty else { return "Export" }
        // Windows takes "con.backup" for the device CON too, so the part before the first dot is what counts.
        var device = text.prefix { $0 != "." }
        while device.last == " " { device = device.dropLast() }
        let numbered = ["COM", "LPT"].flatMap { prefix in "0123456789\u{B9}\u{B2}\u{B3}".map { prefix + String($0) } }
        guard (["CON", "PRN", "AUX", "NUL"] + numbered).contains(device.uppercased()) else { return String(text) }
        return String(text[..<device.endIndex]) + "_" + String(text[device.endIndex...])
    }
}

public struct NoodleExportError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension WorkspaceRepository {
    /// Packs `bots` and `groups`, with every bot in those groups, into `folder` as one bundle, and returns where. It is
    /// named after the one group or bot it holds, or after the app when it holds more, made safe as a file name on
    /// every platform by `NoodleExport.safeFileName`. Everything stays here.
    public func export(bots: [UUID], groups: [UUID], into folder: URL, now: Date = Date()) throws -> URL {
        let agents = try loadAgents(), conversations = try loadConversations()
        let chosenGroups = try groups.map { id in
            guard let group = conversations.first(where: { $0.id == id && $0.kind == .group }) else { throw WorkspaceError.missingConversation(id) }
            return group
        }
        var botIDs: [UUID] = []
        for id in bots + chosenGroups.flatMap(\.participantIDs) where !botIDs.contains(id) { botIDs.append(id) }
        let chosenBots = try botIDs.map { id in
            guard let agent = agents.first(where: { $0.id == id }) else { throw WorkspaceError.missingAgent(id) }
            return agent
        }
        guard !chosenBots.isEmpty else { throw NoodleExportError("Choose something to export.") }

        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = NoodleExport.safeFileName(chosenGroups.count == 1 ? chosenGroups[0].displayName
            : chosenGroups.isEmpty && chosenBots.count == 1 ? chosenBots[0].displayName : "\(ProductIdentity.current.name) Export")
        var bundle = folder.appendingPathComponent("\(name).\(NoodleExport.fileExtension)")
        var copy = 2
        while files.fileExists(atPath: bundle.path) {
            bundle = folder.appendingPathComponent("\(name) \(copy).\(NoodleExport.fileExtension)")
            copy += 1
        }
        // Packed beside where it lands, so a bundle half written never takes its name.
        let staging = folder.appendingPathComponent(".\(UUID().uuidString).\(NoodleExport.fileExtension)")
        do {
            var manifest = NoodleExport.Manifest(version: NoodleExport.Manifest.currentVersion, bots: [], groups: [], exportedAt: now)
            for agent in chosenBots {
                let packed = staging.appendingPathComponent(NoodleExport.botsFolder).appendingPathComponent(NoodleExport.folder(agent.id))
                try NoodleExport.copy(storage(for: agent.id).package, to: packed.appendingPathComponent(NoodleExport.agentFolder),
                                      skipping: NoodleExport.staysBehind)
                let conversation = conversations.first { $0.kind == .direct && $0.participantIDs == [agent.id] && $0.guest == nil }
                if let conversation {
                    try NoodleExport.copy(conversationDirectory(id: conversation.id),
                                          to: packed.appendingPathComponent(NoodleExport.conversationFolder)) { $0.hasSuffix(".lock") }
                }
                manifest.bots.append(.init(id: agent.id, name: agent.displayName, conversationID: conversation?.id))
            }
            for group in chosenGroups {
                let packed = staging.appendingPathComponent(NoodleExport.groupsFolder).appendingPathComponent(NoodleExport.folder(group.id))
                try NoodleExport.copy(conversationDirectory(id: group.id), to: packed) { $0.hasSuffix(".lock") }
                // Its folders are this machine's, and a copy kept for a device stays with that device.
                var record = group
                record.folders = nil
                record.keptOn = nil
                try write(record, to: packed.appendingPathComponent("conversation.json"))
                manifest.groups.append(.init(id: group.id, name: group.displayName))
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: staging.appendingPathComponent(NoodleExport.manifestName))
            try files.moveItem(at: staging, to: bundle)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
        return bundle
    }

    /// Unpacks an export here, each bot and group under its own ID, and writes the bots' instructions for this place.
    /// When any of it is here already, nothing is unpacked, so nothing is overwritten.
    public func importExport(from bundle: URL) throws -> NoodleExport.Contents {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: NoodleExport.Manifest
        do {
            manifest = try decoder.decode(NoodleExport.Manifest.self, from: Data(contentsOf: bundle.appendingPathComponent(NoodleExport.manifestName)))
        } catch {
            throw NoodleExportError("\(bundle.lastPathComponent) is not a \(ProductIdentity.current.name) export.")
        }
        guard manifest.version == NoodleExport.Manifest.currentVersion else {
            throw NoodleExportError("\(bundle.lastPathComponent) was made by a newer version; update first.")
        }
        let files = FileManager.default
        try prepare()
        var moves: [(from: URL, to: URL)] = []
        for bot in manifest.bots {
            let packed = bundle.appendingPathComponent(NoodleExport.botsFolder).appendingPathComponent(NoodleExport.folder(bot.id))
            let package = storage(for: bot.id).package
            guard !files.fileExists(atPath: package.path) else {
                throw NoodleExportError("\(bot.name) is here already. Delete it here first to import this.")
            }
            moves.append((packed.appendingPathComponent(NoodleExport.agentFolder), package))
            if let conversation = bot.conversationID {
                guard !files.fileExists(atPath: conversationDirectory(id: conversation).path) else {
                    throw NoodleExportError("\(bot.name)'s conversation is here already.")
                }
                moves.append((packed.appendingPathComponent(NoodleExport.conversationFolder), conversationDirectory(id: conversation)))
            }
        }
        for group in manifest.groups {
            guard !files.fileExists(atPath: conversationDirectory(id: group.id).path) else {
                throw NoodleExportError("\(group.name) is here already. Delete it here first to import this.")
            }
            moves.append((bundle.appendingPathComponent(NoodleExport.groupsFolder).appendingPathComponent(NoodleExport.folder(group.id)),
                          conversationDirectory(id: group.id)))
        }
        var done: [URL] = []
        do {
            for move in moves {
                done.append(move.to)
                try NoodleExport.copy(move.from, to: move.to)
            }
            let agents = try loadAgents(), conversations = try loadConversations()
            let bots = try manifest.bots.map { bot in
                guard let agent = agents.first(where: { $0.id == bot.id }) else { throw NoodleExportError("\(bundle.lastPathComponent) holds no \(bot.name).") }
                return agent
            }
            let groups = try manifest.groups.map { group in
                guard let record = conversations.first(where: { $0.id == group.id }) else { throw NoodleExportError("\(bundle.lastPathComponent) holds no \(group.name).") }
                return record
            }
            // After the groups, so each bot's instructions name them.
            for agent in bots { try synchronizeAgentWorkspace(agent) }
            return NoodleExport.Contents(bots: bots, groups: groups)
        } catch {
            for url in done { try? files.removeItem(at: url) }
            throw error
        }
    }

    /// Packs bots and groups moving to another machine into `folder`, and archives them here, each bot marked as moved:
    /// it runs here no more, and gives way when it shows up from there under its own ID. Brought back meanwhile, it stays.
    public func moveOut(bots: [UUID], groups: [UUID], into folder: URL, now: Date = Date()) throws -> URL {
        let bundle = try export(bots: bots, groups: groups, into: folder, now: now)
        let conversations = try loadConversations()
        var botIDs = Set(bots)
        for id in groups {
            botIDs.formUnion(conversations.first { $0.id == id }?.participantIDs ?? [])
            try setConversationArchived(true, conversationID: id, now: now)
        }
        for id in botIDs {
            _ = try setAgentArchived(true, agentID: id, now: now)
            let layout = storage(for: id)
            var configuration = try AgentConfiguration.load(from: layout)
            configuration.movedAt = now
            try configuration.save(to: layout)
        }
        return bundle
    }

    /// Whether the bot was moved out to another machine and is archived here until it shows up from there.
    public func isMovedOut(_ agentID: UUID) -> Bool {
        let layout = storage(for: agentID)
        guard AgentStorageLayout.exists(layout.configuration), let configuration = try? AgentConfiguration.load(from: layout) else { return false }
        return configuration.movedAt != nil && configuration.agent.archivedAt != nil
    }
}
