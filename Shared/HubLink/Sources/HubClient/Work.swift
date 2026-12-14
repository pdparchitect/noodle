import Foundation
import HubLink

/// What bots work with, beyond chatting: the calls they hold for approval, the tasks they keep, the person's tool
/// connections and their being away. Each change shows once the Hub has it.
extension HubChats {
    // MARK: Approvals

    /// The calls the person's bots hold for their approval, oldest first.
    public var approvals: [(bot: LinkBot, approval: LinkApproval)] {
        bots.flatMap { bot in bot.approvals.map { (bot, $0) } }.sorted { $0.approval.createdAt < $1.approval.createdAt }
    }

    /// Approves or declines a call a bot holds; an approved one has run on the Hub once this returns.
    public func decide(_ approval: LinkApproval, of bot: LinkBot, approve: Bool) async throws {
        guard case .done = try await pairing.request(.decideApproval(LinkApprovalDecision(botID: bot.id, approvalID: approval.id,
                                                                                         approve: approve))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        if let index = bots.firstIndex(where: { $0.id == bot.id }) { bots[index].approvals.removeAll { $0.id == approval.id } }
    }

    // MARK: Tool connections

    /// The services the Hub offers ready to connect, in the order to show them.
    public func toolCatalog() async throws -> [LinkToolPreset] {
        guard case .toolCatalog(let presets) = try await pairing.request(.toolCatalog) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return presets
    }

    /// Adds a connection, or changes one of the person's; it reaches no bot until assigned.
    @discardableResult public func saveConnection(_ draft: LinkConnectionDraft) async throws -> LinkConnection {
        guard case .connection(let saved) = try await pairing.request(.saveConnection(draft)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try await loadConnections()
        return saved
    }

    /// Deletes a connection and its sign-in; the bots it was assigned to lose it.
    public func deleteConnection(_ connection: LinkConnection) async throws {
        guard case .done = try await pairing.request(.deleteConnection(id: connection.id)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        try await loadConnections()
    }

    /// Asks the Hub to sign a connection in. It sends back the page to open, which `onSignInPage` receives; the
    /// browser comes back to `redirect`, which goes to `finishSignIn`.
    public func startSignIn(_ connectionID: UUID, redirect: URL) async throws {
        try await pairing.signIn(connectionID: connectionID, redirect: redirect)
    }

    /// Hands the Hub the address the browser came back to, which carries the sign-in's answer.
    public func finishSignIn(_ connectionID: UUID, callback: URL) async throws {
        guard case .done = try await pairing.request(.finishSignIn(connectionID: connectionID, callback: callback)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
    }

    // MARK: Usage

    /// Tokens and cost between two moments, grouped as asked, with the plan limits that hold; an admin may ask for one
    /// person's or, leaving `person` out, everyone's.
    public func usage(from: Date, to: Date, by grouping: LinkUsageQuery.Grouping, person: String? = nil) async throws -> LinkUsageSummary {
        guard case .usage(let summary) = try await pairing.request(.usage(LinkUsageQuery(from: from, to: to, by: grouping, person: person))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return summary
    }

    // MARK: Away

    public func loadOwnerAway() async throws {
        guard case .ownerAway(let away) = try await pairing.request(.ownerAway) else { throw LinkError("The Hub sent an unexpected answer.") }
        if ownerAway != away { ownerAway = away }
    }

    /// Tells the person's bots when they will be back, with a note, or with nil that they are back.
    public func setOwnerAway(_ away: LinkOwnerAway?) async throws {
        guard case .ownerAway(let set) = try await pairing.request(.setOwnerAway(away)) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        ownerAway = set
    }
}

extension HubList {
    /// One of a bot's tasks, with its Hub and bot.
    public struct TaskRow: Identifiable, Equatable {
        public let row: Row
        public let task: LinkTask
        public var id: UUID { task.id }
    }

    /// The tasks the filter shows across every Hub: those waiting on the person first, then by priority, then the most
    /// recently changed.
    public func tasks(_ filter: TaskListFilter) -> [TaskRow] {
        guard filter != .hidden else { return [] }
        let all = shownChats.flatMap { chats in
            chats.bots.filter { $0.archivedAt == nil }.flatMap { bot in
                bot.tasks.map { TaskRow(row: Row(chats: chats, thread: .bot(bot)), task: $0) }
            }
        }
        let shown = filter == .waitingOnMe ? all.filter { Self.waitsOnYou($0.task) } : all
        return shown.sorted { lhs, rhs in
            let left = Self.waitsOnYou(lhs.task), right = Self.waitsOnYou(rhs.task)
            return left != right ? left : LinkTask.precedes(lhs.task, rhs.task)
        }
    }

    static func waitsOnYou(_ task: LinkTask) -> Bool { task.state == .waiting && task.waitingOn == .you }
}

/// A conversation's background, and a file sent on to another conversation, as the Mac and phone offer them.
extension HubChats {
    /// Sets one of Noodle's gradients as the conversation's background, by name, or none, for every device.
    public func setBackground(preset: String?, for thread: HubThread) async throws {
        guard case .background(let kept) = try await pairing.request(.setBackground(LinkBackgroundChoice(
            conversationID: thread.conversationID, preset: preset))) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        keep(kept, for: thread.conversationID)
    }

    /// A picture as the conversation's background, which the Hub checks and converts. A Hub that keeps only the
    /// gradients, such as Noodle Server off the Mac, says so.
    public func setBackground(file: URL, for thread: HubThread) async throws {
        keep(try await pairing.uploadBackground(file, to: thread.conversationID), for: thread.conversationID)
    }

    func keep(_ background: LinkBackground, for conversationID: UUID) {
        let kept: LinkBackground? = background == LinkBackground() ? nil : background
        if let index = bots.firstIndex(where: { $0.conversationID == conversationID }), bots[index].background != kept {
            bots[index].background = kept
        }
        if let index = groups.firstIndex(where: { $0.id == conversationID }), groups[index].background != kept {
            groups[index].background = kept
        }
    }

    /// Forward: a file of this Hub's conversation sent on, with words if any, to a bot or group of `chats`, which may
    /// be another Hub. It comes down here first and goes up there as a file of its own; the copy stays in the temporary
    /// folder, as a message that does not go through at once is sent again from it.
    public func forward(_ attachment: LinkAttachment, of message: LinkMessage, saying words: String = "", to target: HubThread,
                        in chats: HubChats) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Forwarding-\(UUID().uuidString)", isDirectory: true)
        let file = try await download(attachment, of: message, into: folder, by: "Noodle")
        try await chats.send(words, files: [file], to: target)
    }
}
