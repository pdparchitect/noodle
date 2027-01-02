// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import BrowserBridge
import ComputerBridge
import HubLink
import SwiftUI
import NoodleCore
import NoodleRuntimeSettings

extension NoodleStore {
    /// Use the person's chat list across spaces, with this Mac's IDs for mirrored bots too.
    func profileGroups(of bot: UUID) -> [BotConversation] {
        guard agents.contains(where: { $0.id == bot }) else { return [] }
        let groups = conversations.filter { $0.kind == .group && $0.isShownHere && $0.keptOn == nil }
        return ProfileGroups.list(for: bot, in: groups, members: \.participantIDs,
                              archivedAt: \.archivedAt, lastMessageDate: lastMessageDate(of:))
    }

    /// Membership may have changed while the card was closing. A separate
    /// window leaves the original chat, Library or member editor where it was.
    func openProfileGroup(_ id: UUID, of bot: UUID) {
        guard profileGroups(of: bot).contains(where: { $0.id == id }) else { return }
        conversationWindows.present(id)
    }
}

/// Deliberately uses only the public record, never the workspace/backstory.
struct AgentProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(NoodleStore.self) private var store
    let agent: AgentRecord
    let edit: () -> Void
    var canOpenDirectMessage = false
    var reply: (() -> Void)? = nil
    var directMessage: (() -> Void)? = nil
    let openGroup: (UUID) -> Void
    @State private var showingGroups = false

    var body: some View {
        let groups = store.profileGroups(of: agent.id)
        if showingGroups && !groups.isEmpty {
            VStack(spacing: 14) {
                HStack {
                    Button { showingGroups = false } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to bot profile")
                    Spacer()
                    Text("Groups (\(groups.count))").font(.headline)
                }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(groups) { groupRow($0) }
                    }
                }
                .frame(height: min(360, CGFloat(groups.count) * 42))
            }
            .padding(20)
            .frame(width: 320)
            .background(ProfileOutsideClickDismissal { dismiss() })
        } else {
            ProfileCard(picture: AnyView(BotAvatar(agent: agent, size: 88)), name: agent.displayName, status: status,
                        description: ProfileCard.description(agent.publicDescription),
                        groups: groups.isEmpty ? nil : AnyView(groupSection(groups)), actions: actions,
                        closeLabel: "Close bot profile") { dismiss() }
        }
    }

    @ViewBuilder private func groupSection(_ groups: [BotConversation]) -> some View {
        if ProfileGroups.showsInline(count: groups.count) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Groups (\(groups.count))").font(.headline)
                ForEach(groups) { groupRow($0) }
            }
        } else {
            Button { showingGroups = true } label: {
                HStack {
                    Label("Groups (\(groups.count))", systemImage: "person.2")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Groups (\(groups.count))")
        }
    }

    private func groupRow(_ group: BotConversation) -> some View {
        let title = store.title(for: group)
        let time = SidebarTimestamp.text(for: store.lastMessageDate(of: group))
        return Button { openGroup(group.id) } label: {
            HStack(spacing: 8) {
                ConversationAvatar(participants: store.shownParticipants(for: group), isGroup: true, size: 30)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                Text(time).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("Open group \(title)")
        .accessibilityValue(time)
    }

    @MainActor private var status: AnyView? {
        guard let badge = ProfileStatusBadge.bot(current, heartbeat: TimeInterval(store.runtime.heartbeatConfiguration.intervalMinutes * 60))
        else { return nil }
        return current.archivedAt != nil ? AnyView(badge) : AnyView(badge.accessibilityLabel("Status: \(badge.text)"))
    }

    private var isShared: Bool { store.isShared(agent.id) }

    /// The bot as the store has it now, so Suspend and Unsuspend follow a change made here.
    private var current: AgentRecord { store.agents.first { $0.id == agent.id } ?? agent }

    /// The direct conversation a call would start in, while the bot can take one now and isn't already on it.
    private var callableConversation: BotConversation? {
        guard let direct = store.conversations.first(where: { $0.kind == .direct && $0.participantIDs == [agent.id] }),
              store.canCallNow(in: direct),
              store.voiceCalls.call?.conversationID != direct.id else { return nil }
        return direct
    }

    private var actions: [ProfileCardAction] {
        if current.archivedAt != nil {
            // A bot someone shared is only talked with.
            guard !isShared, let direct = store.conversations.first(where: { $0.kind == .direct && $0.participantIDs == [agent.id] })
            else { return [] }
            return ProfileCardAction.archived("Bot", deletionMessage: store.deletionMessage(for: direct),
                             unarchive: { _ = store.setArchived(false, agentID: agent.id) }, delete: { _ = store.delete(direct) })
        }
        var companions: [ProfileCardAction] = []
        let computers = store.runsHere(agent.id) ? store.computers.assigned(to: agent) : []
        if !computers.isEmpty {
            companions.append(.custom("computer", CompanionOpenButton(title: "Computer", systemImage: "desktopcomputer",
                items: computers.map { CompanionAssignmentItem(id: $0.id, name: $0.name, state: $0.state,
                    symbol: $0.symbol, colour: $0.colour, icon: $0.icon) }, reportError: { store.errorMessage = $0 }) { id in
                try await store.computers.open(ComputerLink.url(computer: id, terminal: nil, view: nil))
            }))
        }
        let browsers = store.runsHere(agent.id) ? store.browsers.assigned(to: agent) : []
        if !browsers.isEmpty {
            companions.append(.custom("browser", CompanionOpenButton(title: "Browser", systemImage: "globe",
                items: browsers.map { CompanionAssignmentItem(id: $0.id, name: $0.name, state: $0.paused ? "Paused" : "Ready",
                    symbol: $0.symbol, colour: $0.colour, icon: $0.icon) }, reportError: { store.errorMessage = $0 }) { id in
                try await store.browsers.open(BrowserLink.url(browser: id, tab: nil))
            }))
        }
        var actions: [ProfileCardAction] = []
        if let reply { actions.append(.reply(reply)) }
        if let directMessage { actions.append(.message(canOpen: canOpenDirectMessage, directMessage)) }
        if let conversation = callableConversation {
            actions.append(.call(agent.displayName) {
                store.startVoiceCall(in: conversation)
                // The call's controls are in its conversation, so show it.
                if let directMessage { directMessage() } else { dismiss() }
            })
        }
        actions += companions
        // A bot someone shared is only talked with.
        if !isShared {
            if store.runsHere(agent.id) || store.hubMirror(forAgent: agent.id) != nil {
                actions.append(.edit("Bot", edit))
            }
            actions.append(.usage {
                store.usage.agentFilter = agent.id
                openWindow(id: UsageView.windowID)
                dismiss()
            })
        }
        if current.archivedAt == nil, store.canSuspend(agent.id) {
            actions.append(.suspend(isSuspended: current.isSuspended(), noun: "Bot") { store.setSuspended(until: $0, agentID: agent.id) })
        }
        return actions
    }
}

/// A group's profile: what it is for and who is in it. `message` opens it from outside the conversation.
struct GroupProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(NoodleStore.self) private var store
    let group: BotConversation
    let edit: () -> Void
    var message: (() -> Void)? = nil

    var body: some View {
        var actions: [ProfileCardAction] = []
        if store.conversations.first(where: { $0.id == group.id })?.archivedAt != nil {
            actions = ProfileCardAction.archived("Group", deletionMessage: store.deletionMessage(for: group),
                                unarchive: { _ = store.setArchived(false, conversationID: group.id) }, delete: { _ = store.delete(group) })
        } else {
            if let message {
                actions.append(.button("Message", systemImage: "bubble.left.and.bubble.right", help: "Open Conversation", action: message))
            }
            actions.append(.button("Edit", systemImage: "pencil", help: "Edit Group", action: edit))
        }
        let deadline = store.conversation(withID: group.id)?.archiveAt.map(GroupArchiveChoice.detail)
        let status = store.isArchived(group) ? "Archived" : deadline
        return ProfileCard(picture: AnyView(ConversationAvatar(participants: store.shownParticipants(for: group), isGroup: true, size: 88)),
                           name: store.title(for: group),
                           status: status.map { AnyView(ProfileStatusBadge(text: $0, faded: store.isArchived(group))) },
                           description: ProfileCard.description(store.conversations.first { $0.id == group.id }?.publicDescription),
                           detail: store.participants(for: group).map(\.displayName).joined(separator: ", "),
                           actions: actions, closeLabel: "Close group profile") { dismiss() }
    }
}
