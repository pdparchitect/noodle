import Foundation

/// A bot packed to move to another Mac, Hub or Server: its own files and its own conversation, under its own ID.
/// Its harness's logins, sessions and caches stay behind, as does what Noodle writes again where it lands.
public enum BotBundle {
    public static let fileExtension = "noodlebot"

    /// What a bundle says of itself.
    public struct Manifest: Codable, Equatable, Sendable {
        public static let currentVersion = 1
        public var version: Int
        public var agentID: UUID
        public var name: String
        /// The bot's own conversation, which goes with it.
        public var conversationID: UUID?
        public var exportedAt: Date
    }

    static let manifestName = "bot.json"
    static let agentFolder = "agent"
    static let conversationFolder = "conversation"

    /// Paths in a bot's folder that stay behind: the runtime's state, the harness's home and scratch files, the bridges
    /// and locks of a running bot, and the instructions Noodle writes again.
    static func staysBehind(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == ".DS_Store" || name.hasSuffix(".lock") { return true }
        return ["runtime", "skills.sha256", "workspace/AGENTS.md", "workspace/CLAUDE.md", "workspace/.agents",
                "workspace/.noodle/home", "workspace/.noodle/tmp", "workspace/.noodle/messenger-bridge",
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
}

public struct BotBundleError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension WorkspaceRepository {
    /// Packs a bot into `folder`, as `<name>.noodlebot`, and returns where. The bot stays here.
    public func exportBot(_ agentID: UUID, into folder: URL, now: Date = Date()) throws -> URL {
        guard let agent = try loadAgents().first(where: { $0.id == agentID }) else { throw WorkspaceError.missingAgent(agentID) }
        let conversation = try loadConversations().first { $0.kind == .direct && $0.participantIDs == [agentID] && $0.guest == nil }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var bundle = folder.appendingPathComponent("\(agent.displayName).\(BotBundle.fileExtension)")
        var copy = 2
        while files.fileExists(atPath: bundle.path) {
            bundle = folder.appendingPathComponent("\(agent.displayName) \(copy).\(BotBundle.fileExtension)")
            copy += 1
        }
        // Packed beside where it lands, so a bundle half written never takes its name.
        let staging = folder.appendingPathComponent(".\(UUID().uuidString).\(BotBundle.fileExtension)")
        do {
            try BotBundle.copy(storage(for: agentID).package, to: staging.appendingPathComponent(BotBundle.agentFolder),
                               skipping: BotBundle.staysBehind)
            if let conversation {
                try BotBundle.copy(conversationDirectory(id: conversation.id),
                                   to: staging.appendingPathComponent(BotBundle.conversationFolder)) { $0.hasSuffix(".lock") }
            }
            let manifest = BotBundle.Manifest(version: BotBundle.Manifest.currentVersion, agentID: agentID, name: agent.displayName,
                                              conversationID: conversation?.id, exportedAt: now)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: staging.appendingPathComponent(BotBundle.manifestName))
            try files.moveItem(at: staging, to: bundle)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
        return bundle
    }

    /// Unpacks a bot here under its own ID, with its own conversation, and writes its instructions for this place.
    /// A bot or conversation with its ID here already is refused, so nothing is overwritten.
    public func importBot(from bundle: URL) throws -> AgentRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: BotBundle.Manifest
        do {
            manifest = try decoder.decode(BotBundle.Manifest.self, from: Data(contentsOf: bundle.appendingPathComponent(BotBundle.manifestName)))
        } catch {
            throw BotBundleError("\(bundle.lastPathComponent) is not a bot bundle.")
        }
        guard manifest.version == BotBundle.Manifest.currentVersion else {
            throw BotBundleError("\(bundle.lastPathComponent) was made by a newer version; update first.")
        }
        let files = FileManager.default
        try prepare()
        let package = storage(for: manifest.agentID).package
        guard !files.fileExists(atPath: package.path) else {
            throw BotBundleError("\(manifest.name) is here already. Delete it here first to import it again.")
        }
        let conversation = manifest.conversationID.map(conversationDirectory(id:))
        if let conversation, files.fileExists(atPath: conversation.path) {
            throw BotBundleError("\(manifest.name)'s conversation is here already.")
        }
        do {
            try BotBundle.copy(bundle.appendingPathComponent(BotBundle.agentFolder), to: package)
            if let conversation {
                try BotBundle.copy(bundle.appendingPathComponent(BotBundle.conversationFolder), to: conversation)
            }
            guard let agent = try loadAgents().first(where: { $0.id == manifest.agentID }) else {
                throw BotBundleError("\(bundle.lastPathComponent) holds no bot.")
            }
            try synchronizeAgentWorkspace(agent)
            return agent
        } catch {
            try? files.removeItem(at: package)
            if let conversation { try? files.removeItem(at: conversation) }
            throw error
        }
    }
}

extension WorkspaceRepository {
    /// Packs a bot moving to another machine into `folder`, and archives it here, marked as moved: it runs here no
    /// more, and gives way when it shows up from there under its own ID. Brought back meanwhile, it stays.
    public func moveOut(_ agentID: UUID, into folder: URL, now: Date = Date()) throws -> URL {
        let bundle = try exportBot(agentID, into: folder, now: now)
        _ = try setAgentArchived(true, agentID: agentID, now: now)
        let layout = storage(for: agentID)
        var configuration = try AgentConfiguration.load(from: layout)
        configuration.movedAt = now
        try configuration.save(to: layout)
        return bundle
    }

    /// Whether the bot was moved out to another machine and is archived here until it shows up from there.
    public func isMovedOut(_ agentID: UUID) -> Bool {
        let layout = storage(for: agentID)
        guard AgentStorageLayout.exists(layout.configuration), let configuration = try? AgentConfiguration.load(from: layout) else { return false }
        return configuration.movedAt != nil && configuration.agent.archivedAt != nil
    }
}
