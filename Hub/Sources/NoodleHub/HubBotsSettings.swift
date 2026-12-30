// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubCore
import HubLink
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings
import NoodleSettingsUI
import SwiftUI

/// A bot's avatar in Settings > Bots, opening its profile: whose it is, how it is doing,
/// and its folder, activity, New Session, Edit and Suspend.
struct HubBotProfileButton: View {
    let host: HubSettingsHost
    let agent: AgentRecord
    var size: CGFloat = 32
    @State private var showsProfile = false
    @State private var newSessionAgent: AgentRecord?
    @State private var editing: AgentRecord?
    @State private var confirmsDeletion = false

    var body: some View {
        Button { showsProfile = true } label: {
            BotAvatar(agent: agent, size: size)
                // Suspended bots stay listed, grayed, as in Noodle.
                .grayscale(agent.isSuspended() ? 1 : 0)
                .opacity(agent.isSuspended() ? 0.5 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Show \(agent.displayName)’s profile")
        .accessibilityLabel("Show profile for \(agent.displayName)")
        .popover(isPresented: $showsProfile, arrowEdge: .leading) { profile }
        .modifier(NewSessionConfirmation(store: host, agent: $newSessionAgent))
        .sheet(item: $editing) { HubEditBotSheet(host: host, agent: $0) }
        .confirmationDialog("Delete Bot?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete Bot", role: .destructive) { host.delete(id: agent.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConversationDeletion.message(name: agent.displayName, isDirect: true))
        }
    }

    private var profile: some View {
        let snapshot = host.runtime.snapshot(for: agent.id)
        let owner = host.hub.access.owner(ofBot: agent.id).flatMap { id in host.hub.access.users.first { $0.id == id }?.name }
        // A bot its owner's Mac hosts runs there; the Hub only keeps its conversations.
        let device = host.hub.access.host(ofBot: agent.id).flatMap { id in host.hub.access.devices.first { $0.id == id }?.name }
        return VStack(spacing: 16) {
            HStack {
                Spacer()
                Button { showsProfile = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close bot profile")
            }
            BotAvatar(agent: agent, size: 88)
            VStack(spacing: 4) {
                Text(agent.displayName)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Text([owner, device.map { "On \($0)" } ?? agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:))?.displayName]
                        .compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            if agent.archivedAt != nil {
                ArchivedTag()
            } else if let until = agent.suspendedUntil, agent.isSuspended() {
                SettingsStatusLabel(title: AgentRecord.suspension(until: until), systemImage: "pause.circle.fill", color: .secondary)
                    .help("Messages wait for \(agent.displayName) until then.")
            } else {
                let phase = host.hub.bots.phase(of: agent)
                SettingsStatusLabel(title: phase.title, systemImage: "circle.fill", color: phase.color)
                    .help(snapshot.detail)
            }
            // Its owner's Mac keeps one it hosts, and suspends it there.
            if agent.archivedAt == nil, device == nil, owner != nil {
                if host.hub.bots.canStop(agent.id) {
                    Button("Stop") { host.stop(id: agent.id) }
                        .help("End the turn \(agent.displayName) is working on")
                }
            }
            VStack(spacing: 8) {
                ForEach(ProfileActionRows.split(actions(device: device, owner: owner)), id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(row, id: \.self) { item in
                            if item != row.first { Divider().frame(height: 32).accessibilityHidden(true) }
                            button(for: item, device: device)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(width: 320)
    }

    private enum Action: Hashable { case folder, activity, newSession, edit, suspend, unarchive, delete }

    /// Edit and Suspend only for a bot the Hub runs for its owner; its owner's Mac edits one it hosts. An archived bot
    /// offers only Unarchive and Delete, as in Noodle.
    private func actions(device: String?, owner: String?) -> [Action] {
        if agent.archivedAt != nil { return [.unarchive, .delete] }
        var actions: [Action] = [.folder, .activity, .newSession]
        if agent.archivedAt == nil, device == nil, owner != nil { actions += [.edit, .suspend] }
        return actions
    }

    @ViewBuilder private func button(for item: Action, device: String?) -> some View {
        switch item {
        case .folder:
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([host.repository.directory(for: agent)])
                showsProfile = false
            } label: {
                actionLabel("Folder", systemImage: "folder")
            }
            .help("Show Folder")
            .accessibilityLabel("Show Folder")
        case .activity:
            Button {
                NSApp.activate(ignoringOtherApps: true)
                host.activityWindows.show(agent: agent, log: host.runtime.activity.log(for: agent.id))
                showsProfile = false
            } label: {
                actionLabel("Activity", systemImage: "list.bullet.rectangle")
            }
            .help("Activity")
            .accessibilityLabel("Activity")
        case .newSession:
            Button {
                showsProfile = false
                // Let the popover close before the confirmation is presented.
                DispatchQueue.main.async { newSessionAgent = agent }
            } label: {
                actionLabel("New Session", systemImage: "arrow.counterclockwise")
            }
            .help("New Session")
            .accessibilityLabel("New Session")
            .disabled(device != nil || host.runtime.changingAccess.contains(agent.id))
        case .edit:
            Button {
                showsProfile = false
                // Let the popover close before the sheet is presented.
                DispatchQueue.main.async { editing = agent }
            } label: {
                actionLabel("Edit", systemImage: "pencil")
            }
            .help("Edit Bot")
            .accessibilityLabel("Edit Bot")
        case .unarchive:
            Button {
                host.setArchived(false, id: agent.id)
                showsProfile = false
            } label: {
                actionLabel("Unarchive", systemImage: "archivebox")
            }
            .help("Unarchive Bot")
            .accessibilityLabel("Unarchive Bot")
        case .delete:
            Button {
                showsProfile = false
                // Let the popover close before the confirmation is presented.
                DispatchQueue.main.async { confirmsDeletion = true }
            } label: {
                actionLabel("Delete", systemImage: "trash")
            }
            .help("Delete Bot")
            .accessibilityLabel("Delete Bot")
        case .suspend:
            if agent.isSuspended() {
                Button { host.setSuspended(until: nil, id: agent.id) } label: {
                    actionLabel("Unsuspend", systemImage: "play.circle")
                }
                .help("Unsuspend")
                .accessibilityLabel("Unsuspend")
            } else {
                // Looks like the buttons beside it; a click offers how long.
                Menu {
                    ForEach(LinkSuspensionChoice.allCases, id: \.self) { choice in
                        Button(choice.title) { host.setSuspended(until: choice.until(), id: agent.id) }
                    }
                } label: {
                    actionLabel("Suspend", systemImage: "pause.circle")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .help("Suspend")
                .accessibilityLabel("Suspend")
            }
        }
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 18))
                .frame(height: 20)
            Text(title)
                .font(.caption)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// Edit Bot on the Hub: the harness, login, model and effort a bot runs on, from those its owner's plan lends,
/// so an admin can move it when the plan changes. Who the bot is stays its owner's to edit.
struct HubEditBotSheet: View {
    let host: HubSettingsHost
    let agent: AgentRecord
    @Environment(\.dismiss) private var dismiss
    @State private var harness: HubHarness?
    /// Empty is the harness default.
    @State private var model = ""
    /// Empty is the model's default.
    @State private var effort = ""
    @State private var error: String?

    private var owner: HubUser? {
        host.hub.access.owner(ofBot: agent.id).flatMap { id in host.hub.access.users.first { $0.id == id } }
    }

    /// The harnesses installed here that the owner's plan lends, by name.
    private var harnesses: [HubPlanEditor.Entry] {
        guard let owner else { return [] }
        let lent = host.hub.access.harnesses(for: owner)
        return HubPlanEditor.harnesses(host).filter { lent.contains($0.harness) }.sorted { $0.title < $1.title }
    }

    /// Each lent harness as the picker names it: the provider, then its profile once any has one, Default for a
    /// harness's own login.
    private var harnessChoices: [(harness: HubHarness, title: String)] {
        let entries = harnesses
        let profiles = HarnessProfileLabel.labels(entries.map { (isOwnLogin: $0.harness.profile == nil, name: $0.profileName) })
        return zip(entries, profiles).map { entry, profile in
            (entry.harness, profile.map { "\(entry.harness.provider.displayName) (\($0))" } ?? entry.harness.provider.displayName)
        }
    }

    /// The models of the chosen harness the plan lends; nil for any, the harness default included.
    private var lentModels: Set<String>? {
        guard let owner, let harness else { return [] }
        return host.hub.access.models(on: harness, for: owner)
    }

    private var models: [HarnessModel] {
        guard let harness else { return [] }
        let all = host.runtime.models(for: harness.provider.rawValue, profile: harness.profile)
        guard let lent = lentModels else { return all }
        let known = all.filter { lent.contains($0.id) }
        // A lent model the harness does not list yet still shows, by its identifier.
        return known + lent.subtracting(known.map(\.id)).sorted().map {
            HarnessModel(id: $0, displayName: $0, description: "", supportedEfforts: [], defaultEffort: "", isDefault: false)
        }
    }

    private var efforts: [HarnessEffort] { models.first { $0.id == model }?.supportedEfforts ?? [] }

    private var canSave: Bool {
        guard let harness, let owner else { return false }
        return host.hub.access.lends(harness, model: model.isEmpty ? nil : model, to: owner)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.sheetHeader).keyboardShortcut(.cancelAction)
                Spacer()
                Text("Edit \(agent.displayName)").font(.headline)
                Spacer()
                Button("Save", action: save).buttonStyle(.sheetHeader).disabled(!canSave).keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            Form {
                Picker("Harness", selection: $harness) {
                    if harness.map({ current in !harnesses.contains { $0.harness == current } }) ?? true {
                        Text("Not lent").tag(harness)
                    }
                    ForEach(harnessChoices, id: \.harness) { Text($0.title).tag(Optional($0.harness)) }
                }
                Picker("Model", selection: $model) {
                    if lentModels == nil { Text("Default").tag("") }
                    if !model.isEmpty, !models.contains(where: { $0.id == model }) { Text("\(model) (not lent)").tag(model) }
                    ForEach(models) { Text($0.displayName).tag($0.id) }
                }
                .disabled(harness == nil)
                if !efforts.isEmpty {
                    Picker("Effort", selection: $effort) {
                        Text("Default").tag("")
                        ForEach(efforts) { Text($0.id.capitalized).tag($0.id) }
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 420)
        .noodleSheetSizing()
        .onAppear {
            host.runtime.refreshCapabilities()
            if let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) {
                harness = HubHarness(provider: provider, profile: try? host.hub.repository.loadAgentHarnessProfile(agent))
            }
            model = agent.modelIdentifier ?? ""
            effort = agent.reasoningEffort ?? ""
        }
        .onChange(of: harness) { old, _ in
            guard old != nil else { return }
            // Another harness has its own models; start from the first the plan lends.
            model = lentModels == nil ? "" : models.first?.id ?? ""
            effort = ""
        }
        .onChange(of: model) {
            // Until the harness lists its models there are no efforts to check against.
            if !effort.isEmpty, !efforts.isEmpty, !efforts.contains(where: { $0.id == effort }) { effort = "" }
        }
    }

    private func save() {
        guard let harness else { return }
        do {
            try host.hub.bots.changeHarness(of: agent.id, to: harness, model: model.isEmpty ? nil : model,
                                            reasoningEffort: effort.isEmpty ? nil : effort)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// The models a bot's owner's plan lends, to move a bot, or several on the same harness, to one of them.
struct HubChangeModelMenu: View {
    let host: HubSettingsHost
    let title: String
    let bots: [HubUnlentModel]
    /// Runs after a move, with why one failed.
    var moved: (String?) -> Void = { _ in }

    var body: some View {
        Menu(title) {
            ForEach(bots.first?.lent ?? [], id: \.self) { model in
                Button(host.modelName(model, on: bots[0].harness)) { moved(host.changeModel(of: bots, to: model)) }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Marks a bot in Settings > Bots whose owner's plan no longer lends its model, with Change Model….
struct HubUnlentModelLabel: View {
    let host: HubSettingsHost
    let bot: HubUnlentModel

    var body: some View {
        let owner = host.hub.access.users.first { $0.id == bot.owner }?.name ?? "Its owner"
        HStack(spacing: 4) {
            Text("model not lent")
                .foregroundStyle(.orange)
                .help("\(owner)’s plan no longer lends \(host.modelName(bot.model, on: bot.harness)), so this bot can’t answer.")
            Text("·").foregroundStyle(.secondary)
            HubChangeModelMenu(host: host, title: "Change Model…", bots: [bot]) { error in
                if let error { host.problem = HubSettingsProblem(title: "Could Not Change Model", message: error) }
            }
        }
    }
}

/// Every group kept on the Hub, whose it is and its bots, with an Archived switch as in Noodle.
struct HubGroupsSettingsView: View {
    let host: HubSettingsHost
    private let archivedColumnWidth: CGFloat = 64

    var body: some View {
        // Groups come and go from paired devices, so the list is reread while it is open.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let groups = (try? host.hub.bots.everyGroup()) ?? []
            let agents = host.agents
            Form {
                Section {
                    if groups.isEmpty {
                        Text("No groups").foregroundStyle(.secondary)
                    } else {
                        let owners = Dictionary(uniqueKeysWithValues: groups.map { ($0.conversation.id, $0.owner) })
                        SettingsRowList(groups.map(\.conversation)) { group in
                            row(group, owner: owners[group.id] ?? nil, agents: agents)
                        }
                    }
                } header: {
                    if !groups.isEmpty {
                        HStack {
                            Spacer(minLength: 0)
                            Text("Archived").frame(width: archivedColumnWidth)
                        }
                        .font(.caption)
                        .textCase(nil)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func row(_ group: BotConversation, owner: UUID?, agents: [AgentRecord]) -> some View {
        let ownerName = owner.flatMap { id in host.hub.access.users.first { $0.id == id }?.name }
        let members = group.participantIDs.compactMap { id in agents.first { $0.id == id }?.displayName }.joined(separator: ", ")
        let archived = group.archivedAt != nil
        return HStack(spacing: 12) {
            // Every group has the same picture, so an archived one is dimmed rather than grayed. Its profile offers
            // only Unarchive and Delete.
            HubGroupProfileButton(host: host, group: group, owner: ownerName, members: members)
                .opacity(archived ? 0.4 : 1)
                .accessibilityValue(archived ? "Archived" : "")
            VStack(alignment: .leading, spacing: 2) {
                Text(group.displayName).lineLimit(1)
                Text([ownerName, members.isEmpty ? nil : members].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if archived {
                    Text("Archived").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(isOn: Binding(get: { group.archivedAt != nil }, set: { host.setArchived($0, id: group.id) })) {
                Text("Archived")
            }
            .labelsHidden()
            .controlSize(.mini)
            .accessibilityLabel("\(group.displayName), archived")
            .frame(width: archivedColumnWidth)
        }
    }
}

/// A group's picture, opening its profile as a bot's does: whose it is, what it is for, its bots,
/// and its folder.
private struct HubGroupProfileButton: View {
    let host: HubSettingsHost
    let group: BotConversation
    let owner: String?
    let members: String
    @State private var showsProfile = false
    @State private var confirmsDeletion = false

    var body: some View {
        Button { showsProfile = true } label: {
            GroupPicture(size: 32).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Show \(group.displayName)’s profile")
        .accessibilityLabel("Show profile for \(group.displayName)")
        .popover(isPresented: $showsProfile, arrowEdge: .leading) { profile }
        .confirmationDialog("Delete Group?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete Group", role: .destructive) { host.delete(id: group.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConversationDeletion.message(name: group.displayName, isDirect: false))
        }
    }

    private var profile: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                Button { showsProfile = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close group profile")
            }
            GroupPicture(size: 88)
            VStack(spacing: 4) {
                Text(group.displayName)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                if let owner { Text(owner).foregroundStyle(.secondary) }
            }
            if group.archivedAt != nil { ArchivedTag() }
            VStack(spacing: 8) {
                Text(group.publicDescription?.isEmpty == false ? group.publicDescription! : "No description yet.")
                    .foregroundStyle(.secondary)
                if !members.isEmpty { Text(members).font(.caption).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            // An archived group offers only Unarchive and Delete, as in Noodle.
            if group.archivedAt != nil {
                HStack(spacing: 8) {
                    action("Unarchive", systemImage: "archivebox", help: "Unarchive Group") {
                        host.setArchived(false, id: group.id)
                        showsProfile = false
                    }
                    Divider().frame(height: 32).accessibilityHidden(true)
                    action("Delete", systemImage: "trash", help: "Delete Group") {
                        showsProfile = false
                        // Let the popover close before the confirmation is presented.
                        DispatchQueue.main.async { confirmsDeletion = true }
                    }
                }
            } else {
                action("Folder", systemImage: "folder", help: "Show Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([host.repository.conversationDirectory(id: group.id)])
                    showsProfile = false
                }
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func action(_ title: String, systemImage: String, help: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 6) {
                Image(systemName: systemImage).font(.system(size: 18)).frame(height: 20)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct GroupPicture: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "person.3.fill")
            .font(.system(size: size * 0.4))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(.quaternary, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Marks an archived bot or group in its profile, as Noodle does.
private struct ArchivedTag: View {
    var body: some View {
        Text("Archived")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary, in: Capsule())
    }
}

private extension AgentRuntimePhase {
    var title: String {
        switch self {
        case .offline: "Offline"
        case .starting: "Starting"
        case .ready: "Ready"
        case .working: "Working"
        case .failed: "Failed"
        default: rawValue.capitalized
        }
    }

    var color: Color {
        switch self {
        case .ready: .green
        case .working: .blue
        case .failed: .red
        default: .secondary
        }
    }
}
