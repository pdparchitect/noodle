// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntimeSettings

/// Shares avatar, profile, and editor behavior across settings and group drafts.
struct AgentProfileButton: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let agent: AgentRecord
    var size: CGFloat = 32
    var showsShadow = false
    var opensMessageInSeparateWindow = false
    var label: AnyView?
    @State private var showsProfile = false
    @State private var pendingAction: ProfileAction?
    @State private var editingAgent: AgentRecord?

    private enum ProfileAction {
        case message, edit, group(UUID)
    }

    private var directConversation: BotConversation? {
        store.conversations.first { $0.kind == .direct && $0.participantIDs == [agent.id] }
    }

    var body: some View {
        Button { showsProfile = true } label: {
            if let label { label } else {
                BotAvatar(agent: agent, size: size, showsShadow: showsShadow)
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .help("Show \(agent.displayName)’s profile")
        .accessibilityLabel("Show profile for \(agent.displayName)")
        .popover(isPresented: $showsProfile, arrowEdge: .leading) {
            AgentProfileSheet(
                agent: agent,
                edit: { dismissProfile(for: .edit) },
                canOpenDirectMessage: directConversation != nil,
                directMessage: { dismissProfile(for: .message) },
                openGroup: { dismissProfile(for: .group($0)) }
            )
            .onDisappear(perform: finishProfileAction)
        }
        .sheet(item: $editingAgent) { agent in
            EditBotSheet(agent: agent)
                .environment(store)
                .noodleSheetSizing()
        }
    }

    private func dismissProfile(for action: ProfileAction) {
        pendingAction = action
        showsProfile = false
    }

    private func finishProfileAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        // Allow the popover to detach before presenting an editor or focusing a chat.
        DispatchQueue.main.async {
            switch action {
            case .group(let id):
                store.openProfileGroup(id, of: agent.id)
            case .message:
                guard let conversation = directConversation else { return }
                if opensMessageInSeparateWindow || !store.conversationWindows.focus(conversation.id) {
                    openWindow(id: "conversation", value: conversation.id)
                }
            case .edit:
                editingAgent = store.agents.first { $0.id == agent.id }
            }
        }
    }
}

/// A group's picture, opening its profile as a bot's does.
struct GroupProfileButton: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let group: BotConversation
    var size: CGFloat = 32
    @State private var showsProfile = false
    @State private var pendingAction: ProfileAction?
    @State private var editingGroup: BotConversation?

    private enum ProfileAction {
        case message, edit
    }

    var body: some View {
        Button { showsProfile = true } label: {
            ConversationAvatar(participants: store.shownParticipants(for: group), isGroup: true, size: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Show \(group.displayName)’s profile")
        .accessibilityLabel("Show profile for \(group.displayName)")
        .popover(isPresented: $showsProfile, arrowEdge: .leading) {
            GroupProfileSheet(group: group, edit: { dismissProfile(for: .edit) }, message: { dismissProfile(for: .message) })
                .onDisappear(perform: finishProfileAction)
        }
        .sheet(item: $editingGroup) { group in
            GroupInfoSheet(conversation: group)
                .environment(store)
                .noodleSheetSizing()
        }
    }

    private func dismissProfile(for action: ProfileAction) {
        pendingAction = action
        showsProfile = false
    }

    private func finishProfileAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        // Allow the popover to detach before presenting an editor or opening a window.
        DispatchQueue.main.async {
            switch action {
            case .message:
                if !store.conversationWindows.focus(group.id) { openWindow(id: "conversation", value: group.id) }
            case .edit:
                editingGroup = store.conversations.first { $0.id == group.id }
            }
        }
    }
}
