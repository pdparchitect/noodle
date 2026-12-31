// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import TerminalScreen

extension App {
    /// A space or a search narrows conversations, never the calls waiting for the person.
    var pendingApprovals: [ApprovalPanel.Row] {
        hubs.chats.flatMap { chats in
            chats.approvals.compactMap { bot, approval -> ApprovalPanel.Row? in
                guard bot.owner == nil else { return nil }
                let thread = chats.threads.first { $0.conversationID == approval.conversationID }
                return ApprovalPanel.Row(hub: chats.id, hubName: chats.hubName, bot: bot.id, botName: bot.draft.name,
                                         conversation: thread?.name ?? approval.conversationID.uuidString, approval: approval)
            }
        }.sorted { $0.approval.createdAt < $1.approval.createdAt }
    }

    func reviewApprovals() {
        approvals.open(pendingApprovals)
        if !approvals.reviewing { tell("No approvals waiting.") }
    }

    func handleApproval(_ key: Key) {
        guard let (row, approve) = approvals.handle(key, rows: pendingApprovals) else { return }
        perform { [self] in
            defer {
                approvals.finished(row.id)
                scheduleRedraw()
            }
            guard let chats = hubs.chats.first(where: { $0.id == row.id.hub }),
                  let bot = chats.bots.first(where: { $0.id == row.id.bot && $0.owner == nil }),
                  bot.approvals.contains(row.approval) else { return }
            guard chats.isConnected else { tell("Wait for the Hub to reconnect and try again."); return }
            try await chats.decide(row.approval, of: bot, approve: approve)
        }
    }

    /// Keep the call's input and the bot's reason off the lock screen.
    func announceApproval() {
        #if os(macOS) || os(Linux)
        let process = Process()
        #if os(macOS)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", #"display notification "A bot is waiting for your approval." with title "Noodle Terminal""#]
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/notify-send")
        process.arguments = ["Noodle Terminal", "A bot is waiting for your approval."]
        #endif
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] result in
            if result.terminationStatus != 0 { Task { @MainActor in self?.console.write("\u{7}") } }
        }
        do { try process.run(); return } catch {}
        #endif
        console.write("\u{7}")
    }
}
