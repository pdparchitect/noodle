// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodletRuntime
import SwiftUI
import NoodleBrand
import NoodleCore
import HubLink
import NoodleSettingsUI
import NoodleRuntime
import NoodleRuntimeSettings

enum NoodleSettingsTab: Hashable {
    case general, chat, harnesses, bots, groups, mcps, keybindings, permissions, companions, hub, updates
}

struct NoodleSettingsView: View {
    @Environment(NoodleStore.self) private var store
    private let companionUpdates = CompanionUpdateChecker.shared
    private let permissions = AppPermissionChecker.shared
    @ObservedObject private var appUpdater = AppUpdater.shared
    // Owned by the store so the Harness tab is badged before it is selected.
    private var harnessSetup: HarnessSetupController { store.harnessSetup }

    /// Wide enough for every tab in the toolbar, none left in its overflow menu.
    private static let width: CGFloat = 740

    var body: some View {
        @Bindable var store = store

        SettingsTabView(selection: $store.selectedSettingsTab) {
            GeneralSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
                .tag(NoodleSettingsTab.general)
            ChatSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem {
                    Label("Conversation", systemImage: "bubble.left.and.bubble.right")
                }
                .tag(NoodleSettingsTab.chat)
            HarnessesSettingsView(store: store, setup: harnessSetup)
                .settingsContentSize(width: Self.width)
                .tabItem {
                    Label("Harness", systemImage: "terminal")
                }
                .tag(NoodleSettingsTab.harnesses)
            BotsSettingsView(store: store, agents: store.configurableAgents)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Bots", systemImage: "sparkles") }
                .tag(NoodleSettingsTab.bots)
            GroupsSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Groups", systemImage: "person.3") }
                .tag(NoodleSettingsTab.groups)
            ToolConnectionsSettingsView(store: store) { ImageGenerationSettingsRow(controller: store.imageGeneration) }
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Tools", systemImage: "puzzlepiece.extension") }
                .tag(NoodleSettingsTab.mcps)
            KeybindingsSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Keybindings", systemImage: "keyboard") }
                .tag(NoodleSettingsTab.keybindings)
            PermissionsSettingsView { HubNoodletGrantsSection() }
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Permissions", systemImage: "hand.raised") }
                .tag(NoodleSettingsTab.permissions)
            CompanionAppsSettingsView(store: store)
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Companions", systemImage: "square.stack.3d.up") }
                .tag(NoodleSettingsTab.companions)
            HubSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Hub", systemImage: "server.rack") }
                .tag(NoodleSettingsTab.hub)
            UpdatesSettingsView()
                .settingsContentSize(width: Self.width)
                .tabItem { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                .tag(NoodleSettingsTab.updates)
        }
        .background(SettingsTabBadge(counts: ["Harness": store.harnessesNeedingAttention(harnessSetup),
                                              "Tools": store.toolsNeedingAttention,
                                              "Permissions": permissions.needingAttention,
                                              "Companions": companionUpdates.updates.count,
                                              "Update": appUpdater.availableVersion == nil ? 0 : 1]))
        // Check on opening Settings so the tabs are badged before they are selected.
        .onAppear {
            companionUpdates.refresh(CompanionApp.installedApps())
            appUpdater.probeForUpdate()
            permissions.refresh()
        }
        .task { await harnessSetup.refreshAll(store.runtime) }
    }
}

struct GeneralSettingsView: View {
    @Environment(NoodleStore.self) private var store

    var body: some View {
        @Bindable var store = store
        RuntimeGeneralSettings(member: "bot", nameStyleKey: BotNameStyle.defaultsKey, defaultNameStyle: .real,
                               groupNotifications: $store.groupNotifications,
                               groupLevels: AnyView(GroupNotificationLevelsSection().environment(store)), runtime: store.runtime)
    }
}

/// The groups with a Notifications level of their own, each with where it is kept and its level, and a way to put
/// them all back on the default, here and on each joined Hub.
private struct GroupNotificationLevelsSection: View {
    @Environment(NoodleStore.self) private var store
    @State private var confirmingReset = false

    var body: some View {
        let groups = store.groupsWithOwnNotifications
        Section("Groups with Their Own Notifications") {
            if groups.isEmpty {
                Text("Every group uses the default.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(groups) { group in
                    NotificationsPicker(chosen: Binding(get: { group.level },
                                                        set: { store.setNotifications($0, conversationID: group.id) }),
                                        defaultIsMentions: store.defaultNotifications(of: group.id) == .mentions) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name)
                            Text(group.place)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("Reset All to Default") { confirmingReset = true }
                        .buttonStyle(.accentLink)
                }
            }
        }
        .alert("Reset All Groups to Default?", isPresented: $confirmingReset) {
            Button("Reset", role: .destructive) { store.resetGroupNotifications() }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Each group then notifies as “In groups, notify me for” says, on this Mac and on the Hubs you joined.")
        }
    }
}

extension NoodleStore: BotSettingsHost {

    func botProfileButton(_ agent: AgentRecord) -> AnyView {
        AnyView(AgentProfileButton(agent: agent).environment(self))
    }

    /// A Hub's bots are unarchived from that Hub in Settings > Hub, as on Mobile.
    func canArchive(_ agent: AgentRecord) -> Bool { hubMirror(forAgent: agent.id) == nil }
    func setArchived(_ archived: Bool, agent: AgentRecord) { setArchived(archived, agentID: agent.id) }

    func botRuntimeEditor(_ agent: AgentRecord) -> AnyView {
        AnyView(EditBotSheet(agent: agent, initialTab: .runtime).environment(self))
    }

    func refreshCompanionSkills() { applets.refreshSkills() }

    func openCompanionLibrary(_ app: CompanionApp) async throws {
        switch app {
        case .browser: try await browsers.openLibrary()
        case .computer: try await computers.openLibrary()
        case .applet: try await applets.openLibrary()
        }
    }
}

/// The device permissions Hub noodlets were granted on this Mac, each removable.
private struct HubNoodletGrantsSection: View {
    @Environment(NoodleStore.self) private var store
    @State private var noodlets: [NoodletGrants.Grant] = []
    @State private var choices = NoodletInternetConsent().all

    /// Received copies are listed even before their first attempt, independently
    /// of any camera or local network grants.
    private struct Copy: Identifiable {
        let id: NoodletInternetConsent.Scope
        let title: String
        let detail: String
    }

    private var copies: [Copy] {
        store.hubMirrors.flatMap { mirror -> [Copy] in
            let library = mirror.library
            let hubName = mirror.pairing.hub?.name ?? "Noodle Hub"
            let listed = library.noodlets.compactMap { item -> Copy? in
                guard let share = item.share,
                      case let .received(hub, person) = library.internetProvenance(for: item.id, source: .own(.noodlet(item.id)))
                else { return nil }
                let manifest = try? JSONDecoder().decode(NoodletManifest.self, from: item.manifest)
                return Copy(id: .init(hub: hub, person: person, id: item.id), title: manifest?.title ?? "Noodlet",
                            detail: "Shared by \(share.ownerName) · \(hubName)")
            }
            // The opening grant can identify a copy before its listing arrives.
            guard let key = mirror.pairing.hub?.key.x963, let person = mirror.pairing.status?.userID else { return listed }
            let ids = Set(library.noodlets.map(\.id))
            return listed + choices.compactMap { choice in
                guard choice.scope.hub == key, choice.scope.person == person, !ids.contains(choice.scope.id) else { return nil }
                return Copy(id: choice.scope, title: choice.title, detail: hubName)
            }
        }
    }

    private func internetRow(_ copy: Copy) -> some View {
        let choice = choices.first { $0.scope == copy.id }?.decision
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: copy.title)
                Text(verbatim: copy.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Not allowed") { choose(.offline, for: copy) }
                Button("Allowed") { choose(.allow, for: copy) }
            } label: {
                Text(choice == .allow ? "Allowed" : choice == .offline ? "Not allowed" : "Ask on First Use")
            }
            .fixedSize()
        }
    }

    private func choose(_ choice: NoodletInternetConsent.Decision, for copy: Copy) {
        guard copies.contains(where: { $0.id == copy.id }),
              NoodletInternetConsent().decision(for: copy.id) != choice else { return }
        NoodletInternetConsent().set(choice, for: copy.id, title: copy.title)
    }

    var body: some View {
        Group {
            if !copies.isEmpty {
                Section("Hub Noodlets · Internet") {
                    ForEach(copies) { copy in internetRow(copy) }
                    Text(verbatim: NoodletInternetConsent.warning + " Changing this setting ends the open page.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !noodlets.isEmpty {
                Section("Hub Noodlets") {
                    ForEach(noodlets, id: \.scope) { grant in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(grant.settingsTitle(on: store.hubs.hubs))
                                Text(grant.permissions.compactMap { NoodletManifest.permissionTitles[$0] }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") {
                                NoodletGrants(person: grant.person).revoke(grant.id)
                                noodlets = NoodletGrants().all
                            }
                            .buttonStyle(.accentLink)
                        }
                    }
                }
            }
        }
        .onAppear {
            noodlets = NoodletGrants().all
            choices = NoodletInternetConsent().all
        }
        .onReceive(NotificationCenter.default.publisher(for: NoodletInternetConsent.changed)) { _ in
            choices = NoodletInternetConsent().all
        }
    }
}
