// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import CoreSpotlight
import HubLink
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Opening and calling run in the app. Sending goes straight to the Hub, as the share sheet does.

/// A bot or group, as the share sheet offers it.
struct ConversationEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Noodle Conversation",
        numericFormat: "\(placeholder: .int) Noodle conversations"
    )
    static let defaultQuery = ConversationQuery()

    /// A bot's is the one its widgets and Call Agent know it by.
    let id: String
    let name: String
    let isGroup: Bool
    /// Its Hub's name, when bots of several Hubs are offered.
    let hubName: String?
    var picture: Data?

    var displayRepresentation: DisplayRepresentation {
        let kind = isGroup ? "Group" : "Agent"
        return DisplayRepresentation(title: "\(name)", subtitle: "\(hubName.map { "\(kind), \($0)" } ?? kind)",
                                     image: picture.map { DisplayRepresentation.Image(data: $0) }
                                         ?? .init(systemName: isGroup ? "person.3.fill" : "person.crop.circle"))
    }
}

/// Every Hub's bots and groups, as the share sheet orders them.
struct ConversationQuery: EntityStringQuery {
    func entities(for identifiers: [ConversationEntity.ID]) async throws -> [ConversationEntity] {
        let all = await ShortcutConversations.all(identifiers: Set(identifiers))
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [ConversationEntity] {
        await ShortcutConversations.all(matching: string)
    }

    func suggestedEntities() async throws -> [ConversationEntity] { await ShortcutConversations.all() }
}

/// Draw only the share sheet avatars a query needs. Reuse them across queries, even
/// when the conversation's recency changes. Only SwiftUI drawing needs the main actor.
private actor ShortcutPictures {
    static let shared = ShortcutPictures()
    private var cache: [ShareTarget.Key: (group: Bool, faces: [BotFace], png: Data)] = [:]

    func keep(_ keys: Set<ShareTarget.Key>) {
        cache = cache.filter { keys.contains($0.key) }
    }

    func picture(of target: ShareTarget) async -> Data? {
        let faces = Array(target.faces.prefix(3))
        guard !faces.isEmpty else { return nil }
        if let saved = cache[target.key], saved.group == target.isGroup, saved.faces == faces { return saved.png }
        for face in faces {
            if let data = face.picture { _ = DecodedImages.picture(data) }
        }
        let image = await MainActor.run {
            let renderer = ImageRenderer(content: ConversationAvatar(target: target, size: 64))
            renderer.scale = 2
            return renderer.cgImage
        }
        guard let image, let png = UIImage(cgImage: image).pngData() else { return nil }
        cache[target.key] = (target.isGroup, faces, png)
        return png
    }
}

/// What the Shortcuts actions find and send, from what the app last left for the share sheet.
@MainActor enum ShortcutConversations {
    static func all(in hubs: URL? = AppGroup.hubs, matching string: String = "",
                    identifiers: Set<String>? = nil) async -> [ConversationEntity] {
        let term = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let conversations = found(in: hubs)
        await ShortcutPictures.shared.keep(Set(conversations.map { $0.target.key }))
        var results = [ConversationEntity]()
        for item in conversations {
            if Task.isCancelled { break }
            var entity = item.entity
            guard identifiers?.contains(entity.id) != false, term.isEmpty || entity.name.localizedStandardContains(term) else { continue }
            entity.picture = await ShortcutPictures.shared.picture(of: item.target)
            results.append(entity)
        }
        return results
    }

    /// The link that opens its chat.
    static func link(to id: ConversationEntity.ID, in hubs: URL? = AppGroup.hubs) throws -> WidgetLink {
        try conversation(id, in: hubs).link
    }

    /// Words, files or both. A file goes by its location when Shortcuts gives one.
    static func send(_ body: String, files: [IntentFile], to id: ConversationEntity.ID, in hubs: URL? = AppGroup.hubs) async throws {
        let found = try conversation(id, in: hubs)
        guard let hubs else { throw ConversationGone() }
        let outgoing = try files.map { file in
            let filename = file.filename.isEmpty ? "File" : file.filename
            if let url = file.fileURL { return try PickedFiles.copy(url, named: filename) }
            return try PickedFiles.store(file.data, named: filename,
                                         type: file.type ?? UTType(filenameExtension: (filename as NSString).pathExtension))
        }
        try await SharedSend.send(body, files: outgoing, to: found.target, hubs: hubs)
    }

    private struct Found {
        let entity: ConversationEntity
        let target: ShareTarget
        let link: WidgetLink
    }

    private static func conversation(_ id: ConversationEntity.ID, in hubs: URL?) throws -> Found {
        guard let found = found(in: hubs).first(where: { $0.entity.id == id }) else { throw ConversationGone() }
        return found
    }

    private static func found(in hubs: URL?) -> [Found] {
        guard let hubs else { return [] }
        let targets = ShareTargets.all(in: hubs)
        let namesHubs = Set(targets.map(\.key.hub)).count > 1
        // A widget's link names the Hub by its key, as spaces do, not by its folder.
        var spaces: [String: String] = [:]
        return targets.map { target in
            let space = spaces[target.key.hub] ?? CurrentHub.space(of: HubPairing(
                directory: hubs.appendingPathComponent(target.key.hub, isDirectory: true), deviceName: ""))
            spaces[target.key.hub] = space
            let link = WidgetLink(hub: space, conversationID: target.key.conversation)
            return Found(entity: ConversationEntity(id: WidgetBot.id(hub: space, conversationID: target.key.conversation),
                                                    name: target.name, isGroup: target.isGroup,
                                                    hubName: namesHubs ? target.hubName : nil),
                         target: target, link: link)
        }
    }
}

struct ConversationGone: LocalizedError {
    var errorDescription: String? { "That chat is no longer available. Open Noodle to see your agents." }
}

struct SendToAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Send to Agent"
    static let description = IntentDescription(
        "Send a message or files to a Noodle agent or group of agents. Replies appear in the conversation in Noodle.",
        searchKeywords: ["Send to Bot", "Send to a Bot", "Bot", "Send File", "Send and Open"]
    )

    @Parameter(
        title: "Agent or Group",
        description: "The agent or group of agents that should receive the message.",
        requestValueDialog: "Who should receive the message?"
    )
    var conversation: ConversationEntity

    @Parameter(
        title: "Message",
        description: "The question, instruction, or message to send.",
        requestValueDialog: "What would you like to send?"
    )
    var command: String?

    @Parameter(title: "Files", description: "Files to send with the message.")
    var files: [IntentFile]?

    @Parameter(title: "Open Chat", description: "Open the chat in Noodle after sending.", default: false)
    var opensConversation: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$command) to \(\.$conversation)") {
            \.$files
            \.$opensConversation
        }
    }

    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let files = files ?? []
        guard !text.isEmpty || !files.isEmpty else { throw $command.needsValueError("What would you like to send?") }
        try await ShortcutConversations.send(text, files: files, to: conversation.id)
        if opensConversation {
            let link = try ShortcutConversations.link(to: conversation.id)
            try await continueInForeground(alwaysConfirm: false)
            AgentOpening.shared.link = link
        }
        return .result(dialog: "Sent to \(conversation.name).")
    }
}

/// Opens the chat with a bot or group. It was Open Chat with Agent, for bots alone, in the widgets; the type and its
/// `bot` stay, and a bot keeps its ID, so Shortcuts made then still find the action and may keep their bot.
struct OpenAgentChatIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Chat"
    static let description = IntentDescription(
        "Open your chat with a Noodle agent or group of agents.",
        searchKeywords: ["Open Chat with Agent", "Open Chat with Bot", "Open Conversation", "Conversation", "Chat with Bot",
                         "Bot", "Group"]
    )

    @Parameter(title: "Agent or Group", requestValueDialog: "Which chat should Noodle open?")
    var bot: ConversationEntity?

    init() {}

    init(conversation: ConversationEntity?) { bot = conversation }

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$bot)") }

    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let bot else { throw $bot.needsValueError() }
        AgentOpening.shared.link = try ShortcutConversations.link(to: bot.id)
        return .result()
    }
}

/// Calls a bot, opening its chat; one that takes no calls just has its chat opened.
struct CallAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Call Agent"
    static let description = IntentDescription(
        "Call a Noodle agent. If it can't take calls, your chat with it opens instead.",
        searchKeywords: ["Call Bot", "Call a Bot", "Bot"]
    )

    @Parameter(title: "Agent", requestValueDialog: "Which agent should Noodle call?")
    var bot: BotEntity?

    init() {}

    init(bot: BotEntity?) { self.bot = bot }

    static var parameterSummary: some ParameterSummary { Summary("Call \(\.$bot)") }

    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let bot else { throw $bot.needsValueError() }
        AgentOpening.shared.open(try Shelf.bot(bot), action: .call)
        return .result()
    }
}

struct NoodleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenAgentChatIntent(),
            phrases: [
                "Open a chat in \(.applicationName)",
                "Open chat with \(\.$bot) in \(.applicationName)",
                "Open \(\.$bot) in \(.applicationName)",
                "Open my chat with \(\.$bot) in \(.applicationName)"
            ],
            shortTitle: "Open Chat",
            systemImageName: "bubble.left.and.bubble.right.fill"
        )
        AppShortcut(
            intent: SendToAgentIntent(),
            phrases: [
                "Send to an agent with \(.applicationName)",
                "Send to a bot with \(.applicationName)",
                "Send to \(\.$conversation) with \(.applicationName)",
                "Send a command with \(.applicationName)",
                "Message \(\.$conversation) with \(.applicationName)",
                "Tell \(\.$conversation) using \(.applicationName)"
            ],
            shortTitle: "Send a Message",
            systemImageName: "paperplane.fill"
        )
        AppShortcut(
            intent: OpenNoodletIntent(),
            phrases: ["Open noodlet \(\.$target) in \(.applicationName)"],
            shortTitle: "Open Noodlet",
            systemImageName: "square.grid.2x2"
        )
        AppShortcut(
            intent: CallAgentIntent(),
            phrases: [
                "Call an agent with \(.applicationName)",
                "Call a bot with \(.applicationName)",
                "Call \(\.$bot) with \(.applicationName)"
            ],
            shortTitle: "Call Agent",
            systemImageName: "phone.fill"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .teal
}
