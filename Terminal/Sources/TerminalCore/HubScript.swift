// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink

/// Use just the saved pairing. Starting the chat model would also run its housekeeping and read tracking.
extension Script {
    @MainActor package func run(directory: URL, inputIsTerminal: Bool, outputIsTerminal: Bool) async throws {
        let output = ScriptOutput(json: json || !outputIsTerminal)
        let memberships = HubMemberships(directory: directory, deviceName: HubList.terminalDeviceName)
        let hubs = memberships.hubs.compactMap { pairing -> (HubPairing, HubInfo)? in
            guard let hub = pairing.hub else { return nil }
            return (pairing, HubInfo(id: hub.key.fingerprint.replacingOccurrences(of: " ", with: ""), name: hub.name, user: hub.userName))
        }
        if command == .hubs, options["--hub"] == nil {
            return try output.write(hubs.map(\.1), lines: hubs.map { $0.1.line })
        }
        guard !hubs.isEmpty else { throw ScriptFailure.unpaired }
        let (pairing, info) = try Self.choose(hubs, named: options["--hub"], kind: "Hub", id: { $0.1.id }, name: { $0.1.name })
        if command == .hubs { return try output.write([info], lines: [info.line]) }
        let session = HubScript(pairing: pairing, output: output, script: self)
        try await session.run(inputIsTerminal: inputIsTerminal)
    }
}

private struct HubInfo: Encodable {
    let id: String
    let name: String
    let user: String
    var line: String { "\(id)  \(name)  \(user)" }
}

private struct BotInfo: Encodable {
    let id: UUID
    let conversationID: UUID
    let name: String
    let phase: LinkBotPhase?
    let status: String?
    let pause: LinkBotPause?
    let suspendedUntil: Date?
    let archivedAt: Date?

    init(_ bot: LinkBot) {
        id = bot.id
        conversationID = bot.conversationID
        name = bot.draft.name
        phase = bot.phase
        status = bot.status
        pause = bot.pause
        suspendedUntil = bot.suspendedUntil
        archivedAt = bot.archivedAt
    }
}

private struct GroupInfo: Encodable {
    let id: UUID
    let name: String
    let botIDs: [UUID]
    let leadID: UUID?
}

private struct Pending: Encodable {
    let botID: UUID
    let bot: String
    let approval: LinkApproval

    var line: String {
        let call = approval
        return "\(call.id)  \(bot)  \(call.conversationID)  \(call.providerTitle) · \(call.tool)  \(call.input)  Bot’s reason: \(call.reason)"
    }
}

struct Catalog {
    let bots: [LinkBot]
    let groups: [LinkGroup]

    func thread(_ name: String) throws -> HubThread {
        let threads = bots.map(HubThread.bot) + groups.map(HubThread.group)
        if let id = UUID(uuidString: name), let match = threads.first(where: { $0.conversationID == id }) { return match }
        return try Script.choose(threads, named: name, kind: "bot or group", id: { $0.id.uuidString }, name: { $0.name })
    }

    func members(_ thread: HubThread) -> [LinkBot] {
        if let bot = thread.bot { return [bot] }
        let ids = Set(thread.group?.draft.botIDs ?? [])
        return bots.filter { ids.contains($0.id) }
    }

    func line(_ message: LinkMessage) -> String {
        let author: String
        switch message.author {
        case .you: author = "You"
        case .system: author = "System"
        case .bot(let id): author = bots.first { $0.id == id }?.draft.name ?? id.uuidString
        }
        let files = message.attachments.map { " [\($0.filename)]" }.joined()
        return "\(message.createdAt.ISO8601Format())  \(message.id)  \(author)  \(message.body)\(files)"
    }
}

@MainActor struct HubScript {
    let pairing: HubPairing
    let output: ScriptOutput
    let script: Script
    static let unexpected = ScriptFailure.refused("Unexpected answer from the Hub.")

    func catalog() async throws -> Catalog {
        var bots: [LinkBot] = [], groups: [LinkGroup] = []
        if script.command != .groups {
            guard case .bots(let listed) = try await pairing.request(.bots) else { throw Self.unexpected }
            bots = listed
        }
        if ![.bots, .approvals, .kick].contains(script.command) {
            guard case .groups(let listed) = try await pairing.request(.groups) else { throw Self.unexpected }
            groups = listed
        }
        return Catalog(bots: bots, groups: groups)
    }

    func page(_ conversation: UUID, before: Int? = nil, after: Int? = nil, limit: Int = 50) async throws -> LinkMessages {
        let request = LinkMessagePage(conversationID: conversation, before: before, after: after, limit: limit)
        guard case .messages(let page) = try await pairing.request(.messagePage(request)),
              page.messages.allSatisfy({ $0.conversationID == conversation }) else { throw Self.unexpected }
        return page
    }

    func run(inputIsTerminal: Bool) async throws {
        let catalog = try await catalog()
        switch script.command {
        case .hubs: return
        case .bots:
            try show(catalog.bots)
        case .groups:
            let groups = catalog.groups.map { GroupInfo(id: $0.id, name: $0.draft.name, botIDs: $0.draft.botIDs, leadID: $0.draft.leadID) }
            try output.write(groups, lines: groups.map { "\($0.id)  \($0.name)  \($0.botIDs.count) bots" })
        case .approvals:
            let pending = catalog.bots.filter { $0.owner == nil }.flatMap { bot in
                bot.approvals.map { Pending(botID: bot.id, bot: bot.draft.name, approval: $0) }
            }.sorted { $0.approval.createdAt < $1.approval.createdAt }
            try output.write(pending, lines: pending.map(\.line))
        case .send:
            let thread = try catalog.thread(script.target ?? "")
            try await send(to: thread, inputIsTerminal: inputIsTerminal)
        case .kick:
            let bot = try Script.choose(catalog.bots, named: script.target, kind: "bot",
                                        id: { $0.id.uuidString }, name: { $0.draft.name })
            try await kick(bot)
        case .messages, .status, .watch:
            let thread = try catalog.thread(script.target ?? "")
            switch script.command {
            case .status: try show(catalog.members(thread))
            case .watch: try await watch(thread, catalog: catalog)
            default:
                let result = try await page(thread.conversationID, before: script.before, after: script.after, limit: script.limit)
                let start = result.start ?? max(0, result.count - result.messages.count)
                try output.write(result, lines: ["Start \(start) · \(result.count) total"] + result.messages.map(catalog.line))
            }
        }
    }

    private func show(_ bots: [LinkBot]) throws {
        try output.write(bots.map(BotInfo.init), lines: bots.map {
            "\($0.id)  \($0.draft.name)  \($0.archivedAt == nil ? $0.activity ?? "unknown" : "archived")"
        })
    }
}
