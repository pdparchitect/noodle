// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import HubLink
import NoodleBrand
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings
import NoodleSettingsUI
import RookCore
import SwiftUI

/// Gives Noodle's shared Harness, Agents and Tools settings what they need from Rook.
@MainActor @Observable final class RookSettingsHost: BotSettingsHost {
    enum Tab: Hashable { case general, conversation, harnesses, agents, groups, storage, keybindings, permissions, hub, updates }

    let model: RookModel
    let setup: HarnessSetupController
    let connectionsController: ToolConnectionsController
    var selectedTab: Tab = .general
    var agentBeingEdited: AgentRecord?
    var agentEditorTab = AgentEditorTab.general

    init(model: RookModel) {
        self.model = model
        connectionsController = model.connectionsController
        setup = HarnessSetupController(versionChecker: HarnessVersionChecker(),
                                       installer: ManagedHarnessInstaller(store: model.repository.managedHarnesses),
                                       profiles: model.repository.harnessProfiles)
        setup.subscriptionUsage = model.runtime.subscriptionUsage
        model.runtime.connectSignIns(setup: setup, profiles: model.harnessProfiles, repository: model.repository) { [weak self] in
            self?.agents ?? []
        }
    }

    var runtime: AgentRuntimeCoordinator { model.runtime }
    var repository: WorkspaceRepository { model.repository }
    var harnessProfiles: HarnessProfilesController { model.harnessProfiles }
    var agents: [AgentRecord] { model.agents }

    func deleteHarnessProfile(_ profile: HarnessProfile) {
        do { try removeHarnessProfile(profile) } catch { model.problem = error.localizedDescription }
    }

    var harnessSetup: HarnessSetupController { setup }
    /// The agent's mark, opening its profile as Noodle's bot pictures do here.
    func botProfileButton(_ agent: AgentRecord) -> AnyView {
        AnyView(AgentProfileButton(model: model, agent: agent, size: 32, phase: model.phase(of: agent), opensMessageInWindow: true) {
            self.agentEditorTab = .general
            self.agentBeingEdited = self.model.agent(agent.id) ?? agent
        })
    }
    func botRuntimeEditor(_ agent: AgentRecord) -> AnyView {
        AnyView(Button("Edit Runtime…") { self.agentEditorTab = .runtime; self.agentBeingEdited = agent }.buttonStyle(.accentLink))
    }
    func canArchive(_ agent: AgentRecord) -> Bool { true }
    func setArchived(_ archived: Bool, agent: AgentRecord) { model.setArchived(archived, agentID: agent.id) }
    func refreshCompanionSkills() {}
    func openCompanionLibrary(_ app: CompanionApp) async throws {}
}

struct RookSettingsView: View {
    @Bindable var host: RookSettingsHost
    @ObservedObject private var appUpdater = AppUpdater.shared
    @Environment(\.rookComputers) private var computers
    @State private var permissions = AppPermissionChecker(permissions: [.microphone, .screenRecording, .notifications])
    /// As Noodle's: wide enough for every tab in the toolbar, none left in its overflow menu.
    private static let width: CGFloat = 740

    var body: some View {
        SettingsTabView(selection: $host.selectedTab) {
            RuntimeGeneralSettings(member: "agent", nameStyleKey: RookModel.agentNameStyleKey,
                                   defaultNameStyle: RookModel.defaultAgentNameStyle,
                                   groupNotifications: Binding(get: { host.model.groupNotifications },
                                                                 set: { host.model.groupNotifications = $0 }),
                                   keepRunning: AnyView(MenuBarSection(model: host.model)), runtime: host.model.runtime)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(RookSettingsHost.Tab.general)
            ChatSettingsView(member: "agent")
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Conversation", systemImage: "bubble.left.and.bubble.right") }
                .tag(RookSettingsHost.Tab.conversation)
            HarnessesSettingsView(store: host, setup: host.setup)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Harness", systemImage: "terminal") }
                .tag(RookSettingsHost.Tab.harnesses)
            // Archived agents too, so one can be brought back.
            BotsSettingsView(store: host, agents: host.model.everyAgent)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Agents", systemImage: "sparkles") }
                .tag(RookSettingsHost.Tab.agents)
            GroupsSettingsView(model: host.model)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Groups", systemImage: "person.3") }
                .tag(RookSettingsHost.Tab.groups)
            // Noodle Computer's own Storage pane: what the computers take up, and reclaiming it.
            if let computers {
                StorageView(model: computers.store)
                    .settingsContentSize(width: Self.width)
                    .tabItem { Label("Storage", systemImage: "internaldrive") }
                    .tag(RookSettingsHost.Tab.storage)
            }
            KeybindingsSettingsView(sections: [
                KeybindingsSection(title: "Conversations", actions: [RookShortcuts.newMission, RookShortcuts.newGroup, RookShortcuts.newAgent,
                                                                     RookShortcuts.searchConversations, RookShortcuts.commandPalette,
                                                                     RookShortcuts.capture, RookShortcuts.recordVoice, RookShortcuts.call, RookShortcuts.stop]),
                KeybindingsSection(title: "Missions", actions: [RookShortcuts.showInspector, RookShortcuts.closeMission]),
                KeybindingsSection(title: "Windows", actions: [RookShortcuts.usage, .showTasks]),
                KeybindingsSection(title: "Annotations", actions: [RookShortcuts.annotateSelection, RookShortcuts.annotateRegion,
                                                                   RookShortcuts.saveAnnotation],
                                   footer: "Select conversation text to add an annotation, or annotate a region of the Rook window. The same shortcuts work in attachment previews. Escape cancels an annotation."),
            ])
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Keybindings", systemImage: "keyboard") }
                .tag(RookSettingsHost.Tab.keybindings)
            // Noodle's own pane; Rook asks only for what voice messages, capture and notifications need.
            PermissionsSettingsView(checker: permissions)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Permissions", systemImage: "hand.raised") }
                .tag(RookSettingsHost.Tab.permissions)
            // The champion's own devices, such as Noodle on their phone or another Mac, and what they see.
            Form {
                ThisMacHubSections(thisMac: host.model.thisMac, member: "agent",
                                   conversations: host.model.conversations.filter { $0.archivedAt == nil },
                                   look: SharedConversationLook(title: host.model.title(of:), detail: { conversation in
                                       let model = host.model
                                       let about = conversation.kind == .direct
                                           ? model.agent(conversation.participantIDs.first)?.publicDescription ?? ""
                                           : conversation.publicDescription ?? ""
                                       // A group without a description is known by its agents.
                                       guard about.isEmpty, conversation.kind == .group else { return about }
                                       return model.members(of: conversation).map(\.displayName).joined(separator: ", ")
                                   }) { conversation in
                                       AnyView(ConversationPicture(model: host.model, conversation: conversation, size: 28))
                                   })
            }
                .formStyle(.grouped)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Hub", systemImage: "server.rack") }
                .tag(RookSettingsHost.Tab.hub)
            UpdatesSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                .tag(RookSettingsHost.Tab.updates)
        }
        .background(SettingsTabBadge(counts: ["Harness": host.harnessesNeedingAttention(host.setup),
                                              "Tools": host.toolsNeedingAttention,
                                              "Permissions": permissions.needingAttention,
                                              "Update": appUpdater.availableVersion == nil ? 0 : 1]))
        // Check on opening Settings so the tabs are badged before they are selected.
        .onAppear {
            appUpdater.probeForUpdate()
            permissions.refresh()
        }
        .sheet(item: $host.agentBeingEdited) { agent in
            AgentEditorSheet(model: host.model, agent: host.model.agent(agent.id) ?? agent, initialTab: host.agentEditorTab)
        }
        .task { await host.setup.refreshAll(host.runtime) }
    }
}

/// Noodle's Settings › Groups, with Rook's group mark; Missions close rather than archive.
private struct GroupsSettingsView: View {
    let model: RookModel

    var body: some View {
        GroupsSettingsList(
            groups: model.groupsInSettings, members: "agents",
            // An archived group's mark, grayed, opens its profile: Unarchive and Delete.
            picture: { group in
                let mark = GroupSigil(members: model.members(of: group).map(\.id), size: 32)
                guard group.archivedAt != nil else { return AnyView(mark) }
                return AnyView(GroupProfileButton(model: model, group: group, edit: {}) { mark }.grayscale(1))
            },
            subtitle: { group in
                group.participantIDs.compactMap { id in model.everyAgent.first { $0.id == id }?.displayName }.joined(separator: ", ")
            },
            archived: { group in Binding(get: { group.archivedAt != nil }, set: { model.setGroupArchived($0, id: group.id) }) })
    }
}
