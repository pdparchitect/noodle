// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A small snapshot, without pictures, chat text, approval inputs or private item names.
/// The caller keeps each Hub's rows and time of last successful refresh together.
public struct LinkWidgetBot: Codable, Equatable, Sendable {
    public struct Request: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case task, approval, share, permission }
        public var kind: Kind
        public var id: UUID
        public var conversationID: UUID
        public var messageID: UUID?
        public var title: String?
        public var since: Date?
    }

    public var conversationID: UUID
    public var name: String
    public var latest: Date
    public var unread: Bool
    public var working: Bool
    public var waiting: Request?
    public var status: String?
    public var statusSetAt: Date?
    private var statusStaleAt: Date?

    public init?(bot: LinkBot, latest: Date?, unread: Bool) {
        guard bot.archivedAt == nil else { return nil }
        conversationID = bot.conversationID
        name = bot.draft.name
        self.latest = latest ?? bot.createdAt
        self.unread = unread
        working = bot.phase == .working
        guard bot.owner == nil else { return }
        waiting = bot.waitingForYou
        status = bot.status.map { String($0.prefix(180)) }
        statusSetAt = bot.statusSetAt
        statusStaleAt = bot.statusStaleAt
    }

    public static let workingLifetime: TimeInterval = 15 * 60

    public func shown(heardAt: Date, now: Date, privateDetails: Bool) -> Self {
        var row = self
        if now.timeIntervalSince(heardAt) >= Self.workingLifetime { row.working = false }
        if !privateDetails || now >= (statusStaleAt ?? .distantFuture) {
            row.status = nil
            row.statusSetAt = nil
        }
        if !privateDetails { row.waiting?.title = nil }
        return row
    }

    /// Stable sort retains the space's own order for ties.
    public static func latestFirst(_ a: Self, _ b: Self) -> Bool {
        func rank(_ bot: Self) -> Int { bot.waiting != nil ? 0 : bot.working ? 1 : 2 }
        return rank(a) == rank(b) ? a.latest > b.latest : rank(a) < rank(b)
    }
}

extension LinkBot {
    /// Only a structured request, never a guess from the wording of a message.
    public var waitingForYou: LinkWidgetBot.Request? {
        guard archivedAt == nil, owner == nil else { return nil }
        if showsTasks, let task = tasks.filter({ $0.state == .waiting && $0.waitingOn == .you }).min(by: LinkTask.precedes) {
            return .init(kind: .task, id: task.id, conversationID: task.conversationID, messageID: task.messageID,
                         title: String(task.title.prefix(180)), since: task.updatedAt)
        }
        if let approval = approvals.first {
            return .init(kind: .approval, id: approval.id, conversationID: approval.conversationID,
                         title: String(approval.tool.prefix(180)), since: approval.createdAt)
        }
        if let share = shares.first(where: { $0.needsAnswer }) {
            return .init(kind: .share, id: share.id, conversationID: conversationID, title: share.title, since: share.createdAt)
        }
        if let question = permissionQuestions?.first {
            return .init(kind: .permission, id: question.id, conversationID: conversationID,
                         title: String(question.title.prefix(180)))
        }
        return nil
    }
}
