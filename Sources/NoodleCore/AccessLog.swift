// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

/// What the person lets bots do in Noodle on a Mac, for whoever looks after the Mac to find who was given what: a bot's
/// access widened or narrowed, a folder shared with it or taken back, and its calls to a tool approved or declined, one
/// by one or for a while. Bots go by ID and name, and people by name; a folder's path stays private, and what a call
/// would send, a login or anything a bot said is never written.
public enum AccessLog {
    static let logger = ProductLog(.app, .access)

    /// A bot's access as the person granted it in Settings, whatever the organisation allows now: unrestricted or
    /// restricted, with or without its harness account's apps. Nothing is written when it did not change.
    public static func accessChanged(_ agent: AgentRecord, from before: AgentAccessConfiguration, to after: AgentAccessConfiguration) {
        let old = (unrestricted: before.isGranted(for: agent), apps: before.appsEnabled(for: agent))
        let new = (unrestricted: after.isGranted(for: agent), apps: after.appsEnabled(for: agent))
        guard old != new else { return }
        let widened = (new.unrestricted || !old.unrestricted) && (new.apps || !old.apps)
        let narrowed = (old.unrestricted || !new.unrestricted) && (old.apps || !new.apps)
        let event = widened ? "access-widened" : narrowed ? "access-narrowed" : "access-changed"
        func access(_ value: (unrestricted: Bool, apps: Bool)) -> String {
            (value.unrestricted ? "unrestricted" : "restricted") + (value.apps ? "+apps" : "")
        }
        let harness = agent.harnessIdentifier.map { " harness=" + oneLine($0) } ?? ""
        logger.notice("\(event, privacy: .public) \(bot(agent.id, agent.displayName) + harness, privacy: .public) from=\(access(old), privacy: .public) to=\(access(new), privacy: .public)")
    }

    /// The folders a bot was given, directly or by `group`, going from `old` to `new`: one line for each folder shared,
    /// taken back or changed between read only and read and write.
    public static func foldersChanged(bot id: UUID, name: String?, from old: [AgentFolder], to new: [AgentFolder], group: UUID? = nil) {
        let who = bot(id, name) + (group.map { " group=" + $0.uuidString.lowercased() } ?? "")
        func access(_ folder: AgentFolder) -> String { folder.writable ? "read-write" : "read-only" }
        for folder in new {
            if let was = old.first(where: { $0.path == folder.path }) {
                guard was.writable != folder.writable else { continue }
                logger.notice("folder-access-changed \(who, privacy: .public) folder=\(oneLine(folder.path)) from=\(access(was), privacy: .public) to=\(access(folder), privacy: .public)")
            } else {
                logger.notice("folder-shared \(who, privacy: .public) folder=\(oneLine(folder.path)) access=\(access(folder), privacy: .public)")
            }
        }
        for folder in old where !new.contains(where: { $0.path == folder.path }) {
            logger.notice("folder-unshared \(who, privacy: .public) folder=\(oneLine(folder.path)) access=\(access(folder), privacy: .public)")
        }
    }

    /// A group's folders for each bot they reach, from `before` to `after`, nil being no group: a bot joining or leaving,
    /// or the group's folders changing.
    public static func groupFoldersChanged(from before: BotConversation?, to after: BotConversation?, name: (UUID) -> String?) {
        guard let group = (after ?? before)?.id else { return }
        let was = before?.participantIDs ?? [], now = after?.participantIDs ?? []
        for bot in now + was.filter({ !now.contains($0) }) {
            foldersChanged(bot: bot, name: name(bot), from: was.contains(bot) ? before?.sharedFolders ?? [] : [],
                           to: now.contains(bot) ? after?.sharedFolders ?? [] : [], group: group)
        }
    }

    /// The person's decision on a bot's held call, or a call run at once under their approval of its tool for a while.
    public static func decided(_ approval: AgentApproval, approved: Bool, bot id: UUID, name: String?) {
        let grant = approval.grantedUntil.map { " grant-until=" + timestamp($0) } ?? ""
        logger.notice("\(approved ? "approval-given" : "approval-declined", privacy: .public) \(bot(id, name), privacy: .public) \(call(approval.provider, approval.tool), privacy: .public) approval=\(approval.id.uuidString.lowercased(), privacy: .public) by=\(oneLine(approval.decidedBy ?? "unknown"), privacy: .public)\(grant, privacy: .public)")
    }

    /// Why the person's approval of a tool's calls for a while ended before its time.
    enum GrantEnd: String {
        /// Stop Auto-Approving.
        case revoked = "stop-auto-approving"
        case botRemoved = "bot-archived-or-deleted"
    }

    static func grantStarted(_ grant: AgentApprovalGrant, minutes: Int) {
        logger.notice("approval-grant-started \(bot(grant.agentID, nil), privacy: .public) \(call(grant.provider, grant.tool), privacy: .public) by=\(oneLine(grant.grantedBy), privacy: .public) minutes=\(minutes) until=\(timestamp(grant.until), privacy: .public)")
    }

    /// `reason` is nil for one whose time ran out.
    static func grantEnded(_ grant: AgentApprovalGrant, minutes: Int, reason: GrantEnd?) {
        let reason = reason.map { " reason=" + $0.rawValue } ?? ""
        logger.notice("\(reason.isEmpty ? "approval-grant-ended" : "approval-grant-revoked", privacy: .public) \(bot(grant.agentID, nil), privacy: .public) \(call(grant.provider, grant.tool), privacy: .public) minutes=\(minutes) until=\(timestamp(grant.until), privacy: .public)\(reason, privacy: .public)")
    }

    private static func bot(_ id: UUID, _ name: String?) -> String {
        "bot=\(id.uuidString.lowercased())" + (name.map { " name=" + oneLine($0) } ?? "")
    }

    private static func call(_ provider: String, _ tool: String) -> String { "provider=\(oneLine(provider)) tool=\(oneLine(tool))" }

    /// A name read from a bot, a person or a tool's server must not start a line of its own.
    private static func oneLine(_ text: String) -> String { text.components(separatedBy: .newlines).joined(separator: " ") }

    private static func timestamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
