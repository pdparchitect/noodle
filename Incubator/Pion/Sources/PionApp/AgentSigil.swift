// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
import NoodleRuntimeSettings
import HubWire
import SwiftUI

/// An agent's mark that opens its profile, as Noodle's bot pictures do: who it is, what it is doing,
/// and buttons to message it or edit it.
struct AgentProfileButton: View {
    let model: PionModel
    let agent: AgentRecord
    var size: CGFloat = 22
    var phase: AgentRuntimePhase?
    /// Inside a sheet, a message opens in a window of its own and editing is left to the sheet.
    var inSheet = false
    /// From Settings, as in Noodle: a message opens in a window of its own, beside Settings.
    var opensMessageInWindow = false
    /// Shows the name beside the mark, clickable with it.
    var showsName = false
    var label: AnyView?
    var edit: (() -> Void)?
    /// In a group, as in Noodle: Reply addresses the agent in the message field.
    var reply: (() -> Void)?
    @State private var showsProfile = false

    var body: some View {
        Button { showsProfile = true } label: {
            if let label {
                label
            } else if showsName {
                HStack(spacing: 4) {
                    AgentMark(agent: agent, size: size, phase: phase)
                    Text(agent.displayName).font(.caption)
                }
                .contentShape(Rectangle())
            } else {
                AgentMark(agent: agent, size: size, phase: phase).contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .help("Show \(agent.displayName)’s profile")
        .accessibilityLabel("Show profile for \(agent.displayName)")
        .popover(isPresented: $showsProfile, arrowEdge: .leading) {
            AgentProfilePopup(model: model, agent: agent, inSheet: inSheet, opensMessageInWindow: opensMessageInWindow,
                              edit: edit, reply: reply) { showsProfile = false }
        }
    }
}

/// An agent's profile card with what its buttons do, from its mark's popover or a mention's sheet.
struct AgentProfilePopup: View {
    let model: PionModel
    let agent: AgentRecord
    var inSheet = false
    var opensMessageInWindow = false
    var edit: (() -> Void)?
    var reply: (() -> Void)?
    let close: () -> Void
    @Environment(\.openWindow) private var openWindow
    @State private var pending: (() -> Void)?

    var body: some View {
        // Archived agents too, so the profile follows a change made in it.
        AgentProfile(model: model, agent: model.everyAgent.first { $0.id == agent.id } ?? agent,
                     reply: reply.map { reply in { finish(reply) } },
                     message: { finish {
                         guard let direct = model.directConversation(of: agent) else { return }
                         if inSheet || opensMessageInWindow { openWindow(id: "conversation", value: direct.id) } else { model.selection = direct.id }
                     } },
                     edit: inSheet ? nil : edit.map { edit in { finish(edit) } },
                     usage: { finish {
                         model.usage.agentFilter = agent.id
                         openWindow(id: UsageView.windowID)
                     } },
                     openComputer: { id in
                         try model.selectComputerFromProfile?(id)
                         openWindow(id: "main")
                     },
                     openBrowser: { id in
                         try model.selectBrowser?(id, nil)
                         openWindow(id: "main")
                     },
                     close: close)
            .onDisappear {
                // The popover detaches first, then the editor or conversation opens.
                if let pending { self.pending = nil; DispatchQueue.main.async(execute: pending) }
            }
    }

    private func finish(_ action: @escaping () -> Void) {
        pending = action
        close()
    }
}

/// Noodle's profile card, with Pion's mark; under the name, the status the agent set, or else what it is doing.
private struct AgentProfile: View {
    let model: PionModel
    let agent: AgentRecord
    let reply: (() -> Void)?
    let message: () -> Void
    let edit: (() -> Void)?
    let usage: () -> Void
    let openComputer: (UUID) throws -> Void
    let openBrowser: (UUID) throws -> Void
    let close: () -> Void
    @Environment(PionCalls.self) private var calls

    var body: some View {
        let phase = model.phase(of: agent)
        let heartbeat = TimeInterval(model.runtime.heartbeatConfiguration.intervalMinutes * 60)
        ProfileCard(picture: AnyView(AgentMark(agent: agent, size: 88, phase: phase)), name: agent.displayName,
                    status: AnyView(ProfileStatusBadge.bot(agent, heartbeat: heartbeat)
                        ?? ProfileStatusBadge(text: model.phaseDetail(of: agent) ?? phase.title, dot: phase.color,
                                              faded: true, isProblem: phase == .failed)),
                    description: ProfileCard.description(agent.publicDescription),
                    actions: actions, closeLabel: "Close agent profile", close: close)
    }

    private var actions: [ProfileCardAction] {
        if agent.archivedAt != nil {
            return ProfileCardAction.archived("Agent", deletionMessage: ConversationDeletion.message(name: agent.displayName, isDirect: true),
                             unarchive: { model.setArchived(false, agentID: agent.id) }, delete: { model.delete(agent: agent) })
        }
        var actions: [ProfileCardAction] = []
        if let reply { actions.append(.reply(reply)) }
        actions.append(.message(canOpen: model.directConversation(of: agent) != nil, message))
        if let callable {
            actions.append(.call(agent.displayName) {
                calls.startCall(in: callable)
                // The call's controls are in its conversation, so show it.
                message()
            })
        }
        let computers = model.computers.assigned(to: agent)
        if !computers.isEmpty, model.selectComputerFromProfile != nil, OrganisationStatus.shared.allows(.computers) {
            actions.append(.custom("computer", CompanionOpenButton(title: "Computer", systemImage: "desktopcomputer",
                items: computers.map { CompanionAssignmentItem(id: $0.id, name: $0.name, state: $0.state,
                    symbol: $0.symbol, colour: $0.colour, icon: $0.icon) },
                avatar: pionComputerAvatar, reportError: { model.problem = $0 }, open: { try openComputer($0) })))
        }
        let browsers = model.browsers.assigned(to: agent)
        if !browsers.isEmpty, model.selectBrowser != nil, OrganisationStatus.shared.allows(.browsers) {
            actions.append(.custom("browser", CompanionOpenButton(title: "Browser", systemImage: "globe",
                items: browsers.map { CompanionAssignmentItem(id: $0.id, name: $0.name, state: $0.paused ? "Paused" : "Ready",
                    symbol: $0.symbol, colour: $0.colour, icon: $0.icon) },
                avatar: pionBrowserAvatar, reportError: { model.problem = $0 }, open: { try openBrowser($0) })))
        }
        if let edit { actions.append(.edit("Agent", edit)) }
        actions.append(.usage(usage))
        if agent.archivedAt == nil {
            actions.append(.suspend(isSuspended: agent.isSuspended(), noun: "Agent") { model.setSuspended(until: $0, agent: agent) })
        }
        return actions
    }

    /// The agent's own conversation, while it can take a call and is not already on one, as in Noodle.
    private var callable: BotConversation? {
        guard let direct = model.directConversation(of: agent), calls.canCallNow(in: direct),
              calls.voiceCalls.call?.conversationID != direct.id else { return nil }
        return direct
    }
}

/// A group's profile, as in Noodle: its picture, what it is for, who is in it, and Edit.
struct GroupProfileButton<Label: View>: View {
    let model: PionModel
    let group: BotConversation
    let edit: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var showsProfile = false
    @State private var pending: (() -> Void)?

    var body: some View {
        Button { showsProfile = true } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help("Show \(group.displayName)’s profile")
            .accessibilityLabel("Show profile for \(group.displayName)")
            .popover(isPresented: $showsProfile, arrowEdge: .bottom) {
                ProfileCard(picture: AnyView(ConversationPicture(model: model, conversation: group, size: 88)),
                            name: model.title(of: group),
                            status: group.archivedAt != nil ? AnyView(ProfileStatusBadge(text: "Archived", faded: true)) : nil,
                            description: ProfileCard.description(group.publicDescription),
                            detail: model.members(of: group).map(\.displayName).joined(separator: ", "),
                            actions: actions,
                            closeLabel: "Close group profile") { showsProfile = false }
                    .onDisappear {
                        // The popover detaches first, then the editor opens.
                        if let pending { self.pending = nil; DispatchQueue.main.async(execute: pending) }
                    }
            }
    }

    private var actions: [ProfileCardAction] {
        guard group.archivedAt == nil else {
            return ProfileCardAction.archived("Group", deletionMessage: ConversationDeletion.message(name: model.title(of: group), isDirect: false, bots: "agents"),
                             unarchive: { model.setGroupArchived(false, id: group.id) }, delete: { _ = model.delete(group) })
        }
        return [.button("Edit", systemImage: "pencil", help: "Edit Group") { pending = edit; showsProfile = false }]
    }
}
