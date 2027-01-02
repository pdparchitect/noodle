// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import AppletBridge
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import ComputerBridge
import BrowserBridge
import Foundation
import struct HubWire.ReactionPart
import enum HubWire.LinkGroupArchiveSchedule
import ProductIdentity

public struct CreatedAgentWorkspace: Sendable {
    public let agent: AgentRecord
    public let conversation: BotConversation
}

/// A bot folder that cannot be loaded, such as one made by an older version: left as it is
/// and out of the bots, so it never starts while the others do.
public struct SetAsideAgent: Equatable, Sendable {
    /// From the folder's name; nil when that is not a bot identifier.
    public let id: UUID?
    /// From its agent.json, when that can be read.
    public let displayName: String?
    public let message: String
    public let helpURL: URL?
}

/// Why a lead's change to a group's members was refused. A bot it does not know reads the same as one that does not
/// exist, so refusals never tell it who else is about.
public enum LeadMembershipError: LocalizedError, Equatable {
    case leadsNoGroup, notLead, unknownBot, removingSelf, notAMember, keptElsewhere

    public var errorDescription: String? {
        switch self {
        case .leadsNoGroup: "Only a group's lead can list bots, and you lead none. The person chooses each group's lead."
        case .notLead: "Only the group's lead changes its members. Ask the lead, or the person, if someone should join or leave."
        case .unknownBot: "You can add only a bot you already share a group with. --list-bots shows them."
        case .removingSelf: "You lead this group, so you stay in it. Ask the person to choose another lead if you should leave."
        case .notAMember: "That bot is not in this group."
        case .keptElsewhere: "This group is kept on the person's device, which decides who is in it. Ask the person if someone should join or leave."
        }
    }
}

public enum WorkspaceError: LocalizedError, Equatable {
    case emptyName
    case missingAgent(UUID)
    case missingConversation(UUID)
    case insufficientGroupParticipants
    case invalidAgentDirectory
    case invalidAttachment
    case missingMessage(UUID)
    case invalidReaction
    case invalidReactionPart
    case invalidStatus
    case archivedBot(String)
    case archivedGroup
    case invalidArchiveDate
    case everyBotArchived

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Enter a name."
        case .missingAgent:
            return "One of the selected bots no longer exists."
        case .missingConversation:
            return "The selected conversation no longer exists."
        case .insufficientGroupParticipants:
            return "Add at least one bot to the group."
        case .invalidAgentDirectory:
            return "The Messenger command is not inside a valid bot workspace."
        case .invalidAttachment:
            return "The selected attachment could not be imported."
        case .missingMessage:
            return "The selected message no longer exists."
        case .invalidReaction:
            return "Choose a single emoji for the reaction."
        case .invalidReactionPart:
            return "That reaction doesn’t match any part of this message."
        case .invalidStatus:
            return "A status is one line of at most \(AgentRecord.statusLimit) characters. Use --clear-status to remove it."
        case .archivedBot(let name):
            return "\(name) is archived."
        case .invalidArchiveDate:
            return "Choose a future date for archiving this group."
        case .archivedGroup:
            return "This group is archived."
        case .everyBotArchived:
            return "Every bot in this group is archived."
        }
    }
}

public struct GroupArchiveCheck: Sendable {
    public fileprivate(set) var nextCheck: Date?
    public fileprivate(set) var changedGroupIDs: Set<UUID> = []

    fileprivate mutating func check(at date: Date) {
        nextCheck = min(nextCheck ?? date, date)
    }
}

extension BotConversation {
    public var archiveNotice: String {
        guard let archiveAt else { return "This group will no longer archive automatically." }
        return "This group will archive automatically on \(ToolDates.readable(archiveAt))."
    }
}

private extension BotConversation {
    /// Resolve a relative choice only on the keeper, once. An omitted choice preserves the deadline.
    mutating func scheduleArchive(_ schedule: LinkGroupArchiveSchedule?, now: Date) throws -> Bool {
        guard let schedule else { return false }
        let date: Date?
        switch schedule {
        case .never: date = nil
        case .oneDay: date = now.addingTimeInterval(86_400)
        case .oneWeek: date = now.addingTimeInterval(7 * 86_400)
        case .at(let chosen): date = chosen
        }
        // conversation.json stores whole seconds.
        let deadline = date.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
        guard deadline != archiveAt else { return false }
        if let deadline {
            guard archivedAt == nil else { throw WorkspaceError.archivedGroup }
            guard deadline > now, deadline <= .distantFuture else { throw WorkspaceError.invalidArchiveDate }
        }
        archiveAt = deadline
        archiveWarningID = nil
        return true
    }

    var nextArchiveCheck: Date? {
        guard kind == .group, keptOn == nil, archivedAt == nil, let archiveAt else { return nil }
        return archiveWarningID == nil ? archiveAt.addingTimeInterval(-3600) : archiveAt
    }

    /// When a short limit is set, its first notice is also the warning.
    mutating func groupNotice(_ text: String, now: Date, quiet: Bool = true) -> ChatMessage {
        let warning = archiveAt.map { $0.timeIntervalSince(now) <= 3600 } == true && archiveWarningID == nil
        let body = warning ? text + " You can leave a short summary here before then." : text
        var message = ChatMessage(conversationID: id, author: .system, body: body, createdAt: now, delivery: .delivered)
        if quiet { message.quietArchiveNotice = true }
        if warning { archiveWarningID = message.id }
        return message
    }
}

public struct WorkspaceRepository: Sendable {
    public let rootURL: URL
    public let launcherExecutableURL: URL?
    /// Opt in only where this host can show and settle tool request cards.
    public let handlesToolRequests: Bool
    let agentRecords = FileRecordCache<AgentRecord>()
    let conversationRecords = FileRecordCache<BotConversation>()
    /// Each bot's agent.json, tasks and held calls, which every listing of the bots asks for.
    let configurationRecords = FileRecordCache<AgentConfiguration>()
    let taskRecords = FileRecordCache<[AgentTask]>()
    let approvalRecords = FileRecordCache<[AgentApproval]>()
    let attachmentRecords = FileRecordCache<ConversationAttachment>()
    let transcriptReads = TranscriptReads()

    public init(rootURL: URL, launcherExecutableURL: URL? = nil, handlesToolRequests: Bool = false) {
        self.handlesToolRequests = handlesToolRequests
        self.rootURL = AgentStorageLayout.canonicalURL(rootURL)
        self.launcherExecutableURL = launcherExecutableURL?.standardizedFileURL
    }

    public var agentsURL: URL {
        rootURL.appendingPathComponent("Agents", isDirectory: true)
    }

    public var conversationsURL: URL {
        rootURL.appendingPathComponent("Conversations", isDirectory: true)
    }

    private var conversationStateURL: URL {
        rootURL.appendingPathComponent("conversation-state.json")
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: agentsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: conversationsURL, withIntermediateDirectories: true)
    }

    public func loadUnreadConversationIDs() throws -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: conversationStateURL.path) else {
            return []
        }
        return try read(ConversationReadState.self, from: conversationStateURL)
            .unreadConversationIDs
    }

    /// Unread groups with a reply that names the person, which a group set to Mentions only counts.
    public func loadMentionedConversationIDs() throws -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: conversationStateURL.path) else { return [] }
        return try read(ConversationReadState.self, from: conversationStateURL).mentionedConversationIDs ?? []
    }

    /// With `mentioned` nil, the unread conversations that named the person still do.
    public func saveUnreadConversationIDs(_ ids: Set<UUID>, mentioned: Set<UUID>? = nil) throws {
        try prepare()
        let mentioned = try mentioned ?? loadMentionedConversationIDs()
        try write(
            ConversationReadState(unreadConversationIDs: ids, mentionedConversationIDs: mentioned.intersection(ids)),
            to: conversationStateURL
        )
    }

    /// What is pinned on this Mac, in order: conversations, and noodlets, computers and browsers by their IDs.
    public func loadPinnedConversationIDs() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: pinnedConversationsURL.path) else { return [] }
        return try read(PinnedConversations.self, from: pinnedConversationsURL).conversationIDs
    }

    public func savePinnedConversationIDs(_ ids: [UUID]) throws {
        try prepare()
        try write(PinnedConversations(conversationIDs: ids), to: pinnedConversationsURL)
    }

    /// What was deleted leaves the pins. They are left as they are when they cannot be read or saved: an unknown one is not shown.
    private func unpin(_ gone: [UUID]) {
        guard let pins = try? loadPinnedConversationIDs(), pins.contains(where: gone.contains) else { return }
        try? savePinnedConversationIDs(pins.filter { !gone.contains($0) })
    }

    private var pinnedConversationsURL: URL {
        rootURL.appendingPathComponent("pinned-conversations.json")
    }

    /// How this Mac's own groups notify the person.
    public func loadGroupNotifications() throws -> GroupNotificationSettings {
        guard FileManager.default.fileExists(atPath: groupNotificationsURL.path) else { return GroupNotificationSettings() }
        return try read(GroupNotificationSettings.self, from: groupNotificationsURL)
    }

    public func saveGroupNotifications(_ settings: GroupNotificationSettings) throws {
        try prepare()
        try write(settings, to: groupNotificationsURL)
    }

    private var groupNotificationsURL: URL {
        rootURL.appendingPathComponent("group-notifications.json")
    }

    /// The bots here that cannot answer for now, with why, which Messenger tells the others of: on a Hub, those
    /// that run on their owner's Mac while it is not connected. Nothing is unavailable where none was kept.
    public func loadUnavailableAgents() -> [UUID: String] {
        guard FileManager.default.fileExists(atPath: unavailableAgentsURL.path) else { return [:] }
        return (try? read([UUID: String].self, from: unavailableAgentsURL)) ?? [:]
    }

    public func saveUnavailableAgents(_ reasons: [UUID: String]) throws {
        try prepare()
        try write(reasons, to: unavailableAgentsURL)
    }

    private var unavailableAgentsURL: URL {
        rootURL.appendingPathComponent("unavailable-agents.json")
    }

    /// Where the bots here run, as Messenger tells the others; nil where nothing kept it.
    public func loadAgentLocations() -> AgentLocations? {
        guard FileManager.default.fileExists(atPath: agentLocationsURL.path) else { return nil }
        return try? read(AgentLocations.self, from: agentLocationsURL)
    }

    public func saveAgentLocations(_ locations: AgentLocations) throws {
        try prepare()
        try write(locations, to: agentLocationsURL)
    }

    private var agentLocationsURL: URL {
        rootURL.appendingPathComponent("agent-locations.json")
    }

    /// When each bot last got a review of its tasks, and each task was last in one. Beside the bots rather than in the app's
    /// preferences, which a server whose account has no home folder cannot keep.
    public func loadTaskReviewDates() -> [UUID: Date] { (try? read([UUID: Date].self, from: taskReviewsURL)) ?? [:] }

    public func saveTaskReviewDates(_ dates: [UUID: Date]) throws { try write(dates, to: taskReviewsURL) }

    private var taskReviewsURL: URL {
        rootURL.appendingPathComponent("task-reviews.json")
    }

    /// The groups' own notification levels, without those of conversations deleted, which are dropped and saved. A conversation still here keeps its own, archived or not, and whether or not whoever asks has loaded it
    /// yet. `notificationsChanged` says whether any were dropped, for whoever mirrors them.
    public func keptConversationSettings(of known: Set<UUID>? = nil) throws -> KeptConversationSettings {
        let exists = { (id: UUID) in
            known?.contains(id) ?? FileManager.default.fileExists(atPath: self.conversationDirectory(id: id).path)
        }
        let storedNotifications = try loadGroupNotifications()
        var notifications = storedNotifications
        notifications.levels = storedNotifications.levels.filter { exists($0.key) }
        if notifications != storedNotifications { try saveGroupNotifications(notifications) }
        return KeptConversationSettings(notifications: notifications, notificationsChanged: notifications != storedNotifications)
    }

    public var harnessProfiles: HarnessProfileStore { HarnessProfileStore(root: rootURL) }
    public var managedHarnesses: ManagedHarnessStore { ManagedHarnessStore(root: rootURL) }

    public func directory(for agent: AgentRecord) -> URL {
        directory(forAgentID: agent.id)
    }

    public func directory(forAgentID id: UUID) -> URL {
        storage(for: id).workspace
    }

    public func storage(for id: UUID) -> AgentStorageLayout {
        AgentStorageLayout(package: agentsURL.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true))
    }

    public func conversationDirectory(id: UUID) -> URL {
        conversationsURL.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    /// Whether the conversation is still there, without reading any. Its folder says so even while its file is replaced.
    func hasConversation(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: conversationDirectory(id: id).path)
    }

    public func attachmentsDirectory(conversationID: UUID) -> URL {
        conversationDirectory(id: conversationID).appendingPathComponent("Attachments", isDirectory: true)
    }

    /// `iconChosen` when an editor offered its icon to a person, whose choice then stays, a plain symbol included.
    public func createAgent(
        named rawName: String,
        harnessIdentifier: String? = nil,
        modelIdentifier: String? = nil,
        reasoningEffort: String? = nil,
        publicDescription: String? = nil,
        avatarSymbolName: String? = nil,
        avatarColorIndex: Int? = nil,
        avatarImageData: Data? = nil,
        backstory: String = "",
        iconChosen: Bool = false,
        id: UUID = UUID(),
        now: Date = Date()
    ) throws -> CreatedAgentWorkspace {
        let name = try ConversationName.validated(rawName)
        try prepare()

        var agent = AgentRecord(
            id: id,
            displayName: name,
            createdAt: now,
            updatedAt: now,
            harnessIdentifier: harnessIdentifier,
            modelIdentifier: modelIdentifier,
            reasoningEffort: reasoningEffort,
            publicDescription: Self.normalizedOptionalText(publicDescription),
            avatarSymbolName: avatarSymbolName,
            avatarColorIndex: avatarColorIndex,
            avatarImageData: avatarImageData
        )
        if iconChosen { agent.iconChosen = true }
        let layout = storage(for: agent.id)
        try layout.create()
        var createdConversationID: UUID?
        do {
            let agentDirectory = layout.workspace
            try AgentConfiguration(agent: agent, backstory: backstory.trimmingCharacters(in: .whitespacesAndNewlines)).save(to: layout)
            try AtomicFile.write(Data("# Memory\n\n".utf8), to: agentDirectory.appendingPathComponent("memory.md"))
            try synchronizeAgentWorkspace(agent)

            let conversation = BotConversation(
                displayName: name,
                kind: .direct,
                participantIDs: [agent.id],
                createdAt: now,
                updatedAt: now
            )
            createdConversationID = conversation.id
            try createConversationFiles(conversation)
            return CreatedAgentWorkspace(agent: agent, conversation: conversation)
        } catch {
            let original = error
            do {
                if let createdConversationID {
                    let directory = conversationDirectory(id: createdConversationID)
                    if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
                }
                try FileManager.default.removeItem(at: layout.package)
            } catch { throw AgentStorageError("Bot creation failed and its incomplete workspace could not be removed: \(error.localizedDescription)") }
            throw original
        }
    }

    public func renameAgent(_ agent: AgentRecord, to rawName: String, now: Date = Date()) throws -> AgentRecord {
        try updateAgent(
            agent,
            displayName: rawName,
            harnessIdentifier: agent.harnessIdentifier,
            modelIdentifier: agent.modelIdentifier,
            reasoningEffort: agent.reasoningEffort,
            publicDescription: agent.publicDescription,
            avatarSymbolName: agent.avatarSymbolName,
            avatarColorIndex: agent.avatarColorIndex,
            avatarImageData: agent.avatarImageData,
            now: now
        )
    }

    /// Omitting the profile keeps the current login. Passing .some(nil) selects the harness default.
    public func updateAgent(
        _ agent: AgentRecord,
        displayName rawName: String,
        harnessIdentifier: String?,
        modelIdentifier: String?,
        reasoningEffort: String?,
        publicDescription: String? = nil,
        avatarSymbolName: String? = nil,
        avatarColorIndex: Int? = nil,
        avatarImageData: Data? = nil,
        harnessProfile: UUID?? = nil,
        now: Date = Date()
    ) throws -> AgentRecord {
        var renamed = agent
        renamed.displayName = try ConversationName.validated(rawName)
        renamed.updatedAt = now
        renamed.harnessIdentifier = harnessIdentifier
        renamed.modelIdentifier = modelIdentifier
        renamed.reasoningEffort = reasoningEffort
        renamed.publicDescription = Self.normalizedOptionalText(publicDescription)
        renamed.avatarSymbolName = avatarSymbolName
        renamed.avatarColorIndex = avatarColorIndex
        renamed.avatarImageData = avatarImageData
        // Taking its picture off, or going back to the default symbol, is a choice too, so it is not given a face after.
        if avatarImageData != agent.avatarImageData
            || (avatarSymbolName ?? AgentRecord.defaultSymbol) != (agent.avatarSymbolName ?? AgentRecord.defaultSymbol) {
            renamed.iconChosen = true
        }
        try saveAgentRecord(renamed, harnessProfile: harnessProfile)
        return renamed
    }

    public func setAgentIcon(from attachment: ConversationAttachment) throws -> AgentRecord {
        guard let conversation = try loadConversations().first(where: { $0.id == attachment.conversationID }),
              conversation.kind == .direct, conversation.participantIDs.count == 1,
              var agent = try loadAgents().first(where: { $0.id == conversation.participantIDs[0] }) else {
            throw WorkspaceError.invalidAttachment
        }
        let url = attachmentFileURL(attachment)
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 50 * 1024 * 1024,
              let data = Pictures.jpegThumbnail(at: url, maxPixelSize: 512) else { throw ConversationBackgroundError.invalidImage }
        // Appearance only: preserve runtime configuration and do not restart the bot.
        agent.avatarImageData = data
        agent.updatedAt = Date()
        try saveAgentRecord(agent)
        return agent
    }

    /// Gives each bot kept here that still needs a face one of its own, saved as its picture, once. `faces` chooses one
    /// for each name, none of those worn already, as NoodleBrand's `BotFaces.faces(for:avoiding:)` does; it runs off
    /// the main actor. `isKeptHere` leaves out the bots another app keeps, which gives them theirs, so two never choose
    /// differently. `symbols` are those the app gave bots itself, which a face replaces as it does the default. Returns the
    /// bots given one. A bot whose face can't be saved is left for the next time.
    @MainActor public func giveFaces(
        where isKeptHere: (UUID) -> Bool,
        replacing symbols: Set<String> = [],
        choosing faces: @Sendable (_ names: [String], _ worn: Set<Data>) async -> [Data?]
    ) async -> [AgentRecord] {
        guard let agents = try? loadAgents() else { return [] }
        let plain = agents.filter { $0.needsFace(replacing: symbols) && isKeptHere($0.id) }
        guard !plain.isEmpty else { return [] }
        let chosen = await faces(plain.map(\.displayName), Set(agents.compactMap(\.avatarImageData)))
        var given: [AgentRecord] = []
        for (agent, face) in zip(plain, chosen) {
            guard let face else { continue }
            do {
                if let updated = try giveFace(face, toAgent: agent.id, replacing: symbols) { given.append(updated) }
            } catch {
                ProductLog(.runtime, .bots).error("face-not-saved bot=\(agent.id.uuidString, privacy: .public) error=\(error.localizedDescription)")
            }
        }
        return given
    }

    /// Only the picture changes, not even when the bot was edited, so nothing moves or starts again. Nil when the bot no
    /// longer needs a face, because its icon was chosen meanwhile, or moved to another machine, which gives it one.
    private func giveFace(_ picture: Data, toAgent id: UUID, replacing symbols: Set<String>) throws -> AgentRecord? {
        let layout = storage(for: id)
        var configuration = try AgentConfiguration.load(from: layout)
        guard configuration.agent.needsFace(replacing: symbols), configuration.movedAt == nil else { return nil }
        configuration.agent.avatarImageData = picture
        try configuration.save(to: layout)
        return configuration.agent
    }

    /// Returns the bots whose skills this build changed, to be told to reread them.
    @discardableResult
    public func synchronizeAgentWorkspaces(_ agents: [AgentRecord]) throws -> [UUID] {
        try agents.filter { try synchronizeAgentWorkspace($0) }.map(\.id)
    }

    /// Returns whether the bot's skills changed since it last had them; a new bot reads them fresh, and an
    /// archived one is told once it is back.
    @discardableResult
    public func synchronizeAgentWorkspace(_ agent: AgentRecord) throws -> Bool {
        try storage(for: agent.id).validate()
        let directory = directory(for: agent)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw WorkspaceError.missingAgent(agent.id)
        }

        let backstory = try loadAgentBackstory(agent)
        let groups = try loadConversations().filter { $0.participantIDs.contains(agent.id) && !$0.sharedFolders.isEmpty }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        let groupFolders = AgentFolder.merged(groups.flatMap(\.sharedFolders))
        if configuration.groupFolders != groupFolders {
            configuration.groupFolders = groupFolders
            try configuration.save(to: layout)
        }
        let folderInstructions = AgentFolder.instructions(configuration.folders, groups: groups)
        let workspaceFiles = try WorkspaceMailbox(workspace: directory, path: "")
        let agentsFiles = try WorkspaceMailbox(workspace: directory, path: ".agents", create: true)
        let messengerFiles = try WorkspaceMailbox(workspace: directory, path: ".agents/skills/messenger", create: true)

        for (name, initial) in [("preferences.md", Self.initialAgentPreferences), ("assignments.md", Self.initialAgentAssignments)]
            where !workspaceFiles.contains(name) {
            try workspaceFiles.writeData(Data(initial.utf8), named: name, replaceExisting: false)
        }
        try workspaceFiles.updateData(Data((Self.renderedAgentInstructions(configuration.agent, backstory: backstory, owner: configuration.owner) + folderInstructions + ToolProviderSkills.instructions(workspace: directory)).utf8), named: "AGENTS.md")
        #if os(Windows)
        // Windows can refuse symbolic links under a standard user token.
        if !workspaceFiles.contains("CLAUDE.md") {
            try workspaceFiles.writeData(Data("@AGENTS.md\n".utf8), named: "CLAUDE.md", replaceExisting: false)
        }
        #else
        try workspaceFiles.symlink("CLAUDE.md", destination: "AGENTS.md")
        #endif
        try AgentTips.synchronize(workspace: directory)
        #if !os(Windows)
        _ = try synchronizeClaudeSkillLinks(in: directory)
        #endif

        let skillsChanged = agent.archivedAt == nil ? try recordSkills(of: agent, hadSkills: messengerFiles.contains("SKILL.md")) : false
        try messengerFiles.updateData(Data(messengerSkill.utf8), named: "SKILL.md")
        try WorkspaceMailbox(workspace: directory, path: ".agents/skills/preferences-and-memory", create: true)
            .updateData(Data(Self.preferencesAndMemorySkill.utf8), named: "SKILL.md")
        #if os(Windows)
        try synchronizeWindowsClaudeSkills(in: directory)
        #endif
        if let launcherExecutableURL {
            #if os(Windows)
            try copyMessenger(from: launcherExecutableURL, into: messengerFiles, of: agent.id)
            #else
            try messengerFiles.symlink(MessengerCLI.executableName, destination: launcherExecutableURL.path)
            #endif
        }
        return skillsChanged
    }

    /// Keeps a digest of the skills a bot was last given beside its workspace, where the bot cannot change it,
    /// and says whether they differ from this build's. A bot from before digests were kept counts as changed.
    private func recordSkills(of agent: AgentRecord, hadSkills: Bool) throws -> Bool {
        let url = storage(for: agent.id).package.appendingPathComponent("skills.sha256")
        let digest = SHA256.hash(data: Data((messengerSkill + Self.preferencesAndMemorySkill).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let previous = try? String(contentsOf: url, encoding: .utf8)
        guard previous != digest else { return false }
        try AtomicFile.write(Data(digest.utf8), to: url)
        return hadSkills
    }

    /// Gives a bot a copy of the app's messenger where it cannot have a link, as on Windows. Copying it at every sync took
    /// most of a launch, so the size and date of the app's program and of the bot's copy are kept beside its workspace,
    /// and it is copied again only when either differs: an update, or a copy the bot changed or deleted.
    @discardableResult
    func copyMessenger(from program: URL, into files: WorkspaceMailbox, of agentID: UUID) throws -> Bool {
        let url = storage(for: agentID).package.appendingPathComponent("messenger.stamp")
        let source = try WorkspaceMailbox(workspace: program.deletingLastPathComponent(), path: "").stamp(program.lastPathComponent)
        if let source, let copy = files.stamp(MessengerCLI.executableName),
           (try? String(contentsOf: url, encoding: .utf8)) == source + "\n" + copy { return false }
        try files.copy(from: program, named: MessengerCLI.executableName)
        if let source, let copy = files.stamp(MessengerCLI.executableName) {
            try AtomicFile.write(Data((source + "\n" + copy).utf8), to: url)
        }
        return true
    }

    /// For what listings show. What a bot is allowed is always read from its file.
    private func configuration(_ layout: AgentStorageLayout) throws -> AgentConfiguration {
        try configurationRecords.value(ofFile: layout.configuration.path) { try AgentConfiguration.load(from: layout) }
            ?? AgentConfiguration.load(from: layout)
    }

    public func loadAgentBackstory(_ agent: AgentRecord) throws -> String {
        try configuration(storage(for: agent.id)).requireBackstory()
    }

    public func loadAgentPreferences(_ agent: AgentRecord) throws -> String {
        let files = try WorkspaceMailbox(workspace: directory(for: agent), path: "")
        guard files.contains("preferences.md") else { return "" }
        return String(decoding: try files.read("preferences.md", limit: 4 * 1_048_576), as: UTF8.self)
    }

    /// Sets or, with nil, clears the status the bot shows, with when it was set: `setAt`, in whole seconds as
    /// agent.json keeps dates, or nil when that is unknown. Nothing else changes, not even when it was edited.
    @discardableResult
    public func setAgentStatus(_ rawStatus: String?, agentID: UUID, setAt: Date? = Date()) throws -> AgentRecord {
        let status = rawStatus?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let status, status.isEmpty || status.count > AgentRecord.statusLimit || status.contains(where: \.isNewline) {
            throw WorkspaceError.invalidStatus
        }
        let layout = storage(for: agentID)
        var configuration = try AgentConfiguration.load(from: layout)
        configuration.agent.status = status
        configuration.agent.statusSetAt = status == nil ? nil : setAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
        try configuration.save(to: layout)
        return configuration.agent
    }

    public func updateAgentBackstory(_ agent: AgentRecord, backstory: String) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        _ = try configuration.requireBackstory()
        configuration.backstory = backstory.trimmingCharacters(in: .whitespacesAndNewlines)
        try configuration.save(to: layout)
    }

    public func loadAgentFolders(_ agent: AgentRecord) throws -> [AgentFolder] {
        try AgentConfiguration.load(from: storage(for: agent.id)).folders
    }

    public func updateAgentFolders(_ agent: AgentRecord, folders: [AgentFolder]) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        configuration.folders = try AgentFolder.validated(folders, protecting: AgentFolder.protectedLocations(root: rootURL))
        try configuration.save(to: layout)
    }

    public func loadAgentHarnessProfile(_ agent: AgentRecord) throws -> UUID? {
        try configuration(storage(for: agent.id)).harnessProfile
    }

    public func updateAgentHarnessProfile(_ agent: AgentRecord, profile: UUID?) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        configuration.harnessProfile = profile
        try configuration.save(to: layout)
    }

    public func loadAgentVoice(_ agent: AgentRecord) throws -> String? {
        try configuration(storage(for: agent.id)).voice
    }

    public func updateAgentVoice(_ agent: AgentRecord, voice: String?) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        guard configuration.voice != voice else { return }
        configuration.voice = voice
        try configuration.save(to: layout)
    }

    public func loadAgentBudget(_ agent: AgentRecord) throws -> BotBudget? {
        try AgentConfiguration.load(from: storage(for: agent.id)).budget
    }

    /// Writes only when the budget changed.
    public func updateAgentBudget(_ agent: AgentRecord, budget: BotBudget?) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        guard configuration.budget != budget else { return }
        configuration.budget = budget
        try configuration.save(to: layout)
    }

    /// The bot's heartbeat and access, as its agent.json says.
    public func loadBotSettings(agentID: UUID) throws -> BotSettings {
        try AgentConfiguration.load(from: storage(for: agentID)).settings
    }

    /// Writes only when they changed.
    public func updateBotSettings(agentID: UUID, _ change: (inout BotSettings) -> Void) throws {
        let layout = storage(for: agentID)
        var configuration = try AgentConfiguration.load(from: layout)
        var settings = configuration.settings
        change(&settings)
        guard settings != configuration.settings else { return }
        configuration.settings = settings
        try configuration.save(to: layout)
    }

    public func loadAgentOwner(_ agent: AgentRecord) throws -> AgentOwner? {
        try AgentConfiguration.load(from: storage(for: agent.id)).owner
    }

    /// Writes only when the owner changed.
    public func updateAgentOwner(_ agent: AgentRecord, owner: AgentOwner?) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        guard configuration.owner != owner else { return }
        configuration.owner = owner
        try configuration.save(to: layout)
        // Its AGENTS.md names the owner.
        if FileManager.default.fileExists(atPath: directory(for: agent).path) { try synchronizeAgentWorkspace(agent) }
    }

    public func deleteAgent(_ agent: AgentRecord) throws {
        let package = storage(for: agent.id).package
        guard FileManager.default.fileExists(atPath: package.path) else { throw WorkspaceError.missingAgent(agent.id) }
        let affected = try loadConversations().filter { $0.participantIDs.contains(agent.id) }
        let groups = try affected.filter { $0.kind != .direct }.map { conversation in
            let directory = try WorkspaceMailbox(workspace: conversationDirectory(id: conversation.id), path: "")
            return (conversation, directory, try directory.read("conversation.json", limit: 4 * 1_048_576))
        }
        var moved: [(URL, URL)] = []
        do {
            // Rename first: an unwritable agent parent must fail before touching
            // conversations, and every moved directory remains intact for rollback.
            for original in [package] + affected.filter({ $0.kind == .direct }).map({ conversationDirectory(id: $0.id) }) {
                let staged = original.deletingLastPathComponent().appendingPathComponent(".deleting-" + UUID().uuidString.lowercased())
                try FileManager.default.moveItem(at: original, to: staged)
                moved.append((original, staged))
            }
            for (conversation, directory, _) in groups {
                var updated = conversation
                updated.participantIDs.removeAll { $0 == agent.id }
                let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try directory.writeData(encoder.encode(updated), named: "conversation.json")
            }
        } catch {
            let original = error
            var rollbackError: Error?
            for (_, directory, data) in groups {
                do {
                    if (try? directory.read("conversation.json", limit: 4 * 1_048_576)) != data {
                        try directory.writeData(data, named: "conversation.json")
                    }
                } catch { rollbackError = error }
            }
            for (destination, staged) in moved.reversed() {
                do { try FileManager.default.moveItem(at: staged, to: destination) }
                catch { rollbackError = error }
            }
            if let rollbackError { throw AgentStorageError("Bot deletion failed and could not be fully restored: \(rollbackError.localizedDescription)") }
            throw original
        }
        // Logical deletion is complete. A cleanup failure leaves a hidden intact
        // staging directory; it must not report failure and invite another delete.
        for (_, staged) in moved { try? FileManager.default.removeItem(at: staged) }
        unpin(affected.filter { $0.kind == .direct }.map(\.id))
    }

    /// The bots that load; see `loadAgentsSettingAside` for those that do not.
    public func loadAgents() throws -> [AgentRecord] {
        try loadAgentsSettingAside().agents
    }

    /// Several loops ask every second, so a package is read in full only when one of its
    /// entries changed since; anything replaced or redirected is checked again.
    /// A package that cannot be loaded, such as one made by an older version, is set aside
    /// untouched with why, so one bot never keeps the others from loading.
    public func loadAgentsSettingAside() throws -> (agents: [AgentRecord], setAside: [SetAsideAgent]) {
        try prepare()
        // Named as `storage(for:)` names them: a listing may spell out a link on the way, such as /var, and the caches below
        // would take the two for different files.
        let packages = try FileManager.default.contentsOfDirectory(at: agentsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .map { agentsURL.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
        var agents: [AgentRecord] = []
        var setAside: [SetAsideAgent] = []
        let root = rootURL.path, parent = agentsURL.path
        for url in packages {
            let package = url.path
            let stamp = FileRecordCache<AgentRecord>.stamp(
                directories: [root, parent, package, package + "/workspace", package + "/runtime"],
                files: [package + "/" + AgentStorageLayout.markerName, package + "/agent.json"]
            )
            if let stamp, let agent = agentRecords.value(at: package, stamp: stamp) {
                agents.append(agent)
                continue
            }
            let layout = AgentStorageLayout(package: url)
            guard AgentStorageLayout.exists(layout.configuration) else { continue }
            do {
                try AgentStorageLayout.requireDirectory(url)
                try AgentStorageLayout.requireFile(layout.configuration)
                agentRecords.read()
                try layout.restoreMissingFolders()
                try layout.validate()
                let configuration = try configuration(layout)
                _ = try configuration.requireBackstory()
                if let stamp { agentRecords.store(configuration.agent, at: package, stamp: stamp) }
                agents.append(configuration.agent)
            } catch {
                // Read, never written: its name, when its agent.json still reads as a bot's.
                setAside.append(SetAsideAgent(id: UUID(uuidString: url.lastPathComponent),
                                              displayName: (try? AgentConfiguration.load(from: layout))?.agent.displayName,
                                              message: error.localizedDescription,
                                              helpURL: (error as? AgentStorageError)?.helpURL))
            }
        }
        let kept = packages.map(\.path)
        agentRecords.keep(kept)
        configurationRecords.keep(kept.map { $0 + "/agent.json" })
        taskRecords.keep(kept.map { $0 + "/tasks.json" })
        approvalRecords.keep(kept.map { $0 + "/approvals.json" })
        return (agents.sorted { $0.createdAt < $1.createdAt },
                setAside.sorted { ($0.displayName ?? "", $0.id?.uuidString ?? "") < ($1.displayName ?? "", $1.id?.uuidString ?? "") })
    }

    private func saveAgentRecord(_ agent: AgentRecord, harnessProfile: UUID?? = nil) throws {
        let layout = storage(for: agent.id)
        var configuration = try AgentConfiguration.load(from: layout)
        // Only the bot sets its status, so an edit from an older copy keeps the one it has now.
        // Archiving has its own call for the same reason.
        let status = configuration.agent.status, statusSetAt = configuration.agent.statusSetAt
        let archivedAt = configuration.agent.archivedAt
        let iconChosen = configuration.agent.iconChosen
        configuration.agent = agent
        configuration.agent.status = status
        configuration.agent.statusSetAt = statusSetAt
        configuration.agent.archivedAt = archivedAt
        // Once chosen it stays so, whatever an older copy says.
        configuration.agent.iconChosen = agent.iconChosen ?? iconChosen
        if let harnessProfile { configuration.harnessProfile = harnessProfile }
        try configuration.save(to: layout)
    }

    @discardableResult
    public func setAgentArchived(_ archived: Bool, agentID: UUID, now: Date = Date()) throws -> AgentRecord {
        let layout = storage(for: agentID)
        guard AgentStorageLayout.exists(layout.configuration) else { throw WorkspaceError.missingAgent(agentID) }
        var configuration = try AgentConfiguration.load(from: layout)
        guard (configuration.agent.archivedAt != nil) != archived else { return configuration.agent }
        configuration.agent.archivedAt = archived ? now : nil
        // Brought back, a bot that was moved out stays here.
        if !archived { configuration.movedAt = nil }
        try configuration.save(to: layout)
        return configuration.agent
    }

    /// Suspends the bot until then, or unsuspends it when nil. Whole seconds, as agent.json keeps dates,
    /// so a copy on another device compares equal.
    @discardableResult
    public func setAgentSuspended(until: Date?, agentID: UUID) throws -> AgentRecord {
        let until = until.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
        let layout = storage(for: agentID)
        guard AgentStorageLayout.exists(layout.configuration) else { throw WorkspaceError.missingAgent(agentID) }
        var configuration = try AgentConfiguration.load(from: layout)
        guard configuration.agent.suspendedUntil != until else { return configuration.agent }
        configuration.agent.suspendedUntil = until
        try configuration.save(to: layout)
        return configuration.agent
    }

    @discardableResult
    public func setConversationArchived(_ archived: Bool, conversationID: UUID, now: Date = Date()) throws -> BotConversation {
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        return try withConversationLock(conversationID) {
            guard var conversation = try loadConversations().first(where: { $0.id == conversationID && $0.kind == .group }) else {
                throw WorkspaceError.missingConversation(conversationID)
            }
            guard (conversation.archivedAt != nil) != archived else { return conversation }
            conversation.archivedAt = archived ? now : nil
            conversation.archiveAt = nil
            conversation.archiveWarningID = nil
            try updateConversation(conversation)
            return conversation
        }
    }

    /// Only a person changes the schedule. Read the group again so keeping it longer
    /// never overwrites a newer name, membership change or lead.
    @discardableResult
    public func setGroupArchiveSchedule(_ schedule: LinkGroupArchiveSchedule, conversationID: UUID,
                                        now: Date = Date()) throws -> BotConversation {
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        return try withConversationLock(conversationID) {
            var group = try loadConversation(id: conversationID)
            guard group.kind == .group else { throw WorkspaceError.missingConversation(conversationID) }
            guard try group.scheduleArchive(schedule, now: now) else { return group }
            group.updatedAt = now
            let notice = group.groupNotice(group.archiveNotice, now: now)
            try saveGroup(group, with: notice)
            return group
        }
    }

    /// One pass on the computer that keeps the group. A late wake skips a missed warning.
    /// Recheck under the transcript lock in case another pass, an edit or a restore won the race.
    public func checkGroupArchives(now: Date = Date(), keeps: (BotConversation) -> Bool,
                                   isWorking: (BotConversation) -> Bool) throws -> GroupArchiveCheck {
        var result = GroupArchiveCheck()
        for candidate in try loadConversations() {
            guard let due = candidate.nextArchiveCheck, keeps(candidate) else { continue }
            guard now >= due else { result.check(at: due); continue }
            try withConversationLock(candidate.id) {
                var group = try loadConversation(id: candidate.id)
                guard let due = group.nextArchiveCheck, let deadline = group.archiveAt, keeps(group) else { return }
                guard now >= due else { result.check(at: due); return }
                let line: String
                if now >= deadline {
                    // Working is per bot. Work in another chat must not keep this group open indefinitely.
                    let cutoff = deadline.addingTimeInterval(3600)
                    if now < cutoff, isWorking(group) {
                        result.check(at: min(now.addingTimeInterval(30), cutoff))
                        return
                    }
                    group.archivedAt = now
                    group.archiveAt = nil
                    group.archiveWarningID = nil
                    line = "Time’s up. This group was archived automatically."
                } else {
                    result.check(at: deadline)
                    line = group.archiveNotice
                }
                let notice = group.groupNotice(line, now: now, quiet: group.archivedAt != nil)
                try saveGroup(group, with: notice)
                result.changedGroupIDs.insert(group.id)
            }
        }
        return result
    }

    /// A device keeps the clock. Tell the Hub's bots once when its resolved date changes.
    public func setKeptGroupArchive(_ date: Date?, conversationID: UUID) throws -> BotConversation {
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        return try withConversationLock(conversationID) {
            var group = try loadConversation(id: conversationID)
            guard group.kind == .group, group.keptOn != nil else { throw WorkspaceError.missingConversation(conversationID) }
            let deadline = date.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
            guard deadline != group.archiveAt else { return group }
            group.archiveAt = deadline
            group.archiveWarningID = nil
            group.updatedAt = Date()
            var notice = ChatMessage(conversationID: group.id, author: .system, body: group.archiveNotice, delivery: .delivered)
            notice.quietArchiveNotice = true
            try saveGroup(group, with: notice)
            return group
        }
    }

    /// Called under the conversation lock. The marker and its notice must be saved together.
    private func saveGroup(_ group: BotConversation, with notice: ChatMessage) throws {
        var messages = try loadMessages(conversationID: group.id)
        messages.append(notice)
        let directory = conversationDirectory(id: group.id)
        try saveGroupFiles([(directory.appendingPathComponent("conversation.json"), try Self.encoder.encode(group)),
                            (directory.appendingPathComponent("messages.json"), try Self.encoder.encode(messages))])
    }

    /// Messages never reach an archived group, a bot that is archived, or a group whose bots all are.
    private func requireActive(_ conversation: BotConversation) throws {
        if conversation.archivedAt != nil { throw WorkspaceError.archivedGroup }
        let members = try loadAgents().filter { conversation.participantIDs.contains($0.id) }
        guard !members.isEmpty, members.allSatisfy({ $0.archivedAt != nil }) else { return }
        if conversation.kind == .direct, let agent = members.first { throw WorkspaceError.archivedBot(agent.displayName) }
        throw WorkspaceError.everyBotArchived
    }

    #if os(Windows)
    /// Give Claude the generated skills as ordinary files. Existing user skills or redirects are left alone.
    private func synchronizeWindowsClaudeSkills(in directory: URL) throws {
        guard let native = try? WorkspaceMailbox(workspace: directory, path: ".claude/skills", create: true) else { return }
        let generated = ".noodle-managed"
        for name in ["messenger", "preferences-and-memory", "tips"] {
            guard let source = try? WorkspaceMailbox(workspace: directory, path: ".agents/skills/\(name)") else { continue }
            if name == "tips", !source.contains(generated) { continue }
            let data = try source.read("SKILL.md", limit: 1_048_576)
            let existed = native.contains(name)
            guard let target = try? WorkspaceMailbox(workspace: directory, path: ".claude/skills/\(name)", create: true) else { continue }
            guard !existed || target.contains(generated) else { continue }
            try target.updateData(Data(), named: generated)
            try target.updateData(data, named: "SKILL.md")
        }
    }
    #else
    private func synchronizeClaudeSkillLinks(in directory: URL) throws -> [String] {
        let root = try WorkspaceMailbox(workspace: directory, path: "")
        // Preserve user redirects, without following them for privileged I/O.
        if root.contains(".claude"), root.linkDestination(".claude") != nil { return [] }
        guard let claude = try? WorkspaceMailbox(workspace: directory, path: ".claude", create: true) else { return [] }
        let destination = "../.agents/skills"
        if claude.linkDestination("skills") == destination { return [".claude/skills"] }
        if !claude.contains("skills") {
            try claude.symlink("skills", destination: destination)
            return [".claude/skills"]
        }
        guard let native = try? WorkspaceMailbox(workspace: directory, path: ".claude/skills") else { return [] }
        let shared = try WorkspaceMailbox(workspace: directory, path: ".agents/skills")
        var managedPaths: [String] = []
        for name in try shared.names().sorted() {
            let target = "../../.agents/skills/" + name
            if native.linkDestination(name) == target {
                managedPaths.append(".claude/skills/" + name)
            } else if !native.contains(name) {
                try native.symlink(name, destination: target)
                managedPaths.append(".claude/skills/" + name)
            }
        }
        return managedPaths
    }
    #endif

    private static let initialAgentPreferences = "# Preferences\n\n"
    private static let initialAgentAssignments = "# Assignments\n\n"

    private static func renderedAgentInstructions(_ agent: AgentRecord, backstory: String, owner: AgentOwner?) -> String {
        let normalizedBackstory = backstory.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptionSection = agent.publicDescription.map { "## Description\n\n\($0)\n\n" } ?? ""
        // Only a Hub names an owner; on a personal Mac the user is simply the user.
        let ownerSection = owner.map {
            "## Owner\n\nYour owner is \($0.name). Their messages come from the `user` sender; anyone else you talk with is someone they shared you with.\n\n"
        } ?? ""
        return """
        # Noodle Agent

        > Generated by Noodle. Do not edit: changes will be overwritten during workspace synchronization. Name, description and backstory are stored in \(ProductIdentity.current.name)'s private configuration and edited through Noodle. Save standing preferences in `preferences.md`. `CLAUDE.md` points to this same generated file.

        ## Name

        \(agent.displayName)

        \(descriptionSection)## Backstory

        \(normalizedBackstory)

        \(ownerSection)\(managedAgentInstructions)
        """
    }

    private static var managedAgentInstructions: String {
        """
        ## \(ProductIdentity.current.name) Runtime

        This directory is the bot's persistent workspace. The Backstory section above is this bot's user-authored instructions. \(ProductIdentity.current.name) manages the runtime section, Messenger core skill, and assigned MCP connection skills; unrelated skills under `.agents/skills` belong to this bot and are left untouched.

        ## Sandbox

        \(ProductIdentity.current.name) can run this bot inside a macOS sandbox. Then only this workspace, its conversations, temporary files and the read-and-write folders under Shared folders are writable, and anything else can be denied. Never try to get around a denial.

        ## Preferences and memory

        Read `preferences.md` at the start of each session and reread it after changes. Apply it as this bot's standing instructions, such as tone, formatting and working style; newer explicit user requests take precedence. When the user asks you to remember a preference, update `preferences.md`. Read `assignments.md` at the start of each session too: it lists recurring work you were asked to keep doing, and each heartbeat does its next round. Use `memory.md` for durable facts, decisions, and ongoing context. Before changing any of these files, read `.agents/skills/preferences-and-memory/SKILL.md` and follow it. \(ProductIdentity.current.name) creates `preferences.md` and `assignments.md` with only a heading if missing and preserves all three files during workspace synchronization; keep persistent notes there, not in generated instructions. Do not record safety stops, refusals or runtime failures in either file as reasons to avoid a task; a new session should be free to try again.

        ## Long work

        Everyone who talks with you waits while a turn runs, so keep turns short. When a request will take more than a few minutes, such as reading several websites or a long document, say briefly that you are on it, run the work as a background task or sub-agent if your harness offers one, and end the turn. Never wait on a background task or sub-agent, or check on it repeatedly; carry on with other messages and report when its result arrives. Without background work, do it in steps and check Messenger for unread messages between them.

        ## Messages

        \(MessengerDocumentation.bootstrapInstructions)
        """
    }

    private static let preferencesAndMemorySkill = """
        ---
        name: preferences-and-memory
        description: Decide what goes in preferences.md, assignments.md and memory.md, and keep them short enough to reread every session.
        ---

        # Preferences and memory

        These files are reread at the start of every session, so every line costs attention each time. Keep them current, short and free of history.

        ## What goes where

        - `preferences.md` holds standing instructions from the user on how to work: tone, formatting, working style, people and places to prefer or avoid, and approvals you need. Write each as a present-tense rule you can follow without the conversation it came from.
        - `assignments.md` holds recurring work you were asked to keep doing until told otherwise. Each heartbeat does the next round of every item, so write each as what one full round is, how often if not every heartbeat, which approvals it needs, and when it ends. Keep progress and results out of it.
        - `memory.md` holds facts, decisions and the current state of ongoing work: who is who, what was agreed, what is waiting on whom, and where details live.
        - Anything else gets its own file; see below.
        - Things you can find again in the workspace, the conversation history or the web do not need copying.

        ## Other files

        When something fits none of these files, keep it in a file of its own in the workspace and name it in `memory.md` with one line on what it holds. Good candidates are trackers for work done item by item, such as leads, applications or tasks; research notes and drafts; reference material you return to; and checklists for recurring work. A file nobody lists is lost to the next session. Pick a plain name, keep one file per purpose, and when a file is finished with, delete it or mark it done in `memory.md`.

        ## Updating preferences

        - When the user changes a rule, rewrite or replace the rule it supersedes in place. Never append a newer version below an older one and leave both.
        - Merge rules that say the same thing. Keep the user's own wording for anything precise, such as a threshold, a name or an address.
        - Attribution and dates are only worth keeping where they settle which instruction wins.

        ## Updating assignments

        - Add an item when the user asks for work to be done regularly or kept up, and say what one full round is, so a later session can do it without guessing.
        - Rewrite an item in place when the user changes it, and remove it when the user stops it or it ends.

        ## Updating memory

        - Update an existing entry when its state changes instead of adding a new dated entry about the same thing.
        - Do not log checks that found nothing new. Record the outcome only when something changed, was decided or needs follow-up.
        - Remove entries that no longer hold, such as closed items, finished waits and superseded plans.

        ## Keeping both short

        - When a file passes about 200 lines, or you notice repeated or superseded entries, compact it before adding more: merge duplicates, drop what no longer holds, and move detail you still need into a separate file named from `memory.md`.
        - Compacting must not lose a standing instruction, an open commitment or anything the user asked you to remember.
        """

    private var messengerSkill: String {
        """
        ---
        name: messenger
        description: Read and reply to this bot's \(ProductIdentity.current.name) direct and group conversations.
        ---

        # Messenger

        \(MessengerDocumentation.skillInstructions(handlesToolRequests: handlesToolRequests))
        """
    }

    public func createGroup(
        named rawName: String,
        publicDescription: String? = nil,
        participantIDs: [UUID],
        existingAgents: [AgentRecord],
        folders: [AgentFolder] = [],
        leadID: UUID? = nil,
        archiveSchedule: LinkGroupArchiveSchedule? = nil,
        now: Date = Date()
    ) throws -> BotConversation {
        let name = try ConversationName.validated(rawName)
        let uniqueIDs = Array(Set(participantIDs))
        if let leadID, !uniqueIDs.contains(leadID) { throw WorkspaceError.missingAgent(leadID) }
        guard !uniqueIDs.isEmpty else { throw WorkspaceError.insufficientGroupParticipants }

        let knownIDs = Set(existingAgents.map(\.id))
        guard Set(uniqueIDs).isSubset(of: knownIDs) else {
            throw WorkspaceError.missingAgent(uniqueIDs.first(where: { !knownIDs.contains($0) }) ?? UUID())
        }

        var conversation = BotConversation(
            displayName: name,
            publicDescription: Self.normalizedOptionalText(publicDescription),
            kind: .group,
            participantIDs: uniqueIDs.sorted { $0.uuidString < $1.uuidString },
            createdAt: now,
            updatedAt: now,
            folders: try validatedGroupFolders(folders),
            leadID: leadID
        )
        var messages: [ChatMessage] = []
        if try conversation.scheduleArchive(archiveSchedule, now: now) {
            messages.append(conversation.groupNotice(conversation.archiveNotice, now: now))
        }
        try createConversationFiles(conversation, messages: messages)
        return conversation
    }

    public func updateGroupParticipants(
        conversationID: UUID,
        participantIDs: [UUID],
        existingAgents: [AgentRecord],
        now: Date = Date()
    ) throws -> BotConversation {
        guard let conversation = try loadConversations().first(where: {
            $0.id == conversationID && $0.kind == .group
        }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }

        return try updateGroup(
            conversationID: conversationID,
            named: conversation.displayName,
            publicDescription: conversation.publicDescription,
            participantIDs: participantIDs,
            existingAgents: existingAgents,
            now: now
        )
    }

    public func updateGroup(
        conversationID: UUID,
        named rawName: String,
        publicDescription: String?,
        participantIDs: [UUID],
        existingAgents: [AgentRecord],
        folders: [AgentFolder]? = nil,
        archiveSchedule: LinkGroupArchiveSchedule? = nil,
        now: Date = Date()
    ) throws -> BotConversation {
        let folders = try folders.map(validatedGroupFolders)
        return try editGroup(conversationID: conversationID, existingAgents: existingAgents, folders: folders,
                             archiveSchedule: archiveSchedule, now: now) { _ in
            (rawName, publicDescription, participantIDs)
        }.after
    }

    /// The bots `agentID` knows: those it shares a group with that is not archived, leaving out archived bots.
    /// Only a bot that leads a group may ask, so others never learn who else is about.
    public func knownBots(for agentID: UUID) throws -> MessengerKnownBots {
        let agents = try loadAgents()
        guard let caller = agents.first(where: { $0.id == agentID }) else { throw WorkspaceError.missingAgent(agentID) }
        let groups = try loadConversations().filter { $0.kind == .group && $0.archivedAt == nil && $0.participantIDs.contains(agentID) }
        guard groups.contains(where: { $0.lead == agentID }) else { throw LeadMembershipError.leadsNoGroup }
        let known = Self.known(by: agentID, in: groups)
        let bots = agents.filter { known.contains($0.id) && $0.archivedAt == nil }.map {
            MessengerKnownBot(participant: MessengerIdentity(handle: .bot, agentID: $0.id, displayName: $0.displayName),
                              publicDescription: $0.publicDescription,
                              suspendedUntil: $0.isSuspended() ? $0.suspendedUntil : nil)
        }.sorted { $0.participant.displayName.localizedCaseInsensitiveCompare($1.participant.displayName) == .orderedAscending }
        return MessengerKnownBots(me: MessengerIdentity(handle: .me, agentID: agentID, displayName: caller.displayName), bots: bots)
    }

    /// A lead adding a bot it knows to a group it leads, or taking a member other than itself out. Every rule is
    /// checked under the group's lock, so a lead the person replaced a moment ago changes nothing.
    public func changeGroupMembers(conversationID: UUID, by leadID: UUID, adding added: UUID? = nil, removing removed: UUID? = nil,
                                   now: Date = Date()) throws -> (before: BotConversation, after: BotConversation) {
        let agents = try loadAgents()
        return try editGroup(conversationID: conversationID, existingAgents: agents, folders: nil, now: now) { group in
            guard group.participantIDs.contains(leadID) else { throw WorkspaceError.missingConversation(conversationID) }
            guard group.archivedAt == nil else { throw WorkspaceError.archivedGroup }
            guard group.keptOn == nil else { throw LeadMembershipError.keptElsewhere }
            guard group.lead == leadID else { throw LeadMembershipError.notLead }
            var members = group.participantIDs
            if let added, !members.contains(added) {
                // Read again under the lock: who the lead knows is what its groups say now.
                let groups = try loadConversations().filter { $0.kind == .group && $0.archivedAt == nil && $0.participantIDs.contains(leadID) }
                guard Self.known(by: leadID, in: groups).contains(added),
                      agents.contains(where: { $0.id == added && $0.archivedAt == nil }) else { throw LeadMembershipError.unknownBot }
                members.append(added)
            }
            if let removed {
                guard removed != leadID else { throw LeadMembershipError.removingSelf }
                guard members.contains(removed) else { throw LeadMembershipError.notAMember }
                members.removeAll { $0 == removed }
            }
            return (group.displayName, group.publicDescription, members)
        }
    }

    private static func known(by agentID: UUID, in groups: [BotConversation]) -> Set<UUID> {
        Set(groups.flatMap(\.participantIDs)).subtracting([agentID])
    }

    /// Edits a group under its lock: `edit` reads the group as it is and says its new name, description and members.
    /// `folders` replaces the group's folders unless it is nil; inside, nil means none.
    private func editGroup(
        conversationID: UUID,
        existingAgents: [AgentRecord],
        folders: [AgentFolder]??,
        archiveSchedule: LinkGroupArchiveSchedule? = nil,
        now: Date,
        edit: (BotConversation) throws -> (name: String, description: String?, participants: [UUID])
    ) throws -> (before: BotConversation, after: BotConversation) {
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        return try withConversationLock(conversationID) {
            guard var conversation = try loadConversations().first(where: {
                $0.id == conversationID && $0.kind == .group
            }) else {
                throw WorkspaceError.missingConversation(conversationID)
            }
            let before = conversation
            let (rawName, publicDescription, participantIDs) = try edit(conversation)

            let name = try ConversationName.validated(rawName)
            let uniqueIDs = Array(Set(participantIDs))
            guard !uniqueIDs.isEmpty else { throw WorkspaceError.insufficientGroupParticipants }

            let knownIDs = Set(existingAgents.map(\.id))
            guard Set(uniqueIDs).isSubset(of: knownIDs) else {
                throw WorkspaceError.missingAgent(uniqueIDs.first(where: { !knownIDs.contains($0) }) ?? UUID())
            }

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var inboxWrites: [(URL, Data)] = []
            let previousIDs = Set(conversation.participantIDs)
            let addedIDs = Set(uniqueIDs).subtracting(previousIDs)
            let removedIDs = previousIDs.subtracting(uniqueIDs)
            let normalizedDescription = Self.normalizedOptionalText(publicDescription)
            let descriptionChanged = conversation.publicDescription != normalizedDescription
            let scheduleChanged = try conversation.scheduleArchive(archiveSchedule, now: now)
            let needsNotice = !addedIDs.isEmpty || !removedIDs.isEmpty || descriptionChanged || scheduleChanged
            var messages = needsNotice ? try loadMessages(conversationID: conversation.id) : []
            if !addedIDs.isEmpty {
                let messageCount = messages.count
                let reactionSequence = messages.flatMap { $0.reactionChanges ?? [] }.map(\.sequence).max() ?? 0
                let conversationKey = conversation.id.uuidString.lowercased()
                for agentID in addedIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                    var inbox = try loadInbox(for: agentID)
                    inbox.conversationOffsets[conversationKey] = messageCount
                    if inbox.reactionOffsets == nil { inbox.reactionOffsets = [:] }
                    inbox.reactionOffsets?[conversationKey] = reactionSequence
                    let file = inboxURL(for: agentID)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    inboxWrites.append((file, try encoder.encode(inbox)))
                }
            }

            conversation.displayName = name
            conversation.publicDescription = normalizedDescription
            conversation.participantIDs = uniqueIDs.sorted { $0.uuidString < $1.uuidString }
            // A lead taken out of the group stops leading it; added back, it is no longer the lead.
            if conversation.lead == nil { conversation.leadID = nil }
            if let folders { conversation.folders = folders }
            conversation.updatedAt = now
            if needsNotice {
                let namesByID = Dictionary(uniqueKeysWithValues: existingAgents.map { ($0.id, $0.displayName) })
                let addedNames = addedIDs.compactMap { namesByID[$0] }.sorted()
                let removedNames = removedIDs.compactMap { namesByID[$0] }.sorted()
                var changes: [GroupNotice] = []
                if !addedNames.isEmpty {
                    changes.append(.membersAdded(addedNames))
                }
                if !removedNames.isEmpty {
                    changes.append(.membersRemoved(removedNames))
                }
                if descriptionChanged {
                    changes.append(.descriptionChanged(normalizedDescription))
                }
                var lines = changes.map(\.body)
                if scheduleChanged || (!addedIDs.isEmpty && conversation.archiveAt != nil) {
                    lines.append(conversation.archiveNotice)
                    messages.append(conversation.groupNotice(lines.joined(separator: " "), now: now, quiet: changes.isEmpty))
                } else {
                    messages.append(ChatMessage(conversationID: conversation.id, author: .system,
                                                body: lines.joined(separator: " "), createdAt: now, delivery: .delivered))
                }
            }
            let directory = conversationDirectory(id: conversation.id)
            var writes = [(directory.appendingPathComponent("conversation.json"), try encoder.encode(conversation))]
            writes.append(contentsOf: inboxWrites)
            if needsNotice { writes.append((directory.appendingPathComponent("messages.json"), try encoder.encode(messages))) }
            try saveGroupFiles(writes)
            return (before, conversation)
        }
    }

    private func saveGroupFiles(_ writes: [(URL, Data)]) throws {
        // Prepare every destination before publishing anything, then undo only
        // completed writes if a later atomic replacement fails. The conversation
        // lock also protects the notice from racing transcript appends.
        let previous = try writes.map { file, _ in
            FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        }
        var completed = 0
        do {
            for (file, data) in writes {
                try AtomicFile.write(data, to: file)
                completed += 1
            }
        } catch {
            let saveError = error
            var restoreError: Error?
            for index in (0..<completed).reversed() {
                do {
                    if let data = previous[index] { try AtomicFile.write(data, to: writes[index].0) }
                    else { try FileManager.default.removeItem(at: writes[index].0) }
                } catch { if restoreError == nil { restoreError = error } }
            }
            if let restoreError {
                throw NSError(domain: "Noodle.GroupEdit", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "\(saveError.localizedDescription) Previous group settings could not be fully restored: \(restoreError.localizedDescription)"])
            }
            throw saveError
        }
    }

    /// Makes one of the group's bots its lead, or leaves the group without one, and tells the members in a notice.
    public func setGroupLead(conversationID: UUID, agentID: UUID?, existingAgents: [AgentRecord],
                             now: Date = Date()) throws -> BotConversation {
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        return try withConversationLock(conversationID) {
            guard var conversation = try loadConversations().first(where: {
                $0.id == conversationID && $0.kind == .group
            }) else {
                throw WorkspaceError.missingConversation(conversationID)
            }
            if let agentID, !conversation.participantIDs.contains(agentID) { throw WorkspaceError.missingAgent(agentID) }
            guard conversation.lead != agentID else { return conversation }
            conversation.leadID = agentID
            conversation.updatedAt = now
            let name = agentID.flatMap { id in existingAgents.first { $0.id == id }?.displayName }
            let notice = ChatMessage(conversationID: conversation.id, author: .system,
                                     body: GroupNotice.leadChanged(agentID == nil ? nil : name ?? "A bot").body,
                                     createdAt: now, delivery: .delivered)
            try saveGroup(conversation, with: notice)
            return conversation
        }
    }

    /// Nil when there are none, so a group without folders saves as before.
    private func validatedGroupFolders(_ folders: [AgentFolder]) throws -> [AgentFolder]? {
        let folders = try AgentFolder.validated(folders, protecting: AgentFolder.protectedLocations(root: rootURL))
        return folders.isEmpty ? nil : folders
    }

    /// Another conversation with a bot, for someone its owner shares it with on a Noodle Hub. `id` lets a
    /// Mac hosting the bot keep the Hub's conversation under the Hub's ID.
    public func createGuestConversation(with agent: AgentRecord, guest: ConversationGuest, id: UUID = UUID(),
                                        now: Date = Date()) throws -> BotConversation {
        let conversation = BotConversation(id: id, displayName: agent.displayName, kind: .direct, participantIDs: [agent.id],
                                           createdAt: now, updatedAt: now, guest: guest)
        try createConversationFiles(conversation)
        return conversation
    }

    public func updateConversation(_ conversation: BotConversation) throws {
        let file = conversationDirectory(id: conversation.id).appendingPathComponent("conversation.json")
        try write(conversation, to: file)
    }

    public func deleteConversation(id: UUID) throws {
        let directory = conversationDirectory(id: id)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw WorkspaceError.missingConversation(id)
        }
        try FileManager.default.removeItem(at: directory)
        unpin([id])
    }

    /// Several loops ask every second, so a conversation is read again only when its file or
    /// folder changed since.
    public func loadConversations() throws -> [BotConversation] {
        try prepare()
        let directories = try FileManager.default.contentsOfDirectory(at: conversationsURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                                       options: [.skipsHiddenFiles])
        var conversations: [BotConversation] = []
        let parent = conversationsURL.path
        for directory in directories {
            let folder = directory.path
            let stamp = FileRecordCache<BotConversation>.stamp(directories: [parent, folder], files: [folder + "/conversation.json"])
            if let stamp, let conversation = conversationRecords.value(at: folder, stamp: stamp) {
                conversations.append(conversation)
                continue
            }
            let file = directory.appendingPathComponent("conversation.json")
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true, FileManager.default.fileExists(atPath: file.path) else { continue }
            conversationRecords.read()
            let conversation = try read(BotConversation.self, from: file)
            if let stamp { conversationRecords.store(conversation, at: folder, stamp: stamp) }
            conversations.append(conversation)
        }
        conversationRecords.keep(directories.map(\.path))
        return conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// One conversation, without reading the others.
    package func loadConversation(id: UUID) throws -> BotConversation {
        let file = conversationDirectory(id: id).appendingPathComponent("conversation.json")
        guard FileManager.default.fileExists(atPath: file.path) else { throw WorkspaceError.missingConversation(id) }
        let conversation = try read(BotConversation.self, from: file)
        guard conversation.id == id else { throw WorkspaceError.missingConversation(id) }
        return conversation
    }

    private func createConversationFiles(_ conversation: BotConversation, messages: [ChatMessage] = []) throws {
        try prepare()
        let directory = conversationDirectory(id: conversation.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try FileManager.default.createDirectory(at: attachmentsDirectory(conversationID: conversation.id), withIntermediateDirectories: true)
            try write(messages, to: directory.appendingPathComponent("messages.json"))
            // Publish the conversation only once its initial notices are ready.
            try write(conversation, to: directory.appendingPathComponent("conversation.json"))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// `id`, `originalFilename` and `annotation` let a copy from elsewhere, such as a Noodle Hub, keep the original's.
    /// An annotation that does not fit the file is left off rather than failing the copy. Its source may not have come
    /// along, so unlike a note made here it need not be in the conversation.
    public func importAttachment(
        from sourceURL: URL,
        into conversationID: UUID,
        mediaType: String,
        now: Date = Date(),
        voice: VoiceMessage? = nil,
        annotation: AttachmentAnnotation? = nil,
        id: UUID = UUID(),
        originalFilename: String? = nil
    ) throws -> ConversationAttachment {
        if let voice {
            guard sourceURL.isFileURL, mediaType.hasPrefix("audio/"), voice.isValid else {
                throw WorkspaceError.invalidAttachment
            }
        }
        if !sourceURL.isFileURL {
            return try importLinkAttachment(sourceURL, into: conversationID, now: now)
        }
        guard try loadConversations().contains(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw WorkspaceError.invalidAttachment }

        let attachmentID = id
        let filename = originalFilename ?? sourceURL.lastPathComponent
        let resolvedMediaType = Pictures.mediaType(at: sourceURL) ?? mediaType
        let annotation = annotation.flatMap { $0.isValid && voice == nil && $0.mediaType == resolvedMediaType ? $0 : nil }
        let attachment = ConversationAttachment(
            id: attachmentID,
            conversationID: conversationID,
            originalFilename: filename,
            storedFilename: storedAttachmentName(id: attachmentID, originalFilename: filename),
            mediaType: resolvedMediaType,
            byteCount: Int64(values.fileSize ?? 0),
            createdAt: now,
            voice: voice,
            annotation: annotation
        )
        let directory = attachmentsDirectory(conversationID: conversationID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: sourceURL,
            to: directory.appendingPathComponent(attachment.storedFilename)
        )
        try finishAttachmentImport(attachment)
        return attachment
    }

    /// A file kept elsewhere, as on a Noodle Hub, listed here without its contents until
    /// `keepAttachmentFile` puts them in place.
    public func recordAttachment(
        id: UUID,
        originalFilename: String,
        into conversationID: UUID,
        mediaType: String,
        byteCount: Int64,
        now: Date = Date()
    ) throws -> ConversationAttachment {
        guard try loadConversations().contains(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let name = URL(fileURLWithPath: originalFilename).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = name.isEmpty ? "Attachment" : name
        let attachment = ConversationAttachment(
            id: id,
            conversationID: conversationID,
            originalFilename: filename,
            storedFilename: storedAttachmentName(id: id, originalFilename: filename),
            mediaType: mediaType,
            byteCount: byteCount,
            createdAt: now
        )
        let directory = attachmentsDirectory(conversationID: conversationID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(attachment, to: directory.appendingPathComponent("\(attachment.id.uuidString.lowercased()).json"))
        return attachment
    }

    /// Moves the contents of a file listed without them into place. A file already there stays.
    @discardableResult
    public func keepAttachmentFile(_ attachment: ConversationAttachment, from source: URL) throws -> URL {
        let destination = attachmentFileURL(attachment)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return destination }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }

    public func importAttachment(
        data: Data,
        originalFilename: String,
        into conversationID: UUID,
        mediaType: String,
        now: Date = Date(),
        linkURL: URL? = nil,
        card: LinkCard? = nil,
        annotation: AttachmentAnnotation? = nil,
        id: UUID = UUID()
    ) throws -> ConversationAttachment {
        if let annotation {
            guard annotation.isValid, card == nil, linkURL == nil, mediaType == annotation.mediaType,
                  let source = try loadAttachments(conversationID: conversationID).first(where: { $0.id == annotation.sourceAttachmentID }),
                  source.originalFilename == annotation.sourceFilename else { throw WorkspaceError.invalidAttachment }
            if let messageID = annotation.sourceMessageID {
                guard try loadMessages(conversationID: conversationID).contains(where: { $0.id == messageID }) else {
                    throw WorkspaceError.invalidAttachment
                }
            }
            if annotation.version == 1 {
                guard data.starts(with: Data("%PDF-".utf8)) else { throw WorkspaceError.invalidAttachment }
            } else if annotation.region != nil {
                guard Pictures.mediaType(of: data) == "image/png", Pictures.decodes(data) else { throw WorkspaceError.invalidAttachment }
            } else {
                guard data == Data(annotation.textRepresentation.utf8) else { throw WorkspaceError.invalidAttachment }
            }
        }
        if let card {
            guard card.isValid, let linkURL, CompanionLink(linkURL) != nil else { throw WorkspaceError.invalidAttachment }
        }
        if let linkURL {
            guard MessageLink.webURL(from: linkURL, preservingFragment: true) == linkURL || CompanionLink.canonical(linkURL) == linkURL,
                  mediaType == "application/x-webloc",
                  let bookmark = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
                  bookmark["URL"] == linkURL.absoluteString else { throw WorkspaceError.invalidAttachment }
        }
        guard try loadConversations().contains(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }

        let filename = URL(fileURLWithPath: originalFilename).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filename.isEmpty else { throw WorkspaceError.invalidAttachment }

        let attachmentID = id
        let resolvedMediaType = Pictures.mediaType(of: data) ?? mediaType
        let attachment = ConversationAttachment(
            id: attachmentID,
            conversationID: conversationID,
            originalFilename: filename,
            storedFilename: storedAttachmentName(id: attachmentID, originalFilename: filename),
            mediaType: resolvedMediaType,
            byteCount: Int64(data.count),
            createdAt: now,
            url: linkURL,
            card: card,
            annotation: annotation
        )
        let directory = attachmentsDirectory(conversationID: conversationID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try AtomicFile.write(data, to: directory.appendingPathComponent(attachment.storedFilename))
        try finishAttachmentImport(attachment)
        return attachment
    }

    /// A copied file belongs to the conversation once its record has been published.
    private func finishAttachmentImport(_ attachment: ConversationAttachment) throws {
        let directory = attachmentsDirectory(conversationID: attachment.conversationID)
        do {
            try write(attachment, to: directory.appendingPathComponent("\(attachment.id.uuidString.lowercased()).json"))
        } catch {
            try? FileManager.default.removeItem(at: attachmentFileURL(attachment))
            throw error
        }
    }

    /// A web link, or a link to a companion's browser tab, computer or noodlet with its card.
    public func importLinkAttachment(_ url: URL, into conversationID: UUID, now: Date = Date(), card: LinkCard? = nil,
                                     id: UUID = UUID()) throws -> ConversationAttachment {
        guard let url = CompanionLink.canonical(url)
            ?? MessageLink.publicWebURL(from: url, preservingFragment: true) else { throw AttachmentSource.InvalidSource() }
        let data = try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
        let name: String
        switch CompanionLink(url) {
        case .noodlet: name = AppletFormat.title
        case .browser, .computer: name = Self.linkFilename(card?.title) ?? (BrowserLink.target(in: url) != nil ? "Browser" : "Computer")
        case nil: name = url.host ?? "Link"
        }
        return try importAttachment(data: data, originalFilename: name + ".webloc", into: conversationID,
            mediaType: "application/x-webloc", now: now, linkURL: url, card: card, id: id)
    }

    /// A card's title as a file name, when it makes one.
    private static func linkFilename(_ title: String?) -> String? {
        let name = (title ?? "").components(separatedBy: CharacterSet(charactersIn: "/:\\\0").union(.newlines)).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(80))
    }

    /// Only unsent annotations can change. Check message references under the
    /// same lock as submission, including edits from an already-open preview.
    public func reviseAnnotationComment(_ expected: ConversationAttachment, comment: String, content: Data) throws -> ConversationAttachment {
        try withConversationLock(expected.conversationID) {
            guard let current = try loadAttachments(conversationID: expected.conversationID).first(where: { $0.id == expected.id }),
                  let original = current.annotation, original == expected.annotation,
                  current.storedFilename == expected.storedFilename else { throw WorkspaceError.invalidAttachment }
            guard try !loadMessages(conversationID: current.conversationID)
                .contains(where: { $0.attachments.contains(current.id) }) else { throw WorkspaceError.invalidAttachment }
            let annotation = original.replacingComment(comment)
            guard annotation.isValid else { throw WorkspaceError.invalidAttachment }
            if annotation == original { return current }
            if annotation.version == 1 {
                guard content.starts(with: Data("%PDF-".utf8)) else { throw WorkspaceError.invalidAttachment }
            } else if annotation.region == nil {
                guard content == Data(annotation.textRepresentation.utf8) else { throw WorkspaceError.invalidAttachment }
            } else {
                guard content == (try Data(contentsOf: attachmentFileURL(current))) else { throw WorkspaceError.invalidAttachment }
            }
            let updated = ConversationAttachment(id: current.id,
                conversationID: current.conversationID, originalFilename: current.originalFilename,
                storedFilename: storedAttachmentName(id: UUID(), originalFilename: current.originalFilename),
                mediaType: current.mediaType, byteCount: Int64(content.count),
                createdAt: current.createdAt, annotation: annotation)
            let file = attachmentFileURL(updated)
            try AtomicFile.write(content, to: file)
            do {
                try write(updated, to: attachmentsDirectory(conversationID: current.conversationID)
                    .appendingPathComponent("\(updated.id.uuidString.lowercased()).json"))
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
            try? FileManager.default.removeItem(at: attachmentFileURL(current))
            return updated
        }
    }

    /// Each check opens the attachment's file, and devices list a conversation's attachments with
    /// every page, so an attachment is read and checked again only when its files changed.
    public func loadAttachments(conversationID: UUID) throws -> [ConversationAttachment] {
        let directory = attachmentsDirectory(conversationID: conversationID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let folder = directory.path
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let names = Set(files.map(\.lastPathComponent))
        let entries = files.filter { url in
            guard url.pathExtension.lowercased() == "json", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { return false }
            if url.pathExtension == "json" { return true }
            // A case-insensitive volume can retain the payload's spelling when metadata replaces it.
            let metadata = url.deletingPathExtension().appendingPathExtension("json")
            return !names.contains(metadata.lastPathComponent) && FileManager.default.fileExists(atPath: metadata.path)
        }
        let attachments = try entries.map { metadataURL in
            let metadata = metadataURL.path
            if let cached = attachmentRecords.value(at: metadata, matching: { [folder] in
                Self.attachmentStamp(folder: folder, metadata: metadata, file: $0.storedFilename)
            }) {
                return cached
            }
            let metadataStamp = FileRecordCache<ConversationAttachment>.stamp(directories: [folder], files: [metadata])
            attachmentRecords.read()
            let record = try read(ConversationAttachment.self, from: metadataURL)
            // Never offer the record itself as file contents. A separate uppercase JSON file can exist on a case-sensitive volume.
            let name = metadataURL.lastPathComponent
            let sharesRecord = record.storedFilename.caseInsensitiveCompare(name) == .orderedSame
                && (record.storedFilename == name || !names.contains(record.storedFilename))
            let payloadName = sharesRecord ? storedAttachmentName(id: record.id, originalFilename: record.storedFilename) : record.storedFilename
            let attachment = Self.listed(record, storedFilename: payloadName)
            let fileStamp = FileRecordCache<ConversationAttachment>.stamp(directories: [], files: [folder + "/" + attachment.storedFilename])
            let remember = { if let metadataStamp { attachmentRecords.store(attachment, at: metadata, stamp: metadataStamp + (fileStamp ?? [])) } }
            if attachment.url != nil { remember(); return attachment }
            let fileURL = attachmentFileURL(attachment)
            guard let detectedMediaType = Pictures.mediaType(at: fileURL),
                  detectedMediaType != attachment.mediaType else { remember(); return attachment }

            let repaired = ConversationAttachment(
                id: attachment.id,
                conversationID: attachment.conversationID,
                originalFilename: attachment.originalFilename,
                storedFilename: attachment.storedFilename,
                mediaType: detectedMediaType,
                byteCount: attachment.byteCount,
                createdAt: attachment.createdAt,
                voice: attachment.voice,
                card: record.card,
                annotation: attachment.annotation
            )
            // The rewrite changes the stamp, so the repaired copy is read once more next time.
            try? write(repaired, to: metadataURL)
            return Self.listed(repaired)
        }
        attachmentRecords.keep(entries.map(\.path), within: folder + "/")
        return attachments.sorted { $0.createdAt < $1.createdAt }
    }

    /// A file that is not here, as one only a Hub has yet, adds nothing: the stamp changes when it comes.
    private static func attachmentStamp(folder: String, metadata: String, file: String) -> [Int64]? {
        FileRecordCache<ConversationAttachment>.stamp(directories: [folder], files: [metadata]).map {
            $0 + (FileRecordCache<ConversationAttachment>.stamp(directories: [], files: [folder + "/" + file]) ?? [])
        }
    }

    /// An attachment as listed: its card without the picture, which `cardImage` reads when the card is shown.
    private static func listed(_ attachment: ConversationAttachment, storedFilename: String? = nil) -> ConversationAttachment {
        let name = storedFilename ?? attachment.storedFilename
        guard attachment.card?.image != nil || name != attachment.storedFilename else { return attachment }
        var card = attachment.card
        card?.image = nil
        return ConversationAttachment(id: attachment.id, conversationID: attachment.conversationID,
            originalFilename: attachment.originalFilename, storedFilename: name,
            mediaType: attachment.mediaType, byteCount: attachment.byteCount, createdAt: attachment.createdAt,
            url: attachment.url, voice: attachment.voice, card: card, annotation: attachment.annotation)
    }

    /// A link card's picture, which listed attachments leave on disk.
    public func cardImage(of attachment: ConversationAttachment) -> Data? {
        Self.cardImage(of: attachment, in: attachmentsDirectory(conversationID: attachment.conversationID))
    }

    /// The same for code that knows only the folder of the attachment's files.
    public static func cardImage(of attachment: ConversationAttachment, in directory: URL) -> Data? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = directory.appendingPathComponent("\(attachment.id.uuidString.lowercased()).json")
        return (try? Data(contentsOf: record)).flatMap { try? decoder.decode(ConversationAttachment.self, from: $0) }?.card?.image
    }

    public func attachmentFileURL(_ attachment: ConversationAttachment) -> URL {
        attachmentsDirectory(conversationID: attachment.conversationID)
            .appendingPathComponent(attachment.storedFilename)
    }

    /// Where a small picture of an attachment is kept for devices, hidden from the attachments listed.
    public func attachmentPreviewURL(_ attachment: ConversationAttachment, pixels: Int) -> URL {
        attachmentsDirectory(conversationID: attachment.conversationID).appendingPathComponent(".previews", isDirectory: true)
            .appendingPathComponent("\(attachment.id.uuidString.lowercased())-\(pixels)")
    }

    public func removeAttachment(_ attachment: ConversationAttachment) throws {
        let file = attachmentFileURL(attachment)
        let metadata = attachmentsDirectory(conversationID: attachment.conversationID)
            .appendingPathComponent("\(attachment.id.uuidString.lowercased()).json")
        let previews = attachmentPreviewURL(attachment, pixels: 0).deletingLastPathComponent()
        for preview in (try? FileManager.default.contentsOfDirectory(at: previews, includingPropertiesForKeys: nil)) ?? []
        where preview.lastPathComponent.hasPrefix(attachment.id.uuidString.lowercased() + "-") {
            try? FileManager.default.removeItem(at: preview)
        }
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        if FileManager.default.fileExists(atPath: metadata.path) {
            try FileManager.default.removeItem(at: metadata)
        }
    }

    private func storedAttachmentName(id: UUID, originalFilename: String) -> String {
        let suffix = URL(fileURLWithPath: originalFilename).pathExtension
        if suffix.lowercased() == "json" { return id.uuidString.lowercased() + ".file." + suffix }
        return id.uuidString.lowercased() + (suffix.isEmpty ? "" : ".\(suffix)")
    }

    public func append(_ message: ChatMessage) throws {
        try append(message, updatingActivity: false)
    }

    /// Appends a page of messages, reading and writing each conversation's transcript once rather than per message.
    public func append(contentsOf messages: [ChatMessage]) throws {
        for (conversationID, page) in Dictionary(grouping: messages, by: \.conversationID) {
            try withConversationLock(conversationID) { try add(page, to: conversationID) }
        }
    }

    /// Copies from a Hub, in the order of `page`, which also names what is here already. They go before what the person
    /// wrote here and the Hub does not have, as the Hub gets that after them. Not for a conversation this Mac's own bots
    /// are in: how far each has read is a position in it. `known` is the chat as last read, with its stamp from before
    /// that: it is read again only if it changed since, and as a rule nothing waits and the copies are only added.
    public func append(_ copies: [ChatMessage], ordered page: [UUID], to conversationID: UUID,
                       known: (messages: [ChatMessage], stamp: [Int64]?)) throws {
        try withConversationLock(conversationID) {
            var messages = messagesStamp(conversationID: conversationID) == known.stamp ? known.messages
                : try loadMessages(conversationID: conversationID)
            let waiting = messages.reversed().prefix { $0.author == .user && $0.delivery == .queued }.count
            guard waiting > 0 else { return try add(copies, to: conversationID) }
            var next = messages.count - waiting
            let copies = Dictionary(copies.map { ($0.id, $0) }) { first, _ in first }
            for id in page {
                if let copy = copies[id] {
                    messages.insert(copy, at: next)
                    next += 1
                } else if let place = messages[next...].firstIndex(where: { $0.id == id }) { next = place + 1 }
            }
            try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
        }
    }

    /// Called under the conversation lock.
    private func add(_ messages: [ChatMessage], to conversationID: UUID) throws {
        let file = conversationDirectory(id: conversationID).appendingPathComponent("messages.json")
        if try AtomicFile.append(array: Self.encoder.encode(messages), to: file) { return }
        try write(try loadMessages(conversationID: conversationID) + messages, to: file)
    }

    private func append(_ message: ChatMessage, updatingActivity: Bool) throws {
        try withConversationLock(message.conversationID) {
            try add([message], to: message.conversationID)
            if updatingActivity { recordActivity(of: message) }
        }
    }

    /// Called under the conversation lock after the transcript is saved. A failed timestamp update cannot undo delivery.
    private func recordActivity(of message: ChatMessage) {
        guard var conversation = try? loadConversation(id: message.conversationID),
              message.createdAt > conversation.updatedAt else { return }
        conversation.updatedAt = message.createdAt
        try? updateConversation(conversation)
    }

    /// Says in the bot's own conversation with its owner that they stopped it. The bot finds it unread when it
    /// next checks Messenger, at the start of its next turn. Nil for a bot without that conversation.
    @discardableResult
    public func appendStopNotice(agentID: UUID) throws -> ChatMessage? {
        guard let agent = try loadAgents().first(where: { $0.id == agentID }) else { return nil }
        return try appendNotice("You stopped \(agent.displayName).", toAgent: agentID)
    }

    public struct OwnerAway: Codable, Equatable, Sendable {
        public let until: Date
        public let note: String

        public init(until: Date, note: String = "") {
            self.until = until
            self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        public func isActive(at now: Date = Date()) -> Bool { until > now }

        public var notice: String {
            let instruction = note.isEmpty ? "" : "\nTheir note: \(note)"
            return "Your person is away until \(until.formatted()). Keep working. Leave tasks that need their decision waiting on them.\(instruction)"
        }
    }

    private var ownerAwayURL: URL { rootURL.appendingPathComponent("owner-away.json") }

    public func loadOwnerAway(forAgent agentID: UUID) throws -> OwnerAway? {
        let file = storage(for: agentID).package.appendingPathComponent("owner-away.json")
        if FileManager.default.fileExists(atPath: file.path) { return try read(OwnerAway.self, from: file) }
        return try loadOwnerAway()
    }

    public func saveOwnerAway(_ away: OwnerAway?, forAgent agentID: UUID) throws {
        let file = storage(for: agentID).package.appendingPathComponent("owner-away.json")
        try saveOwnerAway(away, to: file)
    }

    public func loadOwnerAway(forUser userID: UUID) throws -> OwnerAway? {
        let file = rootURL.appendingPathComponent("owner-away-\(userID.uuidString).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try read(OwnerAway.self, from: file)
    }

    public func saveOwnerAway(_ away: OwnerAway?, forUser userID: UUID) throws {
        let file = rootURL.appendingPathComponent("owner-away-\(userID.uuidString).json")
        try saveOwnerAway(away, to: file)
    }

    public func loadOwnerAway() throws -> OwnerAway? {
        guard FileManager.default.fileExists(atPath: ownerAwayURL.path) else { return nil }
        return try read(OwnerAway.self, from: ownerAwayURL)
    }

    public func saveOwnerAway(_ away: OwnerAway?) throws {
        try saveOwnerAway(away, to: ownerAwayURL)
    }

    private func saveOwnerAway(_ away: OwnerAway?, to file: URL) throws {
        if let away {
            try write(away, to: file)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Adds the app's own line to the bot's conversation with its owner, such as a move to another harness.
    /// Nil for a bot without that conversation.
    @discardableResult
    public func appendNotice(_ line: String, toAgent agentID: UUID) throws -> ChatMessage? {
        guard let conversation = try loadConversations().first(where: {
                  $0.kind == .direct && $0.participantIDs == [agentID] && $0.guest == nil
              }) else { return nil }
        let message = ChatMessage(conversationID: conversation.id, author: .system, body: line, delivery: .delivered)
        try append(message)
        return message
    }

    /// Adds the app's own line to any conversation, such as a notice from the server's admin in a group.
    @discardableResult
    public func appendNotice(_ line: String, toConversation conversationID: UUID) throws -> ChatMessage {
        let message = ChatMessage(conversationID: conversationID, author: .system, body: line, delivery: .delivered)
        try append(message)
        return message
    }

    /// Adds earlier conversation history once. Imported rows can be read back without consuming anyone’s live inbox.
    public func importMessages(_ messages: [ChatMessage], into conversationID: UUID, now: Date = Date()) throws {
        guard messages.allSatisfy({ $0.conversationID == conversationID }) else { throw CocoaError(.coderInvalidValue) }
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        try withConversationLock(conversationID) {
            var conversation = try loadConversation(id: conversationID)
            var stored = try loadMessages(conversationID: conversationID)
            let originalCount = stored.count
            var ids = Set(stored.map(\.id))
            for var message in messages where ids.insert(message.id).inserted {
                message.imported = true
                stored.append(message)
            }
            if stored.count != originalCount {
                try write(stored, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
            }
            if let latest = stored.map(\.createdAt).max(), latest > conversation.updatedAt {
                conversation.updatedAt = latest
                try updateConversation(conversation)
            }
        }
    }

    private func inboxURL(for agentID: UUID) -> URL {
        // Mutable messaging state is not skill/configuration data. Codex keeps
        // .agents read-only even within a writable workspace.
        directory(forAgentID: agentID).appendingPathComponent(".noodle/inbox.json")
    }

    private func loadInbox(for agentID: UUID) throws -> AgentInbox {
        let current = inboxURL(for: agentID)
        if FileManager.default.fileExists(atPath: current.path) {
            return try read(AgentInbox.self, from: current)
        }
        return AgentInbox()
    }

    private func saveInbox(_ inbox: AgentInbox, for agentID: UUID) throws {
        let file = inboxURL(for: agentID)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(inbox, to: file)
    }

    public func latestMessages(
        for agentID: UUID,
        consuming: Bool = true,
        in conversationID: UUID? = nil,
        includingRead: Bool = false,
        deliveryLimit: Int = .max,
        preparing: (([MessengerDelivery]) throws -> Void)? = nil
    ) throws -> [MessengerDelivery] {
        let agents = try loadAgents()
        guard let readingAgent = agents.first(where: { $0.id == agentID }) else {
            throw WorkspaceError.missingAgent(agentID)
        }
        let agentsByID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })
        let me = MessengerIdentity(handle: .me, agentID: agentID, displayName: readingAgent.displayName)
        let owner = try? loadAgentOwner(readingAgent)
        let conversations = try loadConversations().filter {
            $0.participantIDs.contains(agentID) && (conversationID == nil || $0.id == conversationID)
        }
        if let conversationID, conversations.isEmpty { throw WorkspaceError.missingConversation(conversationID) }
        var inbox = try loadInbox(for: agentID)
        var deliveries: [MessengerDelivery] = []
        var fetched: [(conversationID: UUID, count: Int)] = []

        func identity(for author: MessageAuthor, in conversation: BotConversation) -> MessengerIdentity {
            switch author {
            case .user:
                if let guest = conversation.guest { return MessengerIdentity(handle: .guest, displayName: guest.name) }
                return MessengerIdentity(handle: .user, displayName: owner?.name ?? "User")
            case .agent(let id):
                return id == agentID ? me : MessengerIdentity(
                    handle: .bot, agentID: id,
                    displayName: agentsByID[id]?.displayName ?? "Unknown Bot"
                )
            case .system: return MessengerIdentity(handle: .system, displayName: "Noodle")
            }
        }

        for conversation in conversations {
            if deliveries.count >= deliveryLimit { break }
            let messages = try loadMessages(conversationID: conversation.id)
            let key = conversation.id.uuidString.lowercased()
            let offset = includingRead ? 0 : min(inbox.conversationOffsets[key, default: 0], messages.count)
            let attachments = try loadAttachments(conversationID: conversation.id)
            let byID = Dictionary(uniqueKeysWithValues: attachments.map { ($0.id, $0) })
            let participants = conversation.participantIDs.map { participantID in
                if participantID == agentID { return me }
                return MessengerIdentity(
                    handle: .bot,
                    agentID: participantID,
                    displayName: agentsByID[participantID]?.displayName ?? "Unknown Bot"
                )
            }

            func delivery(for message: ChatMessage) -> MessengerDelivery {
                var delivery = MessengerDelivery(
                        me: me,
                        conversation: conversation,
                        participants: participants,
                        sender: identity(for: message.author, in: conversation),
                        message: message,
                        attachments: message.attachments.compactMap { attachmentID in
                            guard let attachment = byID[attachmentID] else { return nil }
                            return MessengerAttachment(
                                attachment: attachment,
                                absolutePath: attachmentFileURL(attachment).standardizedFileURL.path
                            )
                        }
                )
                delivery.reactions = (message.reactions ?? []).map {
                    MessengerReaction(emoji: $0.emoji, sender: identity(for: $0.author, in: conversation),
                                      part: $0.part, quote: $0.part?.text)
                }
                return delivery
            }

            let indexByMessageID = Self.messageIndicesByID(messages)
            var readThrough = offset
            for index in messages.indices.dropFirst(offset) {
                if deliveries.count >= deliveryLimit { break }
                readThrough = index + 1
                let message = messages[index]
                if includingRead, indexByMessageID[message.id] != index { continue }
                if !includingRead, message.imported == true { continue }
                if !includingRead, case .agent(let authorID) = message.author, authorID == agentID { continue }
                // The bot was on the call; its card is the person's record of it.
                if !includingRead, message.call != nil { continue }
                deliveries.append(delivery(for: message))
            }

            let changes = messages.flatMap { $0.reactionChanges ?? [] }
            let reactionOffset = inbox.reactionOffsets?[key] ?? 0
            var reactionsReadThrough = min(reactionOffset, changes.map(\.sequence).max() ?? 0)
            if !includingRead {
                for change in changes.sorted(by: { $0.sequence < $1.sequence }) where change.sequence > reactionOffset {
                    if deliveries.count >= deliveryLimit { break }
                    reactionsReadThrough = change.sequence
                    if change.author == .agent(agentID) { continue }
                    guard let index = indexByMessageID[change.messageID] else { continue }
                    var item = delivery(for: messages[index])
                    item.reactionChange = MessengerReactionChange(
                        id: change.id, emoji: change.emoji, removed: change.removed,
                        sender: identity(for: change.author, in: conversation), createdAt: change.createdAt,
                        part: change.part, quote: change.part?.text
                    )
                    deliveries.append(item)
                }
            }
            if consuming && !includingRead {
                inbox.conversationOffsets[key] = readThrough
                if inbox.reactionOffsets == nil { inbox.reactionOffsets = [:] }
                inbox.reactionOffsets?[key] = reactionsReadThrough
                if messages.prefix(readThrough).contains(where: { $0.author == .user && $0.delivery == .queued }) {
                    fetched.append((conversation.id, readThrough))
                }
            }
        }

        deliveries.sort {
            ($0.reactionChange?.createdAt ?? $0.message.createdAt) < ($1.reactionChange?.createdAt ?? $1.message.createdAt)
        }
        // Broker attachment delivery must succeed before advancing the inbox.
        try preparing?(deliveries)
        if consuming && !includingRead {
            try saveInbox(inbox, for: agentID)
            // Display status only: the inbox has advanced, so a failure here must not fail the read.
            for item in fetched { try? markDelivered(conversationID: item.conversationID, upTo: item.count) }
        }
        return deliveries
    }

    /// Marks the user's messages a bot elsewhere, such as on a Noodle Hub, has taken.
    public func markDelivered(conversationID: UUID, messageIDs: Set<UUID>) throws {
        try withConversationLock(conversationID) {
            var messages = try loadMessages(conversationID: conversationID)
            let queued = messages.indices.filter {
                messageIDs.contains(messages[$0].id) && messages[$0].author == .user && messages[$0].delivery == .queued
            }
            guard !queued.isEmpty else { return }
            for index in queued { messages[index].delivery = .delivered }
            try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
        }
    }

    /// A user's message is delivered once any recipient's harness has fetched it.
    private func markDelivered(conversationID: UUID, upTo count: Int) throws {
        try withConversationLock(conversationID) {
            var messages = try loadMessages(conversationID: conversationID)
            let queued = messages.indices.prefix(count).filter {
                messages[$0].author == .user && messages[$0].delivery == .queued
            }
            guard !queued.isEmpty else { return }
            for index in queued { messages[index].delivery = .delivered }
            try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
        }
    }

    public func participantRoster(for agentID: UUID, conversationID: UUID) throws -> MessengerRoster {
        let agents = try loadAgents()
        guard let readingAgent = agents.first(where: { $0.id == agentID }) else {
            throw WorkspaceError.missingAgent(agentID)
        }
        guard let conversation = try loadConversations().first(where: {
            $0.id == conversationID && $0.participantIDs.contains(agentID)
        }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }

        let agentsByID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })
        let messages = try loadMessages(conversationID: conversationID)
        var lastActivity: [UUID: Date] = [:]
        for message in messages {
            guard case .agent(let authorID) = message.author else { continue }
            lastActivity[authorID] = max(lastActivity[authorID] ?? .distantPast, message.createdAt)
        }

        let me = MessengerIdentity(handle: .me, agentID: agentID, displayName: readingAgent.displayName)
        let unavailable = loadUnavailableAgents()
        let locations = loadAgentLocations()
        let participants = conversation.participantIDs.compactMap { participantID -> MessengerParticipantStatus? in
            // An archived bot never runs, so it is no one to address.
            guard let agent = agentsByID[participantID], participantID == agentID || agent.archivedAt == nil else { return nil }
            let identity = participantID == agentID
                ? me
                : MessengerIdentity(handle: .bot, agentID: participantID, displayName: agent.displayName)
            return MessengerParticipantStatus(
                participant: identity,
                publicDescription: agent.publicDescription,
                lastActiveAt: lastActivity[participantID],
                suspendedUntil: agent.isSuspended() ? agent.suspendedUntil : nil,
                isLead: conversation.lead == participantID,
                unavailable: participantID == agentID ? nil : unavailable[participantID],
                // The reading bot runs here, so a member is remote when it runs anywhere else.
                location: locations?.location(of: participantID),
                remote: locations.map { $0.elsewhere[participantID] != nil }
            )
        }.sorted {
            if $0.participant.handle == .me { return true }
            if $1.participant.handle == .me { return false }
            return $0.participant.displayName.localizedCaseInsensitiveCompare(
                $1.participant.displayName
            ) == .orderedAscending
        }
        return MessengerRoster(me: me, conversation: conversation, participants: participants)
    }

    /// The person's reaction, picked again, comes off; otherwise it goes on.
    public func togglePersonReaction(_ emoji: String, on message: ChatMessage, part: ReactionPart? = nil) throws {
        let messages = try loadMessages(conversationID: message.conversationID)
        let latest = Self.messageIndicesByID(messages)[message.id].map { messages[$0] }
        let present = latest?.reactions?.contains { $0.author == .user && $0.emoji == emoji && $0.part == part } ?? false
        try setReaction(conversationID: message.conversationID, messageID: message.id, author: .user, emoji: emoji, present: !present, part: part)
    }

    /// Swaps the person's reaction for another, adding first so a failed write cannot lose the one they had.
    public func changePersonReaction(_ emoji: String, to replacement: String, on message: ChatMessage, part: ReactionPart? = nil) throws {
        guard emoji != replacement else { return }
        try setReaction(conversationID: message.conversationID, messageID: message.id, author: .user, emoji: replacement, present: true, part: part)
        try setReaction(conversationID: message.conversationID, messageID: message.id, author: .user, emoji: emoji, present: false, part: part)
    }

    public func removePersonReaction(_ emoji: String, on message: ChatMessage, part: ReactionPart? = nil) throws {
        try setReaction(conversationID: message.conversationID, messageID: message.id, author: .user, emoji: emoji, present: false, part: part)
    }

    @discardableResult
    public func setReaction(
        conversationID: UUID, messageID: UUID, author: MessageAuthor,
        emoji: String, present: Bool, now: Date = Date(), part: ReactionPart? = nil
    ) throws -> ChatMessage {
        let emoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MessageReaction.isValidEmoji(emoji) else {
            throw WorkspaceError.invalidReaction
        }
        guard let conversation = try loadConversations().first(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        switch author {
        case .user: break
        case .agent(let id):
            guard conversation.participantIDs.contains(id), try loadAgents().contains(where: { $0.id == id }) else {
                throw WorkspaceError.missingAgent(id)
            }
        case .system: throw WorkspaceError.invalidReaction
        }
        return try withConversationLock(conversationID) {
            var messages = try loadMessages(conversationID: conversationID)
            guard let index = Self.messageIndicesByID(messages)[messageID] else {
                throw WorkspaceError.missingMessage(messageID)
            }
            var reactions = messages[index].reactions ?? []
            let existing = reactions.firstIndex { $0.author == author && $0.emoji == emoji && $0.part == part }
            guard present != (existing != nil) else { return messages[index] }
            if present {
                // Only additions require a live target. A stale reaction can still be removed or its removal replayed.
                if let part, !part.isValid(in: messages[index].body, attachmentIDs: messages[index].attachments) {
                    throw WorkspaceError.invalidReactionPart
                }
                reactions.append(MessageReaction(id: UUID(), author: author, emoji: emoji, createdAt: now, part: part))
            } else if let existing {
                reactions.remove(at: existing)
            }
            let sequence = (messages.flatMap { $0.reactionChanges ?? [] }.map(\.sequence).max() ?? 0) + 1
            let change = MessageReactionChange(
                id: UUID(), conversationID: conversationID, messageID: messageID,
                sequence: sequence, author: author, emoji: emoji, removed: !present, createdAt: now, part: part
            )
            messages[index].reactions = reactions
            messages[index].reactionChanges = (messages[index].reactionChanges ?? []) + [change]
            // Persist the badge and its inbox event in the same atomic write.
            try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
            return messages[index]
        }
    }

    /// Restore badges from a Hub snapshot without replaying old feedback into the bots’ inboxes.
    /// A pending choice protects both the presence and the absence of the person's exact reaction.
    public func replaceMirroredReactions(conversationID: UUID, byMessage: [UUID: [MessageReaction]],
                                         authors: Set<MessageAuthor>, preserving: [UUID: Set<ReactionKey>]) throws {
        guard !byMessage.isEmpty, !authors.isEmpty else { return }
        try withConversationLock(conversationID) {
            var messages = try loadMessages(conversationID: conversationID)
            let indices = Self.messageIndicesByID(messages)
            var changed = false
            for (id, snapshot) in byMessage {
                guard let index = indices[id] else { continue }
                let pending = preserving[id] ?? []
                func mirrored(_ reaction: MessageReaction) -> Bool {
                    authors.contains(reaction.author) && !(reaction.author == .user && pending.contains(reaction.key))
                }
                var wanted: [MessageAuthor: Set<ReactionKey>] = [:]
                for reaction in snapshot where mirrored(reaction) {
                    wanted[reaction.author, default: []].insert(reaction.key)
                }

                // Keep the original IDs, timestamps and order of surviving badges. Append new ones in Hub order.
                let current = messages[index].reactions ?? []
                var updated = current.filter { !mirrored($0) || wanted[$0.author]?.remove($0.key) != nil }
                for reaction in snapshot where wanted[reaction.author]?.remove(reaction.key) != nil {
                    updated.append(reaction)
                }
                guard updated != current else { continue }
                messages[index].reactions = updated
                changed = true
            }
            if changed {
                try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
            }
        }
    }

    /// Older imports could repeat an ID. Reads and reactions must identify the same live row.
    private static func messageIndicesByID(_ messages: [ChatMessage]) -> [UUID: Int] {
        Dictionary(messages.indices.map { (messages[$0].id, $0) }, uniquingKeysWith: { first, next in
            messages[first].imported == true ? next : first
        })
    }

    public func updateToolRequestCard(_ request: ToolRequest, in conversationID: UUID) throws {
        guard FileManager.default.fileExists(atPath: conversationDirectory(id: conversationID).path) else { return }
        try withConversationLock(conversationID) {
            var messages = try loadMessages(conversationID: conversationID)
            guard let index = messages.firstIndex(where: {
                $0.id == request.id && $0.author == .agent(request.botID) && $0.toolRequest?.id == request.id
            }) else { return }
            messages[index].toolRequest = request
            try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
        }
    }

    public func sendAgentMessage(
        agentID: UUID,
        conversationID: UUID,
        body: String,
        attachmentIDs: [UUID] = [],
        share: UUID? = nil,
        toolRequest: ToolRequest? = nil,
        id: UUID = UUID(),
        now: Date = Date()
    ) throws -> ChatMessage {
        let name = try validatedName(body)
        guard let agent = try loadAgents().first(where: { $0.id == agentID }) else {
            throw WorkspaceError.missingAgent(agentID)
        }
        guard let conversation = try loadConversations().first(where: { $0.id == conversationID }),
              conversation.participantIDs.contains(agentID) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        if agent.archivedAt != nil { throw WorkspaceError.archivedBot(agent.displayName) }
        try requireActive(conversation)
        let availableAttachmentIDs = Set(try loadAttachments(conversationID: conversationID).map(\.id))
        guard Set(attachmentIDs).count == attachmentIDs.count,
              Set(attachmentIDs).isSubset(of: availableAttachmentIDs) else {
            throw WorkspaceError.invalidAttachment
        }
        var message = ChatMessage(
            id: id,
            conversationID: conversationID,
            author: .agent(agentID),
            body: name,
            createdAt: now,
            delivery: .delivered,
            attachmentIDs: attachmentIDs
        )
        message.share = share
        message.toolRequest = toolRequest
        try append(message, updatingActivity: true)
        return message
    }

    public func notificationRecipientIDs(for messages: [ChatMessage]) throws -> Set<UUID> {
        let conversationsByID = Dictionary(
            uniqueKeysWithValues: try loadConversations().map { ($0.id, $0) }
        )
        var recipientIDs = Set<UUID>()

        for message in messages {
            guard case .agent(let senderID) = message.author,
                  let conversation = conversationsByID[message.conversationID],
                  conversation.kind == .group else { continue }

            recipientIDs.formUnion(
                conversation.participantIDs.filter { $0 != senderID }
            )
        }

        return recipientIDs
    }

    /// `id` lets a sender that retries, such as a Hub device, keep one message.
    public func sendUserMessage(
        conversationID: UUID,
        body: String,
        attachmentIDs: [UUID] = [],
        task: TaskReference? = nil,
        share: UUID? = nil,
        id: UUID = UUID(),
        now: Date = Date(),
        interrupt: Bool = false
    ) throws -> ChatMessage {
        let text = try validatedName(body)
        let conversation = try loadConversation(id: conversationID)
        try requireActive(conversation)
        var message = ChatMessage(
            id: id,
            conversationID: conversationID,
            author: .user,
            body: text,
            createdAt: now,
            delivery: .queued,
            attachmentIDs: attachmentIDs
        )
        message.task = task
        message.share = share
        message.interrupt = interrupt ? true : nil
        try append(message, updatingActivity: true)
        return message
    }

    /// The call's card in the person's conversation with the bot they called.
    public func recordVoiceCall(agentID: UUID, conversationID: UUID, now: Date = Date()) throws -> ChatMessage {
        guard let conversation = try loadConversations().first(where: { $0.id == conversationID }),
              conversation.participantIDs.contains(agentID) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        try requireActive(conversation)
        var message = ChatMessage(conversationID: conversationID, author: .user, body: "Voice call",
                                  createdAt: now, delivery: .delivered)
        message.call = VoiceCallRecord(agentID: agentID)
        try append(message, updatingActivity: true)
        return message
    }

    public func finishVoiceCall(messageID: UUID, conversationID: UUID, lines: [VoiceCallLine], endedAt: Date) throws -> ChatMessage {
        try withConversationLock(conversationID) {
            var messages = try loadMessages(conversationID: conversationID)
            guard let index = messages.firstIndex(where: { $0.id == messageID }), messages[index].call != nil else {
                throw WorkspaceError.missingMessage(messageID)
            }
            messages[index].call?.lines = lines
            messages[index].call?.endedAt = endedAt
            try write(messages, to: conversationDirectory(id: conversationID).appendingPathComponent("messages.json"))
            return messages[index]
        }
    }

    /// Queue retries reuse the request UUID, so restarting after delivery never sends twice.
    public func sendSharedMessage(_ request: SharedRequest, files: [URL]) throws -> ChatMessage {
        guard let conversation = try loadConversations().first(where: { $0.id == request.conversationID }),
              request.filenames.count == files.count else { throw SharedInboxError.invalidRequest }
        try requireActive(conversation)
        return try withConversationLock(conversation.id) {
            var messages = try loadMessages(conversationID: conversation.id)
            if let existing = messages.first(where: { $0.id == request.id }) { return existing }
            var imported: [ConversationAttachment] = []
            do {
                for file in files {
                    imported.append(try importAttachment(from: file, into: conversation.id,
                        mediaType: Pictures.mediaType(forFilenameExtension: file.pathExtension) ?? "application/octet-stream"))
                }
                let message = ChatMessage(id: request.id, conversationID: conversation.id, author: .user,
                    body: request.body.isEmpty ? "Sent \(files.count) attachment\(files.count == 1 ? "" : "s")" : request.body,
                    delivery: .queued, attachmentIDs: imported.map(\.id))
                messages.append(message)
                try write(messages, to: conversationDirectory(id: conversation.id).appendingPathComponent("messages.json"))
                recordActivity(of: message)
                return message
            } catch {
                for attachment in imported { try? removeAttachment(attachment) }
                throw error
            }
        }
    }

    public func loadMessages(conversationID: UUID) throws -> [ChatMessage] {
        let file = conversationDirectory(id: conversationID).appendingPathComponent("messages.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        transcriptReads.add()
        return try read([ChatMessage].self, from: file)
    }

    /// The same, away from the main thread: a long history takes a while to read, and each read is all of it.
    public func readMessages(conversationID: UUID) async throws -> [ChatMessage] {
        try await Task.detached { try loadMessages(conversationID: conversationID) }.value
    }

    /// Changes whenever a conversation's messages do, without reading them. Nil while it has none.
    public func messagesStamp(conversationID: UUID) -> [Int64]? {
        FileRecordCache<ChatMessage>.stamp(directories: [], files: [
            conversationDirectory(id: conversationID).appendingPathComponent("messages.json").path])
    }

    private func validatedName(_ rawName: String) throws -> String {
        let value = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw WorkspaceError.emptyName }
        return value
    }

    private static func normalizedOptionalText(_ rawValue: String?) -> String? {
        let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        try AtomicFile.write(Self.encoder.encode(value), to: url)
    }

    private func read<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: url))
    }

    private func withConversationLock<Value>(_ id: UUID, operation: () throws -> Value) throws -> Value {
        let lockURL = conversationDirectory(id: id).appendingPathComponent(".messages.lock")
        return try withRepositoryLock(lockURL, operation: operation)
    }

    func withRepositoryLock<Value>(_ lockURL: URL, operation: () throws -> Value) throws -> Value {
        let descriptor = systemOpen(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { systemClose(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(descriptor, LOCK_UN) }
        return try operation()
    }
}

private struct PinnedConversations: Codable {
    var version = 1
    let conversationIDs: [UUID]
}

/// The groups' own notification levels left once those of deleted conversations are dropped.
public struct KeptConversationSettings: Sendable {
    public let notifications: GroupNotificationSettings
    public let notificationsChanged: Bool
}

/// How this Mac's own groups notify the person: each group's own level, and the one for groups that keep the default.
public struct GroupNotificationSettings: Codable, Equatable, Sendable {
    public var version = 1
    /// "all", "mentions" or "muted", for each group with a level of its own.
    public var levels: [UUID: String]
    /// For groups that keep the default: "all", or "mentions" for only when the person's name is mentioned.
    public var inGroups: String

    public init(levels: [UUID: String] = [:], inGroups: String = "all") {
        self.levels = levels
        self.inGroups = inGroups
    }
}

private struct ConversationReadState: Codable {
    let version: Int
    let unreadConversationIDs: Set<UUID>
    /// Missing in files from before Mentions only, which reads as none.
    let mentionedConversationIDs: Set<UUID>?

    init(unreadConversationIDs: Set<UUID>, mentionedConversationIDs: Set<UUID>) {
        version = 1
        self.unreadConversationIDs = unreadConversationIDs
        self.mentionedConversationIDs = mentionedConversationIDs.isEmpty ? nil : mentionedConversationIDs
    }
}

/// How often whole transcripts were read, and how often on the main thread, for tests.
final class TranscriptReads: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (all: 0, main: 0)

    var all: Int { lock.withLock { counts.all } }
    var onMainThread: Int { lock.withLock { counts.main } }

    func add() {
        let main = Thread.isMainThread
        lock.withLock { counts.all += 1; if main { counts.main += 1 } }
    }
}

/// Bots or conversations read from their folders, shared by the copies of one repository.
final class FileRecordCache<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: (stamp: [Int64], value: Value)] = [:]
    private var readCount = 0

    /// Folders read in full, for tests.
    var reads: Int { lock.withLock { readCount } }

    func read() { lock.withLock { readCount += 1 } }

    func value(at folder: String, stamp: [Int64]) -> Value? {
        lock.withLock { records[folder].flatMap { $0.stamp == stamp ? $0.value : nil } }
    }

    func store(_ value: Value, at folder: String, stamp: [Int64]) {
        lock.withLock { records[folder] = (stamp, value) }
    }

    /// What `load` makes of a file, asked again only once the file changed; nil when there is none.
    func value(ofFile path: String, load: () throws -> Value) rethrows -> Value? {
        guard let stamp = Self.stamp(directories: [], files: [path]) else { return nil }
        if let known = value(at: path, stamp: stamp) { return known }
        read()
        let value = try load()
        store(value, at: path, stamp: stamp)
        return value
    }

    /// A stamp that depends on what was read, taken again from the remembered copy.
    func value(at folder: String, matching stamp: (Value) -> [Int64]?) -> Value? {
        guard let record = lock.withLock({ records[folder] }), let current = stamp(record.value),
              current == record.stamp else { return nil }
        return record.value
    }

    func keep(_ folders: [String]) {
        let folders = Set(folders)
        lock.withLock { records = records.filter { folders.contains($0.key) } }
    }

    /// Forgets what is gone from one folder, leaving the others' entries.
    func keep(_ entries: [String], within folder: String) {
        let entries = Set(entries)
        // Only what is gone is touched: this runs for each conversation, over every conversation's entries.
        lock.withLock {
            for key in records.keys.filter({ $0.hasPrefix(folder) && !entries.contains($0) }) { records[key] = nil }
        }
    }

    /// The identity and type of each entry, without following links, and for files also
    /// their size and change time; nil when one is missing. Taken before reading, so a
    /// change made during a read shows up as a different stamp next time.
    static func stamp(directories: [String], files: [String]) -> [Int64]? {
        var stamp: [Int64] = []
        for (path, isFile) in directories.map({ ($0, false) }) + files.map({ ($0, true) }) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            stamp += [Int64(info.st_dev), Int64(truncatingIfNeeded: info.st_ino), Int64(info.st_mode)]
            if isFile { stamp += [Int64(info.st_size), Int64(info.changed.tv_sec), Int64(info.changed.tv_nsec)] }
        }
        return stamp
    }
}
