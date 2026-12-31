// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import BrowserEngine
import BrowserService
import ComputerEngine
import HubLink
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings
import NoodleSettingsUI
import NoodletRuntime
import PionCore
import SwiftUI

/// The sidebar of Investigations, groups and agents beside the conversation that is selected.
struct MainWindow: View {
    let model: PionModel
    @Bindable var window: WindowState
    let setup: HarnessSetupController
    let computers: ComputerStore?
    let browsers: BrowserPresentation?
    let applets: EmbeddedAppletHost?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    /// The browsers there when New Browser opened, so the one it made is shown after.
    @State private var browsersBeforeCreating: Set<UUID> = []
    @State private var threatsContainerSize = CGSize(width: 1000, height: 760)

    var body: some View {
        Group {
            if let computers, OrganisationStatus.shared.allows(.computers) {
                mainContent.computerErrorAlert(store: computers)
            } else {
                mainContent
            }
        }
        .onChange(of: OrganisationStatus.shared.allows(.computers)) { _, allowed in
            if !allowed {
                window.creatingComputer = nil
                window.selectedComputer = nil
            }
        }
        .sheet(item: $window.creatingComputer) { kind in
            if let computers, OrganisationStatus.shared.allows(.computers) {
                PionNewComputerView(store: computers, kind: kind) { id in
                    window.searchText = ""
                    window.selectSidebarItem(.computer(id), in: model, fromKeyboard: false)
                }
            }
        }
        .onChange(of: OrganisationStatus.shared.allows(.browsers)) { _, allowed in
            if !allowed {
                window.creatingBrowser = false
                window.selectedBrowser = nil
            }
        }
        .onChange(of: window.creatingBrowser) { _, creating in
            if creating { browsersBeforeCreating = Set(browsers?.library.profiles.map(\.id) ?? []) }
        }
        .sheet(isPresented: $window.creatingBrowser, onDismiss: {
            guard let made = browsers?.library.profiles.first(where: { !browsersBeforeCreating.contains($0.id) }) else { return }
            window.searchText = ""
            window.selectSidebarItem(.browser(made.id), in: model, fromKeyboard: false)
        }) {
            if let browsers, OrganisationStatus.shared.allows(.browsers) { BrowserProfileEditor(presentation: browsers) }
        }
    }

    @ViewBuilder private var mainContent: some View {
        if model.showsWelcome {
            WelcomeView(model: model, setup: setup)
                .background { Backdrop().ignoresSafeArea() }
                // Noodle's: the close button asks first, and leaving counts as Not Now.
                .background(WelcomeCloseGuard { model.finishWelcome() })
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .onAppear { window.openMain = { openWindow(id: "main") } }
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(model: model, window: window, computers: computers, browsers: browsers, applets: applets)
                .navigationSplitViewColumnWidth(min: 280, ideal: 326, max: 380)
        } detail: {
            if let id = window.selectedComputer, let computers, OrganisationStatus.shared.allows(.computers) {
                PionSelectedComputer(store: computers, id: id) { window.selectedComputer = nil }
                    .disabled(model.isScripted)
            } else if let id = window.selectedBrowser, let browsers, OrganisationStatus.shared.allows(.browsers) {
                PionSelectedBrowser(presentation: browsers, id: id, opensPages: !model.isScripted, report: { model.problem = $0 }) { window.selectedBrowser = nil }
                    .disabled(model.isScripted)
            } else if let category = window.selectedAppletCategory, let applets {
                AppletCategoryPage(library: applets.library, runtime: applets.runtime, category: category) {
                    window.selectedAppletCategory = nil
                }
                .id(category)
            } else if let tool = window.selectedTool.flatMap({ id in model.connectionsController.registry.connections.first { $0.id == id } }) {
                ToolPage(controller: model.connectionsController, connectionID: tool.id,
                         profileButton: { agent, label in
                             AnyView(AgentProfileButton(model: model, agent: agent, label: label, edit: { window.sheet = .editAgent(agent) }))
                         },
                         picture: { agent, size in AnyView(AgentMark(agent: agent, size: size)) },
                         chooser: { agents, chosen, search in
                             AnyView(GroupMemberChooser(agents: agents, selectedIDs: chosen, search: search,
                                                        words: GroupMemberWords(bot: "agent", bots: "agents", group: "tool"),
                                                        picture: { AnyView(AgentMark(agent: $0, size: 32)) }))
                         })
                .navigationTitle(tool.name)
                .id(tool.id)
            } else if let conversation = model.conversation(model.selection) {
                // Kept while the selection changes, as Noodle's is: only the transcript is replaced.
                ConversationView(model: model, window: window, conversation: conversation, presentsThreatsSheet: false)
            } else if model.agents.isEmpty {
                ContentUnavailableView {
                    Label("No Agents", systemImage: "person.2")
                } description: {
                    Text("Create an agent to start investigating.")
                } actions: {
                    Button("Set Up Your Team") { model.showWelcome() }
                        .buttonStyle(.borderedProminent)
                    Button("New Agent") { window.sheet = .newAgent }
                        .buttonStyle(.accentLink)
                }
            } else {
                ContentUnavailableView("No Conversation Selected", systemImage: "shield.lefthalf.filled")
            }
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { threatsContainerSize = $0 }
        // A native sheet makes the whole window, its toolbar included, modal.
        .modifier(InvestigationThreatsSheet(model: model, window: window, investigation: model.investigation(model.selection),
                                            containerSize: threatsContainerSize))
        // As in Noodle: the toolbar draws no band of its own over the content beneath it.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .modifier(ConversationSheets(model: model, window: window, selection: $model.selection))
        .modifier(RecoveryConfirmations(window: window))
        .commandPalette(isPresented: $window.showsCommandPalette) { commandPaletteItems }
        .onAppear {
            window.openMain = { openWindow(id: "main") }
            #if PION_DEV_HOOKS
            ScenarioSession.openWindow = { openWindow(id: $0) }
            #endif
            // As in Noodle: the conversations left in windows of their own open again, unless they float.
            PionWindows.conversations?.openMainWindow = { openWindow(id: "main") }
            PionWindows.conversations?.restoreWindows { id in
                if !FloatingConversations.shared.contains(id) { openWindow(id: "conversation", value: id) }
            }
        }
        .background {
            if let registry = PionWindows.conversations {
                ConversationWindowHost(registry: registry, conversationID: model.selection, isMainWindow: true) {
                    if let id = $0 { model.markRead(id) }
                }
            }
        }
        .focusedSceneValue(\.pionConversation, ConversationCommandContext(selection: $model.selection, window: window,
            search: { window.searchFocusRequest = UUID() }))
        .onChange(of: model.selection) { _, id in
            guard let id else { window.selectedFromKeyboard = false; return }
            window.selectedTool = nil
            window.selectedComputer = nil
            window.selectedBrowser = nil
            window.selectedAppletCategory = nil
            model.markRead(id)
            guard !window.selectedFromKeyboard else { window.selectedFromKeyboard = false; return }
            window.composerFocusRequest = UUID()
        }
    }
}

private struct AppletSidebar: View {
    @ObservedObject var library: AppletLibrary
    let icons: Bool
    let selected: String?
    let pins: [UUID]
    let pinned: ((UUID) -> Binding<Bool>)?
    let select: (String) -> Void

    var body: some View {
        let categories = library.categoryGroups(in: .personal).filter { !pins.contains($0.pinID) }
        if !categories.isEmpty {
            SidebarSection(title: "Applets", icons: icons) {
                ForEach(categories) { category in
                    AppletCategoryItem(category: category, icons: icons, selected: selected == category.id,
                                       pinned: pinned?(category.pinID)) { select(category.id) }
                        .tag(WindowState.SidebarItem.appletCategory(category.id))
                }
            }
        }
    }
}

private struct AppletCategoryItem: View {
    let category: AppletLibrary.Category
    let icons: Bool
    let selected: Bool
    let pinned: Binding<Bool>?
    let select: () -> Void

    var body: some View {
        let count = category.entries.count
        SidebarPlace(title: category.id.capitalized, detail: count == 1 ? "1 applet" : "\(count) applets",
                     icons: icons, selected: selected, select: select) { size in
            Image(systemName: NoodletManifest.symbol(forCategory: category.id))
                .font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(Color.markInk)
                .graphiteDisc(size: size)
        }
        .contextMenu {
            if let pinned { Button(pinned.wrappedValue ? "Unpin" : "Pin") { pinned.wrappedValue.toggle() } }
        }
    }
}

private extension AppletLibrary.Category {
    /// How the pins name it.
    var pinID: UUID { UUID(naming: "pion.applet-category.\(id)") }
}

/// An applet's own icon.
private struct AppletIcon: View {
    let library: AppletLibrary
    let entry: LibraryEntry
    let size: CGFloat

    var body: some View {
        if let icon = library.icon(of: entry) {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "square.grid.2x2").font(.system(size: size * 0.6)).foregroundStyle(.secondary).frame(width: size, height: size)
        }
    }
}

/// Says what went wrong with an applet, whether or not the sidebar lists any.
private struct AppletProblems: ViewModifier {
    @ObservedObject var library: AppletLibrary
    @ObservedObject var runtime: AppletRuntime
    let report: (String) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: runtime.error) { _, error in
                if let error { runtime.error = nil; report(error) }
            }
            .onChange(of: library.error) { _, error in
                if let error { library.error = nil; report(error) }
            }
    }
}

/// The category's applets as the Applet library shows them; opening one brings its own window forward.
private struct AppletCategoryPage: View {
    @ObservedObject var library: AppletLibrary
    let runtime: AppletRuntime
    let category: String
    let removed: () -> Void
    @State private var search = ""

    var body: some View {
        let group = library.categoryGroups(in: .personal).first { $0.id == category }
        let entries = group?.entries.filter { search.isEmpty || SearchQuery.matches(search, [$0.title, $0.package.manifest.summary]) } ?? []
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 400), spacing: 18)], spacing: 22) {
                ForEach(entries) { NoodletCard(library: library, runtime: runtime, entry: $0, hides: false) }
            }
            .padding(20)
        }
        .overlay { if entries.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .toolbar, prompt: "Search Applets")
        .foldsToolbarSearch()
        // The system's search field, on the right: without the spacer it follows the sidebar.
        .toolbar {
            ToolbarSpacer(.flexible)
            DefaultToolbarItem(kind: .search, placement: .automatic)
        }
        .navigationTitle(category.capitalized)
        .onChange(of: group == nil, initial: true) { _, gone in if gone { removed() } }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    let model: PionModel
    @Bindable var window: WindowState
    let computers: ComputerStore?
    let browsers: BrowserPresentation?
    let applets: EmbeddedAppletHost?
    @AppStorage(SidebarOptions.showsClosedKey) private var showsClosed = false
    @AppStorage(SidebarTools.key) private var showsTools = false
    @AppStorage(ConversationListStyle.key) private var style = ConversationListStyle.standard.rawValue
    @State private var closedLimit = SidebarOptions.closedShown
    @FocusState private var searchFocused: Bool
    @SceneStorage("PionClosedExpanded") private var closedExpanded = true
    @AppStorage(TaskListFilter.key) private var taskFilter = TaskListFilter.standard
    @AppStorage(ConversationOrder.key) private var order = ConversationOrder.standard.rawValue
    @AppStorage(ConversationRowDetail.key) private var rowDetail = ConversationRowDetail.standard.rawValue
    @State private var showsAllMentions = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let line = ConversationRowDetail(rawValue: rowDetail) ?? .standard
        reportingApplets(Group {
            if let search = model.sidebarSearch(window.searchText, showingAll: showsAllMentions, mentions: window.mentions) {
                let others = found(window.searchText)
                SidebarSearchResults(
                    sections: [("Investigations", search.investigations), ("Agents", search.agents), ("Groups", search.groups)],
                    others: others,
                    mentions: search.mentions, hiddenMentions: search.hiddenMentions, term: ConversationSearch(window.searchText),
                    selection: model.selection, select: { model.selection = $0 },
                    pickMessage: { match in
                        model.selection = match.conversationID
                        model.revealMessage(match.messageID, in: match.conversationID)
                    },
                    showAll: { showsAllMentions = true },
                    conversation: { model.conversation($0) },
                    mentionPicture: { AnyView(ConversationPicture(model: model, conversation: $0, size: SidebarItemDensity.compact.rowPicture)) },
                    mentionTitle: { model.title(of: $0) },
                    row: { ConversationChoiceRow(model: model, conversation: $0, line: line).sidebarItemInsets() },
                    menu: { ConversationRowMenu(model: model, window: window, conversation: $0) })
                .overlay { if search.isEmpty, others.isEmpty { ContentUnavailableView.search(text: window.searchText) } }
            } else {
                if ConversationListStyle(rawValue: style) == .icons {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) { sections(line: line, icons: true) }
                            .padding(.horizontal, 10)
                            .padding(.bottom, 10)
                            .focusSection()
                    }
                } else {
                    List(selection: Binding(get: { window.sidebarItem(in: model) }, set: select)) {
                        sections(line: line, icons: false)
                    }
                    .listStyle(.sidebar)
                }
            }
        })
        .modifier(SidebarToolDialogs(controller: model.connectionsController))
        .environment(\.sidebarItemDensity, .compact)
        // As in Noodle: Tab in the list goes to the message field, and Shift-Tab there comes back.
        .modifier(ConversationListKeyboardNavigation(hasSelection: model.selection != nil, selection: window.sidebarItem(in: model), searchIsFocused: searchFocused,
            focusComposer: { window.composerFocusRequest = UUID() }, focusRequest: window.sidebarFocusRequest))
        // As Noodle's: the list draws no background of its own, so the window's backdrop carries on under it, a
        // little darker.
        .scrollContentBackground(.hidden)
        .background(Color.black.opacity(colorScheme == .dark ? 0.24 : 0.04).ignoresSafeArea())
        .onAppear { window.hasSidebar = true }
        .onChange(of: window.searchText) {
            showsAllMentions = false
            model.findMentions(window.searchText, with: window.mentions)
        }
        .searchable(text: $window.searchText, placement: .sidebar, prompt: "Search Conversations")
        .searchFocused($searchFocused)
        .onChange(of: window.searchFocusRequest) { searchFocused = true }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("New Investigation") { window.sheet = .newInvestigation }.disabled(model.agents.isEmpty)
                    Button("New Group") { window.sheet = .newGroup }.disabled(model.agents.isEmpty)
                    Button("New Agent") { window.sheet = .newAgent }
                    Divider()
                    ForEach(WindowState.ComputerCreation.allCases) { kind in
                        Button(kind.rawValue) { window.creatingComputer = kind }
                            .disabled(computers == nil || !OrganisationStatus.shared.allows(.computers))
                    }
                    Divider()
                    Button("New Browser") { window.creatingBrowser = true }
                        .disabled(browsers == nil || !OrganisationStatus.shared.allows(.browsers))
                } label: { Label("New", systemImage: "plus") }
                    .help("New Investigation, Group, Agent, Computer or Browser")
            }
        }
    }

    private func select(_ item: WindowState.SidebarItem?) {
        window.selectSidebarItem(item, in: model, fromKeyboard: NSApp.currentEvent?.type == .keyDown)
    }

    @ViewBuilder private func sections(line: ConversationRowDetail, icons: Bool) -> some View {
        let sections = model.sidebarSections(ConversationOrder(rawValue: order) ?? .standard)
        let closed = model.investigations.filter(\.isClosed).sorted { $0.updatedAt > $1.updatedAt }
        KeepRunningNotice(model: model)
        SidebarApprovals(store: model, agents: model.agents, inList: !icons)
        SidebarTasks(store: model, filter: taskFilter, inList: !icons)
        pinned(sections.pinned, line: line, icons: icons)
        conversations(sections.unread, header: "Unread", line: line, icons: icons)
        conversations(sections.investigations, header: "Investigations", line: line, icons: icons)
        if showsClosed, !closed.isEmpty {
            if icons {
                DisclosureGroup(isExpanded: $closedExpanded) {
                    ConversationIconGrid { closedItems(closed, icons: true) }
                        .padding(.vertical, 4)
                    showMoreClosed(total: closed.count)
                } label: { SidebarGridHeading(title: "Closed") }
            } else {
                Section(isExpanded: $closedExpanded) {
                    closedItems(closed, icons: false)
                    showMoreClosed(total: closed.count)
                } header: { Text("Closed") }
            }
        }
        conversations(sections.agents, header: "Agents", line: line, icons: icons)
        conversations(sections.groups, header: "Groups", line: line, icons: icons)
        if let computers {
            ComputerSidebar(store: computers, sessions: { shownComputers }, icons: icons, selected: window.selectedComputer, pins: model.pins,
                            pinned: pinning, tag: { WindowState.SidebarItem.computer($0) }, select: { select(.computer($0)) })
        }
        if let browsers, OrganisationStatus.shared.allows(.browsers) {
            PionBrowserSidebar(presentation: browsers, icons: icons, selected: window.selectedBrowser, pins: model.pins, pinned: pinning,
                               select: { select(.browser($0)) })
        }
        if let applets {
            AppletSidebar(library: applets.library, icons: icons, selected: window.selectedAppletCategory, pins: model.pins, pinned: pinning,
                          select: { select(.appletCategory($0)) })
        }
        if showsTools, !model.connectionsController.registry.connections.isEmpty {
            if icons {
                SidebarTools(controller: model.connectionsController, inList: false, selected: window.selectedTool) {
                    select(.tool($0.id))
                }
            } else {
                Section("Tools") {
                    ForEach(model.connectionsController.registry.connections) { tool in
                        SidebarToolItem(controller: model.connectionsController, connection: tool, icons: false)
                            .sidebarItemInsets()
                            .tag(WindowState.SidebarItem.tool(tool.id))
                    }
                }
            }
        }
    }

    private var shownComputers: [ComputerSession] { OrganisationStatus.shared.allows(.computers) ? computers?.sessions ?? [] : [] }
    private var shownBrowsers: [BrowserProfile] { OrganisationStatus.shared.allows(.browsers) ? browsers?.library.profiles ?? [] : [] }
    private var shownApplets: [AppletLibrary.Category] { applets?.library.categoryGroups(in: .personal) ?? [] }
    /// Nil in a scenario, where only conversations offer their menu.
    private var pinning: ((UUID) -> Binding<Bool>)? { model.isScripted ? nil : { model.pinning($0) } }

    private enum Pin: Identifiable {
        case conversation(BotConversation), computer(ComputerSession), browser(BrowserProfile), applets(AppletLibrary.Category)
        var id: UUID {
            switch self {
            case .conversation(let conversation): conversation.id
            case .computer(let session): session.id
            case .browser(let profile): profile.id
            case .applets(let category): category.pinID
            }
        }
    }

    private func pinned(_ conversations: [BotConversation], line: ConversationRowDetail, icons: Bool) -> some View {
        Observed(object: computers) {
            Observed(object: browsers?.library) {
                Observed(object: applets?.library) {
                    let known = conversations.map(Pin.conversation) + shownComputers.map(Pin.computer) + shownBrowsers.map(Pin.browser)
                        + shownApplets.map(Pin.applets)
                    SidebarPins(items: model.pins.compactMap { id in known.first { $0.id == id } }, icons: icons, arrange: model.arrangePins) {
                        pinnedItem($0, line: line, icons: icons)
                    }
                }
            }
        }
    }

    @ViewBuilder private func pinnedItem(_ pin: Pin, line: ConversationRowDetail, icons: Bool) -> some View {
        switch pin {
        case .conversation(let conversation): conversationItem(conversation, line: line, icons: icons)
        case .computer(let session):
            if let computers {
                ComputerSidebarItem(store: computers, session: session, icons: icons, selected: window.selectedComputer == session.id,
                                    pinned: pinning?(session.id)) { select(.computer(session.id)) }
                    .tag(WindowState.SidebarItem.computer(session.id))
            }
        case .browser(let profile):
            if let browsers {
                PionBrowserSidebarItem(presentation: browsers, profile: profile, icons: icons, selected: window.selectedBrowser == profile.id,
                                       pinned: pinning?(profile.id)) { select(.browser(profile.id)) }
                    .tag(WindowState.SidebarItem.browser(profile.id))
            }
        case .applets(let category):
            AppletCategoryItem(category: category, icons: icons, selected: window.selectedAppletCategory == category.id,
                               pinned: pinning?(category.pinID)) { select(.appletCategory(category.id)) }
                .tag(WindowState.SidebarItem.appletCategory(category.id))
        }
    }

    /// The computers, browsers and applets a search finds by name, as Noodle finds what its Library holds.
    private func found(_ text: String) -> [(title: String, rows: [(id: String, view: AnyView)])] {
        guard let search = ConversationSearch(text) else { return [] }
        let entries = Dictionary(uniqueKeysWithValues: shownApplets.flatMap(\.entries).map { (UUID(naming: $0.id), $0) })
        let listed = entries.map { LibraryListing(id: $0.key, kind: .noodlet, title: $0.value.title) }
            + shownComputers.map { LibraryListing(id: $0.id, kind: .computer, title: $0.computer.name) }
            + shownBrowsers.map { LibraryListing(id: $0.id, kind: .browser, title: $0.name) }
        return LibrarySection.found(search, in: listed, noodlets: "Applets").map { section in
            (section.title, section.items.map { ($0.id.uuidString, AnyView(foundRow($0, applet: entries[$0.id]))) })
        }
    }

    @ViewBuilder private func foundRow(_ item: LibraryListing, applet: LibraryEntry?) -> some View {
        if let applet, let applets {
            SidebarFoundRow(title: item.title, open: { applets.runtime.open(applet.package) }) {
                AppletIcon(library: applets.library, entry: applet, size: $0)
            }
        } else if let computers, let session = shownComputers.first(where: { $0.id == item.id }) {
            ComputerFoundRow(store: computers, session: session, pinned: pinning?(item.id)) { select(.computer(item.id)) }
        } else if let browsers, let profile = shownBrowsers.first(where: { $0.id == item.id }) {
            SidebarFoundRow(title: item.title, open: { select(.browser(item.id)) }) { BrowserProfileIcon(profile: profile, size: $0) }
                .modifier(PionBrowserMenu(presentation: browsers, profile: profile, pinned: pinning?(item.id)))
        }
    }

    @ViewBuilder private func reportingApplets(_ content: some View) -> some View {
        if let applets {
            content.modifier(AppletProblems(library: applets.library, runtime: applets.runtime) { model.problem = $0 })
        } else {
            content
        }
    }

    private func closedItems(_ closed: [Investigation], icons: Bool) -> some View {
        ForEach(closed.prefix(closedLimit)) { investigation in
            Group {
                if icons {
                    tile(id: investigation.id, name: investigation.title, detail: investigation.sidebarDetail) { size in
                        SeverityGlyph(severity: investigation.severity, closed: true).scaleEffect(size / 18).frame(width: size, height: size)
                    }
                } else {
                    InvestigationRow(model: model, investigation: investigation).sidebarItemInsets()
                }
            }
            .tag(WindowState.SidebarItem.conversation(investigation.id))
            .contextMenu {
                if let conversation = model.conversation(investigation.id) {
                    ConversationRowMenu(model: model, window: window, conversation: conversation)
                }
            }
        }
    }

    @ViewBuilder private func showMoreClosed(total: Int) -> some View {
        if total > closedLimit {
            Button("Show \(min(total - closedLimit, SidebarOptions.closedShown)) More") { closedLimit += SidebarOptions.closedShown }
                .buttonStyle(.accentLink)
                .font(.caption)
                .selectionDisabled()
        }
    }

    @ViewBuilder private func conversations(_ items: [BotConversation], header: String, line: ConversationRowDetail, icons: Bool) -> some View {
        if !items.isEmpty {
            SidebarSection(title: header, icons: icons) {
                ForEach(items) { conversationItem($0, line: line, icons: icons) }
            }
        }
    }

    private func conversationItem(_ conversation: BotConversation, line: ConversationRowDetail, icons: Bool) -> some View {
        Group {
            if icons {
                let agent = conversation.kind == .direct ? model.agent(conversation.participantIDs.first) : nil
                let pause = agent.flatMap { model.interruption(of: $0) }
                let working = agent.map { model.phase(of: $0) == .working } ?? false
                let detail = model.investigation(conversation.id)?.sidebarDetail ?? model.rowDetail(for: conversation, showing: line)
                tile(id: conversation.id, name: model.title(of: conversation),
                     detail: pause ?? (working ? "Working" : detail), paused: pause != nil && agent?.isSuspended() != true,
                     working: working) { size in
                    ConversationPicture(model: model, conversation: conversation, size: size)
                }
            } else {
                ConversationChoiceRow(model: model, conversation: conversation, line: line).sidebarItemInsets()
            }
        }
        .tag(WindowState.SidebarItem.conversation(conversation.id))
        .conversationDropTarget { model.drop($0, onConversation: conversation.id) }
        .contextMenu { ConversationRowMenu(model: model, window: window, conversation: conversation) }
    }

    private func tile<Picture: View>(id: UUID, name: String, detail: String, paused: Bool = false, working: Bool = false,
                                     @ViewBuilder picture: @escaping (CGFloat) -> Picture) -> some View {
        let selected = model.selection == id && window.selectedTool == nil
        return Button { select(.conversation(id)) } label: {
            SidebarItemTile(title: name, detail: detail,
                            tone: paused ? AnyShapeStyle(.orange) : working ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary),
                            emphasized: paused || working, selected: selected) { size in
                picture(size).overlay(alignment: .topLeading) {
                    if model.isUnread(id) {
                        UnreadDot(isMuted: model.notifications(of: id) == .muted, size: 10, ringed: true).offset(x: -2, y: -2)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(name)
    }
}

/// A conversation's picture where it stands for the whole conversation: an Investigation's severity, an agent's
/// mark, or a group's.
struct ConversationPicture: View {
    let model: PionModel
    let conversation: BotConversation
    let size: CGFloat

    var body: some View {
        if let investigation = model.investigation(conversation.id) {
            SeverityGlyph(severity: investigation.severity, closed: investigation.isClosed)
                .scaleEffect(size / 18).frame(width: size, height: size)
        } else if conversation.kind == .direct, let agent = model.agent(conversation.participantIDs.first) {
            AgentMark(agent: agent, size: size, phase: model.phase(of: agent))
        } else {
            GroupSigil(members: model.members(of: conversation).map(\.id), size: size)
        }
    }
}

// MARK: Command palette

extension MainWindow {
    private var computersAllowed: Bool { computers != nil && OrganisationStatus.shared.allows(.computers) }
    private var browsersAllowed: Bool { browsers != nil && OrganisationStatus.shared.allows(.browsers) }

    /// Every Investigation, group and agent, the most recent first, then the computers, browsers and applets, then the
    /// commands of the menus and the sidebar's, acting on what the window shows.
    var commandPaletteItems: [CommandPaletteItem] {
        var items = model.conversations.sorted { model.lastActivity(of: $0) > model.lastActivity(of: $1) }.map(paletteItem)
        if computersAllowed, let computers {
            items += computers.sessions.map { session in
                CommandPaletteItem(id: session.id.uuidString, kind: .machine, title: session.computer.name,
                                   detail: session.phase.label, icon: AnyView(ComputerMark(session: session, size: 24))) {
                    window.selectSidebarItem(.computer(session.id), in: model, fromKeyboard: false)
                }
            }
        }
        if browsersAllowed, let browsers {
            items += browsers.library.profiles.map { profile in
                CommandPaletteItem(id: profile.id.uuidString, kind: .browser, title: profile.name,
                                   detail: profile.tabs.count == 1 ? "1 tab" : "\(profile.tabs.count) tabs",
                                   icon: AnyView(BrowserProfileIcon(profile: profile, size: 24))) {
                    window.selectSidebarItem(.browser(profile.id), in: model, fromKeyboard: false)
                }
            }
        }
        if let applets {
            items += applets.library.categoryGroups(in: .personal).flatMap(\.entries).map { entry in
                CommandPaletteItem(id: "applet:" + entry.id, kind: .noodlet, title: entry.title, detail: "Applet",
                                   icon: AnyView(AppletIcon(library: applets.library, entry: entry, size: 24))) {
                    applets.runtime.open(entry.package)
                }
            }
        }
        if !model.agents.isEmpty {
            items.append(.command("New Investigation", symbol: "plus.magnifyingglass", shortcut: PionShortcuts.newInvestigation) {
                window.sheet = .newInvestigation
            })
            items.append(.command("New Group", symbol: "person.3", shortcut: PionShortcuts.newGroup) { window.sheet = .newGroup })
        }
        items.append(.command("New Agent", symbol: "person.crop.circle.badge.plus", shortcut: PionShortcuts.newAgent) {
            window.sheet = .newAgent
        })
        if computersAllowed {
            for kind in WindowState.ComputerCreation.allCases {
                items.append(.command(kind.rawValue, symbol: "desktopcomputer") { window.creatingComputer = kind })
            }
        }
        if browsersAllowed { items.append(.command("New Browser", symbol: "globe") { window.creatingBrowser = true }) }
        items.append(.command("Search Conversations", symbol: "magnifyingglass", shortcut: PionShortcuts.searchConversations) {
            window.searchFocusRequest = UUID()
        })
        if let conversation = model.conversation(model.selection), window.sidebarItem(in: model) == .conversation(conversation.id) {
            items += paletteCommands(for: conversation)
        }
        if let id = window.selectedComputer, computersAllowed, let session = computers?.sessions.first(where: { $0.id == id }) {
            items.append(pinCommand(id, name: session.computer.name))
        }
        if let id = window.selectedComputer, computersAllowed, let computers, let session = computers.sessions.first(where: { $0.id == id }),
           !session.phase.busy {
            let running = session.phase == .running
            items.append(.command(running ? "Stop" : "Start", symbol: running ? "power" : "play.fill", on: session.computer.name) {
                Task { if running { await computers.stop(session) } else { await computers.start(session) } }
            })
        }
        if let id = window.selectedBrowser, browsersAllowed, let browsers, let profile = browsers.library.profiles.first(where: { $0.id == id }) {
            items.append(pinCommand(id, name: profile.name))
            items.append(.command("Edit Browser…", symbol: "pencil", on: profile.name) { browsers.editing = profile })
            items.append(.command(profile.paused ? "Resume Agents" : "Pause Agents", symbol: profile.paused ? "play" : "pause",
                                  on: profile.name) {
                do { try browsers.runtime.setPaused(!profile.paused, browserID: profile.id) }
                catch { model.problem = error.localizedDescription }
            })
        }
        items.append(.command("Tasks", symbol: "checklist", shortcut: .showTasks) { openWindow(id: TasksView.windowID) })
        items.append(.command("Assets", symbol: "server.rack") { openWindow(id: AssetsView.windowID) })
        items.append(.command("Threats", symbol: "exclamationmark.shield") { openWindow(id: ThreatsView.windowID) })
        items.append(.command("Usage", symbol: "chart.bar", shortcut: PionShortcuts.usage) {
            model.usage.agentFilter = nil
            openWindow(id: UsageView.windowID)
        })
        items.append(.command("Settings…", symbol: "gear") { openSettings() })
        return items
    }

    private func paletteItem(_ conversation: BotConversation) -> CommandPaletteItem {
        let members = conversation.kind == .group ? model.members(of: conversation).map(\.displayName) : []
        let about = conversation.kind == .direct
            ? model.agent(conversation.participantIDs.first)?.publicDescription ?? ""
            : conversation.publicDescription ?? ""
        return CommandPaletteItem(id: conversation.id.uuidString, kind: conversation.kind == .group ? .group : .bot,
                                  title: model.title(of: conversation),
                                  detail: model.investigation(conversation.id)?.sidebarDetail ?? about, keywords: [about] + members,
                                  icon: AnyView(ConversationPicture(model: model, conversation: conversation, size: 24)),
                                  send: !model.takesMessages(conversation) ? nil : { [model] text in
                                      do { try model.sendFromShortcut(text, files: [], to: conversation.id) }
                                      catch { model.problem = error.localizedDescription }
                                  }) {
            window.selectSidebarItem(.conversation(conversation.id), in: model, fromKeyboard: false)
        }
    }

    private func pinCommand(_ id: UUID, name: String) -> CommandPaletteItem {
        let pinned = model.isPinned(id)
        return .command(pinned ? "Unpin" : "Pin", symbol: pinned ? "pin.slash" : "pin", on: name) { model.setPinned(!pinned, id) }
    }

    /// The sidebar menu's commands for the selected conversation.
    private func paletteCommands(for conversation: BotConversation) -> [CommandPaletteItem] {
        let name = model.title(of: conversation), id = conversation.id
        let investigation = model.investigation(id)
        let agent = conversation.kind == .direct ? model.agent(conversation.participantIDs.first) : nil
        let closed = investigation?.isClosed == true
        var items: [CommandPaletteItem] = [
            .command("Open in New Window", symbol: "macwindow", on: name) { PionWindows.dock(id) },
            .command("Float on Top", symbol: "pip", on: name) { PionWindows.float(id) },
        ]
        if !closed {
            items.append(pinCommand(id, name: name))
            items.append(.command(investigation != nil ? "Edit Investigation…" : agent != nil ? "Edit Agent…" : "Edit Group…",
                                  symbol: "pencil", on: name) { window.edit(conversation, in: model) })
        }
        if investigation != nil {
            items.append(.command(window.showsInspector ? "Hide Inspector" : "Show Inspector", symbol: "sidebar.trailing", on: name,
                                  shortcut: PionShortcuts.showInspector) { window.showsInspector.toggle() })
        }
        if let agent { items.append(.command("Show Activity", symbol: "list.bullet.rectangle", on: name) { model.showActivity(for: agent) }) }
        items.append(.command("Show in Finder", symbol: "folder", on: name) { model.reveal(conversation) })
        if let investigation {
            items.append(.command("Export Investigation…", symbol: "square.and.arrow.up", on: name) { model.exportInvestigation(investigation) })
        }
        if model.stoppableAgent(in: id) != nil {
            items.append(.command("Stop", symbol: "stop.circle", on: name, shortcut: PionShortcuts.stop) { model.stop(in: id) })
        }
        if let investigation {
            if closed {
                items.append(.command("Reopen", symbol: "arrow.uturn.backward", on: name) { model.setStatus(.open, of: investigation) })
            } else {
                items.append(.command("Close Investigation…", symbol: "checkmark.seal", on: name, shortcut: PionShortcuts.closeInvestigation) {
                    window.sheet = .close(investigation)
                })
            }
        } else {
            let noun = agent != nil ? "Agent" : "Group"
            items.append(.command("Archive \(noun)", symbol: "archivebox", on: name) {
                if let agent { model.archive(agent) } else { model.archive(conversation) }
            })
            let deletion = CommandPaletteItem.Confirmation(
                title: "Delete \(noun)?", message: ConversationDeletion.message(name: name, isDirect: agent != nil, bots: "agents"),
                button: "Delete \(noun)")
            items.append(.command("Delete \(noun)", symbol: "trash", on: name, confirmation: deletion) { model.delete(conversation) })
        }
        return items
    }
}

/// Shared by sidebar rows and search results; actions target the row that was clicked.
/// The menu of a conversation in the sidebar, in Noodle's order: opening it, editing it, looking at it in
/// other places, then stopping, closing or archiving it. Investigations, groups and agents share it, so the
/// same action sits in the same place whatever the row.
struct ConversationRowMenu: View {
    let model: PionModel
    let window: WindowState
    let conversation: BotConversation

    var body: some View {
        let investigation = model.investigation(conversation.id)
        let agent = conversation.kind == .direct ? model.agent(conversation.participantIDs.first) : nil
        let closed = investigation?.isClosed == true
        // As in Noodle: where it opens, then pinning and notifications, editing, looking at it elsewhere, the
        // agent's housekeeping, and last stopping, suspending and closing or archiving.
        Button("Open in New Window") { PionWindows.dock(conversation.id) }
        Button("Float on Top") { PionWindows.float(conversation.id) }
        Divider()
        Button(model.isPinned(conversation.id) ? "Unpin" : "Pin") {
            model.setPinned(!model.isPinned(conversation.id), conversation.id)
        }
        .disabled(closed)
        if agent == nil {
            NotificationsPicker(chosen: Binding(
                get: { model.chosenNotifications(of: conversation.id) ?? .default },
                set: { model.setNotifications($0, conversationID: conversation.id) }),
                defaultIsMentions: model.groupNotifications == .mentions)
        }
        ShareWithDevicesToggle(thisMac: model.thisMac, conversation: conversation, conversations: model.conversations)
        Divider()
        Button(investigation != nil ? "Edit Investigation…" : agent != nil ? "Edit Agent…" : "Edit Group…") {
            window.edit(conversation, in: model)
        }
        .disabled(closed)
        if let investigation {
            Picker("Status", selection: Binding(get: { investigation.status }, set: { model.setStatus($0, of: investigation) })) {
                ForEach([Investigation.Status.open, .triaging, .contained], id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(closed)
            Menu("Include In") {
                ForEach(Investigation.Overview.allCases, id: \.self) { overview in
                    Toggle(overview.title, isOn: Binding(get: { investigation.isIncluded(in: overview) },
                                                         set: { model.setIncluded($0, in: overview, of: investigation) }))
                }
            }
        }
        Divider()
        if let agent {
            AgentHousekeepingItems(agent: agent, runtime: model.runtime, repository: model.repository,
                showActivity: { model.showActivity(for: agent) }, filterUsage: { model.usage.agentFilter = agent.id },
                revealWorkspace: { model.reveal(conversation) }, kick: { window.kickRequest = $0 },
                newSession: { window.newSessionAgent = agent })
        } else {
            Button("Show in Finder") { model.reveal(conversation) }
            if let investigation {
                Button("Export Investigation…") { model.exportInvestigation(investigation) }
            }
        }
        Divider()
        if let agent {
            if model.stoppableAgent(in: conversation.id) != nil { Button("Stop") { model.stop(in: conversation.id) } }
            SuspendMenu(isSuspended: agent.isSuspended(), noun: "Agent") { model.setSuspended(until: $0, agent: agent) }
            Button("Archive Agent") { model.archive(agent) }
        } else if let investigation {
            if closed {
                Button("Reopen") { model.setStatus(.open, of: investigation) }
            } else {
                Button("Close Investigation…") { window.sheet = .close(investigation) }
            }
        } else {
            Button("Archive Group") { model.archive(conversation) }
        }
    }
}

/// One activity window per agent, Noodle's own, kept for the whole app.
@MainActor private let activityWindows = ActivityWindows()

extension PionModel {
    /// For a menu that pins or unpins.
    func pinning(_ id: UUID) -> Binding<Bool> {
        Binding(get: { self.isPinned(id) }, set: { self.setPinned($0, id) })
    }

    func showActivity(for agent: AgentRecord) {
        activityWindows.show(agent: agent, log: runtime.activity.log(for: agent.id))
    }

    /// An agent's workspace; an Investigation's own folder, with its case record and audit log; a group's
    /// conversation folder, with its messages and attachments.
    func reveal(_ conversation: BotConversation) {
        let url: URL
        if conversation.kind == .direct, let agent = agent(conversation.participantIDs.first) {
            url = repository.directory(for: agent)
        } else if investigation(conversation.id) != nil {
            url = store.folder(conversation.id)
        } else {
            url = repository.conversationDirectory(id: conversation.id)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func archive(_ agent: AgentRecord) {
        setArchived(true, agentID: agent.id)
        activityWindows.synchronize(agents: agents)
    }

    func archive(_ group: BotConversation) { setGroupArchived(true, id: group.id) }
}

struct InvestigationRow: View {
    let model: PionModel
    let investigation: Investigation

    var body: some View {
        SidebarItemRow(title: investigation.title, detail: investigation.sidebarDetail,
                       timestamp: SidebarTimestamp.text(for: investigation.updatedAt)) { size in
            SeverityGlyph(severity: investigation.severity, closed: investigation.isClosed)
                .scaleEffect(size / 18).frame(width: size, height: size)
        }
        .modifier(UnreadMark(model: model, id: investigation.id))
    }
}

private extension Investigation {
    var sidebarDetail: String { "\(reference) · \(outcome?.title ?? status.title)" }
}

/// Noodle's blue dot on an unread row, in the leading inset 5 points before its mark; a muted group's is dimmed.
struct UnreadMark: ViewModifier {
    let unread: Bool
    var muted = false

    init(unread: Bool, muted: Bool = false) { self.unread = unread; self.muted = muted }

    init(model: PionModel, id: UUID) {
        self.init(unread: model.isUnread(id), muted: model.notifications(of: id) == .muted)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if unread { UnreadDot(isMuted: muted).offset(x: -13) }
        }
    }
}

struct GroupRow: View {
    let model: PionModel
    let group: BotConversation
    var line = ConversationRowDetail.standard

    var body: some View {
        SidebarItemRow(title: model.title(of: group), detail: model.rowDetail(for: group, showing: line),
                       timestamp: SidebarTimestamp.text(for: group.updatedAt)) { size in
            GroupSigil(members: model.members(of: group).map(\.id), size: size)
        }
        .modifier(UnreadMark(model: model, id: group.id))
    }
}

struct AgentRow: View {
    let model: PionModel
    let agent: AgentRecord
    let unread: Bool
    /// The agent's own conversation, whose line shows under the name; a paused or failed agent says so instead.
    var conversation: BotConversation?
    var line = ConversationRowDetail.standard

    var body: some View {
        let detail = conversation.map { model.rowDetail(for: $0, showing: line) } ?? model.phaseDetail(of: agent) ?? agent.publicDescription ?? ""
        SidebarItemRow(title: agent.displayName, detail: detail,
                       timestamp: conversation.map { SidebarTimestamp.text(for: $0.updatedAt) } ?? "",
                       pause: model.interruption(of: agent), pauseTone: PauseTone.of(agent, runtime: model.runtime)) { size in
            AgentMark(agent: agent, size: size, phase: model.phase(of: agent))
        }
        .modifier(UnreadMark(unread: unread))
    }
}

extension PionModel: BotBudgetHost {}

extension PionModel: AttachmentOpeningHost {}

/// Noodle's patch review and document windows, one per attachment, kept for the whole app.
@MainActor let attachmentWindows = AttachmentWindows()

extension PionModel: AgentApprovalHost {
    func openConversation(for approval: AgentApproval, of agentID: UUID) {
        selection = approval.conversationID.flatMap { conversation($0)?.id } ?? agent(agentID).flatMap { directConversation(of: $0)?.id }
    }
}

extension PionModel: TaskBoardHost {
    func taskTitle(for conversation: BotConversation) -> String { title(of: conversation) }
    func messages(for conversation: BotConversation) -> [ChatMessage] { messages(in: conversation.id) }
    func taskConversationAvatar(_ conversation: BotConversation) -> AnyView {
        let participants = members(of: conversation)
        if conversation.kind == .direct, let agent = participants.first {
            return AnyView(AgentMark(agent: agent, size: 18))
        }
        return AnyView(GroupSigil(members: participants.map(\.id), size: 18))
    }
    func taskAgentName(_ id: UUID) -> String? { agent(id)?.displayName }
    func taskAvatar(_ agent: AgentRecord) -> AnyView { AnyView(AgentMark(agent: agent, size: 22)) }
    func openConversation(for task: AgentTask, of agentID: UUID) { selection = conversationID(for: task, of: agentID) }
    func reportTaskError(_ message: String) { problem = message }
}
