// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntime

/// Each bot's heartbeat, access and archiving, one row per bot.
public struct BotsSettingsView: View {
    let store: any BotSettingsHost
    private let listedAgents: [AgentRecord]?
    @State private var showsHeartbeatInfo = false
    @State private var showsAccessInfo = false
    @State private var showsAppsInfo = false
    @State private var showsArchiveInfo = false
    @State private var confirming: AccessConfirmation?
    private let heartbeatColumnWidth: CGFloat = 64
    private let accessColumnWidth: CGFloat = 100
    private let appsColumnWidth: CGFloat = 64
    private let archivedColumnWidth: CGFloat = 64

    /// An archived bot's switches are disabled; in an inactive window every switch is grey, so they are dimmed too.
    private static let archivedOpacity = 0.4

    private var agents: [AgentRecord] { listedAgents ?? store.agents }

    private var showsArchived: Bool { agents.contains(where: store.canArchive) }

    /// Hidden until unrestricted access is turned on outside the app and the organisation allows it.
    private var showsUnrestricted: Bool {
        store.runtime.accessConfiguration.unrestrictedAccessTurnedOn && OrganisationStatus.shared.allows(.unrestrictedAccess)
    }

    public var body: some View {
        Form {
            Section {
                Toggle("Wake idle agents", isOn: Binding(
                    get: { store.runtime.heartbeatConfiguration.isEnabled },
                    set: { store.runtime.configureHeartbeats(enabled: $0) }
                ))
                Picker("Wake after", selection: Binding(
                    get: { store.runtime.heartbeatConfiguration.intervalMinutes },
                    set: { store.runtime.configureHeartbeats(intervalMinutes: $0) }
                )) {
                    ForEach(store.runtime.heartbeatConfiguration.intervalOptions, id: \.self) { minutes in
                        Text(AgentHeartbeatConfiguration.intervalName(minutes)).tag(minutes)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!store.runtime.heartbeatConfiguration.isEnabled)
            }
            Section {
                Picker("Review old tasks", selection: Binding(
                    get: { store.runtime.taskReviewDays },
                    set: { store.runtime.configureTaskReviews(everyDays: $0) }
                )) {
                    ForEach(AgentTaskReview.dayOptions(with: store.runtime.taskReviewDays), id: \.self) { days in
                        Text(AgentTaskReview.dayName(days)).tag(days)
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                Text("An idle bot looks through its tasks that haven't changed for two days, and finishes or drops the ones that no longer hold.")
            }
            Section {
                if agents.isEmpty {
                    Text("No bots")
                        .foregroundStyle(.secondary)
                } else {
                    SettingsRowList(agents) { agent in row(agent) }
                }
            } header: {
                if !agents.isEmpty {
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        Button("Heartbeat") { showsHeartbeatInfo.toggle() }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About heartbeats")
                            .help("About heartbeats")
                            .frame(width: heartbeatColumnWidth)
                            .popover(isPresented: $showsHeartbeatInfo) { HeartbeatInfo() }
                        if showsUnrestricted {
                            Button("Unrestricted") { showsAccessInfo.toggle() }
                                .buttonStyle(.plain)
                                .accessibilityLabel("About unrestricted access")
                                .help("About unrestricted access")
                                .frame(width: accessColumnWidth)
                                .popover(isPresented: $showsAccessInfo) { AgentAccessInfo(isExtended: true) }
                        }
                        Button("Apps") { showsAppsInfo.toggle() }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About account apps")
                            .help("About account apps")
                            .frame(width: appsColumnWidth)
                            .popover(isPresented: $showsAppsInfo) { AgentAppsInfo(provider: nil) }
                        if showsArchived {
                            Button("Archived") { showsArchiveInfo.toggle() }
                                .buttonStyle(.plain)
                                .accessibilityLabel("About archiving")
                                .help("About archiving")
                                .frame(width: archivedColumnWidth)
                                .popover(isPresented: $showsArchiveInfo) { ArchiveInfo() }
                        }
                    }
                    .font(.caption)
                    .textCase(nil)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(confirming?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { request in
            Button(request.kind == .unrestricted ? "Allow Unrestricted Access" : "Allow Apps") {
                switch request.kind {
                case .unrestricted: store.runtime.setExtendedAccess(true, agent: request.agent, repository: store.repository)
                case .apps: store.runtime.setAppsEnabled(true, agent: request.agent, repository: store.repository)
                }
                confirming = nil
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: { request in
            Text(request.message)
        }
    }

    private func row(_ agent: AgentRecord) -> some View {
        let provider = HarnessProvider(rawValue: agent.harnessIdentifier ?? "")
        let requiresUnrestrictedAccess = provider?.supportsRestrictedAccess == false
        let changingAccess = store.runtime.changingAccess.contains(agent.id)
        let archived = agent.archivedAt != nil
        return HStack(spacing: 12) {
            // Grayed as in a group's member grid, a hint beside the Archived switch. An archived bot's profile offers
            // only Unarchive and Delete.
            store.botProfileButton(agent)
                .grayscale(archived ? 1 : 0)
                .accessibilityValue(archived ? "Archived" : "")
            VStack(alignment: .leading, spacing: 3) {
                Text(agent.displayName).font(.body)
                HStack(spacing: 4) {
                    AgentAccessStatusLabel(
                        isExtended: store.runtime.accessConfiguration.isExtended(for: agent),
                        isChanging: changingAccess,
                        requiredProvider: requiresUnrestrictedAccess ? provider : nil
                    )
                    if store.runtime.accessConfiguration.appsEnabled(for: agent), !changingAccess {
                        Text("·").foregroundStyle(.secondary)
                        AgentAppsStatusLabel(provider: provider)
                    }
                    if let problem = store.botProblem(agent) {
                        Text("·").foregroundStyle(.secondary)
                        problem
                    }
                }
                .font(.caption)
                Group {
                    if archived {
                        Text("Archived")
                    } else if store.runtime.snapshot(for: agent.id).phase == .working {
                        Text("Active now")
                    } else if let date = store.runtime.lastActiveDates[agent.id] {
                        HStack(spacing: 0) {
                            Text("Active ")
                            Text(date, style: .relative)
                            Text(" ago")
                        }
                    } else {
                        Text("Not active yet")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("Heartbeat for \(agent.displayName)", isOn: Binding(
                get: { !store.runtime.heartbeatConfiguration.disabledAgentIDs.contains(agent.id) },
                set: { store.runtime.setHeartbeatEnabled($0, for: agent.id, repository: store.repository) }
            ))
            .labelsHidden()
            .controlSize(.mini)
            .disabled(!store.runtime.heartbeatConfiguration.isEnabled || archived)
            .opacity(archived ? Self.archivedOpacity : 1)
            .frame(width: heartbeatColumnWidth)

            if showsUnrestricted {
                Toggle(isOn: Binding(
                    get: { store.runtime.accessConfiguration.isExtended(for: agent) || confirming == .init(agent: agent, kind: .unrestricted) },
                    set: { enabled in
                        if enabled {
                            confirming = .init(agent: agent, kind: .unrestricted)
                        } else {
                            store.runtime.setExtendedAccess(false, agent: agent, repository: store.repository)
                        }
                    }
                )) {
                    Text(agent.displayName)
                }
                .labelsHidden()
                .controlSize(.mini)
                .accessibilityLabel("\(agent.displayName), unrestricted access")
                .disabled((requiresUnrestrictedAccess && store.runtime.accessConfiguration.isExtended(for: agent)) || changingAccess || archived)
                .opacity(archived ? Self.archivedOpacity : 1)
                .frame(width: accessColumnWidth)
            }

            if provider?.supportsAccountApps == true {
                Toggle(isOn: Binding(
                    get: { store.runtime.accessConfiguration.appsEnabled(for: agent) || confirming == .init(agent: agent, kind: .apps) },
                    set: { enabled in
                        if enabled {
                            confirming = .init(agent: agent, kind: .apps)
                        } else {
                            store.runtime.setAppsEnabled(false, agent: agent, repository: store.repository)
                        }
                    }
                )) { Text("Apps") }
                .labelsHidden()
                .controlSize(.mini)
                .accessibilityLabel("\(agent.displayName), account apps")
                .help(provider == .codex ? "Allow apps connected to ChatGPT" : "Allow connectors from Claude.ai")
                .disabled(changingAccess || archived)
                .opacity(archived ? Self.archivedOpacity : 1)
                .frame(width: appsColumnWidth)
            } else {
                Text("—")
                    .foregroundStyle(.tertiary)
                    .frame(width: appsColumnWidth)
                    .accessibilityLabel("\(agent.displayName), account apps unavailable")
            }

            if showsArchived {
                if store.canArchive(agent) {
                    Toggle(isOn: Binding(get: { archived }, set: { store.setArchived($0, agent: agent) })) {
                        Text("Archived")
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                    .accessibilityLabel("\(agent.displayName), archived")
                    .frame(width: archivedColumnWidth)
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                        .frame(width: archivedColumnWidth)
                        .accessibilityLabel("\(agent.displayName), archiving unavailable")
                }
            }
        }
    }

    /// `agents` stands in for the host's list where that list is not observable,
    /// so the caller can reread it.
    public init(store: any BotSettingsHost, agents: [AgentRecord]? = nil) {
        self.store = store
        self.listedAgents = agents
    }
}

private struct ArchiveInfo: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Archived").font(.headline)
            Text("An archived bot keeps its workspace, memory and conversations, but does not run, wake or receive messages, and its chat leaves the sidebar. It stays a member of its groups but is left out of their messages.")
            Text("Turning this off brings the bot back as it was.")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 360, alignment: .leading)
    }
}

private struct HeartbeatInfo: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Heartbeat").font(.headline)
            Text("Allows this bot to wake after the selected period of inactivity to check for work. Heartbeats run only while the bot is idle.")
            Text("Wake idle agents must also be on. Turning this bot's switch off stops its automatic heartbeats; it can still respond to messages.")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 360, alignment: .leading)
    }
}

private struct AccessConfirmation: Equatable {
    enum Kind { case unrestricted, apps }
    let agent: AgentRecord
    let kind: Kind

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.agent.id == rhs.agent.id && lhs.kind == rhs.kind }

    var title: String {
        kind == .unrestricted ? "Allow Unrestricted Access for \(agent.displayName)?" : "Allow Apps for \(agent.displayName)?"
    }

    var message: String {
        switch kind {
        case .unrestricted:
            "\(agent.displayName) will be able to read and change files and use services beyond its private workspace, with the access available to your Mac account. This restarts the bot."
        case .apps:
            "\(agent.displayName) will be able to use apps connected to your \(AgentAppsInfo.account(for: HarnessProvider(rawValue: agent.harnessIdentifier ?? ""))) account, such as Gmail, Google Drive, and Calendar, with the permissions you granted there. This restarts the bot."
        }
    }
}

private struct AgentAccessStatusLabel: View {
    let isExtended: Bool
    let isChanging: Bool
    let requiredProvider: HarnessProvider?
    @State private var showsAccessInfo = false

    private var title: String { isExtended ? "unrestricted" : "restricted" }

    public var body: some View {
        if isChanging {
            Text("Restarting runtime…")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Button(title) { showsAccessInfo.toggle() }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(isExtended ? Color.orange : Color.secondary)
                .help("About \(title.lowercased()) access")
                .accessibilityHint("Show what \(title.lowercased()) access allows")
                .popover(isPresented: $showsAccessInfo) {
                    AgentAccessInfo(isExtended: isExtended, requiredProvider: requiredProvider)
                }
        }
    }
}

private struct AgentAccessInfo: View {
    let isExtended: Bool
    var requiredProvider: HarnessProvider? = nil

    private var explanation: String {
        if isExtended {
            "This bot can read and change files and use services beyond its private workspace, with the access available to your Mac account. macOS and tool permissions still apply. Noodle approves supported tool requests automatically."
        } else {
            "This bot runs in a macOS filesystem sandbox. It can work in its private workspace, the folders added in Edit Bot, and allowed harness storage, while unrelated personal files are blocked. Assigned tools and computers use their own permissions."
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isExtended ? "Unrestricted" : "Restricted").font(.headline)
            Text(explanation)
            if let requiredProvider {
                Text("\(requiredProvider.displayName) requires unrestricted access. Selecting it in the bot editor authorizes this access.")
            } else if isExtended {
                Text("Off by default. Changing this restarts the bot. Turning it off restores Restricted mode; it does not undo completed actions or revoke macOS permissions.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 360, alignment: .leading)
    }
}

private struct AgentAppsStatusLabel: View {
    let provider: HarnessProvider?
    @State private var showsInfo = false

    public var body: some View {
        Button("apps") { showsInfo.toggle() }
            .buttonStyle(.plain)
            .foregroundStyle(.orange)
            .help("About account apps")
            .popover(isPresented: $showsInfo) { AgentAppsInfo(provider: provider) }
    }
}

private struct AgentAppsInfo: View {
    let provider: HarnessProvider?

    private var account: String { Self.account(for: provider) }

    static func account(for provider: HarnessProvider?) -> String {
        switch provider {
        case .codex: "ChatGPT"
        case .claudeCode: "Claude.ai"
        default: "ChatGPT or Claude.ai"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apps").font(.headline)
            Text("Allows the bot to use apps connected to your \(account) account, such as Gmail, Google Drive, and Calendar, with the permissions you granted there.")
            Text("Off by default. Changing this restarts the bot. Turning it off keeps those services connected to your account.")
            Text("Tools assigned through Noodle are controlled separately. This does not change Restricted or Unrestricted access.")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 360, alignment: .leading)
    }
}
