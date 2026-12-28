// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The person a bot on Noodle Hub belongs to, named in its agent.json so Noodle Applet can list
/// the bot's noodlets under them.
public struct AgentOwner: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// How one bot runs, kept in its agent.json, so it travels with the bot when its folder is copied, and a change to
/// the file is what the bot runs with from its next start. Nothing set is the safe default: heartbeat on, in its
/// sandbox, no account apps.
public struct BotSettings: Codable, Equatable, Sendable {
    /// Nil or true: woken to check on its work while idle.
    public var heartbeat: Bool?
    /// Out of its sandbox, where the host allows extended access at all.
    public var extendedAccess: Bool?
    /// The harnesses without a sandbox it may run on, which always means extended access.
    public var unsandboxedHarnesses: [String]?
    /// The harnesses whose account apps it may use.
    public var accountApps: [String]?

    public init(heartbeat: Bool? = nil, extendedAccess: Bool? = nil, unsandboxedHarnesses: [String]? = nil, accountApps: [String]? = nil) {
        self.heartbeat = heartbeat
        self.extendedAccess = extendedAccess
        self.unsandboxedHarnesses = unsandboxedHarnesses
        self.accountApps = accountApps
    }

    /// Only what differs from the default is written.
    public var isDefault: Bool { self == BotSettings() }
}

/// Private fields share agent.json with the public record, but are never added
/// to AgentRecord or exposed by profiles and participant lists.
struct AgentConfiguration: Codable {
    var agent: AgentRecord
    var backstory: String?
    var folders: [AgentFolder] = []
    /// What the bot's active groups share, copied from them on every workspace
    /// synchronization so Agent Host reads this file alone.
    var groupFolders: [AgentFolder] = []
    /// Nil selects the harness's default profile, Noodle's own login for it.
    var harnessProfile: UUID?
    /// Only on Noodle Hub; its bots cannot change it, since only their workspace is theirs.
    var owner: AgentOwner?
    /// The harness voice the bot speaks with on calls.
    var voice: String?
    /// How many tokens the bot may use before it waits; nil for any number.
    var budget: BotBudget?
    /// Its heartbeat and access.
    var settings = BotSettings()
    /// When it was packed to move to another machine and archived here; it gives way when it shows up from there.
    var movedAt: Date?

    init(agent: AgentRecord, backstory: String) {
        self.agent = agent
        self.backstory = backstory
    }

    private enum CodingKeys: String, CodingKey { case backstory, folders, groupFolders, harnessProfile, owner, voice, budget, settings, movedAt }

    init(from decoder: Decoder) throws {
        agent = try AgentRecord(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Absence identifies an unmigrated package. Null and other invalid
        // values are corruption, not a request to reimport generated Markdown.
        backstory = values.contains(.backstory) ? try values.decode(String.self, forKey: .backstory) : nil
        folders = try values.decodeIfPresent([AgentFolder].self, forKey: .folders) ?? []
        groupFolders = try values.decodeIfPresent([AgentFolder].self, forKey: .groupFolders) ?? []
        harnessProfile = try values.decodeIfPresent(UUID.self, forKey: .harnessProfile)
        owner = try values.decodeIfPresent(AgentOwner.self, forKey: .owner)
        voice = try values.decodeIfPresent(String.self, forKey: .voice)
        budget = try values.decodeIfPresent(BotBudget.self, forKey: .budget)
        settings = try values.decodeIfPresent(BotSettings.self, forKey: .settings) ?? BotSettings()
        movedAt = try values.decodeIfPresent(Date.self, forKey: .movedAt)
    }

    func encode(to encoder: Encoder) throws {
        try agent.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(backstory, forKey: .backstory)
        if !folders.isEmpty { try values.encode(folders, forKey: .folders) }
        if !groupFolders.isEmpty { try values.encode(groupFolders, forKey: .groupFolders) }
        try values.encodeIfPresent(harnessProfile, forKey: .harnessProfile)
        try values.encodeIfPresent(owner, forKey: .owner)
        try values.encodeIfPresent(voice, forKey: .voice)
        try values.encodeIfPresent(budget, forKey: .budget)
        if !settings.isDefault { try values.encode(settings, forKey: .settings) }
        try values.encodeIfPresent(movedAt, forKey: .movedAt)
    }

    func requireBackstory() throws -> String {
        guard let backstory else {
            throw AgentStorageError.madeBefore("0.14.0")
        }
        return backstory
    }

    private static let maximumBytes = 32 * 1_048_576

    static func load(from layout: AgentStorageLayout) throws -> Self {
        try AgentStorageLayout.requireDirectory(layout.package)
        let files = try WorkspaceMailbox(workspace: layout.package, path: "")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let configuration = try decoder.decode(Self.self, from: files.read("agent.json", limit: maximumBytes))
        guard layout.package.lastPathComponent == configuration.agent.id.uuidString.lowercased() else {
            throw AgentStorageError("The bot identifier does not match its storage folder. Restore the original UUID folder name.")
        }
        return configuration
    }

    func save(to layout: AgentStorageLayout) throws {
        _ = try requireBackstory()
        try AgentStorageLayout.requireDirectory(layout.package)
        let files = try WorkspaceMailbox(workspace: layout.package, path: "")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw AgentStorageError("The bot configuration exceeds 32 MiB.") }
        try files.writeData(data, named: "agent.json")
    }
}

extension AgentStorageLayout {
    /// The bot's name from its agent.json, which Agent Host puts in its audit log.
    public var displayName: String? { try? AgentConfiguration.load(from: self).agent.displayName }
}
