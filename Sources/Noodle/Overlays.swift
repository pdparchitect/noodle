// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import NoodleBrand
import NoodleCore
import HubLink
import NoodleHubClient
import NoodleRuntimeSettings
import NoodleWallpaper

enum BotEditorTab: String, CaseIterable {
    case general = "General", runtime = "Harness", mcp = "Tools", computers = "Computers", browsers = "Browsers"
}

private struct BotEditorTabPicker: View {
    @Binding var selection: BotEditorTab
    let harnessIdentifier: String
    /// What was chosen on this Mac means nothing on a Hub, and one Hub's means nothing on another.
    var onToolsHomeChange: () -> Void = {}
    var body: some View {
        SheetTabPicker(label: "Bot settings", selection: $selection)
            .onChange(of: HubHarnessChoice(identifier: harnessIdentifier)?.hub) { onToolsHomeChange() }
    }
}

struct NewBotSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BotNameStyle.defaultsKey) private var botNameStyle = BotNameStyle.real.rawValue
    @State private var backgroundDraft: BackgroundSelection?
    @State private var name = ""
    @State private var selectedHarnessIdentifier = ""
    @State private var hasChosenHarness = false
    @State private var selectedModelIdentifier = ""
    @State private var selectedEffort = ""
    @State private var selectedVoice = ""
    @State private var hasChosenVoice = false
    @State private var publicDescription = ""
    @State private var backstory = ""
    @State private var avatarSymbolName: String? = "sparkles"
    @State private var avatarColorIndex = Int.random(in: BotAvatarPalette.gradients.indices)
    @State private var avatarImageData: Data?
    @State private var hasChosenIcon = false
    @State private var editingAvatar = false
    @State private var mcpConnectionIDs: Set<UUID> = []
    @State private var computerIDs: Set<UUID> = []
    @State private var browserIDs: Set<UUID> = []
    @State private var calendarIDs: Set<String> = []
    @State private var reminderListIDs: Set<String> = []
    @State private var builtInTools: Set<EventKitAssignments.Kind> = []
    @State private var imageGeneration = false
    @State private var folders: [AgentFolder] = []
    @State private var selectedProfileID: UUID?
    @State private var selectedTab = BotEditorTab.general
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader(title: "New Bot", createTitle: "Create") {
                create()
            }

            Divider()

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Button {
                        editingAvatar = true
                    } label: {
                        ZStack(alignment: .bottomTrailing) {
                            BotAvatar(agent: previewAgent, size: 64)
                            Image(systemName: "pencil.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.system(size: 21))
                                .background(.background, in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Change Bot Icon")
                    .accessibilityLabel("Change Bot Icon")
                    .iconMenu(previewAgent.icon, symbol: BotAvatar.defaultSymbol, name: previewAgent.displayName)

                    VStack(alignment: .leading, spacing: 5) {
                        ZStack(alignment: .trailing) {
                            TextField("Bot name", text: $name, axis: .horizontal)
                                .lineLimit(1)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 14))
                                .autocorrectionDisabled(false)
                                .focused($nameFocused)
                                .onSubmit {
                                    if canCreate { create() }
                                }

                            Button {
                                name = BotNameGenerator.random(style: selectedBotNameStyle, excluding: name, avoiding: store.agents.map(\.displayName))
                                // Another name, another face, unless an icon was chosen.
                                if !hasChosenIcon, let presentation = BotNameGenerator.presentation(of: name) {
                                    let worn = store.agents.compactMap(\.avatarImageData) + [avatarImageData].compactMap { $0 }
                                    avatarImageData = BotFaces.random(for: presentation, avoiding: Set(worn))
                                }
                                nameFocused = true
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(PointingHandCursorView())
                            .padding(.trailing, 4)
                            .help("Try Another Name")
                            .accessibilityLabel("Generate Another Name")
                        }
                        Text("You can rename this bot later without changing its workspace location.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                NameValidationMessage(name: name)

                BotEditorTabPicker(selection: $selectedTab, harnessIdentifier: selectedHarnessIdentifier) {
                    mcpConnectionIDs = []; computerIDs = []; browserIDs = []
                }
                switch selectedTab {
                case .general:
                    SheetDescriptionField(title: "Description", prompt: "Briefly describe what this bot does…", text: $publicDescription, lines: 2...3,
                                          footnote: "Visible to other bots in shared groups. The private backstory below is never included.")
                    SheetInstructionsEditor(title: "Backstory", text: $backstory, prompt: "Describe who this bot is, its role, tone, or priorities…",
                                            footnote: "Who this bot is and what it cares about. Only this bot sees it.")
                    ConversationBackgroundSettingsRow(draft: $backgroundDraft)
                    if HubHarnessChoice(identifier: selectedHarnessIdentifier) == nil {
                        FoldersSettingsRow(folders: $folders, owner: .bot, root: store.repository.rootURL)
                    }
                case .runtime:
                    AgentConfigurationFields(store: store, setup: store.harnessSetup,
                        selectedHarnessIdentifier: Binding(
                            get: { selectedHarnessIdentifier },
                            set: { selectedHarnessIdentifier = $0; hasChosenHarness = true }
                        ),
                        selectedModelIdentifier: $selectedModelIdentifier,
                        selectedEffort: $selectedEffort,
                        selectedProfileID: $selectedProfileID,
                        selectedVoice: Binding(get: { selectedVoice }, set: { selectedVoice = $0; hasChosenVoice = true })
                    )
                case .mcp:
                    if let mirror = store.hubMirror(forHarness: selectedHarnessIdentifier) {
                        HubConnectionPicker(mirror: mirror, selectedIDs: $mcpConnectionIDs, imageGeneration: $imageGeneration)
                    } else {
                        MCPAssignmentPicker(controller: store.connectionsController, selectedIDs: $mcpConnectionIDs,
                                            calendars: store.calendars, reminders: store.reminders,
                                            calendarIDs: $calendarIDs, reminderIDs: $reminderListIDs,
                                            builtIn: $builtInTools,
                                            images: store.imageGeneration, imageGeneration: $imageGeneration)
                    }
                case .browsers:
                    if let mirror = store.hubMirror(forHarness: selectedHarnessIdentifier) {
                        HubBrowserPicker(mirror: mirror, bot: name, selectedIDs: $browserIDs, agents: store.agents)
                    } else if !OrganisationStatus.shared.allows(.browsers) {
                        Text(Organisation.managedText).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        BrowserAssignmentPicker(controller: store.browsers, bot: name, selectedIDs: $browserIDs, agents: store.agents)
                    }
                case .computers:
                    if let mirror = store.hubMirror(forHarness: selectedHarnessIdentifier) {
                        HubComputerPicker(mirror: mirror, bot: name, selectedIDs: $computerIDs, agents: store.agents)
                    } else if !OrganisationStatus.shared.allows(.computers) {
                        Text(Organisation.managedText).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ComputerAssignmentPicker(controller: store.computers, bot: name, selectedIDs: $computerIDs, agents: store.agents)
                    }
                }
                if selectedTab != .runtime {
                    HarnessExperimentalWarning(provider: HarnessProvider(rawValue: selectedHarnessIdentifier))
                }
            }
            .padding(20)
        }
        .frame(width: 520)
        .onAppear {
            if name.isEmpty { name = BotNameGenerator.random(style: selectedBotNameStyle, avoiding: store.agents.map(\.displayName)) }
            selectAvailableHarnessIfNeeded()
            nameFocused = true
            store.runtime.refreshCapabilities()
        }
        .followsNameForVoice($selectedVoice, chosen: $hasChosenVoice, name: name,
                             harnessIdentifier: selectedHarnessIdentifier, fitting: store.defaultVoice)
        .task(id: name) {
            // Until an icon is chosen, the bot wears a face that suits its name. A generated name needs no guess.
            guard !hasChosenIcon, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if BotNameGenerator.presentation(of: name) == nil { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let face = await store.fittingFace(forBotNamed: name, current: avatarImageData)
            guard !Task.isCancelled, !hasChosenIcon else { return }
            avatarImageData = face
        }
        .onChange(of: store.runtime.availableInstallations) { _, _ in
            selectAvailableHarnessIfNeeded()
        }
        .sheet(isPresented: $editingAvatar) {
            BotIconEditor(
                symbolName: $avatarSymbolName,
                colorIndex: $avatarColorIndex,
                imageData: Binding(get: { avatarImageData }, set: { avatarImageData = $0; hasChosenIcon = true }),
                avatar: AvatarIdea(name: name, description: publicDescription, backstory: backstory),
                name: previewAgent.displayName
            )
            .noodleSheetSizing()
        }
    }

    private var canCreate: Bool {
        ConversationName.error(for: name) == nil && (HubHarnessChoice(identifier: selectedHarnessIdentifier) != nil ||
            store.runtime.availableInstallations.contains {
                $0.provider.rawValue == selectedHarnessIdentifier
            })
    }

    private func selectAvailableHarnessIfNeeded() {
        let installations = store.runtime.availableInstallations
        if hasChosenHarness, HubHarnessChoice(identifier: selectedHarnessIdentifier) != nil
            || installations.contains(where: { $0.provider.rawValue == selectedHarnessIdentifier }) { return }
        hasChosenHarness = false
        // In a Hub's space, on that Hub, so the new bot shows there.
        let preferred = store.spaceHarnessIdentifier ?? installations.first?.provider.rawValue ?? ""
        guard selectedHarnessIdentifier != preferred else { return }
        selectedHarnessIdentifier = preferred
        selectedModelIdentifier = ""
        selectedEffort = ""
    }

    private var selectedBotNameStyle: BotNameStyle {
        BotNameStyle(rawValue: botNameStyle) ?? .real
    }

    private func create() {
        _ = store.createAgent(
            named: name,
            harnessIdentifier: selectedHarnessIdentifier,
            modelIdentifier: selectedModelIdentifier.nilIfEmpty,
            reasoningEffort: selectedEffort.nilIfEmpty,
            avatarSymbolName: avatarSymbolName,
            avatarColorIndex: avatarColorIndex,
            avatarImageData: avatarImageData,
            publicDescription: publicDescription,
            backstory: backstory,
            mcpConnectionIDs: mcpConnectionIDs,
            computerIDs: computerIDs, browserIDs: browserIDs, calendarIDs: calendarIDs, reminderListIDs: reminderListIDs, imageGeneration: imageGeneration, folders: folders,
            harnessProfile: selectedProfileID,
            voice: selectedVoice.nilIfEmpty,
            background: backgroundDraft
        )
    }

    private var previewAgent: AgentRecord {
        AgentRecord(
            displayName: name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Bot",
            accentSeed: avatarColorIndex,
            avatarSymbolName: avatarSymbolName,
            avatarColorIndex: avatarColorIndex,
            avatarImageData: avatarImageData
        )
    }

    private func sheetHeader(title: String, createTitle: String, action: @escaping () -> Void) -> some View {
        SheetHeader(heading: title, title: createTitle, enabled: canCreate, action: action)
    }
}

struct EditBotSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let agent: AgentRecord
    @State private var name: String
    @State private var selectedHarnessIdentifier: String
    @State private var selectedModelIdentifier: String
    @State private var selectedEffort: String
    @State private var selectedVoice = ""
    @State private var hasChosenVoice = false
    @State private var publicDescription: String
    @State private var backstory = ""
    @State private var avatarSymbolName: String?
    @State private var avatarColorIndex: Int
    @State private var avatarImageData: Data?
    @State private var editingAvatar = false
    @State private var mcpConnectionIDs: Set<UUID> = []
    @State private var computerIDs: Set<UUID> = []
    @State private var browserIDs: Set<UUID> = []
    @State private var calendarIDs: Set<String> = []
    @State private var reminderListIDs: Set<String> = []
    @State private var builtInTools: Set<EventKitAssignments.Kind> = []
    @State private var imageGeneration = false
    @State private var folders: [AgentFolder] = []
    @State private var selectedProfileID: UUID?
    @State private var sharedWith: Set<UUID> = []
    /// Whom a bot here is shared with on each Hub, by the folder this Mac keeps the Hub in.
    @State private var sharedOnHubs: [URL: Set<UUID>] = [:]
    @State private var confirmingDeletion = false
    @State private var selectedTab = BotEditorTab.general
    @State private var backgroundDraft: BackgroundSelection?
    @FocusState private var nameFocused: Bool

    init(agent: AgentRecord, initialTab: BotEditorTab = .general) {
        self.agent = agent
        _selectedTab = State(initialValue: initialTab)
        _name = State(initialValue: agent.displayName)
        _selectedHarnessIdentifier = State(initialValue: agent.harnessIdentifier ?? "")
        _selectedModelIdentifier = State(initialValue: agent.modelIdentifier ?? "")
        _selectedEffort = State(initialValue: agent.reasoningEffort ?? "")
        _publicDescription = State(initialValue: agent.publicDescription ?? "")
        _avatarSymbolName = State(initialValue: agent.avatarSymbolName)
        _avatarColorIndex = State(initialValue: agent.avatarColorIndex ?? agent.accentSeed)
        _avatarImageData = State(initialValue: agent.avatarImageData)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(heading: "Edit Bot", title: "Save", enabled: canSave, action: save)

            Divider()

            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    Button {
                        editingAvatar = true
                    } label: {
                        ZStack(alignment: .bottomTrailing) {
                            BotAvatar(agent: previewAgent, size: 64)
                            Image(systemName: "pencil.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.system(size: 21))
                                .background(.background, in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Change Bot Icon")
                    .accessibilityLabel("Change Bot Icon")
                    .iconMenu(previewAgent.icon, symbol: BotAvatar.defaultSymbol, name: previewAgent.displayName)

                    TextField("Bot name", text: $name, axis: .horizontal)
                        .lineLimit(1)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled(false)
                        .focused($nameFocused)
                        .onSubmit { if canSave { save() } }
                }

                NameValidationMessage(name: name)

                BotEditorTabPicker(selection: $selectedTab, harnessIdentifier: selectedHarnessIdentifier)
                switch selectedTab {
                case .general:
                    SheetDescriptionField(title: "Description", prompt: "Briefly describe what this bot does…", text: $publicDescription, lines: 2...3,
                                          footnote: "Visible to other bots in shared groups. The private backstory below is never included.")
                    SheetInstructionsEditor(title: "Backstory", text: $backstory, prompt: "Describe who this bot is, its role, tone, or priorities…",
                                            footnote: "Who this bot is and what it cares about. Only this bot sees it.")
                    if let conversation = directConversation {
                        ConversationBackgroundSettingsRow(conversation: conversation, draft: $backgroundDraft)
                    }
                    if HubHarnessChoice(identifier: selectedHarnessIdentifier) == nil {
                        FoldersSettingsRow(folders: $folders, owner: .bot, root: store.repository.rootURL)
                    }
                    if let sharingHub {
                        BotSharingPicker(mirror: sharingHub, selectedIDs: $sharedWith)
                    } else if let summary = BotSharingSummary(localSharingHubs, people: { sharedOnHubs[$0.pairing.directory]?.count ?? 0 }) {
                        if let hub = summary.direct {
                            BotSharingPicker(mirror: hub, selectedIDs: BotSharingPicker.people(on: hub.pairing.directory, in: $sharedOnHubs))
                        } else {
                            SharingRow(title: "Sharing", count: summary.count) {
                                SharingSheet(title: "Sharing", selection: $sharedOnHubs) { draft in
                                    ScrollView {
                                        LazyVStack {
                                            ForEach(localSharingHubs, id: \.pairing.directory) { hub in
                                                BotSharingPicker(mirror: hub, selectedIDs: BotSharingPicker.people(on: hub.pairing.directory, in: draft),
                                                                 title: hub.pairing.hub?.name ?? "Noodle Hub")
                                            }
                                        }
                                    }
                                    .frame(height: min(320, CGFloat(localSharingHubs.count) * 56))
                                }
                            }
                        }
                    }
                    Divider()
                    DestructiveActionButton(title: "Delete Bot") {
                        confirmingDeletion = true
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .runtime:
                    AgentConfigurationFields(store: store, setup: store.harnessSetup,
                        selectedHarnessIdentifier: $selectedHarnessIdentifier,
                        selectedModelIdentifier: $selectedModelIdentifier,
                        selectedEffort: $selectedEffort,
                        selectedProfileID: $selectedProfileID,
                        selectedVoice: Binding(get: { selectedVoice }, set: { selectedVoice = $0; hasChosenVoice = true }),
                        agent: agent,
                        workspace: store.repository.directory(for: agent)
                    )
                    // A bot on a Hub spends its owner's plan there.
                    if HubHarnessChoice(identifier: selectedHarnessIdentifier) == nil, store.runsHere(agent.id) {
                        BotBudgetSettingsRow(store: store, agent: agent)
                    }
                    Text("Saving restarts the bot. Its workspace and history stay unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .mcp:
                    if let mirror = store.hubMirror(forHarness: selectedHarnessIdentifier) {
                        HubConnectionPicker(mirror: mirror, selectedIDs: $mcpConnectionIDs, imageGeneration: $imageGeneration)
                    } else {
                        MCPAssignmentPicker(controller: store.connectionsController, selectedIDs: $mcpConnectionIDs,
                                            calendars: store.calendars, reminders: store.reminders,
                                            calendarIDs: $calendarIDs, reminderIDs: $reminderListIDs,
                                            builtIn: $builtInTools,
                                            images: store.imageGeneration, imageGeneration: $imageGeneration)
                    }
                case .browsers:
                    if let mirror = store.hubMirror(forHarness: selectedHarnessIdentifier) {
                        HubBrowserPicker(mirror: mirror, bot: name, selectedIDs: $browserIDs, agents: store.agents, editing: agent.id)
                    } else if !OrganisationStatus.shared.allows(.browsers) {
                        Text(Organisation.managedText).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        BrowserAssignmentPicker(controller: store.browsers, bot: name, selectedIDs: $browserIDs, agents: store.agents, editing: agent.id)
                    }
                case .computers:
                    if let mirror = store.hubMirror(forHarness: selectedHarnessIdentifier) {
                        HubComputerPicker(mirror: mirror, bot: name, selectedIDs: $computerIDs, agents: store.agents, editing: agent.id)
                    } else if !OrganisationStatus.shared.allows(.computers) {
                        Text(Organisation.managedText).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ComputerAssignmentPicker(controller: store.computers, bot: name, selectedIDs: $computerIDs, agents: store.agents, editing: agent.id)
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 520)
        .followsNameForVoice($selectedVoice, chosen: $hasChosenVoice, name: name,
                             harnessIdentifier: selectedHarnessIdentifier, fitting: store.defaultVoice)
        .onAppear {
            nameFocused = selectedTab == .general
            backstory = store.backstory(for: agent)
            mcpConnectionIDs = store.connectionsController.selectedIDs(for: agent)
            computerIDs = store.computers.selectedIDs(for: agent)
            browserIDs = store.browsers.selectedIDs(for: agent)
            calendarIDs = store.calendars.selectedIDs(for: agent)
            reminderListIDs = store.reminders.selectedIDs(for: agent)
            imageGeneration = store.imageGeneration.isAssigned(agent)
            builtInTools = Set(EventKitAssignments.Kind.allCases.filter {
                !($0 == .calendar ? calendarIDs : reminderListIDs).isEmpty
            })
            folders = store.folders(for: agent)
            selectedProfileID = store.harnessProfile(for: agent)
            selectedVoice = store.voice(for: agent) ?? ""
            hasChosenVoice = !selectedVoice.isEmpty
            // A bot on a Noodle Hub runs on that Hub's harness.
            if let mirror = store.hubMirror(forAgent: agent.id), let choice = mirror.harness(ofAgent: agent.id) {
                selectedHarnessIdentifier = choice.identifier
                mcpConnectionIDs = mirror.connectionIDs(forAgent: agent.id)
                computerIDs = mirror.computerIDs(forAgent: agent.id)
                browserIDs = mirror.browserIDs(forAgent: agent.id)
                imageGeneration = mirror.imageGeneration(forAgent: agent.id)
                sharedWith = Set(mirror.sharedWith(agent: agent.id))
            }
            for hub in store.sharingHubs(forLocalAgent: agent.id) {
                sharedOnHubs[hub.pairing.directory] = Set(hub.hosting.sharedWith(agent: agent.id))
            }
            if selectedHarnessIdentifier.isEmpty {
                selectedHarnessIdentifier = store.runtime.availableInstallations.first?.provider.rawValue ?? ""
            }
            store.runtime.refreshCapabilities()
        }
        .sheet(isPresented: $editingAvatar) {
            BotIconEditor(
                symbolName: $avatarSymbolName,
                colorIndex: $avatarColorIndex,
                imageData: $avatarImageData,
                avatar: AvatarIdea(name: name, description: publicDescription, backstory: backstory),
                name: previewAgent.displayName
            )
            .noodleSheetSizing()
        }
        .confirmationDialog(
            "Delete Bot?",
            isPresented: $confirmingDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Bot", role: .destructive) {
                guard let conversation = directConversation else { return }
                if store.delete(conversation) { dismiss() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let conversation = directConversation {
                Text(store.deletionMessage(for: conversation))
            }
        }
    }

    private var directConversation: BotConversation? {
        store.conversations.first {
            $0.kind == .direct && $0.participantIDs == [agent.id]
        }
    }

    /// The Noodle Hub this Mac's user keeps the bot on, when they can share it there: not on their own Mac.
    private var sharingHub: HubMirror? {
        store.hubMirror(forAgent: agent.id).flatMap {
            $0.owner(ofAgent: agent.id) == nil && $0.pairing.status?.canShareBots == true ? $0 : nil
        }
    }

    /// The Hubs a bot that runs here is shared through, each for as long as this Mac is connected to it.
    private var localSharingHubs: [HubMirror] {
        HubHarnessChoice(identifier: selectedHarnessIdentifier) == nil ? store.sharingHubs(forLocalAgent: agent.id) : []
    }

    private var canSave: Bool {
        ConversationName.error(for: name) == nil && (HubHarnessChoice(identifier: selectedHarnessIdentifier) != nil ||
            store.runtime.availableInstallations.contains {
                $0.provider.rawValue == selectedHarnessIdentifier
            })
    }

    private var previewAgent: AgentRecord {
        var preview = agent
        let editedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !editedName.isEmpty { preview.displayName = editedName }
        preview.avatarSymbolName = avatarSymbolName
        preview.avatarColorIndex = avatarColorIndex
        preview.avatarImageData = avatarImageData
        return preview
    }

    private func save() {
        if store.saveSettings(background: backgroundDraft, for: directConversation, saving: {
            store.updateAgent(
                agent,
                name: name,
                harnessIdentifier: selectedHarnessIdentifier,
                modelIdentifier: selectedModelIdentifier.nilIfEmpty,
                reasoningEffort: selectedEffort.nilIfEmpty,
                avatarSymbolName: avatarSymbolName,
                avatarColorIndex: avatarColorIndex,
                avatarImageData: avatarImageData,
                publicDescription: publicDescription,
                backstory: backstory,
                mcpConnectionIDs: mcpConnectionIDs,
                computerIDs: computerIDs, browserIDs: browserIDs, calendarIDs: calendarIDs, reminderListIDs: reminderListIDs, imageGeneration: imageGeneration, folders: folders,
                harnessProfile: .some(selectedProfileID),
                sharedWith: sharingHub == nil ? nil : sharedWith,
                sharedOnHubs: localSharingHubs.isEmpty ? nil : sharedOnHubs,
                voice: .some(selectedVoice.nilIfEmpty)
            )
        }) {
            dismiss()
        }
    }
}

/// Whom a bot kept on a Noodle Hub is shared with: a row opening a sheet where everyone else on the Hub
/// is picked by tapping them; the enclosing editor saves the choice with the bot.
struct BotSharingPicker: View {
    let mirror: HubMirror
    @Binding var selectedIDs: Set<UUID>
    var title = "Sharing"

    static func people(on directory: URL, in selection: Binding<[URL: Set<UUID>]>) -> Binding<Set<UUID>> {
        return Binding(get: { selection.wrappedValue[directory] ?? [] },
                       set: { selection.wrappedValue[directory] = $0 })
    }

    var body: some View {
        SharingRow(title: title, count: selectedIDs.count) {
            SharingSheet(title: title, selection: $selectedIDs) { draft in
                SharingPeopleList(mirror: mirror, draft: draft)
            }
        }
    }
}

private struct SharingRow<Content: View>: View {
    let title: String
    let count: Int
    @ViewBuilder let content: () -> Content
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack {
                Label(title, systemImage: "person.2")
                Spacer()
                Text(count == 0 ? "None" : "\(count)").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $editing) {
            content().noodleSheetSizing()
        }
    }
}

private struct SharingSheet<Selection: Equatable, Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @Binding var selection: Selection
    @State private var draft: Selection
    let content: (Binding<Selection>) -> Content

    init(title: String, selection: Binding<Selection>, @ViewBuilder content: @escaping (Binding<Selection>) -> Content) {
        self.title = title
        _selection = selection
        _draft = State(initialValue: selection.wrappedValue)
        self.content = content
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Text(title).font(.headline)
                Spacer()
                Button("Apply") {
                    selection = draft
                    dismiss()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .disabled(draft == selection)
                .keyboardShortcut(.defaultAction)
            }
            content($draft)
        }
        .padding(20)
        .frame(width: 480)
    }
}

private struct SharingPeopleList: View {
    let mirror: HubMirror
    @Binding var draft: Set<UUID>
    @State private var people: [LinkPerson]?
    @State private var failure: String?

    var body: some View {
        Group {
            if let people, people.isEmpty {
                Text("Nobody else is on this Hub").font(.caption).foregroundStyle(.secondary)
            } else if let people {
                BotSharingPeople(people: people, selectedIDs: $draft)
            } else if let failure {
                Text(failure).font(.caption).foregroundStyle(.red)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            do { people = try await mirror.people() } catch { failure = error.localizedDescription }
        }
    }
}

/// Everyone else on the Hub, each tapped to share the bot with them or stop.
struct BotSharingPeople: View {
    let people: [LinkPerson]
    @Binding var selectedIDs: Set<UUID>

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], alignment: .leading, spacing: 10) {
            ForEach(people) { person($0) }
        }
    }

    private func person(_ person: LinkPerson) -> some View {
        let selected = selectedIDs.contains(person.id)
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                if selected { selectedIDs.remove(person.id) } else { selectedIDs.insert(person.id) }
            }
        } label: {
            VStack(spacing: 5) {
                PersonBadge(name: person.name, avatar: person.avatar, id: person.id, size: 44)
                    .padding(3)
                    .overlay { Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.system(size: 16))
                                .background(.background, in: Circle())
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .opacity(selected ? 1 : 0.55)
                Text(person.name)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(width: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(selected ? "Stop sharing with \(person.name)" : "Share with \(person.name)")
        .accessibilityLabel(person.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private extension AgentRecord {
    /// As its avatar draws it.
    var icon: IconAppearance { IconAppearance(symbol: avatarSymbolName, colour: avatarColorIndex ?? accentSeed, image: avatarImageData) }
}

private struct BotIconEditor: View {
    @Binding var symbolName: String?
    @Binding var colorIndex: Int
    @Binding var imageData: Data?
    let avatar: AvatarIdea
    let name: String

    private static let symbols = [
        "sparkles",
        "bolt.fill",
        "brain.head.profile",
        "hammer.fill",
        "terminal.fill",
        "magnifyingglass",
        "shippingbox.fill",
        "paintbrush.fill",
        "checkmark.seal.fill",
        "ladybug.fill",
        "wand.and.stars",
        "gearshape.2.fill"
    ]

    var body: some View {
        // Bot icons are stored as JPEG, and the colour stays the bot's own seed
        // until the user picks one. Done always records a symbol, as it always has.
        IconEditorSheet(
            title: "Bot Icon",
            icon: Binding(
                get: { IconAppearance(symbol: symbolName, colour: colorIndex, image: imageData) },
                set: { icon in
                    symbolName = icon.iconSymbol ?? BotAvatar.defaultSymbol
                    colorIndex = icon.iconColour
                    imageData = icon.iconImage
                }
            ),
            symbol: BotAvatar.defaultSymbol,
            symbols: Self.symbols,
            encoding: .jpeg(quality: 0.86),
            name: name,
            avatar: avatar,
            faces: BotFaces.all.map(\.imageData)
        )
    }
}

struct GroupInfoSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let conversation: BotConversation
    @State private var name: String
    @State private var publicDescription: String
    @State private var selectedIDs: Set<UUID>
    @State private var folders: [AgentFolder]
    @State private var leadID: UUID?
    @State private var archive: GroupArchiveChoice
    @State private var backgroundDraft: BackgroundSelection?
    @State private var confirmingDeletion = false
    @FocusState private var nameFocused: Bool

    init(conversation: BotConversation) {
        self.conversation = conversation
        _name = State(initialValue: conversation.displayName)
        _publicDescription = State(initialValue: conversation.publicDescription ?? "")
        _selectedIDs = State(initialValue: Set(conversation.participantIDs))
        _folders = State(initialValue: conversation.folders ?? [])
        _leadID = State(initialValue: conversation.lead)
        _archive = State(initialValue: GroupArchiveChoice(conversation.archiveAt))
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(heading: "Group Info", title: "Save", enabled: canSave, action: save)

            Divider()

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    ConversationAvatar(
                        participants: selectedBots,
                        isGroup: true,
                        size: 64
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Group name", text: $name, axis: .horizontal)
                            .lineLimit(1)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled(false)
                            .focused($nameFocused)
                            .onSubmit { if canSave { save() } }
                        Text(selectedIDs.count == 1 ? "1 bot" : "\(selectedIDs.count) bots")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                NameValidationMessage(name: name)

                SheetDescriptionField(title: "Description", prompt: "Describe the purpose and context of this group…", text: $publicDescription,
                                      footnote: "Shared with every bot in this group so they understand its purpose.")

                let candidates = store.groupCandidates(on: store.hubMirror(forConversation: conversation.id))
                let origins = store.origins(of: candidates)
                GroupMemberPicker(agents: candidates, selectedIDs: $selectedIDs, lead: $leadID, place: { origins[$0.id] })

                Text("Add at least one bot. Membership changes apply to future messages. Right-click a bot to make it the lead: it hears your messages first.")
                    .font(.caption)
                    .foregroundStyle(!selectedIDs.isEmpty ? Color.secondary : Color.red)

                // A Hub's bots run there, out of reach of this Mac's folders.
                if store.hubMirror(forConversation: conversation.id) == nil {
                    FoldersSettingsRow(folders: $folders, owner: .group, root: store.repository.rootURL)
                }

                if store.canScheduleArchive(of: conversation) {
                    GroupArchivePicker(choice: $archive)
                }
                ConversationBackgroundSettingsRow(conversation: conversation, draft: $backgroundDraft)

                Divider()

                DestructiveActionButton(title: "Delete Group") {
                    confirmingDeletion = true
                }
            }
            .padding(20)
        }
        .frame(width: 460)
        .confirmationDialog(
            "Delete Group?",
            isPresented: $confirmingDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Group", role: .destructive) {
                if store.delete(conversation) { dismiss() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.deletionMessage(for: conversation))
        }
        .onAppear { nameFocused = true }
    }

    private var selectedBots: [AgentRecord] {
        store.agents.filter { selectedIDs.contains($0.id) }
    }

    private func save() {
        if store.saveSettings(background: backgroundDraft, for: conversation, saving: {
            store.updateGroup(conversation, named: name, publicDescription: publicDescription, participantIDs: selectedIDs,
                              lead: leadID.flatMap { selectedIDs.contains($0) ? $0 : nil }, folders: folders,
                              archiveSchedule: archive.schedule)
        }) {
            dismiss()
        }
    }

    private var canSave: Bool {
        ConversationName.error(for: name) == nil && !selectedIDs.isEmpty && archive.valid &&
            (archive.schedule == nil || store.canScheduleArchive(of: conversation)) &&
            (archive.schedule != nil || backgroundDraft != nil ||
            conversation.editChanges(name: name, description: publicDescription, members: selectedIDs, folders: folders, lead: leadID))
    }
}

private struct PointingHandCursorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        PointingHandCursorNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

private final class PointingHandCursorNSView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct NewGroupSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var publicDescription = ""
    @State private var selectedIDs = Set<UUID>()
    @State private var folders: [AgentFolder] = []
    /// The joined Hub to keep the group on, or nil for this Mac.
    @State private var hubID: ObjectIdentifier?
    @State private var archive = GroupArchiveChoice()
    @State private var backgroundDraft: BackgroundSelection?
    @FocusState private var nameFocused: Bool

    init(participantIDs: Set<UUID> = []) {
        _selectedIDs = State(initialValue: participantIDs)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(heading: "New Group", title: "Create", enabled: canCreate) {
                _ = store.createGroup(named: name, publicDescription: publicDescription, participantIDs: selectedIDs,
                                      folders: hub == nil ? folders : [], background: backgroundDraft, on: hub,
                                      archiveSchedule: archive.schedule)
            }

            Divider()

            TextField("Group name", text: $name, axis: .horizontal)
                .lineLimit(1)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .padding(.horizontal, 16)
                .padding(.top, 16)

            NameValidationMessage(name: name)
                .padding(.horizontal, 16)

            SheetDescriptionField(title: "Description", prompt: "Describe the purpose and context of this group…", text: $publicDescription,
                                  footnote: "Shared with every bot in this group so they understand its purpose.")
                .padding(.horizontal, 16)
                .padding(.top, 12)

            // Only someone who joined a Hub chooses: a group is all this Mac's bots, or all one Hub's.
            if !store.hubMirrors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Location").font(.caption.weight(.semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        GroupLocationTile(title: "This Mac", systemImage: "laptopcomputer", isSelected: hubID == nil) {
                            hubID = nil
                        }
                        ForEach(store.hubMirrors, id: \.pairing.directory) { mirror in
                            GroupLocationTile(title: mirror.pairing.hub?.name ?? "Noodle Hub", systemImage: "server.rack",
                                              isSelected: hubID == ObjectIdentifier(mirror)) {
                                hubID = ObjectIdentifier(mirror)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .onChange(of: hubID) {
                    selectedIDs.formIntersection(candidates.map(\.id))
                    if hub?.schedulesGroupArchive == false { archive = GroupArchiveChoice() }
                }
            }

            let origins = store.origins(of: candidates)
            GroupMemberPicker(agents: candidates, selectedIDs: $selectedIDs, place: { origins[$0.id] })
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)

            Text("Add at least one bot. You can change the members later.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 14)

            if hub == nil {
                FoldersSettingsRow(folders: $folders, owner: .group, root: store.repository.rootURL)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }

            if hub?.schedulesGroupArchive != false {
                GroupArchivePicker(choice: $archive)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
            ConversationBackgroundSettingsRow(draft: $backgroundDraft)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .frame(width: 480)
        .onAppear {
            nameFocused = true
            // In a Hub's space, on that Hub, so the new group shows there.
            hubID = store.groupCreationHub(participantIDs: selectedIDs).map(ObjectIdentifier.init)
        }
    }

    private var hub: HubMirror? { store.hubMirrors.first { ObjectIdentifier($0) == hubID } }

    private var candidates: [AgentRecord] { store.groupCandidates(on: hub) }

    private var canCreate: Bool {
        ConversationName.error(for: name) == nil && !selectedIDs.isEmpty && archive.valid &&
            (archive.schedule == nil || hub?.schedulesGroupArchive != false)
    }
}

/// Where a new group is kept: this Mac or one joined Hub, chosen as one tile among them.
private struct GroupLocationTile: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isSelected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension GroupMemberPicker {
    /// Noodle's: each member opens its profile, and messaging it opens a window of its own beside the sheet.
    init(agents: [AgentRecord], selectedIDs: Binding<Set<UUID>>, lead: Binding<UUID?>? = nil,
         place: @escaping (AgentRecord) -> String? = { _ in nil }) {
        self.init(agents: agents, selectedIDs: selectedIDs, lead: lead, place: place,
                  member: { AnyView(AgentProfileButton(agent: $0, size: 48, showsShadow: true, opensMessageInSeparateWindow: true)) },
                  chooserPicture: { AnyView(BotAvatar(agent: $0, size: 32)) })
    }
}

extension GroupMemberChooser {
    /// Noodle's: each bot by its picture.
    init(agents: [AgentRecord], selectedIDs: Binding<Set<UUID>>, search: Binding<String>) {
        self.init(agents: agents, selectedIDs: selectedIDs, search: search, picture: { AnyView(BotAvatar(agent: $0, size: 32)) })
    }
}

/// Forward…: a file of one conversation sent on to another bot or group.
enum AttachmentForwarding {
    /// The bots and groups a file can go to, found and ordered as the conversation picker finds them: by
    /// name, newest first. The file's own conversation and those that take no messages now are left out.
    @MainActor static func targets(in store: NoodleStore, from conversationID: UUID, search: String) -> [AgentPickerItem] {
        let open = Set(store.conversations.filter {
            $0.id != conversationID && store.composerUnavailableReason(for: $0) == nil
        }.map(\.id))
        return AgentPickerItem.visible(AgentPickerItem.items(in: store, floating: []).filter { open.contains($0.id) },
                                       filter: search)
    }
}

extension ForwardAttachmentSheet {
    /// Noodle's bots and groups, with their pictures. A file only its Hub has comes down first, to go up again
    /// with the forwarded copy, or to become each background, as Use Here does.
    init(_ request: AttachmentForwardRequest, store: NoodleStore) {
        let attachment = request.attachment
        let send: (UUID, String) async throws -> Void = { id, comment in
            if store.hubKeeping(attachment) != nil, await store.downloadedFile(attachment) == nil {
                throw HubDownloadFailed()
            }
            try store.forward(attachment, to: id, comment: comment)
        }
        let action: Action = switch request.purpose {
        case .forward: .send(send)
        case .useAsBackground: .useAsBackground { await store.useAttachmentAsBackground(attachment, in: $0) }
        }
        self.init(attachment: attachment,
                  targets: { search in
                      AttachmentForwarding.targets(in: store, from: attachment.conversationID, search: search)
                          .map { ForwardTarget(id: $0.id, title: $0.title) }
                  },
                  picture: { id in
                      let conversation = store.conversations.first { $0.id == id }
                      return AnyView(ConversationAvatar(participants: conversation.map { store.shownParticipants(for: $0) } ?? [],
                                                        isGroup: conversation?.kind == .group, size: 28))
                  },
                  action: action)
    }
}

/// The sheet stays open, saying why, when the Hub's file does not come down.
private struct HubDownloadFailed: LocalizedError {
    var errorDescription: String? { "The file could not be downloaded from its Hub." }
}

extension NoodleStore: PatchReviewHost {
    func patchAnnotations(on attachment: ConversationAttachment) -> [AttachmentAnnotation] {
        (attachmentsByConversation[attachment.conversationID] ?? []).compactMap(\.annotation)
            .filter { $0.sourceAttachmentID == attachment.id }
    }
}

/// Settings › Groups: every group; a group's picture opens its profile. A Hub's groups are unarchived from that Hub
/// in Settings › Hub, as on Mobile.
struct GroupsSettingsView: View {
    @Environment(NoodleStore.self) private var store

    var body: some View {
        GroupsSettingsList(
            groups: store.conversations.filter { $0.kind == .group }, members: "bots",
            // Grayed as an archived bot is; its profile offers only Unarchive and Delete.
            picture: { AnyView(GroupProfileButton(group: $0).grayscale($0.archivedAt != nil ? 1 : 0)) },
            subtitle: { group in
                let members = store.participants(for: group).map(\.displayName).joined(separator: ", ")
                return [store.hubMirror(forConversation: group.id)?.pairing.hub?.name, members.isEmpty ? nil : members]
                    .compactMap { $0 }.joined(separator: " · ")
            },
            archived: { group in
                guard store.hubMirror(forConversation: group.id) == nil else { return nil }
                return Binding(get: { group.archivedAt != nil }, set: { store.setArchived($0, conversationID: group.id) })
            })
    }
}

extension NoodleStore: AgentConfigurationHost {
    func lentHarness(_ choice: HubHarnessChoice) -> (harness: LinkHarness?, hubName: String?) {
        let hub = hubs.hubs.first { $0.hub?.key == choice.hub }
        return (hub?.status?.harnesses.first { $0.provider == choice.provider && $0.profile == choice.profile }, hub?.hub?.name)
    }
}

extension NoodleStore: AttachmentOpeningHost {}
